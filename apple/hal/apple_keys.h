// SPDX-License-Identifier: GPL-3.0-or-later
// Hardware keys (UIKey.keyCode, a USB HID usage) as the evdev codes the
// CardputerZero's kernel sends, for rc::CardputerZeroKeys: as the simulator's
// src/hal/linux_sim/sdl_keys, US layout, Option as Fn and right Option as
// Compose. Plain C++ so the host test can build it.
#pragma once

#include <cstdint>
#include <unordered_map>

namespace applehal {

// The evdev code for a HID usage (US layout), or 0.
uint16_t evdevCode(uint16_t hidUsage, bool shift);

// Pairs each release with the code its press sent (shift may have changed in
// between). Main thread only.
class AppleKeys {
 public:
  // The code to send for a press or release, or 0 for none.
  uint16_t press(uint16_t hidUsage, bool shift);
  uint16_t release(uint16_t hidUsage);
  // Codes still down, for when the window loses the keyboard; then clears.
  template <typename F>
  void releaseAll(F&& sendUp) {
    for (const auto& [usage, code] : down_) sendUp(code);
    down_.clear();
  }

 private:
  std::unordered_map<uint16_t, uint16_t> down_;
};

}  // namespace applehal
