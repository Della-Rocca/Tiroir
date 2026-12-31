#!/bin/zsh
set -eu
cd "${0:A:h}"

if ! xcrun --find swift >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

annuler() {
    print -u2 -r -- "$1"
    exit 1
}

[[ "$(git branch --show-current)" == stable ]] || annuler "Passez sur la branche stable pour publier Tiroir."
base=$(git rev-parse HEAD)
remote=$(git remote get-url --push origin)
gitOptions=()
# Utiliser le gestionnaire de connexion de GitHub Desktop si Git n’a pas déjà d’identifiants.
manager="/Applications/GitHub Desktop.app/Contents/Resources/app/git/libexec/git-core/git-credential-manager"
if [[ "$remote" == https://github.com/* && -x "$manager" ]]; then
    gitOptions=(-c "credential.https://github.com.helper=!'$manager'")
fi

pushManuel() {
    print "Dans GitHub Desktop, vérifiez le commit sur stable puis cliquez sur Push origin."
}

publication="$HOME/Library/Application Support/Tiroir/Publication"
[[ -s "$publication/codesign-identity" && -s "$publication/codesign-requirement" ]] ||
    annuler "Publication annulée. Configurez le certificat et l’identité macOS de publication."
requirement="$(< "$publication/codesign-requirement")"
[[ -n "$requirement" ]] || annuler "Publication annulée. L’identité macOS de publication est vide."
upstream=$(git "${gitOptions[@]}" ls-remote --exit-code origin refs/heads/stable) ||
    annuler "Impossible de vérifier la branche stable sur le serveur. Vérifiez la connexion et le dépôt origin."
upstream=${upstream%%[[:space:]]*}
git merge-base --is-ancestor "$upstream" "$base" ||
    annuler "La branche stable a changé sur le serveur. Récupérez les modifications avant de publier."

project=(.gitignore Package.swift Package.resolved README.md build.command publish.command Sources Tests Scripts Resources docs)
artifacts=(Updates/Tiroir.dmg Updates/Tiroir.zip Updates/manifest.json)
git diff --quiet HEAD -- "${artifacts[@]}" || annuler "Vérifiez les modifications locales dans Updates avant de publier."
if ! git diff --quiet "$upstream" "$base" -- Updates/manifest.json; then
    print "Une mise à jour est déjà prête sur ce Mac."
    pushManuel
    exit 0
fi
stage=$(mktemp -d "$(git rev-parse --absolute-git-dir)/tiroir.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT

# Détecter les changements en cours de compilation sans modifier l’index de travail.
arbreProjet() (
    export GIT_INDEX_FILE="$stage/index"
    git read-tree "$base"
    git add -A -- "${project[@]}"
    git write-tree
)
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
[[ -n "${version//[[:space:]]/}" && "$version" != *[[:cntrl:]]* ]] ||
    annuler "Renseignez la version sur une seule ligne dans Resources/Info.plist."
build=$(plutil -extract CFBundleVersion raw Resources/Info.plist)
previous=$(swift Scripts/SignUpdate.swift --previous)
if [[ "$version" == "${previous% *}" ]]; then
    [[ "$version" == <->.<->.<-> ]] || annuler "Choisissez la prochaine version dans Resources/Info.plist."
    version="${version%.*}.$(( ${version##*.} + 1 ))"
fi
if [[ "$build" == "${previous##* }" ]]; then
    build=$(( build + 1 ))
fi
plist=Resources/Info.plist
cp "$plist" "$stage/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" -c "Set :CFBundleVersion $build" "$stage/Info.plist"
swift Scripts/SignUpdate.swift --check "$stage/Info.plist"
cp "$stage/Info.plist" "$plist"
tree=$(arbreProjet)
print -r -- "Préparation de la version $version…"
./build.command test
./build.command publication
/usr/bin/codesign --verify --strict "-R=$requirement" Tiroir.app ||
    annuler "Publication annulée. La signature de Tiroir ne correspond pas à l’identité de publication."
ditto -c -k --norsrc --keepParent Tiroir.app "$stage/Tiroir.zip"
swift Scripts/SignUpdate.swift "$stage"
mkdir "$stage/volume"
ditto Tiroir.app "$stage/volume/Tiroir.app"
ln -s /Applications "$stage/volume/Applications"
hdiutil create -quiet -volname Tiroir -srcfolder "$stage/volume" -format UDZO "$stage/Tiroir.dmg"
hdiutil verify -quiet "$stage/Tiroir.dmg"
[[ "$(git branch --show-current)" == stable && "$(git rev-parse HEAD)" == "$base" && "$(arbreProjet)" == "$tree" ]] &&
    git diff --quiet HEAD -- "${artifacts[@]}" ||
    annuler "Le projet a changé pendant la compilation. Relancez publish.command."

# Limiter le commit aux fichiers du projet, même si d’autres fichiers sont déjà indexés.
git add --intent-to-add -- "${project[@]}"
if ! mv "$stage/Tiroir.dmg" "$stage/Tiroir.zip" "$stage/manifest.json" Updates/ ||
   ! git commit --only -m "$version" -- "${project[@]}" "${artifacts[@]}"; then
    git restore --source="$base" --worktree -- "${artifacts[@]}"
    annuler "Échec de la création du commit. Les fichiers de mise à jour précédents ont été rétablis."
fi
print -r -- "Commit $version créé sur ce Mac. Aucun envoi effectué."
pushManuel
