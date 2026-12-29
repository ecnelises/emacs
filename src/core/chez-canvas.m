// SPDX-License-Identifier: GPL-3.0-or-later
#import "chez-canvas.h"
#import "../nsglyphatlas.h"
#import <QuartzCore/CAMetalLayer.h>
#include <stdatomic.h>

@protocol CFCanvasBackground
@property (readonly) NSColor *backgroundColor;
@end

void
cf_draw_cursor (CFTextFrame *packet, NSRect r, NSColor *ink, CFCursorStyle style, CGFloat scale)
{
  CGFloat width = MAX (1, 2 / MAX (scale, 1));
  NSRect parts[4];
  int n = 0;
  switch (style)
    {
    case CFCursorBar:
    case CFCursorWideBar:
      r.size.width = style == CFCursorWideBar ? 2 : width;
      parts[n++] = r;
      break;
    case CFCursorBox:
      parts[n++] = NSMakeRect (NSMinX (r), NSMinY (r), width, NSHeight (r));
      parts[n++] = NSMakeRect (NSMaxX (r) - width, NSMinY (r), width, NSHeight (r));
      parts[n++] = NSMakeRect (NSMinX (r), NSMinY (r), NSWidth (r), width);
      parts[n++] = NSMakeRect (NSMinX (r), NSMaxY (r) - width, NSWidth (r), width);
      break;
    case CFCursorHBar:
      parts[n++] = NSMakeRect (NSMinX (r), NSMaxY (r) - 2, NSWidth (r), 2);
      break;
    }
  if (!packet) [ink setFill];
  for (int i = 0; i < n; ++i)
    if (packet) [packet fill:parts[i] color:ink above:YES];
    else NSRectFill (parts[i]);
}

// These arrays are populated on the main thread. No AppKit colors,
// ranges, text, layout managers or references to the view cross queues.
struct TextRun
{
  vector_float4 ink;
  unsigned first, count, fontIndex;
  BOOL bold, italic, smooth;
};
struct TextRect
{
  vector_float4 bounds, rgba;
};

static vector_float4
rgba (NSColor *color)
{
  NSColor *c = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  return (vector_float4){c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent};
}

static float
brightness (vector_float4 color)
{
  return .299f * color.r + .587f * color.g + .114f * color.b;
}

// Composite only the scanline needed for this baseline. Respect the same
// ordering and alpha as the Metal background pass, including selections.
static void
background_row (float *row, unsigned width, int y, float paper,
                const struct TextRect *rects, NSUInteger count)
{
  for (unsigned x = 0; x < width; ++x) row[x] = paper;
  for (NSUInteger i = 0; i < count; ++i)
    {
      vector_float4 r = rects[i].bounds;
      if (y < r.y || y >= r.y + r.w) continue;
      float a = rects[i].rgba.a, value = brightness (rects[i].rgba) * a;
      unsigned end = MIN (width, r.x + r.z);
      for (unsigned x = r.x; x < end; ++x)
        row[x] = value + (1 - a) * row[x];
    }
}

static id<MTLTexture> preview_texture (NSImage *image, CGFloat scale);

@implementation CFTextFrame
{
@public
  NSMutableArray *fonts, *textures;
  NSMutableData *pictures;
  BOOL imageFailed;
  NSMutableData *geometry, *runs, *behind, *aboveText;
  vector_float4 paper;
  NSRect viewport;
  CGFloat scale;
  NSUInteger missing;
  BOOL retriedSize;
  CFTimeInterval start;
}

- (instancetype)initWithView:(NSView *)view visible:(NSRect)visible scale:(CGFloat)s
{
  if ((self = [super init]))
    {
      fonts = [NSMutableArray array];
      geometry = [NSMutableData data];
      runs = [NSMutableData data];
      behind = [NSMutableData data];
      aboveText = [NSMutableData data];
      paper = rgba ([(id<CFCanvasBackground>)view backgroundColor]);
      viewport = visible;
      scale = s;
    }
  return self;
}

- (void)glyphs:(const CGGlyph *)glyphs positions:(const CGPoint *)positions
         count:(NSInteger)n font:(NSFont *)font ink:(NSColor *)ink
          bold:(BOOL)bold italic:(BOOL)italic
{
  struct emacs_scene_glyph batch[64];
  if ([font.fontName containsString:@"LastResort"]) missing += n;
  vector_float4 color = rgba (ink);
  for (NSInteger i = 0; i < n;)
    {
      unsigned count = 0;
      while (i < n && count < 64)
        {
          CGPoint p = positions[i];
          CGGlyph g = glyphs[i++];
          CGFloat x = (p.x - NSMinX (viewport)) * scale;
          CGFloat y = (p.y - NSMinY (viewport)) * scale;
          if (g == NSNullGlyph || !isfinite (x) || !isfinite (y)
              || x < -512 || y < -512 || x > 65536 || y > 65536) continue;
          long exact = lround (x * EMACS_GLYPH_PHASES);
          int left = floor ((double)exact / EMACS_GLYPH_PHASES);
          batch[count++] = (struct emacs_scene_glyph){
            g, exact - left * EMACS_GLYPH_PHASES, left, lround (y)};
        }
      if (!count) continue;
      struct TextRun run = { color, (unsigned)(geometry.length / sizeof batch[0]), count,
                             (unsigned)fonts.count, bold, italic, YES };
      [geometry appendBytes:batch length:count * sizeof batch[0]];
      [fonts addObject:font];
      [runs appendBytes:&run length:sizeof run];
    }
}

- (void)image:(NSImage *)image inRect:(NSRect)rect
{
  if (!NSIntersectsRect (rect, viewport)) return;
  id<MTLTexture> texture = preview_texture (image, scale);
  if (!texture) { imageFailed = YES; return; }
  if (!pictures) { pictures = [NSMutableData data]; textures = [NSMutableArray array]; }
  // Keep the full quad. The GPU clips its edges without stretching the
  // remaining part of an image as it scrolls out of the viewport.
  struct TextRect item = {{round ((NSMinX (rect) - NSMinX (viewport)) * scale),
                           round ((NSMinY (rect) - NSMinY (viewport)) * scale),
                           texture.width, texture.height}, {0}};
  [pictures appendBytes:&item length:sizeof item];
  [textures addObject:texture];
}

- (void)fill:(NSRect)rect color:(NSColor *)color above:(BOOL)above
{
  NSRect r = NSIntersectionRect (rect, viewport);
  if (!color || NSIsEmptyRect (r)) return;
  float x = round ((NSMinX (r) - NSMinX (viewport)) * scale);
  float y = round ((NSMinY (r) - NSMinY (viewport)) * scale);
  struct TextRect item = {{x, y,
      MAX (1, round ((NSMaxX (r) - NSMinX (viewport)) * scale) - x),
      MAX (1, round ((NSMaxY (r) - NSMinY (viewport)) * scale) - y)}, rgba (color)};
  [(above ? aboveText : behind) appendBytes:&item length:sizeof item];
}

// Resolve after recording all fills. A single TextKit or terminal run can
// cross several backgrounds. Keep staging and drawing on the same face.
- (NSData *)runsForWidth:(unsigned)width
{
  if (scale < 2 || !runs.length) return runs;
  const struct emacs_scene_glyph *glyphs = geometry.bytes;
  struct TextRun *items = runs.mutableBytes;
  float base = brightness (paper);
  NSUInteger backgrounds = behind.length / sizeof (struct TextRect);
  if (!backgrounds)
    {
      for (NSUInteger i = 0; i < fonts.count; ++i)
        items[i].smooth = brightness (items[i].ink) <= base;
      return runs;
    }

  NSMutableData *resolved = [NSMutableData dataWithCapacity:runs.length];
  NSMutableData *storage = [NSMutableData dataWithLength:width * sizeof (float)];
  float *row = storage.mutableBytes;
  int cachedY = INT_MIN;
  for (NSUInteger i = 0; i < fonts.count; ++i)
    {
      struct TextRun run = items[i];
      float ink = brightness (run.ink);
      unsigned end = run.first + run.count;
      for (unsigned j = run.first; j < end; ++j)
        {
          // Sample just inside the cell, above the baseline.
          int x = glyphs[j].x + 1, y = glyphs[j].baseline - 1;
          if (cachedY != y)
            {
              background_row (row, width, y, base, behind.bytes, backgrounds);
              cachedY = y;
            }
          BOOL smooth = ink <= ((unsigned)x < width ? row[x] : base);
          if (j != run.first && smooth != run.smooth)
            {
              run.count = j - run.first;
              [resolved appendBytes:&run length:sizeof run];
              run.first = j;
            }
          run.smooth = smooth;
        }
      run.count = end - run.first;
      [resolved appendBytes:&run length:sizeof run];
    }
  return resolved;
}
@end

static NSString *const paint =
  @"#include <metal_stdlib>\n"
  "using namespace metal;\n"
  "struct Rect { float4 bounds, rgba; };"
  "struct V { float4 position [[position]]; float4 rgba [[flat]]; float2 uv; };"
  "vertex V rectVertex(uint i [[vertex_id]], uint j [[instance_id]],"
  "  constant Rect *rs [[buffer(0)]], constant float2 &size [[buffer(1)]]) {"
  "  Rect r=rs[j]; float2 p=(r.bounds.xy + r.bounds.zw * float2(i&1,i>>1)) / size;"
  "  return {float4(p.x*2-1,1-p.y*2,0,1), r.rgba, float2(i&1,i>>1)}; }"
  "fragment float4 picture(V v [[stage_in]], texture2d<float> tex [[texture(0)]]) {"
  "  constexpr sampler s(filter::linear, address::clamp_to_edge); return tex.sample(s,v.uv); }"
  "fragment float4 rectFragment(V v [[stage_in]]) {"
  "  return float4(v.rgba.rgb*v.rgba.a,v.rgba.a); }";

// One queue, cache and pipeline set for all panes and viewport sizes.
// All access to the atlas is serialized, including the order of commits.
@interface CFTextDevice : NSObject
{
@public
  id<MTLDevice> device;
  dispatch_queue_t worker;
  id<MTLCommandQueue> queue;
  EmacsGlyphAtlas *atlas;
  id<MTLRenderPipelineState> boxes, images;
  atomic_ulong failures;
}
@end

@implementation CFTextDevice
+ (instancetype)shared
{
  static CFTextDevice *engine;
  static dispatch_once_t once;
  dispatch_once (&once, ^{
    CFTextDevice *instance = [CFTextDevice new];
    atomic_init (&instance->failures, 0);
    instance->device = MTLCreateSystemDefaultDevice ();
    instance->queue = [instance->device newCommandQueue];
    instance->worker = dispatch_queue_create ("com.ecnelises.emacs.gpu", DISPATCH_QUEUE_SERIAL);
    if (instance->queue) engine = instance;
  });
  return engine;
}

- (BOOL)prepare
{
  if (boxes && images && atlas) return YES;
  NSError *error = nil;
  id<MTLLibrary> library = [device newLibraryWithSource:paint options:nil error:&error];
  if (!library) { NSLog (@"Metal rectangle shader: %@", error); return NO; }
  MTLRenderPipelineDescriptor *desc = [MTLRenderPipelineDescriptor new];
  desc.vertexFunction = [library newFunctionWithName:@"rectVertex"];
  desc.fragmentFunction = [library newFunctionWithName:@"rectFragment"];
  MTLRenderPipelineColorAttachmentDescriptor *target = desc.colorAttachments[0];
  target.pixelFormat = MTLPixelFormatBGRA8Unorm;
  target.blendingEnabled = YES;
  target.sourceRGBBlendFactor = target.sourceAlphaBlendFactor = MTLBlendFactorOne;
  target.destinationRGBBlendFactor = target.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
  boxes = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  if (!boxes) { NSLog (@"Metal rectangle pipeline: %@", error); return NO; }
  desc.fragmentFunction = [library newFunctionWithName:@"picture"];
  images = [device newRenderPipelineStateWithDescriptor:desc error:&error];
  if (!images) { NSLog (@"Metal picture pipeline: %@", error); return NO; }
  CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
  atlas = [[EmacsGlyphAtlas alloc] initForDirectRenderingWithDevice:device colorSpace:space];
  CGColorSpaceRelease (space);
  return atlas != nil;
}

- (void)rectangles:(NSData *)data size:(MTLSize)size encoder:(id<MTLRenderCommandEncoder>)encoder
{
  if (!data.length) return;
  NSUInteger count = data.length / sizeof (struct TextRect);
  const struct TextRect *p = data.bytes;
  vector_float2 extent = {size.width, size.height};
  [encoder setRenderPipelineState:boxes];
  [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
  while (count)
    {
      NSUInteger n = MIN (count, 120UL);
      [encoder setVertexBytes:p length:n * sizeof *p atIndex:0];
      [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:n];
      count -= n;
      p += n;
    }
}

- (BOOL)encode:(CFTextFrame *)frame command:(id<MTLCommandBuffer>)command
        target:(id<MTLTexture>)target detached:(const atomic_bool *)detached
{
  if (frame->imageFailed) return NO;
  [atlas beginFrame];
  __attribute__((objc_precise_lifetime)) NSData *resolved = [frame runsForWidth:(unsigned)target.width];
  const struct TextRun *runs = resolved.bytes;
  const struct emacs_scene_glyph *glyphs = frame->geometry.bytes;
  NSUInteger n = resolved.length / sizeof *runs;
  for (NSUInteger i = 0; i < n; ++i)
    {
      if (atomic_load (detached)) return NO;
      struct TextRun run = runs[i];
      if (![atlas stageGlyphs:glyphs + run.first count:run.count
                         font:(__bridge CTFontRef)frame->fonts[run.fontIndex] scale:frame->scale
                         bold:run.bold italic:run.italic smooth:run.smooth]) return NO;
    }
  if (atomic_load (detached) || ![atlas encodeMasks:command]) return NO;
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  MTLRenderPassColorAttachmentDescriptor *color = pass.colorAttachments[0];
  color.texture = target;
  color.loadAction = MTLLoadActionClear;
  color.storeAction = MTLStoreActionStore;
  vector_float4 paper = frame->paper;
  color.clearColor = MTLClearColorMake (paper.r, paper.g, paper.b, 1);
  MTLSize size = MTLSizeMake (target.width, target.height, 1);
  id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
  if (!encoder) return NO;
  [self rectangles:frame->behind size:size encoder:encoder];
  BOOL ok = YES;
  for (NSUInteger i = 0; i < n; ++i)
    {
      struct TextRun run = runs[i];
      if (atomic_load (detached) || ![atlas drawGlyphs:glyphs + run.first count:run.count
                        font:(__bridge CTFontRef)frame->fonts[run.fontIndex] scale:frame->scale
                        bold:run.bold italic:run.italic smooth:run.smooth color:run.ink size:size encoder:encoder])
        { ok = NO; break; }
    }
  if (ok && frame->textures.count)
    {
      vector_float2 extent = {(float)size.width, (float)size.height};
      [encoder setRenderPipelineState:images];
      [encoder setVertexBytes:&extent length:sizeof extent atIndex:1];
      const struct TextRect *rects = frame->pictures.bytes;
      NSUInteger index = 0;
      for (id<MTLTexture> texture in frame->textures)
        {
          [encoder setVertexBytes:rects + index++ length:sizeof *rects atIndex:0];
          [encoder setFragmentTexture:texture atIndex:0];
          [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        }
    }
  if (ok) [self rectangles:frame->aboveText size:size encoder:encoder];
  [encoder endEncoding];
  return ok;
}
@end

// Org supplies immutable thumbnails and tinted formula images. Rasterize
// just the preview on the main thread, once per image and backing scale.
// Only the uploaded texture and its destination cross to the render queue.
static id<MTLTexture>
preview_texture (NSImage *image, CGFloat scale)
{
  static NSCache *cache;
  if (!cache) { cache = [NSCache new]; cache.totalCostLimit = 32 << 20; }
  NSArray *key = @[image, @(scale)];
  id<MTLTexture> texture = [cache objectForKey:key];
  if (texture) return texture;
  NSUInteger w = ceil (image.size.width * scale), h = ceil (image.size.height * scale);
  if (!w || !h || w > 4096 || h > 4096 || w * h > (2 << 20)) return nil;
  CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate (NULL, w, h, 8, 4 * w, space,
    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
  CGColorSpaceRelease (space);
  if (!ctx) return nil;
  CGContextTranslateCTM (ctx, 0, h);
  CGContextScaleCTM (ctx, scale, -scale);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
  [image drawInRect:(NSRect){NSZeroPoint, image.size} fromRect:NSZeroRect
           operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nil];
  [NSGraphicsContext restoreGraphicsState];
  MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                    width:w height:h mipmapped:NO];
  desc.usage = MTLTextureUsageShaderRead;
  CFTextDevice *engine = [CFTextDevice shared];
  if (engine) texture = [engine->device newTextureWithDescriptor:desc];
  [texture replaceRegion:MTLRegionMake2D (0, 0, w, h) mipmapLevel:0
               withBytes:CGBitmapContextGetData (ctx) bytesPerRow:4 * w];
  CGContextRelease (ctx);
  if (texture) [cache setObject:texture forKey:key cost:4 * w * h];
  return texture;
}

static NSNumber *
p95 (const double *samples, NSUInteger count)
{
  NSUInteger n = MIN (count, 128UL);
  NSMutableArray *sorted = [NSMutableArray arrayWithCapacity:n];
  for (NSUInteger i = 0; i < n; i++) [sorted addObject:@(samples[i])];
  [sorted sortUsingSelector:@selector(compare:)];
  return n ? sorted[(95 * n - 1) / 100] : @0;
}

static BOOL
valid_drawable (NSRect visible, CGFloat scale)
{
  CGFloat width = round (NSWidth (visible) * scale);
  CGFloat height = round (NSHeight (visible) * scale);
  return scale > 0 && width >= 1 && height >= 1 && width <= 16384 && height <= 16384
    && width * height <= 40000000;
}

@implementation CFMetalCanvas
{
  __weak NSView *owner;
  CFTextDevice *engine;
  CAMetalLayer *layer;
  CFTextFrame *next;
  atomic_bool detached;
  BOOL copying, busy;
  NSUInteger misses, timeouts;
  NSUInteger offered, coalesced, completed, feedback, gpuSamples, skipped;
  NSUInteger outlines, bitmaps, rasterized, hinted, glyphs, backgrounds, decorations, missing;
  double prepare[128], gpu[128], display[128];
}

- (instancetype)initWithView:(NSView *)view visible:(NSRect)visible scale:(CGFloat)scale
{
  if ((self = [super init]))
    {
      atomic_init (&detached, false);
      if (!valid_drawable (visible, scale)) return nil;
      engine = [CFTextDevice shared];
      if (!engine) return nil;
      owner = view;
      layer = [CAMetalLayer layer];
      layer.device = engine->device;
      layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
      copying = getenv ("CHEZ_TEST_GPU_READBACK") != NULL;
      layer.framebufferOnly = !copying;
      layer.opaque = YES;
      layer.contentsScale = scale;
      layer.frame = visible;
      layer.contentsGravity = kCAGravityTopLeft;
      layer.drawableSize = CGSizeMake (round (NSWidth (visible) * scale), round (NSHeight (visible) * scale));
      CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
      layer.colorspace = space;
      CGColorSpaceRelease (space);
      // TextKit paints the backing during first acquisition.
      // Leave it visible until the first opaque Metal frame arrives.
      // Rulers share the scroll view's paper. An opaque layer fill
      // would cover the native labels when replaying the view tree.
      if (![view isKindOfClass:NSTextView.class] && ![view isKindOfClass:NSRulerView.class])
        layer.backgroundColor = [(id<CFCanvasBackground>)view backgroundColor].CGColor;
      [view.layer insertSublayer:layer atIndex:0];
    }
  return self;
}

- (BOOL)matches:(NSView *)view visible:(NSRect)visible scale:(CGFloat)scale
{
  return !atomic_load (&detached) && layer.superlayer == view.layer && scale == layer.contentsScale
    && (NSEqualSizes (layer.bounds.size, visible.size)
        || (view.inLiveResize && valid_drawable (visible, scale)));
}

- (void)detach
{
  atomic_store (&detached, true);
  owner = nil;
  CFFrameTimer retired;
  @synchronized (self) { retired = next.timer; next = nil; }
  if (retired) retired (CFFrameRetired, CACurrentMediaTime ());
  [layer removeFromSuperlayer];
}

- (NSDictionary *)metrics
{
  return @{@"direct": @YES, @"failed": @(_failed), @"offered": @(offered),
           @"completed": @(completed), @"coalesced": @(coalesced),
           @"drawableTimeouts": @(timeouts),
           @"lastResortGlyphs": @(missing),
           @"checked": @0, @"errors": @(_failed ? 1 : 0),
           @"atlasGlyphs": @(glyphs), @"outlineGlyphs": @(outlines), @"bitmapGlyphs": @(bitmaps),
           @"rasterizedMasks": @(rasterized), @"hintedMasks": @(hinted), @"backgrounds": @(backgrounds),
           @"decorations": @(decorations), @"readbacks": @(copying ? completed : 0),
           @"width": @(layer.drawableSize.width), @"height": @(layer.drawableSize.height),
           @"presented": @(feedback), @"skipped": @(skipped), @"gpuSamples": @(gpuSamples),
           @"prepareP95ms": p95 (prepare, offered), @"gpuP95ms": p95 (gpu, gpuSamples),
           @"offerToDisplayP95ms": p95 (display, feedback)};
}

// One in flight and one latest frame per pane. Wait for drawable
// availability only on the render queue. Never accumulate views or retain
// a stale display list on the main thread during rapid scrolling.
- (void)submit:(CFTextFrame *)frame visible:(NSRect)visible start:(CFTimeInterval)start
{
  if (_failed || atomic_load (&detached)) return;
  // Keep the previous drawable visible during a drag. Replacing the
  // entire layer on every event can retire every frame before display.
  if (!NSEqualSizes (layer.bounds.size, visible.size))
    {
      layer.drawableSize = CGSizeMake (round (NSWidth (visible) * frame->scale),
                                       round (NSHeight (visible) * frame->scale));
      _readback = nil;
    }
  layer.frame = visible;
  frame->start = CACurrentMediaTime ();
  prepare[offered++ % 128] = (frame->start - start) * 1000.;
  if (frame.timer) frame.timer (CFFrameOffered, frame->start);
  CFFrameTimer replaced = nil;
  @synchronized (self)
    {
      if (next) { coalesced++; replaced = next.timer; }
      next = frame;
    }
  if (replaced) replaced (CFFrameCoalesced, frame->start);
  if (!busy) [self enqueue];
}

- (void)finish:(BOOL)ok
{
  busy = NO;
  misses = 0;
  if (!owner) return;
  if (!ok)
    {
      _failed = YES;
      CFFrameTimer retired = next.timer;
      next = nil;
      if (retired) retired (CFFrameRetired, CACurrentMediaTime ());
      [owner setNeedsDisplay:YES];
    }
  else if (next) [self enqueue];
}

// Leave the latest frame in the slot and keep busy set during backoff.
// New submissions replace it without starting more drawable requests.
- (void)drawableUnavailable
{
  if (!owner) return;
  ++timeouts;
  if (++misses >= 3) { [self finish:NO]; return; }
  __weak CFMetalCanvas *weak = self;
  dispatch_after (dispatch_time (DISPATCH_TIME_NOW, misses * 50 * NSEC_PER_MSEC),
                  dispatch_get_main_queue (), ^{ [weak enqueue]; });
}

- (void)enqueue
{
  if (!owner) return;
  busy = YES;
  __weak CFMetalCanvas *weak = self;
  dispatch_async (engine->worker, ^{
    @autoreleasepool
      {
        CFMetalCanvas *canvas = weak;
        if (canvas && ![canvas render] && !atomic_load (&canvas->detached))
          dispatch_async (dispatch_get_main_queue (), ^{ [canvas finish:NO]; });
      }
  });
}

- (id<CAMetalDrawable>)acquireDrawable
{
  return [layer nextDrawable];
}

- (BOOL)render
{
  if (atomic_load (&detached) || ![engine prepare] || atomic_load (&detached)) return NO;
  id<CAMetalDrawable> drawable = [self acquireDrawable];
  if (atomic_load (&detached)) return NO;
  if (!drawable)
    {
      dispatch_async (dispatch_get_main_queue (), ^{ [self drawableUnavailable]; });
      return YES;
    }
  // Claim the newest geometry only after nextDrawable returns. Never
  // hold the slot lock across a drawable wait, encoding or presentation.
  CFTextFrame *frame;
  @synchronized (self)
    {
      frame = next;
      if (!frame) return NO;
      // A live resize may have replaced the pending geometry while
      // nextDrawable was blocked. Leave it queued for the new size.
      if (drawable.texture.width != round (NSWidth (frame->viewport) * frame->scale)
          || drawable.texture.height != round (NSHeight (frame->viewport) * frame->scale))
        {
          // Retry a new size immediately, but bound repeated failures
          // for the same frame just like a missing drawable.
          BOOL retry = !frame->retriedSize;
          frame->retriedSize = YES;
          dispatch_async (dispatch_get_main_queue (), ^{
            if (retry) [self finish:YES];
            else [self drawableUnavailable];
          });
          return YES;
        }
      next = nil;
    }
  unsigned long generation = atomic_load (&engine->failures);
  id<MTLCommandBuffer> command = [engine->queue commandBuffer];
  if (!command) return NO;
  // Tests may inspect real GPU output. Production drawables never need
  // a CPU-visible texture, GPU blit to RAM or readback synchronization.
  id<MTLBuffer> result = nil;
  NSUInteger w = drawable.texture.width, h = drawable.texture.height;
  NSUInteger stride = (4 * w + 255) & ~(NSUInteger)255;
  if (copying)
    {
      result = [engine->device newBufferWithLength:h * stride options:MTLResourceStorageModeShared];
      if (!result) return NO;
    }
  // beginFrame detects partial staging and uncommitted mask writers.
  // Roll back now so even an idle queue releases the abandoned drawable.
  if (![engine encode:frame command:command target:drawable.texture detached:&detached]
      || atomic_load (&detached))
    {
      [engine->atlas beginFrame];
      return NO;
    }
  if (copying)
    {
      id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
      if (!blit) { [engine->atlas beginFrame]; return NO; }
      [blit copyFromTexture:drawable.texture sourceSlice:0 sourceLevel:0
               sourceOrigin:MTLOriginMake (0, 0, 0) sourceSize:MTLSizeMake (w, h, 1)
                   toBuffer:result destinationOffset:0 destinationBytesPerRow:stride
          destinationBytesPerImage:h * stride];
      [blit endEncoding];
    }
  CFTimeInterval start = frame->start;
  CFFrameTimer timer = frame.timer;
  if (@available (macOS 10.15.4, *))
    {
      __weak CFMetalCanvas *weak = self;
      [drawable addPresentedHandler:^(id<MTLDrawable> shown){
        CFTimeInterval when = shown.presentedTime;
        if (timer) timer (CFFramePresented, when);
        dispatch_async (dispatch_get_main_queue (), ^{
          CFMetalCanvas *canvas = weak;
          if (!canvas) return;
          if (when < start) canvas->skipped++;
          else canvas->display[canvas->feedback++ % 128] = (when - start) * 1000;
        });
      }];
    }
  NSUInteger paths = engine->atlas.outlineGlyphs, colors = engine->atlas.bitmapGlyphs;
  NSUInteger created = engine->atlas.rasterizedMasks, fitted = engine->atlas.hintedMasks;
  NSUInteger count = frame->geometry.length / sizeof (struct emacs_scene_glyph);
  NSUInteger substituted = frame->missing;
  NSUInteger back = frame->behind.length / sizeof (struct TextRect);
  NSUInteger front = frame->aboveText.length / sizeof (struct TextRect);
  [command presentDrawable:drawable];
  [command addCompletedHandler:^(id<MTLCommandBuffer> done){
    BOOL success = done.status == MTLCommandBufferStatusCompleted;
    if (timer)
      {
        if (!success) timer (CFFrameFailed, CACurrentMediaTime ());
        timer (CFFrameGPUStart, done.GPUStartTime);
        timer (CFFrameGPUEnd, done.GPUEndTime);
      }
    if (!success)
      {
        atomic_fetch_add (&self->engine->failures, 1);
        CFTextDevice *device = self->engine;
        dispatch_async (device->worker, ^{ [device->atlas beginFrame]; });
      }
    if (atomic_load (&self->detached)) return;
    double elapsed = done.GPUStartTime > 0 ? (done.GPUEndTime - done.GPUStartTime) * 1000 : 0;
    NSMutableData *bytes = nil;
    if (result && success)
      {
        bytes = [NSMutableData dataWithLength:w * h * 4];
        for (NSUInteger y = 0; y < h; y++)
          memcpy ((char *)bytes.mutableBytes + y * w * 4, (char *)result.contents + y * stride, w * 4);
      }
    dispatch_async (dispatch_get_main_queue (), ^{
      if (!self->owner) return;
      // A preceding failed command may have produced masks for another
      // pane already in flight. Repaint that pane from the rebuilt cache.
      if (success && generation != atomic_load (&self->engine->failures))
        {
          [self->owner setNeedsDisplay:YES];
          [self finish:YES];
          return;
        }
      if (success)
        {
          self->completed++;
          self->outlines += paths;
          self->bitmaps += colors;
          self->glyphs += count;
          self->missing += substituted;
          self->backgrounds += back;
          self->decorations += front;
          self->rasterized += created;
          self->hinted += fitted;
          if (bytes && CGSizeEqualToSize (self->layer.drawableSize, CGSizeMake (w, h)))
            self->_readback = bytes;
          if (elapsed > 0) self->gpu[self->gpuSamples++ % 128] = elapsed;
        }
      [self finish:success];
    });
  }];
  if (timer) timer (CFFrameCommit, CACurrentMediaTime ());
  [command commit];
  return YES;
}
@end
