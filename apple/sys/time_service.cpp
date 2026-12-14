// SPDX-License-Identifier: GPL-3.0-or-later
// The clock and the zone are the system's (Settings > General > Date & Time):
// no SNTP, GPS or RTC, and no TZ of our own, so localtime follows the phone
// as it travels. Stands in for linux/replace's, which applies the saved zone.
#include "app/time_service.h"

#include <Arduino.h>

#include <cstdlib>
#include <ctime>

namespace rc::timesvc {

void start(const Settings&) {
  unsetenv("TZ");
  tzset();
  Serial.println("[time] system clock and zone");
}

void restartNtp() {}

// iOS changes the zone under us (travel, Settings); pick it up again.
void settingsChanged() { tzset(); }

Snapshot snapshot() {
  const time_t now = time(nullptr);
  struct tm lt {};
  localtime_r(&now, &lt);
  const std::string zone = lt.tm_zone ? lt.tm_zone : "";
  return {"none", "system", zone, zone, ""};
}

}  // namespace rc::timesvc
