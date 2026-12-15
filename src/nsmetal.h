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
- (void)submit:(IOSurfaceRef)surface;
- (BOOL)ownsSurface:(IOSurfaceRef)surface;
- (IOSurfaceRef)latestSurface;
- (void)detach;
- (NSArray *)status;
@end
