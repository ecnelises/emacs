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
static BOOL quitPending;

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

// Consume keys like an IME without switching the user's input source.
static BOOL
cancel_query (NSTextView *input, NSString *commit)
{
  cf_gui_mini_set ("a中文😀b");
  input.selectedRange = NSMakeRange (1, 4);
  id monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
    if (event.window != host.window) return event;
    if (event.keyCode == 53)
      [input insertText:commit replacementRange:input.markedRange];
    else
      [input setMarkedText:event.characters selectedRange:NSMakeRange (event.characters.length, 0)
          replacementRange:input.hasMarkedText ? input.markedRange : input.selectedRange];
    return nil;
  }];
  for (NSString *s in @[@"n", @"ni", @"\033"])
    [mini handleEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:host.window.windowNumber context:nil
        characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:[s isEqual:@"\033"] ? 53 : 45]];
  [NSEvent removeMonitor:monitor];
  if (mini.action || input.hasMarkedText || mini.field.currentEditor != input) return NO;
  if (commit.length) return [input.string isEqual:@"a你b"];
  return [input.string isEqual:@"a中文😀b"] && NSEqualRanges (input.selectedRange, NSMakeRange (1, 4));
}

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
  // The preceding slash occupies the two-point field inset. The native
  // editor's glyphs themselves must not also be drawn into the Metal layer.
  if (view == mini.field) rect = NSInsetRect (rect, 2, 0);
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

// Check the real field editor's glyph origin against the shaped directory,
// not just whether the prompt and field controls have equal frame heights.
static NSPoint
glyphOrigin (NSTextView *input, NSUInteger index)
{
  NSLayoutManager *layout = input.layoutManager;
  [layout ensureLayoutForTextContainer:input.textContainer];
  NSUInteger i = [layout glyphIndexForCharacterAtIndex:index];
  NSRect line = [layout lineFragmentRectForGlyphAtIndex:i effectiveRange:NULL];
  NSPoint glyph = [layout locationForGlyphAtIndex:i];
  glyph.x += NSMinX (line) + input.textContainerOrigin.x;
  glyph.y += NSMinY (line) + input.textContainerOrigin.y;
  return [mini convertPoint:glyph fromView:input];
}

static BOOL
aligned (NSTextView *input)
{
  CGFloat scale = host.window.backingScaleFactor;
  NSPoint glyph = glyphOrigin (input, 0);
  NSRect prompt = mini.prompt.frame;
  CTLineRef text = mini_line (mini.prompt.stringValue, mini.prompt.font, NSWidth (prompt) - 4);
  if (!text) return NO;
  CGFloat end = NSMinX (prompt) + 2 + CTLineGetTypographicBounds (text, NULL, NULL, NULL);
  CFRelease (text);
  CGFloat baseline = NSMinY (prompt) + mini.prompt.lastBaselineOffsetFromBottom;
  BOOL same = fabs (end - glyph.x) * scale <= 1 && fabs (baseline - glyph.y) * scale <= 1;
  if (!same) NSLog (@"File prompt (%g, %g), input (%g, %g)", end, baseline, glyph.x, glyph.y);
  return same;
}

// Deleting a component changes the directory from a colored label into
// editable text. The whole common path must stay put across this change.
static BOOL
samePath (NSTextView *input, NSString *directory)
{
  NSString *prefix = @"Find file: ";
  cf_gui_mini_title ([prefix stringByAppendingString:directory].UTF8String);
  cf_gui_mini_set ("");
  [mini updateLayout];
  NSRect prompt = mini.prompt.frame;
  CGFloat baseline = NSMinY (prompt) + mini.prompt.lastBaselineOffsetFromBottom;
  CTLineRef line = mini_line (mini.prompt.stringValue, mini.prompt.font, NSWidth (prompt) - 4);
  if (!line) return NO;
  cf_gui_mini_title (prefix.UTF8String);
  cf_gui_mini_set (directory.UTF8String);
  [mini updateLayout];
  CGFloat scale = host.window.backingScaleFactor;
  BOOL same = YES;
  for (NSUInteger i = 0; i < directory.length; ++i)
    {
      NSPoint glyph = glyphOrigin (input, i);
      CGFloat x = NSMinX (prompt) + 2 + CTLineGetOffsetForStringIndex (line, prefix.length + i, NULL);
      if (fabs (x - glyph.x) * scale > 1 || fabs (baseline - glyph.y) * scale > 1)
        {
          NSLog (@"Path %@ at %lu: (%g, %g) moved to (%g, %g)", directory, (unsigned long)i,
                 x, baseline, glyph.x, glyph.y);
          same = NO;
        }
    }
  CFRelease (line);
  return same;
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
      cf_gui_mini_open ("Find file: ~/文档/", "", 0);
      cf_gui_mini_path ();
      NSTextView *input = (NSTextView *)mini.field.currentEditor;
      CHECK (input && input.isFieldEditor && input == host.window.firstResponder);
      CHECK (cancel_query (input, @"") && cancel_query (input, @"你"));
      [mini updateLayout];
      NSRect original = mini.prompt.frame;
      CHECK ([mini.prompt.font isEqual:mini.field.font]);
      for (NSString *word in @[@"d", @"draft.org", @"文档/test", @"输入"])
        {
          cf_gui_mini_set (word.UTF8String);
          [mini updateLayout];
          CHECK (NSEqualRects (original, mini.prompt.frame) && aligned (input));
        }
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
      CHECK (aligned (input));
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
      NSFont *foreign = [NSFont systemFontOfSize:23];
      [input insertText:@"abc" replacementRange:NSMakeRange (input.string.length, 0)];
      NSRange english = [input.string rangeOfString:@"abc"];
      CHECK (english.length == 3);
      [input.textStorage addAttribute:NSFontAttributeName value:foreign range:english];
      input.typingAttributes = @{ NSFontAttributeName:foreign };
      NSRange selection = input.selectedRange;
      [mini updateLayout];
      CHECK ([mini.field.font isEqual:input.typingAttributes[NSFontAttributeName]]);
      CHECK ([mini.field.font isEqual:[input.textStorage attribute:NSFontAttributeName
                 atIndex:english.location effectiveRange:NULL]]);
      CHECK (NSEqualRanges (selection, input.selectedRange) && aligned (input));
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
      CHECK (samePath (input, @"~/work/daily/") && samePath (input, @"~/文档/计划/"));
      cf_gui_mini_title ("Find file: ~/Projects/文字/VeryLongDirectoryName/EvenLongerDirectoryName/");
      cf_gui_mini_set ("notes.org");
      [mini updateLayout];
      CHECK (refresh (mini.metalReadback) && aligned (input));
      cf_gui_mini_title ("Find file: ");
      cf_gui_mini_set ("~/notes.org");
      [mini updateLayout];
      CHECK (refresh (mini.metalReadback) && aligned (input));
      CFMetalTextView.rendererMode = 0;
      [mini updateLayout];
      CHECK (refresh (mini.metalReadback) && aligned (input));
      CHECK (samePath (input, @"~/文档/计划/"));
      quitPending = YES;
      CHECK (cf_gui_mini_read (0, -1) < 0 && quitPending);
      quitPending = NO;
      cf_gui_mini_close ();
      CHECK (!mini && host.window.firstResponder == host.view);
      // Use a private pasteboard so this test never changes the system
      // clipboard. Flattening LF to spaces would extend the comment.
      cf_gui_mini_open ("Eval Scheme: ", "", 1);
      input = (NSTextView *)mini.field.currentEditor;
      CHECK (input && !mini.field.usesSingleLineMode);
      CGFloat initialHeight = NSHeight (mini.frame);
      NSString *forms = @"(define n 19) ; 中文\n(+ n\n   23)\n";
      NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
      [board clearContents];
      [board setString:forms forType:NSPasteboardTypeString];
      CHECK ([input readSelectionFromPasteboard:board type:NSPasteboardTypeString]);
      [board releaseGlobally];
      [mini updateLayout];
      CHECK ([input.string isEqual:forms] && NSHeight (mini.frame) > initialHeight);
      CHECK (mini.action == 0 && host.window.firstResponder == input);
      [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
          modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
          windowNumber:host.window.windowNumber context:nil characters:@"\r"
          charactersIgnoringModifiers:@"\r" isARepeat:NO keyCode:36] atStart:YES];
      NSData *expected = [forms dataUsingEncoding:NSUTF8StringEncoding];
      CHECK (cf_gui_mini_read (0, -1) == expected.length && cf_gui_mini_action () == 1);
      CHECK ([host.payload isEqual:expected]);
      cf_gui_mini_close ();
      CHECK (host.window.firstResponder == host.view);
      // With Metal enabled, the capture menu must be visible on the
      // first read, even if a template shortcut is already queued.
      CFMetalTextView.rendererMode = 1;
      cf_gui_mini_open ("Org capture", "", 0);
      CHECK (mini.field.usesSingleLineMode);
      cf_gui_mini_keys (6);
      cf_gui_mini_row ("[t] Task");
      cf_gui_mini_row ("[n] 笔记");
      // Simulate the previous prompt reclaiming the shared field editor.
      CHECK ([host.window makeFirstResponder:host.view] && !mini.field.currentEditor);
      [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
          modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
          windowNumber:host.window.windowNumber context:nil characters:@"t"
          charactersIgnoringModifiers:@"t" isARepeat:NO keyCode:17] atStart:YES];
      CHECK (cf_gui_mini_read (2, 0) == 1 && cf_gui_mini_action () == 9);
      CHECK ([host.payload isEqualToData:[@"t" dataUsingEncoding:NSUTF8StringEncoding]]);
      CHECK (!mini.direct && !mini.metalMetrics && !mini.rows[0].hidden && !mini.rows[1].hidden);
      CHECK (NSContainsRect (mini.visibleRect, mini.rows[1].frame));
      CHECK (NSMinY (mini.prompt.frame) > NSMaxY (mini.rows[0].frame));
      CHECK (NSMinY (mini.rows[0].frame) >= NSMaxY (mini.rows[1].frame));
      CHECK (!mini.field.stringValue.length && ![(NSTextView *)mini.field.currentEditor hasMarkedText]);
      cf_gui_mini_close ();
      CHECK (host.window.firstResponder == host.view);
      [host.window close];
      puts ("Metal minibuffer labels, candidates, scroll, selection, accessibility and native composition passed");
    }
  return 0;
}
