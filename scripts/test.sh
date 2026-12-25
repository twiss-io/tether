#!/bin/sh
# Runs swift test. With only Command Line Tools installed, Swift Testing needs its framework paths.
set -e
cd "$(dirname "$0")/.."
DEV=$(xcode-select -p)
case "$DEV" in
  *CommandLineTools*)
    F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
    L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
    exec swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L "$@" ;;
  *) exec swift test "$@" ;;
esac
