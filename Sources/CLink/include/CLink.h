// Ableton Link（C++）をSwiftから使うための窓口。
#pragma once
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  uint64_t peers;
  double tempo;  // BPM
  double beat;   // `time` での拍の位置。小数部が拍の中の位置
  double time;   // 秒。ProcessInfo.systemUptime と同じ時計
} CLinkState;

void *clink_create(double bpm);
void clink_destroy(void *link);
void clink_enable(void *link, bool enabled);
CLinkState clink_state(void *link, double quantum);

#ifdef __cplusplus
}
#endif
