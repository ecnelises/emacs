/* SPDX-License-Identifier: GPL-3.0-or-later */
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>

#import <CoreText/CoreText.h>

#include "core/glyph-scene.h"
#include "core/damage.h"

/* Geometry views remain valid for the lifetime of the immutable scene.  */
@interface EmacsMetalScene : NSObject
@property (readonly) NSUInteger count;
@property (readonly) const struct emacs_glyph_command *commands;
@property (readonly) NSUInteger fillCount;
@property (readonly) const struct emacs_scene_fill *fills;
@property (readonly) const struct emacs_scene_glyph *glyphs;
- (CTFontRef)fontAtIndex:(NSUInteger)index;
@end

@interface EmacsMetalRecorder : NSObject
@property (readonly) NSUInteger count;
- (void)removeAllObjects;
- (void)fill:(CGRect)rect color:(CGColorRef)color kind:(enum emacs_fill_kind)kind
       scale:(CGFloat)scale context:(CGContextRef)ctx;
- (BOOL)append:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
          font:(CTFontRef)font scale:(CGFloat)scale ink:(uint64_t)ink
      backdrop:(struct emacs_pixel_rect)backdrop;
- (EmacsMetalScene *)freeze;
@end

@class EmacsMetalPresenter;
/* Snapshot positions and optionally service a single rectangular clip.
   YES means the bitmap already contains the text.  */
BOOL emacs_metal_record (EmacsMetalRecorder *runs, EmacsMetalPresenter *presenter,
                         CGContextRef context, uint64_t ink,
                         CTFontRef font, CGFloat scale,
                         CGPoint origin, const CGGlyph *glyphs,
                         const CGPoint *positions, int count, CGRect backdrop,
                         void (*draw) (void *), void *opaque);

/* Called on the main thread after the Core Graphics writer unlocks
   its surface.  No editor objects cross the render queue boundary.  */
@interface EmacsMetalPresenter : NSObject
- (instancetype)initWithParent:(CALayer *)parent
                       surface:(IOSurfaceRef)surface
                    colorSpace:(CGColorSpaceRef)space
                        verify:(BOOL)verify;
/* YES transfers the latest surface's read lock to the presenter.
   Resolve before a raw access, publication or generation change.  */
- (BOOL)repair:(IOSurfaceRef)writer defer:(BOOL)defer;
- (void)repairBands:(uint64_t)bands writer:(IOSurfaceRef)writer
              clips:(const struct emacs_damage *)clips;
- (void)discardRepair;
- (BOOL)scroll:(IOSurfaceRef)writer move:(struct emacs_scroll_blit)move
        writes:(uint64_t)bands stepWrites:(uint64_t)stepWrites another:(BOOL)another
         trace:(struct emacs_scroll_trace *)trace;
/* Resolve any outstanding read lock.  Only YES yields a complete
   writer for submission.  NO may return a partially repaired writer
   to the cache with its remaining stale tiles recorded.  */
- (BOOL)recordChanges:(IOSurfaceRef)writer bands:(uint64_t)bands
                clips:(const struct emacs_damage *)clips
               scroll:(struct emacs_scroll_plan *)move
                trace:(const struct emacs_scroll_trace *)trace after:(uint64_t)after;
- (void)submit:(IOSurfaceRef)surface scene:(EmacsMetalScene *)scene
        scroll:(struct emacs_scroll_plan)move drawStart:(uint64_t)drawStart;
/* Main thread only.  A newly queued frame can satisfy one flush
   while its command is in flight and the second slot is free.  */
- (BOOL)consumeSubmittedFrame;
/* A single rectangular clip and an unflipped text axis.  The callback
   runs synchronously and is never retained by the presenter.  */
- (BOOL)paintWave:(CGRect)rect color:(CGColorRef)color context:(CGContextRef)ctx
             draw:(void (*)(void *))draw;
- (BOOL)ownsSurface:(IOSurfaceRef)surface;
/* Main-thread hint only.  Check cache membership and ownership before use.  */
- (IOSurfaceRef)scrollBaseSurface;
- (IOSurfaceRef)latestSurface;
/* Transfer an idle, GPU-initialized writer to the layer cache.  */
- (IOSurfaceRef)takeSpareSurface CF_RETURNS_RETAINED;
- (void)detach;
- (NSArray *)status;
- (NSDictionary<NSString *, NSNumber *> *)metrics;
@end
