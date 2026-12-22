Ableton Link 4.1.1 (5ba907ae027a8c2ec8824463e37296dcefc5e9be) https://github.com/Ableton/link と、同梱のAsio。
ヘッダーとライセンスだけを置いている。

変更点は2つ（2026-12-23）。

1. `discovery/IpInterface.hpp` の `discoveryPort`: 環境変数 `OTOLIGHT_LINK_PORT` で通信の番号を変えられる。
   テストが、動いている本物のDJソフトのセッションに入ってテンポを変えてしまうのを防ぐ。
2. `link/Controller.hpp` の `initXForm`: 相手を必ず優先する。

Linkでは時計を長く動かしている側のテンポが優先される。OtoLightを先に起動するとdjayのテンポを
書き換えてしまうので、`OTOLIGHT_LISTEN_ONLY` のときは時計を24時間遅らせて始め、必ず相手を優先する。
