#!/bin/zsh
set -eu
cd "${0:A:h}"
if ! xcrun --find swift >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
swift Scripts/SignUpdate.swift --check
./build.command test
./build.command
mkdir -p Updates
stage=$(mktemp -d "Updates/.publish.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto -c -k --norsrc --keepParent Tiroir.app "$stage/Tiroir.zip"
swift Scripts/SignUpdate.swift "$stage"
mv "$stage/Tiroir.zip" "$stage/manifest.json" Updates/
echo "Dans GitHub Desktop, validez les changements puis cliquez sur Push origin."
