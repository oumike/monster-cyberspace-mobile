// SPDX-License-Identifier: GPL-3.0-or-later
// HttpsClient on NSURLSession, as linux/replace/net/https_client.cpp does it
// on libcurl: one shared session keeps connections alive, the system's trust
// store, the ESP build's 15 s timeout and 256 KB body cap, and no redirects.
// The caller's thread waits for the answer, as it does for esp_http_client.
#include "net/https_client.h"

#import <Foundation/Foundation.h>

#include <Arduino.h>

#include <cstring>

#include "core_version.h"

@interface MCNoRedirect : NSObject <NSURLSessionTaskDelegate>
@end

@implementation MCNoRedirect
- (void)URLSession:(NSURLSession*)session
                          task:(NSURLSessionTask*)task
    willPerformHTTPRedirection:(NSHTTPURLResponse*)response
                    newRequest:(NSURLRequest*)request
             completionHandler:(void (^)(NSURLRequest*))completionHandler {
  completionHandler(nil);
}
@end

namespace rc {

namespace {

constexpr const char* kBase = "https://api.cyberspace.online";
constexpr NSUInteger kBodyCap = 256 * 1024;
constexpr NSTimeInterval kTimeoutSec = 15;
// The longest a request may take in all; the timeout above is per silence.
constexpr int64_t kWholeRequestSec = 120;

NSURLSession* session() {
  static NSURLSession* s;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSURLSessionConfiguration* c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.timeoutIntervalForRequest = kTimeoutSec;
    c.HTTPCookieStorage = nil;
    c.URLCache = nil;
    c.HTTPAdditionalHeaders = @{@"User-Agent" : @"monster-cyberspace/" RC_VERSION};
    s = [NSURLSession sessionWithConfiguration:c delegate:[MCNoRedirect new] delegateQueue:nil];
  });
  return s;
}

}  // namespace

HttpsClient::~HttpsClient() { close(); }

void HttpsClient::close() {}

HttpResult HttpsClient::request(const char* method, const std::string& path,
                                const std::string& jsonBody, const std::string& bearer) {
  HttpResult r;
  @autoreleasepool {
    NSString* url = [NSString stringWithFormat:@"%s%s", kBase, path.c_str()];
    NSURL* u = [NSURL URLWithString:url];
    if (!u) {
      r.transportError = true;
      Serial.printf("[http] %s %s failed: bad URL\n", method, path.c_str());
      return r;
    }
    NSMutableURLRequest* req = [NSMutableURLRequest requestWithURL:u];
    req.HTTPMethod = @(method);
    req.timeoutInterval = kTimeoutSec;
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    if (!bearer.empty()) {
      [req setValue:[@"Bearer " stringByAppendingString:@(bearer.c_str())]
          forHTTPHeaderField:@"Authorization"];
    }
    if (!jsonBody.empty()) [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (std::strcmp(method, "GET") != 0 && (!jsonBody.empty() || std::strcmp(method, "DELETE") != 0)) {
      req.HTTPBody = [NSData dataWithBytes:jsonBody.data() length:jsonBody.size()];
    }

    dispatch_semaphore_t doneSem = dispatch_semaphore_create(0);
    __block NSData* data = nil;
    __block NSHTTPURLResponse* response = nil;
    __block NSError* error = nil;
    NSURLSessionDataTask* task =
        [session() dataTaskWithRequest:req
                     completionHandler:^(NSData* d, NSURLResponse* resp, NSError* e) {
                       data = d;
                       response = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse*)resp : nil;
                       error = e;
                       dispatch_semaphore_signal(doneSem);
                     }];
    [task resume];
    if (dispatch_semaphore_wait(doneSem, dispatch_time(DISPATCH_TIME_NOW, kWholeRequestSec * NSEC_PER_SEC)) != 0) {
      [task cancel];
      dispatch_semaphore_wait(doneSem, DISPATCH_TIME_FOREVER);
    }

    const bool overflow = data.length > kBodyCap;
    if (error || !response || overflow) {
      r.transportError = true;
      r.overflow = overflow;
      Serial.printf("[http] %s %s failed: %s\n", method, path.c_str(),
                    overflow ? "body too large"
                    : error  ? error.localizedDescription.UTF8String
                             : "no HTTP response");
      return r;
    }
    r.status = int(response.statusCode);
    Serial.printf("[http] %s %s -> %d\n", method, path.c_str(), r.status);
    if (data.length) r.body.assign(static_cast<const char*>(data.bytes), data.length);
  }
  return r;
}

}  // namespace rc
