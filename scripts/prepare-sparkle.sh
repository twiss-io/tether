#!/bin/sh
# Fetch the official binary distribution only for installer builds. No app secrets are used here.
set -eu
cd "$(dirname "$0")/.."
VERSION=2.11.1
SHA256=a2117a9371eae8058cee212525e16c0613b553ab068e66e70642e3b0a3ef9628
mkdir -p build
DEST=$(mktemp -d "$PWD/build/sparkle.XXXXXXXX")
trap 'rm -rf "$DEST"' EXIT
curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --max-time 90 \
  "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-for-Swift-Package-Manager.zip" \
  -o "$DEST/sparkle.zip"
(cd "$DEST" && printf '%s  sparkle.zip\n' "$SHA256" | shasum -a 256 -c - >&2)
ditto -xk "$DEST/sparkle.zip" "$DEST"
rm "$DEST/sparkle.zip"
if [ "$#" -eq 1 ] && [ "$1" = --setup ]; then
  "$DEST/bin/generate_keys" --account io.tethermac.helper
else
  # The caller owns this temporary directory.
  trap - EXIT
  printf '%s\n' "$DEST"
fi
