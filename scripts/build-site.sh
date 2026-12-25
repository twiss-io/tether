#!/bin/sh
# Prepare ONLY public static assets. Keep Wrangler and source art outside the web root.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
stage=$(mktemp -d build/static.XXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/vendor"
for name in index.html setup.html phone.html draw.css draw.js remote.css remote.js site.css site.js chrome.webp horizon.webp orbit.svg vendor/orbit.min.js vendor/three-LICENSE.txt _headers; do
  test ! -L "website/$name"
  cp "website/$name" "$stage/$name"
done
if [ -e build/site ]; then
  mv build/site "$stage/old"
  mv "$stage/old" "build/previous-site-$(basename "$stage")"
fi
mv "$stage" build/site
