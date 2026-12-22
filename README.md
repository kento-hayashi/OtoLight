# OtoLight

Macで再生中の音に合わせて、SwitchBotのフロアライトとテープライトの明るさをBluetoothで変えるmacOSアプリ。

```bash
./build.sh                       # 配布用の dist/OtoLight.zip を作る
```

```bash
swift test --parallel            # 擬似ランプを使ったテスト
```

画面を画像で確認するとき: `OTOLIGHT_SNAPSHOTS=<フォルダ> swift test --filter SnapshotTests`

本物のランプや音に触れずに画面だけ動かすとき: `defaults write app.otolight preview idle`（または `running`）。戻すには `defaults delete app.otolight preview`

動作の記録: `log stream --info --predicate 'subsystem == "app.otolight"'`

## 新しい版を配る

1. `Packaging/Info.plist` の `CFBundleShortVersionString` を上げ、`CHANGELOG.md` の一番上に同じ版の説明を足す
2. 手元で `swift test --parallel` を通す。ランプの時間精度を測る3件は、GitHubの仮想マシンでは時計が粗くて測れず、ここでしか確かめられない
3. `main` にマージしてpushする

あとは `.github/workflows/release.yml` がテスト・ビルド・署名をして、[Releases](https://github.com/kento-hayashi/OtoLight/releases/latest)に出す。初めて渡す人には、そこの `OtoLight.zip` を渡す。友達のアプリは、起動時と1時間ごとに新しい版を探す。テストが落ちたときと、版を上げていないときは配らない。

最初の1度だけ、リポジトリの持ち主が準備する。次のコマンドが鍵と証明書を作り、GitHubのSecretsに登録する（値は画面に出ない）:

```bash
Packaging/setup-release.sh
```

できた `Packaging/update-public-key.txt` はコミットする。これがないと、更新機能のないアプリになる。

## 仕組み

- `Updates`: 新しい版の確認と入れ替え（[Sparkle](https://sparkle-project.org)）。ランプを動かしている間は画面を出さず、右上のボタンだけにする

- `SystemAudio`: Core Audioのプロセスタップで再生音を受け取る（マイクは使わない）
- `BeatLink`: DJソフトからAbleton LinkでBPMと拍を受け取る（`Vendor/README.md` に変更点）。`ClubPattern` が光り方を決める
- `FakeDJ`: テスト用の擬似djay。`OTOLIGHT_LINK_PORT=20909 swift run FakeDJ 128` で起動し、数字を入力するとテンポが変わる。番号の指定は必須（本物のdjayのテンポを変えないため）。OtoLightも同じ番号を付けて起動するとつながる
- `LevelAnalyzer`: 直近の強弱を0〜1に引き伸ばす。市販の曲は音量差が5dBほどしかなく、そのままでは明るいまま変わらない。元の値（dB）から切り出す範囲は手動でも決められる
- `LampLink`: 暗号化した明るさの命令を送る。CTR方式のランプには同時に2つまで送る（実機で1つだと毎秒8〜9回、2つで13〜16回）
- 明るさだけの命令（0x14）はランプがゆっくり変化させる。明るさ＋色の命令（0x12）はすぐ切り替わるので、こちらを標準にした
- `SwitchBotAccount`: ランプの暗号キーを取得する。非公開のAPIなので、SwitchBot側の変更で動かなくなることがある

通信手順は [pySwitchbot](https://github.com/sblibs/pySwitchbot)（MIT License）を参考にした。

## ライセンス

GPLv2以降（[LICENSE](LICENSE)）。Ableton Link（GPLv2以降）を組み込んでいるため。
同梱しているもののライセンス: Ableton Link（GPLv2以降）、Asio（Boost Software License 1.0）、Sparkle（MIT）。
