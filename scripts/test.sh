#!/bin/sh
# Runs the unit tests with the Command Line Tools' Swift Testing (Xcode's needs its license accepted).
set -e
cd "$(dirname "$0")/.."
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
exec swift test --scratch-path "$HOME/.local/share/stardive/build" \
  -Xswiftc -F$F -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
  -Xlinker -F$F -Xlinker -rpath -Xlinker $F "$@"
