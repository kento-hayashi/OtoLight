#!/bin/zsh
# 自動アップデートの準備。リポジトリの持ち主が、最初に1度だけ自分のターミナルで実行する。
# 作った秘密の値は画面に出さず、GitHubのSecretsに登録する。すでにあるものは作り直さない。
set -euo pipefail
umask 077
cd "${0:A:h}/.."

repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
releases=${repo}-releases  # 更新ファイルだけを置く、公開のリポジトリ
gh repo view "$releases" --json name > /dev/null
echo "登録先: $repo（配布は $releases）"
have=$(gh secret list --repo "$repo" --json name --jq '.[].name')
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. 更新ファイルの署名鍵。元の鍵はこのMacのキーチェーンに残る。
#    なくすと、配ったアプリは自動更新できなくなる。
keys=.build/artifacts/sparkle/Sparkle/bin/generate_keys
[[ -x $keys ]] || swift package resolve
"$keys" --account app.otolight > /dev/null
"$keys" --account app.otolight -p > "$tmp/public"
if [[ -f Packaging/update-public-key.txt ]] && ! cmp -s "$tmp/public" Packaging/update-public-key.txt; then
  echo "このMacの鍵が、配布中のアプリの公開鍵と違います。元の鍵があるMacで実行してください。" >&2; exit 1
fi
if ! grep -qx SPARKLE_PRIVATE_KEY <<< "$have"; then
  "$keys" --account app.otolight -x "$tmp/private" > /dev/null
  gh secret set SPARKLE_PRIVATE_KEY --repo "$repo" < "$tmp/private"
fi
install -m 644 "$tmp/public" Packaging/update-public-key.txt

# 2. アプリの署名に使う自作の証明書（名前やメールアドレスは入れない）
if ! grep -qx SIGN_CERTIFICATE <<< "$have"; then
  cat > "$tmp/cert.cnf" <<'CNF'
[req]
distinguished_name=dn
x509_extensions=v3
prompt=no
[dn]
CN=OtoLight
[v3]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
  /usr/bin/openssl rand -hex 24 > "$tmp/password"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$tmp/cert.cnf" -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -out "$tmp/cert.p12" -passout "file:$tmp/password"
  gh secret set SIGN_CERTIFICATE_PASSWORD --repo "$repo" < "$tmp/password"
  base64 -i "$tmp/cert.p12" | gh secret set SIGN_CERTIFICATE --repo "$repo"
fi

# 3. 配布用リポジトリにだけ書き込める鍵
if ! grep -qx RELEASES_DEPLOY_KEY <<< "$have"; then
  ssh-keygen -q -t ed25519 -N "" -C "OtoLight release" -f "$tmp/deploy"
  gh repo deploy-key add "$tmp/deploy.pub" --repo "$releases" --title "OtoLight release" --allow-write
  gh secret set RELEASES_DEPLOY_KEY --repo "$repo" < "$tmp/deploy"
fi

echo "準備できました。Packaging/update-public-key.txt をコミットしてください。"
