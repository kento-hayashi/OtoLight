// 擬似djay。使い方: FakeDJ <BPM>。標準入力に数字を書くとテンポを変え、入力が閉じると終わる。
// 0.1秒ごとに「テンポ 拍 時刻 相手の数」を出す。
#include <ableton/Link.hpp>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <thread>

int main(int argc, char **argv) {
  // 本物のDJソフトと同じ通信に入ると、その場のテンポを変えてしまう
  if (!std::getenv("OTOLIGHT_LINK_PORT")) {
    std::fputs("本物のdjayに影響しないよう、OTOLIGHT_LINK_PORT=20909 のように別の番号を指定してください。\n", stderr);
    return 1;
  }
  ableton::Link link(argc > 1 ? std::stod(argv[1]) : 128);
  link.enable(true);
  std::atomic<bool> running{true};
  std::thread printer([&] {
    while (running) {
      const auto now = link.clock().micros();
      const auto state = link.captureAppSessionState();
      std::printf("%f %f %f %zu\n", state.tempo(), state.beatAtTime(now, 4), now.count() / 1e6, link.numPeers());
      std::fflush(stdout);
      std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
  });
  double bpm;
  while (std::cin >> bpm) {
    auto state = link.captureAppSessionState();
    state.setTempo(bpm, link.clock().micros());
    link.commitAppSessionState(state);
  }
  running = false;
  printer.join();
}
