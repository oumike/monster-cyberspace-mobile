# Monster for Cyberspace — iPhone, iPad and Mac

[![Build](https://github.com/oumike/monster-cyberspace-mobile/actions/workflows/build.yml/badge.svg)](https://github.com/oumike/monster-cyberspace-mobile/actions/workflows/build.yml)

[Monster for Cyberspace](https://github.com/oumike/monster-cyberspace), the
handheld [cyberspace.online](https://cyberspace.online) client, as one app for
iPhone, iPad and the Mac (Mac Catalyst). It is the same app with the same
interface: the shared code (`lib/core`, the LVGL UI in `lib/lvui`, the screens,
workers and stores in `src/`) is compiled unchanged from the
`monster-cyberspace` submodule, the way its Linux port does for the
CardputerZero and its desktop simulator.

What this repository adds, in `apple/`:

| Path | What |
| --- | --- |
| `apple/hal/board_apple.cpp` | The board (`src/hal/board.h`): the panel fills the window's safe area at a whole-number zoom, touch, hardware keys, battery, beep and haptics. |
| `apple/hal/apple_keys.*` | Hardware keyboard keys (USB HID usages) as the CardputerZero's key codes; Option is Fn, right Option is Compose. |
| `apple/hal/audio_apple.mm` | Beeps through AVAudioEngine (the Ambient category, so the silent switch wins and the system volume sets how loud). |
| `apple/net/https_client.mm`, `apple/net/sse_client.mm` | HTTPS and the live event streams on NSURLSession, in place of libcurl. |
| `apple/app/boot.cpp` | The app's start-up, as `src/main.cpp`. |
| `apple/sys/time_service.cpp` | The clock and time zone are the system's: no SNTP, and no saved zone. |
| `apple/app/app.mm` | The UIKit app: window, frames, touches, keys, wheel and trackpad scrolling, keyboard and battery. |
| `apple/Resources/PrivacyInfo.xcprivacy` | The privacy manifest the App Store asks for: no tracking, no data collected, file metadata read only inside the app's container. |

## Using it

- **Touch:** as on the touch boards: tap, drag, the `‹` and `⋯` corners, edge
  swipes for Back and Options.
- **Keyboard:** with a hardware keyboard (iPad, Mac) it behaves as the
  CardputerZero: arrows, Enter, Esc or Backspace for Back, Tab, F-keys (F10 is
  help). Command shortcuts stay the system's.
- **Typing:** text goes through iOS's own text input, with autocorrection,
  spell checking, QuickType suggestions, predictions and smart punctuation as
  set in iOS Settings → General → Keyboard (not for email or password fields).
  Monster's own spell check is left out (`RC_FEAT_SPELL=0`). Hold the space
  bar and slide to move the cursor; long-press a field to select a word and
  open Cut, Copy, Paste and Select All; Shift or Option with the arrows
  selects on a hardware keyboard.
- **Mouse and trackpad:** click is a tap, right-click opens Options, the wheel
  scrolls.
- **Zoom:** Settings → Zoom picks Auto (a panel of about 480×270 or more,
  1–3 points per pixel) or 1x–3x points per pixel.
- **Files:** settings live in the app's Application Support folder. Backups go
  to the app's Documents folder, which the Files app (iOS) shows under
  "On My iPhone/iPad → Monster".
- **Signing in:** signed out, the app opens on the login form (Back reaches
  Setup, to restore a backup). The form is drawn in big type, centred above
  the keyboard, which opens when you tap a field.
  Its email and password are real iOS username and password fields, so
  AutoFill (Passwords), 1Password, LastPass and the like fill both, and iOS
  may offer to save the password after you sign in.
- **Notifications:** after you sign in the app asks to send notifications.
  While it is out of sight, mentions, C-Mail and feed alerts arrive as iOS
  notifications (in the app they stay its own banner and beep). They are
  local: when iOS lets the app refresh in the background it checks for new
  ones, so they come when iOS allows, not instantly. Signing out clears them;
  iOS Settings → Notifications → Monster turns them off.
- **Home:** each unread message under the menu wraps over up to four lines,
  with a thin rule between messages.
- **Text size:** Settings → Text size lists the sizes; each is a step bigger
  than on the devices: Compact is their Large, then Comfortable and Large
  above it.

The system owns the screen, the sound and the status: brightness, auto-lock
and volume are iOS's (Control Center and the volume buttons), so Settings has
no Brightness, Screen timeout or Volume, and the silent switch silences beeps.
iOS's status bar shows the clock, Wi-Fi and battery, so the app's top bar,
Home and Settings leave them out (Settings has no Wi-Fi), and the time zone
is the one set on the phone (Settings has no Time zone).

Not on this port: OTA updates (the App Store or a new build updates it),
Wi-Fi management (the system owns Wi-Fi), the setup access point and web
config (settings are on the device).
Restoring a backup or a factory reset closes the app; open it again.

## Building

Needs macOS with Xcode 16 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`) and Python 3.

```sh
git clone --recursive https://github.com/oumike/monster-cyberspace-mobile
cd monster-cyberspace-mobile
scripts/generate.sh            # generated headers + MonsterCyberspace.xcodeproj
open MonsterCyberspace.xcodeproj
```

Pick the **MonsterCyberspace** scheme and an iPhone, iPad, Simulator or
"My Mac (Mac Catalyst)", set your team under Signing & Capabilities, and run.
Run `scripts/generate.sh` again after pulling, changing `project.yml` or
updating the submodule; the Xcode project is generated and not in git.

From the command line (unsigned):

```sh
xcodebuild -project MonsterCyberspace.xcodeproj -scheme MonsterCyberspace \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
# Simulator: -destination 'generic/platform=iOS Simulator'
# Mac:       -destination 'generic/platform=macOS,variant=Mac Catalyst'
```

The **MonsterCyberspace-Demo** scheme builds with `RC_FAKE_API=1`: a scripted
fake Cyberspace, no network, for screenshots and trying the interface. Never
release it.

CI (`.github/workflows/build.yml`) builds all three on every push and pull
request and keeps the unsigned `.app`s as artifacts.

### Versions

`VERSION` is the app's version (`RC_VERSION` and the bundle's short version).
The submodules are pinned to exact commits: `monster-cyberspace` (the shared
app), and LVGL 9.5.0, ArduinoJson 7.4.3 and QRCode 0.0.1 in `third_party/`
(the versions `monster-cyberspace/linux/CMakeLists.txt` uses). The app icon is
drawn from the launcher icon's art by `scripts/make_app_icon.py`.

## Rules

The upstream project's rules apply, among them: never call the live Cyberspace
API from tests, scripts or AI agent sessions (use the demo build), every write
comes from a user's action, and passwords and tokens are never logged. See
`monster-cyberspace/AGENTS.md` and `monster-cyberspace/CONTRIBUTING.md`.

## License

GPL-3.0-or-later, as Monster for Cyberspace. See [LICENSE](LICENSE).
