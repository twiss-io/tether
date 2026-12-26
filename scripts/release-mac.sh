#!/bin/sh
# Build a signed, notarized Tether installer on this Mac: build/release/Tether-<version>-arm64.dmg
#   scripts/release-mac.sh 1.0.0
# Nothing is uploaded except to Apple's notary service. No secret is read from or written to the checkout:
# the Developer ID certificate and the notary credentials stay in this Mac's keychain.
#   TETHER_TEAM_ID         Apple team that must sign the release (10-character Team ID, default TY2Z45B6BK)
#   TETHER_NOTARY_PROFILE  notarytool keychain profile (default: tether-notary)
#   TETHER_NOTARIZE=0      rehearsal: any signing identity, nothing sent to the notary, not for distribution
set -eu
cd "$(dirname "$0")/.."
die() { echo "error: $*" >&2; exit 1; }

VERSION=${1:-}
printf '%s\n' "$VERSION" | awk 'NR == 1 && /^[0-9]+\.[0-9]+\.[0-9]+$/ { ok = 1 } NR > 1 { ok = 0 } END { exit !ok }' ||
  die "give a version like 1.0.0: scripts/release-mac.sh <version>"
TEAM=${TETHER_TEAM_ID:-TY2Z45B6BK}
PROFILE=${TETHER_NOTARY_PROFILE:-tether-notary}
NOTARIZE=${TETHER_NOTARIZE:-1}
case "$NOTARIZE" in 0|1) ;; *) die "TETHER_NOTARIZE must be 0 (rehearsal) or 1, not '$NOTARIZE'" ;; esac
[ "$(uname -m)" = arm64 ] || die "releases are built on Apple silicon"

# Every check that can fail cheaply runs before the build.
if [ "$NOTARIZE" = 0 ]; then
  ID=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !/CSSMERR_/ { print $2; exit }')}
  [ -n "$ID" ] && [ "$ID" != - ] || die "a rehearsal needs a signing identity in the keychain"
  SUFFIX=-rehearsal
else
  CHANGES=$(git status --porcelain) || die "this is not a git checkout: a release must match a commit"
  [ -z "$CHANGES" ] || die "commit or stash your changes first: a release must match a commit"
  git fetch -q origin main || die "could not fetch origin/main to compare with"
  [ "$(git rev-parse HEAD)" = "$(git rev-parse FETCH_HEAD)" ] || die "this is not the latest origin/main. Merge first, then pull main"
  # The team comes from the certificate name, so another company's identity on this Mac is never picked.
  ID=$(security find-identity -v -p codesigning | awk -v team="($TEAM)\"" '/"Developer ID Application:/ && !/CSSMERR_/ && index($0, team) { print $2; exit }')
  [ -n "$ID" ] || die "no Developer ID Application certificate for team $TEAM in the keychain. See docs/mac-release.md"
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 ||
    die "notary profile '$PROFILE' is missing or was refused. See docs/mac-release.md"
  SUFFIX=
fi

OUT=build/release
DMG="$OUT/Tether-$VERSION-arm64$SUFFIX.dmg"
LOCK="$OUT/.release.lock"
FEED="$OUT/Tether-$VERSION-arm64.appcast.xml"
WORK=
TETHER_SPARKLE_DIR=
mkdir -p "$OUT"
mkdir "$LOCK" 2>/dev/null || die "another release is running. If not, remove $LOCK"
trap 'rm -rf "$LOCK" ${WORK:+"$WORK"} ${TETHER_SPARKLE_DIR:+"$TETHER_SPARKLE_DIR"}' EXIT
trap 'exit 1' HUP INT TERM
[ ! -e "$DMG" ] || die "$DMG already exists. Move it away or use a new version"
WORK=$(mktemp -d "$OUT/.release.XXXXXX")

# Keep the update signing key separate from Apple credentials. Never silently rotate it.
TETHER_SPARKLE_DIR=$(scripts/prepare-sparkle.sh)
TOOLS="$TETHER_SPARKLE_DIR/bin"
ACCOUNT=io.tethermac.helper
if [ "$NOTARIZE" = 1 ]; then
  [ ! -e "$FEED" ] || die "$FEED already exists"
  TETHER_SPARKLE_PUBLIC_KEY=$("$TOOLS/generate_keys" --account "$ACCOUNT" -p) ||
    die "Missing Sparkle key. See docs/mac-release.md before setting one up."
  [ -n "$TETHER_SPARKLE_PUBLIC_KEY" ] || die "Missing public update key"
else
  # Packaging rehearsal only. This build cannot install production updates.
  TETHER_SPARKLE_PUBLIC_KEY=$(openssl rand -base64 32)
fi
export TETHER_SPARKLE_DIR TETHER_SPARKLE_PUBLIC_KEY
SIGN_IDENTITY="$ID" TETHER_TIMESTAMP=1 TETHER_VERSION="$VERSION" TETHER_BUILD_DIR="$WORK/app" scripts/build-helper.sh
APP="$WORK/app/Tether.app"
codesign --verify --deep --strict "$APP" || die "the app's signature is broken"
BUILT=$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")
[ "$BUILT" = "$VERSION" ] || die "the app says version $BUILT, not $VERSION"

# Each executable needs the same team, the hardened runtime and a secure timestamp, or Apple refuses it.
BUILT_TEAM=
for F in "$APP" "$APP/Contents/Resources/remote-hook" "$APP/Contents/Resources/tether-chrome" \
         "$APP/Contents/Resources/tether-tools" "$APP/Contents/Resources/tether-brain"; do
  INFO=$(codesign -dvv "$F" 2>&1) || die "$F is not signed"
  T=$(printf '%s\n' "$INFO" | sed -n 's/^TeamIdentifier=//p')
  BUILT_TEAM=${BUILT_TEAM:-$T}
  [ "$T" = "$BUILT_TEAM" ] || die "$F is signed by team $T, not $BUILT_TEAM"
  printf '%s\n' "$INFO" | grep -q '^CodeDirectory.*(.*runtime' || die "$F has no hardened runtime"
  printf '%s\n' "$INFO" | grep -q '^Timestamp=' || die "$F has no secure timestamp"
done
[ "$NOTARIZE" = 0 ] || [ "$BUILT_TEAM" = "$TEAM" ] || die "signed by team $BUILT_TEAM, not $TEAM"
"$APP/Contents/MacOS/TetherHelper" --check || die "the app failed its launch check"

# notarytool can exit 0 for a refused build, so read the status and print Apple's log when it isn't accepted.
notarize() {
  echo "Sending $(basename "$1") to Apple. The first time can take an hour."
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json > "$WORK/notary.json" ||
    { cat "$WORK/notary.json" >&2; die "Apple did not finish checking $(basename "$1")"; }
  STATUS=$(plutil -extract status raw -o - "$WORK/notary.json")
  [ "$STATUS" = Accepted ] || {
    xcrun notarytool log "$(plutil -extract id raw -o - "$WORK/notary.json")" --keychain-profile "$PROFILE" >&2 || true
    die "Apple answered $STATUS for $(basename "$1")"
  }
}

if [ "$NOTARIZE" != 0 ]; then
  ditto -c -k --keepParent "$APP" "$WORK/Tether.zip"
  notarize "$WORK/Tether.zip"
  xcrun stapler staple "$APP" || die "Apple accepted the app, but its ticket could not be attached"
fi

mkdir "$WORK/image"
ditto "$APP" "$WORK/image/Tether.app"
ln -s /Applications "$WORK/image/Applications"
hdiutil create -quiet -volname Tether -srcfolder "$WORK/image" -fs HFS+ -format UDZO "$WORK/Tether.dmg"
codesign --force --timestamp -s "$ID" "$WORK/Tether.dmg"
codesign --verify --strict "$WORK/Tether.dmg"

if [ "$NOTARIZE" != 0 ]; then
  notarize "$WORK/Tether.dmg"
  xcrun stapler staple "$WORK/Tether.dmg" || die "Apple accepted the installer, but its ticket could not be attached"
  xcrun stapler validate "$WORK/Tether.dmg" || die "the installer's ticket is not valid"
  # The same questions Gatekeeper asks on a downloader's Mac.
  spctl --assess --type execute -vv "$APP" || die "Gatekeeper would block the app"
  spctl --assess --type open --context context:primary-signature -vv "$WORK/Tether.dmg" || die "Gatekeeper would block the installer"
fi

# Sign the final stapled bytes. Pin the asset URL to this version even when Latest changes.
if [ "$NOTARIZE" = 1 ]; then
  SIGN="$TOOLS/sign_update"
  SIG=$("$SIGN" --account "$ACCOUNT" -p "$WORK/Tether.dmg")
  "$SIGN" --account "$ACCOUNT" --verify "$WORK/Tether.dmg" "$SIG"
  SIZE=$(stat -f %z "$WORK/Tether.dmg")
  cat >"$WORK/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Tether for Mac</title>
    <sparkle:bundleIdentifier>io.tethermac.helper</sparkle:bundleIdentifier>
    <item>
      <title>Tether $VERSION</title>
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/twiss-io/tether/releases/download/v$VERSION/Tether.dmg" length="$SIZE" type="application/octet-stream" sparkle:edSignature="$SIG" />
    </item>
  </channel>
</rss>
EOF
  "$SIGN" --account "$ACCOUNT" "$WORK/appcast.xml"
  "$SIGN" --account "$ACCOUNT" --verify "$WORK/appcast.xml"
  mv "$WORK/appcast.xml" "$FEED"
  echo "Upload $FEED as appcast.xml and the disk image as Tether.dmg to v$VERSION."
fi

mv "$WORK/Tether.dmg" "$DMG"
echo
if [ "$NOTARIZE" = 0 ]; then echo "Rehearsal only, not notarized. Don't share: $DMG"
else echo "Ready to share: $DMG (commit $(git rev-parse --short HEAD))"; fi
shasum -a 256 "$DMG"
