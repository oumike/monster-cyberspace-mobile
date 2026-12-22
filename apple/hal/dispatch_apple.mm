// SPDX-License-Identifier: GPL-3.0-or-later
// The board's hop to the main thread (haptics and opening links run there).
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

namespace applehal {

void onMain(void (*fn)(int), int arg) {
  dispatch_async(dispatch_get_main_queue(), ^{
    fn(arg);
  });
}

void openUrl(const char* url) {
  NSURL* u = [NSURL URLWithString:[NSString stringWithUTF8String:url]];
  if (!u) return;
  dispatch_async(dispatch_get_main_queue(), ^{
    [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
  });
}

}  // namespace applehal
