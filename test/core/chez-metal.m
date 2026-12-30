// SPDX-License-Identifier: GPL-3.0-or-later
#import "chez-metal.h"
#import <Metal/Metal.h>

#define CHECK(expr) do { if (!(expr)) { fprintf (stderr, "Metal failure at %d: %s\n", __LINE__, #expr); return 1; } } while (0)

// Deterministic focus events without activating the editor on the user's desktop.
@interface ProbeWindow : CFMetalWindow
@property int focus;
@end
@implementation ProbeWindow
- (BOOL)isKeyWindow { return self.focus ? self.focus > 0 : super.isKeyWindow; }
@end

@interface CFMetalWindow (CompositionProbe)
- (void)rememberComposition:(NSTextView *)view;
- (BOOL)shouldReanchorComposition:(NSTextView *)view event:(NSEvent *)event;
@end

static BOOL
reanchor (NSTextView *view, NSString *key, NSEventModifierFlags flags)
{
  CFMetalWindow *window = (id)view.window;
  NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags
      timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber context:nil
      characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:4];
  return [window shouldReanchorComposition:view event:event];
}

// Exercise the AppKit backing paint used for initial acquisition, without
// depending on desktop capture permissions or the display refresh rate.
@interface CFMetalTextView (BackingProbe)
- (void)drawBacking:(NSRect)dirty;
@end

static NSInteger
backingCursorPixels (CFMetalTextView *view)
{
  NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
    pixelsWide:160 pixelsHigh:64 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES
    isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
  CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
  CGContextTranslateCTM (ctx, 0, 64);
  CGContextScaleCTM (ctx, 1, -1);
  [view drawBacking:NSMakeRect (0, 0, 160, 64)];
  [NSGraphicsContext restoreGraphicsState];
  NSInteger count = 0;
  for (int y = 0; y < 64; ++y)
    for (int x = 0; x < 160; ++x)
      {
        NSUInteger pixel[4];
        [bitmap getPixel:pixel atX:x y:y];
        if (pixel[0] > 240 && pixel[1] < 15 && pixel[2] > 240) ++count;
      }
  return count;
}

// Drive live resize without sending mouse events to the user's desktop.
@interface ProbeTextView : CFMetalTextView
@property BOOL simulateResize;
@property NSUInteger backingPaints;
@end
@implementation ProbeTextView
- (void)drawBacking:(NSRect)dirty
{
  self.backingPaints++;
  [super drawBacking:dirty];
}
- (BOOL)inLiveResize { return self.simulateResize || [super inLiveResize]; }
@end

static NSInteger
cursorPixels (CFMetalTextView *v, NSInteger *first)
{
  NSData *data = v.metalReadback;
  const unsigned char *p = data.bytes;
  NSUInteger width = [v.metalMetrics[@"width"] unsignedIntegerValue];
  NSInteger count = 0;
  for (NSUInteger i = 0; i < data.length / 4; i++)
    if (p[4*i] > 245 && p[4*i+1] < 10 && p[4*i+2] > 245)
      {
        if (!count++ && first) *first = i % width;
      }
  return count;
}

static void
drain (NSWindow *window, double seconds)
{
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
  do
    @autoreleasepool
      {
        [window displayIfNeeded];
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
      }
  while (end.timeIntervalSinceNow > 0);
}

static BOOL
canObservePresentation (NSWindow *window, const char *path)
{
  BOOL asleep = CGDisplayIsAsleep (CGMainDisplayID ());
  BOOL visible = (window.occlusionState & NSWindowOcclusionStateVisible) != 0;
  if (asleep || !visible)
    fprintf (stderr, "%s presentation timing unavailable (display asleep=%d, window visible=%d).\n",
             path, asleep, visible);
  return !asleep && visible;
}

int
main (void)
{
  @autoreleasepool
    {
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
      [NSApp finishLaunching];
      ProbeWindow *window = [[ProbeWindow alloc] initWithContentRect:NSMakeRect (0, 0, 670, 385)
                                                     styleMask:NSWindowStyleMaskTitled
                                                       backing:NSBackingStoreBuffered defer:NO];
      window.title = @"Chez TextKit and Metal test";
      [window useEditorAppearance:nil];
      CHECK ([window.appearance.name isEqual:NSApp.effectiveAppearance.name]);
      window.releasedWhenClosed = NO;
      [window center];
      NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:window.contentView.bounds];
      scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      window.contentView = scroll;
      unsetenv ("EMACS_COCOA_METAL");
      CHECK (CFMetalTextView.rendererMode == 1);
      CFMetalTextView.rendererMode = 2;
      ProbeTextView *view = [[ProbeTextView alloc] initWithFrame:window.contentView.bounds];
      view.richText = NO;
      view.font = [NSFont fontWithName:@"Menlo" size:16];
      view.textContainerInset = NSMakeSize (12, 12);
      view.verticallyResizable = YES;
      view.horizontallyResizable = NO;
      view.autoresizingMask = NSViewWidthSizable;
      view.maxSize = NSMakeSize (CGFLOAT_MAX, CGFLOAT_MAX);
      view.textContainer.containerSize = NSMakeSize (scroll.contentSize.width, CGFLOAT_MAX);
      view.textContainer.widthTracksTextView = YES;
      scroll.documentView = view;
      NSMutableString *text = [NSMutableString string];
      for (int i = 0; i < 100; ++i)
        [text appendFormat:@"(define (answer%d) 42)   ; 你好 世界  👩🏽‍💻\n", i];
      view.string = text;
      view.backgroundColor = NSColor.whiteColor;
      view.textColor = NSColor.blackColor;
      [view.layoutManager addTemporaryAttribute:NSForegroundColorAttributeName
                                         value:NSColor.systemBlueColor
                             forCharacterRange:NSMakeRange (0, 7)];
      [window makeFirstResponder:view];
      [window orderFrontRegardless];
      drain (window, 0.7);
      NSLog (@"Metal initial %@", view.metalMetrics);
      CHECK (MTLCreateSystemDefaultDevice ());
      CHECK ([view.metalMetrics[@"checked"] integerValue] > 0);
      for (int i = 0; i < 40; ++i)
        {
          [view scrollPoint:NSMakePoint (0, i * 14)];
          drain (window, 0.024);
        }
      NSLog (@"Metal scroll %@", view.metalMetrics);
      CHECK ([view.metalMetrics[@"scrollPixels"] integerValue] > 0);
      [view scrollPoint:NSZeroPoint];
      drain (window, 0.1);
      [view setSelectedRange:NSMakeRange (1, 6)];
      drain (window, 0.1);
      [view insertText:@"syntax" replacementRange:view.selectedRange];
      CHECK ([view.string hasPrefix:@"(syntax"]);
      for (int i = 0; i < 16; ++i)
        {
          [view.layoutManager addTemporaryAttribute:NSForegroundColorAttributeName
                                             value:i % 2 ? NSColor.redColor : NSColor.blueColor
                                 forCharacterRange:NSMakeRange (0, 7)];
          drain (window, 0.03);
        }
      drain (window, 0.25);
      NSLog (@"Metal edit %@", view.metalMetrics);
      CHECK ([view.metalMetrics[@"checked"] integerValue] > 5);
      if (canObservePresentation (window, "Reference"))
        CHECK ([view.metalMetrics[@"presented"] integerValue] > 0);
      CHECK ([view.metalMetrics[@"atlasGlyphs"] integerValue] > 0);
      CHECK ([view.metalMetrics[@"partial"] boolValue]);
      CHECK (![view.metalMetrics[@"failed"] boolValue]);
      CHECK (![view.metalMetrics[@"errors"] integerValue]);
      [view setMarkedText:@"中文" selectedRange:NSMakeRange (2, 0)
         replacementRange:NSMakeRange (NSNotFound, 0)];
      drain (window, 0.1);
      CHECK (view.hasMarkedText && !view.metalMetrics);
      [view unmarkText];
      [window setContentSize:NSMakeSize (542, 271)];
      drain (window, 0.3);
      CHECK ([view.metalMetrics[@"checked"] integerValue] > 0);
      CHECK ([view.string containsString:@"中文"]);
      NSLayoutManager *layout = view.layoutManager;
      NSRange selection = view.selectedRange;
      CFMetalTextView.rendererMode = 0;
      [view applyRendererMode];
      drain (window, 0.1);
      CHECK (!view.metalMetrics && layout == view.layoutManager);
      CHECK (NSEqualRanges (selection, view.selectedRange));
      view.font = [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];
      CFMetalTextView.rendererMode = 1;
      [view applyRendererMode];
      drain (window, 0.4);
      CHECK (layout == view.layoutManager && [view.metalMetrics[@"completed"] integerValue] > 0);
      CHECK (![view.metalMetrics[@"checked"] integerValue]);
      NSUInteger paints = view.backingPaints;
      view.simulateResize = YES;
      [view viewWillStartLiveResize];
      CHECK (view.layerContentsRedrawPolicy == NSViewLayerContentsRedrawDuringViewResize);
      for (NSNumber *width in @[@668, @420, @542])
        {
          NSInteger before = [view.metalMetrics[@"completed"] integerValue];
          [window setContentSize:NSMakeSize (width.doubleValue, 271)];
          drain (window, 0.12);
          CHECK ([view.metalMetrics[@"completed"] integerValue] > before);
          CHECK ([view.metalMetrics[@"width"] integerValue] == lround (NSWidth (view.visibleRect) * window.backingScaleFactor));
          CHECK (view.backingPaints == paints && layout == view.layoutManager);
          CHECK (NSEqualRanges (selection, view.selectedRange));
        }
      NSInteger beforeEnd = [view.metalMetrics[@"completed"] integerValue];
      view.simulateResize = NO;
      [view viewDidEndLiveResize];
      drain (window, 0.4);
      CHECK (view.layerContentsRedrawPolicy == NSViewLayerContentsRedrawOnSetNeedsDisplay);
      CHECK (view.backingPaints == paints && [view.metalMetrics[@"completed"] integerValue] > beforeEnd);
      CHECK ([view.metalMetrics[@"direct"] boolValue] && [view.metalMetrics[@"completed"] integerValue] > 0);
      for (int i = 0; i < 40; ++i)
        {
          [view scrollPoint:NSMakePoint (0, i * 14)];
          drain (window, 0.024);
        }
      NSLog (@"Metal regular %@", view.metalMetrics);
      CHECK ([view.metalMetrics[@"completed"] unsignedIntegerValue] > 5);
      if (canObservePresentation (window, "Direct"))
        CHECK ([view.metalMetrics[@"presented"] integerValue] > 0);
      CHECK ([view.metalMetrics[@"prepareP95ms"] doubleValue] > 0);
      CHECK (![view.metalMetrics[@"failed"] boolValue]);
      CHECK ([view.metalMetrics[@"direct"] boolValue]);
      CHECK ([view.metalMetrics[@"outlineGlyphs"] integerValue] > 100);
      CHECK ([view.metalMetrics[@"bitmapGlyphs"] integerValue] > 0);
      CHECK (![view.metalMetrics[@"readbacks"] integerValue]);
      setenv ("CHEZ_TEST_GPU_READBACK", "1", 1);
      [view applyRendererMode];
      window.focus = 1;
      view.insertionPointColor = [NSColor colorWithSRGBRed:1 green:0 blue:1 alpha:1];
      [view scrollPoint:NSZeroPoint];
      [view setSelectedRange:NSMakeRange (0, 0)];
      drain (window, 0.25);
      NSInteger first = -1, second = -1;
      NSInteger bar = cursorPixels (view, &first);
      CHECK (bar > 10 && first >= 0);
      [view setSelectedRange:NSMakeRange (3, 0)];
      drain (window, 0.15);
      CHECK (cursorPixels (view, &second) > 10 && second > first);
      window.focus = -1;
      [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidResignKeyNotification object:window];
      drain (window, 0.15);
      CHECK (view.metalReadback.length && cursorPixels (view, NULL) == 0);
      // Emphasis has its own invalidation path. No font, ruler or
      // selection update should be needed to show or hide the bar.
      view.emphasizeCaret = YES;
      drain (window, 0.15);
      CHECK (cursorPixels (view, NULL) >= bar);
      [view setSelectedRange:NSMakeRange (0, 2)];
      drain (window, 0.15);
      CHECK (!cursorPixels (view, NULL));
      [view setSelectedRange:NSMakeRange (3, 0)];
      CHECK ([window makeFirstResponder:nil]);
      drain (window, 0.15);
      CHECK (!cursorPixels (view, NULL));
      CHECK ([window makeFirstResponder:view]);
      drain (window, 0.15);
      CHECK (cursorPixels (view, NULL) >= bar);
      NSRange point = view.selectedRange;
      CFMetalTextView.rendererMode = 0;
      [view applyRendererMode];
      drain (window, 0.15);
      CHECK (!view.metalMetrics && view.emphasizeCaret && NSEqualRanges (point, view.selectedRange));
      CHECK (backingCursorPixels (view) > 10);
      view.emphasizeCaret = NO;
      CHECK (!backingCursorPixels (view));
      view.emphasizeCaret = YES;
      CFMetalTextView.rendererMode = 1;
      [view applyRendererMode];
      drain (window, 0.25);
      CHECK (cursorPixels (view, NULL) >= bar && layout == view.layoutManager);
      view.emphasizeCaret = NO;
      drain (window, 0.15);
      CHECK (!cursorPixels (view, NULL));
      view.cursorStyle = 1;
      window.focus = 1;
      [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:window];
      drain (window, 0.15);
      CHECK (cursorPixels (view, NULL) > bar);
      view.cursorStyle = 2;
      [view setSelectedRange:NSMakeRange (0, 0)];
      drain (window, 0.15);
      CHECK (cursorPixels (view, NULL) > 4);
      [view setMarkedText:@"输入" selectedRange:NSMakeRange (2, 0)
         replacementRange:NSMakeRange (NSNotFound, 0)];
      drain (window, 0.15);
      CHECK (view.hasMarkedText && [view.metalMetrics[@"direct"] boolValue]);
      CHECK ([view.metalMetrics[@"decorations"] integerValue] > 0);
      [view setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0) replacementRange:view.markedRange];
      [window rememberComposition:view];
      CHECK (!reanchor (view, @"h", 0));
      CFCompositionMoved (view);
      NSTimer *burst = [window valueForKey:@"geometryTimer"];
      CFCompositionMoved (view);
      CHECK (burst.valid && burst == [window valueForKey:@"geometryTimer"]);
      drain (window, 0.15);
      CHECK (!burst.valid && ![window valueForKey:@"geometryTimer"] && view.hasMarkedText);
      NSPoint origin = window.frame.origin;
      [window setFrameOrigin:NSMakePoint (origin.x, origin.y - 50)];
      CHECK (reanchor (view, @"h", 0));
      [window setFrameOrigin:NSMakePoint (origin.x + 80, origin.y - 50)];
      CHECK (reanchor (view, @"h", 0));
      for (NSString *key in @[@" ", @"2", @"\033", @"\r", @"\177", @"-"])
        CHECK (!reanchor (view, key, 0));
      CHECK (!reanchor (view, @"h", NSEventModifierFlagCommand));
      [view setMarkedText:@"ni" selectedRange:NSMakeRange (1, 0) replacementRange:view.markedRange];
      CHECK (!reanchor (view, @"h", 0));
      [view setMarkedText:@"输入" selectedRange:NSMakeRange (2, 0) replacementRange:view.markedRange];
      CHECK (!reanchor (view, @"h", 0));
      [window setFrameOrigin:origin];
      [view unmarkText];
      [view setSelectedRange:NSMakeRange (0, 2)];
      drain (window, 0.15);
      CHECK ([view.metalMetrics[@"backgrounds"] integerValue] > 0);
      CHECK (view.metalReadback.length && cursorPixels (view, NULL) == 0);
      CHECK (![view.metalMetrics[@"failed"] boolValue]);
      // Change only this probe application's palette. Check a fixed
      // theme, then opt back into live system changes without a restart.
      NSAppearance *light = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
      NSAppearance *dark = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
      [window useEditorAppearance:dark];
      NSApp.appearance = light;
      drain (window, 0.1);
      CHECK ([view.effectiveAppearance.name isEqual:dark.name]);
      [window useEditorAppearance:nil];
      drain (window, 0.1);
      CHECK ([view.effectiveAppearance.name isEqual:light.name]);
      NSApp.appearance = dark;
      drain (window, 0.1);
      CHECK ([view.effectiveAppearance.name isEqual:dark.name]);
      NSApp.appearance = nil;
      [window close];
    }
  return 0;
}
