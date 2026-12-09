// SPDX-License-Identifier: GPL-3.0-or-later
#include "apple_keys.h"

#include "input/keymap_cardputer_zero.h"

namespace applehal {

namespace {

// USB HID keyboard usages (HID Usage Tables, page 0x07).
enum : uint16_t {
  kHidA = 0x04, kHidZ = 0x1D, kHid1 = 0x1E, kHid9 = 0x26, kHid0 = 0x27,
  kHidEnter = 0x28, kHidEsc = 0x29, kHidBackspace = 0x2A, kHidTab = 0x2B, kHidSpace = 0x2C,
  kHidMinus = 0x2D, kHidEqual = 0x2E, kHidLeftBracket = 0x2F, kHidRightBracket = 0x30,
  kHidBackslash = 0x31, kHidSemicolon = 0x33, kHidQuote = 0x34, kHidGrave = 0x35,
  kHidComma = 0x36, kHidPeriod = 0x37, kHidSlash = 0x38,
  kHidF1 = 0x3A, kHidF10 = 0x43, kHidF11 = 0x44, kHidF12 = 0x45,
  kHidHome = 0x4A, kHidPageUp = 0x4B, kHidDelete = 0x4C, kHidEnd = 0x4D, kHidPageDown = 0x4E,
  kHidRight = 0x4F, kHidLeft = 0x50, kHidDown = 0x51, kHidUp = 0x52, kHidKpEnter = 0x58,
  kHidLeftCtrl = 0xE0, kHidLeftShift = 0xE1, kHidLeftAlt = 0xE2,
  kHidRightCtrl = 0xE4, kHidRightShift = 0xE5, kHidRightAlt = 0xE6,
};

// The sym-layer code that types c, from the launcher's built-in table (as
// sdl_keys.cpp).
uint16_t symCode(char c) {
  static constexpr struct {
    char c;
    uint16_t code;
  } kSym[] = {
      {'`', 69}, {'~', 55}, {'[', 74}, {'{', 76}, {']', 75}, {'}', 77}, {'\\', 86}, {'|', 89},
      {';', 79}, {':', 80}, {'\'', 81}, {'"', 82}, {',', 90}, {'<', 83}, {'.', 91}, {'>', 85},
      {'/', 92}, {'?', 93},
  };
  for (const auto& k : kSym) {
    if (k.c == c) return k.code;
  }
  return 0;
}

}  // namespace

uint16_t evdevCode(uint16_t u, bool shift) {
  using namespace rc::zerokey;
  if (u >= kHidA && u <= kHidZ) {
    static constexpr uint16_t kLetters[] = {kA, kB, kC, kD, kE, kF, kG, kH, kI, kJ, kK, kL, kM,
                                            kN, kO, kP, kQ, kR, kS, kT, kU, kV, kW, kX, kY, kZ};
    return kLetters[u - kHidA];
  }
  if (u >= kHid1 && u <= kHid9) return uint16_t(k1 + (u - kHid1));
  if (u >= kHidF1 && u <= kHidF10) return uint16_t(kF1 + (u - kHidF1));
  switch (u) {
    case kHid0: return k0;
    case kHidMinus: return kMinus;
    case kHidEqual: return kEqual;
    case kHidSpace: return kSpace;
    case kHidEsc: return kEsc;
    case kHidEnter: return kEnter;
    case kHidKpEnter: return kKpEnter;
    case kHidTab: return kTab;
    case kHidBackspace: return kBackspace;
    case kHidDelete: return kDelete;
    case kHidUp: return kUp;
    case kHidDown: return kDown;
    case kHidLeft: return kLeft;
    case kHidRight: return kRight;
    case kHidHome: return kHome;
    case kHidEnd: return kEnd;
    case kHidPageUp: return kPageUp;
    case kHidPageDown: return kPageDown;
    case kHidF11: return kF11;
    case kHidF12: return kF12;
    case kHidLeftShift: return kLeftShift;
    case kHidRightShift: return kRightShift;
    case kHidLeftCtrl:
    case kHidRightCtrl: return kLeftCtrl;
    case kHidLeftAlt: return kFn;
    case kHidRightAlt: return kCompose;
    case kHidGrave: return symCode(shift ? '~' : '`');
    case kHidLeftBracket: return symCode(shift ? '{' : '[');
    case kHidRightBracket: return symCode(shift ? '}' : ']');
    case kHidBackslash: return symCode(shift ? '|' : '\\');
    case kHidSemicolon: return symCode(shift ? ':' : ';');
    case kHidQuote: return symCode(shift ? '"' : '\'');
    case kHidComma: return symCode(shift ? '<' : ',');
    case kHidPeriod: return symCode(shift ? '>' : '.');
    case kHidSlash: return symCode(shift ? '?' : '/');
    default: return 0;
  }
}

uint16_t AppleKeys::press(uint16_t hidUsage, bool shift) {
  if (down_.count(hidUsage)) return 0;  // a repeat: the keymap times its own
  const uint16_t code = evdevCode(hidUsage, shift);
  if (code) down_[hidUsage] = code;
  return code;
}

uint16_t AppleKeys::release(uint16_t hidUsage) {
  const auto it = down_.find(hidUsage);
  if (it == down_.end()) return 0;
  const uint16_t code = it->second;
  down_.erase(it);
  return code;
}

}  // namespace applehal
