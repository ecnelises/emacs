/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsmetal.h"
#include "core/damage.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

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
  [stale removeAllObjects];
}

- (NSArray *)status
{
  return @[@(submitted), @(completed), @(busy.count), @(pending),
           @(coalesced), @(checked), @(failed), @(offered), @(presented), @(skipped),
           @(layer.superlayer == parent), @(acknowledged), @(reused),
           @(copiedBytes), @(fullBytes), @(unchanged), @(repairErrors)];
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
- (BOOL)encode:(id)source serial:(NSUInteger)serial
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
  id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
  if (!blit)
    return NO;
  MTLOrigin origin = MTLOriginMake (0, 0, 0);
  MTLSize extent = MTLSizeMake (width, height, 1);
  [blit copyFromTexture:texture sourceSlice:0 sourceLevel:0
           sourceOrigin:origin sourceSize:extent toTexture:drawable.texture
       destinationSlice:0 destinationLevel:0 destinationOrigin:origin];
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
      [self finish:source success:ok];
    });
  }];
  [command commit];
  return YES;
}

- (void)enqueueLatest
{
  id source = latest;
  NSUInteger serial = offered;
  [busy addObject:source];
  pending = NO;
  submitted++;
  dispatch_async (render, ^{
    @autoreleasepool
      {
        if (![self encode:source serial:serial])
          dispatch_async (dispatch_get_main_queue (), ^{
            [self finish:source success:NO];
          });
      }
  });
}

- (void)submit:(IOSurfaceRef)surface
{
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
