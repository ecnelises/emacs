// SPDX-License-Identifier: GPL-3.0-or-later
// Feed VT bytes directly. Use a private pasteboard, never the user's clipboard.
#import "chez-grid.h"

#define CHECK(expr) do { if (!(expr)) { fprintf (stderr, "Grid failure at %d: %s\n", __LINE__, #expr); return 1; } } while (0)

static void
feed (CFGridView *view, const char *text)
{
  emacs_vt_feed (view.grid, (const unsigned char *)text, strlen (text));
  view.grid = view.grid;
  view.needsDisplay = YES;
}

static BOOL
wait_for_grid (CFGridView *view, NSData *old)
{
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
  do
    @autoreleasepool
      {
        [view.window displayIfNeeded];
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
        if (!CFMetalTextView.rendererMode && !view.metalMetrics) return YES;
        if (view.metalReadback && view.metalReadback != old) return YES;
      }
  while (deadline.timeIntervalSinceNow > 0);
  return NO;
}

static const uint8_t *
sample (CFGridView *view, CGFloat column, CGFloat row)
{
  CGFloat scale = view.window.backingScaleFactor;
  NSSize cell = grid_cell_size (view.font);
  NSUInteger width = [view.metalMetrics[@"width"] unsignedIntegerValue];
  NSUInteger x = (gridInset + cell.width * column) * scale;
  NSUInteger y = (gridInset + cell.height * row) * scale;
  return (const uint8_t *)view.metalReadback.bytes + (y * width + x) * 4;
}

static const uint8_t *
center (CFGridView *view, int column)
{
  return sample (view, column + .5, .5);
}

static BOOL
preedit_caret (NSTextView *input)
{
  NSRect r = [input firstRectForCharacterRange:input.selectedRange actualRange:NULL];
  r = [input convertRect:[input.window convertRectFromScreen:r] fromView:nil];
  NSBitmapImageRep *rep = [input bitmapImageRepForCachingDisplayInRect:input.bounds];
  [input cacheDisplayInRect:input.bounds toBitmapImageRep:rep];
  CGFloat scale = rep.pixelsWide / NSWidth (input.bounds);
  if (!NSIntersectsRect (input.bounds, NSMakeRect (NSMinX (r), NSMinY (r), 1, NSHeight (r)))) return NO;
  NSInteger center = round ((NSMinX (r) - NSMinX (input.bounds)) * scale);
  for (NSInteger x = MAX (0, center - 1); x < MIN (rep.pixelsWide, center + 3); ++x)
    {
      NSInteger red = 0;
      for (NSInteger y = 0; y < rep.pixelsHigh; ++y)
        {
          NSColor *c = [[rep colorAtX:x y:y] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
          if (c.redComponent > c.greenComponent + .35) ++red;
        }
      if (red > rep.pixelsHigh / 2) return YES;
    }
  return NO;
}

static NSEvent *
mouse (CFGridView *view, NSEventType type, int column, int clicks)
{
  NSSize cell = grid_cell_size (view.font);
  NSPoint p = NSMakePoint (gridInset + cell.width * (column + .5), gridInset + cell.height * .5);
  return [NSEvent mouseEventWithType:type location:[view convertPoint:p toView:nil]
                       modifierFlags:0 timestamp:0 windowNumber:view.window.windowNumber
                             context:nil eventNumber:1 clickCount:clicks pressure:1];
}

int
main (void)
{
  @autoreleasepool
    {
      setenv ("CHEZ_TEST_GPU_READBACK", "1", 1);
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
      [NSApp finishLaunching];
      CFMetalTextView.rendererMode = 1;
      NSRect frame = NSMakeRect (0, 0, 480, 220);
      NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled
                                                       backing:NSBackingStoreBuffered defer:NO];
      window.releasedWhenClosed = NO;
      CFGridView *view = [[CFGridView alloc] initWithFrame:frame];
      window.contentView = view;
      CFMetalTextView *editor = [[CFMetalTextView alloc] initWithFrame:frame];
      editor.textColor = NSColor.whiteColor;
      editor.backgroundColor = NSColor.blackColor;
      editor.insertionPointColor = NSColor.whiteColor;
      editor.cursorStyle = 0;
      editor.selectedTextAttributes = @{ NSBackgroundColorAttributeName:NSColor.blueColor };
      NSArray *accents = @[NSColor.whiteColor, NSColor.blueColor, NSColor.cyanColor,
                           NSColor.purpleColor, NSColor.yellowColor, NSColor.magentaColor,
                           NSColor.greenColor, NSColor.blueColor, NSColor.redColor];
      [view applyTheme:editor accents:accents];
      view.font = [NSFont fontWithName:@"Menlo" size:17];
      unsigned size = [CFGridView packedSize:frame.size font:view.font];
      struct emacs_vt *grid = emacs_vt_new (size & 65535, size >> 16);
      CHECK (grid && size >> 16 > 2 && (size & 65535) > 12);
      view.grid = grid;
      feed (view, "\033[1;4;31mA\033[0m中e\u0301👩🏽‍💻\033[42m \033[0m\033[34;7m \033[0m");
      CHECK (emacs_vt_state (grid).x == 8);
      CHECK ([view.accessibilityValue hasPrefix:@"A中e\u0301👩🏽‍💻  "]);
      [window makeFirstResponder:view];
      [window orderBack:nil];
      CHECK (wait_for_grid (view, nil));
      CHECK ([view.metalMetrics[@"outlineGlyphs"] integerValue] >= 3);
      CHECK ([view.metalMetrics[@"bitmapGlyphs"] integerValue] >= 1);
      CHECK ([view.metalMetrics[@"decorations"] integerValue] > 0);
      CHECK ([view.metalMetrics[@"errors"] integerValue] == 0);
      CGFloat scale = window.backingScaleFactor;
      NSSize step = grid_cell_size (view.font);
      NSUInteger stride = [view.metalMetrics[@"width"] unsignedIntegerValue] * 4;
      CHECK (view.metalReadback.length == stride * round (frame.size.height * scale));
      unsigned red = 0, chinese = 0, accent = 0, emoji = 0;
      for (int y = gridInset * scale; y < (gridInset + step.height) * scale; ++y)
        for (int x = gridInset * scale; x < (gridInset + 6 * step.width) * scale; ++x)
          {
            int col = (x / scale - gridInset) / step.width;
            const uint8_t *p = (const uint8_t *)view.metalReadback.bytes + y * stride + x * 4;
            if (col == 0) red += p[2] > p[1] + 50;
            else if (col < 3) chinese += p[2] > 100;
            else if (col == 3) accent += p[2] > 100;
            else emoji += abs (p[2] - p[0]) > 30;
          }
      CHECK (red > 8 && chinese > 12 && accent > 6 && emoji > 15);
      const uint8_t *green = center (view, 6), *blue = center (view, 7);
      CHECK (green[1] > green[2] && green[1] > green[0]);
      CHECK (blue[0] > blue[2] && blue[0] > blue[1]);
      CHECK (center (view, 8)[0] < 64 && sample (view, 8 + .5 / step.width, .5)[0] > 200);
      NSData *old = view.metalReadback;
      [view mouseDown:mouse (view, NSEventTypeLeftMouseDown, 2, 1)];
      [view mouseDragged:mouse (view, NSEventTypeLeftMouseDragged, 5, 1)];
      CHECK ([view.selectedText isEqual:@"中e\u0301👩🏽‍💻"]);
      NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
      CHECK ([view writeSelectionToPasteboard:board]);
      CHECK ([[board stringForType:NSPasteboardTypeString] isEqual:view.selectedText]);
      [board releaseGlobally];
      CHECK (wait_for_grid (view, old));
      CHECK (sample (view, 1.5, .05)[0] > 200);
      [view mouseDown:mouse (view, NSEventTypeLeftMouseDown, 3, 2)];
      CHECK ([view.selectedText isEqual:@"A中e\u0301👩🏽‍💻"]);
      [view selectAll:nil];
      CHECK ([view.selectedText isEqual:@"A中e\u0301👩🏽‍💻  "]);
      NSEvent *left = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                                  modifierFlags:0 timestamp:0 windowNumber:window.windowNumber
                                        context:nil characters:@"" charactersIgnoringModifiers:@""
                                      isARepeat:NO keyCode:123];
      CHECK ([[view inputForKey:left] isEqual:@"\033[D"]);
      CHECK (!view.selectedText.length);
      old = view.metalReadback;
      editor.cursorStyle = 2;
      editor.insertionPointColor = NSColor.redColor;
      [view applyTheme:editor accents:accents];
      CHECK (wait_for_grid (view, old));
      CHECK (sample (view, 8.5, .96)[2] > 200 && center (view, 8)[2] < 64);
      old = view.metalReadback;
      feed (view, "\033[?1h\033[?25l");
      CHECK ([[view inputForKey:left] isEqual:@"\033OD"]);
      CHECK (wait_for_grid (view, old));
      CHECK (center (view, 8)[0] < 64);
      old = view.metalReadback;
      editor.cursorStyle = 1;
      editor.backgroundColor = NSColor.whiteColor;
      editor.textColor = NSColor.blackColor;
      [view applyTheme:editor accents:accents];
      view.font = [NSFont fontWithName:@"Menlo" size:25];
      unsigned changed = [CFGridView packedSize:frame.size font:view.font];
      CHECK ((changed >> 16) < (size >> 16) && (changed & 65535) < (size & 65535));
      CHECK (emacs_vt_resize (grid, changed & 65535, changed >> 16));
      feed (view, "\033[H\033[2J\033[?25h😀");
      CHECK (wait_for_grid (view, old));
      CHECK (center (view, 2)[0] == 255);
      CHECK (sample (view, 2.5, .02)[0] < 64);
      for (unsigned i = 0; i < (changed >> 16); ++i) feed (view, "\r\nrow");
      CHECK (emacs_vt_scroll_view (grid, 1) == 1);
      CHECK ([view.accessibilityValue hasPrefix:@"😀"]);
      CHECK (!emacs_vt_state (grid).visible);
      CHECK (emacs_vt_scroll_view (grid, 0) == 0);
      CHECK ([view.accessibilityValue hasPrefix:@"row"] && emacs_vt_state (grid).visible);
      CFMetalTextView.rendererMode = 0;
      view.needsDisplay = YES;
      CHECK (wait_for_grid (view, view.metalReadback) && !view.metalMetrics);
      CHECK (view.grid == grid && emacs_vt_state (grid).x == 3);
      CFTerminalInput *input = [[CFTerminalInput alloc] initWithFrame:NSMakeRect (0, 0, 60, 24)];
      [input beginIn:view font:view.font];
      CHECK (window.firstResponder == view && view.inputContext == input.inputContext);
      CHECK (![input handlePrintableKey:left]);
      [input setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0) replacementRange:input.selectedRange];
      CHECK (![input takeCommit] && input.alphaValue && NSContainsRect (view.visibleRect, input.frame));
      CHECK (fabs (NSMinX (view.cursorRect) - NSMinX (input.frame)) < 1);
      input.insertionPointColor = NSColor.redColor;
      CHECK (preedit_caret (input));
      [input setMarkedText:@"ni" selectedRange:NSMakeRange (1, 0) replacementRange:input.markedRange];
      CHECK (preedit_caret (input));
      feed (view, "abc");
      CHECK (![input takeCommit] && fabs (NSMinX (view.cursorRect) - NSMinX (input.frame)) < 1);
      [input insertText:@"你😀" replacementRange:input.markedRange];
      CHECK ([[input takeCommit] isEqual:[@"你😀" dataUsingEncoding:NSUTF8StringEncoding]]);
      CHECK (![input takeCommit] && !input.alphaValue);
      NSString *longInput = [@"" stringByPaddingToLength:110 withString:@"zhong" startingAtIndex:0];
      [input setMarkedText:longInput selectedRange:NSMakeRange (longInput.length, 0)
          replacementRange:input.selectedRange];
      CHECK (NSContainsRect (view.visibleRect, input.frame) && preedit_caret (input));
      for (NSNumber *position in @[@55, @0, @110])
        {
          input.selectedRange = NSMakeRange (position.unsignedIntegerValue, 0);
          CHECK (![input takeCommit] && preedit_caret (input));
        }
      [input setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0) replacementRange:input.markedRange];
      CHECK (NSMinX (input.bounds) == 0 && preedit_caret (input));
      [input insertText:@"" replacementRange:input.markedRange];
      CHECK (![input takeCommit] && !input.string.length);
      [input setMarkedText:@"x" selectedRange:NSMakeRange (1, 0) replacementRange:input.selectedRange];
      CHECK (![input takeCommit] && preedit_caret (input));
      [input finish];
      CHECK (!view.terminalInput && !input.superview && ![input takeCommit]);
      view.grid = NULL;
      [window close];
      emacs_vt_free (grid);
      puts ("Metal terminal grid, CJK, emoji, ANSI colors, cursor, font metrics and input passed");
    }
  return 0;
}
