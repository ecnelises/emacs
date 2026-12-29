// SPDX-License-Identifier: GPL-3.0-or-later
#import "chez-canvas.h"
#import <QuartzCore/CAMetalLayer.h>

#define CHECK(x) do { if (!(x)) { fprintf (stderr, "%s:%d: %s\n", __FILE__, __LINE__, #x); return 1; } } while (0)

// Control only the drawable wait. Successful attempts use a real
// CAMetalLayer, GPU queue and shared mask cache.
@interface CFMetalCanvas (Test)
- (id<CAMetalDrawable>)acquireDrawable;
@end
@interface ProbeCanvas : CFMetalCanvas
@property NSUInteger requests, deny;
@property dispatch_semaphore_t acquired, resume;
@end
@implementation ProbeCanvas
- (id<CAMetalDrawable>)acquireDrawable
{
  if (++self.requests <= self.deny) return nil;
  id<CAMetalDrawable> drawable = [super acquireDrawable];
  if (self.acquired && self.requests == 1)
    {
      dispatch_semaphore_signal (self.acquired);
      dispatch_semaphore_wait (self.resume, dispatch_time (DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    }
  return drawable;
}
@end

static BOOL
await (BOOL (^ready) (void))
{
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:4];
  while (!ready ())
    @autoreleasepool
      {
        if (deadline.timeIntervalSinceNow <= 0) return NO;
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
      }
  return YES;
}

// Force the first drawable to belong to the previous size. Inspect the
// far edge of each replacement and the first frame after the drag.
static int
resize_frames (NSView *view, unsigned scale, NSImage *image)
{
  ProbeCanvas *canvas = [[ProbeCanvas alloc] initWithView:view visible:view.bounds scale:scale];
  CHECK ([canvas matches:view visible:view.bounds scale:scale]);
  CHECK (![canvas matches:view visible:view.bounds scale:3 - scale]);
  canvas.acquired = dispatch_semaphore_create (0);
  canvas.resume = dispatch_semaphore_create (0);
  CFTextFrame *old = [[CFTextFrame alloc] initWithView:view visible:view.bounds scale:scale];
  [canvas submit:old visible:view.bounds start:CACurrentMediaTime ()];
  CHECK (await (^BOOL{ return !dispatch_semaphore_wait (canvas.acquired, DISPATCH_TIME_NOW); }));
  NSSize steps[] = {{161, 77}, {92, 51}, {128, 64}, {128, 64}};
  for (int i = 0; i < 4; ++i)
    {
      NSRect rect = {NSZeroPoint, steps[i]};
      CFTextFrame *frame = [[CFTextFrame alloc] initWithView:view visible:rect scale:scale];
      [frame image:image inRect:NSMakeRect (-4, -3, 16, 12)];
      [frame fill:NSMakeRect (5, 1, 1, 6) color:NSColor.greenColor above:YES];
      [frame fill:NSMakeRect (NSMaxX (rect) - 1, NSMaxY (rect) - 1, 1, 1)
             color:i == 3 ? NSColor.blueColor : NSColor.redColor above:YES];
      [canvas submit:frame visible:rect start:CACurrentMediaTime ()];
      if (!i) dispatch_semaphore_signal (canvas.resume);
      CHECK (await (^BOOL{ return [canvas.metrics[@"completed"] intValue] == i + 1; }));
      NSData *readback = canvas.readback;
      CHECK (readback.length == NSWidth (rect) * NSHeight (rect) * scale * scale * 4);
      const uint8_t *last = (const uint8_t *)readback.bytes + readback.length - 4;
      CHECK (last[i == 3 ? 0 : 2] == 255 && last[1] == 0);
      const uint8_t *pixels = readback.bytes;
      NSUInteger stride = NSWidth (rect) * scale * 4;
      CHECK (pixels[2] == 255 && pixels[1] == (scale == 2 ? 255 : 0) && pixels[0] == 0);
      CHECK (pixels[4 * scale * stride] == 255 && pixels[4 * scale * stride + 2] == 0);
      CHECK (pixels[4 * scale * stride + 5 * scale * 4 + 1] == 255);
    }
  CHECK (!canvas.failed && [canvas.metrics[@"coalesced"] intValue] == 1);
  [canvas detach];
  CHECK (![canvas matches:view visible:view.bounds scale:scale]);
  return 0;
}

static ProbeCanvas *
make_canvas (NSView *view)
{
  return [[ProbeCanvas alloc] initWithView:view visible:view.bounds scale:1];
}

static CFTextFrame *
packet (NSView *view, NSColor *color)
{
  CFTextFrame *frame = [[CFTextFrame alloc] initWithView:view visible:view.bounds scale:1];
  [frame fill:view.bounds color:color above:NO];
  return frame;
}

static void
letter (CFTextFrame *frame, CGFloat size)
{
  NSFont *font = [NSFont fontWithName:@"Menlo" size:size];
  CGGlyph glyph;
  unichar c = 'W';
  CTFontGetGlyphsForCharacters ((__bridge CTFontRef)font, &c, &glyph, 1);
  CGPoint origin = {16, 32};
  [frame glyphs:&glyph positions:&origin count:1 font:font ink:NSColor.blackColor bold:NO italic:NO];
}

static void
submit (ProbeCanvas *canvas, NSView *view, CFTextFrame *frame)
{
  [canvas submit:frame visible:view.bounds start:CACurrentMediaTime ()];
}

// The same glyph and phase cross a selection, then the colors swap.
// Only Retina needs two cache entries. The second frame must reuse both.
static int
stroke_modes (NSView *view, unsigned scale)
{
  ProbeCanvas *canvas = [[ProbeCanvas alloc] initWithView:view visible:view.bounds scale:scale];
  CHECK (canvas);
  NSFont *font = [NSFont fontWithName:@"Menlo" size:17];
  UniChar c = 'm';
  CGGlyph glyphs[3];
  CHECK (CTFontGetGlyphsForCharacters ((__bridge CTFontRef)font, &c, glyphs, 1));
  glyphs[1] = glyphs[2] = glyphs[0];
  CGPoint points[] = {{8,32}, {48,32}, {88,32}};
  NSColor *ink = [NSColor colorWithSRGBRed:.5 green:.5 blue:.5 alpha:1];
  for (int dark = 0; dark < 2; ++dark)
    {
      CFTextFrame *frame = [[CFTextFrame alloc] initWithView:view visible:view.bounds scale:scale];
      [frame fill:view.bounds color:dark ? NSColor.blackColor : NSColor.whiteColor above:NO];
      [frame fill:NSMakeRect (40,0,40,64) color:dark ? NSColor.whiteColor : NSColor.blackColor above:NO];
      [frame glyphs:glyphs positions:points count:3 font:font ink:ink bold:NO italic:NO];
      submit (canvas, view, frame);
      CHECK (await (^BOOL{ return [canvas.metrics[@"completed"] intValue] == dark + 1; }));
      // The canvas reports cumulative masks. The swapped frame must
      // leave both counters at exactly the first frame's values.
      CHECK ([canvas.metrics[@"hintedMasks"] intValue] == scale);
      CHECK ([canvas.metrics[@"rasterizedMasks"] intValue] == scale);
      CHECK (canvas.readback.length == 128 * 64 * scale * scale * 4);
      const uint8_t *pixels = canvas.readback.bytes;
      unsigned coverage[3] = {0};
      for (unsigned y = 0; y < 64 * scale; ++y)
        for (unsigned x = 0; x < 120 * scale; ++x)
          {
            unsigned cell = x / (40 * scale);
            int value = pixels[4 * (128 * scale * y + x)];
            coverage[cell] += (dark ^ (cell == 1)) ? value : 255 - value;
          }
      CHECK (coverage[0] && coverage[1] && coverage[0] == coverage[2]);
      unsigned lightInk = coverage[dark], darkInk = coverage[!dark];
      if (scale == 1) CHECK (abs ((int)lightInk - (int)darkInk) < lightInk / 20);
      else CHECK (lightInk > darkInk);
    }
  [canvas detach];
  return 0;
}

int
main (void)
{
  @autoreleasepool
    {
      setenv ("CHEZ_TEST_GPU_READBACK", "1", 1);
      [NSApplication sharedApplication];
      NSTextView *view = [[NSTextView alloc] initWithFrame:NSMakeRect (0, 0, 128, 64)];
      view.wantsLayer = YES;
      view.backgroundColor = NSColor.whiteColor;
      NSWindow *window = [[NSWindow alloc] initWithContentRect:view.bounds
                       styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
      window.releasedWhenClosed = NO;
      window.contentView = view;
      [window orderFrontRegardless];
      NSSize invalid[] = {{.2, 1}, {20, 0}, {8193, 4}, {3200, 3200}, {NAN, 4}};
      for (int i = 0; i < sizeof invalid / sizeof *invalid; ++i)
        {
          NSRect bounds = {NSZeroPoint, invalid[i]};
          CHECK (![[ProbeCanvas alloc] initWithView:view visible:bounds scale:2]);
        }

      ProbeCanvas *canvas = make_canvas (view);
      canvas.deny = 2;
      __block int replaced = 0, retired = 0;
      CFTextFrame *superseded = packet (view, NSColor.blackColor);
      superseded.timer = ^(CFFrameStage stage, double stamp) {
        if (stage == CFFrameCoalesced && stamp > 0) ++replaced;
      };
      submit (canvas, view, superseded);
      CHECK (await (^{ return [canvas.metrics[@"drawableTimeouts"] boolValue]; }));
      for (int i = 0; i < 30; ++i) submit (canvas, view, packet (view, NSColor.blackColor));
      submit (canvas, view, packet (view, NSColor.whiteColor));
      CHECK (await (^BOOL{ return canvas.readback != nil; }));
      CHECK (!canvas.failed && canvas.requests == 3);
      CHECK ([canvas.metrics[@"coalesced"] intValue] == 31);
      CHECK (replaced == 1);
      CHECK ([canvas.metrics[@"completed"] intValue] == 1);
      CHECK (((const uint8_t *)canvas.readback.bytes)[0] == 255);
      // One new miss after a success must not exhaust the old retry budget.
      canvas.deny = 4;
      submit (canvas, view, packet (view, NSColor.blackColor));
      CHECK (await (^BOOL{ return [canvas.metrics[@"completed"] intValue] == 2; }));
      CHECK (canvas.requests == 5 && ((const uint8_t *)canvas.readback.bytes)[0] == 0);
      canvas.deny = NSUIntegerMax;
      CFTextFrame *cancelled = packet (view, NSColor.whiteColor);
      cancelled.timer = ^(CFFrameStage stage, double stamp) {
        if (stage == CFFrameRetired && stamp > 0) ++retired;
      };
      submit (canvas, view, cancelled);
      CHECK (await (^{ return canvas.failed; }));
      CHECK (retired == 1);
      CHECK (canvas.requests == 8 && [canvas.metrics[@"drawableTimeouts"] intValue] == 6);
      [canvas detach];

      // Simulate rapid resizes while the first worker waits for its
      // drawable. Retain each stale canvas to exercise explicit detach.
      ProbeCanvas *blocked = make_canvas (view);
      blocked.acquired = dispatch_semaphore_create (0);
      blocked.resume = dispatch_semaphore_create (0);
      submit (blocked, view, packet (view, NSColor.whiteColor));
      CHECK (await (^BOOL{ return !dispatch_semaphore_wait (blocked.acquired, DISPATCH_TIME_NOW); }));
      CFTextFrame *pending = packet (view, NSColor.whiteColor);
      pending.timer = cancelled.timer;
      submit (blocked, view, pending);
      [blocked detach];
      CHECK (retired == 2);
      NSMutableArray *stale = [NSMutableArray array];
      for (int i = 0; i < 48; ++i)
        {
          ProbeCanvas *old = make_canvas (view);
          [stale addObject:old];
          submit (old, view, packet (view, NSColor.whiteColor));
          [old detach];
        }
      dispatch_semaphore_signal (blocked.resume);
      // Fail staging after the first glyph. The next pane must rasterize
      // that glyph again instead of accepting an uninitialized cache hit.
      ProbeCanvas *broken = make_canvas (view);
      CFTextFrame *bad = packet (view, NSColor.whiteColor);
      letter (bad, 18);
      letter (bad, 1024);
      submit (broken, view, bad);
      CHECK (await (^{ return broken.failed; }));
      [broken detach];
      CHECK (!blocked.failed && !blocked.readback);
      for (ProbeCanvas *old in stale) CHECK (!old.requests && !old.failed);
      ProbeCanvas *restored = make_canvas (view);
      CFTextFrame *good = packet (view, NSColor.whiteColor);
      letter (good, 18);
      submit (restored, view, good);
      CHECK (await (^BOOL{ return restored.readback != nil; }));
      CHECK ([restored.metrics[@"rasterizedMasks"] intValue] == 1);
      CHECK ([restored.metrics[@"hintedMasks"] intValue] == 1);
      const uint8_t *pixels = restored.readback.bytes;
      NSUInteger ink = 0;
      for (NSUInteger i = 0; i < restored.readback.length; i += 4)
        if (pixels[i] < 128) ink++;
      CHECK (ink > 10);
      [restored detach];
      CHECK (!stroke_modes (view, 1) && !stroke_modes (view, 2));
      // Keep the same image across backing changes. A cached 1x texture
      // must not replace the 2x representation, or vice versa.
      NSImage *image = [NSImage imageWithSize:NSMakeSize (16, 12) flipped:YES
        drawingHandler:^BOOL(NSRect dst) {
          CGContextRef context = NSGraphicsContext.currentContext.CGContext;
          CGSize pixel = CGContextConvertSizeToDeviceSpace (context, CGSizeMake (1, 1));
          [(fabs (pixel.width) > 1.5 ? NSColor.yellowColor : NSColor.redColor) setFill];
          NSRectFill (NSMakeRect (0, 0, 16, 6));
          [NSColor.blueColor setFill];
          NSRectFill (NSMakeRect (0, 6, 16, 6));
          return YES;
        }];
      CHECK (!resize_frames (view, 1, image) && !resize_frames (view, 2, image)
             && !resize_frames (view, 1, image));
      [window close];
      puts ("Metal drawable recovery, bounded fallback, resize cancellation and shared mask rollback passed");
    }
  return 0;
}
