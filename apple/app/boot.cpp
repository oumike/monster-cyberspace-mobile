// SPDX-License-Identifier: GPL-3.0-or-later
// The app's start, in place of src/main.cpp and linux/replace/main.cpp: the
// same setup() steps (no NVS migration or OTA), run once from the view
// controller when the first layout gives the panel its size. UIKit keeps
// the main thread; the UI task runs on its own (ui::start).
#include <Arduino.h>

#include <atomic>

#include "app/app_state.h"
#include "app/time_service.h"
#include "app/ui_task.h"
#include "apple_hal.h"
#include "chat/chat_source.h"
#include "core_version.h"
#include "feature_flags.h"
#include "hal/board.h"
#include "store/backup_store.h"
#include "store/locked_feed.h"
#if RC_FEAT_MASCOT
#include "store/mascot_store.h"
#endif
#include "store/settings.h"

using namespace rc;

namespace applehal {

namespace {
std::atomic<bool> started{false};
}

bool booted() { return started.load(); }

void boot() {
  if (started.exchange(true)) return;
  Serial.begin(115200);
  Serial.printf("[boot] Monster for Cyberspace %s on %s\n", RC_VERSION, board::name());
  board::begin();
  backupstore::begin();
  settings::load(app().cfg);
#if RC_FEAT_ENTRIES
  lockedFeed().with([](FeedState& s) { s.unreadFilter = app().cfg.unreadFilter; });
#endif
#if RC_FEAT_MASCOT
  mascotstore::load(app().mascot);
#endif
  timesvc::start(app().cfg);
  // The demo build (RC_FAKE_API) has no network.
  startChatSource(app().cfg);
  ui::start();
  Serial.println("[boot] setup done");
}

}  // namespace applehal
