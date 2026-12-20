// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the actual minibuffer without a document, profile or filesystem.
#import <Cocoa/Cocoa.h>
#import "chez-metal.h"

@interface CFMiniTestHost : NSObject
@property NSWindow *window;
@property NSTextView *view;
@property NSArray<NSColor *> *syntaxColors;
@property NSArray *files;
@property int action;
@property NSData *payload;
@end
@implementation CFMiniTestHost
@end
static CFMiniTestHost *host;

static NSFont *
editor_font (BOOL variable, CGFloat delta, BOOL bold)
{
  return [NSFont fontWithName:bold ? @"Menlo-Bold" : @"Menlo" size:17 + delta];
}

static NSString *
modified_key (NSEvent *event, BOOL control, BOOL meta, BOOL shift)
{
  return event.charactersIgnoringModifiers;
}

#import "chez-minibuffer.h"

#define CHECK(expr) do { if (!(expr)) { fprintf (stderr, "Mini failure at %d: %s\n", __LINE__, #expr); return 1; } } while (0)

static BOOL
refresh (NSData *old)
{
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
  do
    @autoreleasepool
      {
        [host.window displayIfNeeded];
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                            untilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        if (event) [NSApp sendEvent:event];
        [NSApp updateWindows];
        if (!CFMetalTextView.rendererMode) return !mini.direct && !mini.metalMetrics;
        if (mini.metalReadback && mini.metalReadback != old) return YES;
      }
  while (deadline.timeIntervalSinceNow > 0);
  return NO;
}

// The label frame and native buttons are bottom-up AppKit points.
// The renderer exposes top-down, packed BGRA pixels only in test mode.
static unsigned
ink (NSView *view)
{
  CGFloat scale = host.window.backingScaleFactor;
  NSUInteger width = [mini.metalMetrics[@"width"] unsignedIntegerValue];
  const uint8_t *data = mini.metalReadback.bytes;
  NSRect rect = [view convertRect:view.bounds toView:mini];
  unsigned count = 0;
  for (int y = (NSHeight (mini.bounds) - NSMaxY (rect))*scale;
       y < (NSHeight (mini.bounds) - NSMinY (rect))*scale; ++y)
    for (int x = NSMinX (rect)*scale; x < NSMaxX (rect)*scale; ++x)
      {
        const uint8_t *p = data + 4 * (width*y+x);
        if (p[2] > 130 || p[1] > 130) ++count;
      }
  return count;
}

static BOOL
highlighted (NSUInteger i)
{
  CGFloat scale = host.window.backingScaleFactor;
  NSUInteger width = [mini.metalMetrics[@"width"] unsignedIntegerValue];
  NSUInteger y = (NSHeight (mini.bounds) - NSMidY (mini.rows[i].frame))*scale;
  const uint8_t *data = mini.metalReadback.bytes;
  return data[4*(width*y+6*(NSUInteger)scale)] > 160;
}

int
main (void)
{
  @autoreleasepool
    {
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
      [NSApp finishLaunching];
      setenv ("CHEZ_TEST_GPU_READBACK", "1", 1);
      CFMetalTextView.rendererMode = 1;
      host = [CFMiniTestHost new];
      NSRect frame = NSMakeRect (0,0,620,410);
      host.window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered defer:NO];
      host.window.releasedWhenClosed = NO;
      host.view = [[NSTextView alloc] initWithFrame:frame];
      host.view.textColor = NSColor.whiteColor;
      host.view.backgroundColor = NSColor.blackColor;
      host.view.selectedTextAttributes = @{NSBackgroundColorAttributeName:NSColor.blueColor};
      host.syntaxColors = @[NSColor.whiteColor, NSColor.greenColor];
      [host.window.contentView addSubview:host.view];
      [host.window makeFirstResponder:host.view];
      [host.window orderBack:nil];
      cf_gui_mini_open ("Find file: ~/文档/", "输入");
      NSTextView *input = (NSTextView *)mini.field.currentEditor;
      CHECK (input && input.isFieldEditor && input == host.window.firstResponder);
      CHECK ([input.string isEqualToString:@"输入"]);
      CHECK ([mini.field.identifier isEqualToString:@"ChezMinibuffer"]);
      CHECK ([mini.field.accessibilityLabel isEqualToString:@"Find file: ~/文档/"]);
      cf_gui_mini_row ("first.cpp");
      cf_gui_mini_row ("中文😀/second.scm");
      cf_gui_mini_row ("very-long-filename-with-an-ellipsis-in-the-center-and-an-extension.org");
      mini.count.stringValue = @"3";
      mini.selected = 1;
      [mini updateLayout];
      CHECK (refresh (nil) && mini.direct);
      CHECK ([mini.metalMetrics[@"outlineGlyphs"] integerValue] > 15);
      CHECK ([mini.metalMetrics[@"bitmapGlyphs"] integerValue] >= 1);
      CHECK (highlighted (1) && !highlighted (0));
      CHECK (ink (mini.prompt) > 40 && ink (mini.count) > 4);
      CHECK (ink (mini.rows[0]) > 40 && ink (mini.rows[1]) > 40 && ink (mini.rows[2]) > 40);
      CHECK (!ink (mini.field));
      CHECK ([mini.rows[1].title isEqualToString:@"中文😀/second.scm"]);
      NSPoint p = NSMakePoint (NSMidX (mini.rows[1].frame), NSMidY (mini.rows[1].frame));
      CHECK ([mini hitTest:[mini convertPoint:p toView:mini.superview]] == mini.rows[1]);
      NSData *old = mini.metalReadback;
      [input setMarkedText:@"拼音" selectedRange:NSMakeRange (2,0)
          replacementRange:NSMakeRange (NSNotFound,0)];
      CHECK (input.hasMarkedText);
      mini.selected = 2;
      [mini updateLayout];
      CHECK (refresh (old) && highlighted (2) && !highlighted (1));
      CHECK (mini.field.currentEditor == input && input.hasMarkedText);
      CHECK (![mini control:mini.field textView:input doCommandBySelector:@selector(insertNewline:)]);
      [input unmarkText];
      CHECK (!input.hasMarkedText && [input.string containsString:@"拼音"]);
      [mini.rows[2] performClick:nil];
      CHECK (mini.action == 102);
      mini.action = 0;

      old = mini.metalReadback;
      for (int i = 3; i < 30; ++i) cf_gui_mini_row ("more");
      mini.selected = 29;
      [mini updateLayout];
      CHECK (refresh (old) && highlighted (29));
      CHECK (mini.rows[0].hidden && !mini.rows[29].hidden);
      old = mini.metalReadback;
      mini.used = 0;
      CHECK (cf_gui_mini_read (-1, -1) >= 0 && !mini.action);
      CHECK ([mini.count.stringValue isEqualToString:@"…"]);
      CHECK (refresh (old) && mini.rows[29].hidden);
      CHECK (![mini.metalMetrics[@"bitmapGlyphs"] integerValue]);
      CHECK (mini.field.currentEditor == input);
      CFMetalTextView.rendererMode = 0;
      [mini updateLayout];
      CHECK (refresh (mini.metalReadback));
      CHECK (mini.field.currentEditor == input);
      CFMetalTextView.rendererMode = 1;
      cf_gui_mini_row ("restored");
      mini.selected = 0;
      [mini updateLayout];
      CHECK (refresh (nil) && highlighted (0) && !mini.rows[0].hidden);
      CHECK (mini.field.currentEditor == input && [input.string containsString:@"拼音"]);
      cf_gui_mini_close ();
      CHECK (!mini && host.window.firstResponder == host.view);
      [host.window close];
      puts ("Metal minibuffer labels, candidates, scroll, selection, accessibility and native composition passed");
    }
  return 0;
}
