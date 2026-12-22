/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Direct Metal text. Core Text supplies outlines in the selected fallback
   font. Editor text uses Core Text masks at the display scale.
   The CPU flattens other curves into edges, never a view-sized bitmap.
   The GPU integrates each directed edge over the pixel square. This
   gives horizontal strokes continuous coverage even at small sizes.
   All positions, including glyph phase, are in backing pixels. */
static NSString *const maskShader =
  @"#include <metal_stdlib>\n"
  "using namespace metal;\n"
  "struct Row { uint offset; ushort width, y; uint first, count; };\n"
  "kernel void raster_mask(device const Row *rows [[buffer(0)]],\n"
  " device const float4 *edges [[buffer(1)]], device uchar *atlas [[buffer(2)]],\n"
  " uint r [[threadgroup_position_in_grid]], uint lane [[thread_index_in_threadgroup]]) {\n"
  " Row row = rows[r];\n"
  " float y = float(row.y);\n"
  " for (uint x = lane; x < row.width; x += 32) {\n"
  "   float area = 0;\n"
  "   for (uint i = row.first; i < row.first + row.count; ++i) {\n"
  "     float4 e = edges[i];\n"
  "     float2 ends = clamp(e.xy, y, y+1.0f);\n"
  "     float dy = ends.y - ends.x;\n"
  "     if (dy == 0) continue;\n"
  "     float2 t = fma(ends-e.x, float2(e.w), float2(e.z-float(x)));\n"
  "     float l = min(t.x,t.y), r = max(t.x,t.y);\n"
  "     if (r <= 0) continue;\n"
  "     if (l >= 1) { area += dy; continue; }\n"
  // Mean of saturate(x) on [l,r]. The part inside the pixel is a
  // trapezoid, and any part to its right is a full-height rectangle.
  "     float a = max(l,0.0f), b = min(r,1.0f);\n"
  "     float mean = (a+b)*0.5f;\n"
  "     if (l < 0 || r > 1) mean = ((b-a)*mean + (r-b)) / (r-l);\n"
  "     area += mean * dy;\n"
  "   }\n"
  "   float coverage = saturate(abs(area));\n"
  "   atlas[row.offset+x] = uchar(round(coverage * 255));\n"
  " }\n"
  "}\n"
  "struct Quad { int2 origin; uint offset; ushort2 extent; };\n"
  "struct Vertex { float4 position [[position]]; float2 uv; uint base [[flat]];\n"
  " uint2 extent [[flat]]; };\n"
  "vertex Vertex mask_vertex(uint i [[vertex_id]], uint j [[instance_id]],\n"
  " constant Quad *q [[buffer(0)]], constant float2 &size [[buffer(1)]]) {\n"
  " float2 uv = float2(i & 1, i >> 1) * float2(q[j].extent);\n"
  " float2 p = (float2(q[j].origin) + uv) / size;\n"
  " return {float4(p.x*2-1, 1-p.y*2, 0, 1), uv, q[j].offset, uint2(q[j].extent)}; }\n"
  "fragment float4 mask_fragment(Vertex v [[stage_in]],\n"
  " device const uchar *atlas [[buffer(0)]], constant float4 &ink [[buffer(1)]],\n"
  " constant float &weight [[buffer(2)]]) {\n"
  " uint2 p = min(uint2(v.uv),v.extent-1);\n"
  " uint i = p.y * v.extent.x + p.x;\n"
  " if (v.base & 0x80000000u) {\n"
  "   uint j = (v.base & 0x7fffffffu) + 4*i;\n"
  "   return float4(atlas[j+2],atlas[j+1],atlas[j],atlas[j+3])/255.0f;\n"
  " }\n"
  " i += v.base;\n"
  " float mask = atlas[i];\n"
  " if (weight > 0 && all(p>0u) && all(p+1<v.extent)) {\n"
  "   uchar h = max(atlas[i-1],atlas[i+1]);\n"
  "   uchar d = max(atlas[i-v.extent.x],atlas[i+v.extent.x]);\n"
  "   mask = mix(mask, max(mask,float(max(h,d))),weight);\n"
  " }\n"
  " float a = mask * ink.a / 255.0f;\n"
  " return float4(ink.rgb * a,a); }\n";

enum { maskSide = 256, maskLimit = 24 * 1024 * 1024, maxEdges = 8192 };
struct mask_row
{
  uint32_t offset;
  uint16_t width, y;
  uint32_t first, count;
};
_Static_assert (sizeof (struct mask_row) == 16, "Metal mask row layout");
struct mask_path
{
  vector_float4 *edges;
  CGPoint origin, here, start;
  unsigned count;
  bool failed;
};

static void
mask_line (struct mask_path *path, CGPoint p)
{
  CGPoint a = path->here;
  path->here = p;
  if (path->failed || (float)(a.y - path->origin.y) == (float)(p.y - path->origin.y)) return;
  if (path->count == maxEdges || !isfinite (p.x) || !isfinite (p.y))
    {
      path->failed = true;
      return;
    }
  path->edges[path->count++] = (vector_float4){
    a.y - path->origin.y, p.y - path->origin.y, a.x - path->origin.x, (p.x-a.x)/(p.y-a.y)};
}

static CGPoint
midpoint (CGPoint a, CGPoint b)
{
  return CGPointMake ((a.x+b.x)*.5, (a.y+b.y)*.5);
}

/* De Casteljau subdivision until the control polygon differs from a
   straight segment by less than 1/32 of a backing pixel. */
static void
mask_curve (struct mask_path *path, CGPoint b, CGPoint c, CGPoint d, unsigned depth)
{
  if (path->failed) return;
  CGPoint a = path->here;
  CGFloat x = MAX (fabs (3*b.x-2*a.x-d.x), fabs (3*c.x-2*d.x-a.x));
  CGFloat y = MAX (fabs (3*b.y-2*a.y-d.y), fabs (3*c.y-2*d.y-a.y));
  if (!depth || MAX (x,y) < 3./32)
    {
      mask_line (path, d);
      return;
    }
  CGPoint ab = midpoint (a,b), cd = midpoint (c,d), bc = midpoint (b,c);
  CGPoint l = midpoint (ab,bc), r = midpoint (bc,cd);
  mask_curve (path, ab, l, midpoint (l,r), depth-1);
  mask_curve (path, r, cd, d, depth-1);
}

static void
mask_element (void *opaque, const CGPathElement *element)
{
  struct mask_path *path = opaque;
  const CGPoint *p = element->points;
  switch (element->type)
    {
    case kCGPathElementMoveToPoint:
      mask_line (path, path->start);
      path->here = path->start = *p;
      break;
    case kCGPathElementAddLineToPoint:
      mask_line (path, *p);
      break;
    case kCGPathElementAddQuadCurveToPoint:
      {
        CGPoint a = path->here;
        CGPoint b = {(a.x+2*p[0].x)/3, (a.y+2*p[0].y)/3};
        CGPoint c = {(p[1].x+2*p[0].x)/3, (p[1].y+2*p[0].y)/3};
        mask_curve (path, b, c, p[1], 10);
        break;
      }
    case kCGPathElementAddCurveToPoint:
      mask_curve (path, p[0], p[1], p[2], 10);
      break;
    case kCGPathElementCloseSubpath:
      mask_line (path, path->start);
      break;
    }
}

/* A source font may be different at every script boundary. Keep all
   active faces together, using the same mask storage for every color. */
@interface EmacsMaskFace : NSObject
{
@public
  id font;
  CGFloat scale;
  BOOL italic, color, fit, smooth;
  NSMutableDictionary<NSNumber *, NSNumber *> *slots;
  NSMutableData *quads;
}
@end
@implementation EmacsMaskFace
@end

struct mask_upload { unsigned from, to, length; };
/* High bits of the byte offset identify uploaded glyphs. The shader
   needs the color flag only. The second bit tracks bitmap-only fonts. */
enum { colorMask = 0x80000000u, bitmapMask = 0x40000000u };

@interface EmacsMaskCache : NSObject
{
@public
  id<MTLComputePipelineState> compute;
  id<MTLRenderPipelineState> render;
  id<MTLBuffer> masks;
  NSMutableArray<id<MTLCommandBuffer>> *writers;
  id rgb;
  NSMutableArray<EmacsMaskFace *> *faces;
  EmacsMaskFace *recent;
  CGContextRef fitContext;
  CGGlyph fitIDs[capacity];
  CGPoint fitPositions[capacity];
  struct quad fitRects[capacity];
  unsigned fitCount, fitX, fitY, fitHeight;
  NSMutableData *edges, *rows, *images, *uploads, *scratchEdges;
  NSUInteger used, written, entries, hits, misses, rasterized, hinted;
  uint64_t scanWork;
  BOOL encoded;
}
@end

@implementation EmacsMaskCache
- (void)dealloc
{
  if (fitContext) CGContextRelease (fitContext);
}

- (instancetype)initWithDevice:(id<MTLDevice>)device space:(CGColorSpaceRef)space
{
  if (!(self = [super init])) return nil;
  rgb = space ? (__bridge id)space : CFBridgingRelease (CGColorSpaceCreateDeviceRGB ());
  NSError *error = nil;
  id<MTLLibrary> lib = [device newLibraryWithSource:maskShader options:nil error:&error];
  if (lib)
    {
      compute = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:@"raster_mask"]
                                                     error:&error];
      MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
      d.vertexFunction = [lib newFunctionWithName:@"mask_vertex"];
      d.fragmentFunction = [lib newFunctionWithName:@"mask_fragment"];
      MTLRenderPipelineColorAttachmentDescriptor *a = d.colorAttachments[0];
      a.pixelFormat = MTLPixelFormatBGRA8Unorm;
      a.blendingEnabled = YES;
      a.sourceRGBBlendFactor = a.sourceAlphaBlendFactor = MTLBlendFactorOne;
      a.destinationRGBBlendFactor = a.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
      render = [device newRenderPipelineStateWithDescriptor:d error:&error];
    }
  if (!render || !compute)
    {
      NSLog (@"Metal outline pipeline: %@", error);
      return nil;
    }
  faces = [NSMutableArray array];
  writers = [NSMutableArray array];
  edges = [NSMutableData data];
  rows = [NSMutableData data];
  images = [NSMutableData data];
  uploads = [NSMutableData data];
  scratchEdges = [NSMutableData dataWithLength:maxEdges * sizeof (vector_float4)];
  return self;
}

- (void)beginFrame
{
  /* Do not publish unsubmitted or failed masks as hits. A command queue
     orders writes before all subsequent draws. Old buffers remain alive
     through their Metal command buffers, including after a cache reset. */
  BOOL reset = (!encoded && written != used)
    || used > maskLimit / 2 || entries > 16384 || faces.count > 128;
  for (NSUInteger i = writers.count; i > 0; --i)
    {
      MTLCommandBufferStatus status = writers[i - 1].status;
      if (status == MTLCommandBufferStatusCompleted)
        [writers removeObjectAtIndex:i - 1];
      else if (status < MTLCommandBufferStatusCommitted || status == MTLCommandBufferStatusError)
        reset = YES;
    }
  if (reset)
    {
      [writers removeAllObjects];
      [faces removeAllObjects];
      recent = nil;
      masks = nil;
      written = used = entries = 0;
    }
  edges.length = rows.length = uploads.length = images.length = 0;
  hits = misses = rasterized = hinted = scanWork = 0;
  encoded = NO;
}

- (EmacsMaskFace *)face:(CTFontRef)font scale:(CGFloat)scale italic:(BOOL)italic smooth:(BOOL)smooth
{
  if (!font || !(scale > 0) || !isfinite (scale)) return nil;
  if (recent && recent->font == (__bridge id)font && recent->scale == scale
      && recent->italic == italic && recent->smooth == smooth)
    return recent;
  for (EmacsMaskFace *face in faces)
    if (face->scale == scale && face->italic == italic && face->smooth == smooth
        && CFEqual (font, (__bridge CTFontRef)face->font))
      return recent = face;
  if (faces.count >= 512) return nil;
  EmacsMaskFace *face = [EmacsMaskFace new];
  face->scale = scale;
  face->italic = italic;
  face->smooth = smooth;
  face->font = (__bridge id)font;
  face->color = (CTFontGetSymbolicTraits (font) & kCTFontColorGlyphsTrait) != 0;
  /* Cover the full editor-display! range. Synthetic italic still needs
     the shear in our outline transform. */
  if ((scale == 1 || scale == 2) && CTFontGetSize (font) <= 42 && !italic && !face->color)
    {
      NSNumber *format = CFBridgingRelease (CTFontCopyAttribute (font, kCTFontFormatAttribute));
      face->fit = format.integerValue != kCTFontFormatBitmap;
    }
  face->slots = [NSMutableDictionary dictionary];
  face->quads = [NSMutableData data];
  [faces addObject:face];
  return recent = face;
}

/* Draw one font's new glyphs together on a reusable 64 KiB alpha surface.
   The destinations are byte offsets because images can grow while staging. */
- (BOOL)flushFittedGlyphs:(EmacsMaskFace *)face
{
  if (!fitCount) return YES;
  if (!fitContext)
    {
      fitContext = CGBitmapContextCreate (NULL, maskSide, maskSide, 8, maskSide,
                                         NULL, (CGBitmapInfo)kCGImageAlphaOnly);
      if (!fitContext) return NO;
      CGContextSetAllowsFontSmoothing (fitContext, true);
      CGContextSetAllowsFontSubpixelPositioning (fitContext, true);
      CGContextSetShouldSubpixelQuantizeFonts (fitContext, false);
    }
  unsigned height = fitY + fitHeight;
  CGContextClearRect (fitContext, CGRectMake (0, maskSide - height, maskSide, height));
  // The packing coordinates and clear rectangle stay in backing pixels.
  CGContextSaveGState (fitContext);
  CGContextSetShouldSmoothFonts (fitContext, face->smooth);
  CGContextScaleCTM (fitContext, face->scale, face->scale);
  CTFontDrawGlyphs ((__bridge CTFontRef)face->font, fitIDs, fitPositions, fitCount, fitContext);
  CGContextRestoreGState (fitContext);
  const unsigned char *source = CGBitmapContextGetData (fitContext);
  unsigned char *dest = images.mutableBytes;
  for (unsigned i = 0; i < fitCount; ++i)
    {
      struct quad q = fitRects[i];
      for (unsigned y = 0; y < q.height; ++y)
        memcpy (dest + q.offset + y * q.width, source + (q.y + y) * maskSide + q.x, q.width);
    }
  fitCount = fitX = fitY = fitHeight = 0;
  return YES;
}

- (BOOL)addGlyph:(struct emacs_scene_glyph)g face:(EmacsMaskFace *)face quad:(struct quad *)q
{
  CTFontRef font = (__bridge CTFontRef)face->font;
  CGFloat scale = face->scale;
  CGFloat phase = (CGFloat)g.phase / EMACS_GLYPH_PHASES;
  CGAffineTransform transform = CGAffineTransformMake (scale, 0, face->italic ? .2*scale : 0,
                                                        -scale, phase, 0);
  CGPathRef outline = face->color || face->fit
    ? NULL : CTFontCreatePathForGlyph (font, g.glyph, &transform);
  CGRect bounds;
  if (outline)
    bounds = CGPathGetPathBoundingBox (outline);
  else
    {
      bounds = CTFontGetBoundingRectsForGlyphs (font, kCTFontOrientationHorizontal, &g.glyph, NULL, 1);
      bounds = CGRectApplyAffineTransform (bounds, CGAffineTransformMake (scale, 0, 0, -scale, phase, 0));
    }
  if (CGRectIsEmpty (bounds))
    {
      if (outline) CGPathRelease (outline);
      *q = (struct quad){0};
      return YES;
    }
  CGRect rect = CGRectIntegral (CGRectInset (bounds, -2, -2));
  if (!(rect.size.width > 0 && rect.size.width <= maskSide
        && rect.size.height > 0 && rect.size.height <= maskSide
        && fabs (rect.origin.x) <= 2 * maskSide && fabs (rect.origin.y) <= 2 * maskSide))
    {
      if (outline) CGPathRelease (outline);
      return NO;
    }
  *q = (struct quad){rect.origin.x, rect.origin.y, used, rect.size.width, rect.size.height};
  unsigned bytes = (q->width * q->height * (face->color ? 4 : 1) + 3u) & ~3u;
  if (used + bytes > maskLimit)
    {
      if (outline) CGPathRelease (outline);
      return NO;
    }
  if (outline)
    {
      struct mask_path path = {.edges = scratchEdges.mutableBytes, .origin = rect.origin};
      CGPathApply (outline, &path, mask_element);
      CGPathRelease (outline);
      mask_line (&path, path.start);
      /* Bound GPU work as well as input bytes. Even a small document
         can request a very complex outline at hundreds of font sizes. */
      scanWork += (uint64_t)q->width * q->height * path.count;
      if (path.failed || scanWork > UINT32_MAX
          || edges.length + path.count * sizeof (vector_float4) > 32 * 1024 * 1024
          || rows.length + q->height * sizeof (struct mask_row) > 8 * 1024 * 1024)
        return NO;
      if (!path.count)
        {
          *q = (struct quad){0};
          return YES;
        }
      unsigned first = edges.length / sizeof (vector_float4);
      [edges appendBytes:path.edges length:path.count * sizeof (vector_float4)];
      struct mask_row scan[maskSide];
      for (unsigned y = 0; y < q->height; ++y)
        scan[y] = (struct mask_row){q->offset + y * q->width, q->width, y, first, path.count};
      [rows appendBytes:scan length:q->height * sizeof *scan];
      ++rasterized;
    }
  else
    {
      /* A hinted outline and a bitmap-only font share the same small
         upload path. Only a color glyph needs four bytes per pixel. */
      unsigned offset = images.length, stride = q->width * (face->color ? 4 : 1);
      [images increaseLengthBy:bytes];
      if (face->fit)
        {
          if (fitX + q->width > maskSide)
            {
              fitY += fitHeight;
              fitX = fitHeight = 0;
            }
          if ((fitCount == capacity || fitY + q->height > maskSide)
              && ![self flushFittedGlyphs:face]) return NO;
          fitIDs[fitCount] = g.glyph;
          fitPositions[fitCount] = CGPointMake ((phase + fitX - q->x) / scale,
                                                (maskSide - (int)fitY + q->y) / scale);
          fitRects[fitCount++] = (struct quad){fitX, fitY, offset, q->width, q->height};
          fitX += q->width;
          fitHeight = MAX (fitHeight, q->height);
          ++rasterized;
          ++hinted;
        }
      else
        {
          unsigned char *data = (unsigned char *)images.mutableBytes + offset;
          CGContextRef ctx = CGBitmapContextCreate (data, q->width, q->height, 8, stride,
            face->color ? (__bridge CGColorSpaceRef)rgb : NULL,
            face->color ? kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host
                        : (CGBitmapInfo)kCGImageAlphaOnly);
          if (!ctx) return NO;
          CGContextScaleCTM (ctx, scale, scale);
          CGPoint pos = {(phase - q->x) / scale, (q->height + q->y) / scale};
          CTFontDrawGlyphs (font, &g.glyph, &pos, 1, ctx);
          CGContextRelease (ctx);
        }
      /* Adjacent masks need one blit, even for a page of CJK text.
         A GPU-generated mask in between starts a new range. */
      struct mask_upload *last = uploads.length
        ? (struct mask_upload *)uploads.mutableBytes + uploads.length / sizeof *last - 1 : NULL;
      if (last && last->to + last->length == q->offset
          && last->from + last->length == offset)
        last->length += bytes;
      else
        {
          struct mask_upload copy = {offset, q->offset, bytes};
          [uploads appendBytes:&copy length:sizeof copy];
        }
      if (!face->fit)
        q->offset |= face->color ? colorMask : bitmapMask;
    }
  used += bytes;
  return YES;
}

- (BOOL)stage:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
         font:(CTFontRef)font scale:(CGFloat)scale italic:(BOOL)italic smooth:(BOOL)smooth
{
  EmacsMaskFace *face = [self face:font scale:scale italic:italic smooth:smooth];
  if (!face || encoded || !glyphs || !count || count > 65536) return NO;
  fitCount = fitX = fitY = fitHeight = 0;
  for (NSUInteger i = 0; i < count; ++i)
    {
      struct emacs_scene_glyph g = glyphs[i];
      if (g.phase >= EMACS_GLYPH_PHASES) return NO;
      NSNumber *key = @(EMACS_GLYPH_PHASES * g.glyph + g.phase);
      if (face->slots[key])
        ++hits;
      else
        {
          struct quad q;
          if (entries >= 65536 || ![self addGlyph:g face:face quad:&q]) return NO;
          face->slots[key] = @(face->quads.length / sizeof q);
          [face->quads appendBytes:&q length:sizeof q];
          ++misses;
          ++entries;
        }
    }
  return !fitCount || [self flushFittedGlyphs:face];
}

- (BOOL)encode:(id<MTLCommandBuffer>)command
{
  if (!command || encoded) return NO;
  if (used == written) return encoded = YES;
  id<MTLDevice> device = command.device;
  id<MTLBuffer> old = masks;
  if (used > masks.length)
    {
      NSUInteger size = MAX (masks.length, 512 * 1024);
      while (size < used) size = MIN (2*size, maskLimit);
      masks = [device newBufferWithLength:size options:MTLResourceStorageModePrivate];
      if (!masks) return NO;
      masks.label = @"Editor glyph masks";
    }
  if (uploads.length || (old != masks && written))
    {
      id<MTLBuffer> staging = nil;
      if (uploads.length)
        {
          staging = [device newBufferWithBytes:images.bytes length:images.length
                                       options:MTLResourceStorageModeShared];
          if (!staging) return NO;
        }
      id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
      if (!blit) return NO;
      if (old != masks && written)
        [blit copyFromBuffer:old sourceOffset:0 toBuffer:masks destinationOffset:0 size:written];
      const struct mask_upload *copies = uploads.bytes;
      for (NSUInteger i = 0; i < uploads.length / sizeof *copies; ++i)
        [blit copyFromBuffer:staging sourceOffset:copies[i].from toBuffer:masks
           destinationOffset:copies[i].to size:copies[i].length];
      [blit endEncoding];
    }
  if (rows.length)
    {
      id<MTLBuffer> geometry = [device newBufferWithBytes:edges.bytes length:edges.length
                                                   options:MTLResourceStorageModeShared];
      id<MTLBuffer> scan = [device newBufferWithBytes:rows.bytes length:rows.length
                                              options:MTLResourceStorageModeShared];
      if (!geometry || !scan) return NO;
      id<MTLComputeCommandEncoder> kernel = [command computeCommandEncoder];
      if (!kernel) return NO;
      kernel.label = @"Rasterize new glyph outlines";
      [kernel setComputePipelineState:compute];
      [kernel setBuffer:scan offset:0 atIndex:0];
      [kernel setBuffer:geometry offset:0 atIndex:1];
      [kernel setBuffer:masks offset:0 atIndex:2];
      [kernel dispatchThreadgroups:MTLSizeMake (rows.length / sizeof (struct mask_row), 1, 1)
             threadsPerThreadgroup:MTLSizeMake (32, 1, 1)];
      [kernel endEncoding];
    }
  written = used;
  [writers addObject:command];
  encoded = YES;
  return YES;
}
@end
