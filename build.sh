#!/bin/zsh
# 配布用の OtoLight.zip を dist/ に作る（Apple SiliconとIntelの両対応）
set -euo pipefail
cd "${0:A:h}"

# 2種類のCPU向けを別フォルダで同時にビルドする。
# パスの置き換えは、作った人のユーザー名をアプリに残さないため。
build() {
  nice swift build -c release --product OtoLight --triple "$1-apple-macosx14.2" --scratch-path ".build/$1" \
    -Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xcxx "-ffile-prefix-map=$PWD=." > ".build/$1.log" 2>&1 || { cat ".build/$1.log"; return 1; }
}
mkdir -p .build
build arm64 & arm=$!
build x86_64 & intel=$!
wait $arm; wait $intel

# 起動中のアプリを上書きしないよう、別の場所に作れるようにする: OUT=dist-next ./build.sh
out=${OUT:-dist}
app=$out/OtoLight/OtoLight.app
rm -rf "${out:?}/OtoLight" "$out/OtoLight.zip" "$out/OtoLight-update.zip"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
lipo -create .build/arm64/release/OtoLight .build/x86_64/release/OtoLight -output "$app/Contents/MacOS/OtoLight"
strip -S -x "$app/Contents/MacOS/OtoLight"
cp Packaging/Info.plist "$app/Contents/"

# 自動更新（Sparkle）。XPCServicesはサンドボックスのアプリ用、ヘッダーは開発用なので入れない
sparkle=.build/arm64/artifacts/sparkle/Sparkle
ditto "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
for part in XPCServices Headers PrivateHeaders Modules; do
  rm -rf "$app/Contents/Frameworks/Sparkle.framework/$part" "$app/Contents/Frameworks/Sparkle.framework/Versions/B/$part"
done
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
# 新しい版かどうかはCFBundleVersionで決まる。表示用の版とそろえる
plist=$app/Contents/Info.plist
plutil -replace CFBundleVersion -string "$(plutil -extract CFBundleShortVersionString raw "$plist")" "$plist"
# 公開鍵がなければ、更新機能のないアプリになる
if [[ -f Packaging/update-public-key.txt ]]; then
  plutil -insert SUPublicEDKey -string "$(<Packaging/update-public-key.txt)" "$plist"
else
  echo "注意: 公開鍵がないので、自動更新は動きません（Packaging/setup-release.sh）"
fi
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp Packaging/pySwitchbot-LICENSE.txt "$app/Contents/Resources/"
cp Vendor/link/LICENSE.md "$app/Contents/Resources/AbletonLink-LICENSE.md"
cp Vendor/link/GNU-GPL-v2.0.md "$app/Contents/Resources/"
cp Vendor/asio/LICENSE_1_0.txt "$app/Contents/Resources/Asio-LICENSE.txt"
swift Packaging/icon.swift .build/OtoLight.iconset
iconutil -c icns .build/OtoLight.iconset -o "$app/Contents/Resources/OtoLight.icns"
cp Packaging/はじめにお読みください.txt "$out/OtoLight/"

Packaging/sign.sh "$app"
# 初めて渡すとき用（説明書つき）と、自動更新用（アプリだけ）
ditto -c -k --norsrc --keepParent "$out/OtoLight" "$out/OtoLight.zip"
ditto -c -k --norsrc --keepParent "$app" "$out/OtoLight-update.zip"
echo "できました: $out/OtoLight.zip"
