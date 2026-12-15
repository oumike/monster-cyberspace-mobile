// SPDX-License-Identifier: GPL-3.0-or-later
// Where the UIKit side (main thread: the view, touches, keys, battery) and
// the board:: implementation (the app's UI thread) meet. Everything here is
// thread-safe. The panel is the view's safe area in device pixels over the
// zoom, as in the CardputerZero simulator's desktop window (ui/window_fit.h).
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "input/key_event.h"

namespace applehal {

// ---- main thread -> HAL ----

// The area the panel may fill, in device pixels, and the screen's scale
// (device pixels per point). Called on every layout.
void setDrawable(int widthPx, int heightPx, float screenScale);
// A finger (or the mouse's left button) at a point in device pixels,
// relative to the drawable's top left corner.
void touchDown(int xPx, int yPx);
void touchMove(int xPx, int yPx);
void touchUp();
// A hardware key, as a Linux evdev code (apple_keys.h). down: pressed.
void key(uint16_t evdevCode, bool down);
// Up (negative) or Down (positive) key presses from a wheel or trackpad.
void scroll(int steps);
// The secondary (right) mouse button: the screen's Options.
void secondaryClick();
// A hardware keyboard is connected (always true on the Mac).
void setHardwareKeyboard(bool present);
// The pointer is a mouse (the Mac): no edge swipes.
void setPointerIsMouse(bool mouse);
// Battery, from UIDevice: percent (-1 unknown) and on external power.
void setBattery(int percent, bool charging);
// Called on the main thread when the app asks for a buzz; null: no motor.
void setHapticHandler(void (*buzz)(int ms));
// Typing through the system's keyboard, dictation or a password manager
// (board::systemKeyboard): text for the focused field, Backspaces, Enter.
void typeText(const std::u32string& text);
void typeBackspace(int count);
void typeEnter();
// A password manager's fill (or typing) into the login form's field `field`
// (0 email, 1 password): the field's whole text becomes `text`.
void fillField(uint8_t field, const std::u32string& text);
// The focused field's edits from the system's text editing
// (board::systemTextEdit), in code points: text[start, end) becomes `with`,
// then the selection runs from anchor to cursor.
void editText(size_t start, size_t end, const std::u32string& with, size_t anchor, size_t cursor);
void setSelection(size_t anchor, size_t cursor);

// ---- HAL -> main thread ----

struct Frame {
  int w = 0, h = 0;            // the panel, in its own pixels
  int zoom = 1;                // device pixels per panel pixel
  int offX = 0, offY = 0;      // the panel's top left in the drawable, device pixels
  uint8_t level = 255;         // brightness: 0 black .. 255 full
  std::vector<uint32_t> bgrx;  // w * h pixels, 0x00RRGGBB
};
// Copies the newest frame into out when it, the brightness or the placement
// changed since the last call. False: nothing new.
bool takeFrame(Frame& out);

// What the UI wants typed (board::textField, board::showSystemKeyboard):
// the focused field's kind, and its latest request to show or hide the
// keyboard, numbered so each request is seen once.
struct TextWant {
  rc::TextKind kind = rc::TextKind::None;
  bool show = false;
  uint32_t serial = 0;
  bool login = false;       // the login form is up
  uint32_t loginSerial = 0;  // counts the times it opened
};
TextWant textWant();
// The email the login form opened with (its loginSerial's).
std::u32string loginEmail();

// The focused field as the UI last showed it (board::textState).
struct TextState {
  bool field = false;  // a field the system edits as a whole has focus
  std::u32string text;
  size_t cursor = 0, anchor = 0;
  bool multiline = false;
  uint32_t holds = 0;    // long presses on a field so far
  bool settled = false;  // every edit and key sent so far is in it
};
TextState textState();

// Starts the app (src/main.cpp's steps) once the first drawable size is
// known. Main thread, once. booted: it has.
void boot();
bool booted();

// Notifications (apple/app/notify.mm). setAppActive: the app is in front, so
// its own banners show alerts and iOS's don't. registerRefresh: at launch,
// the background refresh's handler; scheduleRefresh: asks iOS for the next
// one, when the app leaves the screen. Main thread.
void setAppActive(bool active);
void registerRefresh();
void scheduleRefresh();

}  // namespace applehal
