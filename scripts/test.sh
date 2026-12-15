#!/bin/zsh
# Runs the unit tests.
cd "${0:A:h}/.."
source scripts/env.sh
plugin=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
if [[ -d $plugin ]]; then
  exec swift test -Xswiftc -plugin-path -Xswiftc $plugin "$@"
fi
exec swift test "$@"
