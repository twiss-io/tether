#!/bin/sh
# Build a local Tether.app. SIGN_IDENTITY=- explicitly selects ad hoc signing.
set -eu
cd "$(dirname "$0")/.."
OUT=${TETHER_BUILD_DIR:-build}
APP="$OUT/Tether.app"
if [ "$(uname -s)" != Darwin ] || ! SDK=$(xcrun --sdk macosx --show-sdk-version) || [ "${SDK%%.*}" -lt 26 ]; then
  echo "Tether needs macOS and the macOS 26 SDK or newer. Select Xcode 26+ in Xcode > Settings > Locations." >&2
  exit 1
fi

# Use the same configuration for compilation and path discovery across SwiftPM versions.
set -- -c release
if [ -n "${SWIFTPM_SCRATCH_PATH:-}" ]; then set -- "$@" --scratch-path "$SWIFTPM_SCRATCH_PATH"; fi
if [ "${TETHER_DISABLE_SANDBOX:-0}" = 1 ]; then set -- "$@" --disable-sandbox; fi
# Only signed release builds and the packaging smoke test opt into Sparkle.
if [ -n "${TETHER_SPARKLE_PUBLIC_KEY:-}" ]; then
  SPARKLE="${TETHER_SPARKLE_DIR:?Missing verified Sparkle distribution}/Sparkle.xcframework/macos-arm64_x86_64"
  test -d "$SPARKLE/Sparkle.framework"
  set -- "$@" -Xswiftc -DTETHER_SPARKLE -Xswiftc "-F$SPARKLE" -Xlinker "-F$SPARKLE" \
    -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
fi
swift build "$@"
BIN=$(swift build "$@" --show-bin-path)
mkdir -p "$OUT"
STAGE=$(mktemp -d "$OUT/.tether-stage.XXXXXX")
NEW="$STAGE/Tether.app"
OLD="$STAGE/previous.app"
cleanup() {
  # Restore a displaced build on installation failure or interruption.
  if [ -e "$OLD" ] && [ ! -e "$APP" ]; then
    mv "$OLD" "$APP" || { echo "Previous build preserved at $OLD" >&2; return 1; }
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

RES="$NEW/Contents/Resources"
mkdir -p "$NEW/Contents/MacOS" "$RES/chrome-extension"
cp "$BIN/TetherHelper" "$NEW/Contents/MacOS/"
cp "$BIN/remote-hook" "$BIN/tether-tools" "$BIN/tether-brain" "$BIN/tether-chrome" "$RES/"
cp chrome-extension/background.js chrome-extension/manifest.json chrome-extension/icon.png "$RES/chrome-extension/"
cp Sources/TetherHelper/Info.plist "$NEW/Contents/"
cp Sources/TetherHelper/AppIcon.icns "$RES/"
# Releases stamp their version before signing. Local builds keep the one in Info.plist.
if [ -n "${TETHER_VERSION:-}" ]; then
  plutil -replace CFBundleShortVersionString -string "$TETHER_VERSION" "$NEW/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$TETHER_VERSION" "$NEW/Contents/Info.plist"
fi
if [ -n "${TETHER_SPARKLE_PUBLIC_KEY:-}" ]; then
  FRAMEWORK="$NEW/Contents/Frameworks/Sparkle.framework"
  mkdir -p "$NEW/Contents/Frameworks"
  ditto "$SPARKLE/Sparkle.framework" "$FRAMEWORK"
  cp "$TETHER_SPARKLE_DIR/LICENSE" "$RES/Sparkle-LICENSE.txt"
  PLIST="$NEW/Contents/Info.plist"
  plutil -insert SUPublicEDKey -string "$TETHER_SPARKLE_PUBLIC_KEY" "$PLIST"
  plutil -insert SUFeedURL -string 'https://github.com/twiss-io/tether/releases/latest/download/appcast.xml' "$PLIST"
  for key in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
    plutil -insert "$key" -bool YES "$PLIST"
  done
  plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$PLIST"
  for key in SUEnableAutomaticChecks SUAllowsAutomaticUpdates SUShowReleaseNotes; do
    plutil -insert "$key" -bool NO "$PLIST"
  done
fi
plutil -lint "$NEW/Contents/Info.plist"

ID=${SIGN_IDENTITY:-}
if [ -z "$ID" ]; then
  ID=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ && !/CSSMERR_/ { print $2; exit }')
  ID=${ID:--}
fi
if [ "$ID" = "-" ]; then
  if [ -n "${TETHER_SPARKLE_PUBLIC_KEY:-}" ]; then
    echo "Sparkle needs a signing identity shared by the app and its framework." >&2
    exit 1
  fi
  echo "Ad hoc local build. macOS may ask for permissions again after a rebuild."
fi
# Notarization needs Apple's secure timestamp, which needs a network. Local builds work offline.
STAMP=--timestamp=none
if [ "${TETHER_TIMESTAMP:-0}" = 1 ]; then STAMP=--timestamp; fi
sign() { codesign --force --options runtime "$STAMP" -s "$ID" "$@"; }
if [ -n "${TETHER_SPARKLE_PUBLIC_KEY:-}" ]; then
  INNER="$FRAMEWORK/Versions/Current"
  sign "$INNER/XPCServices/Downloader.xpc"
  sign "$INNER/XPCServices/Installer.xpc"
  sign "$INNER/Autoupdate"
  sign "$INNER/Updater.app"
  sign "$FRAMEWORK"
fi
for P in remote-hook tether-chrome; do sign "$RES/$P"; done
for P in tether-tools tether-brain; do sign --entitlements Sources/TetherHelper/Tether.entitlements "$RES/$P"; done
sign --entitlements Sources/TetherHelper/Tether.entitlements "$NEW"
for P in remote-hook tether-chrome tether-tools tether-brain; do codesign --verify --strict "$RES/$P"; done
codesign --verify --deep --strict "$NEW"

# The staging directory is on the destination volume. Move only verified bundles into place.
if [ -L "$APP" ] || { [ -e "$APP" ] && [ ! -d "$APP/Contents" ]; }; then
  echo "Refusing to replace unexpected path $APP" >&2
  exit 1
fi
if [ -e "$APP" ]; then mv "$APP" "$OLD"; fi
mv "$NEW" "$APP"
echo "Built and verified $APP"
