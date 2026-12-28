#!/bin/zsh
set -eu
cd "${0:A:h}"

# Utiliser les outils autonomes si le sélecteur Xcode ne fonctionne pas.
if ! xcrun --find swift >/dev/null 2>&1 && [[ -x /Library/Developer/CommandLineTools/usr/bin/swift ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

if [[ "${1:-}" == test ]]; then
    developer="${DEVELOPER_DIR:-$(xcode-select -p)}/Library/Developer"
    if [[ -d "$developer/Frameworks/Testing.framework" ]]; then
        exec swift test -Xswiftc "-F$developer/Frameworks" -Xlinker "-F$developer/Frameworks" \
            -Xlinker -rpath -Xlinker "$developer/Frameworks" -Xlinker -rpath -Xlinker "$developer/usr/lib"
    fi
    exec swift test
fi

# La même identité doit signer chaque version publiée.
identityFile="$HOME/Library/Application Support/Tiroir/Publication/codesign-identity"
identity="-"
if [[ -f "$identityFile" ]]; then
    identity="$(cat "$identityFile")"
    if [[ -z "$identity" || "$identity" == "-" ]] || ! security find-identity -v -p codesigning | grep -Fq -- "\"$identity\""; then
        echo "Certificat de signature configuré introuvable. Vérifiez $identityFile." >&2
        exit 1
    fi
fi
swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="$PWD/Tiroir.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
cp Resources/Tiroir.icns "$app/Contents/Resources/"
install -m 644 Resources/libwebp-LICENSE.txt "$app/Contents/Resources/libwebp-LICENSE.txt"
install -m 755 "$bin/Tiroir" "$app/Contents/MacOS/Tiroir"
# Les symboles de débogage restent dans .build, hors du paquet distribué.
xcrun strip -S -x "$app/Contents/MacOS/Tiroir"
codesign --force --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "$app"
