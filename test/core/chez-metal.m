// SPDX-License-Identifier: GPL-3.0-or-later
#import "chez-metal.h"
#import <Metal/Metal.h>

#define CHECK(expr) do { if (!(expr)) { fprintf (stderr, "Metal failure at %d: %s\n", __LINE__, #expr); return 1; } } while (0)

// Deterministic focus events without activating the editor on the user's desktop.
@interface ProbeWindow : NSWindow
@property int focus;
@end
@implementation ProbeWindow
- (BOOL)isKeyWindow { return self.focus ? self.focus > 0 : super.isKeyWindow; }
@end

// Drive live resize without sending mouse events to the user's desktop.
@interface ProbeTextView : CFMetalTextView
@property BOOL simulateResize;
@end
@implementation ProbeTextView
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
      if (CGDisplayIsAsleep (CGMainDisplayID ())
          || !(window.occlusionState & NSWindowOcclusionStateVisible))
        fprintf (stderr, "Display asleep or window occluded. Skipping presentation timing.\n");
      else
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
      view.simulateResize = YES;
      [view viewWillStartLiveResize];
      CHECK (view.layerContentsRedrawPolicy == NSViewLayerContentsRedrawDuringViewResize);
      for (NSNumber *width in @[@668, @420, @542])
        {
          [window setContentSize:NSMakeSize (width.doubleValue, 271)];
          drain (window, 0.04);
          CHECK (!view.metalMetrics && layout == view.layoutManager);
          CHECK (NSEqualRanges (selection, view.selectedRange));
        }
      view.simulateResize = NO;
      [view viewDidEndLiveResize];
      drain (window, 0.4);
      CHECK (view.layerContentsRedrawPolicy == NSViewLayerContentsRedrawOnSetNeedsDisplay);
      CHECK ([view.metalMetrics[@"direct"] boolValue] && [view.metalMetrics[@"completed"] integerValue] > 0);
      for (int i = 0; i < 40; ++i)
        {
          [view scrollPoint:NSMakePoint (0, i * 14)];
          drain (window, 0.024);
        }
      NSLog (@"Metal regular %@", view.metalMetrics);
      CHECK ([view.metalMetrics[@"completed"] unsignedIntegerValue] > 5);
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
      [view unmarkText];
      [view setSelectedRange:NSMakeRange (0, 2)];
      drain (window, 0.15);
      CHECK ([view.metalMetrics[@"backgrounds"] integerValue] > 0);
      CHECK (view.metalReadback.length && cursorPixels (view, NULL) == 0);
      CHECK (![view.metalMetrics[@"failed"] boolValue]);
      [window close];
    }
  return 0;
}
