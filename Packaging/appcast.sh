#!/bin/zsh
# 更新のお知らせ（appcast.xml）を署名付きで作る。秘密鍵は標準入力から受け取る。
#   Packaging/appcast.sh <build.shの出力先> <ダウンロード先のURL/> < 秘密鍵
set -euo pipefail
cd "${0:A:h}/.."
out=$1 url=$2
version=$(plutil -extract CFBundleShortVersionString raw "$out/OtoLight/OtoLight.app/Contents/Info.plist")

# CHANGELOG.md の「## 版」から次の見出しまでを、更新画面に出す
notes=$(awk -v v="$version" '/^## /{on = ($2 == v); next} on' CHANGELOG.md)
[[ -n ${notes//[[:space:]]/} ]] || { echo "CHANGELOG.md に「## $version」の説明がありません" >&2; exit 1; }

feed=$out/feed
rm -rf "${out:?}/feed"; mkdir -p "$feed"
# 前の版のファイルが途中に残っていても混ざらないよう、名前に版を入れる
cp "$out/OtoLight-update.zip" "$feed/OtoLight-$version.zip"
print -r -- "$notes" > "$feed/OtoLight-$version.md"
tools=(.build/artifacts/sparkle/Sparkle/bin .build/*/artifacts/sparkle/Sparkle/bin(N))
for t in $tools; do [[ -x $t/generate_appcast ]] && break; done
"$t/generate_appcast" --ed-key-file - --embed-release-notes --maximum-deltas 0 --download-url-prefix "$url" "$feed"
grep -q 'sparkle:edSignature=' "$feed/appcast.xml" || { echo "署名が入っていません" >&2; exit 1; }
