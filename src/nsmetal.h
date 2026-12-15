/* SPDX-License-Identifier: GPL-3.0-or-later */
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>

/* Called on the main thread after the Core Graphics writer unlocks
   its surface.  No editor objects cross the render queue boundary.  */
@interface EmacsMetalPresenter : NSObject
- (instancetype)initWithParent:(CALayer *)parent
                       surface:(IOSurfaceRef)surface
                    colorSpace:(CGColorSpaceRef)space
                        verify:(BOOL)verify;
/* The writer is locked for both calls.  Repair runs before any drawing
   with the latest source read-locked.  Record runs after CGContextFlush.  */
- (void)repair:(IOSurfaceRef)writer;
- (BOOL)recordChanges:(IOSurfaceRef)writer bands:(uint64_t)bands;
- (void)submit:(IOSurfaceRef)surface;
- (BOOL)ownsSurface:(IOSurfaceRef)surface;
- (IOSurfaceRef)latestSurface;
- (void)detach;
- (NSArray *)status;
@end
