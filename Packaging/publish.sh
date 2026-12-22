#!/bin/zsh
# 配布用リポジトリに更新ファイルを置く: Packaging/publish.sh <build.shの出力先> <配布用リポジトリのURL>
set -euo pipefail
cd "${0:A:h}/.."
out=${1:A} remote=$2
version=$(plutil -extract CFBundleShortVersionString raw "$out/OtoLight/OtoLight.app/Contents/Info.plist")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git clone -q --depth 1 "$remote" "$tmp/site"
cp "$out/OtoLight.zip" "$out/feed/OtoLight-$version.zip" "$out/feed/appcast.xml" "$tmp/site/"
cd "$tmp/site"
git add -A
git diff --cached --quiet && { echo "変更なし"; exit 0; }
git -c user.name="OtoLight" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" commit -q -m "OtoLight $version"
git push -q origin HEAD
