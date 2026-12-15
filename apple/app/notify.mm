// SPDX-License-Identifier: GPL-3.0-or-later
// iOS's own notifications for Monster's alerts (board::alert), and the
// background refresh that looks for new ones while the app is out of sight.
// Each alert is posted once as a notification. In front the app shows its own
// banner, so the notification only plays its sound and is then taken back out
// of Notification Center; out of sight it shows in full. iOS decides how often
// a refresh runs (rarely more than every 15 minutes).
#import <BackgroundTasks/BackgroundTasks.h>
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

#include <TargetConditionals.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <string>

#include "apple_hal.h"
#include "hal/board.h"

// Presents notifications that arrive while the app is in front.
@interface MonsterNotifyPresenter : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation MonsterNotifyPresenter
- (void)userNotificationCenter:(UNUserNotificationCenter*)center
       willPresentNotification:(UNNotification*)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))handler {
  handler(UNNotificationPresentationOptionSound);
  NSString* ident = notification.request.identifier;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [center removeDeliveredNotificationsWithIdentifiers:@[ ident ]];
  });
}
@end

namespace {

NSString* const kRefreshId = @"com.oumike.monster-cyberspace-mobile.refresh";
// Alerts already raised, kept across launches so a fresh start doesn't
// notify about mail and mentions seen before.
NSString* const kSeenKey = @"notifiedAlerts";
constexpr NSUInteger kMaxSeen = 500;
constexpr NSTimeInterval kRefreshEvery = 15 * 60;
constexpr int64_t kCheckWaitMs = 25000;  // iOS gives a refresh about 30 s
constexpr int64_t kSettleMs = 2000;      // for the UI to raise what was found

std::atomic<bool> appActive{true};
std::atomic<bool> signedIn{false};
std::atomic<bool> wantCheck{false};
std::atomic<bool> checking{false};
std::atomic<uint32_t> checksDone{0};
std::mutex seenMu;

uint64_t fnv1a(const std::string& s) {
  uint64_t h = 1469598103934665603ull;
  for (unsigned char c : s) h = (h ^ c) * 1099511628211ull;
  return h;
}

// The text as an NSString, dropping a code point cut short at the end (C-Mail
// previews are cut at a byte count).
NSString* utf8(const std::string& s) {
  for (size_t cut = 0; cut < 4 && cut <= s.size(); ++cut) {
    NSString* t = [[NSString alloc] initWithBytes:s.data() length:s.size() - cut encoding:NSUTF8StringEncoding];
    if (t) return t;
  }
  return @"";
}

// The alert's id, and whether it is new (recording it if so).
bool firstTime(const std::string& key, NSString** idOut) {
  NSString* h = [NSString stringWithFormat:@"%016llx", (unsigned long long)fnv1a(key)];
  *idOut = h;
  std::lock_guard<std::mutex> lock(seenMu);
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  NSMutableArray* seen = [([d arrayForKey:kSeenKey] ?: @[]) mutableCopy];
  if ([seen containsObject:h]) return false;
  [seen addObject:h];
  if (seen.count > kMaxSeen) [seen removeObjectsInRange:NSMakeRange(0, seen.count - kMaxSeen)];
  [d setObject:seen forKey:kSeenKey];
  return true;
}

void askPermission() {
  static MonsterNotifyPresenter* presenter = [MonsterNotifyPresenter new];
  UNUserNotificationCenter.currentNotificationCenter.delegate = presenter;
  [UNUserNotificationCenter.currentNotificationCenter
      requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                    completionHandler:^(BOOL, NSError*){
                    }];
}

#if !TARGET_OS_MACCATALYST
// Starts the app for a refresh that launched it out of sight, sized to the
// screen until the window lays it out.
void bootForRefresh() {
  dispatch_sync(dispatch_get_main_queue(), ^{
    if (applehal::booted()) return;
    UIScreen* screen = UIScreen.mainScreen;
    const CGFloat scale = screen.scale ?: 1;
    applehal::setDrawable(int(screen.bounds.size.width * scale), int(screen.bounds.size.height * scale),
                          float(scale));
    applehal::boot();
  });
}

int64_t nowMs() { return int64_t(NSDate.date.timeIntervalSince1970 * 1000); }

// Waits for the network side's check (board::checkNow), then a moment for
// the UI to raise what it found, and ends the task.
void runRefresh(BGAppRefreshTask* task) {
  applehal::scheduleRefresh();
  bootForRefresh();
  auto done = std::make_shared<std::atomic<bool>>(false);
  // Asked again at the end: a refresh that launched the app was signed in
  // only once it had started.
  void (^finish)(BOOL) = ^(BOOL ok) {
    if (done->exchange(true)) return;
    applehal::scheduleRefresh();
    [task setTaskCompletedWithSuccess:ok];
  };
  task.expirationHandler = ^{
    finish(NO);
  };
  const uint32_t before = checksDone.load();
  wantCheck = true;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    const int64_t start = nowMs();
    while (!done->load()) {
      if (checksDone.load() != before) {
        [NSThread sleepForTimeInterval:kSettleMs / 1000.0];
        finish(YES);
        return;
      }
      if (nowMs() - start > kCheckWaitMs) {
        wantCheck = false;
        finish(NO);
        return;
      }
      [NSThread sleepForTimeInterval:0.5];
    }
  });
}
#endif

}  // namespace

namespace applehal {

void setAppActive(bool active) {
  appActive = active;
  if (active && signedIn) askPermission();
}

void registerRefresh() {
#if !TARGET_OS_MACCATALYST
  [BGTaskScheduler.sharedScheduler registerForTaskWithIdentifier:kRefreshId
                                                       usingQueue:nil
                                                    launchHandler:^(BGTask* task) {
                                                      runRefresh((BGAppRefreshTask*)task);
                                                    }];
#endif
}

void scheduleRefresh() {
#if !TARGET_OS_MACCATALYST
  if (!signedIn) return;
  BGAppRefreshTaskRequest* r = [[BGAppRefreshTaskRequest alloc] initWithIdentifier:kRefreshId];
  r.earliestBeginDate = [NSDate dateWithTimeIntervalSinceNow:kRefreshEvery];
  [BGTaskScheduler.sharedScheduler submitTaskRequest:r error:nil];
#endif
}

}  // namespace applehal

namespace board {

void alert(const char* kind, const std::string& text, int64_t at) {
  NSString* ident = nil;
  const bool fresh = firstTime(std::string(kind) + '\x1f' + text + '\x1f' + std::to_string(at), &ident);
  if (!fresh) return;
  // "C-Mail from @name: preview" → title "C-Mail from @name", body the rest.
  NSString* all = utf8(text);
  NSRange colon = [all rangeOfString:@": "];
  UNMutableNotificationContent* c = [UNMutableNotificationContent new];
  if (colon.location != NSNotFound && colon.location > 0) {
    c.title = [all substringToIndex:colon.location];
    c.body = [all substringFromIndex:NSMaxRange(colon)];
  } else {
    c.title = @"Monster";
    c.body = all;
  }
  c.sound = UNNotificationSound.defaultSound;
  c.threadIdentifier = @(kind);
  UNNotificationRequest* r = [UNNotificationRequest requestWithIdentifier:ident content:c trigger:nil];
  [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:r withCompletionHandler:nil];
}

void accountChanged(bool in) {
  signedIn = in;
  if (in) {
    if (appActive) askPermission();
    return;
  }
  // Signed out: nothing of the account stays on the lock screen.
  UNUserNotificationCenter* n = UNUserNotificationCenter.currentNotificationCenter;
  [n removeAllDeliveredNotifications];
  [n removeAllPendingNotificationRequests];
#if !TARGET_OS_MACCATALYST
  [BGTaskScheduler.sharedScheduler cancelTaskRequestWithIdentifier:kRefreshId];
#endif
}

bool checkNow() {
  if (wantCheck.exchange(false)) {
    checking = true;
    return true;
  }
  if (checking.exchange(false)) ++checksDone;
  return false;
}

}  // namespace board
