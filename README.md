# OtoLight

Macで再生中の音に合わせて、SwitchBotのフロアライトとテープライトの明るさをBluetoothで変えるmacOSアプリ。

```bash
./build.sh                       # 配布用の dist/OtoLight.zip を作る
```

```bash
swift test --parallel            # 擬似ランプを使ったテスト
```

画面を画像で確認するとき: `OTOLIGHT_SNAPSHOTS=<フォルダ> swift test --filter SnapshotTests`

動作の記録: `log stream --info --predicate 'subsystem == "app.otolight"'`

## 仕組み

- `SystemAudio`: Core Audioのプロセスタップで再生音を受け取る（マイクは使わない）
- `BeatLink`: DJソフトからAbleton LinkでBPMと拍を受け取る（`Vendor/README.md` に変更点）。`ClubPattern` が光り方を決める
- `FakeDJ`: テスト用の擬似djay。`OTOLIGHT_LINK_PORT=20909 swift run FakeDJ 128` で起動し、数字を入力するとテンポが変わる。番号の指定は必須（本物のdjayのテンポを変えないため）。OtoLightも同じ番号を付けて起動するとつながる
- `LevelAnalyzer`: 直近の強弱を0〜1に引き伸ばす。市販の曲は音量差が5dBほどしかなく、そのままでは明るいまま変わらない。元の値（dB）から切り出す範囲は手動でも決められる
- `LampLink`: 暗号化した明るさの命令を送る。CTR方式のランプには同時に2つまで送る（実機で1つだと毎秒8〜9回、2つで13〜16回）
- 明るさだけの命令（0x14）はランプがゆっくり変化させる。明るさ＋色の命令（0x12）はすぐ切り替わるので、こちらを標準にした
- `SwitchBotAccount`: ランプの暗号キーを取得する。非公開のAPIなので、SwitchBot側の変更で動かなくなることがある

通信手順は [pySwitchbot](https://github.com/sblibs/pySwitchbot)（MIT License）を参考にした。
