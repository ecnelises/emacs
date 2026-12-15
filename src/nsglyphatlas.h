/* SPDX-License-Identifier: GPL-3.0-or-later */
#import <CoreText/CoreText.h>
#import <Metal/Metal.h>
#import <simd/simd.h>

/* One serial encoder owns the cache.  Coordinates are backing pixels
   measured from the top left.  Color is straight RGBA in target space.  */
struct EmacsAtlasGlyph
{
  CGGlyph glyph;
  unsigned phase;
  int x, baseline;
};

@interface EmacsGlyphAtlas : NSObject
- (instancetype)initWithDevice:(id<MTLDevice>)device;
/* Encode one ordered run into a BGRA8Unorm render pass.  On failure
   nothing has been drawn and the caller can use the original run.  */
- (BOOL)draw:(const struct EmacsAtlasGlyph *)glyphs
       count:(NSUInteger)count
        font:(CTFontRef)font
       scale:(CGFloat)scale
       color:(vector_float4)color
        size:(MTLSize)size
     encoder:(id<MTLRenderCommandEncoder>)encoder;
@property (readonly) NSUInteger hits;
@property (readonly) NSUInteger misses;
@property (readonly) NSUInteger pages;
@end
