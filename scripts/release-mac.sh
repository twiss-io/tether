#!/bin/sh
# Build a signed, notarized Tether installer on this Mac: build/release/Tether-<version>-arm64.dmg
#   scripts/release-mac.sh 1.0.0
# Nothing is uploaded except to Apple's notary service. No secret is read from or written to the checkout:
# the Developer ID certificate and the notary credentials stay in this Mac's keychain.
#   TETHER_TEAM_ID         Apple team that must sign the release (required for notarization)
#   TETHER_NOTARY_PROFILE  notarytool keychain profile (default: tether-notary)
#   TETHER_NOTARIZE=0      rehearsal: any signing identity, nothing sent to the notary, not for distribution
set -eu
cd "$(dirname "$0")/.."
die() { echo "error: $*" >&2; exit 1; }

VERSION=${1:-}
printf '%s\n' "$VERSION" | awk 'NR == 1 && /^[0-9]+\.[0-9]+\.[0-9]+$/ { ok = 1 } NR > 1 { ok = 0 } END { exit !ok }' ||
  die "give a version like 1.0.0: scripts/release-mac.sh <version>"
TEAM=${TETHER_TEAM_ID:-}
PROFILE=${TETHER_NOTARY_PROFILE:-tether-notary}
NOTARIZE=${TETHER_NOTARIZE:-1}
[ "$(uname -m)" = arm64 ] || die "releases are built on Apple silicon"

# Every check that can fail cheaply runs before the build.
if [ "$NOTARIZE" = 0 ]; then
  ID=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !/CSSMERR_/ { print $2; exit }')}
  [ -n "$ID" ] && [ "$ID" != - ] || die "a rehearsal needs a signing identity in the keychain"
  SUFFIX=-rehearsal
else
  [ -n "$TEAM" ] || die "set TETHER_TEAM_ID to the signing team's 10-character Apple Team ID"
  [ -z "$(git status --porcelain)" ] || die "commit or stash your changes first: a release must match a commit"
  # The team comes from the certificate name, so another company's identity on this Mac is never picked.
  ID=$(security find-identity -v -p codesigning | awk -v team="($TEAM)\"" '/"Developer ID Application:/ && !/CSSMERR_/ && index($0, team) { print $2; exit }')
  [ -n "$ID" ] || die "no Developer ID Application certificate for team $TEAM in the keychain. See docs/mac-release.md"
  xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 ||
    die "notary profile '$PROFILE' is missing or was refused. See docs/mac-release.md"
  SUFFIX=
fi

OUT=build/release
DMG="$OUT/Tether-$VERSION-arm64$SUFFIX.dmg"
[ ! -e "$DMG" ] || die "$DMG already exists. Move it away or use a new version"
mkdir -p "$OUT"
WORK=$(mktemp -d "$OUT/.release.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM

SIGN_IDENTITY="$ID" TETHER_TIMESTAMP=1 TETHER_VERSION="$VERSION" TETHER_BUILD_DIR="$WORK/app" scripts/build-helper.sh
APP="$WORK/app/Tether.app"

# Each executable needs the same team, the hardened runtime and a secure timestamp, or Apple refuses it.
BUILT_TEAM=
for F in "$APP" "$APP/Contents/Resources/remote-hook" "$APP/Contents/Resources/tether-chrome" \
         "$APP/Contents/Resources/tether-tools" "$APP/Contents/Resources/tether-brain"; do
  INFO=$(codesign -dvv "$F" 2>&1)
  T=$(printf '%s\n' "$INFO" | sed -n 's/^TeamIdentifier=//p')
  BUILT_TEAM=${BUILT_TEAM:-$T}
  [ "$T" = "$BUILT_TEAM" ] || die "$F is signed by team $T, not $BUILT_TEAM"
  printf '%s\n' "$INFO" | grep -q '^CodeDirectory.*(.*runtime' || die "$F has no hardened runtime"
  printf '%s\n' "$INFO" | grep -q '^Timestamp=' || die "$F has no secure timestamp"
done
[ "$NOTARIZE" = 0 ] || [ "$BUILT_TEAM" = "$TEAM" ] || die "signed by team $BUILT_TEAM, not $TEAM"
"$APP/Contents/MacOS/TetherHelper" --check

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
  xcrun stapler staple "$APP"
fi

mkdir "$WORK/image"
ditto "$APP" "$WORK/image/Tether.app"
ln -s /Applications "$WORK/image/Applications"
hdiutil create -quiet -volname Tether -srcfolder "$WORK/image" -fs HFS+ -format UDZO "$WORK/Tether.dmg"
codesign --force --timestamp -s "$ID" "$WORK/Tether.dmg"
codesign --verify --strict "$WORK/Tether.dmg"

if [ "$NOTARIZE" != 0 ]; then
  notarize "$WORK/Tether.dmg"
  xcrun stapler staple "$WORK/Tether.dmg"
  xcrun stapler validate "$WORK/Tether.dmg"
  # The same questions Gatekeeper asks on a downloader's Mac.
  spctl --assess --type execute -vv "$APP"
  spctl --assess --type open --context context:primary-signature -vv "$WORK/Tether.dmg"
fi

mv "$WORK/Tether.dmg" "$DMG"
echo
if [ "$NOTARIZE" = 0 ]; then echo "Rehearsal only, not notarized. Don't share: $DMG"
else echo "Ready to share: $DMG"; fi
shasum -a 256 "$DMG"
