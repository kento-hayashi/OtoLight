#!/bin/zsh
# 配布用の OtoLight.zip を dist/ に作る（Apple SiliconとIntelの両対応）
set -euo pipefail
cd "${0:A:h}"

# 2種類のCPU向けを別フォルダで同時にビルドする。
# パスの置き換えは、作った人のユーザー名をアプリに残さないため。
build() {
  swift build -c release --product OtoLight --triple "$1-apple-macosx14.2" --scratch-path ".build/$1" \
    -Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xcxx "-ffile-prefix-map=$PWD=." > ".build/$1.log" 2>&1 || { cat ".build/$1.log"; return 1; }
}
mkdir -p .build
build arm64 & arm=$!
build x86_64 & intel=$!
wait $arm; wait $intel

app=dist/OtoLight/OtoLight.app
rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create .build/arm64/release/OtoLight .build/x86_64/release/OtoLight -output "$app/Contents/MacOS/OtoLight"
strip -S -x "$app/Contents/MacOS/OtoLight"
cp Packaging/Info.plist "$app/Contents/"
cp Packaging/pySwitchbot-LICENSE.txt "$app/Contents/Resources/"
cp Vendor/link/LICENSE.md "$app/Contents/Resources/AbletonLink-LICENSE.md"
cp Vendor/link/GNU-GPL-v2.0.md "$app/Contents/Resources/"
cp Vendor/asio/LICENSE_1_0.txt "$app/Contents/Resources/Asio-LICENSE.txt"
swift Packaging/icon.swift .build/OtoLight.iconset
iconutil -c icns .build/OtoLight.iconset -o "$app/Contents/Resources/OtoLight.icns"
cp Packaging/はじめにお読みください.txt dist/OtoLight/

# 簡易署名（証明書を使わないので、メールアドレスなどは入らない）
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto -c -k --norsrc --keepParent dist/OtoLight dist/OtoLight.zip
echo "できました: dist/OtoLight.zip"
