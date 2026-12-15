/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "core/regions.h"
#import <CoreText/CoreText.h>
#import <Metal/Metal.h>
#import <simd/simd.h>

/* One serial encoder owns the cache.  Coordinates are backing pixels
   measured from the top left.  Color is straight RGBA in target space.  */
struct EmacsAtlasGlyph
{
  CGGlyph glyph;
  uint16_t phase;
  int x, baseline;
};
_Static_assert (sizeof (struct EmacsAtlasGlyph) == 12, "geometry keys must have no padding");

@interface EmacsGlyphAtlas : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device;
/* Reset the page allocation budget once per command buffer.  */
- (void)beginFrame;
/* Encode one ordered run into a BGRA8Unorm render pass.  On failure
   nothing has been drawn and the caller can use the original run.  */
- (BOOL)draw:(const struct EmacsAtlasGlyph *)glyphs
       count:(NSUInteger)count
        font:(CTFontRef)font
       scale:(CGFloat)scale
       color:(vector_float4)color
        size:(MTLSize)size
     encoder:(id<MTLRenderCommandEncoder>)encoder;
/* Encode a byte-exact opaque rectangle using a per-run color table.
   Pixels must be read-locked BGRA.  Reserve the ink rectangle
   in REGIONS before emitting any geometry.  */
- (BOOL)drawMatching:(const struct EmacsAtlasGlyph *)glyphs
               count:(NSUInteger)count font:(CTFontRef)font scale:(CGFloat)scale
              pixels:(const unsigned char *)pixels stride:(size_t)stride
                size:(MTLSize)size regions:(struct emacs_regions *)regions
             encoder:(id<MTLRenderCommandEncoder>)encoder;
@property (readonly) NSUInteger hits;
@property (readonly) NSUInteger misses;
@property (readonly) NSUInteger pages;
@end
