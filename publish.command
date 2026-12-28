#!/bin/zsh
set -eu
cd "${0:A:h}"
publication="$HOME/Library/Application Support/Tiroir/Publication"
if [[ ! -s "$publication/codesign-identity" || ! -s "$publication/codesign-requirement" ]]; then
    echo "Publication annulée. Configurez le certificat et l’identité macOS de publication." >&2
    exit 1
fi
requirement="$(< "$publication/codesign-requirement")"
if [[ -z "$requirement" ]]; then
    echo "Publication annulée. L’identité macOS de publication est vide." >&2
    exit 1
fi
if ! xcrun --find swift >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
swift Scripts/SignUpdate.swift --check
./build.command test
./build.command publication
if ! /usr/bin/codesign --verify --strict "-R=$requirement" Tiroir.app; then
    echo "Publication annulée. La signature de Tiroir ne correspond pas à l’identité de publication." >&2
    exit 1
fi
mkdir -p Updates
stage=$(mktemp -d "Updates/.publish.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto -c -k --norsrc --keepParent Tiroir.app "$stage/Tiroir.zip"
swift Scripts/SignUpdate.swift "$stage"
mkdir "$stage/volume"
ditto Tiroir.app "$stage/volume/Tiroir.app"
ln -s /Applications "$stage/volume/Applications"
hdiutil create -quiet -volname Tiroir -srcfolder "$stage/volume" -format UDZO "$stage/Tiroir.dmg"
hdiutil verify -quiet "$stage/Tiroir.dmg"
mv "$stage/Tiroir.dmg" "$stage/Tiroir.zip" "$stage/manifest.json" Updates/
echo "Dans GitHub Desktop, validez les changements puis cliquez sur Push origin."
