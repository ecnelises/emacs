/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsmetal.h"
#import "nsglyphatlas.h"
#include "core/damage.h"
#include "core/jank.h"
#include "core/raster.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

/* Samples belong to the main thread and one layer color space.  */
static void
retain_resource (const void *resource)
{
  CFRetain (resource);
}

struct native_draw
{
  CGContextRef ctx;
  void (*draw) (void *);
  void *context;
};

static void
draw_native (void *opaque)
{
  const struct native_draw *d = opaque;
  d->draw (d->context);
  CGContextFlush (d->ctx);
}

@interface EmacsMetalPresenter ()
- (BOOL)paint:(const struct emacs_scene_glyph *)glyphs count:(size_t)count
         font:(CTFontRef)font scale:(CGFloat)scale context:(CGContextRef)ctx ink:(uint64_t)ink
         draw:(struct native_draw *)native;
@end

BOOL
emacs_metal_record (EmacsMetalRecorder *runs, EmacsMetalPresenter *presenter,
                    CGContextRef context, uint64_t ink, CTFontRef font, CGFloat scale,
                    CGPoint origin, const CGGlyph *glyphs,
                    const CGPoint *positions, int count, CGRect backdrop,
                    void (*draw) (void *), void *opaque)
{
  if (count < 1 || count > 256 || runs.count >= EMACS_MAX_REGIONS)
    return NO;
  struct emacs_scene_glyph batch[256];
  for (int i = 0; i < count; i++)
    {
      double x = (origin.x + positions[i].x) * scale;
      double y = (origin.y - positions[i].y) * scale;
      if (!(x >= -64 && x <= 65536 && y >= 0 && y <= 65536)
          || y != floor (y) || x * EMACS_GLYPH_PHASES != floor (x * EMACS_GLYPH_PHASES))
        return NO;
      batch[i] = (struct emacs_scene_glyph){glyphs[i], (x - floor (x)) * EMACS_GLYPH_PHASES,
                                          floor (x), y};
    }
  struct emacs_pixel_rect bounds = {0};
  if (backdrop.size.width > 0)
    {
      CGFloat x = backdrop.origin.x * scale, y = backdrop.origin.y * scale;
      CGFloat w = backdrop.size.width * scale, h = backdrop.size.height * scale;
      if (x >= 0 && y >= 0 && x + w <= 65536 && y + h <= 65536
          && w > 0 && h > 0 && w <= UINT16_MAX && h <= UINT16_MAX
          && x == floor (x) && y == floor (y) && w == floor (w) && h == floor (h))
        bounds = (struct emacs_pixel_rect){x, y, w, h};
    }
  if (![runs append:batch count:count font:font scale:scale ink:ink backdrop:bounds])
    return NO;
  struct native_draw native = {context, draw, opaque};
  return [presenter paint:batch count:count font:font scale:scale context:context ink:ink draw:&native];
}

static void
copy_region (id<MTLBlitCommandEncoder> blit, id<MTLTexture> source,
             id<MTLTexture> target, size_t x, size_t y, size_t w, size_t h)
{
  if (!w || !h)
    return;
  MTLOrigin origin = MTLOriginMake (x, y, 0);
  [blit copyFromTexture:source sourceSlice:0 sourceLevel:0
           sourceOrigin:origin sourceSize:MTLSizeMake (w, h, 1) toTexture:target
       destinationSlice:0 destinationLevel:0 destinationOrigin:origin];
}

/* Publish the whole scene and its matching scroll history together.
   Immutable once visible to the render queue.  */
@interface EmacsMetalOffer : NSObject
{
@public
  id source, reader;
  EmacsMetalScene *scene;
  NSUInteger serial;
  struct jank_frame trace;
  CFTimeInterval host;
  struct emacs_scroll_plan move;
  struct emacs_damage changes;
}
@end
@implementation EmacsMetalOffer
@end

/* Each presenter belongs to one size and backing scale.  A resize
   detaches the entire generation, including any outstanding drawables.
   Only the main thread mutates the source list and the pending flag.  */
/* Verification spans resizes, which replace the presenter.  */
static NSUInteger repairErrors;

@implementation EmacsMetalPresenter
{
  __weak CALayer *parent;
  CAMetalLayer *layer;
  id<MTLCommandQueue> commands;
  dispatch_queue_t render;
  EmacsMetalOffer *waiting; /* Protected by @synchronized (self).  */
  NSMutableArray *busy;
  /* Busy writers and their optional scroll sources are paired by index.
     A surface can be both an older writer and a newer reader.  */
  NSMutableArray *scrollReaders;
  id pendingReader, repairReader;
  struct emacs_damage remaining;
  uint64_t pendingBands;
  /* Identity only.  The cache and stale mask govern actual reuse.  */
  id scrollBase;
  struct emacs_scroll_plan latestScroll;
  struct emacs_damage latestChanges;
  struct emacs_scroll_steps steps;
  NSUInteger scrollCopies, scrollPixels, scrollWritten, scrollRequested, retainedTiles;
  struct emacs_fill_stats solid;
  struct emacs_background_stats background;
  NSUInteger surfaceRects, surfacePixels, drawablePixels, surfaceBlits, surfaceDraws;
  id latest;
  EmacsMetalScene *latestScene;
  id targetSpace;
  NSUInteger colorGlyphs;
  EmacsGlyphAtlas *atlas; /* Render queue only.  */
  /* Two in-flight writer/reader pairs, a pending pair and a writer.
     Render queue only.  Command buffers retain any evicted textures.  */
  id<MTLTexture> surfaceTextures[8];
  unsigned nextTexture;
  BOOL seedAttempted; /* Render queue only.  */
  NSUInteger consumedSerial, asyncFlushes;
  NSUInteger textureCreates, textureHits; /* Main thread, completed frames.  */
  NSUInteger drawnRuns, drawnGlyphs, glyphDraws, candidates, mixedSwitches, backdropPixels;
  struct emacs_raster_cache *samples;
  NSUInteger replayed, validated, waveReplays;
  NSMapTable<id, NSMutableData *> *stale;
  NSUInteger reused, copiedBytes, fullBytes, unchanged, partialRepeats;
  id spare;
  NSUInteger seedBytes, spareUses;
  /* Verification only.  Count each drawing pass, including unchanged
     ones, independently from the final tile differences.  */
  NSUInteger comparedTiles, bandTiles, paintTiles, changedTiles, surfaceTiles;
  NSUInteger fullPaints, fullRepairs, repairStart;
  BOOL pending, failed, verify, cacheEnabled;
  struct jank_frame latestTrace;
  struct jank_frames traces;
  CFTimeInterval latestHost;
  NSUInteger offered, submitted, completed, coalesced, checked, presented, skipped, acknowledged;
  NSUInteger feedbackCount, gpuCount, prepareCount;
  double displayMS[128], gpuMS[128], prepareMS[128];
}

- (instancetype)initWithParent:(CALayer *)owner
                       surface:(IOSurfaceRef)surface
                    colorSpace:(CGColorSpaceRef)space
                        verify:(BOOL)check
{
  self = [super init];
  if (!self)
    return nil;

  id<MTLDevice> device = MTLCreateSystemDefaultDevice ();
  commands = [device newCommandQueue];
  if (!commands)
    return nil;
  parent = owner;
  busy = [NSMutableArray array];
  scrollReaders = [NSMutableArray array];
  stale = [NSMapTable strongToStrongObjectsMapTable];
  render = dispatch_queue_create ("org.gnu.Emacs.metal", DISPATCH_QUEUE_SERIAL);
  verify = check;
  const char *setting = getenv ("EMACS_COCOA_RASTER_CACHE");
  cacheEnabled = check || !setting || strcmp (setting, "0") != 0;
  layer = [CAMetalLayer layer];
  layer.device = device;
  layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  layer.framebufferOnly = NO;
  layer.opaque = NO;
  targetSpace = (__bridge id)space;
  layer.colorspace = space;
  layer.contentsScale = owner.contentsScale;
  layer.frame = owner.bounds;
  layer.drawableSize = CGSizeMake (IOSurfaceGetWidth (surface),
                                   IOSurfaceGetHeight (surface));
  [owner insertSublayer:layer atIndex:0];
  return self;
}

/* Identical wave phases at different origins can still produce
   different antialiasing.  Key on the exact backing position and
   source components as well as the source color space.  */
- (BOOL)paintWave:(CGRect)rect color:(CGColorRef)color context:(CGContextRef)ctx
             draw:(void (*)(void *))draw
{
  if (!cacheEnabled || failed || !color || CGColorGetPattern (color)
      || CGColorGetAlpha (color) != 1 || CGColorGetNumberOfComponents (color) != 4
      || rect.size.width < 32 || rect.size.width > 8192 || rect.size.height != 3
      || !CGRectEqualToRect (rect, CGRectIntegral (rect))
      || !CGRectContainsRect (CGContextGetClipBoundingBox (ctx), rect))
    return NO;
  CGAffineTransform t = CGContextGetCTM (ctx);
  CGFloat scale = layer.contentsScale;
  size_t height = CGBitmapContextGetHeight (ctx);
  if ((scale != 1 && scale != 2) || t.a != scale || t.d != -scale
      || t.b || t.c || t.tx || t.ty != height
      || CGRectGetMinX (rect) < 0 || CGRectGetMinY (rect) < 0
      || CGRectGetMaxX (rect) * scale > UINT32_MAX || height > UINT32_MAX
      || CGRectGetMaxX (rect) * scale > CGBitmapContextGetWidth (ctx)
      || CGRectGetMaxY (rect) * scale > height || CGBitmapContextGetBitsPerPixel (ctx) != 32)
    return NO;
  size_t x = rect.origin.x * scale, y = rect.origin.y * scale;
  size_t stride = CGBitmapContextGetBytesPerRow (ctx);
  CGContextFlush (ctx);
  unsigned char *base = CGBitmapContextGetData (ctx);
  if (!base)
    return NO;
  if (!samples)
    samples = emacs_raster_create (retain_resource, CFRelease);
  struct emacs_raster_run run = {
    CGColorGetColorSpace (color), scale, ((uint64_t)y << 32) | x,
    CGColorGetComponents (color), 4 * sizeof (CGFloat),
    base + y * stride + x * 4, (size_t)rect.size.width * 4 * scale, 3 * scale, stride
  };
  struct native_draw native = {ctx, draw, &rect};
  enum emacs_raster_result result
    = emacs_raster_paint (samples, &run, verify, draw_native, &native);
  if (result == EMACS_RASTER_REPLAY)
    ++waveReplays;
  else if (result == EMACS_RASTER_MISMATCH)
    ++repairErrors;
  return result != EMACS_RASTER_BYPASS;
}

/* The mac-ct context has already flipped its text axis.  Map a single
   integral clip back to top-down backing rows.  Fail open to the font
   driver for unusual transforms and large or very short runs.  */
- (BOOL)paint:(const struct emacs_scene_glyph *)glyphs count:(size_t)count
         font:(CTFontRef)font scale:(CGFloat)scale context:(CGContextRef)ctx ink:(uint64_t)ink
         draw:(struct native_draw *)native
{
  if (!cacheEnabled || failed || count < 8)
    return NO;
  CGAffineTransform t = CGContextGetCTM (ctx);
  size_t height = CGBitmapContextGetHeight (ctx);
  if (t.a != scale || t.d != t.a || t.b || t.c || t.tx || t.ty != height)
    return NO;
  CGRect clip = CGContextConvertRectToDeviceSpace (ctx, CGContextGetClipBoundingBox (ctx));
  if (CGRectIsEmpty (clip) || !CGRectEqualToRect (clip, CGRectIntegral (clip))
      || CGRectGetMinX (clip) < 0 || CGRectGetMinY (clip) < 0
      || CGRectGetMaxX (clip) > CGBitmapContextGetWidth (ctx)
      || CGRectGetMaxY (clip) > height || clip.size.width > 16384
      || clip.size.height > 256 || CGBitmapContextGetBitsPerPixel (ctx) != 32)
    return NO;
  /* ConvertRectToDeviceSpace already includes the bitmap device flip.
     Inverting Y again would cache unrelated rows near the bottom.  */
  size_t x = clip.origin.x, y = clip.origin.y;
  size_t row = clip.size.width * 4, rows = clip.size.height;

  /* Pixel-integral translations preserve the subpixel phase.  A line
     moved by scrolling can therefore reuse the same sample.  */
  struct emacs_scene_glyph relative[256];
  memcpy (relative, glyphs, count * sizeof *glyphs);
  for (size_t i = 0; i < count; i++)
    {
      relative[i].x -= (int)x;
      relative[i].baseline -= (int)y;
    }
  if (relative[0].baseline < 0 || (size_t)relative[0].baseline > rows)
    return NO;
  CGContextFlush (ctx);
  size_t stride = CGBitmapContextGetBytesPerRow (ctx);
  unsigned char *base = CGBitmapContextGetData (ctx);
  if (!base)
    return NO;
  base += y * stride + x * 4;
  if (!samples)
    samples = emacs_raster_create (retain_resource, CFRelease);
  struct emacs_raster_run raster = {
    font, scale, ink, relative, count * sizeof *glyphs,
    base, row, rows, stride
  };
  enum emacs_raster_result result
    = emacs_raster_paint (samples, &raster, verify, draw_native, native);
  if (result == EMACS_RASTER_REPLAY)
    {
      replayed += count;
      if (verify)
        validated += count;
    }
  else if (result == EMACS_RASTER_MISMATCH)
    repairErrors++;
  return result != EMACS_RASTER_BYPASS;
}

- (void)discardRepair
{
  if (repairReader)
    {
      IOSurfaceUnlock ((__bridge IOSurfaceRef)repairReader, kIOSurfaceLockReadOnly, NULL);
      repairReader = nil;
    }
  pendingBands = 0;
}

- (void)dealloc
{
  [self discardRepair];
  emacs_raster_destroy (samples);
}

- (IOSurfaceRef)takeSpareSurface
{
  if (!spare || failed || IOSurfaceIsInUse ((__bridge IOSurfaceRef)spare))
    return NULL;
  IOSurfaceRef surface = (__bridge_retained IOSurfaceRef)spare;
  spare = nil;
  ++spareUses;
  return surface;
}

- (IOSurfaceRef)scrollBaseSurface
{
  return failed ? NULL : (__bridge IOSurfaceRef)scrollBase;
}

- (IOSurfaceRef)latestSurface
{
  return (__bridge IOSurfaceRef)latest;
}

/* A pending offer depends on the main queue servicing completion
   callbacks.  Never bypass the pump under pressure or twice for the
   same frame, including redisplays which did not change any pixels.  */
- (BOOL)consumeSubmittedFrame
{
  if (failed || pending || busy.count != 1 || busy.firstObject != latest
      || consumedSerial == submitted || !parent)
    return NO;
  consumedSerial = submitted;
  ++asyncFlushes;
  return YES;
}

- (BOOL)ownsSurface:(IOSurfaceRef)surface
{
  id object = (__bridge id)surface;
  return latest == object || pendingReader == object
    || [busy indexOfObjectIdenticalTo:object] != NSNotFound
    || [scrollReaders indexOfObjectIdenticalTo:object] != NSNotFound;
}

- (void)detach
{
  jank_abandon_frames (&traces);
  [self discardRepair];
  [layer removeFromSuperlayer];
  parent = nil;
  pending = NO;
  latest = nil;
  scrollBase = nil;
  spare = nil;
  pendingReader = nil;
  latestScene = nil;
  emacs_raster_destroy (samples);
  samples = NULL;
  [stale removeAllObjects];
}

- (NSArray *)status
{
  return @[@(submitted), @(completed), @(busy.count), @(pending),
           @(coalesced), @(checked), @(failed), @(offered), @(presented), @(skipped),
           @(layer.superlayer == parent), @(acknowledged), @(reused),
           @(copiedBytes), @(fullBytes), @(unchanged), @(repairErrors),
           @(candidates), @(drawnRuns), @(drawnGlyphs),
           @(replayed), @(validated), @(emacs_raster_pixel_bytes (samples)),
           @(mixedSwitches), @(scrollCopies), @(scrollPixels),
           @(solid.backgrounds), @(solid.decorations), @(solid.cursors), @(backdropPixels),
           @(scrollWritten), @(scrollRequested), @(colorGlyphs),
           @(comparedTiles), @(bandTiles), @(partialRepeats),
           @(textureCreates), @(textureHits), @(asyncFlushes), @(waveReplays), @(retainedTiles),
           @(seedBytes), @(paintTiles), @(changedTiles), @(surfaceTiles),
           @(fullPaints), @(fullRepairs), @(spareUses), @(spare != nil), @(glyphDraws),
           @(solid.batches), @(solid.style_slots), @(solid.style_reuses),
           @(surfaceRects), @(surfacePixels), @(drawablePixels),
           @(surfaceBlits), @(surfaceDraws),
           @(background.count), @(background.pixels), @(background.scanned)];
}

// Taken on demand on the main thread. Never sort on the drawing path.
static NSNumber *
percentile95 (const double *times, NSUInteger count)
{
  NSUInteger n = MIN (count, 128UL);
  NSMutableArray<NSNumber *> *latencies = [NSMutableArray arrayWithCapacity:n];
  for (NSUInteger i = 0; i < n; ++i)
    [latencies addObject:@(times[i])];
  [latencies sortUsingSelector:@selector(compare:)];
  return n ? latencies[(95 * n - 1) / 100] : @0;
}

// Limit presentation samples to this viewport generation. A completed
// command alone gives no evidence that its drawable reached the screen.
- (NSDictionary<NSString *, NSNumber *> *)metrics
{
  return @{@"offered": @(offered), @"completed": @(completed), @"checked": @(checked),
           @"presented": @(feedbackCount), @"skipped": @(skipped), @"failed": @(failed),
           @"coalesced": @(coalesced), @"atlasGlyphs": @(drawnGlyphs),
           @"candidates": @(candidates), @"scrollPixels": @(scrollPixels),
           @"backgroundPixels": @(background.pixels), @"reused": @(reused),
           @"unchanged": @(unchanged), @"errors": @(repairErrors),
           @"partial": @(surfaceTiles > paintTiles),
           @"prepareP95ms": percentile95 (prepareMS, prepareCount),
           @"gpuSamples": @(gpuCount), @"gpuP95ms": percentile95 (gpuMS, gpuCount),
           @"offerToDisplayP95ms": percentile95 (displayMS, feedbackCount)};
}

static struct emacs_surface_layout
surface_layout (IOSurfaceRef surface)
{
  return (struct emacs_surface_layout) {
    IOSurfaceGetWidth (surface), IOSurfaceGetHeight (surface),
    IOSurfaceGetBytesPerRow (surface)
  };
}

/* Untracked writers need a complete copy.  GPU-seeded writers already
   have a damage mask.  Transfer the read lock
   for a verified single step or cached upward steps.  Deferring
   repair for a batch moving pixels down increased main-thread P95
   in both grouped and interleaved scroll measurements.
   Never carry a base address across drawing calls.  */
- (BOOL)repair:(IOSurfaceRef)writer defer:(BOOL)defer
{
  id key = (__bridge id)writer;
  NSMutableData *mask = [stale objectForKey:key];
  struct emacs_surface_layout layout = surface_layout (writer);
  repairStart = copiedBytes;
  if (!mask)
    {
      seedBytes += emacs_surface_repair (layout, IOSurfaceGetBaseAddress (self.latestSurface),
                                         IOSurfaceGetBaseAddress (writer), NULL);
      return NO;
    }
  [stale removeObjectForKey:key];
  reused++;
  fullBytes += layout.width * layout.height * 4;
  memcpy (&remaining, mask.bytes, sizeof remaining);
  pendingBands = 0;
  for (unsigned i = 0; i < 64; ++i)
    if (remaining.rows[i])
      pendingBands |= UINT64_C (1) << i;
  if (verify)
    {
      /* Check coverage before a clipped write can change a neighboring
         tile in the same band.  Recover missing bits for safe replay.  */
      struct emacs_damage actual;
      emacs_surface_diff (layout, IOSurfaceGetBaseAddress (self.latestSurface),
                          IOSurfaceGetBaseAddress (writer), UINT64_MAX, &actual);
      for (unsigned i = 0; i < 64; ++i)
        if (actual.rows[i] & ~remaining.rows[i])
          {
            repairErrors++;
            scrollBase = nil;
            remaining.rows[i] |= actual.rows[i];
            pendingBands |= UINT64_C (1) << i;
          }
    }
  if (defer && pendingBands && !failed)
    for (unsigned i = 0; i < latestScroll.count; ++i)
      {
        struct emacs_scroll_blit move = latestScroll.moves[i];
        int64_t delta = (int64_t)move.to - move.from;
        int64_t step = (int64_t)steps.move.to - steps.move.from;
        if (move.x == steps.move.x && move.width == steps.move.width
            && (delta == step || (steps.valid && step < 0 && delta % step == 0
                                  && delta / step > 1)))
          {
            repairReader = latest;
            return YES;
          }
      }
  [self repairBands:UINT64_MAX writer:writer clips:NULL];
  return NO;
}

/* Every write announces its clip.  Two writes in the same band may
   visit different tiles.  Never overwrite a previously prepared tile.  */
- (void)repairBands:(uint64_t)bands writer:(IOSurfaceRef)writer
              clips:(const struct emacs_damage *)clips
{
  if (!(bands & pendingBands))
    return;
  struct emacs_damage subset;
  uint64_t copies = emacs_damage_take (&remaining, &pendingBands, bands, clips, &subset);
  if (!copies)
    return;
  intmax_t token = jank_begin (JANK_COCOA_REPAIR);
  struct emacs_surface_layout layout = surface_layout (writer);
  const void *src = IOSurfaceGetBaseAddress (self.latestSurface);
  void *dst = IOSurfaceGetBaseAddress (writer);
  copiedBytes += emacs_surface_repair (layout, src, dst, &subset);
  if (verify)
    {
      struct emacs_damage diff;
      if (emacs_surface_diff_tiles (layout, src, dst, copies, &subset, &diff))
        {
          repairErrors++;
          emacs_surface_repair (layout, src, dst, &diff);
        }
    }
  if (!pendingBands)
    [self discardRepair];
  jank_end (token);
}

/* For the first tracked scroll, stale source bands can be read
   directly from the locked preceding image.  Verification constructs
   an independently repaired writer before making the ordinary move.  */
- (BOOL)scroll:(IOSurfaceRef)writer move:(struct emacs_scroll_blit)move
        writes:(uint64_t)bands stepWrites:(uint64_t)stepWrites another:(BOOL)another
         trace:(struct emacs_scroll_trace *)trace
{
  struct emacs_surface_layout layout = surface_layout (writer);
  if ((size_t)move.x + move.width > layout.width
      || (size_t)MAX (move.from, move.to) + move.height > layout.height)
    {
      trace->move.height = 0;
      return NO;
    }
  unsigned char *data = IOSurfaceGetBaseAddress (writer);
  size_t width = (size_t)move.width * 4;
  /* Scroll sources use writer rows in any previously drawn band.  */
  [self repairBands:bands writer:writer clips:NULL];
  scrollRequested += width * move.height;
  NSMutableData *expected = nil;
  const void *previous = repairReader
    ? IOSurfaceGetBaseAddress ((__bridge IOSurfaceRef)repairReader) : NULL;
  NSMutableData *reference = nil;
  if (previous && verify)
    {
      reference = [NSMutableData dataWithBytes:data length:layout.stride * layout.height];
      /* Include even clean tiles in the independent reference.
         Only bands already drawn can differ from the latest image.  */
      for (size_t y = 0; y < layout.height; ++y)
        if (!(bands & emacs_damage_bands (layout.height, y, y + 1)))
          memcpy ((char *)reference.mutableBytes + y * layout.stride,
                  (const char *)previous + y * layout.stride, layout.width * 4);
    }
  const struct emacs_scroll_blit last = steps.move;
  BOOL repeat = last.x == move.x && last.width == move.width
    && last.from == move.from && last.to == move.to && last.height == move.height;
  if (verify && !reference)
    {
      expected = [NSMutableData dataWithLength:width * move.height];
      for (size_t i = 0; i < move.height; ++i)
        memcpy ((char *)expected.mutableBytes + i * width,
                data + (move.from + i) * layout.stride + move.x * 4UL, width);
    }
  size_t written = SIZE_MAX;
  /* The verified GPU translation may span multiple editor scrolls.
     Reuse single-step comparisons when the frame history cannot
     describe the current move, including inside an open writer.  */
  intmax_t token = previous ? jank_begin (JANK_COCOA_REPAIR_SCROLL) : 0;
  size_t repaired = 0;
  if (!another || !repeat)
    for (unsigned i = 0; i < latestScroll.count && written == SIZE_MAX; ++i)
      written = emacs_repair_and_scroll (layout, data, move, latestScroll.moves[i],
                                         &latestChanges, bands, trace, previous,
                                         previous ? &remaining : NULL, &repaired,
                                         scrollBase == (__bridge id)writer);
  if (written != SIZE_MAX)
    retainedTiles += trace->retained_tiles;
  if (previous && written == SIZE_MAX && repeat && steps.valid && move.to < move.from)
    written = emacs_repair_and_repeat (layout, data, move, stepWrites, &steps,
                                       bands, trace, previous, &remaining, &repaired);
  else if (written != SIZE_MAX || !repeat)
    {
      steps.move = move;
      steps.valid = 0;
    }
  if (token)
    jank_end (token);
  copiedBytes += repaired;
  if (previous)
    {
      if (written == SIZE_MAX)
        [self repairBands:UINT64_MAX writer:writer clips:NULL];
      else
        [self discardRepair];
    }
  if (written == SIZE_MAX && repeat)
    written = emacs_scroll_repeated (layout, data, move, stepWrites, &steps, bands, trace);
  if (written == SIZE_MAX)
    written = emacs_scroll_copy (layout, data, move, bands, trace);
  if (written != SIZE_MAX)
    {
      scrollWritten += written;
      if (reference)
        {
          char *start = (char *)reference.mutableBytes + move.x * 4UL;
          for (size_t i = 0; i < move.height; ++i)
            {
              size_t y = move.to > move.from ? move.height - 1 - i : i;
              memcpy (start + (move.to + y) * layout.stride,
                      start + (move.from + y) * layout.stride, width);
            }
          if (memcmp (data, reference.bytes, reference.length))
            {
              repairErrors++;
              trace->move.height = 0;
              memcpy (data, reference.bytes, reference.length);
            }
        }
      else if (expected)
        for (size_t y = 0; y < move.height; ++y)
          {
            unsigned char *dst = data + (move.to + y) * layout.stride + move.x * 4UL;
            const char *src = (const char *)expected.bytes + y * width;
            if (memcmp (dst, src, width))
              {
                repairErrors++;
                trace->move.height = 0;
                memcpy (dst, src, width);
              }
          }
      return YES;
    }
  trace->move.height = 0;
  scrollWritten += width * move.height;
  return NO;
}

/* Input polling often redraws just the cursor after a scroll.  Compare
   the repaired clips while the previous surface is still locked.  A
   writer with identical output can go back to the pool as-is, provided
   its unvisited tiles stay marked stale for the next acquisition.  */
- (BOOL)recycleUnchanged:(IOSurfaceRef)writer bands:(uint64_t)bands
                   clips:(const struct emacs_damage *)clips
{
  if (!repairReader || repairReader != latest || failed || !clips)
    return NO;
  for (uint64_t todo = bands & pendingBands; todo; todo &= todo - 1)
    {
      unsigned row = __builtin_ctzll (todo);
      if (remaining.rows[row] & clips->rows[row])
        return NO;
    }

  struct emacs_surface_layout layout = surface_layout (writer);
  const void *previous = IOSurfaceGetBaseAddress (self.latestSurface);
  const void *pixels = IOSurfaceGetBaseAddress (writer);
  struct emacs_damage diff;
  if (emacs_surface_diff_tiles (layout, previous, pixels, bands, clips, &diff))
    return NO;

  if (verify)
    {
      /* A full comparison may differ only in tiles still due for
         repair.  This catches missed clips and incomplete stale masks.  */
      emacs_surface_diff (layout, previous, pixels, UINT64_MAX, &diff);
      for (unsigned i = 0; i < 64; ++i)
        if (diff.rows[i] & ~remaining.rows[i])
          {
            repairErrors++;
            return NO;
          }
    }
  [stale setObject:[NSMutableData dataWithBytes:&remaining length:sizeof remaining]
            forKey:(__bridge id)writer];
  [self discardRepair];
  unchanged++;
  partialRepeats++;
  return YES;
}

/* Compare final pixels instead of inferring writes from redisplay
   requests.  Every older surface accumulates the changes, even for
   frames coalesced before they reach the render queue.  */
- (BOOL)recordChanges:(IOSurfaceRef)writer bands:(uint64_t)bands
                clips:(const struct emacs_damage *)clips
               scroll:(struct emacs_scroll_plan *)move
                trace:(const struct emacs_scroll_trace *)trace after:(uint64_t)after
{
  if (verify && latest)
    {
      const struct emacs_surface_layout layout = surface_layout (writer);
      uint64_t all = emacs_damage_bands (layout.height, 0, layout.height);
      struct emacs_damage frame = {0};
      emacs_damage_clip (&frame, layout.width, all, 0, layout.width);
      NSUInteger painted = 0, total = 0;
      for (uint64_t todo = all; todo; todo &= todo - 1)
        {
          unsigned row = __builtin_ctzll (todo);
          uint64_t mask = frame.rows[row];
          total += __builtin_popcountll (mask);
          if ((bands >> row) & 1)
            painted += __builtin_popcountll (clips ? mask & clips->rows[row] : mask);
        }
      paintTiles += painted;
      surfaceTiles += total;
      fullPaints += painted == total;
    }
  if (repairReader)
    {
      if (!move->count && [self recycleUnchanged:writer bands:bands clips:clips])
        return NO;
      [self repairBands:UINT64_MAX writer:writer clips:NULL];
    }
  struct emacs_scroll_plan proposed = *move;
  *move = (struct emacs_scroll_plan){0};
  IOSurfaceRef previous = self.latestSurface;
  struct emacs_damage changes;
  BOOL changed = YES;
  if (previous)
    {
      if (IOSurfaceLock (previous, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess)
        {
          struct emacs_surface_layout layout = surface_layout (writer);
          const void *old = IOSurfaceGetBaseAddress (previous);
          const void *now = IOSurfaceGetBaseAddress (writer);
          *move = proposed;
          changed = emacs_surface_finish (layout, old, now, bands, clips,
                                          trace, after, &changes, move);
          if (verify)
            {
              if (clips)
                {
                  struct emacs_damage fullWidth = {0};
                  emacs_damage_clip (&fullWidth, layout.width, bands, 0, layout.width);
                  for (uint64_t todo = bands; todo; todo &= todo - 1)
                    {
                      unsigned row = __builtin_ctzll (todo);
                      comparedTiles += __builtin_popcountll (clips->rows[row]
                                                             & fullWidth.rows[row]);
                      bandTiles += __builtin_popcountll (fullWidth.rows[row]);
                    }
                }
              fullRepairs += copiedBytes - repairStart >= layout.width * layout.height * 4;
              struct emacs_damage all;
              struct emacs_scroll_plan reference = proposed;
              BOOL full = emacs_surface_finish (layout, old, now, UINT64_MAX, NULL,
                                                NULL, 0, &all, &reference);
              for (unsigned row = 0; row < 64; ++row)
                changedTiles += __builtin_popcountll (all.rows[row]);
              if (changed != full || memcmp (&changes, &all, sizeof all)
                  || move->count != reference.count
                  || memcmp (move->moves, reference.moves, reference.count * sizeof *move->moves))
                {
                  repairErrors++;
                  changes = all;
                  changed = full;
                  *move = reference;
                }
            }
          if (changed)
            latestChanges = changes;
          IOSurfaceUnlock (previous, kIOSurfaceLockReadOnly, NULL);
          if (changed)
            for (NSMutableData *mask in stale.objectEnumerator)
              emacs_damage_merge (mask.mutableBytes, &changes);
          else
            unchanged++;
        }
      else
        {
          [stale removeAllObjects];
          /* Neither scroll retention nor cached colors can rely on
             unchanged tiles when the previous surface was unreadable.  */
          memset (&latestChanges, 0xff, sizeof latestChanges);
        }
    }
  [stale setObject:[NSMutableData dataWithLength:sizeof (struct emacs_damage)]
            forKey:(__bridge id)writer];
  return changed;
}

- (void)finish:(id)source success:(BOOL)success trace:(struct jank_frame)trace
{
  if (!success && trace.id)
    jank_finish_frame (&traces, trace.id, JANK_METAL_FAILED, jank_clock (), 0);
  NSUInteger index = [busy indexOfObjectIdenticalTo:source];
  [scrollReaders removeObjectAtIndex:index];
  [busy removeObjectAtIndex:index];
  CALayer *owner = parent;
  if (!owner || failed)
    return;
  if (!success)
    {
      failed = YES;
      jank_abandon_frames (&traces);
      pendingReader = nil;
      pending = NO;
      [layer removeFromSuperlayer];
      owner.contents = latest;
      return;
    }
  completed++;
  if (verify)
    checked++;
  if (pending)
    [self enqueueLatest];
}

/* In verification mode, read the drawable back in the
   same command buffer.  Compare only visible bytes, excluding padding.  */
static BOOL
matches_source (id<MTLBuffer> pixels, IOSurfaceRef surface)
{
  if (IOSurfaceLock (surface, kIOSurfaceLockReadOnly, NULL) != kIOReturnSuccess)
    return NO;
  size_t stride = IOSurfaceGetBytesPerRow (surface);
  const char *src = IOSurfaceGetBaseAddress (surface);
  const char *dst = pixels.contents;
  BOOL equal = YES;
  for (size_t y = 0; y < IOSurfaceGetHeight (surface); y++)
    if (memcmp (src + y * stride, dst + y * stride, IOSurfaceGetWidth (surface) * 4))
      {
        equal = NO;
        break;
      }
  IOSurfaceUnlock (surface, kIOSurfaceLockReadOnly, NULL);
  return equal;
}

/* Anchor Metal host timestamps to the recorder clock at offer time.
   Reject unavailable or unrelated timestamps instead of fabricating a
   sample.  Both endpoints are converted against the same anchor.  */
static uint64_t
trace_time (struct jank_frame trace, CFTimeInterval host, CFTimeInterval time)
{
  double ns = (time - host) * 1e9;
  if (!(time > 0 && ns >= 0 && ns < (double) (UINT64_MAX - trace.start)))
    return 0;
  return trace.start + (uint64_t) ns;
}

/* A texture is a view of the surface, independent of which frame
   last wrote its pixels.  Compare the retained IOSurface itself so
   recycling a numeric surface ID cannot select a stale view.  The
   presenter owns one device, format and size for its entire lifetime.  */
- (id<MTLTexture>)textureForSurface:(IOSurfaceRef)surface hits:(unsigned *)hits
{
  const unsigned capacity = sizeof surfaceTextures / sizeof surfaceTextures[0];
  for (unsigned i = 0; i < capacity && surfaceTextures[i]; ++i)
    if (surfaceTextures[i].iosurface == surface)
      {
        ++*hits;
        return surfaceTextures[i];
      }
  MTLTextureDescriptor *desc = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
    width:IOSurfaceGetWidth (surface) height:IOSurfaceGetHeight (surface) mipmapped:NO];
  desc.usage = MTLTextureUsageShaderRead;
  id<MTLTexture> texture = [commands.device newTextureWithDescriptor:desc
                           iosurface:surface plane:0];
  if (texture)
    {
      surfaceTextures[nextTexture] = texture;
      nextTexture = (nextTexture + 1) % capacity;
    }
  return texture;
}

/* Only this serial queue can wait for a drawable.  The editor never
   waits for a drawable, GPU command or verification readback.  */
- (BOOL)encode:(EmacsMetalOffer *)offer drawable:(id<CAMetalDrawable>)drawable
     requested:(uint64_t)requested
{
  id source = offer->source, reader = offer->reader;
  EmacsMetalScene *scene = offer->scene;
  NSUInteger serial = offer->serial;
  struct emacs_scroll_plan move = offer->move;
  CFTimeInterval host = offer->host;
  struct jank_frame trace = offer->trace;
  /* A replacement can arrive during nextDrawable.  Charge it only
     for the wait after its own offer.  */
  uint64_t dequeued = MAX (requested, trace.start);
  uint64_t acquired = trace.id ? jank_clock () : 0;
  IOSurfaceRef surface = (__bridge IOSurfaceRef)source;
  size_t width = IOSurfaceGetWidth (surface), height = IOSurfaceGetHeight (surface);
  unsigned hits = 0;
  id<MTLTexture> texture = [self textureForSurface:surface hits:&hits];
  if (!texture)
    return NO;
  if (!drawable || drawable.texture.width != width || drawable.texture.height != height
      || width > UINT32_MAX || height > UINT32_MAX)
    return NO;
  size_t stride = IOSurfaceGetBytesPerRow (surface);
  id<MTLBuffer> readback = nil;
  if (verify)
    {
      readback = [commands.device newBufferWithLength:stride * height
                                  options:MTLResourceStorageModeShared];
      if (!readback)
        return NO;
    }
  id<MTLCommandBuffer> command = [commands commandBuffer];
  struct emacs_regions regions = {.width = width, .height = height};
  id<MTLTexture> history = nil;
  unsigned accepted = 0;
  if (reader && move.count)
    {
      history = [self textureForSurface:(__bridge IOSurfaceRef)reader hits:&hits];
      if (history)
        for (unsigned i = 0; i < move.count; ++i)
          {
            struct emacs_scroll_blit r = move.moves[i];
            /* The same region set excludes conflicting scrolls, glyphs
               and fills.  Unclaimed pixels come from the current writer.  */
            if (emacs_regions_add (&regions, (struct emacs_pixel_rect)
                                   {r.x, r.to, r.width, r.height}))
              move.moves[accepted++] = r;
          }
    }
  NSUInteger glyphCount = 0, draws = 0, mixed = 0, margins = 0, colors = 0, n = 0;
  MTLSize extent = MTLSizeMake (width, height, 1);
  struct emacs_fill_stats fills = {0};
  struct emacs_background_stats reusedBackground = {0};
  BOOL hasScene = scene.count || scene.fillCount;
  if (hasScene && !atlas)
    atlas = [[EmacsGlyphAtlas alloc] initWithDevice:commands.device
                                       colorSpace:(__bridge CGColorSpaceRef)targetSpace];
  id<MTLRenderCommandEncoder> encoder = nil;
  if (hasScene && atlas
      && IOSurfaceLock (surface, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess)
    {
      MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
      pass.colorAttachments[0].texture = drawable.texture;
      pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
      pass.colorAttachments[0].storeAction = MTLStoreActionStore;
      encoder = [command renderCommandEncoderWithDescriptor:pass];
      if (!encoder)
        {
          IOSurfaceUnlock (surface, kIOSurfaceLockReadOnly, NULL);
          return NO;
        }
      [atlas beginFrame];
      CTFontRef previousFont = NULL;
      int previousBaseline = -1;
      const struct emacs_glyph_command *list = scene.commands;
      const struct emacs_scene_glyph *glyphs = scene.glyphs;
      const struct emacs_scene_fill *solids = scene.fills;
      const unsigned char *pixels = IOSurfaceGetBaseAddress (surface);
      NSUInteger length = scene.count, firstFill = 0;
      /* Preserve the writer's order without splitting consecutive fills
         into separate draws.  Every accepted rectangle still has to
         match the final image and own its pixels exclusively.  */
      for (NSUInteger i = 0; ; ++i)
        {
          NSUInteger stop = i < length ? list[i].fills_before : scene.fillCount;
          if (stop > firstFill)
            {
              struct emacs_fill_stats batch =
                [atlas drawFills:solids + firstFill count:stop - firstFill
                          pixels:pixels stride:stride size:extent
                         regions:&regions encoder:encoder];
              fills.backgrounds += batch.backgrounds;
              fills.decorations += batch.decorations;
              fills.cursors += batch.cursors;
              fills.batches += batch.batches;
              fills.style_slots += batch.style_slots;
              fills.style_reuses += batch.style_reuses;
              firstFill = stop;
            }
          if (i == length || regions.count == EMACS_MAX_REGIONS)
            break;
          const struct emacs_glyph_command *run = &list[i];
          const struct emacs_scene_glyph *g = glyphs + run->first;
          CTFontRef font = [scene fontAtIndex:run->font];
          if ([atlas drawMatching:g count:run->count font:font scale:run->scale
                         backdrop:run->backdrop
                           pixels:pixels stride:stride
                             size:extent regions:&regions encoder:encoder])
            {
              if (previousBaseline == g->baseline && previousFont != font)
                mixed++;
              previousFont = font;
              previousBaseline = g->baseline;
              ++n;
              glyphCount += run->count;
            }
        }
      draws = atlas.glyphDraws;
      colors = atlas.colorGlyphs;
      margins = atlas.backdropPixels;
      reusedBackground = [atlas drawBackgrounds:pixels stride:stride serial:serial
                                         changes:&offer->changes regions:&regions encoder:encoder];
      IOSurfaceUnlock (surface, kIOSurfaceLockReadOnly, NULL);
    }
  else if (atlas)
    [atlas drawBackgrounds:NULL stride:stride serial:serial changes:&offer->changes
                   regions:&regions encoder:nil];

  /* Rectangles may share rows and arrive in redisplay order.  A
     malformed plan falls back to the complete reference image.  */
  struct emacs_pixel_rect copies[EMACS_MAX_COPIES];
  size_t count = emacs_regions_copies (&regions, copies);
  if (count == SIZE_MAX)
    {
      if (verify)
        {
          [encoder endEncoding];
          return NO;
        }
      copies[0] = (struct emacs_pixel_rect){0, 0, width, height};
      count = 1;
      accepted = 0;
      n = glyphCount = mixed = margins = colors = 0;
      fills = (struct emacs_fill_stats){0};
      reusedBackground = (struct emacs_background_stats){0};
    }
  /* A fresh drawable has no usable previous contents.  Copy the
     unclaimed pixels in the same pass as the scene, without touching
     the scroll destinations reserved for the history blit.  */
  NSUInteger surfaceBatches = 0;
  if (encoder && count > 1)
    surfaceBatches = [atlas drawSurface:texture rectangles:copies count:count
                                encoder:encoder];
  [encoder endEncoding];
  NSUInteger blitCount = surfaceBatches ? 0 : count;
  id<MTLBlitCommandEncoder> blit = nil;
  if (blitCount || accepted || readback || !seedAttempted)
    {
      blit = [command blitCommandEncoder];
      if (!blit)
        return NO;
    }
  /* On the first submission only, prepare a second writer on the
     GPU.  The editor never waits for this optional copy.  Keep the
     texture out of the cache until the surface has been adopted.  */
  id seed = nil;
  /* Earlier offers may have coalesced before nextDrawable returned.  */
  if (!seedAttempted)
    {
      seedAttempted = YES;
      IOSurfaceRef target = IOSurfaceCreate ((__bridge CFDictionaryRef)@{
        (__bridge id)kIOSurfaceWidth: @(width),
        (__bridge id)kIOSurfaceHeight: @(height),
        (__bridge id)kIOSurfaceBytesPerRow: @(stride),
        (__bridge id)kIOSurfaceBytesPerElement: @4,
        (__bridge id)kIOSurfacePixelFormat: @(IOSurfaceGetPixelFormat (surface))});
      if (target)
        {
          MTLTextureDescriptor *desc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
            width:width height:height mipmapped:NO];
          id<MTLTexture> dest = [commands.device newTextureWithDescriptor:desc
                                  iosurface:target plane:0];
          if (dest && IOSurfaceGetBytesPerRow (target) == stride)
            {
              copy_region (blit, texture, dest, 0, 0, width, height);
              seed = (__bridge id)target;
            }
          CFRelease (target);
        }
    }
  NSUInteger copied = 0;
  for (unsigned i = 0; i < accepted; ++i)
    {
      struct emacs_scroll_blit r = move.moves[i];
      [blit copyFromTexture:history sourceSlice:0 sourceLevel:0
               sourceOrigin:MTLOriginMake (r.x, r.from, 0)
                 sourceSize:MTLSizeMake (r.width, r.height, 1)
                  toTexture:drawable.texture destinationSlice:0 destinationLevel:0
          destinationOrigin:MTLOriginMake (r.x, r.to, 0)];
      copied += (NSUInteger)r.width * r.height;
    }
  NSUInteger referencePixels = 0;
  for (size_t i = 0; i < count; i++)
    {
      struct emacs_pixel_rect r = copies[i];
      referencePixels += (NSUInteger)r.width * r.height;
      if (!surfaceBatches)
        copy_region (blit, texture, drawable.texture, r.x, r.y, r.width, r.height);
    }
  MTLOrigin origin = MTLOriginMake (0, 0, 0);
  if (readback)
    [blit copyFromTexture:drawable.texture sourceSlice:0 sourceLevel:0
             sourceOrigin:origin sourceSize:extent toBuffer:readback
        destinationOffset:0 destinationBytesPerRow:stride
        destinationBytesPerImage:stride * height];
  [blit endEncoding];
  BOOL feedback = NO;
  if (verify || trace.id)
    {
      if (@available (macOS 10.15.4, *))
        {
          feedback = YES;
          __weak EmacsMetalPresenter *observer = self;
          [drawable addPresentedHandler:^(id<MTLDrawable> frame) {
            CFTimeInterval presentedAt = frame.presentedTime;
            BOOL visible = presentedAt > 0;
            uint64_t end = trace.id ? jank_clock () : 0;
            uint64_t display = trace.id ? trace_time (trace, host, presentedAt) : 0;
            dispatch_async (dispatch_get_main_queue (), ^{
              EmacsMetalPresenter *live = observer;
              if (!live)
                return;
              if (trace.id)
                jank_finish_frame (&live->traces, trace.id,
                                   visible ? JANK_PRESENT : JANK_SKIPPED, end, display);
              live->acknowledged = MAX (live->acknowledged, serial);
              if (!visible)
                live->skipped++;
              else
                {
                  live->presented = MAX (live->presented, serial);
                  if (host && presentedAt >= host)
                    live->displayMS[live->feedbackCount++ % 128] = (presentedAt - host) * 1000;
                }
            });
          }];
        }
    }
  unsigned creates = 1 + (history != nil) - hits;
  [command presentDrawable:drawable];
  [command addCompletedHandler:^(id<MTLCommandBuffer> result) {
    uint64_t gpuStart = 0, gpuEnd = 0;
    if (@available (macOS 10.15, *))
      if (trace.id)
        {
          gpuStart = trace_time (trace, host, result.GPUStartTime);
          gpuEnd = trace_time (trace, host, result.GPUEndTime);
        }
    BOOL ok = result.status == MTLCommandBufferStatusCompleted
      && (!readback || (matches_source (readback, (__bridge IOSurfaceRef)source)
                        && (!seed || matches_source (readback, (__bridge IOSurfaceRef)seed))));
    dispatch_async (dispatch_get_main_queue (), ^{
      if (ok)
        {
          if (gpuStart && gpuEnd >= gpuStart)
            {
              self->gpuMS[self->gpuCount++ % 128] = (gpuEnd - gpuStart) / 1e6;
              jank_publish (trace, JANK_GPU, gpuStart, gpuEnd);
            }
          /* The source is still busy until finish.  Its damage mask
             includes every intervening edit, even coalesced ones.
             Give the copy its own mask before either can be reused.
             A failed comparison invalidates both histories.  */
          NSMutableData *damage = seed ? [self->stale objectForKey:source] : nil;
          if (damage && self->parent && !self->failed)
            {
              self->spare = seed;
              [self->stale setObject:[damage mutableCopy] forKey:seed];
            }
          self->textureCreates += creates;
          self->textureHits += hits;
          self->scrollCopies += accepted;
          self->scrollPixels += copied;
          self->surfaceRects += count;
          self->surfacePixels += referencePixels;
          self->drawablePixels += width * height;
          self->surfaceBlits += blitCount;
          self->surfaceDraws += surfaceBatches;
          self->background.count += reusedBackground.count;
          self->background.pixels += reusedBackground.pixels;
          self->background.scanned += reusedBackground.scanned;
          self->candidates += scene.count;
          self->drawnRuns += n;
          self->drawnGlyphs += glyphCount;
          self->glyphDraws += draws;
          self->colorGlyphs += colors;
          self->backdropPixels += margins;
          self->mixedSwitches += mixed;
          self->solid.backgrounds += fills.backgrounds;
          self->solid.decorations += fills.decorations;
          self->solid.cursors += fills.cursors;
          self->solid.batches += fills.batches;
          self->solid.style_slots += fills.style_slots;
          self->solid.style_reuses += fills.style_reuses;
        }
      if (ok && trace.id && !feedback)
        jank_finish_frame (&self->traces, trace.id, JANK_METAL_ABANDONED, jank_clock (), 0);
      [self finish:source success:ok trace:trace];
    });
  }];
  uint64_t start = trace.id ? jank_clock () : 0;
  [command commit];
  if (trace.id)
    {
      uint64_t end = jank_clock ();
      dispatch_async (dispatch_get_main_queue (), ^{
        jank_publish (trace, JANK_RENDER_QUEUE, trace.start, dequeued);
        jank_publish (trace, JANK_DRAWABLE, dequeued, acquired);
        jank_publish (trace, JANK_RENDER_ENCODE, acquired, start);
        jank_publish (trace, JANK_SUBMIT, start, end);
      });
    }
  return YES;
}

/* The verification probe can hold a drained queue across a burst
   without relying on the window server's drawable recycling policy.  */
- (dispatch_queue_t)verificationQueue
{
  return verify ? render : nil;
}

- (void)enqueueLatest
{
  EmacsMetalOffer *packet = [EmacsMetalOffer new];
  packet->source = latest;
  packet->reader = pendingReader;
  packet->scene = latestScene;
  packet->serial = offered;
  packet->trace = latestTrace;
  packet->host = latestHost;
  packet->move = latestScroll;
  packet->changes = latestChanges;

  EmacsMetalOffer *previous;
  BOOL room = busy.count < 2;
  @synchronized (self)
    {
      previous = waiting;
      if (previous || room)
        waiting = packet;
    }
  if (!previous && !room)
    {
      pending = YES;
      return;
    }
  pendingReader = nil;
  pending = NO;
  if (previous)
    {
      /* Only the last pair can still be waiting.  Once the render
         queue takes it, neither surface may change until finish.  */
      NSUInteger index = busy.count - 1;
      busy[index] = packet->source;
      scrollReaders[index] = packet->reader ?: NSNull.null;
      if (previous->trace.id)
        jank_finish_frame (&traces, previous->trace.id, JANK_COALESCED,
                           jank_clock (), 0);
      coalesced++;
      return;
    }
  [busy addObject:packet->source];
  [scrollReaders addObject:packet->reader ?: NSNull.null];
  submitted++;
  dispatch_async (render, ^{
    @autoreleasepool
      {
        uint64_t requested = jank_clock ();
        id<CAMetalDrawable> drawable = [self->layer nextDrawable];
        EmacsMetalOffer *offer;
        @synchronized (self)
          {
            offer = self->waiting;
            self->waiting = nil;
          }
        if (![self encode:offer drawable:drawable requested:requested])
          dispatch_async (dispatch_get_main_queue (), ^{
            [self finish:offer->source success:NO trace:offer->trace];
          });
      }
  });
}

- (void)submit:(IOSurfaceRef)surface scene:(EmacsMetalScene *)scene
        scroll:(struct emacs_scroll_plan)move drawStart:(uint64_t)drawStart
{
  if (pending)
    {
      if (latestTrace.id)
        jank_finish_frame (&traces, latestTrace.id, JANK_COALESCED, jank_clock (), 0);
      coalesced++;
    }
  latestTrace = failed ? (struct jank_frame){0} : jank_frame_start ();
  latestTrace.draw_start = drawStart;
  if (drawStart && latestTrace.start >= drawStart)
    prepareMS[prepareCount++ % 128] = (latestTrace.start - drawStart) / 1e6;
  latestHost = latestTrace.id ? CACurrentMediaTime () : 0;
  if (latestTrace.id)
    jank_track_frame (&traces, latestTrace);
  latestScene = scene;
  latestScroll = move;
  pendingReader = !failed && move.count ? latest : nil;
  scrollBase = pendingReader;
  offered++;
  latest = (__bridge id)surface;
  if (failed)
    parent.contents = latest;
  else
    [self enqueueLatest];
}
@end
