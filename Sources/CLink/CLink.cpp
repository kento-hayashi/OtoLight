#include "CLink.h"
#include <ableton/Link.hpp>

using ableton::Link;

extern "C" {
void *clink_create(double bpm) { return new Link(bpm); }
void clink_destroy(void *link) { delete static_cast<Link *>(link); }
void clink_enable(void *link, bool enabled) { static_cast<Link *>(link)->enable(enabled); }

CLinkState clink_state(void *link, double quantum) {
  auto &l = *static_cast<Link *>(link);
  const auto now = l.clock().micros();
  const auto state = l.captureAppSessionState();
  return {l.numPeers(), state.tempo(), state.beatAtTime(now, quantum), now.count() / 1e6};
}
}
