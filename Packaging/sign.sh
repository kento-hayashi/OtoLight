#!/bin/zsh
# アプリに内側から順に署名する: Packaging/sign.sh <OtoLight.app>
# SIGN_IDENTITY がなければ簡易署名。同じ証明書で署名し続けると、更新してもmacOSの許可が残る。
set -euo pipefail
app=$1
id=${SIGN_IDENTITY:--}
args=(--force --sign "$id" --timestamp=none)
[[ -n ${SIGN_KEYCHAIN:-} ]] && args+=(--keychain "$SIGN_KEYCHAIN")
sparkle=$app/Contents/Frameworks/Sparkle.framework
codesign $args "$sparkle/Versions/B/Autoupdate"
codesign $args "$sparkle/Versions/B/Updater.app"
codesign $args "$sparkle"
codesign $args "$app"
codesign --verify --deep --strict "$app"
