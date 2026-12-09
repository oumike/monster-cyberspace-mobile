// SPDX-License-Identifier: GPL-3.0-or-later
// The board's beep and its main-thread hop. A beep is a sine tone made on
// the spot and played through AVAudioEngine on a serial queue; the audio
// session is Ambient, so the silent switch and other apps' audio win.
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

#include <cmath>
#include <cstdint>

namespace applehal {

namespace {

constexpr double kRate = 44100;
constexpr int kMaxMs = 2000;
constexpr int kFadeSamples = 220;  // 5 ms, so the tone doesn't click

dispatch_queue_t audioQueue() {
  static dispatch_queue_t q = dispatch_queue_create("monster.audio", DISPATCH_QUEUE_SERIAL);
  return q;
}

AVAudioEngine* engine;
AVAudioPlayerNode* player;
AVAudioFormat* format;

// audioQueue only.
bool ready() {
  if (engine) return engine.isRunning || [engine startAndReturnError:nil];
#if !TARGET_OS_OSX
  [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryAmbient error:nil];
#endif
  engine = [AVAudioEngine new];
  player = [AVAudioPlayerNode new];
  format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:kRate channels:1];
  [engine attachNode:player];
  [engine connect:player to:engine.mainMixerNode format:format];
  NSError* err = nil;
  if (![engine startAndReturnError:&err]) {
    NSLog(@"[audio] engine: %@", err.localizedDescription);
    return false;
  }
  return true;
}

}  // namespace

void playTone(int freqHz, int ms, uint8_t volumePct) {
  if (freqHz <= 0 || ms <= 0 || volumePct == 0) return;
  if (ms > kMaxMs) ms = kMaxMs;
  dispatch_async(audioQueue(), ^{
    if (!ready()) return;
    const AVAudioFrameCount n = AVAudioFrameCount(kRate * ms / 1000);
    AVAudioPCMBuffer* buf = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:n];
    buf.frameLength = n;
    float* s = buf.floatChannelData[0];
    const float amp = 0.5f * float(volumePct) / 100.0f;
    for (AVAudioFrameCount i = 0; i < n; ++i) {
      float env = 1.0f;
      if (i < kFadeSamples) env = float(i) / kFadeSamples;
      if (n - i < kFadeSamples) env = float(n - i) / kFadeSamples;
      s[i] = amp * env * float(std::sin(2.0 * M_PI * freqHz * i / kRate));
    }
    [player scheduleBuffer:buf atTime:nil options:AVAudioPlayerNodeBufferInterrupts completionHandler:nil];
    if (!player.isPlaying) [player play];
  });
}

void onMain(void (*fn)(int), int arg) {
  dispatch_async(dispatch_get_main_queue(), ^{
    fn(arg);
  });
}

}  // namespace applehal
