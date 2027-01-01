#!/bin/bash
set -euo pipefail

if [[ $# -gt 1 || ( $# -eq 1 && $1 != --install ) ]]; then
    printf 'Использование: %s [--install]\n' "$0" >&2
    exit 2
fi

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
source_dir="$repo_dir/Sources"
resources_dir="$repo_dir/Resources"
plist="$resources_dir/Info.plist"
minimum_macos=$(/usr/bin/plutil -extract LSMinimumSystemVersion raw -o - "$plist")
# macOS attributes microphone requests from the launched Antigravity to this app.
if ! microphone_purpose=$(/usr/bin/plutil -extract NSMicrophoneUsageDescription raw -expect string -o - "$plist" 2>/dev/null) ||
    [[ ! "$microphone_purpose" =~ [^[:space:]] ]]; then
    printf 'В Info.plist нужно указать причину запроса микрофона (NSMicrophoneUsageDescription).\n' >&2
    exit 1
fi
build_root="$repo_dir/.build.noindex"
dist_dir="$repo_dir/dist"
output="$dist_dir/Antigravity-Proxy.dmg"
if [[ -d "$output" && ! -L "$output" ]]; then
    printf 'Путь для DMG занят папкой.\n%s\n' "$output" >&2
    exit 1
fi
mkdir -p "$build_root" "$dist_dir"
build_dir=$(mktemp -d "$build_root/release.XXXXXX")
install_stage=
sdk=

cleanup() {
    if [[ -n "$sdk" ]]; then rm -rf -- "$sdk"; fi
    if [[ -n "$install_stage" ]]; then
        rm -rf -- "$install_stage"
    fi
    rm -rf -- "$build_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

app_name=$(/usr/bin/plutil -extract CFBundleName raw -o - "$plist")
app="$build_dir/payload/$app_name.app"
assets="$build_dir/assets"
module_cache="$build_root/module-cache"
swift_flags=(
    -swift-version 6 -warnings-as-errors -parse-as-library
    -target "arm64-apple-macos$minimum_macos" -module-cache-path "$module_cache"
)
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$assets"
cp "$plist" "$app/Contents/Info.plist"
for language in en ru; do
    strings="$resources_dir/$language.lproj/InfoPlist.strings"
    plutil -lint "$strings"
    mkdir -p "$app/Contents/Resources/$language.lproj"
    cp "$strings" "$app/Contents/Resources/$language.lproj/"
done
cp "$repo_dir/LICENSE" "$app/Contents/Resources/LICENSE.txt"
sdk=$(bash "$repo_dir/scripts/sparkle.sh")
framework="$app/Contents/Frameworks/Sparkle.framework"
mkdir -p "$app/Contents/Frameworks"
ditto "$sdk/Sparkle.framework" "$framework"
cp "$sdk/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
swift_flags+=(-F "$sdk" -framework Sparkle)
identity=${SIGNING_IDENTITY:--}
profile=${NOTARY_PROFILE:-}
if [[ -n "$profile" && "$identity" == "-" ]]; then
    echo "Для нотариализации нужен SIGNING_IDENTITY (Developer ID Application)." >&2
    exit 1
fi
for proxy_script in setup-vps-proxy.sh remove-vps-proxy.sh; do
    bash -n "$resources_dir/$proxy_script"
    cp "$resources_dir/$proxy_script" "$app/Contents/Resources/"
done
bash "$repo_dir/scripts/bundle-proxy-clients.sh" "$app" "$build_root/proxy-clients"

/usr/bin/xcrun actool "$resources_dir/AppIcon.icon" --compile "$assets" --output-format human-readable-text \
    --output-partial-info-plist "$assets/icon-info.plist" --app-icon AppIcon \
    --include-all-app-icons --enable-on-demand-resources NO --development-region en \
    --target-device mac --minimum-deployment-target "$minimum_macos" --platform macosx
cp "$assets/AppIcon.icns" "$assets/Assets.car" "$app/Contents/Resources/"

/usr/bin/xcrun swiftc "${swift_flags[@]}" -O "$source_dir/"*.swift \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o "$app/Contents/MacOS/AntigravityProxy"
test_sources=()
for source in "$source_dir/"*.swift; do
    if [[ "${source##*/}" != ProxyLauncher.swift ]]; then test_sources+=("$source"); fi
done
/usr/bin/xcrun swiftc "${swift_flags[@]}" "${test_sources[@]}" "$repo_dir/Tests/"*.swift \
    -Xlinker -rpath -Xlinker "$build_root" -o "$build_dir/ProxyTransportTests"
ditto "$sdk/Sparkle.framework" "$build_root/Sparkle.framework"
"$build_dir/ProxyTransportTests"
mv -f "$build_dir/ProxyTransportTests" "$build_root/ProxyTransportTests"

if [[ "$identity" == "-" ]]; then
    /usr/bin/codesign --force --sign - "$app"
else
    base="$framework/Versions/B"
    for helper in "$base"/XPCServices/*.xpc "$base/Autoupdate" "$base/Updater.app" "$framework" "$app/Contents/Helpers/"*; do
        /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" "$helper"
    done
    /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" "$app"
fi
/usr/bin/codesign --verify --deep --strict "$app"
ln -s /Applications "$build_dir/payload/Applications"

image="$build_dir/Antigravity-Proxy.dmg"
/usr/bin/hdiutil create -quiet -volname "$app_name" -srcfolder "$build_dir/payload" \
    -fs HFS+ -format UDZO "$image"
if [[ "$identity" != "-" ]]; then
    /usr/bin/codesign --timestamp --sign "$identity" "$image"
    if [[ -n "$profile" ]]; then
        /usr/bin/xcrun notarytool submit "$image" --keychain-profile "$profile" --wait
        /usr/bin/xcrun stapler staple "$image"
        /usr/bin/xcrun stapler validate "$image"
    fi
fi
/usr/bin/hdiutil verify -quiet "$image"
mv -fh "$image" "$output"
printf 'DMG готов\n%s\n' "$output"

if [[ ${1-} == --install ]]; then
    install_dir=${ANTIGRAVITY_PROXY_INSTALL_DIR:-/Applications}
    install_stage=$(mktemp -d "$install_dir/.antigravity-proxy.XXXXXX")
    staged_app="$install_stage/$app_name.app"
    installed_app="$install_dir/$app_name.app"
    # Update the existing path so pinned shortcuts keep working after the rename.
    legacy_app="$install_dir/Antigravity Proxy.app"
    if [[ -e "$legacy_app" || -L "$legacy_app" ]]; then
        if [[ -e "$installed_app" || -L "$installed_app" ]]; then
            echo "Найдены обе копии лаунчера. Оставь одну перед обновлением." >&2
            exit 1
        fi
        installed_app="$legacy_app"
    fi
    /usr/bin/ditto "$app" "$staged_app"
    /usr/bin/codesign --verify --deep --strict "$staged_app"
    /usr/bin/xcrun swift -module-cache-path "$module_cache" "$repo_dir/scripts/install.swift" \
        "$staged_app" "$installed_app"
    printf 'Приложение установлено\n%s\nДля новой версии открой SH Gravity Proxy заново.\n' "$installed_app"
fi
