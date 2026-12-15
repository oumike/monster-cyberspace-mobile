// SPDX-License-Identifier: GPL-3.0-or-later
// The board behind src/hal/board.h on iPhone, iPad and the Mac (Catalyst).
// The UI is the one the CardputerZero's desktop window and the Tab5 draw: a
// touch panel the size of the view's safe area, with a hardware keyboard
// when one is connected, read through lib/core's CardputerZero keymap (keys
// arrive as evdev codes, apple_keys.h). Plain C++: UIKit stays in apple/app.
#if defined(BOARD_APPLE)

#include <FS.h>
#include <TargetConditionals.h>
#include <Preferences.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>

#include "app/app_state.h"
#include "apple_hal.h"
#include "hal/board.h"
#include "input/keymap_cardputer_zero.h"
#include "screens/router.h"
#include "ui/volume.h"
#include "ui/window_fit.h"
#include "util/utf8.h"

namespace {

namespace wf = rc::winfit;

// The smallest panel: the CardputerZero's LCD, which every screen fits.
constexpr int kMinPanelW = 320;
constexpr int kMinPanelH = 170;
// Auto's goal: a panel about this size, so the text isn't point-sized.
constexpr int kAutoPanelW = 480;
constexpr int kAutoPanelH = 270;
constexpr int kAutoMaxPoints = 3;
constexpr uint32_t kResizeEveryMs = 50;

const auto started = std::chrono::steady_clock::now();

uint32_t nowMs() {
  return uint32_t(std::chrono::duration_cast<std::chrono::milliseconds>(
                      std::chrono::steady_clock::now() - started)
                      .count());
}

// ---- the panel and its frame ----

std::mutex frameMu;  // guards everything down to `changed`
int drawW = 1, drawH = 1;
float screenScale = 1;
uint8_t zoomSetting = wf::kZoomAuto;
int curW = kMinPanelW, curH = kMinPanelH, curZoom = 1;
std::vector<uint16_t> shown;
uint8_t level = 255;
bool lit = true, asleep = false;
bool changed = true;      // takeFrame has something new
uint32_t lastApplied = 0;  // UI thread's last resize

struct Fit {
  int w, h, zoom, offX, offY;
};

// frameMu held. Auto: the biggest zoom that leaves a panel of at least
// kAutoPanelW x kAutoPanelH, between one and kAutoMaxPoints points per panel
// pixel. A set zoom: that many points per panel pixel. Either drops until the
// panel is at least the LCD's size.
Fit fitNow() {
  int z;
  if (zoomSetting == wf::kZoomAuto) {
    const int onePoint = std::max(1, int(std::lround(screenScale)));
    z = std::max(onePoint, std::min(onePoint * kAutoMaxPoints,
                                     std::min(drawW / kAutoPanelW, drawH / kAutoPanelH)));
  } else {
    z = int(std::lround(zoomSetting * screenScale));
  }
  if (z < 1) z = 1;
  while (z > 1 && (drawW / z < kMinPanelW || drawH / z < kMinPanelH)) --z;
  Fit f{std::max(1, drawW / z), std::max(1, drawH / z), z, 0, 0};
  f.offX = (drawW - f.w * z) / 2;
  f.offY = (drawH - f.h * z) / 2;
  return f;
}

// frameMu held.
void applyFit(const Fit& f) {
  curW = f.w;
  curH = f.h;
  curZoom = f.zoom;
  shown.assign(size_t(curW) * curH, 0);
  changed = true;
}

// ---- touch ----

std::atomic<int> touchX{0}, touchY{0}, pressX{0}, pressY{0};
std::atomic<bool> touchHeld{false};
std::atomic<uint32_t> pressSerial{0};
uint32_t seenSerial = 0;  // UI thread
bool pressOnPanel = false;  // UI thread

// Device pixels to panel pixels, clamped; false if outside the panel.
bool toPanel(const Fit& f, int x, int y, int16_t& px, int16_t& py) {
  const int cx = (x - f.offX) / f.zoom, cy = (y - f.offY) / f.zoom;
  const bool inside = x >= f.offX && y >= f.offY && cx < f.w && cy < f.h;
  px = int16_t(std::clamp(cx, 0, f.w - 1));
  py = int16_t(std::clamp(cy, 0, f.h - 1));
  return inside;
}

// ---- keys ----

std::mutex keyMu;
std::deque<rc::ZeroKeyIn> keyQueue;
std::deque<rc::KeyEvent> actionQueue;  // from the mouse: wheel, right click
rc::CardputerZeroKeys keys;            // UI thread only

std::atomic<bool> hardwareKeyboard{false};
std::atomic<bool> mousePointer{false};
std::atomic<int> batteryPct{-1};
std::atomic<bool> charging{false};
std::atomic<void (*)(int)> hapticHandler{nullptr};
std::atomic<rc::TextKind> fieldKind{rc::TextKind::None};
std::atomic<uint64_t> keyboardAsk{0};  // the serial << 1 | show
std::atomic<bool> loginUp{false};
std::atomic<uint32_t> loginSerial{0};
std::mutex loginMu;
std::u32string loginEmailText;  // loginMu

// Actions queued and taken (keyMu): a text state published with every one
// taken is settled.
uint64_t actionsQueued = 0, actionsTaken = 0;

// Room for a long paste, a Char each.
void pushAction(const rc::KeyEvent& e) {
  if (actionQueue.size() >= 16384) return;
  actionQueue.push_back(e);
  ++actionsQueued;
}

std::mutex textMu;
applehal::TextState shownText;  // textMu
uint64_t shownTaken = 0;        // textMu: actionsTaken when shownText was published

rc::KeyEvent selectionEvent(size_t anchor, size_t cursor) {
  rc::KeyEvent e{rc::Action::SetSelection};
  e.anchor = int16_t(std::min<size_t>(anchor, INT16_MAX));
  e.index = int16_t(std::min<size_t>(cursor, INT16_MAX));
  return e;
}

}  // namespace

// The sound, in audio_apple.mm.
namespace applehal {
void playTone(int freqHz, int ms, uint8_t volumePct);
// Runs fn(arg) on the main thread, asynchronously (app/dispatch.mm).
void onMain(void (*fn)(int), int arg);
}  // namespace applehal

namespace applehal {

void setDrawable(int widthPx, int heightPx, float scale) {
  std::lock_guard<std::mutex> lock(frameMu);
  drawW = std::max(1, widthPx);
  drawH = std::max(1, heightPx);
  screenScale = scale > 0 ? scale : 1;
  changed = true;  // the placement may have moved
}

void touchDown(int x, int y) {
  touchX = x;
  touchY = y;
  pressX = x;
  pressY = y;
  touchHeld = true;
  ++pressSerial;
}

void touchMove(int x, int y) {
  touchX = x;
  touchY = y;
}

void touchUp() { touchHeld = false; }

void key(uint16_t code, bool down) {
  if (!code) return;
  std::lock_guard<std::mutex> lock(keyMu);
  if (keyQueue.size() < 128) keyQueue.push_back(rc::ZeroKeyIn{code, uint8_t(down ? 1 : 0), nowMs(), 0});
}

void scroll(int steps) {
  std::lock_guard<std::mutex> lock(keyMu);
  const rc::Action a = steps < 0 ? rc::Action::Up : rc::Action::Down;
  for (int i = 0, n = std::abs(steps); i < n && actionQueue.size() < 64; ++i) pushAction(rc::KeyEvent{a});
}

void secondaryClick() {
  std::lock_guard<std::mutex> lock(keyMu);
  if (actionQueue.size() < 64) pushAction(rc::KeyEvent{rc::Action::Options});
}

void setHardwareKeyboard(bool present) { hardwareKeyboard = present; }
void setPointerIsMouse(bool mouse) { mousePointer = mouse; }

void setBattery(int percent, bool isCharging) {
  batteryPct = percent;
  charging = isCharging;
}

void setHapticHandler(void (*buzz)(int)) { hapticHandler = buzz; }

void typeText(const std::u32string& text) {
  std::lock_guard<std::mutex> lock(keyMu);
  for (const char32_t c : text) {
    rc::KeyEvent e{rc::Action::Char};
    e.ch = c;
    pushAction(e);
  }
}

void typeBackspace(int count) {
  std::lock_guard<std::mutex> lock(keyMu);
  for (int i = 0; i < count; ++i) pushAction(rc::KeyEvent{rc::Action::Backspace});
}

void typeEnter() {
  std::lock_guard<std::mutex> lock(keyMu);
  pushAction(rc::KeyEvent{rc::Action::Select});
}

void fillField(uint8_t field, const std::u32string& text) {
  std::lock_guard<std::mutex> lock(keyMu);
  rc::KeyEvent focus{rc::Action::Focus};
  focus.target = field;
  focus.index = 0;
  pushAction(focus);
  pushAction(rc::KeyEvent{rc::Action::ClearLine});
  for (const char32_t c : text) {
    rc::KeyEvent e{rc::Action::Char};
    e.ch = c;
    pushAction(e);
  }
}

void editText(size_t start, size_t end, const std::u32string& with, size_t anchor, size_t cursor) {
  std::lock_guard<std::mutex> lock(keyMu);
  // Select what goes (or put the cursor where the text goes in); Backspace
  // deletes a selection, typing replaces it.
  pushAction(selectionEvent(start, end));
  if (end > start) pushAction(rc::KeyEvent{rc::Action::Backspace});
  for (const char32_t c : with) {
    rc::KeyEvent e{rc::Action::Char};
    e.ch = c;
    pushAction(e);
  }
  pushAction(selectionEvent(anchor, cursor));
}

void setSelection(size_t anchor, size_t cursor) {
  std::lock_guard<std::mutex> lock(keyMu);
  pushAction(selectionEvent(anchor, cursor));
}

TextState textState() {
  uint64_t queued;
  {
    std::lock_guard<std::mutex> lock(keyMu);
    queued = actionsQueued;
  }
  std::lock_guard<std::mutex> lock(textMu);
  TextState s = shownText;
  s.settled = shownTaken == queued;
  return s;
}

TextWant textWant() {
  const uint64_t ask = keyboardAsk;
  return TextWant{fieldKind, (ask & 1) != 0, uint32_t(ask >> 1), loginUp, loginSerial};
}

std::u32string loginEmail() {
  std::lock_guard<std::mutex> lock(loginMu);
  return loginEmailText;
}

bool takeFrame(Frame& out) {
  std::lock_guard<std::mutex> lock(frameMu);
  if (!changed) return false;
  changed = false;
  out.w = curW;
  out.h = curH;
  out.zoom = curZoom;
  // The panel as drawn now, centred: until the UI thread follows a resize
  // the old panel stays at the old zoom.
  out.offX = std::max(0, (drawW - curW * curZoom) / 2);
  out.offY = std::max(0, (drawH - curH * curZoom) / 2);
  out.level = lit && !asleep ? level : 0;
  out.bgrx.resize(shown.size());
  for (size_t i = 0; i < shown.size(); ++i) {
    const uint16_t p = shown[i];
    const uint32_t r = (p >> 11) & 0x1f, g = (p >> 5) & 0x3f, b = p & 0x1f;
    out.bgrx[i] = ((r << 3 | r >> 2) << 16) | ((g << 2 | g >> 4) << 8) | (b << 3 | b >> 2);
  }
  return true;
}

}  // namespace applehal

namespace board {

void begin() {
  std::lock_guard<std::mutex> lock(frameMu);
  applyFit(fitNow());
  lastApplied = nowMs();
}

const char* name() {
#if TARGET_OS_MACCATALYST
  return "Mac";
#else
  return "iOS";
#endif
}
const char* otaSlug() { return "apple"; }

int panelWidth() {
  std::lock_guard<std::mutex> lock(frameMu);
  return curW;
}

int panelHeight() {
  std::lock_guard<std::mutex> lock(frameMu);
  return curH;
}

void pushRows(const uint16_t* frame, int y0, int y1) {
  if (!frame) return;
  std::lock_guard<std::mutex> lock(frameMu);
  y0 = std::max(y0, 0);
  y1 = std::min(y1, curH);
  if (y1 <= y0) return;
  std::memcpy(&shown[size_t(y0) * curW], frame + size_t(y0) * curW, size_t(y1 - y0) * curW * 2);
  changed = true;
}

void backlight(bool on) {
  std::lock_guard<std::mutex> lock(frameMu);
  lit = on;
  changed = true;
}

// The system owns brightness (board::systemScreen): a saved level from
// before is ignored.
void backlightLevel(uint8_t l) {
  std::lock_guard<std::mutex> lock(frameMu);
  lit = l > 0;
  changed = true;
}

void displaySleep(bool sleep) {
  std::lock_guard<std::mutex> lock(frameMu);
  asleep = sleep;
  changed = true;
}

bool hasKbLight() { return false; }
uint8_t kbLightDefault() { return 0; }
void kbLight(uint8_t, bool) {}
bool hasNotifyLight() { return false; }
void notifyLight(uint8_t) {}

const rc::FunctionKey* functionKeys(size_t& count) {
  count = rc::kCardputerZeroFunctionKeyCount;
  return rc::kCardputerZeroFunctionKeys;
}

const char* wakeHint() { return "tap twice to wake"; }

bool pollKey(rc::KeyEvent& out) {
  {
    std::lock_guard<std::mutex> lock(keyMu);
    if (!actionQueue.empty()) {
      out = actionQueue.front();
      actionQueue.pop_front();
      ++actionsTaken;
      return true;
    }
  }
  for (;;) {
    rc::ZeroKeyIn in;
    {
      std::lock_guard<std::mutex> lock(keyMu);
      if (keyQueue.empty()) break;
      in = keyQueue.front();
      keyQueue.pop_front();
    }
    const bool got = keys.feed(in, out);
    keys.takeSystemKey();  // no brightness or volume keys here
    if (got) return true;
  }
  // A held Esc's quit is ignored: the system owns closing an app.
  return keys.poll(nowMs(), out);
}

int batteryPercent() { return batteryPct; }
bool externalPower() { return charging; }

// The system's volume buttons and silent switch set how loud a beep is, so
// there is no Volume setting here (hasVolume stays the default false).
bool hasSound() { return true; }
void beep(int freqHz, int ms) { applehal::playTone(freqHz, ms, rc::kVolumeDefault); }

bool hasHaptic() { return hapticHandler.load() != nullptr; }
void haptic(int ms) {
  if (auto* h = hapticHandler.load()) applehal::onMain(h, ms);
}

bool hasTouch() { return true; }

bool readTouch(int16_t& x, int16_t& y) {
  std::lock_guard<std::mutex> lock(frameMu);
  const Fit f{curW, curH, curZoom, std::max(0, (drawW - curW * curZoom) / 2),
              std::max(0, (drawH - curH * curZoom) / 2)};
  if (const uint32_t s = pressSerial; s != seenSerial) {
    seenSerial = s;
    pressOnPanel = toPanel(f, pressX, pressY, x, y);
    return pressOnPanel;
  }
  if (!touchHeld || !pressOnPanel) return false;
  toPanel(f, touchX, touchY, x, y);
  return true;
}

// The system turns the view; the panel follows its size (panelSizeChanged).
bool canRotate() { return false; }
void setRotation(uint8_t) {}

bool canZoom() { return true; }

void setZoom(uint8_t zoom) {
  std::lock_guard<std::mutex> lock(frameMu);
  zoomSetting = wf::zoomSetting(zoom);
}

bool panelSizeChanged() {
  const uint32_t now = nowMs();
  std::lock_guard<std::mutex> lock(frameMu);
  const Fit f = fitNow();
  if (f.w == curW && f.h == curH && f.zoom == curZoom) return false;
  if (f.zoom == curZoom && now - lastApplied < kResizeEveryMs) return false;
  lastApplied = now;
  applyFit(f);
  return true;
}

bool pointerIsMouse() { return mousePointer; }

bool hasKeyboard() { return hardwareKeyboard; }
bool hasKeys() { return hardwareKeyboard; }
bool backspaceIsBack() { return hardwareKeyboard; }
bool anyInputWakes() { return true; }
// As the Tab5: a brush against the glass doesn't wake the screen.
bool doubleTapWakes() { return true; }
bool upDownOnly() { return false; }
bool sideNav() { return false; }
void textEntry(bool) {}
// The system's keyboard, and its password managers, type instead of the
// docked one; the system owns brightness, the timeout and the lock.
bool systemKeyboard() { return true; }
void showSystemKeyboard(bool on) {
  const uint64_t ask = keyboardAsk;
  keyboardAsk = (((ask >> 1) + 1) << 1) | (on ? 1 : 0);
}
// UI thread. Also notes the login form opening, with the email it opens
// with, so the app's username and password fields can start out as the
// form's (password managers fill both at once).
void textField(rc::TextKind kind) {
  fieldKind = kind;
  const bool login = rc::router::current() == rc::router::Id::LoginForm;
  if (login && !loginUp) {
    std::lock_guard<std::mutex> lock(loginMu);
    loginEmailText = rc::utf8ToU32(rc::app().cfg.email);
    ++loginSerial;
  }
  loginUp = login;
}
bool systemScreen() { return true; }
bool bigLoginForm() { return true; }
bool eink() { return false; }
bool tallTouchBar() { return true; }
bool homeStatus() { return true; }
// iOS's status bar shows Wi-Fi, battery and the clock, and its zone applies.
bool systemStatus() { return true; }
// Compact is the grid's usual Large: the usual sizes are too small to read
// on a phone.
bool largerText() { return true; }
// Home has room under its buttons: each unread item shows up to four lines.
int homeUnreadLines() { return 4; }
bool postButton() { return true; }
// The field is iOS's to edit: the cursor drag, selection, cut, copy and paste
// (app.mm's text mirror).
bool systemTextEdit() { return true; }

void textState(const std::u32string* text, size_t cursor, size_t anchor, bool multiline, uint32_t holds) {
  uint64_t taken;
  {
    std::lock_guard<std::mutex> lock(keyMu);
    taken = actionsTaken;
  }
  std::lock_guard<std::mutex> lock(textMu);
  applehal::TextState& s = shownText;
  s.field = text != nullptr;
  if (text && s.text != *text) s.text = *text;
  if (!text) s.text.clear();
  s.cursor = cursor;
  s.anchor = anchor;
  s.multiline = multiline;
  s.holds = holds;
  shownTaken = taken;
}

// The system keeps the clock; there is no GPS or RTC to read.
bool hasGps() { return false; }
void gpsPower(bool) {}
size_t gpsRead(uint8_t*, size_t) { return 0; }
bool rtcRead(int64_t&) { return false; }
bool rtcWrite(int64_t) { return false; }

// Backups go in the app's Documents folder (MONSTER_DATA_DIR, set at boot),
// which the Files app shows.
bool hasSdSlot() { return true; }

fs::FS* sdMount() {
  static std::unique_ptr<fs::FS> dir;
  const std::string root = compat::dataDir();
  if (!compat::makeDirs(root)) return nullptr;
  if (!dir || dir->root() != root) dir = std::make_unique<fs::FS>(root, "/monster-cyberspace");
  return dir.get();
}

void sdUnmount() {}

const char* backupPlaceName() { return "Files app"; }

}  // namespace board

#endif
