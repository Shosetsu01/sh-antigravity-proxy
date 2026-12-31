#!/bin/bash
# Test only a private bundle ID and disposable signing key. Never run the installed launcher.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
sdk=$(bash scripts/sparkle.sh)
work=$(mktemp -d "$PWD/.build.noindex/check-update.XXXXXX")
cleanup() {
    if [[ -n ${server:-} ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
    if [[ -n ${mounted:-} ]]; then hdiutil detach "$work/mount" || return; fi
    rm -rf -- "$work" "$sdk"
}
trap cleanup EXIT
mkdir "$work"/{feed,install,payload}
app="$work/install/UpdateProbe.app"
target="$work/payload/UpdateProbe.app"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$work/mount" dist/Antigravity-Proxy.dmg
mounted=1
ditto "$work/mount/Antigravity Proxy.app" "$app"
hdiutil detach "$work/mount"
mounted=
chmod -R u+w "$app"
sources=()
for source in Sources/*.swift; do
    if [[ ${source##*/} != ProxyLauncher.swift ]]; then sources+=("$source"); fi
done
xcrun swiftc -swift-version 6 -warnings-as-errors -parse-as-library -module-cache-path .build.noindex/module-cache \
    -F "$app/Contents/Frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    "${sources[@]}" Tests/updates/UpdateProbe.swift -o "$app/Contents/MacOS/AntigravityProxy"
cd "$work"
public=$("$app/Contents/MacOS/AntigravityProxy" make-test-key "$work/key")
python3 -u -c 'import http.server, os
os.chdir("feed")
with http.server.ThreadingHTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler) as server:
    print(server.server_port)
    server.serve_forever()' > port &
server=$!
for _ in {1..100}; do [[ -s port ]] && break; sleep .1; done
base="http://127.0.0.1:$(cat port)/"
identifier="local.update-probe.$(uuidgen)"
info="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$identifier" "$info"
plutil -replace CFBundleName -string UpdateProbe "$info"
plutil -replace SUPublicEDKey -string "$public" "$info"
plutil -replace SUFeedURL -string "${base}appcast.xml" "$info"
targetBuild=$(plutil -extract CFBundleVersion raw "$info")
targetVersion=$(plutil -extract CFBundleShortVersionString raw "$info")
sourceBuild=23
plutil -replace CFBundleVersion -string "$sourceBuild" "$info"
plutil -replace CFBundleShortVersionString -string 1.15.0 "$info"
codesign --force --sign - "$app"
ditto "$app" "$target"
plutil -insert UpdateProbeTarget -bool YES "$target/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$targetBuild" "$target/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$targetVersion" "$target/Contents/Info.plist"
codesign --force --sign - "$target"
hdiutil create -quiet -volname UpdateProbe -srcfolder payload -fs HFS+ -format UDZO feed/test.dmg
"$sdk/bin/generate_appcast" --ed-key-file "$work/key" --download-url-prefix "$base" "$work/feed"
cp feed/appcast.xml original.xml
cp feed/test.dmg original.dmg
attempt() {
    rm -f install/result
    "$app/Contents/MacOS/AntigravityProxy" &
    local pid=$!
    for _ in {1..1000}; do [[ -s install/result ]] && break; sleep .1; done
    if [[ ! -s install/result ]]; then kill "$pid" 2>/dev/null || true; echo "Update timed out"; exit 1; fi
    cat install/result; echo
    wait "$pid" || true
    if [[ $1 == reject ]]; then
        grep -Fq -e "Ошибка обновления ($2)" -e "Update error ($2)" install/result
        [[ $(plutil -extract CFBundleVersion raw "$info") == "$sourceBuild" ]]
    else
        grep -q '^restarted ' install/result
        [[ $(cat install/result) != "restarted $pid" ]]
        [[ $(plutil -extract CFBundleVersion raw "$info") == "$targetBuild" ]]
    fi
    codesign --verify --deep --strict "$app"
}
"$app/Contents/MacOS/AntigravityProxy" seed
echo 'Tampered feed'
sed -i '' 's|</title>| altered</title>|g' feed/appcast.xml
attempt reject 1000
cp original.xml feed/appcast.xml
echo 'Tampered DMG'
python3 -c 'with open("feed/test.dmg", "r+b") as image:
    first = image.read(1)[0]
    image.seek(0)
    image.write(bytes([first ^ 1]))'
attempt reject 4005
cp original.dmg feed/test.dmg
for version in 1.15.0 2.0.0-dev 2.0.0 2.0.1 2.0.2 2.1.0 2.2.0; do
    if [[ $version != 1.15.0 ]]; then
        case "$version" in
            2.2.0) sourceBuild=28 ;;
            2.1.0) sourceBuild=27 ;;
            2.0.2) sourceBuild=26 ;;
            2.0.1) sourceBuild=25 ;;
            2.0.0) sourceBuild=24 ;;
            *) sourceBuild=23 ;;
        esac
        plutil -replace CFBundleVersion -string "$sourceBuild" "$info"
        plutil -replace CFBundleShortVersionString -string "$version" "$info"
        codesign --force --sign - "$app"
        "$app/Contents/MacOS/AntigravityProxy" seed
    fi
    echo "Sparkle fixture $version ($sourceBuild) -> $targetVersion ($targetBuild)"
    ditto "$app" "$work/rollback.app"
    attempt install
    mv "$app" "$work/updated-$version.app"
    mv "$work/rollback.app" "$app"
    codesign --verify --deep --strict "$app"
    "$app/Contents/MacOS/AntigravityProxy" verify-rollback
    echo "Verified preferences after update and rollback from $version"
done
echo 'Sparkle verified replacement and relaunch OK'
