/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsglyphatlas.h"

/* Fixed slots keep each mask on separate cache lines.  Once encoded,
   a slot remains immutable until all commands retaining its buffer
   complete.  A full page is replaced, never overwritten.  */
enum { side = 64, capacity = 256 };
struct quad
{
  int x, y;
  unsigned offset;
  unsigned short width, height;
};

static NSString *const shader =
  @"#include <metal_stdlib>\n"
  "using namespace metal;\n"
  "struct Quad { int2 origin; uint offset; ushort2 extent; };\n"
  "struct V { float4 position [[position]]; float2 uv; uint base [[flat]]; };\n"
  "vertex V glyph_vertex(uint i [[vertex_id]], uint j [[instance_id]],"
  " constant Quad *q [[buffer(0)]], constant float2 &size [[buffer(1)]]) {"
  " float2 uv = float2(i & 1, i >> 1) * float2(q[j].extent);"
  " float2 p = (float2(q[j].origin) + uv) / size;"
  " return {float4(p.x*2-1, 1-p.y*2, 0, 1), uv, q[j].offset}; }\n"
  "fragment float4 glyph_fragment(V v [[stage_in]],"
  " device const uchar *page [[buffer(0)]], constant float4 &ink [[buffer(1)]],"
  " constant uint &side [[buffer(2)]]) {"
  " uint2 xy = min(uint2(v.uv), uint2(side-1));"
  " float a = ink.a * float(page[v.base + xy.y * side + xy.x]) / 255;"
  " return float4(ink.rgb * a, a); }";

@implementation EmacsGlyphAtlas
{
  id<MTLRenderPipelineState> pipeline;
  id<MTLBuffer> page;
  struct quad metrics[capacity];
  id currentFont;
  CGFloat currentScale;
  NSMutableDictionary<NSNumber *, NSNumber *> *slots;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device
{
  self = [super init];
  if (!self)
    return nil;
  NSError *error = nil;
  id<MTLLibrary> library = [device newLibraryWithSource:shader options:nil error:&error];
  if (!library)
    {
      NSLog (@"Glyph shader failed: %@", error);
      return nil;
    }
  MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
  desc.vertexFunction = [library newFunctionWithName:@"glyph_vertex"];
  desc.fragmentFunction = [library newFunctionWithName:@"glyph_fragment"];
  MTLRenderPipelineColorAttachmentDescriptor *target = desc.colorAttachments[0];
  target.pixelFormat = MTLPixelFormatBGRA8Unorm;
  target.blendingEnabled = YES;
  target.sourceRGBBlendFactor = target.sourceAlphaBlendFactor = MTLBlendFactorOne;
  target.destinationRGBBlendFactor = target.destinationAlphaBlendFactor
    = MTLBlendFactorOneMinusSourceAlpha;
  pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  if (!pipeline)
    {
      NSLog (@"Glyph pipeline failed: %@", error);
      return nil;
    }
  slots = [NSMutableDictionary dictionary];
  return self;
}

static BOOL
rasterize (CTFontRef font, CGFloat scale, CGGlyph glyph, unsigned phase,
           CGPoint origin, void *mask)
{
  CGContextRef ctx = CGBitmapContextCreate (mask, side, side, 8, side, NULL,
                                           (CGBitmapInfo)kCGImageAlphaOnly);
  if (!ctx)
    return NO;
  CGContextClearRect (ctx, CGRectMake (0, 0, side, side));
  CGContextSetAllowsFontSubpixelPositioning (ctx, true);
  CGContextSetShouldSubpixelPositionFonts (ctx, true);
  CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
  CGContextSetShouldSmoothFonts (ctx, false);
  CGContextScaleCTM (ctx, scale, scale);
  CGPoint pos = CGPointMake ((-origin.x + phase * 0.25) / scale,
                             (side + origin.y) / scale);
  CTFontDrawGlyphs (font, &glyph, &pos, 1, ctx);
  CGContextRelease (ctx);
  return YES;
}

- (BOOL)draw:(const struct EmacsAtlasGlyph *)glyphs
       count:(NSUInteger)count
        font:(CTFontRef)font
       scale:(CGFloat)scale
       color:(vector_float4)color
        size:(MTLSize)size
     encoder:(id<MTLRenderCommandEncoder>)encoder
{
  if (!font || !glyphs || !count || count > capacity || !encoder
      || !size.width || !size.height || !(scale > 0) || !isfinite (scale)
      || (CTFontGetSymbolicTraits (font) & kCTFontColorGlyphsTrait))
    return NO;

  /* Reserve enough slots for a complete run before encoding any quads.
     On overflow retry once with an empty page, preserving hot pages
     for runs consisting entirely of hits.  */
  struct quad quads[capacity];
  for (unsigned attempt = 0; attempt < 2; attempt++)
    {
      if (!page || currentFont != (__bridge id)font || currentScale != scale || attempt)
        {
          page = [pipeline.device newBufferWithLength:capacity * side * side
                                 options:MTLResourceStorageModeShared];
          if (!page)
            return NO;
          _pages++;
          [slots removeAllObjects];
          currentFont = (__bridge id)font;
          currentScale = scale;
        }
      NSUInteger i;
      for (i = 0; i < count; i++)
        {
          struct EmacsAtlasGlyph g = glyphs[i];
          if (g.phase >= 4)
            return NO;
          NSNumber *key = @(4u * g.glyph + g.phase);
          NSNumber *slot = slots[key];
          if (slot)
            _hits++;
          else
            {
              if (slots.count == capacity)
                break;
              CGRect bounds = CTFontGetBoundingRectsForGlyphs
                (font, kCTFontOrientationHorizontal, &g.glyph, NULL, 1);
              CGPoint origin = CGPointMake (floor (CGRectGetMinX (bounds) * scale) - 2,
                                            -ceil (CGRectGetMaxY (bounds) * scale) - 2);
              CGFloat w = ceil (CGRectGetMaxX (bounds) * scale) + 3 - origin.x;
              CGFloat h = ceil (-CGRectGetMinY (bounds) * scale) + 2 - origin.y;
              if (!(w > 0 && w <= side && h > 0 && h <= side
                    && fabs (origin.x) <= side && fabs (origin.y) <= side))
                return NO;
              unsigned index = slots.count;
              unsigned offset = index * side * side;
              if (!rasterize (font, scale, g.glyph, g.phase, origin,
                              (char *)page.contents + offset))
                return NO;
              _misses++;
              metrics[index] = (struct quad){origin.x, origin.y, offset, w, h};
              slots[key] = slot = @(index);
            }
          struct quad q = metrics[slot.unsignedIntValue];
          if (__builtin_add_overflow (g.x, q.x, &q.x)
              || __builtin_add_overflow (g.baseline, q.y, &q.y))
            return NO;
          quads[i] = q;
        }
      if (i == count)
        break;
    }
  vector_float2 extent = {size.width, size.height};
  unsigned dimension = side;
  [encoder setRenderPipelineState:pipeline];
  [encoder setVertexBytes:quads length:sizeof *quads * count atIndex:0];
  [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
  [encoder setFragmentBuffer:page offset:0 atIndex:0];
  [encoder setFragmentBytes:&color length:sizeof color atIndex:1];
  [encoder setFragmentBytes:&dimension length:sizeof dimension atIndex:2];
  [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0
              vertexCount:4 instanceCount:count];
  return YES;
}
@end
