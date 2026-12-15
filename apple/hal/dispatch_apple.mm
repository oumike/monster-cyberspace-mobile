// SPDX-License-Identifier: GPL-3.0-or-later
// The board's hop to the main thread (haptics run there).
#import <Foundation/Foundation.h>

namespace applehal {

void onMain(void (*fn)(int), int arg) {
  dispatch_async(dispatch_get_main_queue(), ^{
    fn(arg);
  });
}

}  // namespace applehal
