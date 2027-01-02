#!/bin/bash
# Publish only from the public checkout. Never push the private development history.
set -euo pipefail
cd "$(dirname "$0")"
repo=Shosetsu01/sh-gravity-proxy
# The Sparkle Keychain account predates the repository rename. Keep it for installed clients.
account=sh-antigravity-proxy
die() { echo "$*" >&2; exit 1; }
[[ $# == 1 ]] || die 'Usage: ./release.sh 1.12.0'
version=$1
tag="v$version"
for tool in git gh python3 gitleaks; do command -v "$tool" >/dev/null || die "Missing $tool"; done
[[ $(git branch --show-current) == main && -z $(git status --porcelain) ]] || die 'Commit changes on a clean main branch first.'
case $(git remote get-url --push origin) in
    "git@github.com:$repo.git"|"https://github.com/$repo.git"|"https://github.com/$repo") ;;
    *) die "Use the public checkout of $repo" ;;
esac
remote=$(git ls-remote origin refs/heads/main | cut -f1)
git merge-base --is-ancestor "$remote" HEAD || die 'Update main before publishing.'
latest=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
mkdir -p .build.noindex dist
lock=.build.noindex/releasing
mkdir "$lock" || die 'A release is already in progress.'
sdk=
cleanup() {
    if [[ -n $sdk ]]; then rm -rf -- "$sdk"; fi
    rmdir "$lock"
}
trap cleanup EXIT
sdk=$(bash scripts/sparkle.sh)
key=$("$sdk/bin/generate_keys" --account "$account" -p)
[[ $key == "$(plutil -extract SUPublicEDKey raw Resources/Info.plist)" ]] || die 'Signing key mismatch'
python3 scripts/release-version.py "$version" "${latest#v}"
[[ -z $(git ls-remote origin "refs/tags/$tag") ]] || die 'Tag already exists'
file="Antigravity-Proxy-$version.dmg"
prefix="https://github.com/$repo/releases/download/$tag/"
for doc in README.md README.en.md; do
    grep -Fq "$prefix$file)" "$doc" && grep -Fq "$prefix$file.sha256)" "$doc" || die "Check $doc"
done
if ! git diff --quiet -- Resources/Info.plist README.md README.en.md; then
    git commit -m "Prepare release $version" -- Resources/Info.plist README.md README.en.md
fi
commit=$(git rev-parse HEAD)
git diff --check "$remote" HEAD
gitleaks git --log-opts=--all --redact --no-banner .
bash Tests/test_vps_scripts.sh
./build.sh
python3 Tests/test_proxy_transport.py --chromium --ssh --layout
bash Tests/test_image.sh
bash Tests/test_update.sh
[[ $(git rev-parse HEAD) == "$commit" && -z $(git status --porcelain) ]] || die 'Checkout changed during testing.'
out=$(mktemp -d "$PWD/dist/$tag.XXXXXX")
cp dist/Antigravity-Proxy.dmg "$out/$file"
"$sdk/bin/generate_appcast" --account "$account" --download-url-prefix "$prefix" "$out"
"$sdk/bin/sign_update" --account "$account" --verify "$out/appcast.xml"
grep -Fq "$prefix$file" "$out/appcast.xml" || die 'Unexpected appcast URL'
signature=$(python3 -c 'import sys, xml.etree.ElementTree as ET
print(ET.parse(sys.argv[1]).find("./channel/item/enclosure").attrib["{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature"])' "$out/appcast.xml")
"$sdk/bin/sign_update" --account "$account" --verify "$out/$file" "$signature"
(cd "$out" && shasum -a 256 "$file" > "$file.sha256")
echo "Verified release files: $out"
notes=(--generate-notes)
if [[ -f "docs/releases/$version.md" ]]; then notes=(--notes-file "docs/releases/$version.md"); fi
git push origin "$commit:refs/heads/main"
gh release create "$tag" --repo "$repo" --draft --target "$commit" --title "$(plutil -extract CFBundleName raw Resources/Info.plist) $version" \
    "${notes[@]}" "$out/$file" "$out/$file.sha256" "$out/appcast.xml"
id=$(gh release view "$tag" --repo "$repo" --json databaseId --jq .databaseId)
for asset in "$file" "$file.sha256" appcast.xml; do
    expected=$(shasum -a 256 "$out/$asset" | cut -d' ' -f1)
    digest=$(gh api "repos/$repo/releases/$id" --jq ".assets[] | select(.name == \"$asset\") | .digest")
    [[ $digest == "sha256:$expected" ]] || die "GitHub digest mismatch: $asset. Release left in draft."
done
gh release edit "$tag" --repo "$repo" --draft=false --latest
gh release view "$tag" --repo "$repo" --json url --jq .url
