// SPDX-License-Identifier: GPL-3.0-or-later
// The UIKit app around the shared UI: one window whose view controller shows
// the panel the UI task draws (apple_hal.h) and hands it touches, keys,
// scrolling, the keyboard's presence and the battery. The same code runs on
// iPhone, iPad and the Mac (Catalyst).
#import <GameController/GameController.h>
#if TARGET_OS_MACCATALYST
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/ps/IOPowerSources.h>
#endif
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <cstdlib>
#include <string>

#include "apple_hal.h"
#include "apple_keys.h"

namespace {

applehal::AppleKeys appleKeys;  // main thread

// Settings in Application Support, backups in Documents (the Files app
// shows it): linux/compat reads both from the environment.
void setDataDirs() {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSURL* support = [[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
  NSURL* docs = [[fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] firstObject];
  NSURL* config = [support URLByAppendingPathComponent:@"monster-cyberspace" isDirectory:YES];
  [fm createDirectoryAtURL:config withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtURL:docs withIntermediateDirectories:YES attributes:nil error:nil];
  setenv("MONSTER_CONFIG_DIR", config.path.fileSystemRepresentation, 1);
  setenv("MONSTER_DATA_DIR", docs.path.fileSystemRepresentation, 1);
}

void buzz(int ms) {
  static UIImpactFeedbackGenerator* light = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
  static UIImpactFeedbackGenerator* heavy = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
  [(ms >= 60 ? heavy : light) impactOccurred];
}

bool isMac() {
#if TARGET_OS_MACCATALYST
  return true;
#else
  return NSProcessInfo.processInfo.isiOSAppOnMac;
#endif
}

}  // namespace

// ---- typing ----

@class MonsterViewController;

// The login form's pair of near invisible text fields, a username and a
// password field, both in the view while the form is up, as a login form in
// any other app: so AutoFill, 1Password, LastPass and the like see a login
// form and fill both at once. Each mirrors its panel field: its whole text
// replaces it. Keys that edit nothing (arrows, Esc, Tab, Return from a
// keyboard) go to the panel's own key path.
@interface MonsterTextProxy : UITextField <UITextFieldDelegate>
@property(nonatomic, weak) MonsterViewController* owner;
- (instancetype)initForLoginField:(int)field;
- (void)clear;
- (void)seed:(NSString*)text;
- (void)sync;
@end

// Every other field's near invisible stand-in, first responder while the UI
// wants text, so the system's keyboard, dictation and paste type into the
// panel. It holds the panel's focused field whole (board::systemTextEdit):
// its edits and its cursor and selection (the space bar's cursor drag, Cut,
// Copy, Paste, Select All) go to the field, and it follows the field's own
// changes. A long press on the field selects the word there and shows the
// edit menu. On a screen that publishes no field it types into the panel as
// keys, holding only what was typed since it last emptied.
@interface MonsterTextMirror : UITextView <UITextViewDelegate>
@property(nonatomic, weak) MonsterViewController* owner;
- (void)setKind:(rc::TextKind)kind;
- (void)reset;
- (void)follow;
@end

@interface MonsterViewController : UIViewController <UIContextMenuInteractionDelegate>
- (void)sendPresses:(NSSet<UIPress*>*)presses down:(BOOL)down event:(UIPressesEvent*)event;
- (void)typingEnded;
- (CGPoint)lastTouch;
@end

namespace {

std::u32string utf32(NSString* s) {
  NSData* d = [s ?: @"" dataUsingEncoding:NSUTF32LittleEndianStringEncoding];
  return std::u32string(reinterpret_cast<const char32_t*>(d.bytes), d.length / sizeof(char32_t));
}

NSString* nsString(const std::u32string& s) {
  return [[NSString alloc] initWithBytes:s.data()
                                  length:s.size() * sizeof(char32_t)
                                encoding:NSUTF32LittleEndianStringEncoding];
}

// Code points to UTF-16 units into t, and back into s.
NSUInteger utf16At(const std::u32string& t, size_t cp) {
  NSUInteger u = 0;
  for (size_t i = 0; i < cp && i < t.size(); ++i) u += t[i] > 0xFFFF ? 2 : 1;
  return u;
}

size_t codePointAt(NSString* s, NSUInteger u) {
  size_t n = 0;
  for (NSUInteger i = 0; i < u && i < s.length; ++n)
    i += CFStringIsSurrogateHighCharacter([s characterAtIndex:i]) && i + 1 < s.length ? 2 : 1;
  return n;
}

// A press the text field should have: one that types, deletes, selects
// (Shift or Option with an arrow) or is a Command shortcut (paste, undo,
// quit).
bool editsText(UIPress* p) {
  UIKey* k = p.key;
  if (!k) return false;
  if (k.modifierFlags & UIKeyModifierCommand) return true;
  if (k.keyCode == UIKeyboardHIDUsageKeyboardDeleteOrBackspace) return true;
  const bool arrow = k.keyCode == UIKeyboardHIDUsageKeyboardLeftArrow ||
                     k.keyCode == UIKeyboardHIDUsageKeyboardRightArrow ||
                     k.keyCode == UIKeyboardHIDUsageKeyboardUpArrow ||
                     k.keyCode == UIKeyboardHIDUsageKeyboardDownArrow;
  if (arrow) return (k.modifierFlags & (UIKeyModifierShift | UIKeyModifierAlternate)) != 0;
  if (k.modifierFlags & UIKeyModifierControl) return false;
  NSString* chars = k.characters;
  if (chars.length == 0) return false;
  const unichar c = [chars characterAtIndex:0];
  return c >= 0x20 && c != 0x7f && !(c >= 0xF700 && c <= 0xF8FF);  // not function keys
}

}  // namespace

@implementation MonsterTextProxy {
  std::u32string _sent;  // what the panel has from this field
  int _field;            // the login form's field (0 email, 1 password), or -1
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    self.alpha = 0.02;
    self.textColor = UIColor.clearColor;
    self.tintColor = UIColor.clearColor;
    self.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    [self setAssists:NO];
    self.returnKeyType = UIReturnKeyDefault;
    self.delegate = self;
    _field = -1;
    [self addTarget:self action:@selector(changed) forControlEvents:UIControlEventEditingChanged];
  }
  return self;
}

- (instancetype)initForLoginField:(int)field {
  if ((self = [self initWithFrame:CGRectMake(0, 0, 1, 1)])) {
    _field = field;
    const bool secret = field == 1;
    self.secureTextEntry = secret;
    self.textContentType = secret ? UITextContentTypePassword : UITextContentTypeUsername;
    self.keyboardType = secret ? UIKeyboardTypeDefault : UIKeyboardTypeEmailAddress;
    self.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.returnKeyType = secret ? UIReturnKeyGo : UIReturnKeyNext;
  }
  return self;
}

// A login field starts as its panel field.
- (void)seed:(NSString*)text {
  self.text = text;
  _sent = utf32(text);
}

// A login field's text, filled while it wasn't first responder, sends no
// editing event: the app checks each frame.
- (void)sync {
  if (_field >= 0 && !self.markedTextRange && utf32(self.text) != _sent) [self changed];
}

// iOS's own typing help: autocorrection, the spell-check underline, the
// QuickType suggestions over the keyboard, inline predictions and smart
// punctuation. For text, not for an email or a password. (The UI's own
// spell check is compiled out: RC_FEAT_SPELL=0.)
- (void)setAssists:(BOOL)on {
  self.autocorrectionType = on ? UITextAutocorrectionTypeYes : UITextAutocorrectionTypeNo;
  self.spellCheckingType = on ? UITextSpellCheckingTypeYes : UITextSpellCheckingTypeNo;
  self.smartQuotesType = on ? UITextSmartQuotesTypeYes : UITextSmartQuotesTypeNo;
  self.smartDashesType = on ? UITextSmartDashesTypeYes : UITextSmartDashesTypeNo;
  if (@available(iOS 17.0, macCatalyst 17.0, *))
    self.inlinePredictionType = on ? UITextInlinePredictionTypeYes : UITextInlinePredictionTypeNo;
}

- (void)setKind:(rc::TextKind)kind {
  const bool secret = kind == rc::TextKind::Password;
  [self setAssists:kind == rc::TextKind::Text];
  self.secureTextEntry = secret;
  self.textContentType = kind == rc::TextKind::Username ? UITextContentTypeUsername
                         : secret                       ? UITextContentTypePassword
                                                        : nil;
  self.keyboardType = kind == rc::TextKind::Username ? UIKeyboardTypeEmailAddress : UIKeyboardTypeDefault;
  self.autocapitalizationType = kind == rc::TextKind::Text ? UITextAutocapitalizationTypeSentences
                                                           : UITextAutocapitalizationTypeNone;
  [self clear];
  if (self.isFirstResponder) [self reloadInputViews];
}

- (void)clear {
  self.text = @"";
  _sent.clear();
}

- (void)changed {
  if (self.markedTextRange) return;  // still composing
  const std::u32string now = utf32(self.text);
  if (_field >= 0) {
    if (now != _sent) applehal::fillField(uint8_t(_field), now);
    _sent = now;
    return;
  }
  size_t same = 0;
  while (same < now.size() && same < _sent.size() && now[same] == _sent[same]) ++same;
  if (_sent.size() > same) applehal::typeBackspace(int(_sent.size() - same));
  if (now.size() > same) applehal::typeText(now.substr(same));
  _sent = now;
}

// Touches go to the panel. (With user interaction off instead, the field
// can't become first responder.)
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event {
  return NO;
}

- (void)deleteBackward {
  if (self.text.length == 0 && _field < 0) {
    applehal::typeBackspace(1);
    return;
  }
  [super deleteBackward];
}

- (BOOL)textFieldShouldReturn:(UITextField*)field {
  if (_field < 0) [self clear];
  applehal::typeEnter();
  return NO;
}

- (void)textFieldDidEndEditing:(UITextField*)field {
  // Moving between the login fields hands first responder on: not an end.
  __weak MonsterViewController* owner = self.owner;
  dispatch_async(dispatch_get_main_queue(), ^{
    [owner typingEnded];
  });
}

// Split: the field keeps what edits text, the panel gets the rest.
- (void)presses:(NSSet<UIPress*>*)presses down:(BOOL)down event:(UIPressesEvent*)event {
  NSMutableSet<UIPress*>* mine = [NSMutableSet set];
  NSMutableSet<UIPress*>* panel = [NSMutableSet set];
  for (UIPress* p in presses) [(editsText(p) ? mine : panel) addObject:p];
  if (mine.count) {
    if (down) {
      [super pressesBegan:mine withEvent:event];
    } else {
      [super pressesEnded:mine withEvent:event];
    }
  }
  if (panel.count) {
    // The panel's cursor may move: what this field holds no longer matches.
    if (down && _field < 0) [self clear];
    [self.owner sendPresses:panel down:down event:event];
  }
}

- (void)pressesBegan:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self presses:presses down:YES event:event];
}

- (void)pressesEnded:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self presses:presses down:NO event:event];
}

- (void)pressesCancelled:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self presses:presses down:NO event:event];
}

@end

@implementation MonsterTextMirror {
  std::u32string _text;  // what the view holds, in code points
  BOOL _mirror;          // it holds the panel's field whole
  BOOL _multiline;
  BOOL _quiet;           // the text or selection is being set from the panel's
  size_t _sentAnchor, _sentCursor;
  uint32_t _holdsSeen;
  BOOL _holdsKnown;
  UIEditMenuInteraction* _menu;
}

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame textContainer:nil])) {
    self.alpha = 0.02;
    self.backgroundColor = UIColor.clearColor;
    self.textColor = UIColor.clearColor;
    self.tintColor = UIColor.clearColor;
    self.scrollsToTop = NO;
    self.font = [UIFont systemFontOfSize:17];
    self.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    [self setAssists:NO];
    self.delegate = self;
    _menu = [[UIEditMenuInteraction alloc] initWithDelegate:nil];
    [self addInteraction:_menu];
  }
  return self;
}

// iOS's own typing help: autocorrection, the spell-check underline, the
// QuickType suggestions over the keyboard, inline predictions and smart
// punctuation. For text, not for an email or a password. (The UI's own
// spell check is compiled out: RC_FEAT_SPELL=0.)
- (void)setAssists:(BOOL)on {
  self.autocorrectionType = on ? UITextAutocorrectionTypeYes : UITextAutocorrectionTypeNo;
  self.spellCheckingType = on ? UITextSpellCheckingTypeYes : UITextSpellCheckingTypeNo;
  self.smartQuotesType = on ? UITextSmartQuotesTypeYes : UITextSmartQuotesTypeNo;
  self.smartDashesType = on ? UITextSmartDashesTypeYes : UITextSmartDashesTypeNo;
  if (@available(iOS 17.0, macCatalyst 17.0, *))
    self.inlinePredictionType = on ? UITextInlinePredictionTypeYes : UITextInlinePredictionTypeNo;
}

- (void)setKind:(rc::TextKind)kind {
  const bool secret = kind == rc::TextKind::Password;
  [self setAssists:kind == rc::TextKind::Text];
  self.secureTextEntry = secret;
  self.textContentType = kind == rc::TextKind::Username ? UITextContentTypeUsername
                         : secret                       ? UITextContentTypePassword
                                                        : nil;
  self.keyboardType = kind == rc::TextKind::Username ? UIKeyboardTypeEmailAddress : UIKeyboardTypeDefault;
  self.autocapitalizationType = kind == rc::TextKind::Text ? UITextAutocapitalizationTypeSentences
                                                           : UITextAutocapitalizationTypeNone;
  [self reset];
  if (self.isFirstResponder) [self reloadInputViews];
}

// Typing as keys: what it holds no longer matches the panel (a tap moved
// the cursor, or sent), and an autocorrection must not reach back into it.
// A mirror follows the panel instead.
- (void)reset {
  if (_mirror) return;
  [self setQuietly:std::u32string() anchor:0 cursor:0];
}

- (void)setQuietly:(const std::u32string&)text anchor:(size_t)anchor cursor:(size_t)cursor {
  _quiet = YES;
  if (text != _text || utf32(self.text) != text) self.text = nsString(text);
  _text = text;
  const size_t lo = std::min(anchor, cursor), hi = std::max(anchor, cursor);
  const NSUInteger a = utf16At(text, lo);
  self.selectedRange = NSMakeRange(a, utf16At(text, hi) - a);
  _sentAnchor = anchor;
  _sentCursor = cursor;
  _quiet = NO;
}

// The selection in code points: a caret, or a range with the cursor at its end.
- (void)selectionAnchor:(size_t*)anchor cursor:(size_t*)cursor {
  NSString* s = self.text;
  const NSRange r = self.selectedRange;
  *anchor = codePointAt(s, r.location);
  *cursor = codePointAt(s, NSMaxRange(r));
}

- (void)sendSelection {
  size_t a, c;
  [self selectionAnchor:&a cursor:&c];
  if (a == _sentAnchor && c == _sentCursor) return;
  _sentAnchor = a;
  _sentCursor = c;
  applehal::setSelection(a, c);
}

- (void)textViewDidChange:(UITextView*)view {
  if (_quiet || self.markedTextRange) return;  // still composing
  const std::u32string now = utf32(self.text);
  if (now == _text) return;
  size_t same = 0;
  while (same < now.size() && same < _text.size() && now[same] == _text[same]) ++same;
  if (!_mirror) {
    if (_text.size() > same) applehal::typeBackspace(int(_text.size() - same));
    if (now.size() > same) applehal::typeText(now.substr(same));
    _text = now;
    return;
  }
  size_t tail = 0;
  while (tail < now.size() - same && tail < _text.size() - same &&
         now[now.size() - 1 - tail] == _text[_text.size() - 1 - tail])
    ++tail;
  std::u32string with = now.substr(same, now.size() - same - tail);
  // A paste into one line: new lines become spaces (and the panel's text
  // comes back here as it took it).
  if (!_multiline) std::replace(with.begin(), with.end(), U'\n', U' ');
  size_t a, c;
  [self selectionAnchor:&a cursor:&c];
  applehal::editText(same, _text.size() - tail, with, a, c);
  _sentAnchor = a;
  _sentCursor = c;
  _text = now;
}

- (void)textViewDidChangeSelection:(UITextView*)view {
  // An edit sends its own selection (textViewDidChange).
  if (_quiet || !_mirror || self.markedTextRange || utf32(self.text) != _text) return;
  [self sendSelection];
}

// Return: a new line in a field that takes them, else the panel's Enter.
- (BOOL)textView:(UITextView*)view shouldChangeTextInRange:(NSRange)range replacementText:(NSString*)text {
  if ([text isEqualToString:@"\n"] && !(_mirror && _multiline)) {
    [self reset];
    applehal::typeEnter();
    return NO;
  }
  return YES;
}

- (void)textViewDidEndEditing:(UITextView*)view {
  __weak MonsterViewController* owner = self.owner;
  dispatch_async(dispatch_get_main_queue(), ^{
    [owner typingEnded];
  });
}

// Each frame: the panel's field, once it has taken everything sent to it.
- (void)follow {
  const applehal::TextState st = applehal::textState();
  if (!_holdsKnown) {
    _holdsKnown = YES;
    _holdsSeen = st.holds;
  }
  if (st.field != _mirror) {
    _mirror = st.field;
    if (!_mirror) [self reset];
  }
  _multiline = st.multiline;
  if (!_mirror || !st.settled || self.markedTextRange) return;
  size_t a, c;
  [self selectionAnchor:&a cursor:&c];
  const size_t lo = std::min(st.anchor, st.cursor), hi = std::max(st.anchor, st.cursor);
  if (st.text != _text || a != lo || c != hi) [self setQuietly:st.text anchor:st.anchor cursor:st.cursor];
  if (st.holds != _holdsSeen) {
    _holdsSeen = st.holds;
    [self selectWordWithMenu];
  }
}

// A long press: the word under it (the panel put the cursor there), and
// Cut, Copy, Paste and the rest by the finger.
- (void)selectWordWithMenu {
  UITextPosition* at = self.selectedTextRange.start;
  if (at) {
    id<UITextInputTokenizer> words = self.tokenizer;
    UITextRange* w = [words rangeEnclosingPosition:at
                                   withGranularity:UITextGranularityWord
                                       inDirection:UITextStorageDirectionForward];
    if (!w) {
      w = [words rangeEnclosingPosition:at
                        withGranularity:UITextGranularityWord
                            inDirection:UITextStorageDirectionBackward];
    }
    if (w && !w.isEmpty) self.selectedTextRange = w;
    [self sendSelection];
  }
  if (!self.isFirstResponder) return;
  const CGPoint p = [self convertPoint:[self.owner lastTouch] fromView:self.owner.view];
  [_menu presentEditMenuWithConfiguration:[UIEditMenuConfiguration configurationWithIdentifier:nil sourcePoint:p]];
}

// Touches go to the panel. (With user interaction off instead, the view
// can't become first responder.)
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event {
  return NO;
}

// Backspace in an empty field is the panel's (it may mean Back).
- (void)deleteBackward {
  if (self.text.length == 0) {
    applehal::typeBackspace(1);
    return;
  }
  [super deleteBackward];
}

// Split: the view keeps what edits text, the panel gets the rest.
- (void)presses:(NSSet<UIPress*>*)presses down:(BOOL)down event:(UIPressesEvent*)event {
  NSMutableSet<UIPress*>* mine = [NSMutableSet set];
  NSMutableSet<UIPress*>* panel = [NSMutableSet set];
  for (UIPress* p in presses) [(editsText(p) ? mine : panel) addObject:p];
  if (mine.count) {
    if (down) {
      [super pressesBegan:mine withEvent:event];
    } else {
      [super pressesEnded:mine withEvent:event];
    }
  }
  if (panel.count) {
    if (down) [self reset];
    [self.owner sendPresses:panel down:down event:event];
  }
}

- (void)pressesBegan:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self presses:presses down:YES event:event];
}

- (void)pressesEnded:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self presses:presses down:NO event:event];
}

- (void)pressesCancelled:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self presses:presses down:NO event:event];
}

@end

// ---- the panel ----

@implementation MonsterViewController {
  CALayer* _panel;
  CADisplayLink* _link;
  applehal::Frame _frame;
  CGRect _area;  // the safe area the panel fills, in points
  CGFloat _scale;
  BOOL _booted;
  UITouch* _touch;  // the one finger the panel follows
  CGFloat _scrollRest;  // scroll points not yet a whole line
  CGPoint _touchAt;  // where the last finger went down or moved to, in the view
  MonsterTextMirror* _proxy;
  MonsterTextProxy* _loginUser;  // the login form's pair, in the view while it's up
  MonsterTextProxy* _loginPass;
  BOOL _loginUp;
  uint32_t _loginSeen;
  UIView* _aboveKeyboard;  // follows the keyboard's top
  rc::TextKind _kind;
  uint32_t _askSeen;  // the UI's last keyboard request seen
  BOOL _wantKeyboard;  // the UI asked for the keyboard, nobody closed it since
  BOOL _hardwareKeyboard;
}

- (void)viewDidLoad {
  [super viewDidLoad];
  self.view.backgroundColor = UIColor.blackColor;
  self.view.multipleTouchEnabled = NO;
  _panel = [CALayer layer];
  _panel.magnificationFilter = kCAFilterNearest;
  _panel.minificationFilter = kCAFilterNearest;
  _panel.contentsGravity = kCAGravityResize;
  _panel.backgroundColor = UIColor.blackColor.CGColor;
  _panel.actions = @{@"contents" : [NSNull null], @"frame" : [NSNull null], @"bounds" : [NSNull null],
                     @"position" : [NSNull null], @"opacity" : [NSNull null]};
  [self.view.layer addSublayer:_panel];

  _proxy = [[MonsterTextMirror alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
  _proxy.owner = self;
  [_proxy setKind:rc::TextKind::None];
  [self.view addSubview:_proxy];
  _loginUser = [[MonsterTextProxy alloc] initForLoginField:0];
  _loginPass = [[MonsterTextProxy alloc] initForLoginField:1];
  for (MonsterTextProxy* p in @[ _loginUser, _loginPass ]) p.owner = self;
  _aboveKeyboard = [UIView new];
  _aboveKeyboard.hidden = YES;
  _aboveKeyboard.translatesAutoresizingMaskIntoConstraints = NO;
  [self.view addSubview:_aboveKeyboard];
  [NSLayoutConstraint activateConstraints:@[
    [_aboveKeyboard.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
    [_aboveKeyboard.widthAnchor constraintEqualToConstant:1],
    [_aboveKeyboard.topAnchor constraintEqualToAnchor:self.view.topAnchor],
    [_aboveKeyboard.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
  ]];

  // Wheels and trackpads scroll as Up/Down presses; fingers stay touches.
  UIPanGestureRecognizer* scroll = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onScroll:)];
  scroll.allowedScrollTypesMask = UIScrollTypeMaskAll;
  scroll.allowedTouchTypes = @[];
  [self.view addGestureRecognizer:scroll];

  // The Mac's right click never reaches touchesBegan (an iPad's does): it
  // asks for a context menu, which becomes Options instead.
  if (isMac()) [self.view addInteraction:[[UIContextMenuInteraction alloc] initWithDelegate:self]];

  applehal::setPointerIsMouse(isMac());
  [self keyboardChanged];
  for (NSNotificationName n in @[ GCKeyboardDidConnectNotification, GCKeyboardDidDisconnectNotification ]) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardChanged) name:n object:nil];
  }
  UIDevice* dev = UIDevice.currentDevice;
  dev.batteryMonitoringEnabled = YES;
  for (NSNotificationName n in @[ UIDeviceBatteryLevelDidChangeNotification, UIDeviceBatteryStateDidChangeNotification ]) {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(batteryChanged) name:n object:nil];
  }
  [self batteryChanged];
#if TARGET_OS_MACCATALYST
  [NSTimer scheduledTimerWithTimeInterval:30 target:self selector:@selector(batteryChanged) userInfo:nil repeats:YES];
#endif
  if (dev.userInterfaceIdiom == UIUserInterfaceIdiomPhone && !isMac()) applehal::setHapticHandler(buzz);

  _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
  _link.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 30);
  [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

// iOS's status bar (clock, Wi-Fi, battery) stays, over the black strip
// above the safe area; the panel's top bar leaves those out
// (board::systemStatus).
- (BOOL)prefersStatusBarHidden {
  return NO;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
  return UIStatusBarStyleLightContent;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
  return YES;
}

- (BOOL)canBecomeFirstResponder {
  return YES;
}

- (void)viewDidAppear:(BOOL)animated {
  [super viewDidAppear:animated];
  [self becomeFirstResponder];
}

- (void)viewDidLayoutSubviews {
  [super viewDidLayoutSubviews];
  _area = UIEdgeInsetsInsetRect(self.view.bounds, self.view.safeAreaInsets);
  // The panel shrinks to stay above the on-screen keyboard.
  const CGFloat keyboardTop = CGRectGetMaxY(_aboveKeyboard.frame);
  if (keyboardTop > _area.origin.y && keyboardTop < CGRectGetMaxY(_area)) {
    _area.size.height = keyboardTop - _area.origin.y;
  }
  // The panel's size, so the edit menu can point anywhere on it.
  _proxy.frame = _area;
  _loginUser.frame = CGRectMake(_area.origin.x, _area.origin.y, 1, 1);
  _loginPass.frame = CGRectMake(_area.origin.x + 1, _area.origin.y, 1, 1);
  _scale = self.view.window.screen.scale ?: self.traitCollection.displayScale ?: 1;
  applehal::setDrawable(int(_area.size.width * _scale), int(_area.size.height * _scale), float(_scale));
  if (!_booted && _area.size.width > 0 && _area.size.height > 0) {
    _booted = YES;
    applehal::boot();
  }
}

// Follows what the UI wants typed: the field's kind, and the keyboard while
// asked for (on the Mac, or with a keyboard attached, whenever there is a
// field: no keyboard shows, and keys and password managers can type).
- (void)followTyping {
  const applehal::TextWant want = applehal::textWant();
  if (want.serial != _askSeen) {
    _askSeen = want.serial;
    _wantKeyboard = want.show;
  }
  [self followLogin:want];
  const rc::TextKind before = _kind;
  if (want.kind != _kind) {
    _kind = want.kind;
    [_proxy setKind:_kind];
  }
  // Signing in empties the form's password.
  if (_loginUp && before == rc::TextKind::Password && _kind == rc::TextKind::None) [_loginPass seed:@""];
  UIView* target = _kind == rc::TextKind::Username && _loginUp   ? _loginUser
                  : _kind == rc::TextKind::Password && _loginUp ? _loginPass
                                                                : _proxy;
  const BOOL focus = _kind != rc::TextKind::None && (_wantKeyboard || _hardwareKeyboard);
  if (focus && !target.isFirstResponder) {
    if (target == _proxy) [_proxy reset];
    [target becomeFirstResponder];
  } else if (!focus) {
    for (UIView* p in @[ _proxy, _loginUser, _loginPass ])
      if (p.isFirstResponder) [p resignFirstResponder];
  }
  [_proxy follow];
  if (_loginUp) {
    [_loginUser sync];
    [_loginPass sync];
  }
}

// The login form's pair: in the view, as the form, while it is up; out of
// it, and empty, once it closes (a password manager may then offer to save
// what was typed).
- (void)followLogin:(const applehal::TextWant&)want {
  if (want.login && (!_loginUp || want.loginSerial != _loginSeen)) {
    _loginSeen = want.loginSerial;
    // The form opens without the keyboard, even when the tap that opened it
    // asked for one: it comes up when a field is tapped.
    _wantKeyboard = NO;
    _askSeen = want.serial;
    const std::u32string email = applehal::loginEmail();
    [_loginUser seed:[[NSString alloc] initWithBytes:email.data()
                                              length:email.size() * sizeof(char32_t)
                                            encoding:NSUTF32LittleEndianStringEncoding]];
    [_loginPass seed:@""];
    if (!_loginUser.superview) [self.view addSubview:_loginUser];
    if (!_loginPass.superview) [self.view addSubview:_loginPass];
  } else if (!want.login && _loginUp) {
    [_loginUser removeFromSuperview];
    [_loginPass removeFromSuperview];
    [_loginUser seed:@""];
    [_loginPass seed:@""];
  }
  _loginUp = want.login;
}

// The field lost focus, by the UI's wish or because its keyboard was
// closed: the UI asks again when the user taps a field. Moving between the
// login form's fields is not an end.
- (void)typingEnded {
  for (UIView* p in @[ _proxy, _loginUser, _loginPass ])
    if (p.isFirstResponder) return;
  _wantKeyboard = NO;
  [_proxy reset];
  [self becomeFirstResponder];
}

- (void)tick {
  [self followTyping];
  if (!applehal::takeFrame(_frame) || _frame.w <= 0 || _frame.h <= 0) return;
  CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
  CFDataRef data = CFDataCreate(nullptr, reinterpret_cast<const UInt8*>(_frame.bgrx.data()),
                                CFIndex(_frame.bgrx.size() * sizeof(uint32_t)));
  CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
  CGImageRef image = CGImageCreate(size_t(_frame.w), size_t(_frame.h), 8, 32, size_t(_frame.w) * 4, rgb,
                                   kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, provider, nullptr,
                                   false, kCGRenderingIntentDefault);
  _panel.contents = (__bridge id)image;
  _panel.frame = CGRectMake(_area.origin.x + _frame.offX / _scale, _area.origin.y + _frame.offY / _scale,
                            _frame.w * _frame.zoom / _scale, _frame.h * _frame.zoom / _scale);
  _panel.opacity = float(_frame.level) / 255.0f;
  CGImageRelease(image);
  CGDataProviderRelease(provider);
  CFRelease(data);
  CGColorSpaceRelease(rgb);
}

// ---- touch ----

- (void)pointOf:(UITouch*)t x:(int*)x y:(int*)y {
  const CGPoint p = [t locationInView:self.view];
  *x = int((p.x - _area.origin.x) * _scale);
  *y = int((p.y - _area.origin.y) * _scale);
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (event.buttonMask & UIEventButtonMaskSecondary) {
    applehal::secondaryClick();
    return;
  }
  if (_touch) return;
  _touch = touches.anyObject;
  int x, y;
  [self pointOf:_touch x:&x y:&y];
  _touchAt = [_touch locationInView:self.view];
  [_proxy reset];
  applehal::touchDown(x, y);
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (!_touch || ![touches containsObject:_touch]) return;
  int x, y;
  [self pointOf:_touch x:&x y:&y];
  _touchAt = [_touch locationInView:self.view];
  applehal::touchMove(x, y);
}

- (CGPoint)lastTouch {
  return _touchAt;
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  if (!_touch || ![touches containsObject:_touch]) return;
  int x, y;
  [self pointOf:_touch x:&x y:&y];
  applehal::touchMove(x, y);
  applehal::touchUp();
  _touch = nil;
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
  [self touchesEnded:touches withEvent:event];
}

- (UIContextMenuConfiguration*)contextMenuInteraction:(UIContextMenuInteraction*)interaction
                        configurationForMenuAtLocation:(CGPoint)location {
  applehal::secondaryClick();
  return nil;
}

- (void)onScroll:(UIPanGestureRecognizer*)g {
  // About one line of the Compact font per step, three to a wheel notch.
  constexpr CGFloat kPointsPerStep = 12;
  if (g.state == UIGestureRecognizerStateBegan) _scrollRest = 0;
  _scrollRest += [g translationInView:self.view].y;
  [g setTranslation:CGPointZero inView:self.view];
  const int steps = int(_scrollRest / kPointsPerStep);
  if (steps) {
    _scrollRest -= steps * kPointsPerStep;
    applehal::scroll(-steps);  // content dragged up: move down
  }
}

// ---- keys ----

- (void)sendPresses:(NSSet<UIPress*>*)presses down:(BOOL)down event:(UIPressesEvent*)event {
  NSMutableSet<UIPress*>* unused = [NSMutableSet set];
  for (UIPress* p in presses) {
    UIKey* k = p.key;
    // Command shortcuts (Quit, Hide, ...) stay the system's.
    if (!k || (k.modifierFlags & UIKeyModifierCommand)) {
      [unused addObject:p];
      continue;
    }
    const uint16_t usage = uint16_t(k.keyCode);
    const uint16_t code = down ? appleKeys.press(usage, (k.modifierFlags & UIKeyModifierShift) != 0)
                               : appleKeys.release(usage);
    if (code) {
      applehal::key(code, down);
    } else if (down) {
      [unused addObject:p];
    }
  }
  if (unused.count) {
    if (down) {
      [super pressesBegan:unused withEvent:event];
    } else {
      [super pressesEnded:unused withEvent:event];
    }
  }
}

- (void)pressesBegan:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self sendPresses:presses down:YES event:event];
}

- (void)pressesEnded:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self sendPresses:presses down:NO event:event];
}

- (void)pressesCancelled:(NSSet<UIPress*>*)presses withEvent:(UIPressesEvent*)event {
  [self sendPresses:presses down:NO event:event];
}

- (void)releaseAllKeys {
  appleKeys.releaseAll([](uint16_t code) { applehal::key(code, false); });
}

- (void)keyboardChanged {
  _hardwareKeyboard = isMac() || GCKeyboard.coalescedKeyboard != nil;
  applehal::setHardwareKeyboard(_hardwareKeyboard);
}

- (void)batteryChanged {
#if TARGET_OS_MACCATALYST
  // UIDevice's level is wrong on the Mac (0.01 when full): ask IOKit.
  int pct = -1;
  bool onPower = true;
  CFTypeRef info = IOPSCopyPowerSourcesInfo();
  CFArrayRef list = info ? IOPSCopyPowerSourcesList(info) : nullptr;
  for (CFIndex i = 0; list && i < CFArrayGetCount(list); ++i) {
    NSDictionary* d = (__bridge NSDictionary*)IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, i));
    if (![d[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType]) continue;
    const int cur = [d[@kIOPSCurrentCapacityKey] intValue];
    const int max = [d[@kIOPSMaxCapacityKey] intValue];
    if (max > 0) pct = (cur * 100 + max / 2) / max;
    onPower = [d[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue];
    break;
  }
  if (list) CFRelease(list);
  if (info) CFRelease(info);
  applehal::setBattery(pct, onPower);
#else
  UIDevice* dev = UIDevice.currentDevice;
  const float level = dev.batteryLevel;
  const UIDeviceBatteryState s = dev.batteryState;
  applehal::setBattery(level < 0 ? -1 : int(level * 100 + 0.5f),
                       s == UIDeviceBatteryStateCharging || s == UIDeviceBatteryStateFull);
#endif
}

@end

// ---- app and scene ----

@interface MonsterSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow* window;
@end

@implementation MonsterSceneDelegate

- (void)scene:(UIScene*)scene
    willConnectToSession:(UISceneSession*)session
                 options:(UISceneConnectionOptions*)connectionOptions {
  auto* ws = (UIWindowScene*)scene;
#if TARGET_OS_MACCATALYST
  ws.sizeRestrictions.minimumSize = CGSizeMake(480, 320);
  ws.titlebar.titleVisibility = UITitlebarTitleVisibilityHidden;
#endif
  self.window = [[UIWindow alloc] initWithWindowScene:ws];
  self.window.rootViewController = [MonsterViewController new];
  [self.window makeKeyAndVisible];
}

- (void)sceneWillResignActive:(UIScene*)scene {
  auto* vc = (MonsterViewController*)self.window.rootViewController;
  [vc releaseAllKeys];
  applehal::setAppActive(false);
}

- (void)sceneDidBecomeActive:(UIScene*)scene {
  applehal::setAppActive(true);
}

- (void)sceneDidEnterBackground:(UIScene*)scene {
  applehal::scheduleRefresh();
}

@end

@interface MonsterAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation MonsterAppDelegate

- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
  setDataDirs();
  // A background refresh can launch the app out of sight.
  applehal::setAppActive(application.applicationState != UIApplicationStateBackground);
  applehal::registerRefresh();
  return YES;
}

- (UISceneConfiguration*)application:(UIApplication*)application
    configurationForConnectingSceneSession:(UISceneSession*)session
                                   options:(UISceneConnectionOptions*)options {
  UISceneConfiguration* c = [[UISceneConfiguration alloc] initWithName:@"Main" sessionRole:session.role];
  c.delegateClass = MonsterSceneDelegate.class;
  return c;
}

@end

int main(int argc, char* argv[]) {
  @autoreleasepool {
    return UIApplicationMain(argc, argv, nil, NSStringFromClass(MonsterAppDelegate.class));
  }
}
