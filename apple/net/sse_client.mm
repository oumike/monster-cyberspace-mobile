// SPDX-License-Identifier: GPL-3.0-or-later
// SseClient on NSURLSession, as linux/replace/net/sse_client.cpp does it on
// libcurl: one stream feeding the same SseParser, callbacks on the session's
// own queue (the stream's "task"), redirects followed (RTDB may move a
// stream with a 307), 75 s of silence ends it, and stop() cancels it and
// waits up to 2 s. The URL carries the auth token and is never logged.
#include "net/sse_client.h"

#import <Foundation/Foundation.h>

#include <Arduino.h>

#include <chrono>
#include <condition_variable>
#include <mutex>
#include <thread>

#include "core_version.h"

namespace {

constexpr NSTimeInterval kSilentSec = 75;  // RTDB sends keep-alive every ~30 s

// What done_ points at: set when the stream has ended.
struct Done {
  std::mutex mu;
  std::condition_variable cv;
  bool done = true;
  NSURLSessionDataTask* task = nil;  // the stream while it runs
};

// One stream's view of its SseClient (whose members are private).
struct Transfer {
  rc::SseParser* parser;
  const rc::SseClient::OnEvent* onEvent;
  const rc::SseClient::OnState* onState;
  const std::atomic<bool>* stopping;
  std::atomic<bool>* running;
  Done* done;
  bool checked = false;  // the status was looked at
  bool live = false;
};

}  // namespace

@interface MCSseDelegate : NSObject <NSURLSessionDataDelegate> {
 @public
  Transfer* t;
}
@end

@implementation MCSseDelegate

- (void)URLSession:(NSURLSession*)session
              dataTask:(NSURLSessionDataTask*)dataTask
    didReceiveResponse:(NSURLResponse*)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
  t->checked = true;
  const long status =
      [response isKindOfClass:[NSHTTPURLResponse class]] ? long(((NSHTTPURLResponse*)response).statusCode) : 0;
  Serial.printf("[sse] open -> %ld\n", status);
  completionHandler(status == 200 && !*t->stopping ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}

- (void)URLSession:(NSURLSession*)session dataTask:(NSURLSessionDataTask*)dataTask didReceiveData:(NSData*)data {
  if (*t->stopping) return;
  if (!t->live) {
    t->live = true;
    if (*t->onState) (*t->onState)(true);
  }
  Transfer* tr = t;
  [data enumerateByteRangesUsingBlock:^(const void* bytes, NSRange range, BOOL* stop) {
    tr->parser->feed(static_cast<const char*>(bytes), range.length, [tr](const rc::SseEvent& e) {
      if (*tr->onEvent) (*tr->onEvent)(e);
    });
  }];
}

- (void)URLSession:(NSURLSession*)session task:(NSURLSessionTask*)task didCompleteWithError:(NSError*)error {
  if (!t->checked && !*t->stopping) {
    Serial.println("[sse] open -> 0");
  } else if (t->live && error.code == NSURLErrorTimedOut) {
    Serial.println("[sse] silent too long");
  }
  Serial.println("[sse] closed");
  if (*t->onState) (*t->onState)(false);
  [session finishTasksAndInvalidate];
  Transfer* tr = t;
  t = nullptr;
  Done* d = tr->done;
  std::atomic<bool>* running = tr->running;
  delete tr;
  {
    std::lock_guard<std::mutex> g(d->mu);
    d->task = nil;
    d->done = true;
  }
  d->cv.notify_all();
  *running = false;
}

@end

namespace rc {

SseClient::~SseClient() {
  stop();
  auto* d = static_cast<Done*>(done_);
  if (!d) return;
  // The stream can't outlive this object: wait it out.
  std::unique_lock<std::mutex> lk(d->mu);
  d->cv.wait(lk, [d] { return d->done; });
  lk.unlock();
  while (running_) std::this_thread::yield();
  delete d;
}

bool SseClient::start(const std::string& url, OnEvent onEvent, OnState onState) {
  if (running_) return false;
  if (!done_) done_ = new Done;
  auto* d = static_cast<Done*>(done_);
  url_ = url;
  onEvent_ = std::move(onEvent);
  onState_ = std::move(onState);
  parser_.reset();
  stopping_ = false;
  @autoreleasepool {
    NSURL* u = [NSURL URLWithString:@(url_.c_str())];
    if (!u) return false;
    NSURLSessionConfiguration* c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.timeoutIntervalForRequest = kSilentSec;
    c.timeoutIntervalForResource = 365.0 * 24 * 3600;
    c.HTTPCookieStorage = nil;
    c.URLCache = nil;
    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    MCSseDelegate* del = [MCSseDelegate new];
    del->t = new Transfer{&parser_, &onEvent_, &onState_, &stopping_, &running_, d};
    NSOperationQueue* q = [NSOperationQueue new];
    q.maxConcurrentOperationCount = 1;
    NSURLSession* s = [NSURLSession sessionWithConfiguration:c delegate:del delegateQueue:q];
    NSMutableURLRequest* req = [NSMutableURLRequest requestWithURL:u];
    [req setValue:@"text/event-stream" forHTTPHeaderField:@"Accept"];
    [req setValue:@"monster-cyberspace/" RC_VERSION forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDataTask* task = [s dataTaskWithRequest:req];
    {
      std::lock_guard<std::mutex> g(d->mu);
      d->done = false;
      d->task = task;
    }
    running_ = true;
    [task resume];
  }
  return true;
}

void SseClient::stop() {
  if (!running_) return;
  stopping_ = true;
  auto* d = static_cast<Done*>(done_);
  std::unique_lock<std::mutex> lk(d->mu);
  [d->task cancel];
  if (!d->cv.wait_for(lk, std::chrono::seconds(2), [d] { return d->done; })) {
    Serial.println("[sse] stop: task still closing");
    return;
  }
  lk.unlock();
  while (running_) std::this_thread::yield();
}

void SseClient::taskMain(void*) {}
void SseClient::run() {}

}  // namespace rc
