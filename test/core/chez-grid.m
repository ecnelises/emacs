// SPDX-License-Identifier: GPL-3.0-or-later
// Feed VT bytes directly. Never open a shell or access the pasteboard.
#import "chez-grid.h"

#define CHECK(expr) do { if (!(expr)) { fprintf (stderr, "Grid failure at %d: %s\n", __LINE__, #expr); return 1; } } while (0)

static void
feed (CFGridView *view, const char *text)
{
  emacs_vt_feed (view.grid, (const unsigned char *)text, strlen (text));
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
center (CFGridView *view, int column)
{
  CGFloat scale = view.window.backingScaleFactor;
  NSSize cell = grid_cell_size (view.font);
  NSUInteger width = [view.metalMetrics[@"width"] unsignedIntegerValue];
  NSUInteger x = (gridInset + cell.width * (column + .5)) * scale;
  NSUInteger y = (gridInset + cell.height * .5) * scale;
  return (const uint8_t *)view.metalReadback.bytes + (y * width + x) * 4;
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
      const uint8_t *green = center (view, 6), *blue = center (view, 7), *cursor = center (view, 8);
      CHECK (green[1] > green[2] && green[1] > green[0]);
      CHECK (blue[0] > blue[2] && blue[0] > blue[1]);
      CHECK (cursor[0] == 255 && cursor[1] == 255 && cursor[2] == 255);
      NSEvent *left = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                                  modifierFlags:0 timestamp:0 windowNumber:window.windowNumber
                                        context:nil characters:@"" charactersIgnoringModifiers:@""
                                      isARepeat:NO keyCode:123];
      CHECK ([[view inputForKey:left] isEqual:@"\033[D"]);
      NSData *old = view.metalReadback;
      feed (view, "\033[?1h\033[?25l");
      CHECK ([[view inputForKey:left] isEqual:@"\033OD"]);
      CHECK (wait_for_grid (view, old));
      CHECK (center (view, 8)[0] < 64);
      old = view.metalReadback;
      view.font = [NSFont fontWithName:@"Menlo" size:25];
      unsigned changed = [CFGridView packedSize:frame.size font:view.font];
      CHECK ((changed >> 16) < (size >> 16) && (changed & 65535) < (size & 65535));
      CHECK (emacs_vt_resize (grid, changed & 65535, changed >> 16));
      feed (view, "\033[H\033[2J\033[?25h😀");
      CHECK (wait_for_grid (view, old));
      CHECK (center (view, 2)[0] == 255);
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
      view.grid = NULL;
      [window close];
      emacs_vt_free (grid);
      puts ("Metal terminal grid, CJK, emoji, ANSI colors, cursor, font metrics and input passed");
    }
  return 0;
}
