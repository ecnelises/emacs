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

#import "nsglyphmasks.inc"

static NSString *const shader =
  @"#include <metal_stdlib>\n"
  "using namespace metal;\n"
  "struct SurfaceVertex { float4 position [[position]]; };\n"
  "vertex SurfaceVertex surface_vertex(uint i [[vertex_id]], uint j [[instance_id]],"
  " constant uint4 *rects [[buffer(0)]], constant float2 &size [[buffer(1)]]) {"
  " uint4 r = rects[j];"
  " float2 p = float2(r.xy + uint2(i & 1, i >> 1) * r.zw) / size;"
  " return {float4(p.x*2-1, 1-p.y*2, 0, 1)}; }\n"
  "fragment float4 surface_fragment(SurfaceVertex v [[stage_in]],"
  " texture2d<float, access::read> src [[texture(0)]]) {"
  " return src.read(uint2(v.position.xy)); }\n"
  "struct Quad { int2 origin; uint offset; ushort2 extent; };\n"
  "struct V { float4 position [[position]]; float2 uv; uint base [[flat]]; };\n"
  "vertex V glyph_vertex(uint i [[vertex_id]], uint j [[instance_id]],"
  " constant Quad *q [[buffer(0)]], constant float2 &size [[buffer(1)]]) {"
  " float2 uv = float2(i & 1, i >> 1) * float2(q[j].extent);"
  " float2 p = (float2(q[j].origin) + uv) / size;"
  " return {float4(p.x*2-1, 1-p.y*2, 0, 1), uv, q[j].offset}; }\n"
  "fragment float4 solid_fragment(V v [[stage_in]]) {"
  " return float4(as_type<uchar4>(v.base).bgra) / 255.0f; }\n"
  "fragment float4 pattern_fragment(V v [[stage_in]],"
  " constant uint4 *styles [[buffer(0)]]) {"
  " uint c = v.base;"
  " if ((c >> 24) == 0) {"
  "   uint4 p = styles[c];"
  "   if (p.w) {"
  "     uint row = min(uint(v.uv.y), p.w-1);"
  "     uint x = uint(v.uv.x) % p.z;"
  "     c = styles[p.x + (row*p.z+x)/4][x%4];"
  "   } else c = ((uint(v.position.x) / p.z) & 1u) ? p.y : p.x; }"
  " return float4(as_type<uchar4>(c).bgra) / 255.0f; }\n"
  "fragment float4 color_fragment(V v [[stage_in]],"
  " device const uchar4 *page [[buffer(0)]], constant uint &side [[buffer(2)]]) {"
  " uint2 xy = uint2(v.uv);"
  " return float4(page[v.base + xy.y * side + xy.x].bgra) / 255.0f; }\n"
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
  BOOL bitmap, color;
  NSMutableDictionary<NSNumber *, NSNumber *> *slots;
}
@end
@implementation EmacsGlyphPage
@end

enum { waveKeys = 8, waveSlots = 1 + 8 * 6 / 4 };

@implementation EmacsGlyphAtlas
{
  id<MTLRenderPipelineState> pipeline, solidPipeline, patternPipeline, colorPipeline;
  id<MTLRenderPipelineState> surfacePipeline;
  id colorSpace;
  NSMutableArray<EmacsGlyphPage *> *pool;
  EmacsMaskCache *direct;
  EmacsGlyphPage *current;
  NSUInteger allocations;
  size_t marginBudget, fillBudget;
  struct emacs_background_cache backgrounds;
  struct emacs_wave_tile lastWave[2];
  /* Only a complete, byte-identical style is reusable across calls.
     A second use earns an immutable Metal buffer.  Bound new resource
     creation separately from the frame's glyph page budget.  */
  vector_uint4 waveStyles[waveKeys][waveSlots];
  NSUInteger waveSizes[waveKeys], waveNext, waveAllocations;
  id<MTLBuffer> waveBuffers[waveKeys];
  NSMutableData *scratch;
}

- (void)beginFrame
{
  [direct beginFrame];
  _outlineGlyphs = _bitmapGlyphs = _rasterizedMasks = _hintedMasks = 0;
  allocations = waveAllocations = 0;
  _glyphDraws = _backdropPixels = _colorGlyphs = 0;
  marginBudget = fillBudget = 256 * 1024;
  lastWave[0].period = lastWave[1].period = 0;
}

- (instancetype)initForDirectRenderingWithDevice:(id<MTLDevice>)device
                                      colorSpace:(CGColorSpaceRef)space
{
  if (!(self = [super init])) return nil;
  direct = [[EmacsMaskCache alloc] initWithDevice:device space:space];
  return direct ? self : nil;
}

- (BOOL)stageGlyphs:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
               font:(CTFontRef)font scale:(CGFloat)scale bold:(BOOL)bold italic:(BOOL)italic smooth:(BOOL)smooth
{
  if (!direct)
    direct = [[EmacsMaskCache alloc] initWithDevice:pipeline.device space:(__bridge CGColorSpaceRef)colorSpace];
  if (!direct) return NO;
  NSUInteger hits = direct->hits, misses = direct->misses;
  BOOL ok = [direct stage:glyphs count:count font:font scale:scale italic:italic smooth:smooth];
  _hits += direct->hits - hits;
  _misses += direct->misses - misses;
  return ok;
}

- (BOOL)encodeMasks:(id<MTLCommandBuffer>)command
{
  if (!command) return NO;
  if (!direct) return YES;
  if (![direct encode:command]) return NO;
  _rasterizedMasks = direct->rasterized;
  _hintedMasks = direct->hinted;
  return YES;
}

- (BOOL)drawGlyphs:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
              font:(CTFontRef)font scale:(CGFloat)scale bold:(BOOL)bold italic:(BOOL)italic smooth:(BOOL)smooth
             color:(vector_float4)color size:(MTLSize)size
           encoder:(id<MTLRenderCommandEncoder>)encoder
{
  if (!direct || !direct->encoded || !encoder || !size.width || !size.height
      || !count || count > 65536 || !glyphs)
    return NO;
  EmacsMaskFace *face = [direct face:font scale:scale italic:italic smooth:smooth];
  if (!face) return NO;
  const struct quad *entries = face->quads.bytes;
  vector_float2 extent = {size.width, size.height};
  float weight = bold ? MIN (1., CTFontGetSize (font)*scale*.021) : 0;
  struct quad batch[capacity];
  NSUInteger n = 0;
  for (NSUInteger i = 0; i < count; ++i)
    {
      struct emacs_scene_glyph g = glyphs[i];
      NSNumber *slot = face->slots[@(EMACS_GLYPH_PHASES * g.glyph + g.phase)];
      if (!slot || g.phase >= EMACS_GLYPH_PHASES) return NO;
      struct quad q = entries[slot.unsignedIntValue];
      if (q.width)
        {
          if (__builtin_add_overflow (q.x, g.x, &q.x)
              || __builtin_add_overflow (q.y, g.baseline, &q.y))
            return NO;
          if (q.offset & colorMask) ++_colorGlyphs;
          if (q.offset & (colorMask | bitmapMask)) ++_bitmapGlyphs;
          else ++_outlineGlyphs;
          q.offset &= ~bitmapMask;
          batch[n++] = q;
        }
      if (n && (n == capacity || i + 1 == count))
        {
          [encoder setRenderPipelineState:direct->render];
          [encoder setVertexBytes:batch length:n * sizeof *batch atIndex:0];
          [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
          [encoder setFragmentBuffer:direct->masks offset:0 atIndex:0];
          [encoder setFragmentBytes:&color length:sizeof color atIndex:1];
          [encoder setFragmentBytes:&weight length:sizeof weight atIndex:2];
          [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0
                      vertexCount:4 instanceCount:n];
          ++_glyphDraws;
          n = 0;
        }
    }
  return YES;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device colorSpace:(CGColorSpaceRef)space
{
  self = [super init];
  if (!self)
    return nil;
  colorSpace = (__bridge id)space;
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
  desc.fragmentFunction = [library newFunctionWithName:@"color_fragment"];
  colorPipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  desc.fragmentFunction = [library newFunctionWithName:@"solid_fragment"];
  target.blendingEnabled = NO;
  solidPipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  desc.fragmentFunction = [library newFunctionWithName:@"pattern_fragment"];
  patternPipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  desc.vertexFunction = [library newFunctionWithName:@"surface_vertex"];
  desc.fragmentFunction = [library newFunctionWithName:@"surface_fragment"];
  surfacePipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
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
  CGPoint pos = CGPointMake ((-origin.x + (double) phase / EMACS_GLYPH_PHASES) / scale,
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
  CGPoint pos = {(-origin.x + (double) phase / EMACS_GLYPH_PHASES) / scale, (side + origin.y) / scale};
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

/* Rasterize premultiplied BGRA in the target color space.  The editor
   uses an opaque cell color for exact edges.  Standalone draws retain
   the alpha channel for source-over blending.  */
static BOOL
rasterize_color (CTFontRef font, CGFloat scale, CGGlyph glyph, unsigned phase,
                 CGPoint origin, uint32_t *pixels, uint32_t bg, CGColorSpaceRef space,
                 struct quad *q)
{
  for (size_t i = 0; i < side * side; ++i)
    pixels[i] = bg;
  CGContextRef ctx = CGBitmapContextCreate (pixels, side, side, 8, side * 4, space,
    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
  if (!ctx)
    return NO;
  CGContextScaleCTM (ctx, scale, scale);
  CGPoint pos = {(-origin.x + (double) phase / EMACS_GLYPH_PHASES) / scale, (side + origin.y) / scale};
  CTFontDrawGlyphs (font, &glyph, &pos, 1, ctx);
  CGContextRelease (ctx);
  int left = side, top = side, right = 0, bottom = 0;
  for (int y = 0; y < side; ++y)
    for (int x = 0; x < side; ++x)
      if (pixels[y * side + x] != bg)
        {
          left = MIN (left, x);
          top = MIN (top, y);
          right = MAX (right, x + 1);
          bottom = MAX (bottom, y + 1);
        }
  if (left >= right || !left || !top || right == side || bottom == side)
    return NO;
  q->x += left;
  q->y += top;
  q->width = right - left;
  q->height = bottom - top;
  q->offset += top * side + left;
  return YES;
}

- (BOOL)prepare:(const struct emacs_scene_glyph *)glyphs
       count:(NSUInteger)count
        font:(CTFontRef)font
       scale:(CGFloat)scale
      bitmap:(BOOL)bitmap colorFont:(BOOL)color
  background:(uint32_t)bg quads:(struct quad *)quads
{
  if (!font || !glyphs || !count || count > capacity
      || !(scale > 0) || !isfinite (scale))
    return NO;
  unsigned limit = color ? capacity / 4 : capacity;
  if (count > limit || (color && !colorPipeline))
    return NO;
  if (color && !colorSpace)
    {
      colorSpace = CFBridgingRelease (CGColorSpaceCreateDeviceRGB ());
      if (!colorSpace)
        return NO;
    }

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
          fresh->color = color;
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
          if (g.phase >= EMACS_GLYPH_PHASES)
            return NO;
          NSNumber *key = @(((uint64_t)bg << 32) | (EMACS_GLYPH_PHASES * g.glyph + g.phase));
          NSNumber *slot = slots[key];
          if (slot)
            _hits++;
          else
            {
              if (slots.count == limit)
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
              struct quad metrics = {origin.x, origin.y, offset, w, h};
              if (color)
                {
                  uint32_t *pixels = (uint32_t *)current->buffer.contents + offset;
                  if (!rasterize_color (font, scale, g.glyph, g.phase, origin, pixels,
                                        bg, (__bridge CGColorSpaceRef)colorSpace, &metrics))
                    return NO;
                }
              else if (!(bitmap
                    ? rasterize_bitmap (font, scale, g.glyph, g.phase, origin, dst)
                    : rasterize (font, scale, g.glyph, g.phase, origin, dst)))
                return NO;
              _misses++;
              current->metrics[index] = metrics;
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
  [encoder setRenderPipelineState:current->color ? colorPipeline : pipeline];
  [encoder setVertexBytes:quads length:sizeof *quads * count atIndex:0];
  [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
  [encoder setFragmentBuffer:current->buffer offset:0 atIndex:0];
  [encoder setFragmentBytes:&color length:sizeof color atIndex:1];
  [encoder setFragmentBytes:&dimension length:sizeof dimension atIndex:2];
  [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0
              vertexCount:4 instanceCount:count];
  ++_glyphDraws;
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
  BOOL colorFont = font && (CTFontGetSymbolicTraits (font) & kCTFontColorGlyphsTrait);
  if (!encoder || !size.width || !size.height
      || ![self prepare:glyphs count:count font:font scale:scale
                 bitmap:NO colorFont:colorFont background:0 quads:quads])
    return NO;
  uint32_t unused = 0;
  [encoder setFragmentBytes:&unused length:sizeof unused atIndex:3];
  [self encode:quads count:count color:color size:size encoder:encoder];
  return YES;
}

/* A color run owns a disjoint rectangle per glyph.  Validate the entire
   run before emitting geometry.  Only the rectangle count needs rollback
   because the planner appends and never changes earlier reservations.  */
- (BOOL)drawColor:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
             font:(CTFontRef)font scale:(CGFloat)scale
         backdrop:(struct emacs_pixel_rect)backdrop
           pixels:(const unsigned char *)pixels stride:(size_t)stride
             size:(MTLSize)size regions:(struct emacs_regions *)regions
          encoder:(id<MTLRenderCommandEncoder>)encoder
{
  if (!backdrop.width || !backdrop.height || backdrop.x >= size.width
      || backdrop.y >= size.height || count > capacity / 4)
    return NO;
  uint32_t bg;
  memcpy (&bg, pixels + backdrop.y * stride + (size_t)backdrop.x * 4, 4);
  struct quad q[capacity / 4];
  if (bg >> 24 != 255
      || ![self prepare:glyphs count:count font:font scale:scale
                 bitmap:YES colorFont:YES background:bg quads:q])
    return NO;
  size_t saved = regions->count;
  for (size_t i = 0; i < count; ++i)
    {
      struct emacs_pixel_rect r = {q[i].x, q[i].y, q[i].width, q[i].height};
      if (!emacs_regions_add (regions, r))
        goto reject;
      const uint32_t *texels = (const uint32_t *)current->buffer.contents + q[i].offset;
      for (size_t y = 0; y < r.height; ++y)
        if (memcmp (texels + y * side, pixels + (r.y + y) * stride + (size_t)r.x * 4,
                    (size_t)r.width * 4))
          goto reject;
    }
  [encoder setScissorRect:(MTLScissorRect){0, 0, size.width, size.height}];
  [self encode:q count:count color:(vector_float4){0} size:size encoder:encoder];
  _colorGlyphs += count;
  return YES;
 reject:
  regions->count = saved;
  return NO;
}

- (BOOL)drawMatching:(const struct emacs_scene_glyph *)glyphs
               count:(NSUInteger)count font:(CTFontRef)font scale:(CGFloat)scale
            backdrop:(struct emacs_pixel_rect)backdrop
              pixels:(const unsigned char *)pixels stride:(size_t)stride
                size:(MTLSize)size regions:(struct emacs_regions *)regions
             encoder:(id<MTLRenderCommandEncoder>)encoder
{
  // Reserve the first instance for the verified cell background.
  struct quad instances[capacity + 1];
  struct quad *q = instances + 1;
  if (!encoder || !pixels || !regions || !size.width || !size.height
      || regions->width != size.width || regions->height != size.height
      || size.width > stride / 4 || size.height > SIZE_MAX / stride || !font)
    return NO;
  if (CTFontGetSymbolicTraits (font) & kCTFontColorGlyphsTrait)
    return [self drawColor:glyphs count:count font:font scale:scale backdrop:backdrop
                    pixels:pixels stride:stride size:size regions:regions encoder:encoder];
  if (![self prepare:glyphs count:count font:font scale:scale
               bitmap:YES colorFont:NO background:0 quads:q])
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
  // The background sentinel and glyph masks use the same palette,
  // scissor, pipeline and page.  Keep their primitive order and cap
  // each inline vertex upload at 4096 bytes, including for a full run.
  _Static_assert (capacity * sizeof (struct quad) <= 4096, "inline vertex limit");
  instances[0] = (struct quad){rect.x, rect.y, UINT_MAX, rect.width, rect.height};
  NSUInteger total = x0 < x1 ? count + 1 : 1;
  [self encode:instances count:MIN (total, capacity) color:indexed size:size encoder:encoder];
  if (total > capacity)
    [self encode:instances + capacity count:1 color:indexed size:size encoder:encoder];
  return YES;
}

/* Use backing coordinates throughout.  Integer texel reads with no
   filtering or blending preserve all four channels, including alpha.
   Metal copies each inline rectangle array before this method returns.  */
- (NSUInteger)drawSurface:(id<MTLTexture>)texture
               rectangles:(const struct emacs_pixel_rect *)rects
                    count:(NSUInteger)count
                  encoder:(id<MTLRenderCommandEncoder>)encoder
{
  _Static_assert (sizeof *rects == sizeof (vector_uint4), "Metal rectangle layout");
  if (!surfacePipeline || !encoder || !rects || !count || count > EMACS_MAX_COPIES
      || texture.pixelFormat != MTLPixelFormatBGRA8Unorm)
    return 0;
  vector_float2 extent = {texture.width, texture.height};
  [encoder setRenderPipelineState:surfacePipeline];
  [encoder setScissorRect:(MTLScissorRect){0, 0, texture.width, texture.height}];
  [encoder setFragmentTexture:texture atIndex:0];
  [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
  NSUInteger draws = 0;
  while (count)
    {
      NSUInteger n = MIN (count, 4096 / sizeof *rects);
      [encoder setVertexBytes:rects length:sizeof *rects * n atIndex:0];
      [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0
                  vertexCount:4 instanceCount:n];
      ++draws;
      rects += n;
      count -= n;
    }
  return draws;
}

/* The glyph pipeline also uses fragment index zero.  Rebind a retained
   table when an intervening glyph run separates matching underlines.  */
- (id<MTLBuffer>)waveBuffer:(const vector_uint4 *)styles slots:(NSUInteger)count
                      stats:(struct emacs_fill_stats *)stats
{
  if (!styles[0].w || count > waveSlots || 1 + styles[0].z * styles[0].w / 4 != count)
    return nil;
  size_t bytes = count * sizeof *styles;
  for (NSUInteger i = 0; i < waveKeys; ++i)
    if (waveSizes[i] == count && !memcmp (waveStyles[i], styles, bytes))
      {
        if (waveBuffers[i])
          {
            ++stats->style_reuses;
            return waveBuffers[i];
          }
        if (waveAllocations >= 2)
          return nil;
        ++waveAllocations;
        waveBuffers[i] = [pipeline.device newBufferWithBytes:styles length:bytes
                                                     options:MTLResourceStorageModeShared];
        return waveBuffers[i];
      }
  // The command buffer retains any evicted resource it still needs.
  NSUInteger slot = waveNext++ % waveKeys;
  waveBuffers[slot] = nil;
  waveSizes[slot] = count;
  memcpy (waveStyles[slot], styles, bytes);
  return nil;
}

/* Metal copies inline bytes at encoding time.  A subsequent batch can
   reuse both arrays without touching any in-flight command.  */
- (void)encodeFills:(const struct quad *)batch count:(NSUInteger)n
             styles:(const vector_uint4 *)styles slots:(NSUInteger)patterns
               size:(MTLSize)size encoder:(id<MTLRenderCommandEncoder>)encoder
              stats:(struct emacs_fill_stats *)stats
{
  _Static_assert (EMACS_MAX_REGIONS * sizeof *styles <= 4096, "inline style limit");
  _Static_assert (EMACS_MAX_REGIONS * sizeof *batch <= 4096, "inline quad limit");
  if (n)
    {
      ++stats->batches;
      vector_float2 extent = {size.width, size.height};
      [encoder setRenderPipelineState:patterns ? patternPipeline : solidPipeline];
      if (patterns)
        {
          size_t hits = stats->style_reuses;
          id<MTLBuffer> buffer = [self waveBuffer:styles slots:patterns stats:stats];
          if (stats->style_reuses == hits)
            stats->style_slots += patterns;
          if (buffer)
            [encoder setFragmentBuffer:buffer offset:0 atIndex:0];
          else
            [encoder setFragmentBytes:styles length:sizeof *styles * patterns atIndex:0];
        }
      [encoder setScissorRect:(MTLScissorRect){0, 0, size.width, size.height}];
      [encoder setVertexBytes:batch length:sizeof *batch * n atIndex:0];
      [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
      [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0
                  vertexCount:4 instanceCount:n];
    }
}

- (struct emacs_background_stats)drawBackgrounds:(const unsigned char *)pixels
        stride:(size_t)stride serial:(uint64_t)serial changes:(const struct emacs_damage *)changes
       regions:(struct emacs_regions *)regions encoder:(id<MTLRenderCommandEncoder>)encoder
{
  if (!solidPipeline || regions->width > UINT16_MAX || regions->height > UINT16_MAX)
    return (struct emacs_background_stats){0};

  uint32_t colors[EMACS_BACKGROUND_RUNS];
  size_t first = regions->count;
  struct emacs_background_stats stats = emacs_background_plan (
    &backgrounds, serial, changes, encoder ? pixels : NULL, stride, 128 * 1024, regions, colors);
  if (stats.count)
    {
      struct quad batch[EMACS_BACKGROUND_RUNS];
      for (size_t i = 0; i < stats.count; ++i)
        {
          struct emacs_pixel_rect r = regions->drawn[first + i];
          batch[i] = (struct quad){r.x, r.y, colors[i], r.width, r.height};
        }
      struct emacs_fill_stats fills = {0};
      [self encodeFills:batch count:stats.count styles:NULL slots:0
                   size:MTLSizeMake (regions->width, regions->height, 1)
                encoder:encoder stats:&fills];
    }
  return stats;
}

/* Consecutive solid commands share one draw.  The pixel budget spans
   all batches in a frame, including those separated by glyphs.  */
- (struct emacs_fill_stats)drawFills:(const struct emacs_scene_fill *)fills
     count:(NSUInteger)count pixels:(const unsigned char *)pixels stride:(size_t)stride
      size:(MTLSize)size regions:(struct emacs_regions *)regions
   encoder:(id<MTLRenderCommandEncoder>)encoder
{
  struct emacs_fill_stats stats = {0};
  if (!solidPipeline || !encoder)
    return stats;
  struct quad batch[EMACS_MAX_REGIONS];
  vector_uint4 styles[EMACS_MAX_REGIONS];
  NSUInteger n = 0, patterns = 0;
  for (NSUInteger i = 0; i < count && regions->count < EMACS_MAX_REGIONS; ++i)
    {
      struct emacs_pixel_rect r = fills[i].rect;
      size_t area = (size_t)r.width * r.height;
      if (area > fillBudget || !emacs_fill_period_valid (fills[i]))
        continue;
      fillBudget -= area;
      uint32_t value = fills[i].bgra;
      struct emacs_wave_tile tile;
      vector_uint4 style;
      size_t slots = 0;
      BOOL wave = fills[i].kind == EMACS_FILL_WAVE;
      BOOL dashed = fills[i].kind == EMACS_FILL_DOTS || fills[i].kind == EMACS_FILL_DASHES;
      if (wave)
        {
          uint32_t period = fills[i].period;
          struct emacs_wave_tile *previous = &lastWave[period / 4 - 1];
          if (!patternPipeline)
            continue;
          if (r.width < 2 * period)
            {
              if (!emacs_regions_add_wave_crop (regions, r, period, pixels, stride,
                                                 previous, &tile))
                continue;
            }
          else
            {
              if (!emacs_regions_add_wave (regions, r, period, pixels, stride, &tile))
                continue;
              *previous = tile;
            }
          style = (vector_uint4){0, 0, period, r.height};
          slots = (size_t)period * r.height / 4;
        }
      else if (dashed)
        {
          size_t first = regions->count;
          uint32_t gap, segment = fills[i].period / 2;
          if (!patternPipeline
              || !emacs_regions_add_pattern (regions, r, value, segment,
                                              pixels, stride, &gap))
            continue;
          if (!gap)
            {
              // Each reserved rectangle contributes one instance, so
              // the region limit also bounds this batch.
              for (size_t j = first; j < regions->count; ++j)
                {
                  struct emacs_pixel_rect run = regions->drawn[j];
                  batch[n++] = (struct quad){run.x, run.y, value, run.width, run.height};
                }
              ++stats.decorations;
              continue;
            }
          style = (vector_uint4){value, gap, segment, 0};
        }
      else if (!emacs_regions_add_solid (regions, r, value, pixels, stride))
        continue;

      if (wave || dashed)
        {
          /* Skip tile payloads when comparing headers.  Wave offsets
             are local to this upload, so compare the actual pixels.  */
          size_t index = 0;
          while (index < patterns)
            {
              vector_uint4 old = styles[index];
              if (old.z == style.z && old.w == style.w
                  && (wave ? !memcmp (styles + index + 1, tile.pixels,
                                       slots * sizeof *styles)
                           : old.x == style.x && old.y == style.y))
                break;
              index += 1 + old.z * old.w / 4;
            }
          if (index == patterns)
            {
              if (patterns + 1 + slots > EMACS_MAX_REGIONS)
                {
                  [self encodeFills:batch count:n styles:styles slots:patterns
                               size:size encoder:encoder stats:&stats];
                  n = patterns = index = 0;
                }
              if (wave)
                {
                  style.x = index + 1;
                  memcpy (styles + index + 1, tile.pixels, slots * sizeof *styles);
                }
              styles[index] = style;
              patterns += 1 + slots;
            }
          value = index;
        }
      batch[n++] = (struct quad){r.x, r.y, value, r.width, r.height};
      switch (fills[i].kind)
        {
        case EMACS_FILL_BACKGROUND: ++stats.backgrounds; break;
        case EMACS_FILL_WAVE:
        case EMACS_FILL_DOTS:
        case EMACS_FILL_DASHES:
        case EMACS_FILL_DECORATION: ++stats.decorations; break;
        case EMACS_FILL_CURSOR: ++stats.cursors; break;
        }
    }
  [self encodeFills:batch count:n styles:styles slots:patterns
               size:size encoder:encoder stats:&stats];
  return stats;
}
@end
