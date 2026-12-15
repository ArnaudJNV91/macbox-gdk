#!/bin/sh
# Run the launcher's synthetic Swift acceptance tests.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
plugin=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
set -- swift test --package-path "$root/tools/macos/launcher" --scratch-path "$root/target/launcher-build"
if [ -d "$plugin" ]; then
    set -- "$@" -Xswiftc -plugin-path -Xswiftc "$plugin"
fi
"$@"
echo 'launcher: PASS'
