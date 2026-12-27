#!/bin/zsh
set -eu
cd "${0:A:h}"
if ! xcrun --find swift >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
./build.command test
./build.command
mkdir -p Updates
ditto -c -k --norsrc --keepParent Tiroir.app Updates/Tiroir.zip
swift Scripts/SignUpdate.swift
echo "Dans GitHub Desktop, validez les changements puis cliquez sur Push origin."
