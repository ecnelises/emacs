/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsglyphatlas.h"

/* Fixed slots keep each mask on separate cache lines.  Once encoded,
   a slot remains immutable until all commands retaining its buffer
   complete.  A full page is replaced, never overwritten.  */
enum { side = 64, capacity = 256, pageLimit = 4 };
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
  "fragment float4 solid_fragment(V v [[stage_in]]) {"
  " return float4(as_type<uchar4>(v.base).bgra) / 255.0f; }\n"
  "fragment float4 glyph_fragment(V v [[stage_in]],"
  " device const uchar *page [[buffer(0)]], constant float4 &ink [[buffer(1)]],"
  " constant uint &side [[buffer(2)]], constant uchar4 *palette [[buffer(3)]]) {"
  " if (v.base == 0xffffffffu) return float4(palette[0].bgra) / 255;"
  " uint2 xy = min(uint2(v.uv), uint2(side-1));"
  " uchar coverage = page[v.base + xy.y * side + xy.x];"
  " if (ink.a < 0) {"
  "   if (!coverage) discard_fragment();"
  "   return float4(palette[coverage].bgra) / 255; }"
  " float a = ink.a * float(coverage) / 255;"
  " return float4(ink.rgb * a, a); }";

@interface EmacsGlyphPage : NSObject
{
@public
  id<MTLBuffer> buffer;
  struct quad metrics[capacity];
  id font;
  CGFloat scale;
  BOOL bitmap;
  NSMutableDictionary<NSNumber *, NSNumber *> *slots;
}
@end
@implementation EmacsGlyphPage
@end

@implementation EmacsGlyphAtlas
{
  id<MTLRenderPipelineState> pipeline, solidPipeline;
  NSMutableArray<EmacsGlyphPage *> *pool;
  EmacsGlyphPage *current;
  NSUInteger allocations;
  size_t marginBudget;
  NSMutableData *scratch;
}

- (void)beginFrame
{
  allocations = 0;
  _backdropPixels = 0;
  marginBudget = 256 * 1024;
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
  desc.fragmentFunction = [library newFunctionWithName:@"solid_fragment"];
  target.blendingEnabled = NO;
  solidPipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  pool = [NSMutableArray arrayWithCapacity:pageLimit];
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

/* Match the editor bitmap context's font smoothing.  Alpha-only
   contexts use different edge coverage on macOS.  */
static BOOL
rasterize_bitmap (CTFontRef font, CGFloat scale, CGGlyph glyph, unsigned phase,
                  CGPoint origin, unsigned char *mask)
{
  unsigned char pixels[side * side * 4];
  memset (pixels, 255, sizeof pixels);
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB ();
  CGContextRef ctx = CGBitmapContextCreate (pixels, side, side, 8, side * 4, space,
                                           kCGImageAlphaPremultipliedFirst
                                           | kCGBitmapByteOrder32Host);
  CGColorSpaceRelease (space);
  if (!ctx)
    return NO;
  CGFontRef cg = CTFontCopyGraphicsFont (font, NULL);
  if (!cg)
    {
      CGContextRelease (ctx);
      return NO;
    }
  CGContextSetAllowsFontSubpixelPositioning (ctx, true);
  CGContextSetShouldSubpixelPositionFonts (ctx, true);
  CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
  CGContextScaleCTM (ctx, scale, scale);
  CGContextSetFont (ctx, cg);
  CGContextSetFontSize (ctx, CTFontGetSize (font));
  CGPoint pos = {(-origin.x + phase * 0.25) / scale, (side + origin.y) / scale};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  CGContextShowGlyphsAtPositions (ctx, &glyph, &pos, 1);
#pragma clang diagnostic pop
  CGFontRelease (cg);
  CGContextRelease (ctx);
  for (int i = 0; i < side * side; i++)
    mask[i] = 255 - pixels[i * 4];
  return YES;
}

- (BOOL)prepare:(const struct emacs_scene_glyph *)glyphs
       count:(NSUInteger)count
        font:(CTFontRef)font
       scale:(CGFloat)scale
       bitmap:(BOOL)bitmap quads:(struct quad *)quads
{
  if (!font || !glyphs || !count || count > capacity
      || !(scale > 0) || !isfinite (scale)
      || (CTFontGetSymbolicTraits (font) & kCTFontColorGlyphsTrait))
    return NO;

  /* Keep the most recently used page at the end.  Switching fonts
     within a line must not discard the previous font's slots.  */
  current = nil;
  for (EmacsGlyphPage *candidate in pool)
    if (candidate->font == (__bridge id)font && candidate->scale == scale
        && candidate->bitmap == bitmap)
      {
        current = candidate;
        break;
      }
  if (current && current != pool.lastObject)
    {
      [pool removeObjectIdenticalTo:current];
      [pool addObject:current];
    }

  /* Retry a full page once.  Bound new allocations even if fonts
     alternate faster than the pool can retain them.  */
  for (unsigned attempt = 0; attempt < 2; attempt++)
    {
      if (!current || attempt)
        {
          if (allocations >= pageLimit)
            return NO;
          EmacsGlyphPage *fresh = [EmacsGlyphPage new];
          fresh->buffer = [pipeline.device newBufferWithLength:capacity * side * side
                                          options:MTLResourceStorageModeShared];
          if (!fresh->buffer)
            return NO;
          fresh->font = (__bridge id)font;
          fresh->scale = scale;
          fresh->bitmap = bitmap;
          fresh->slots = [NSMutableDictionary dictionary];
          if (current)
            [pool removeLastObject];
          if (pool.count == pageLimit)
            [pool removeObjectAtIndex:0];
          [pool addObject:fresh];
          current = fresh;
          allocations++;
          _pages++;
        }
      NSMutableDictionary *slots = current->slots;
      NSUInteger i;
      for (i = 0; i < count; i++)
        {
          struct emacs_scene_glyph g = glyphs[i];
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
              unsigned char *dst = (unsigned char *)current->buffer.contents + offset;
              if (!(bitmap
                    ? rasterize_bitmap (font, scale, g.glyph, g.phase, origin, dst)
                    : rasterize (font, scale, g.glyph, g.phase, origin, dst)))
                return NO;
              _misses++;
              current->metrics[index] = (struct quad){origin.x, origin.y, offset, w, h};
              slots[key] = slot = @(index);
            }
          struct quad q = current->metrics[slot.unsignedIntValue];
          if (__builtin_add_overflow (g.x, q.x, &q.x)
              || __builtin_add_overflow (g.baseline, q.y, &q.y))
            return NO;
          quads[i] = q;
        }
      if (i == count)
        break;
    }
  return YES;
}

- (void)encode:(const struct quad *)quads count:(NSUInteger)count
         color:(vector_float4)color size:(MTLSize)size
       encoder:(id<MTLRenderCommandEncoder>)encoder
{
  vector_float2 extent = {size.width, size.height};
  unsigned dimension = side;
  [encoder setRenderPipelineState:pipeline];
  [encoder setVertexBytes:quads length:sizeof *quads * count atIndex:0];
  [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
  [encoder setFragmentBuffer:current->buffer offset:0 atIndex:0];
  [encoder setFragmentBytes:&color length:sizeof color atIndex:1];
  [encoder setFragmentBytes:&dimension length:sizeof dimension atIndex:2];
  [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0
              vertexCount:4 instanceCount:count];
}

- (BOOL)draw:(const struct emacs_scene_glyph *)glyphs
       count:(NSUInteger)count
        font:(CTFontRef)font
       scale:(CGFloat)scale
       color:(vector_float4)color
        size:(MTLSize)size
     encoder:(id<MTLRenderCommandEncoder>)encoder
{
  struct quad quads[capacity];
  if (!encoder || !size.width || !size.height
      || ![self prepare:glyphs count:count font:font scale:scale bitmap:NO quads:quads])
    return NO;
  uint32_t unused = 0;
  [encoder setFragmentBytes:&unused length:sizeof unused atIndex:3];
  [self encode:quads count:count color:color size:size encoder:encoder];
  return YES;
}

- (BOOL)drawMatching:(const struct emacs_scene_glyph *)glyphs
               count:(NSUInteger)count font:(CTFontRef)font scale:(CGFloat)scale
            backdrop:(struct emacs_pixel_rect)backdrop
              pixels:(const unsigned char *)pixels stride:(size_t)stride
                size:(MTLSize)size regions:(struct emacs_regions *)regions
             encoder:(id<MTLRenderCommandEncoder>)encoder
{
  struct quad q[capacity];
  if (!encoder || !pixels || !regions || !size.width || !size.height
      || regions->width != size.width || regions->height != size.height
      || size.width > stride / 4 || size.height > SIZE_MAX / stride
      || ![self prepare:glyphs count:count font:font scale:scale bitmap:YES quads:q])
    return NO;

  int left = INT_MAX, right = 0, first = INT_MAX, last = 0;
  for (NSUInteger i = 0; i < count; i++)
    {
      if (q[i].x < 0 || q[i].y < 0
          || (NSUInteger)q[i].x + q[i].width > size.width
          || (NSUInteger)q[i].y + q[i].height > size.height)
        return NO;
      left = MIN (left, q[i].x);
      first = MIN (first, q[i].y);
      right = MAX (right, q[i].x + q[i].width);
      last = MAX (last, q[i].y + q[i].height);
    }
  if (right - left > 16384 || last - first > 128)
    return NO;

  /* Reconstruct non-overlapping ink coverage.  Any later edits,
     clips, decorations or color differences must survive exactly.  */
  size_t span = right - left;
  size_t length = span * (last - first);
  if (!scratch)
    scratch = [NSMutableData data];
  if (scratch.length < length)
    scratch.length = length;
  unsigned char *mask = scratch.mutableBytes;
  memset (mask, 0, length);
  int x0 = right, x1 = left, y0 = last, y1 = first;
  for (NSUInteger i = 0; i < count; i++)
    {
      const unsigned char *src = (const unsigned char *)current->buffer.contents + q[i].offset;
      for (int y = 0; y < q[i].height; y++)
        {
          unsigned char *dst = mask + (q[i].y + y - first) * span + (q[i].x - left);
          for (int x = 0; x < q[i].width; x++)
            if (src[y * side + x])
              {
                if (dst[x])
                  return NO;
                dst[x] = src[y * side + x];
                x0 = MIN (x0, q[i].x + x);
                x1 = MAX (x1, q[i].x + x + 1);
                y0 = MIN (y0, q[i].y + y);
                y1 = MAX (y1, q[i].y + y + 1);
              }
        }
    }
  uint32_t palette[256] = {0};
  vector_float4 indexed = {0, 0, 0, -1};
  struct emacs_pixel_rect rect;
  if (x0 >= x1)
    {
      /* A selected run of spaces has no ink from which to infer a
         palette.  Validate its entire cell area before drawing.  */
      size_t area = (size_t)backdrop.width * backdrop.height;
      if (!area || area > marginBudget || backdrop.width > UINT16_MAX
          || backdrop.height > UINT16_MAX || backdrop.x >= size.width
          || backdrop.y >= size.height)
        return NO;
      marginBudget -= area;
      memcpy (palette, pixels + backdrop.y * stride + (size_t)backdrop.x * 4, 4);
      if (!emacs_regions_add_solid (regions, backdrop, palette[0], pixels, stride))
        return NO;
      _backdropPixels += area;
      rect = backdrop;
    }
  else
    {
      /* Capture the actual destination color transform once per coverage
         level.  Conflicting colors at any level disqualify the entire run.  */
      for (int y = y0; y < y1; y++)
        {
          const unsigned char *p = pixels + y * stride + x0 * 4;
          for (int x = x0; x < x1; x++, p += 4)
            {
              unsigned level = mask[(y - first) * span + (x - left)];
              uint32_t bgra;
              memcpy (&bgra, p, sizeof bgra);
              if (p[3] != 255 || (palette[level] && palette[level] != bgra))
                return NO;
              palette[level] = bgra;
            }
        }
      if (!palette[0] || !palette[255] || palette[0] == palette[255])
        return NO;
      rect = (struct emacs_pixel_rect){x0, y0, x1 - x0, y1 - y0};
      if (backdrop.width
          && emacs_regions_add_backdrop (regions, backdrop, rect, palette[0],
                                         pixels, stride, &marginBudget))
        {
          _backdropPixels += (size_t)backdrop.width * backdrop.height
            - (size_t)rect.width * rect.height;
          rect = backdrop;
        }
      else if (!emacs_regions_add (regions, rect))
        return NO;
    }
  [encoder setScissorRect:(MTLScissorRect){rect.x, rect.y, rect.width, rect.height}];
  [encoder setFragmentBytes:palette length:sizeof palette atIndex:3];
  struct quad background = {rect.x, rect.y, UINT_MAX, rect.width, rect.height};
  [self encode:&background count:1 color:indexed size:size encoder:encoder];
  if (x0 < x1)
    [self encode:q count:count color:indexed size:size encoder:encoder];
  return YES;
}

/* Glyphs and scroll copies already own their final rectangles.  Batch
   the remaining disjoint solid draws without binding a font page.  */
- (struct emacs_fill_stats)drawFills:(const struct emacs_scene_fill *)fills
     count:(NSUInteger)count pixels:(const unsigned char *)pixels stride:(size_t)stride
      size:(MTLSize)size regions:(struct emacs_regions *)regions
   encoder:(id<MTLRenderCommandEncoder>)encoder
{
  struct emacs_fill_stats stats = {0};
  if (!solidPipeline || !encoder)
    return stats;
  struct quad batch[EMACS_MAX_REGIONS];
  NSUInteger n = 0;
  size_t budget = 256 * 1024;
  for (NSUInteger i = 0; i < count && regions->count < EMACS_MAX_REGIONS; ++i)
    {
      struct emacs_pixel_rect r = fills[i].rect;
      size_t area = (size_t)r.width * r.height;
      if (area > budget)
        continue;
      budget -= area;
      if (!emacs_regions_add_solid (regions, r, fills[i].bgra, pixels, stride))
        continue;
      batch[n++] = (struct quad){r.x, r.y, fills[i].bgra, r.width, r.height};
      switch (fills[i].kind)
        {
        case EMACS_FILL_BACKGROUND: ++stats.backgrounds; break;
        case EMACS_FILL_DECORATION: ++stats.decorations; break;
        case EMACS_FILL_CURSOR: ++stats.cursors; break;
        }
    }
  if (n)
    {
      vector_float2 extent = {size.width, size.height};
      [encoder setRenderPipelineState:solidPipeline];
      [encoder setScissorRect:(MTLScissorRect){0, 0, size.width, size.height}];
      [encoder setVertexBytes:batch length:sizeof *batch * n atIndex:0];
      [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
      [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0
                  vertexCount:4 instanceCount:n];
    }
  return stats;
}
@end
