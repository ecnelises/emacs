/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsmetal.h"
#import "nsglyphatlas.h"
#include "core/damage.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

enum { maxRuns = 128 };
@interface EmacsMetalRun : NSObject
@property (strong) id font;
@property CGFloat scale;
@property (strong) NSData *glyphs;
@end
@implementation EmacsMetalRun
@end

/* One layer generation fixes the target color space and bitmap layout.
   Compare the entire input clip, including any earlier decorations.
   Keep these pixels on the main thread, separate from submitted runs.  */
@interface EmacsTextSample : NSObject
@property (strong) id font;
@property (strong) NSData *geometry, *before, *after;
@property uint64_t ink;
@property CGFloat scale;
@property size_t rowBytes, height, firstRow;
@end
@implementation EmacsTextSample
@end

@interface EmacsMetalPresenter ()
- (BOOL)paint:(EmacsMetalRun *)run context:(CGContextRef)ctx ink:(uint64_t)ink
       glyphs:(const CGGlyph *)glyphs positions:(const CGPoint *)positions;
@end

BOOL
emacs_metal_record (NSMutableArray *runs, EmacsMetalPresenter *presenter,
                    CGContextRef context, uint64_t ink, CTFontRef font, CGFloat scale,
                    CGPoint origin, const CGGlyph *glyphs,
                    const CGPoint *positions, int count)
{
  if (count < 1 || count > 256 || runs.count >= maxRuns)
    return NO;
  struct EmacsAtlasGlyph batch[256];
  for (int i = 0; i < count; i++)
    {
      double x = (origin.x + positions[i].x) * scale;
      double y = (origin.y - positions[i].y) * scale;
      if (!(x >= -64 && x <= 65536 && y >= 0 && y <= 65536)
          || y != floor (y) || x * 4 != floor (x * 4))
        return NO;
      batch[i] = (struct EmacsAtlasGlyph){glyphs[i], (x - floor (x)) * 4,
                                          floor (x), y};
    }
  EmacsMetalRun *run = [EmacsMetalRun new];
  run.font = (__bridge id)font;
  run.scale = scale;
  run.glyphs = [NSData dataWithBytes:batch length:sizeof *batch * count];
  [runs addObject:run];
  return [presenter paint:run context:context ink:ink glyphs:glyphs positions:positions];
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
  NSMutableArray *busy;
  id latest;
  NSArray *latestRuns;
  EmacsGlyphAtlas *atlas; /* Render queue only.  */
  NSUInteger drawnRuns, drawnGlyphs, candidates;
  NSMutableArray<EmacsTextSample *> *samples;
  NSUInteger sampleBytes, replayed, validated;
  NSMapTable<id, NSMutableData *> *stale;
  NSUInteger reused, copiedBytes, fullBytes, unchanged;
  BOOL pending, failed, verify;
  NSUInteger offered, submitted, completed, coalesced, checked, presented, skipped, acknowledged;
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
  stale = [NSMapTable strongToStrongObjectsMapTable];
  render = dispatch_queue_create ("org.gnu.Emacs.metal", DISPATCH_QUEUE_SERIAL);
  verify = check;
  layer = [CAMetalLayer layer];
  layer.device = device;
  layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
  layer.framebufferOnly = NO;
  layer.opaque = NO;
  layer.colorspace = space;
  layer.contentsScale = owner.contentsScale;
  layer.frame = owner.bounds;
  layer.drawableSize = CGSizeMake (IOSurfaceGetWidth (surface),
                                   IOSurfaceGetHeight (surface));
  [owner insertSublayer:layer atIndex:0];
  return self;
}

/* The mac-ct context has already flipped its text axis.  Map a single
   integral clip back to top-down backing rows.  Fail open to the font
   driver for unusual transforms and large or very short runs.  */
- (BOOL)paint:(EmacsMetalRun *)run context:(CGContextRef)ctx ink:(uint64_t)ink
       glyphs:(const CGGlyph *)glyphs positions:(const CGPoint *)positions
{
  enum { budget = 8 * 1024 * 1024, maxEntries = 64 };
  size_t count = run.glyphs.length / sizeof (struct EmacsAtlasGlyph);
  if (failed || count < 8)
    return NO;
  CGAffineTransform t = CGContextGetCTM (ctx);
  size_t height = CGBitmapContextGetHeight (ctx);
  if (t.a != run.scale || t.d != t.a || t.b || t.c || t.tx || t.ty != height)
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
  size_t bytes = row * rows;
  if (!bytes || bytes > budget / 16)
    return NO;

  /* Pixel-integral translations preserve the subpixel phase.  A line
     moved by scrolling can therefore reuse the same sample.  */
  struct EmacsAtlasGlyph relative[256];
  memcpy (relative, run.glyphs.bytes, run.glyphs.length);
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
  EmacsTextSample *hit = nil;
  for (NSUInteger k = samples.count; k; k--)
    {
      EmacsTextSample *entry = samples[k - 1];
      if (entry.font != run.font || entry.scale != run.scale || entry.ink != ink
          || entry.rowBytes != row || entry.height != rows
          || entry.geometry.length != run.glyphs.length
          || memcmp (entry.geometry.bytes, relative, run.glyphs.length))
        continue;
      const unsigned char *before = entry.before.bytes;
      size_t j = 0;
      while (j < rows && !memcmp (base + j * stride, before + j * row, row))
        j++;
      if (j == rows)
        {
          hit = entry;
          break;
        }
    }
  if (hit && hit != samples.lastObject)
    {
      [samples removeObjectIdenticalTo:hit];
      [samples addObject:hit];
    }
  NSMutableData *before = nil;
  if (!hit)
    {
      before = [[NSMutableData alloc] initWithLength:bytes];
      unsigned char *dst = before.mutableBytes;
      for (size_t j = 0; j < rows; j++)
        memcpy (dst + j * row, base + j * stride, row);
    }
  if (!hit || verify)
    {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
      CGContextShowGlyphsAtPositions (ctx, glyphs, positions, count);
#pragma clang diagnostic pop
      CGContextFlush (ctx);
    }
  if (hit)
    {
      const unsigned char *after = hit.after.bytes;
      size_t first = hit.firstRow, end = first + hit.after.length / row;
      if (verify)
        {
          const unsigned char *input = hit.before.bytes;
          for (size_t j = 0; j < rows; j++)
            {
              const unsigned char *expected = j >= first && j < end
                ? after + (j - first) * row : input + j * row;
              if (memcmp (base + j * stride, expected, row))
                {
                  repairErrors++;
                  [samples removeAllObjects];
                  sampleBytes = 0;
                  return YES;
                }
            }
          validated += count;
        }
      for (size_t j = first; j < end; j++)
        memcpy (base + j * stride, after + (j - first) * row, row);
      replayed += count;
      return YES;
    }

  /* Retain and replay only the output rows that changed.  The input
     comparison covers the full clip, even if its original background
     made some pixels of the glyph invisible.  */
  const unsigned char *input = before.bytes;
  size_t first = 0, end = rows;
  while (first < end && !memcmp (base + first * stride, input + first * row, row))
    first++;
  if (first == end)
    return YES;
  while (!memcmp (base + (end - 1) * stride, input + (end - 1) * row, row))
    end--;
  size_t changed = (end - first) * row;
  NSMutableData *after = [[NSMutableData alloc] initWithLength:changed];
  unsigned char *output = after.mutableBytes;
  for (size_t j = first; j < end; j++)
    memcpy (output + (j - first) * row, base + j * stride, row);
  EmacsTextSample *entry = [EmacsTextSample new];
  entry.font = run.font;
  entry.scale = run.scale;
  entry.ink = ink;
  entry.rowBytes = row;
  entry.height = rows;
  entry.firstRow = first;
  entry.geometry = [NSData dataWithBytes:relative length:run.glyphs.length];
  entry.before = before;
  entry.after = after;
  if (!samples)
    samples = [NSMutableArray array];
  while (sampleBytes + bytes + changed > budget || samples.count >= maxEntries)
    {
      sampleBytes -= samples.firstObject.before.length + samples.firstObject.after.length;
      [samples removeObjectAtIndex:0];
    }
  sampleBytes += bytes + changed;
  [samples addObject:entry];
  return YES;
}

- (IOSurfaceRef)latestSurface
{
  return (__bridge IOSurfaceRef)latest;
}

- (BOOL)ownsSurface:(IOSurfaceRef)surface
{
  id object = (__bridge id)surface;
  return latest == object || [busy indexOfObjectIdenticalTo:object] != NSNotFound;
}

- (void)detach
{
  [layer removeFromSuperlayer];
  parent = nil;
  pending = NO;
  latest = nil;
  latestRuns = nil;
  samples = nil;
  sampleBytes = 0;
  [stale removeAllObjects];
}

- (NSArray *)status
{
  return @[@(submitted), @(completed), @(busy.count), @(pending),
           @(coalesced), @(checked), @(failed), @(offered), @(presented), @(skipped),
           @(layer.superlayer == parent), @(acknowledged), @(reused),
           @(copiedBytes), @(fullBytes), @(unchanged), @(repairErrors),
           @(candidates), @(drawnRuns), @(drawnGlyphs),
           @(replayed), @(validated), @(sampleBytes)];
}

static struct emacs_surface_layout
surface_layout (IOSurfaceRef surface)
{
  return (struct emacs_surface_layout) {
    IOSurfaceGetWidth (surface), IOSurfaceGetHeight (surface),
    IOSurfaceGetBytesPerRow (surface)
  };
}

/* A mask lives only while the corresponding surface is in the cache.
   The first use of any new writer always copies the entire image.  */
- (void)repair:(IOSurfaceRef)writer
{
  id key = (__bridge id)writer;
  NSMutableData *mask = [stale objectForKey:key];
  struct emacs_surface_layout layout = surface_layout (writer);
  const char *src = IOSurfaceGetBaseAddress (self.latestSurface);
  char *dst = IOSurfaceGetBaseAddress (writer);
  size_t bytes = emacs_surface_repair (layout, src, dst, mask.bytes);
  if (mask)
    {
      [stale removeObjectForKey:key];
      reused++;
      copiedBytes += bytes;
      fullBytes += layout.width * layout.height * 4;
      if (verify)
        for (size_t y = 0; y < layout.height; ++y)
          if (memcmp (src + y * layout.stride, dst + y * layout.stride,
                      layout.width * 4))
            {
              repairErrors++;
              emacs_surface_repair (layout, src, dst, NULL);
              break;
            }
    }
}

/* Compare final pixels instead of inferring writes from redisplay
   requests.  Every older surface accumulates the changes, even for
   frames coalesced before they reach the render queue.  */
- (BOOL)recordChanges:(IOSurfaceRef)writer bands:(uint64_t)bands
{
  IOSurfaceRef previous = self.latestSurface;
  struct emacs_damage changes;
  BOOL changed = YES;
  if (previous)
    {
      if (IOSurfaceLock (previous, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess)
        {
          changed = emacs_surface_diff (surface_layout (writer),
                                        IOSurfaceGetBaseAddress (previous),
                                        IOSurfaceGetBaseAddress (writer),
                                        bands, &changes);
          if (verify)
            {
              struct emacs_damage all;
              emacs_surface_diff (surface_layout (writer),
                                  IOSurfaceGetBaseAddress (previous),
                                  IOSurfaceGetBaseAddress (writer), UINT64_MAX, &all);
              if (memcmp (&changes, &all, sizeof all))
                {
                  repairErrors++;
                  changes = all;
                  changed = YES;
                }
            }
          IOSurfaceUnlock (previous, kIOSurfaceLockReadOnly, NULL);
          if (changed)
            for (NSMutableData *mask in stale.objectEnumerator)
              emacs_damage_merge (mask.mutableBytes, &changes);
          else
            unchanged++;
        }
      else
        [stale removeAllObjects];
    }
  [stale setObject:[NSMutableData dataWithLength:sizeof (struct emacs_damage)]
            forKey:(__bridge id)writer];
  return changed;
}

- (void)finish:(id)source success:(BOOL)success
{
  [busy removeObjectIdenticalTo:source];
  CALayer *owner = parent;
  if (!owner || failed)
    return;
  if (!success)
    {
      failed = YES;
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

/* Only this serial queue can wait for a drawable.  The editor never
   waits for a drawable, GPU command or verification readback.  */
- (BOOL)encode:(id)source runs:(NSArray *)runs serial:(NSUInteger)serial
{
  IOSurfaceRef surface = (__bridge IOSurfaceRef)source;
  size_t width = IOSurfaceGetWidth (surface), height = IOSurfaceGetHeight (surface);
  MTLTextureDescriptor *desc = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
    width:width height:height mipmapped:NO];
  id<MTLTexture> texture = [commands.device newTextureWithDescriptor:desc
                           iosurface:surface plane:0];
  if (!texture)
    return NO;
  id<CAMetalDrawable> drawable = [layer nextDrawable];
  if (!drawable || drawable.texture.width != width || drawable.texture.height != height)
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
  MTLScissorRect regions[maxRuns];
  NSUInteger n = 0, glyphCount = 0;
  MTLSize extent = MTLSizeMake (width, height, 1);
  if (runs.count && !atlas)
    atlas = [[EmacsGlyphAtlas alloc] initWithDevice:commands.device];
  if (runs.count && atlas
      && IOSurfaceLock (surface, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess)
    {
      MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
      pass.colorAttachments[0].texture = drawable.texture;
      pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
      pass.colorAttachments[0].storeAction = MTLStoreActionStore;
      id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
      NSUInteger top = 0;
      id selectedFont = nil;
      /* Mode lines may arrive before the text area.  Limit each frame
         to one font to avoid allocating a fresh page per face.  */
      int firstBaseline = INT_MAX;
      for (EmacsMetalRun *run in runs)
        {
          const struct EmacsAtlasGlyph *g = run.glyphs.bytes;
          if (g->baseline < firstBaseline)
            {
              firstBaseline = g->baseline;
              selectedFont = run.font;
            }
        }
      for (EmacsMetalRun *run in runs)
        {
          if (!encoder || n == maxRuns)
            break;
          if (selectedFont != run.font)
            continue;
          NSUInteger count = run.glyphs.length / sizeof (struct EmacsAtlasGlyph);
          if ([atlas drawMatching:run.glyphs.bytes count:count
                             font:(__bridge CTFontRef)run.font scale:run.scale
                           pixels:IOSurfaceGetBaseAddress (surface) stride:stride
                             size:extent after:top encoder:encoder region:&regions[n]])
            {
              top = regions[n].y + regions[n].height;
              glyphCount += count;
              n++;
            }
        }
      [encoder endEncoding];
      IOSurfaceUnlock (surface, kIOSurfaceLockReadOnly, NULL);
    }

  /* Copy the complement of the disjoint horizontal bands.  No source
     pixel inside an accepted text rectangle reaches the drawable.  */
  id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
  if (!blit)
    return NO;
  size_t top = 0;
  for (NSUInteger i = 0; i < n; i++)
    {
      MTLScissorRect r = regions[i];
      copy_region (blit, texture, drawable.texture, 0, top, width, r.y - top);
      copy_region (blit, texture, drawable.texture, 0, r.y, r.x, r.height);
      size_t right = r.x + r.width;
      copy_region (blit, texture, drawable.texture, right, r.y, width - right, r.height);
      top = r.y + r.height;
    }
  copy_region (blit, texture, drawable.texture, 0, top, width, height - top);
  MTLOrigin origin = MTLOriginMake (0, 0, 0);
  if (readback)
    [blit copyFromTexture:drawable.texture sourceSlice:0 sourceLevel:0
             sourceOrigin:origin sourceSize:extent toBuffer:readback
        destinationOffset:0 destinationBytesPerRow:stride
        destinationBytesPerImage:stride * height];
  [blit endEncoding];
  if (verify)
    {
      if (@available (macOS 10.15.4, *))
        {
          __weak EmacsMetalPresenter *observer = self;
          [drawable addPresentedHandler:^(id<MTLDrawable> frame) {
            BOOL visible = frame.presentedTime > 0;
            dispatch_async (dispatch_get_main_queue (), ^{
              EmacsMetalPresenter *live = observer;
              if (!live)
                return;
              live->acknowledged = MAX (live->acknowledged, serial);
              if (!visible)
                live->skipped++;
              else if (serial > live->presented)
                live->presented = serial;
            });
          }];
        }
    }
  [command presentDrawable:drawable];
  [command addCompletedHandler:^(id<MTLCommandBuffer> result) {
    BOOL ok = result.status == MTLCommandBufferStatusCompleted
      && (!readback || matches_source (readback, (__bridge IOSurfaceRef)source));
    dispatch_async (dispatch_get_main_queue (), ^{
      if (ok)
        {
          self->candidates += runs.count;
          self->drawnRuns += n;
          self->drawnGlyphs += glyphCount;
        }
      [self finish:source success:ok];
    });
  }];
  [command commit];
  return YES;
}

- (void)enqueueLatest
{
  id source = latest;
  NSArray *runs = latestRuns;
  NSUInteger serial = offered;
  [busy addObject:source];
  pending = NO;
  submitted++;
  dispatch_async (render, ^{
    @autoreleasepool
      {
        if (![self encode:source runs:runs serial:serial])
          dispatch_async (dispatch_get_main_queue (), ^{
            [self finish:source success:NO];
          });
      }
  });
}

- (void)submit:(IOSurfaceRef)surface runs:(NSArray *)runs
{
  latestRuns = [runs copy];
  offered++;
  latest = (__bridge id)surface;
  if (failed)
    parent.contents = latest;
  else if (busy.count < 2)
    [self enqueueLatest];
  else
    {
      if (pending)
        coalesced++;
      pending = YES;
    }
}
@end
