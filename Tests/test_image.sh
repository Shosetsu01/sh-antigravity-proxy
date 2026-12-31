#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
image=dist/Antigravity-Proxy.dmg
mount=$(mktemp -d "$PWD/.build.noindex/mounted.XXXXXX")
hdiutil verify -quiet "$image"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image"
trap 'hdiutil detach "$mount"' EXIT
app="$mount/Antigravity Proxy.app"
codesign --verify --deep --strict "$app"
test -s "$app/Contents/Resources/AppIcon.icns"
cmp Resources/Info.plist "$app/Contents/Info.plist"
for script in setup-vps-proxy.sh remove-vps-proxy.sh; do
    cmp "Resources/$script" "$app/Contents/Resources/$script"
done
cmp LICENSE "$app/Contents/Resources/LICENSE.txt"
test -s "$app/Contents/Resources/Sparkle-LICENSE.txt"
gitleaks dir --redact --no-banner "$app"
python3 Tests/test_bundle.py "$app"
