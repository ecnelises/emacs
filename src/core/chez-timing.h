// SPDX-License-Identifier: GPL-3.0-or-later
#import <Foundation/Foundation.h>

// Optional fixture observer on one document view. No event contents or
// Scheme callbacks cross the queue. A frame keeps its own immutable token
// even after another event is dequeued or its view is closed.
typedef NS_ENUM (NSUInteger, CFFrameStage) {
  CFFrameAppKitDrawn, CFFrameOffered, CFFrameCoalesced, CFFrameRetired,
  CFFrameCommit, CFFrameGPUStart, CFFrameGPUEnd, CFFrameFailed, CFFramePresented,
  CFFrameStageCount
};
typedef void (^CFFrameTimer) (CFFrameStage, CFTimeInterval);

@protocol CFInputTimer
- (void)dequeuedKeyAt:(NSTimeInterval)eventTime;
// Return nil for unrelated draws. The block may run on any thread.
- (CFFrameTimer)frameStartingAt:(CFTimeInterval)start;
@end
