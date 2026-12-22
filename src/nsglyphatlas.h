/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "core/damage.h"
#import <CoreText/CoreText.h>
#import <Metal/Metal.h>
#import <simd/simd.h>

/* One serial encoder owns the cache.  Coordinates are backing pixels
   measured from the top left.  Color is straight RGBA in target space.  */
#include "core/glyph-scene.h"
_Static_assert (sizeof (struct emacs_scene_glyph) == 12, "geometry keys must have no padding");

struct emacs_fill_stats
{
  size_t backgrounds, decorations, cursors;
  size_t batches, style_slots, style_reuses;
};

@interface EmacsGlyphAtlas : NSObject
/* One immutable target space per layer.  NULL uses device RGB.  */
- (instancetype)initWithDevice:(id<MTLDevice>)device colorSpace:(CGColorSpaceRef)space;
/* Use only the direct API below. Skip the legacy verification pipelines. */
- (instancetype)initForDirectRenderingWithDevice:(id<MTLDevice>)device
                                      colorSpace:(CGColorSpaceRef)space;
/* Reset the page allocation budget once per command buffer.  */
- (void)beginFrame;
/* Direct Metal path. Stage visible runs after beginFrame, encode cache
   misses once before opening the render pass, then draw those same runs.
   One serial command queue per atlas. A NO abandons the entire frame. */
- (BOOL)stageGlyphs:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
               font:(CTFontRef)font scale:(CGFloat)scale bold:(BOOL)bold italic:(BOOL)italic smooth:(BOOL)smooth;
- (BOOL)encodeMasks:(id<MTLCommandBuffer>)command;
- (BOOL)drawGlyphs:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
              font:(CTFontRef)font scale:(CGFloat)scale bold:(BOOL)bold italic:(BOOL)italic smooth:(BOOL)smooth
             color:(vector_float4)color size:(MTLSize)size
           encoder:(id<MTLRenderCommandEncoder>)encoder;
@property (readonly) NSUInteger outlineGlyphs;
@property (readonly) NSUInteger bitmapGlyphs;
/* Newly rasterized outline masks. The hinted subset used Core Text. */
@property (readonly) NSUInteger rasterizedMasks;
@property (readonly) NSUInteger hintedMasks;
/* Encode one ordered run into a BGRA8Unorm render pass.  On failure
   nothing has been drawn and the caller can use the original run.
   Color fonts retain premultiplied CoreText colors and ignore tint.  */
- (BOOL)draw:(const struct emacs_scene_glyph *)glyphs
       count:(NSUInteger)count
        font:(CTFontRef)font
       scale:(CGFloat)scale
       color:(vector_float4)color
        size:(MTLSize)size
     encoder:(id<MTLRenderCommandEncoder>)encoder;
/* Match opaque ink against read-locked BGRA pixels.  Reserve one
   rectangle per color glyph or one per grayscale run in REGIONS
   before emitting any geometry.  */
- (BOOL)drawMatching:(const struct emacs_scene_glyph *)glyphs
               count:(NSUInteger)count font:(CTFontRef)font scale:(CGFloat)scale
            backdrop:(struct emacs_pixel_rect)backdrop
              pixels:(const unsigned char *)pixels stride:(size_t)stride
                size:(MTLSize)size regions:(struct emacs_regions *)regions
             encoder:(id<MTLRenderCommandEncoder>)encoder;
- (struct emacs_fill_stats)drawFills:(const struct emacs_scene_fill *)fills
     count:(NSUInteger)count pixels:(const unsigned char *)pixels stride:(size_t)stride
      size:(MTLSize)size regions:(struct emacs_regions *)regions
   encoder:(id<MTLRenderCommandEncoder>)encoder;
/* Reuse verified opaque areas after all scene and scroll reservations.  */
- (struct emacs_background_stats)drawBackgrounds:(const unsigned char *)pixels
        stride:(size_t)stride serial:(uint64_t)serial changes:(const struct emacs_damage *)changes
       regions:(struct emacs_regions *)regions encoder:(id<MTLRenderCommandEncoder>)encoder;
/* Finish an existing render pass with the disjoint complement of the
   scene and scroll regions.  Zero draws means the caller must blit.  */
- (NSUInteger)drawSurface:(id<MTLTexture>)texture
               rectangles:(const struct emacs_pixel_rect *)rects
                    count:(NSUInteger)count
                  encoder:(id<MTLRenderCommandEncoder>)encoder;
/* Encoded glyph and cell background draws in the current frame.  */
@property (readonly) NSUInteger glyphDraws;
@property (readonly) NSUInteger backdropPixels;
@property (readonly) NSUInteger colorGlyphs;
@property (readonly) NSUInteger hits;
@property (readonly) NSUInteger misses;
@property (readonly) NSUInteger pages;
@end
