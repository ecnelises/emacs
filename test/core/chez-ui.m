// SPDX-License-Identifier: GPL-3.0-or-later
// Inspect pixels produced by the default editor, never a reference bitmap.
#import <Cocoa/Cocoa.h>
#import <IOKit/hidsystem/IOLLEvent.h>
#include <string.h>

static void
textKey (NSWindow *w, NSString *text, NSString *s, int code, NSEventModifierFlags flags)
{
  [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
      modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
      context:nil characters:text charactersIgnoringModifiers:s isARepeat:NO keyCode:code] atStart:NO];
}

static void
key (NSWindow *w, NSString *s, int code, NSEventModifierFlags flags)
{
  textKey (w, s, s, code, flags);
}

static id
find (NSView *parent, NSString *name)
{
  if ([parent.identifier isEqual:name]) return parent;
  for (NSView *v in parent.subviews)
    {
      id result = find (v, name);
      if (result) return result;
    }
  return nil;
}

static id
attribute (NSTextView *v, NSString *token, NSString *key)
{
  NSRange range = [v.string rangeOfString:token];
  if (!range.length) return nil;
  return [v.layoutManager temporaryAttribute:key atCharacterIndex:range.location effectiveRange:NULL];
}

static int
visibleComparisonSides (NSView *parent, NSString *token)
{
  int count = 0;
  if ([parent isKindOfClass:NSTextView.class])
    {
      NSTextView *v = (NSTextView *)parent;
      NSRange r = [v.string rangeOfString:token];
      if (r.length && [v.string containsString:@"Line 1600 in a long document."])
        {
          NSUInteger g = [v.layoutManager glyphIndexForCharacterAtIndex:r.location];
          NSRect rect = [v.layoutManager lineFragmentRectForGlyphAtIndex:g effectiveRange:NULL];
          rect.origin.y += v.textContainerOrigin.y;
          if (NSIntersectsRect (rect, v.visibleRect) && NSLocationInRange (r.location, v.selectedRange))
            ++count;
        }
    }
  for (NSView *v in parent.subviews) count += visibleComparisonSides (v, token);
  return count;
}

static BOOL
draftView (NSView *v)
{
  return [v respondsToSelector:NSSelectorFromString (@"captureDraft")] && [[v valueForKey:@"captureDraft"] boolValue];
}

static BOOL
ready (NSView *v)
{
  NSDictionary *stats = [v valueForKey:@"metalMetrics"];
  return [stats[@"direct"] boolValue] && [stats[@"readbacks"] integerValue] > 0
    && ![stats[@"failed"] boolValue];
}

static int
matchingPanes (NSView *parent, NSString *source)
{
  if (parent.isHidden) return 0;
  int count = [parent isKindOfClass:NSTextView.class] && [[(NSTextView *)parent string] isEqual:source];
  for (NSView *v in parent.subviews) count += matchingPanes (v, source);
  return count;
}

static NSFontTraitMask
traits (NSTextView *v, NSString *token)
{
  NSUInteger at = [v.string rangeOfString:token].location;
  NSFont *font = [v.textStorage attribute:NSFontAttributeName atIndex:at effectiveRange:NULL];
  return [NSFontManager.sharedFontManager traitsOfFont:font];
}

static NSRect
lineAt (NSTextView *v, NSString *token, BOOL hidden)
{
  NSLayoutManager *layout = v.layoutManager;
  NSUInteger at = [v.string rangeOfString:token].location;
  NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:at];
  if (hidden != !!([layout propertyForGlyphAtIndex:glyph] & NSGlyphPropertyNull))
    { NSLog (@"Unexpected visibility of %@", token); exit (3); }
  return [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
}

// Org 9.8.13 keeps one separator line for two or more empty lines.
static BOOL
oneSeparator (NSTextView *v, NSRect prev, NSRect peer)
{
  NSUInteger before = [v.string rangeOfString:@"* Peer heading"].location - 1;
  NSUInteger g = [v.layoutManager glyphIndexForCharacterAtIndex:before];
  NSRect space = [v.layoutManager lineFragmentRectForGlyphAtIndex:g effectiveRange:NULL];
  return !(NSGlyphPropertyNull & [v.layoutManager propertyForGlyphAtIndex:g])
         && NSHeight (space) > 0 && NSMinY (space) == NSMaxY (prev) && NSMaxY (space) == NSMinY (peer);
}

static NSPoint
glyphPosition (NSTextView *v, NSUInteger index)
{
  NSLayoutManager *layout = v.layoutManager;
  NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:index];
  NSRect fragment = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
  return NSMakePoint (NSMinX (fragment) + [layout locationForGlyphAtIndex:glyph].x,
                      NSMinY (fragment));
}

@interface NSTextView (FixtureHitTesting)
- (NSUInteger)glyphAtEvent:(NSEvent *)event;
@end

// Feed a point just inside the first visible character through both
// native insertion and the editor's mouse action hit test.
static BOOL
hitsCharacter (NSTextView *v, NSUInteger index)
{
  NSPoint p = glyphPosition (v, index);
  p.x += v.textContainerOrigin.x + 1;
  p.y += v.textContainerOrigin.y + 10;
  NSEvent *event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
      location:[v convertPoint:p toView:nil] modifierFlags:0 timestamp:0
      windowNumber:v.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
  return [v characterIndexForInsertionAtPoint:p] == index && [v glyphAtEvent:event] == index;
}

@interface NSWindow (FixtureSnapshot)
- (void)cacheView:(NSView *)view toBitmapImageRep:(NSBitmapImageRep *)rep;
@end

// Replay the entire scroll view before cropping to the document viewport.
// Drawing just the text view cannot catch a sibling ruler covering it.
static NSData *
pixels (NSView *v, NSInteger *width, NSInteger *height, BOOL composite)
{
  if (!composite)
    {
      NSDictionary *stats = [v valueForKey:@"metalMetrics"];
      *width = [stats[@"width"] integerValue];
      *height = [stats[@"height"] integerValue];
      return [v valueForKey:@"metalReadback"];
    }
  NSScrollView *scroll = v.enclosingScrollView;
  NSRect bounds = scroll.bounds;
  NSRect rect = [scroll convertRect:NSIntersectionRect (v.bounds, v.visibleRect) fromView:v];
  NSBitmapImageRep *rep = [scroll bitmapImageRepForCachingDisplayInRect:bounds];
  if (!rep) { *width = *height = 0; return nil; }
  [scroll.window cacheView:scroll toBitmapImageRep:rep];
  CGFloat scale = v.window.backingScaleFactor;
  NSInteger w = *width = lround (NSWidth (rect) * scale);
  NSInteger h = *height = lround (NSHeight (rect) * scale);
  if (w <= 0 || h <= 0) return nil;
  CGFloat left = NSMinX (rect) - NSMinX (bounds);
  CGFloat bottom = scroll.isFlipped ? NSMaxY (bounds) - NSMaxY (rect) : NSMinY (rect) - NSMinY (bounds);
  NSMutableData *data = [NSMutableData dataWithLength:4 * w * h];
  CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate (data.mutableBytes, w, h, 8, 4 * w,
      space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
  CGColorSpaceRelease (space);
  if (!ctx) return nil;
  CGContextDrawImage (ctx, CGRectMake (-round (left * scale), -round (bottom * scale),
                                      rep.pixelsWide, rep.pixelsHigh), rep.CGImage);
  CGContextRelease (ctx);
  return data;
}

// Sample the exact glyph bounds, so all-one-color draws cannot pass
// simply because the attributed string contains the right attributes.
static BOOL
hasInkInFrame (NSTextView *v, NSString *token, NSColor *color, BOOL composite)
{
  NSRange text = [v.string rangeOfString:token];
  if (!text.length) return NO;
  NSRange glyphs = [v.layoutManager glyphRangeForCharacterRange:text actualCharacterRange:NULL];
  NSRect bounds = [v.layoutManager boundingRectForGlyphRange:glyphs inTextContainer:v.textContainer];
  NSRect viewport = NSIntersectionRect (v.bounds, v.visibleRect);
  NSPoint origin = v.textContainerOrigin;
  bounds = NSOffsetRect (bounds, origin.x - viewport.origin.x, origin.y - viewport.origin.y);
  CGFloat scale = v.window.backingScaleFactor;
  NSInteger width, height;
  NSData *bytes = pixels (v, &width, &height, composite);
  if (!width || !height || bytes.length != 4 * width * height) return NO;
  NSColor *c = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  int r = lround (c.redComponent * 255), g = lround (c.greenComponent * 255), b = lround (c.blueComponent * 255);
  int count = 0;
  for (NSInteger y = MAX (0, floor (NSMinY (bounds)*scale)); y < MIN (height, ceil (NSMaxY (bounds)*scale)); y++)
    for (NSInteger x = MAX (0, floor (NSMinX (bounds)*scale)); x < MIN (width, ceil (NSMaxX (bounds)*scale)); x++)
      {
        const unsigned char *px = (const unsigned char *)bytes.bytes + 4 * (y * width + x);
        if (abs (px[0] - b) < 28 && abs (px[1] - g) < 28 && abs (px[2] - r) < 28 && ++count >= 3)
          return YES;
      }
  NSLog (@"Missing ink for %@ %@", token, NSStringFromRect (bounds));
  return NO;
}

static BOOL
hasInk (NSTextView *v, NSString *token, NSColor *color)
{
  if (!draftView (v)) return hasInkInFrame (v, token, color, NO);
  return hasInkInFrame (v, token, color, YES)
    && (![v valueForKey:@"metalMetrics"] || hasInkInFrame (v, token, color, NO));
}

// Check the middle of the Solarized Light bar in the actual BGRA frame.
static BOOL
hasCaretInFrame (NSTextView *v, NSRect caret, BOOL composite)
{
  NSRect viewport = NSIntersectionRect (v.bounds, v.visibleRect);
  CGFloat scale = v.window.backingScaleFactor;
  NSInteger width, height;
  NSData *bytes = pixels (v, &width, &height, composite);
  NSInteger x = floor ((NSMidX (caret) - NSMinX (viewport)) * scale);
  NSInteger y = floor ((NSMidY (caret) - NSMinY (viewport)) * scale);
  if (bytes.length != 4 * width * height || x < 0 || x >= width || y < 5 || y + 5 >= height) return NO;
  for (NSInteger row = y - 5; row <= y + 5; row++)
    {
      const unsigned char *px = (const unsigned char *)bytes.bytes + 4 * (row * width + x);
      if (abs (px[0] - 0x75) > 3 || abs (px[1] - 0x6e) > 3 || abs (px[2] - 0x58) > 3) return NO;
    }
  return YES;
}

static BOOL
hasCaptureCaret (NSTextView *v, NSRect caret)
{
  return hasCaretInFrame (v, caret, YES)
    && (![v valueForKey:@"metalMetrics"] || hasCaretInFrame (v, caret, NO));
}

// A four-digit number reaches the left half of the gutter. A single
// digit does not. Sample the actual frame, not cumulative glyph counts.
static BOOL
longLabel (NSRulerView *ruler, NSTextView *v, NSRect line)
{
  NSPoint p = [ruler convertPoint:NSMakePoint (0, NSMinY (line) + v.textContainerOrigin.y) fromView:v];
  NSDictionary *stats = [ruler valueForKey:@"metalMetrics"];
  NSInteger width = [stats[@"width"] integerValue], height = [stats[@"height"] integerValue];
  NSData *bytes = [ruler valueForKey:@"metalReadback"];
  if (!width || !height || bytes.length != 4 * width * height) return NO;
  CGFloat scale = v.window.backingScaleFactor;
  NSInteger top = MAX (0, floor (p.y * scale));
  NSInteger end = MIN (height, ceil ((p.y + NSHeight (line)) * scale));
  const unsigned char *pixels = bytes.bytes;
  for (NSInteger y = top; y < end; ++y)
    for (NSInteger x = 0; x < width / 2; ++x)
      if (abs (pixels[4 * (y * width + x)] - pixels[0]) > 20) return YES;
  return NO;
}

// Optional images contain only this test fixture.
static void
capture (NSView *v, NSString *name)
{
  if (!getenv ("CHEZ_TEST_SNAPSHOT_DIR")) return;
  NSString *dir = [NSString stringWithUTF8String:getenv ("CHEZ_TEST_SNAPSHOT_DIR")];
  NSInteger width, height;
  // The layout image already covers the whole AppKit hierarchy.
  // Save actual drawable bytes for the separate Metal detail images.
  NSData *bytes = pixels (v, &width, &height, draftView (v) && !ready (v));
  if (bytes.length != 4 * width * height || !width) exit (9);
  CGDataProviderRef data = CGDataProviderCreateWithCFData ((__bridge CFDataRef)bytes);
  CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
  CGImageRef image = CGImageCreate (width, height, 8, 32, width*4, space,
     kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little, data, NULL, false, kCGRenderingIntentDefault);
  // The native field editor is a sibling of the Metal surface. Include
  // its actual pixels at its window position, without capturing the desktop.
  NSTextField *field = find (v, @"ChezMinibuffer");
  NSTextView *editor = (NSTextView *)field.currentEditor;
  if (editor.string.length)
    {
      NSRect bounds = editor.visibleRect;
      NSBitmapImageRep *input = [editor bitmapImageRepForCachingDisplayInRect:bounds];
      [editor cacheDisplayInRect:bounds toBitmapImageRep:input];
      NSRect rect = [v convertRect:bounds fromView:editor];
      if (v.isFlipped) rect.origin.y = NSHeight (v.bounds) - NSMaxY (rect);
      CGContextRef context = CGBitmapContextCreate (NULL, width, height, 8, 0, space,
          kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
      CGContextDrawImage (context, CGRectMake (0, 0, width, height), image);
      CGContextScaleCTM (context, v.window.backingScaleFactor, v.window.backingScaleFactor);
      CGContextDrawImage (context, rect, input.CGImage);
      CGImageRelease (image);
      image = CGBitmapContextCreateImage (context);
      CGContextRelease (context);
    }
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
  NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  if (![png writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingWithoutOverwriting error:nil])
    exit (10);
  CGImageRelease (image);
  CGColorSpaceRelease (space);
  CGDataProviderRelease (data);
}

#define REQUIRE(expr) do { if (!(expr)) { NSLog (@"UI test step %d failed at line %d: %@", step, __LINE__, @#expr); exit (3); } } while (0)
static void
lspKey (NSWindow *w, NSString *ch, int code)
{
  key (w, @"c", 8, NSEventModifierFlagControl);
  key (w, @"l", 37, 0);
  key (w, ch, code, [ch isEqualToString:ch.lowercaseString] ? 0 : NSEventModifierFlagShift);
}

static void
checkEditingUI (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    const NSEventModifierFlags ctrl = NSEventModifierFlagControl;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    if (++attempts > 80) { NSLog (@"Editing UI timeout at %d: %@", step, bar.string); exit (2); }
    if (!w || ![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    if ((step >= 5 && step <= 7) || (step >= 14 && step <= 17))
      {
        NSView *mini = find (w.contentView, @"ChezMinibufferView");
        if (!mini || !v.isFieldEditor) return;
        // A key menu is drawn by AppKit, with native button rows.
        if (step == 7 || step == 15)
          {
            if (![[mini valueForKey:@"keyMenu"] boolValue]) return;
            NSString *title = step == 7 ? @"Line actions" : @"Completion actions";
            REQUIRE ([[[mini valueForKey:@"prompt"] stringValue] containsString:title]);
          }
        else if (!ready (mini)) return;
        else if (step == 16
                 && ![[[mini valueForKey:@"prompt"] stringValue] containsString:@"Completion preview"])
          return;
      }
    else if (v.isFieldEditor || !ready (v)) return;
    switch (step)
      {
      case 0:
        if (![v.string isEqualToString:@"😀 squareLocal sq"]) return;
        v.selectedRange = NSMakeRange (v.string.length, 0);
        lspKey (w, @"\t", 48);
        break;
      case 1:
        if (![v.string isEqualToString:@"😀 squareLocal squareLocal"]) return;
        REQUIRE (v.selectedRange.location == v.string.length);
        key (w, @"x", 7, ctrl);
        key (w, @"u", 32, 0);
        break;
      case 2:
        if (![v.string isEqualToString:@"😀 squareLocal sq"]) return;
        REQUIRE (v.selectedRange.location == v.string.length);
        key (w, @"a", 0, 0);
        key (w, @"x", 7, ctrl);
        key (w, @"z", 6, 0);
        break;
      case 3:
        if (![v.string hasSuffix:@"sqaa"]) return;
        key (w, @"z", 6, 0);
        key (w, @"b", 11, 0);
        key (w, @"z", 6, 0);
        break;
      case 4:
        if (![v.string hasSuffix:@"sqaaabz"]) return;
        key (w, @"F", 3, NSEventModifierFlagCommand | NSEventModifierFlagShift);
        break;
      case 5:
        [v insertText:@"😀 square" replacementRange:v.selectedRange];
        break;
      case 6:
        if (![v.string isEqualToString:@"😀 square"]) return;
        key (w, @"j", 38, ctrl);
        break;
      case 7:
        if (v.string.length) return;
        key (w, @"e", 14, 0);
        break;
      case 8:
        if (![v.string hasPrefix:@"input.c:1: "]) return;
        REQUIRE ([v.string hasSuffix:@"😀 squareLocal sqaaabz"]);
        key (w, @"q", 12, 0);
        break;
      case 9:
        if (![v.string isEqualToString:@"😀 squareLocal sqaaabz"]) return;
        REQUIRE (v.selectedRange.location == v.string.length);
        NSLog (@"Consult filter and Occur export preserved text and UTF-16 caret");
        key (w, @"x", 7, ctrl);
        key (w, @"s", 1, ctrl);
        break;
      case 10:
        if (![bar.string containsString:@"Saved"]) return;
        REQUIRE (!w.documentEdited && v.selectedRange.location == v.string.length);
        NSLog (@"Completion, UTF-16 caret, undo, repeated typing and literal z passed");
        // One AppKit dispatch can select and immediately start composing.
        // The original range must survive all preedit replacements.
        v.selectedRange = NSMakeRange (0, 2);
        [v setMarkedText:@"zhong" selectedRange:NSMakeRange (5, 0)
        replacementRange:v.selectedRange];
        [v setMarkedText:@"中文" selectedRange:NSMakeRange (2, 0)
        replacementRange:NSMakeRange (NSNotFound, 0)];
        REQUIRE (v.hasMarkedText);
        [v insertText:@"中文" replacementRange:NSMakeRange (NSNotFound, 0)];
        break;
      case 11:
        if (![v.string isEqualToString:@"中文 squareLocal sqaaabz"]) return;
        REQUIRE (!v.hasMarkedText && w.documentEdited);
        key (w, @"x", 7, ctrl);
        key (w, @"u", 32, 0);
        break;
      case 12:
        if (![v.string isEqualToString:@"😀 squareLocal sqaaabz"]) return;
        REQUIRE (!w.documentEdited && NSEqualRanges (v.selectedRange, NSMakeRange (0, 2)));
        NSLog (@"Same-event marked text replacement restored the original emoji selection");
        v.selectedRange = NSMakeRange (v.string.length, 0);
        [v insertText:@" 中文标识 中" replacementRange:v.selectedRange];
        break;
      case 13:
        if (![v.string hasSuffix:@" 中文标识 中"]) return;
        key (w, @"u", 32, ctrl);
        lspKey (w, @"\t", 48);
        break;
      case 14:
        [v setMarkedText:@"zhongwen" selectedRange:NSMakeRange (8, 0) replacementRange:v.selectedRange];
        REQUIRE (v.hasMarkedText);
        [v insertText:@"中文" replacementRange:NSMakeRange (NSNotFound, 0)];
        key (w, @"j", 38, ctrl);
        break;
      case 15:
        key (w, @"p", 35, 0);
        break;
      case 16:
        key (w, @"\r", 36, 0);
        break;
      case 17:
        if (![v.string isEqualToString:@"中文"]) return;
        REQUIRE (!v.hasMarkedText);
        key (w, @"\r", 36, 0);
        break;
      case 18:
        if (![v.string hasSuffix:@" 中文标识 中文标识"]) return;
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (v.string.length, 0)));
        key (w, @"x", 7, ctrl);
        key (w, @"u", 32, 0);
        break;
      case 19:
        if (![v.string hasSuffix:@" 中文标识 中"]) return;
        key (w, @"x", 7, ctrl);
        key (w, @"u", 32, 0);
        break;
      case 20:
        if (![v.string isEqualToString:@"😀 squareLocal sqaaabz"]) return;
        REQUIRE (!w.documentEdited);
        NSLog (@"Chinese completion filter, preview, restored query and grouped undo passed");
        [v insertText:@" @du尾" replacementRange:NSMakeRange (v.string.length, 0)];
        break;
      case 21:
        if (![v.string hasSuffix:@" @du尾"]) return;
        v.selectedRange = NSMakeRange (v.string.length - 1, 0);
        lspKey (w, @"\t", 48);
        break;
      case 22:
        if (![v.string hasSuffix:@" @日期😀"]) return;
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (v.string.length, 0)));
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 23:
        if (![v.string hasSuffix:@" @du尾"]) return;
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (v.string.length - 1, 0)));
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      default:
        if (![v.string isEqualToString:@"😀 squareLocal sqaaabz"]) return;
        REQUIRE (!w.documentEdited);
        NSLog (@"Package completion replaced both sides of point and restored the UTF-16 caret on undo");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}

static void
checkSequenceUI (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    const NSEventModifierFlags ctrl = NSEventModifierFlagControl;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (++attempts > 90) { NSLog (@"Rebase editing timeout at %d", step); exit (2); }
    if (![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    if (v.isFieldEditor || !ready (v)) return;
    NSString *plan = @"pick abcd123 中文😀\npick bcde123 Second\n";
    NSString *fixed = @"pick abcd123 中文😀\nfixup bcde123 Second\n";
    switch (step)
      {
      case 0:
        if (![v.string isEqualToString:plan]) return;
        REQUIRE (v.editable);
        REQUIRE (![attribute (v, @"pick", NSForegroundColorAttributeName)
                   isEqual:attribute (v, @"abcd123", NSForegroundColorAttributeName)]);
        key (w, @"n", 45, ctrl);
        key (w, @"f", 3, 0);
        break;
      case 1:
        if (![v.string isEqualToString:fixed]) return;
        REQUIRE (w.documentEdited);
        key (w, @"x", 7, ctrl);
        key (w, @"u", 32, 0);
        break;
      case 2:
        if (![v.string isEqualToString:plan]) return;
        REQUIRE (!w.documentEdited);
        // Input-method commits use the text API even for a bound letter.
        [v setMarkedText:@"fi" selectedRange:NSMakeRange (2, 0) replacementRange:v.selectedRange];
        [v insertText:@"f" replacementRange:NSMakeRange (NSNotFound, 0)];
        break;
      case 3:
        if (![v.string containsString:@"\nfpick "]) return;
        REQUIRE (!v.hasMarkedText);
        key (w, @"x", 7, ctrl);
        key (w, @"u", 32, 0);
        break;
      case 4:
        if (![v.string isEqualToString:plan]) return;
        key (w, @"f", 3, 0);
        key (w, @"c", 8, ctrl);
        key (w, @"c", 8, ctrl);
        break;
      default:
        if (![v.string isEqualToString:fixed] || w.documentEdited) return;
        NSLog (@"Editable rebase plan, printable command, marked input, undo and checked save passed");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}

static void
toggleSyntax (NSWindow *w)
{
  key (w, @"c", 8, NSEventModifierFlagControl);
  key (w, @";", 41, 0);
  key (w, @"s", 1, 0);
}

// Include every gap and offscreen run. AppKit is free to split or
// coalesce equal attributes after a replacement.
static NSAttributedString *
sourceInk (NSTextView *v)
{
  NSMutableAttributedString *copy = [[NSMutableAttributedString alloc] initWithString:v.string];
  for (NSUInteger i = 0; i < copy.length; )
    {
      NSRange run;
      NSColor *ink = [v.layoutManager temporaryAttribute:NSForegroundColorAttributeName
                                       atCharacterIndex:i effectiveRange:&run];
      if (NSMaxRange (run) <= i || NSMaxRange (run) > copy.length) exit (3);
      if (ink) [copy addAttribute:NSForegroundColorAttributeName value:ink range:run];
      i = NSMaxRange (run);
    }
  return copy;
}

static void
checkSourceColors (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static NSAttributedString *original, *commented, *withEnd;
    static NSColor *keyword, *comment;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (++attempts > 100) { NSLog (@"Source color timeout at %d", step); exit (2); }
    if (![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    BOOL metal = !getenv ("EMACS_COCOA_METAL");
    if (v.isFieldEditor || (metal && !ready (v))) return;
    if (!metal) REQUIRE (![v valueForKey:@"metalMetrics"]);
    if (!step)
      {
        if (![v.string hasPrefix:@"int sample"]) return;
        original = sourceInk (v);
        keyword = attribute (v, @"int sample", NSForegroundColorAttributeName);
        comment = attribute (v, @"// finish", NSForegroundColorAttributeName);
        REQUIRE (keyword && comment && ![keyword isEqual:comment]);
        [v insertText:@"x" replacementRange:NSMakeRange (0, 0)];
      }
    else if (step == 1)
      {
        // TextKit inserts synchronously. Wait until Scheme has
        // acknowledged the edit before checking the shifted styles.
        if (!w.documentEdited || ![v.string hasPrefix:@"xint sample"]) return;
        REQUIRE (!attribute (v, @"int sample", NSForegroundColorAttributeName));
        NSRange old = NSMakeRange (3, original.length - 3), shifted = NSMakeRange (4, old.length);
        REQUIRE ([[original attributedSubstringFromRange:old]
                  isEqualToAttributedString:[sourceInk (v) attributedSubstringFromRange:shifted]]);
        key (w, @"z", 6, NSEventModifierFlagCommand);
      }
    else if (step == 2)
      {
        if (w.documentEdited) return;
        REQUIRE ([sourceInk (v) isEqualToAttributedString:original]);
        [v insertText:@"/* 文😀\n" replacementRange:NSMakeRange (0, 0)];
      }
    else if (step == 3)
      {
        if (!w.documentEdited || ![v.string hasPrefix:@"/* 文😀\n"]) return;
        REQUIRE ([attribute (v, @"int item", NSForegroundColorAttributeName) isEqual:comment]);
        REQUIRE ([attribute (v, @"int tail", NSForegroundColorAttributeName) isEqual:keyword]);
        if (metal && !hasInk (v, @"int sample", comment)) return;
        commented = sourceInk (v);
        [v insertText:@"*/\n" replacementRange:NSMakeRange ([v.string rangeOfString:@"int item"].location, 0)];
      }
    else if (step == 4)
      {
        if (![v.string containsString:@"*/\nint item"]) return;
        REQUIRE ([attribute (v, @"int item", NSForegroundColorAttributeName) isEqual:keyword]);
        REQUIRE ([attribute (v, @"文😀", NSForegroundColorAttributeName) isEqual:comment]);
        withEnd = sourceInk (v);
        toggleSyntax (w);
      }
    else if (step == 5)
      {
        if (attribute (v, @"int item", NSForegroundColorAttributeName)) return;
        REQUIRE ([sourceInk (v) isEqualToAttributedString:[[NSAttributedString alloc] initWithString:v.string]]);
        toggleSyntax (w);
      }
    else if (step == 6 || step == 7)
      {
        if (step == 6 && !attribute (v, @"int item", NSForegroundColorAttributeName)) return;
        if (step == 7 && [v.string containsString:@"*/\nint item"]) return;
        REQUIRE ([sourceInk (v) isEqualToAttributedString:step == 6 ? withEnd : commented]);
        key (w, @"z", 6, NSEventModifierFlagCommand);
      }
    else
      {
        if (w.documentEdited) return;
        REQUIRE ([sourceInk (v) isEqualToAttributedString:original]);
        NSLog (@"%@ shifted source colors, multiline comment, toggle and undo passed", metal ? @"Metal" : @"AppKit");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    ++step;
  }];
}

static void
checkOrgColors (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static NSColor *heading, *todo;
    static NSAttributedString *original;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (++attempts > 120) { NSLog (@"Org color timeout at %d", step); exit (2); }
    if (![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    BOOL metal = !getenv ("EMACS_COCOA_METAL");
    if (v.isFieldEditor || (metal && !ready (v)) || ![v.string hasSuffix:@"Tail\n"]) return;
    // insertText changes NSTextStorage immediately. Wait for the host to
    // publish the edit before inspecting the resulting Scheme styles.
    if ((step == 1 || step == 3 || step == 6) && !w.documentEdited) return;
    if (!metal) REQUIRE (![v valueForKey:@"metalMetrics"]);
    switch (step)
      {
      case 0:
        heading = attribute (v, @"Intro", NSForegroundColorAttributeName);
        todo = attribute (v, @"TODO", NSForegroundColorAttributeName);
        if (!heading || !todo) return;
        REQUIRE (![heading isEqual:todo] && (traits (v, @"Intro") & NSBoldFontMask));
        REQUIRE (!attribute (v, @"LastHeading", NSForegroundColorAttributeName));
        original = sourceInk (v);
        [v insertText:@"plain😀" replacementRange:NSMakeRange (0, 6)];
        break;
      case 1:
        if (![v.string hasPrefix:@"plain😀 Intro"]) return;
        REQUIRE (!attribute (v, @"Intro", NSForegroundColorAttributeName));
        REQUIRE (!(traits (v, @"Intro") & NSBoldFontMask));
        REQUIRE ([attribute (v, @"TODO", NSForegroundColorAttributeName) isEqual:todo]);
        REQUIRE ([attribute (v, @"计划", NSForegroundColorAttributeName) isEqual:heading]);
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 2:
        if (w.documentEdited) return;
        REQUIRE ([sourceInk (v) isEqualToAttributedString:original]);
        REQUIRE (traits (v, @"Intro") & NSBoldFontMask);
        [v insertText:@"[[file:example][Link]]" replacementRange:[v.string rangeOfString:@"Body"]];
        break;
      case 3:
        if (![v.string containsString:@"Link"]) return;
        REQUIRE (attribute (v, @"Link", NSUnderlineStyleAttributeName));
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 4:
        if (w.documentEdited) return;
        REQUIRE (!attribute (v, @"Body", NSUnderlineStyleAttributeName));
        REQUIRE ([sourceInk (v) isEqualToAttributedString:original]);
        [v scrollRangeToVisible:[v.string rangeOfString:@"LastHeading"]];
        break;
      case 5:
        if (![attribute (v, @"LastHeading", NSForegroundColorAttributeName) isEqual:heading]) return;
        REQUIRE (traits (v, @"LastHeading") & NSBoldFontMask);
        REQUIRE ([attribute (v, @"Intro", NSForegroundColorAttributeName) isEqual:heading]);
        [v insertText:@"x" replacementRange:NSMakeRange (0, 0)];
        break;
      case 6:
        if (![v.string hasPrefix:@"x* TODO"]) return;
        REQUIRE (!(traits (v, @"Intro") & NSBoldFontMask));
        REQUIRE (!(traits (v, @"LastHeading") & NSBoldFontMask));
        REQUIRE (!attribute (v, @"LastHeading", NSForegroundColorAttributeName));
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 7:
        if (w.documentEdited) return;
        REQUIRE ([sourceInk (v) isEqualToAttributedString:original]);
        toggleSyntax (w);
        break;
      case 8:
        if (attribute (v, @"Intro", NSForegroundColorAttributeName)) return;
        REQUIRE (!(traits (v, @"Intro") & NSBoldFontMask));
        REQUIRE ([sourceInk (v) isEqualToAttributedString:[[NSAttributedString alloc] initWithString:v.string]]);
        toggleSyntax (w);
        break;
      case 9:
        if (![attribute (v, @"Intro", NSForegroundColorAttributeName) isEqual:heading]) return;
        REQUIRE ([sourceInk (v) isEqualToAttributedString:original]);
        REQUIRE (traits (v, @"Intro") & NSBoldFontMask);
        REQUIRE (!w.documentEdited);
        NSLog (@"%@ Org colors, heading traits, link cleanup, scrolling and undo passed", metal ? @"Metal" : @"AppKit");
        [v scrollPoint:NSZeroPoint];
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"Body"].location, 0);
        [v setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0) replacementRange:v.selectedRange];
        break;
      case 10:
        REQUIRE (v.hasMarkedText && !w.documentEdited);
        [v scrollPoint:NSMakePoint (0, 1800)];
        break;
      case 11:
        {
          REQUIRE (v.hasMarkedText && NSMinY (v.visibleRect) > 1000);
          // Observe the location available to AppKit before it consumes
          // the next key. Do not depend on a particular input source.
          __block id monitor;
          monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
            if (event.window != w || event.keyCode != 4) return event;
            [NSEvent removeMonitor:monitor];
            monitor = nil;
            NSRect rect = [v firstRectForCharacterRange:v.selectedRange actualRange:NULL];
            NSRect local = [v convertRect:[w convertRectFromScreen:rect] fromView:nil];
            local.size.width = 1;
            REQUIRE (NSHeight (local) > 0 && NSContainsRect (v.visibleRect, local));
            REQUIRE ([[v.string substringWithRange:v.markedRange] isEqual:@"ni"]);
            [v insertText:@"" replacementRange:v.markedRange];
            return nil;
          }];
          key (w, @"h", 4, 0);
        }
        break;
      default:
        REQUIRE (!v.hasMarkedText && !w.documentEdited && [v.string isEqual:original.string]);
        NSLog (@"%@ offscreen composition returned before input dispatch", metal ? @"Metal" : @"AppKit");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    ++step;
  }];
}

static int observedLongEdits;
int
cf_ui_long_edit (void)
{
  return ++observedLongEdits;
}

static void
checkLongTyping (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static NSString *original;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (++attempts > 100) { NSLog (@"Long input timeout at %d", step); exit (2); }
    if (![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    BOOL metal = !getenv ("EMACS_COCOA_METAL");
    if (v.isFieldEditor || (metal && !ready (v)) || ![v.string hasSuffix:@"\nEnd\n"]) return;
    if (!metal) REQUIRE (![v valueForKey:@"metalMetrics"]);
    switch (step)
      {
      case 0:
        original = [v.string copy];
        REQUIRE (original.length == 1048576 + 5);
        key (w, @"a", 0, 0);
        key (w, @"b", 11, 0);
        key (w, @"c", 8, 0);
        key (w, @"d", 2, 0);
        break;
      case 1:
        if (observedLongEdits < 4) return;
        REQUIRE (observedLongEdits == 4 && [v.string hasPrefix:@"abcx"]);
        REQUIRE (w.documentEdited && NSEqualRanges (v.selectedRange, NSMakeRange (3, 0)));
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 2:
        if (w.documentEdited) return;
        REQUIRE ([v.string isEqualToString:original] && v.selectedRange.location == 0);
        v.selectedRange = NSMakeRange (0, 2);
        key (w, @"r", 15, 0);
        break;
      case 3:
        if (![v.string hasPrefix:@"rx"]) return;
        REQUIRE (v.string.length == original.length - 1 && v.selectedRange.location == 1);
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 4:
        if (w.documentEdited) return;
        REQUIRE ([v.string isEqualToString:original] && NSEqualRanges (v.selectedRange, NSMakeRange (0, 2)));
        [v setMarkedText:@"zhong" selectedRange:NSMakeRange (5, 0) replacementRange:v.selectedRange];
        REQUIRE (v.hasMarkedText);
        [v insertText:@"中😀" replacementRange:NSMakeRange (NSNotFound, 0)];
        break;
      case 5:
        if (![v.string hasPrefix:@"中😀x"]) return;
        REQUIRE (!v.hasMarkedText && NSEqualRanges (v.selectedRange, NSMakeRange (3, 0)));
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 6:
        if (w.documentEdited) return;
        REQUIRE ([v.string isEqualToString:original]);
        v.selectedRange = NSMakeRange (1048576, 0);
        key (w, @"a", 0, 0);
        break;
      case 7:
        if (![v.string hasSuffix:@"xa\nEnd\n"]) return;
        REQUIRE (v.selectedRange.location == 1048577 && v.string.length == original.length + 1);
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      default:
        if (w.documentEdited) return;
        REQUIRE ([v.string isEqualToString:original] && v.selectedRange.location == 1048576);
        NSLog (@"%@ long-line typing, selection replacement, marked input and undo passed", metal ? @"Metal" : @"AppKit");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    ++step;
  }];
}

static void
checkSourceUI (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static CGFloat openingHeight;
    static NSColor *comment;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (++attempts > 90) { NSLog (@"Source window timeout at %d", step); exit (2); }
    if (![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    if (v.isFieldEditor || !ready (v) || ![v.string hasPrefix:@"int first"]) return;
    if (step == 0)
      {
        comment = attribute (v, @"/*", NSForegroundColorAttributeName);
        NSColor *keyword = attribute (v, @"int", NSForegroundColorAttributeName);
        if (!comment || !keyword || !hasInk (v, @"int", keyword)) return;
        REQUIRE (v.string.length > 262144 && ![comment isEqual:keyword]);
        // Exercise the same geometric jumps as the scrollbar. A range
        // reveal would give TextKit the destination character for free.
        REQUIRE (v.layoutManager.allowsNonContiguousLayout);
        REQUIRE (!v.layoutManager.backgroundLayoutEnabled);
        for (NSNumber *fraction in @[@0.45, @0.88, @0.22])
          {
            CGFloat extent = NSHeight (v.bounds) - NSHeight (v.visibleRect);
            [v scrollPoint:NSMakePoint (0, extent * fraction.doubleValue)];
            NSRect visible = NSOffsetRect (v.visibleRect, -v.textContainerOrigin.x,
                                           -v.textContainerOrigin.y);
            NSRange glyphs = [v.layoutManager glyphRangeForBoundingRect:visible
                                                        inTextContainer:v.textContainer];
            REQUIRE (glyphs.length > 0);
            REQUIRE (v.layoutManager.firstUnlaidCharacterIndex < v.string.length / 4);
          }
        openingHeight = NSHeight (v.bounds);
        [v scrollPoint:NSMakePoint (0, openingHeight - NSHeight (v.visibleRect))];
      }
    else
      {
        NSColor *tail = attribute (v, @"FinalComment", NSForegroundColorAttributeName);
        NSColor *number = attribute (v, @"7491", NSForegroundColorAttributeName);
        if (!tail || !number || !hasInk (v, @"FinalComment", tail) || !hasInk (v, @"7491", number)) return;
        REQUIRE ([tail isEqual:comment] && ![tail isEqual:number]);
        if (step == 1)
          {
            REQUIRE (fabs (openingHeight - NSHeight (v.bounds)) < NSHeight (v.visibleRect));
            REQUIRE (v.selectedRange.location == 0);
            REQUIRE (v.layoutManager.firstUnlaidCharacterIndex < v.string.length / 4);
            v.selectedRange = NSMakeRange (v.string.length, 0);
            [v insertText:@"文😀" replacementRange:v.selectedRange];
          }
        else if (step == 2)
          {
            if (![v.string hasSuffix:@"文😀"]) return;
            REQUIRE (w.documentEdited && v.selectedRange.location == v.string.length);
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"u", 32, 0);
          }
        else
          {
            if (![v.string hasSuffix:@"7491;\n"]) return;
            REQUIRE (!w.documentEdited && v.selectedRange.location == v.string.length);
            NSLog (@"Large C++ window, comment state, Metal glyph colors and undo passed");
            [timer invalidate];
            key (w, @"q", 12, NSEventModifierFlagCommand);
          }
      }
    step++;
  }];
}

static void
checkLanguageUI (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static CGFloat before;
    static NSUInteger anchor;
    if (++attempts > 100) { NSLog (@"Language UI timeout at %d", step); exit (2); }
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (!w || ![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    if (!ready (v) || ![v.string containsString:@"foo()"]) return;
    NSUInteger at = [v.string rangeOfString:@"()"].location;
    if (step == 0)
      {
        anchor = at;
        before = glyphPosition (v, at).x;
        v.selectedRange = NSMakeRange (anchor, 0);
        lspKey (w, @"s", 1);
      }
    else if (step == 1)
      {
        if (![bar.string containsString:@"ready"]) return;
        REQUIRE (v.selectedRange.location == anchor);
        lspKey (w, @"H", 4);
      }
    else if (step == 2)
      {
        NSArray *hint = [v.textStorage attribute:@"CFInlayHint" atIndex:at - 1 effectiveRange:NULL];
        if (!hint) return;
        REQUIRE ([hint.firstObject isEqualToString:@" : Hint! "]);
        NSArray *adjacent = [v.textStorage attribute:@"CFInlayHint" atIndex:at - 3 effectiveRange:NULL];
        REQUIRE ([adjacent.firstObject isEqualToString:@"AfB"]);
        REQUIRE (v.selectedRange.location == anchor && at == anchor && !w.documentEdited);
        REQUIRE (![v.string containsString:@"Hint"] && !v.typingAttributes[@"CFInlayHint"]);
        REQUIRE (glyphPosition (v, at).x > before + 12);
        capture (v, @"language-inlay.png");
        lspKey (w, @"T", 17);
      }
    else if (step == 3)
      {
        if (![bar.string containsString:@"Semantic tokens on"]) return;
        REQUIRE (!w.documentEdited && v.selectedRange.location == anchor);
        lspKey (w, @"H", 4);
      }
    else if (step == 4)
      {
        if ([v.textStorage attribute:@"CFInlayHint" atIndex:at - 1 effectiveRange:NULL]) return;
        REQUIRE (fabs (glyphPosition (v, at).x - before) < 0.5 && v.selectedRange.location == anchor);
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"s", 1, NSEventModifierFlagControl);
      }
    else
      {
        if (![bar.string containsString:@"Saved"]) return;
        REQUIRE (!w.documentEdited && v.selectedRange.location == anchor);
        NSLog (@"LSP virtual hint width, point, syntax, toggle and saved source passed");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}

// Wait for the menu before selecting a template. A queued sequence of
// shortcuts can succeed while leaving no visible place to type.
static NSButton *
captureRow (NSWindow *w, NSString *title)
{
  NSView *menu = find (w.contentView, @"ChezMinibufferView");
  if (!menu || ![[menu valueForKey:@"keyMenu"] boolValue]) return nil;
  NSButton *row = find (menu, @"ChezCandidate");
  return [row.attributedTitle.string isEqualToString:title]
    && !row.hidden && !NSIsEmptyRect (row.visibleRect) ? row : nil;
}

// An offscreen AppKit drawing includes the scroll view, header and
// surrounding panes. Keep it separate from the direct Metal readback.
static void
captureLayout (NSWindow *window, NSString *name)
{
  NSString *dir = NSProcessInfo.processInfo.environment[@"CHEZ_TEST_SNAPSHOT_DIR"];
  NSView *content = window.contentView;
  if (!dir.length || !content || NSIsEmptyRect (content.bounds)) return;
  NSBitmapImageRep *rep = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
  [window cacheView:content toBitmapImageRep:rep];
  NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  NSError *error = nil;
  if (![png writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingWithoutOverwriting error:&error])
    {
      NSLog (@"Could not save %@ in %@ (%@)", name, dir, error);
      exit (10);
    }
}

// Compare the screen rectangle offered to the input method with the
// shaped marked text, including the clip offset, rulers and split origin.
static void
checkPreedit (NSTextView *v, int step)
{
  REQUIRE (v.hasMarkedText && v.window.firstResponder == v);
  NSRange marked = v.markedRange;
  REQUIRE ([[v.string substringWithRange:marked] isEqual:@"zhong"]);
  NSRect screen = [v firstRectForCharacterRange:marked actualRange:NULL];
  NSRect local = [v convertRect:[v.window convertRectFromScreen:screen] fromView:nil];
  NSPoint start = glyphPosition (v, marked.location);
  REQUIRE (NSContainsRect (v.visibleRect, local) && NSWidth (local) > 0 && NSHeight (local) > 0);
  REQUIRE (fabs (NSMinX (local) - start.x - v.textContainerOrigin.x) < 2);
  REQUIRE (fabs (NSMinY (local) - start.y - v.textContainerOrigin.y) < 2);
  NSRect caret = [v firstRectForCharacterRange:v.selectedRange actualRange:NULL];
  REQUIRE (fabs (NSMinX (caret) - NSMaxX (screen)) < 2 && fabs (NSMinY (caret) - NSMinY (screen)) < 2);
}

// Exercise both a new capture pane and a reused pane initially scrolled
// far down the file. Drive the mouse and keyboard paths in both renderers.
static void
checkCaptureUI (void)
{
  BOOL metal = !getenv ("EMACS_COCOA_METAL");
  NSString *layout = NSProcessInfo.processInfo.environment[@"CF_UI_CAPTURE"];
  NSString *stem = [NSString stringWithFormat:@"org-capture-%s-%@-", metal ? "metal" : "appkit", layout];
  BOOL split = ![layout isEqual:@"current"];
  BOOL body = [layout isEqual:@"body"], plain = body || [layout isEqual:@"empty"];
  NSString *prefix = plain ? (body ? @"Text\n" : @"") : @"* TODO ";
  // A plain capture keeps the last separator outside its restriction.
  NSString *start = plain ? prefix : [prefix stringByAppendingString:@"\n"];
  NSString *suffix = [@"\n" stringByAppendingFormat:@"%@\n", prefix];
  NSString *typed = [prefix stringByAppendingString:@"中文😀"];
  NSString *stored = [typed stringByAppendingString:@"\n"];
  NSString *draft = plain ? typed : stored;
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static NSRange original;
    static NSTextView *source;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    NSTextView *v = [w.firstResponder isKindOfClass:NSTextView.class] ? (NSTextView *)w.firstResponder : nil;
    if (++attempts > 65)
      {
        NSLog (@"%@timeout at step %d, responder %@, field %d, text length %lu, selection %@, "
               @"visible %@, header %d, menu %d, status %@", stem, step, w.firstResponder.class,
               v.isFieldEditor, (unsigned long)v.string.length, v ? NSStringFromRange (v.selectedRange) : @"none",
               v ? NSStringFromRect (v.visibleRect) : @"none", v.enclosingScrollView.hasHorizontalRuler,
               find (w.contentView, @"ChezMinibufferView") != nil, bar.string);
        captureLayout (w, [stem stringByAppendingString:@"timeout.png"]);
        exit (2);
      }
    if (step != 2 && !v) return;
    if (step != 1 && step != 2 && (v.isFieldEditor || (metal && !ready (v)))) return;
    switch (step)
      {
      case 0:
        if (![v.string containsString:@"Heading 1499"]) return;
        if (body || !split) [w setContentSize:NSMakeSize (1180, 810)];
        source = v;
        original = NSMakeRange ([v.string rangeOfString:@"Heading 1499"].location, 0);
        v.selectedRange = original;
        [v scrollRangeToVisible:original];
        if (split) key (w, @"x", 7, NSEventModifierFlagOption);
        else
          {
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"c", 8, 0);
            step++;
          }
        break;
      case 1:
        if (!v.isFieldEditor) return;
        [v insertText:@"org-capture" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
        break;
      case 2:
        {
          NSButton *row = captureRow (w, plain ? @"[p] Plain" : @"[t] Task");
          if (!row) return;
          if (split) [row performClick:nil];
          else key (w, @"t", 17, 0);
        }
        break;
      case 3:
        {
          if (![v.string isEqualToString:start]) return;
          REQUIRE (v.editable && !find (w.contentView, @"ChezMinibufferView"));
          REQUIRE ((v != source) == split);
          if (split)
            {
              REQUIRE (source.window == w && [source.string containsString:@"Heading 1499"]
                       && [source.string hasSuffix:suffix]);
              NSRect upper = [source convertRect:source.visibleRect toView:nil];
              NSRect lower = [v convertRect:v.visibleRect toView:nil];
              REQUIRE (NSMidY (upper) > NSMidY (lower));
            }
          REQUIRE ([w.title hasPrefix:@"CAPTURE-"] && [bar.string containsString:@"Narrow"]);
          REQUIRE (![bar.string containsString:@"invalid text or selection"]);
          NSScrollView *scroll = v.enclosingScrollView;
          REQUIRE (scroll.hasHorizontalRuler && scroll.rulersVisible);
          NSRulerView *guide = scroll.horizontalRulerView;
          if (@available (macOS 14.0, *)) REQUIRE (guide.clipsToBounds);
          NSString *header = [[guide valueForKey:@"lines"] componentsJoinedByString:@" "];
          REQUIRE ([header containsString:@"C-c C-c finish"] && [header containsString:@"C-c C-k abort"]);
          REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (prefix.length, 0)));
          NSRect caret = [v firstRectForCharacterRange:v.selectedRange actualRange:NULL];
          NSRect local = [v convertRect:[w convertRectFromScreen:caret] fromView:nil];
          local.size.width = 2;
          if (NSHeight (caret) <= 0 || !NSContainsRect (v.visibleRect, local))
            NSLog (@"%@caret %@ visible %@ extra %@ origin %@", stem, NSStringFromRect (local),
                   NSStringFromRect (v.visibleRect), NSStringFromRect (v.layoutManager.extraLineFragmentRect),
                   NSStringFromPoint (v.textContainerOrigin));
          REQUIRE (NSHeight (caret) > 0 && NSContainsRect (v.visibleRect, local));
          REQUIRE (draftView (v) && (!split || !draftView (source)));
          if (!hasCaptureCaret (v, local)) return;
          if (prefix.length)
            {
              NSString *token = body ? @"Text" : @"TODO";
              REQUIRE (NSHeight (lineAt (v, token, NO)) > 0);
              NSColor *ink = attribute (v, token, NSForegroundColorAttributeName) ?: v.textColor;
              if (!hasInk (v, token, ink)) return;
            }
          if (metal) capture (v, [stem stringByAppendingString:@"body.png"]);
          captureLayout (w, [stem stringByAppendingString:@"layout.png"]);
          [v setMarkedText:@"zhong" selectedRange:NSMakeRange (5, 0) replacementRange:v.selectedRange];
          checkPreedit (v, step);
          if (body || !split)
            {
              REQUIRE (scroll.hasVerticalRuler && ((NSFont *)[v valueForKey:@"fixedFace"]).pointSize == 23);
              [w setContentSize:NSMakeSize (740, 550)];
            }
        }
        break;
      case 4:
        checkPreedit (v, step);
        captureLayout (w, [stem stringByAppendingString:@"marked.png"]);
        [v insertText:@"中文😀" replacementRange:NSMakeRange (NSNotFound, 0)];
        break;
      case 5:
        if (![v.string isEqualToString:draft] || v.hasMarkedText) return;
        if (split && ![source.string hasSuffix:stored]) return;
        if (split) REQUIRE (NSEqualRanges (source.selectedRange, original));
        REQUIRE (v.selectedRange.location == typed.length);
        if (!hasInk (v, @"中文", attribute (v, @"中文", NSForegroundColorAttributeName) ?: v.textColor)) return;
        capture (v, [stem stringByAppendingString:@"typed.png"]);
        v.selectedRange = [v.string rangeOfString:@"中文"];
        break;
      case 6:
        REQUIRE (NSEqualRanges (v.selectedRange, [v.string rangeOfString:@"中文"]));
        if (!hasInk (v, @"中文", v.selectedTextAttributes[NSBackgroundColorAttributeName])) return;
        captureLayout (w, [stem stringByAppendingString:@"selected.png"]);
        v.selectedRange = NSMakeRange (typed.length, 0);
        key (w, @"c", 8, NSEventModifierFlagControl);
        key (w, @"c", 8, NSEventModifierFlagControl);
        break;
      default:
        if (![v.string containsString:@"Heading 1499"] || w.documentEdited) return;
        REQUIRE ([v.string hasSuffix:stored] && NSEqualRanges (v.selectedRange, original));
        REQUIRE (![w.title hasPrefix:@"CAPTURE-"] && !v.enclosingScrollView.hasHorizontalRuler);
        REQUIRE (v == source && !draftView (v) && matchingPanes (w.contentView, draft) == 0);
        NSLog (@"%@ %@ capture, focused draft, marked text and return passed",
               metal ? @"Metal" : @"AppKit", layout);
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}

static void
checkSchemeLesson (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    const NSEventModifierFlags ctrl = NSEventModifierFlagControl;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    NSTextView *v = [w.firstResponder isKindOfClass:NSTextView.class] ? (id)w.firstResponder : nil;
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    if (++attempts > 80)
      {
        NSLog (@"Scheme lesson timeout at %d, mode line %@", step, bar.string);
        exit (2);
      }
    if (!v || (step != 3 && (v.isFieldEditor || !ready (v)))) return;
    switch (step)
      {
      case 0:
        key (w, @"c", 8, ctrl);
        key (w, @"W", 13, NSEventModifierFlagShift);
        break;
      case 1:
        if (![v.string containsString:@"Learn Scheme"]) return;
        key (w, @"l", 37, 0);
        break;
      case 2:
        if (![v.string containsString:@"my-wrap"]) return;
        REQUIRE (!w.documentEdited);
        key (w, @"c", 8, ctrl);
        key (w, @"z", 6, 0);
        key (w, @"p", 35, 0);
        break;
      case 3:
        if (!v.isFieldEditor) return;
        [v insertText:@"yes" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
        break;
      case 4:
        if (![v.string containsString:@"hello"]) return;
        v.selectedRange = [v.string rangeOfString:@"hello"];
        key (w, @"c", 8, ctrl);
        key (w, @"j", 38, 0);
        break;
      case 5:
        if (![v.string containsString:@"[hello]"]) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 6:
        if ([v.string containsString:@"[hello]"]) return;
        REQUIRE ([v.string containsString:@"hello"]);
        NSLog (@"Workbench, Scheme preview, bound command and undo passed");
        exit (0);
      }
    ++step;
  }];
}

static void
checkOrgOutline (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    if (++attempts > 100) { NSLog (@"Org outline timeout at %d", step); exit (2); }
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    if ((!getenv ("EMACS_COCOA_METAL") && !ready (v)) || ![v.string hasSuffix:@"Task 9999\n"]) return;
    if (step == 1 && ![v.string containsString:@"Body😀"]) return;
    if (step == 2 && w.documentEdited) return;
    if (step == 3 && ![v.string containsString:@"*** Child"]) return;
    NSUInteger depth = step == 3 ? 3 : 2;
    NSUInteger child = [v.string rangeOfString:@"Child"].location - depth - 1;
    NSUInteger end = [v.string rangeOfString:@"*** Task 9999"].location;
    NSIndexSet *masked = [v valueForKey:@"maskedStars"];
    REQUIRE ([masked containsIndexesInRange:NSMakeRange (child, depth - 1)]);
    REQUIRE (![masked containsIndex:child + depth - 1]);
    REQUIRE ([masked containsIndexesInRange:NSMakeRange (end, 2)] && ![masked containsIndex:end + 2]);
    NSUInteger text = [v.string rangeOfString:@"Text"].location;
    CGFloat unit = v.defaultParagraphStyle.defaultTabInterval / 8;
    REQUIRE (fabs (glyphPosition (v, text).x - glyphPosition (v, 0).x - 2 * depth * unit) < 2);
    REQUIRE (hitsCharacter (v, text));
    if (!step)
      {
        v.selectedRange = NSMakeRange (NSMaxRange ([v.string rangeOfString:@"Body"]), 0);
        [v insertText:@"😀" replacementRange:v.selectedRange];
      }
    else if (step == 1) key (w, @"z", 6, NSEventModifierFlagCommand);
    else if (step == 2)
      {
        REQUIRE ([v.string hasPrefix:@"* Parent\nBody\n** Child"]);
        v.selectedRange = NSMakeRange (child + 2, 0);
        [v insertText:@"*" replacementRange:v.selectedRange];
      }
    else exit (0);
    ++step;
  }];
}

static void
checkOrgEditingUI (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static CGFloat initialSize;
    const NSEventModifierFlags ctrl = NSEventModifierFlagControl;
    const NSEventModifierFlags opt = NSEventModifierFlagOption;
    const NSEventModifierFlags fn = NSEventModifierFlagFunction;
    const NSEventModifierFlags shift = NSEventModifierFlagShift;
    if (++attempts > 120) { NSLog (@"Org edit timeout at %d", step); exit (2); }
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    if (step == 50)
      {
        if (!captureRow (w, @"[t] Task")) return;
        key (w, @"t", 17, 0);
        step++;
        return;
      }
    if (![w.firstResponder isKindOfClass:NSTextView.class]) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    if (v.isFieldEditor || !ready (v)) return;
    if (step < 50 && (step < 21 || step > 22) && ![v.string containsString:@"第二项"]) return;
    NSRange item = [v.string rangeOfString:@"第二项"];
    NSString *original = @"* Work [1/2]\n- [X] First\n- [ ] 第二项\n  + Child\n";
    switch (step)
      {
      case 0:
        REQUIRE ([v.string isEqual:original]);
        v.selectedRange = NSMakeRange (item.location, 0);
        key (w, @"\uf70c", 101, fn);
        break;
      case 1:
        if (![bar.string containsString:@"Set breakpoint at lists.org:3"]) return;
        REQUIRE (!w.documentEdited);
        key (w, @"\uf70c", 101, fn);
        break;
      case 2:
        if (![bar.string containsString:@"Removed breakpoint"]) return;
        key (w, @"\uf700", 126, opt | fn);
        break;
      case 3:
        if (![v.string containsString:@"第二项\n  + Child\n- [X] First"]) return;
        REQUIRE (item.location == v.selectedRange.location);
        key (w, @"\uf701", 125, opt | fn);
        break;
      case 4:
        if (![v.string isEqual:original]) return;
        key (w, @"\uf703", 124, opt | shift | fn);
        break;
      case 5:
        if (![v.string containsString:@"  - [ ] 第二项\n    + Child"]) return;
        REQUIRE (v.selectedRange.location == item.location);
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 6:
        if (![v.string isEqual:original]) return;
        v.selectedRange = NSMakeRange (item.location, 0);
        key (w, @"c", 8, ctrl);
        key (w, @"-", 27, 0);
        break;
      case 7:
        if (![v.string containsString:@"+ [ ] 第二项"]) return;
        REQUIRE ([v.string containsString:@"+ [X] First"]);
        key (w, @"c", 8, ctrl);
        key (w, @"*", 28, ctrl | shift);
        break;
      case 8:
        if (![v.string containsString:@"** TODO 第二项\n*** Child"]) return;
        REQUIRE ([v.string containsString:@"** DONE First"]);
        capture (v, @"org-list-headings.png");
        key (w, @"c", 8, ctrl);
        key (w, @"a", 0, 0);
        key (w, @"t", 17, 0);
        break;
      case 9:
        if (v.editable || ![v.string containsString:@"Open tasks"]) return;
        REQUIRE ([v.string containsString:@"1 matches"] && [v.string containsString:@"TODO 第二项"]);
        key (w, @" ", 49, 0);
        break;
      case 10:
        if (![v.string containsString:@"Entry 1/1"]) return;
        capture (v, @"org-agenda-preview.png");
        key (w, @"+", 24, shift);
        break;
      case 11:
        if (![v.string containsString:@"[#B] 第二项"]) return;
        key (w, @"x", 7, ctrl);
        key (w, @"u", 32, 0);
        break;
      case 12:
        if (![v.string containsString:@"TODO 第二项"]) return;
        REQUIRE (![v.string containsString:@"[#B]"]);
        key (w, @"q", 12, 0);
        break;
      case 13:
        if (!v.editable) return;
        REQUIRE ([v.string containsString:@"** TODO 第二项"]);
        v.selectedRange = NSMakeRange (item.location, 0);
        key (w, @"c", 8, ctrl);
        key (w, @"x", 7, ctrl);
        key (w, @"c", 8, ctrl);
        break;
      case 14:
        if (![v.string hasPrefix:@"ITEM"] || ![v.string containsString:@"│"]) return;
        capture (v, @"org-columns.png");
        key (w, @"\uf703", 124, fn);
        break;
      case 15:
        if (v.selectedRange.location >= v.string.length
            || ![[v.string substringFromIndex:v.selectedRange.location] hasPrefix:@"TODO"]) return;
        key (w, @"n", 45, 0);
        break;
      case 16:
        if (![v.string hasPrefix:@"ITEM"] || ![v.string containsString:@"DONE"]) return;
        key (w, @"q", 12, 0);
        break;
      case 17:
        if (![v.string containsString:@"** DONE 第二项"]) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 18:
        if (![v.string containsString:@"** TODO 第二项"]) return;
        for (int i = 0; i < 2; ++i) key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 19:
        if (![v.string isEqual:original]) return;
        // Moving up and down produced identical bytes in two revisions.
        // Undo both moves to return to the initial saved revision.
        REQUIRE (w.documentEdited);
        for (int i = 0; i < 2; ++i) key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 20:
        if (w.documentEdited || ![v.string isEqual:original]) return;
        v.selectedRange = NSMakeRange (NSMaxRange (item), 0);
        key (w, @"c", 8, ctrl);
        key (w, @">", 47, shift);
        break;
      case 21:
        if (![v.string containsString:@"Mo Tu We Th Fr Sa"]) return;
        capture (v, @"org-calendar.png");
        key (w, @"\uf703", 124, fn | shift);
        break;
      case 22:
        if (![v.string containsString:@"RET select"]) return;
        key (w, @"c", 8, ctrl);
        key (w, @"<", 43, shift);
        break;
      case 23:
        if (![v.string containsString:@"第二项<"] || ![v.string containsString:@">\n"]) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 24:
        if (w.documentEdited) return;
        REQUIRE ([v.string isEqual:original]);
        v.selectedRange = NSMakeRange (original.length, 0);
        [v insertText:@"| alpha | beta |\n" replacementRange:v.selectedRange];
        break;
      case 25:
        if (![v.string hasSuffix:@"| alpha | beta |\n"]) return;
        v.selectedRange = NSMakeRange (original.length + 2, 0);
        key (w, @"\t", 48, 0);
        break;
      case 26:
        if (v.selectedRange.location != original.length + 10) return;
        [v insertText:@"中" replacementRange:v.selectedRange];
        break;
      case 27:
        if (![v.string hasSuffix:@"| alpha | 中   |\n"]) return;
        REQUIRE (v.selectedRange.location == original.length + 11);
        key (w, @"z", 6, 0);
        break;
      case 28:
        if (![v.string hasSuffix:@"| alpha | 中z  |\n"]) return;
        REQUIRE (v.selectedRange.location == original.length + 12);
        capture (v, @"org-table-typing.png");
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 29:
        if (![v.string hasSuffix:@"| alpha | beta |\n"]) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 30:
        if (w.documentEdited) return;
        REQUIRE ([v.string isEqual:original]);
        v.selectedRange = NSMakeRange (original.length, 0);
        [v insertText:@"#+begin_src c -i\nint main() {\nreturn 0;\n}\n#+end_src\n" replacementRange:v.selectedRange];
        break;
      case 31:
        if (![v.string containsString:@"\nreturn 0;\n"]) return;
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"return 0;"].location, 0);
        key (w, @"c", 8, ctrl);
        key (w, @"v", 9, ctrl);
        key (w, @"x", 7, 0);
        key (w, @"\t", 48, 0);
        break;
      case 32:
        if (![v.string containsString:@"\n  return 0;\n"]) return;
        capture (v, @"org-babel-key.png");
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 33:
        if (![v.string containsString:@"\nreturn 0;\n"]) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 34:
        {
          if (w.documentEdited) return;
          REQUIRE ([v.string isEqual:original]);
          NSMutableString *table = [@"| <5> | Data |\n| Title | Value |\n|-------+-------|\n" mutableCopy];
          for (int i = 0; i < 120; ++i)
            [table appendFormat:@"| Topic | 中国计划 %03d |\n", i];
          v.selectedRange = NSMakeRange (original.length, 0);
          [v insertText:table replacementRange:v.selectedRange];
        }
        break;
      case 35:
        if (![v.string containsString:@"中国计划 119"]) return;
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"中国计划 110"].location, 0);
        [v scrollRangeToVisible:v.selectedRange];
        key (w, @"u", 32, ctrl);
        key (w, @"u", 32, ctrl);
        key (w, @"c", 8, ctrl);
        key (w, @"`", 50, 0);
        break;
      case 36:
        {
          NSScrollView *scroll = v.enclosingScrollView;
          if (!scroll.rulersVisible || !scroll.hasHorizontalRuler) return;
          NSRulerView *guide = scroll.horizontalRulerView;
          REQUIRE ([guide isKindOfClass:NSClassFromString (@"CFTableRuler")]);
          if (@available (macOS 14.0, *)) REQUIRE (guide.clipsToBounds);
          NSArray *lines = [guide valueForKey:@"lines"];
          if (lines.count != 2) return;
          REQUIRE ([lines[0] containsString:@"Title"] && [lines[1] containsString:@"中国计划 110"]);
          REQUIRE (NSHeight (guide.frame) > 2 * v.font.pointSize);
          REQUIRE (hasInkInFrame (v, @"中国计划 110", attribute (v, @"中国计划 110",
                                   NSForegroundColorAttributeName) ?: v.textColor, YES));
          capture (v, @"org-table-guides.png");
          v.selectedRange = NSMakeRange (0, 0);
          [v scrollRangeToVisible:v.selectedRange];
        }
        break;
      case 37:
        if (v.enclosingScrollView.hasHorizontalRuler) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 38:
        if (w.documentEdited) return;
        REQUIRE ([v.string isEqual:original]);
        v.selectedRange = NSMakeRange (0, 0);
        break;
      case 39:
        key (w, @"1", 18, 0);
        break;
      case 40:
        if (![v.string hasPrefix:@"* [#A] Work"]) return;
        REQUIRE (w.documentEdited && v.selectedRange.location == 0);
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 41:
        if (w.documentEdited) return;
        initialSize = [(NSFont *)[v valueForKey:@"fixedFace"] pointSize];
        key (w, @"x", 7, ctrl);
        key (w, @"+", 24, ctrl | shift);
        break;
      case 42:
        if ([(NSFont *)[v valueForKey:@"fixedFace"] pointSize] != initialSize + 1) return;
        REQUIRE (!bar.verticallyResizable && NSMinY (bar.frame) == 0);
        REQUIRE (NSWidth (bar.frame) == NSWidth (w.contentView.bounds));
        REQUIRE (NSMaxY ([bar.layoutManager usedRectForTextContainer:bar.textContainer])
                 + 2 * bar.textContainerInset.height <= NSHeight (bar.frame));
        REQUIRE (NSMinY ([v.enclosingScrollView convertRect:v.enclosingScrollView.bounds
                                                    toView:w.contentView]) >= NSMaxY (bar.frame));
        key (w, @"x", 7, ctrl);
        key (w, @"0", 29, ctrl);
        break;
      case 43:
        if ([(NSFont *)[v valueForKey:@"fixedFace"] pointSize] != initialSize) return;
        v.selectedRange = NSMakeRange (item.location, 0);
        key (w, @"x", 7, ctrl);
        key (w, @"4", 21, 0);
        key (w, @"c", 8, 0);
        break;
      case 44:
        if (matchingPanes (w.contentView, original) != 2) return;
        REQUIRE (v.selectedRange.location == item.location);
        [v insertText:@"共享😀" replacementRange:v.selectedRange];
        break;
      case 45:
        if (!w.documentEdited || matchingPanes (w.contentView, [original
            stringByReplacingOccurrencesOfString:@"第二项" withString:@"共享😀第二项"]) != 2) return;
        REQUIRE (v.selectedRange.location == item.location);
        capture (v, @"indirect-edit.png");
        key (w, @"x", 7, ctrl);
        key (w, @"o", 31, 0);
        break;
      case 46:
        if (v.selectedRange.location + [@"共享😀" length] != item.location) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 47:
        if (w.documentEdited || matchingPanes (w.contentView, original) != 2) return;
        REQUIRE ([v.string isEqual:original]);
        v.selectedRange = NSMakeRange (4, 0);
        key (w, @"\x7f", 51, ctrl | shift);
        break;
      case 48:
        if (![v.string hasPrefix:@"- [X] First\n"]) return;
        REQUIRE ([v.string isEqual:[original substringFromIndex:[original rangeOfString:@"\n"].location + 1]]);
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 49:
        if (w.documentEdited || ![v.string isEqual:original]) return;
        key (w, @"c", 8, ctrl);
        key (w, @"c", 8, 0);
        break;
      case 51:
        {
          NSScrollView *scroll = v.enclosingScrollView;
          if (!scroll.hasHorizontalRuler || ![v.string containsString:@"* TODO "]) return;
          NSRulerView *guide = scroll.horizontalRulerView;
          REQUIRE (scroll.rulersVisible && !guide.accessoryView && !guide.markers.count);
          REQUIRE (NSHeight (guide.frame) == guide.ruleThickness);
          NSRect caret = [v firstRectForCharacterRange:v.selectedRange actualRange:NULL];
          NSRect headerFrame = [w convertRectToScreen:[guide convertRect:guide.bounds toView:nil]];
          REQUIRE (NSHeight (caret) > 0 && NSMaxY (caret) <= NSMinY (headerFrame));
          REQUIRE ([v.string isEqualToString:@"* TODO \n"] && v.selectedRange.location == 7);
          REQUIRE (v.editable && w.firstResponder == v && [w.title hasPrefix:@"CAPTURE-"]);
          REQUIRE (matchingPanes (w.contentView, original) == 1);
          NSRect local = [v convertRect:[w convertRectFromScreen:caret] fromView:nil];
          local.size.width = 2;
          REQUIRE (NSContainsRect (v.visibleRect, local));
          REQUIRE (draftView (v));
          if (!hasCaptureCaret (v, local)) return;
          capture (v, @"org-capture.png");
          NSArray *lines = [guide valueForKey:@"lines"];
          NSString *header = [lines componentsJoinedByString:@" "];
          REQUIRE ([header containsString:@"C-c C-c finish"] && [header containsString:@"C-c C-k abort"]
                   && [header containsString:@"C-c C-w refile"]);
          key (w, @"x", 7, 0);
        }
        break;
      case 52:
        if (![v.string isEqualToString:@"* TODO x\n"]) return;
        key (w, @"z", 6, NSEventModifierFlagCommand);
        break;
      case 53:
        if (![v.string isEqualToString:@"* TODO \n"]) return;
        key (w, @"c", 8, ctrl);
        key (w, @"k", 40, ctrl);
        break;
      default:
        if (w.documentEdited || v.enclosingScrollView.hasHorizontalRuler || ![v.string isEqual:original]) return;
        REQUIRE (matchingPanes (w.contentView, original) == 2);
        REQUIRE (![[v valueForKey:@"emphasizeCaret"] boolValue]);
        NSLog (@"Ctrl-Shift-Backspace, capture header and abort passed");
        NSLog (@"Text scale, indirect editing, independent point and shared undo passed");
        NSLog (@"F9 breakpoints, Org speed keys, list move, indent, bullets, headings, agenda preview, priority, columns, calendar, table input and guides, Babel key and undo passed");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}

static NSEvent *
dragEvent (NSTextView *view, NSEventType type, NSUInteger index)
{
  NSPoint point = glyphPosition (view, index);
  point.x += view.textContainerOrigin.x + 1;
  point.y += view.textContainerOrigin.y + 8;
  return [NSEvent mouseEventWithType:type location:[view convertPoint:point toView:nil]
      modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber
      context:nil eventNumber:1 clickCount:1 pressure:type == NSEventTypeLeftMouseUp ? 0 : 1];
}

static void
checkOrgPreedit (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
    static int step;
    if (++step > 50) exit (2);
    for (NSWindow *w in NSApp.windows)
      if ([w.firstResponder isKindOfClass:NSTextView.class])
        {
          NSTextView *v = (id)w.firstResponder;
          if (![v.string hasPrefix:@"** Notes"]) continue;
          // The trailing paragraph has no character to carry an indent.
          CGFloat expected = glyphPosition (v, [v.string rangeOfString:@"正文"].location).x;
          v.selectedRange = NSMakeRange (v.string.length, 0);
          NSRect screen = [v firstRectForCharacterRange:v.selectedRange actualRange:NULL];
          CGFloat x = [v convertRect:[w convertRectFromScreen:screen] fromView:nil].origin.x
            - v.textContainerOrigin.x;
          REQUIRE (fabs (x - expected) < 1);
          [v setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0) replacementRange:v.selectedRange];
          REQUIRE (fabs (glyphPosition (v, v.markedRange.location).x - expected) < 1);
          [v insertText:@"" replacementRange:v.markedRange];
          // The second transient character overlaps the *old* hidden star.
          NSUInteger at = [v.string rangeOfString:@"\n** Tail"].location;
          v.selectedRange = NSMakeRange (at, 0);
          [v setMarkedText:@"n" selectedRange:NSMakeRange (1, 0) replacementRange:v.selectedRange];
          [v setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0) replacementRange:v.markedRange];
          NSLayoutManager *layout = v.layoutManager;
          NSUInteger second = [layout glyphIndexForCharacterAtIndex:at + 1];
          REQUIRE ([layout glyphAtIndex:second] == [layout glyphAtIndex:
            [layout glyphIndexForCharacterAtIndex:[v.string rangeOfString:@"i" options:NSBackwardsSearch].location]]);
          [v setMarkedText:@"正文" selectedRange:NSMakeRange (2, 0) replacementRange:v.markedRange];
          NSUInteger body = [v.string rangeOfString:@"正文"].location;
          REQUIRE ([layout glyphAtIndex:[layout glyphIndexForCharacterAtIndex:at + 1]] ==
                   [layout glyphAtIndex:[layout glyphIndexForCharacterAtIndex:body + 1]]);
          REQUIRE (glyphPosition (v, at + 1).x > glyphPosition (v, at).x);
          [v insertText:@"" replacementRange:v.markedRange];
          REQUIRE ([v.string isEqual:@"** Notes\n正文😀\n** Tail\n"]);
          NSLog (@"Org empty paragraph and second IME glyph passed");
          exit (0);
        }
  }];
}

// Exercise AppKit's committed-text path as well as command-key dispatch.
static void
checkEvilReplace (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static NSColor *initialBackground;
    static NSColor *previewBackground;
    static NSTextView *document;
    if (++attempts > 90) { NSLog (@"Replace timeout at %d", step); exit (2); }
    for (NSWindow *w in NSApp.windows)
      if ([w.firstResponder isKindOfClass:NSTextView.class])
        {
          NSTextView *v = (id)w.firstResponder;
          NSTextView *bar = find (w.contentView, @"ChezModeLine");
          if (!bar || (step < 15 && v.isFieldEditor)) continue;
          switch (step)
            {
            case 0:
              if (![v.string isEqual:@"a😀c"] || ![bar.string containsString:@"[N]"]) return;
              document = v;
              key (w, @"R", 15, NSEventModifierFlagShift);
              break;
            case 1:
              if (![bar.string containsString:@"[R]"] && ![bar.string containsString:@"Evil replace"]) return;
              [v setMarkedText:@"nihao" selectedRange:NSMakeRange (5, 0) replacementRange:v.selectedRange];
              [v insertText:@"你好" replacementRange:v.markedRange];
              break;
            case 2:
              if (![v.string isEqual:@"你好c"]) return;
              REQUIRE (!v.hasMarkedText && v.selectedRange.location == 2);
              key (w, @"\177", 51, 0);
              break;
            case 3:
              if (![v.string isEqual:@"你😀c"]) return;
              REQUIRE (v.selectedRange.location == 1);
              key (w, @"g", 5, NSEventModifierFlagControl);
              break;
            case 4:
              if (![bar.string containsString:@"[N]"] && ![bar.string containsString:@"Evil normal"]) return;
              key (w, @"u", 32, 0);
              break;
            case 5:
              if (![v.string isEqual:@"a😀c"]) return;
              REQUIRE (!w.documentEdited);
              initialBackground = v.backgroundColor;
              key (w, @"Q", 12, NSEventModifierFlagShift);
              break;
            case 6:
              if ([v.backgroundColor isEqual:initialBackground]) return;
              REQUIRE ([v.string isEqual:@"a😀c"] && !w.documentEdited);
              key (w, @"K", 40, NSEventModifierFlagShift);
              break;
            case 7:
              if (![v.backgroundColor isEqual:initialBackground]) return;
              REQUIRE ([v.string isEqual:@"a😀c"] && !w.documentEdited);
              key (w, @"v", 9, 0);
              break;
            case 8:
              if (!NSEqualRanges (v.selectedRange, NSMakeRange (0, 1))) return;
              key (w, @"\uf703", 124, NSEventModifierFlagFunction);
              break;
            case 9:
              if (!NSEqualRanges (v.selectedRange, NSMakeRange (0, 3))) return;
              key (w, @"d", 2, 0);
              break;
            case 10:
              if (![v.string isEqual:@"c"]) return;
              key (w, @"u", 32, 0);
              break;
            case 11:
              if (![v.string isEqual:@"a😀c"]) return;
              REQUIRE (!w.documentEdited);
              // Change just the test application's appearance. A fixed
              // palette must stay light until the user selects Auto.
              NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
              break;
            case 12:
              REQUIRE ([v.backgroundColor isEqual:initialBackground]);
              key (w, @"B", 11, NSEventModifierFlagShift);
              break;
            case 13:
              if ([v.backgroundColor isEqual:initialBackground]) return;
              REQUIRE ([v.string isEqual:@"a😀c"] && !w.documentEdited);
              NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
              break;
            case 14:
              if (![v.backgroundColor isEqual:initialBackground]) return;
              REQUIRE ([v.string isEqual:@"a😀c"] && !w.documentEdited);
              key (w, @"x", 7, NSEventModifierFlagOption);
              break;
            case 15:
              if (!v.isFieldEditor) return;
              [v insertText:@"load-theme" replacementRange:v.selectedRange];
              key (w, @"\r", 36, 0);
              break;
            case 16:
              if (!v.isFieldEditor || v.string.length) return;
              [v insertText:@"solarized" replacementRange:v.selectedRange];
              break;
            case 17:
              if (!v.isFieldEditor || [document.backgroundColor isEqual:initialBackground]) return;
              previewBackground = document.backgroundColor;
              key (w, @"\uf701", 125, NSEventModifierFlagFunction);
              break;
            case 18:
              if (!v.isFieldEditor || [document.backgroundColor isEqual:previewBackground]) return;
              key (w, @"g", 5, NSEventModifierFlagControl);
              break;
            case 19:
              if (v != document || ![v.backgroundColor isEqual:initialBackground]) return;
              NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
              break;
            case 20:
              if (v != document || [v.backgroundColor isEqual:initialBackground]) return;
              REQUIRE ([v.string isEqual:@"a😀c"] && !w.documentEdited);
              NSLog (@"Evil Replace, Visual arrows, undo and live theme preview with Auto restoration passed");
              exit (0);
            }
          ++step;
          return;
        }
  }];
}

// Repainting a live PTY must preserve focus and partially composed text.
static void
checkMixedPanes (void)
{
  BOOL metal = !getenv ("EMACS_COCOA_METAL");
  [NSTimer scheduledTimerWithTimeInterval:0.14 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static NSTextView *term, *preedit;
    static CGFloat size, bodyX;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    NSTextView *v = [w.firstResponder isKindOfClass:NSTextView.class] ? (id)w.firstResponder : nil;
    if (++attempts > 65)
      {
        NSLog (@"Mixed pane timeout at %d: %@ %@", step, w.title,
               [find (w.contentView, @"ChezModeLine") string]);
        exit (2);
      }
    if (!v || (step != 1 && step != 15 && step != 20 && v.isFieldEditor)) return;
    NSEventModifierFlags ctrl = NSEventModifierFlagControl;
    switch (step)
      {
      case 0:
        if (![v.string hasPrefix:@"** Notes"]) return;
        [w setContentSize:NSMakeSize (960, 720)];
        key (w, @"x", 7, ctrl);
        key (w, @"4", 21, 0);
        key (w, @"t", 17, 0);
        break;
      case 1:
        if (v.editable || ![w.title containsString:@"term"]) return;
        break;
      case 2:
        if (v.editable || ![w.title containsString:@"term"]) return;
        term = v;
        preedit = find (v, @"ChezTerminalInput");
        if (!preedit || !term.string.length) return;
        REQUIRE (preedit.inputContext == v.inputContext && !preedit.alphaValue);
        [preedit setMarkedText:@"zhong" selectedRange:NSMakeRange (5, 0)
             replacementRange:NSMakeRange (NSNotFound, 0)];
        [w setContentSize:NSMakeSize (920, 660)];
        break;
      case 3:
        REQUIRE (v == term && !term.editable && preedit.hasMarkedText && preedit.alphaValue);
        REQUIRE (NSContainsRect (v.visibleRect, preedit.frame));
        REQUIRE (![term.string containsString:@"zhong"]);
        [preedit insertText:@"" replacementRange:preedit.markedRange];
        break;
      case 4:
        REQUIRE (!preedit.hasMarkedText && !preedit.alphaValue && !preedit.string.length);
        REQUIRE (![term.string containsString:@"zhong"]);
        [preedit setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0)
             replacementRange:NSMakeRange (NSNotFound, 0)];
        [preedit insertText:@"你" replacementRange:preedit.markedRange];
        break;
      case 5:
        if (![v.string containsString:@"你"]) return;
        REQUIRE (!preedit.string.length && !preedit.alphaValue && !w.documentEdited);
        [preedit insertText:@"好" replacementRange:preedit.selectedRange];
        break;
      case 6:
        if (![v.string containsString:@"你好"]) return;
        REQUIRE (![v.string containsString:@"你你"] && !v.editable);
        NSLog (@"Terminal preedit stayed local, cancel and two UTF-8 commits passed");
        [preedit setMarkedText:@"pending" selectedRange:NSMakeRange (7, 0)
             replacementRange:preedit.selectedRange];
        key (w, @"c", 8, ctrl);
        key (w, @"z", 6, ctrl);
        break;
      case 7:
        if (v == term || ![v.string hasPrefix:@"** Notes"]) return;
        REQUIRE (term.window == w && !term.hiddenOrHasHiddenAncestor && v.editable);
        REQUIRE (!preedit.superview && !preedit.string.length);
        REQUIRE (![term.string containsString:@"pending"] && ![v.string containsString:@"pending"]);
        size = ((NSFont *)[v valueForKey:@"fixedFace"]).pointSize;
        key (w, @"=", 24, NSEventModifierFlagCommand);
        key (w, @"c", 8, ctrl);
        key (w, @";", 41, 0);
        key (w, @"n", 45, 0);
        break;
      case 8:
        if (((NSFont *)[v valueForKey:@"fixedFace"]).pointSize <= size || !v.enclosingScrollView.hasVerticalRuler) return;
        // Model an IME consuming Escape by removing only the marked
        // run. A local monitor keeps this independent of the input source.
        v.selectedRange = [v.string rangeOfString:@"正文😀"];
        bodyX = glyphPosition (v, v.selectedRange.location).x;
        REQUIRE (bodyX > v.textContainer.lineFragmentPadding + size);
        [v setValue:@(NSMaxRange (v.selectedRange)) forKey:@"anchor"];
        [v setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0) replacementRange:v.selectedRange];
        REQUIRE (v.hasMarkedText);
        [v setMarkedText:@"zhong" selectedRange:NSMakeRange (5, 0) replacementRange:v.markedRange];
        checkPreedit (v, step);
        REQUIRE (fabs (glyphPosition (v, v.markedRange.location).x - bodyX) < 1);
        {
          __block id monitor;
          monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) {
            // An offscreen test window can have number zero and no event.window.
            if (event.keyCode != 53 || (event.window != w && (event.window || event.windowNumber || w.windowNumber)))
              return event;
            [NSEvent removeMonitor:monitor];
            monitor = nil;
            [v insertText:@"" replacementRange:v.markedRange];
            return nil;
          }];
        }
        key (w, @"\033", 53, 0);
        break;
      case 9:
        REQUIRE (!v.hasMarkedText && !w.documentEdited);
        REQUIRE ([v.string isEqual:@"** Notes\n正文😀\n"]);
        REQUIRE (NSEqualRanges (v.selectedRange, [v.string rangeOfString:@"正文😀"]));
        REQUIRE ([[v valueForKey:@"anchor"] unsignedIntegerValue] == NSMaxRange (v.selectedRange));
        REQUIRE (fabs (glyphPosition (v, v.selectedRange.location).x - bodyX) < 1);
        NSLog (@"Escape restored the reversed selection, Chinese text and emoji");
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"正文"].location, 0);
        [v setMarkedText:[[NSAttributedString alloc] initWithString:@"zhong"]
           selectedRange:NSMakeRange (5, 0) replacementRange:v.selectedRange];
        checkPreedit (v, step);
        [w setContentSize:NSMakeSize (760, 550)];
        break;
      case 10:
        checkPreedit (v, step);
        REQUIRE (fabs (glyphPosition (v, v.markedRange.location).x - bodyX) < 1);
        {
          NSPoint before = [v firstRectForCharacterRange:v.markedRange actualRange:NULL].origin;
          NSPoint origin = w.frame.origin;
          [w setFrameOrigin:NSMakePoint (origin.x + 80, origin.y - 50)];
          NSPoint after = [v firstRectForCharacterRange:v.markedRange actualRange:NULL].origin;
          REQUIRE (fabs ((after.x - before.x) - (NSMinX (w.frame) - origin.x)) < 1);
          REQUIRE (fabs ((after.y - before.y) - (NSMinY (w.frame) - origin.y)) < 1);
        }
        REQUIRE (!w.documentEdited && term.window == w && !term.hasMarkedText);
        captureLayout (w, metal ? @"mixed-metal.png" : @"mixed-appkit.png");
        [v insertText:@"中" replacementRange:v.markedRange];
        break;
      case 11:
        if (!w.documentEdited || ![v.string containsString:@"中正文"]) return;
        REQUIRE (fabs (glyphPosition (v, [v.string rangeOfString:@"中正文"].location).x - bodyX) < 1);
        {
          NSRange caret = v.selectedRange;
          NSUInteger start = [v.string rangeOfString:@"Notes"].location;
          NSUInteger end = [v.string rangeOfString:@"文"].location;
          [NSApp postEvent:dragEvent (v, NSEventTypeLeftMouseUp, end) atStart:YES];
          [NSApp postEvent:dragEvent (v, NSEventTypeLeftMouseDragged, end) atStart:YES];
          [v mouseDown:dragEvent (v, NSEventTypeLeftMouseDown, start)];
          REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (start, end - start)));
          v.selectedRange = caret;
        }
        key (w, @"x", 7, ctrl);
        key (w, @"o", 31, 0);
        break;
      case 12:
        if (v != term) return;
        preedit = find (v, @"ChezTerminalInput");
        if (!preedit) return;
        [preedit setMarkedText:@"pending" selectedRange:NSMakeRange (7, 0)
             replacementRange:preedit.selectedRange];
        key (w, @"c", 8, ctrl);
        key (w, @"j", 38, ctrl);
        break;
      case 13:
        if (find (v, @"ChezTerminalInput")) return;
        REQUIRE (!preedit.superview && !preedit.string.length && ![term.string containsString:@"pending"]);
        key (w, @"c", 8, ctrl);
        key (w, @"k", 40, ctrl);
        break;
      case 14:
        preedit = find (v, @"ChezTerminalInput");
        if (!preedit) return;
        [preedit setMarkedText:@"pending" selectedRange:NSMakeRange (7, 0)
             replacementRange:preedit.selectedRange];
        key (w, @"x", 7, NSEventModifierFlagOption);
        break;
      case 15:
        if (!v.isFieldEditor) return;
        REQUIRE (!preedit.string.length && ![v.string containsString:@"pending"]);
        key (w, @"\033", 53, 0);
        break;
      case 16:
        if (v != term || !find (v, @"ChezTerminalInput")) return;
        REQUIRE (![v.string containsString:@"pending"]);
        NSLog (@"Terminal prefixes cancelled preedit before pane, mode and prompt changes");
        key (w, @"x", 7, ctrl);
        key (w, @"o", 31, 0);
        break;
      case 17:
        if (v == term) return;
        key (w, @"x", 7, 0);
        break;
      case 18:
        if (![v.string containsString:@"中x正文"]) return;
        REQUIRE (![term.string containsString:@"中x正文"]);
        key (w, @"s", 1, NSEventModifierFlagCommand);
        break;
      case 19:
        if (w.documentEdited) return;
        NSLog (@"Org and term pane composition, resize, zoom and focus passed");
        key (w, @"x", 7, ctrl);
        key (w, @"1", 18, 0);
        key (w, @"u", 32, ctrl);
        key (w, @"x", 7, NSEventModifierFlagOption);
        break;
      case 20:
        if (!v.isFieldEditor) return;
        [v insertText:@"term" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
        break;
      case 21:
        if (!find (v, @"ChezTerminalInput") || !v.string.length) return;
        REQUIRE (![v.string containsString:@"你好"]);
        term = v;
        // Cycle past the Org buffer to the first shell.
        key (w, @"]", 30, NSEventModifierFlagCommand);
        key (w, @"]", 30, NSEventModifierFlagCommand);
        break;
      case 22:
        if (![v.string containsString:@"你好"]) return;
        REQUIRE (v == term);
        preedit = find (v, @"ChezTerminalInput");
        REQUIRE (preedit);
        [preedit setMarkedText:@"pending" selectedRange:NSMakeRange (7, 0)
             replacementRange:preedit.selectedRange];
        key (w, @"]", 30, NSEventModifierFlagCommand);
        break;
      case 23:
        if ([v.string containsString:@"你好"] || !find (v, @"ChezTerminalInput")) return;
        REQUIRE (v == term && !preedit.superview && !preedit.string.length);
        REQUIRE (![v.string containsString:@"pending"] && ![find (v, @"ChezTerminalInput") hasMarkedText]);
        NSLog (@"Two PTYs reused one pane without sharing preedit");
        preedit = find (v, @"ChezTerminalInput");
        [preedit insertText:@"stty raw -echo; printf 'nav-%s\\r\\n' ready; dd bs=1 count=13 2>/dev/null | od -An -tx1 | tr -d '[:space:]'; stty sane\r"
           replacementRange:preedit.selectedRange];
        break;
      case 24:
        if (![v.string containsString:@"nav-ready"]) return;
        key (w, @"\uf702", 123, ctrl | NSEventModifierFlagFunction);
        key (w, @"\uf703", 124, NSEventModifierFlagShift | NSEventModifierFlagFunction);
        key (w, @"\033", 53, 0);
        break;
      default:
        if (![v.string containsString:@"1b5b313b35441b5b313b32431b"]) return;
        NSLog (@"Modified arrows and Escape reached the PTY");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
        return;
      }
    ++step;
  }];
}

// Optional manual benchmark. The driver supplies a disposable Git
// worktree with one open entry.c and all remaining paths under src*.
// Time observable controls, not presentation or the OS keyboard queue.
void
cf_ui_project (int paths, int rounds, double launch)
{
  if (paths < 2 || rounds < 1 || !getenv ("CHEZ_EDITOR_TEST_BACKGROUND")) exit (2);
  [NSTimer scheduledTimerWithTimeInterval:0.001 repeats:YES block:^(NSTimer *timer) {
    static int step, trial;
    static double start, list, filter, erase, cancelFilter, ready;
    static NSTextView *document;
    double now = NSProcessInfo.processInfo.systemUptime;
    if (now - (start ?: launch) > 30)
      { NSLog (@"Project picker timeout at step %d", step); exit (2); }
    NSWindow *w = document.window;
    if (!w)
      for (NSWindow *candidate in NSApp.windows)
        if ([candidate.firstResponder isKindOfClass:NSTextView.class] &&
            [candidate.title containsString:@"entry.c"])
          { w = candidate; document = (id)w.firstResponder; ready = now; break; }
    if (!w) return;
    NSView *mini = find (w.contentView, @"ChezMinibufferView");
    NSTextField *count = find (mini, @"ChezMinibufferCount");
    NSTextField *field = find (mini, @"ChezMinibuffer");
    NSButton *first = find (mini, @"ChezCandidate");
    NSEventModifierFlags ctrl = NSEventModifierFlagControl;
    switch (step)
      {
      case 0:
      case 5:
      case 8:
        if (mini || w.firstResponder != document) return;
        REQUIRE (!w.documentEdited && [w.title containsString:@"entry.c"]);
        start = now;
        key (w, @"x", 7, ctrl);
        key (w, @"p", 35, 0);
        key (w, @"f", 3, 0);
        break;
      case 1:
        if (count.integerValue != paths || !first) return;
        REQUIRE ([field.accessibilityLabel isEqual:@"Files"] && [first.title isEqual:@"entry.c"]);
        list = now - start;
        start = now;
        key (w, @"s", 1, 0);
        break;
      case 2:
        if (count.integerValue != paths - 1) return;
        REQUIRE ([field.stringValue isEqual:@"s"] && [first.title hasPrefix:@"src"]);
        filter = now - start;
        start = now;
        key (w, @"\177", 51, 0);
        break;
      case 3:
        if (count.integerValue != paths) return;
        REQUIRE (!field.stringValue.length && [first.title isEqual:@"entry.c"]);
        erase = now - start;
        // A different key forces an uncached filter. Queue C-g directly
        // behind it so the timer includes work blocking the input loop.
        key (w, @"e", 14, 0);
        start = NSProcessInfo.processInfo.systemUptime;
        key (w, @"g", 5, ctrl);
        break;
      case 4:
        if (mini || w.firstResponder != document) return;
        cancelFilter = now - start;
        break;
      case 6:
        if (!mini) return;
        REQUIRE (!first && [field.accessibilityLabel hasPrefix:@"Reading project files"]);
        if (![count.stringValue isEqual:@"…"]) return;
        start = now;
        key (w, @"g", 5, ctrl);
        break;
      case 7:
        if (mini || w.firstResponder != document) return;
        REQUIRE (!w.documentEdited && [w.title containsString:@"entry.c"]);
        printf ("PROJECT %d %.3f %.3f %.3f %.3f %.3f %.3f\n", ++trial, (ready - launch) * 1000,
                list * 1000, filter * 1000, erase * 1000, cancelFilter * 1000, (now - start) * 1000);
        fflush (stdout);
        step = trial == rounds ? 8 : 0;
        return;
      case 9:
        // Exercise the same picker with queued non-cancel keys. Neither
        // the scan nor a subsequent ranking pass may eat the next key.
        if (![count.stringValue isEqual:@"…"]) return;
        key (w, @"e", 14, 0);
        key (w, @"n", 45, 0);
        key (w, @"t", 17, 0);
        break;
      case 10:
        if (count.integerValue != 1) return;
        REQUIRE ([field.stringValue isEqual:@"ent"] && [first.title isEqual:@"entry.c"]);
        key (w, @"g", 5, ctrl);
        break;
      default:
        if (mini || w.firstResponder != document) return;
        REQUIRE (!w.documentEdited && [w.title containsString:@"entry.c"]);
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
        return;
      }
    ++step;
  }];
}

static BOOL
diredRowColors (NSTextView *v, BOOL composite, BOOL second)
{
  NSInteger width, height;
  NSData *frame = pixels (v, &width, &height, composite);
  if (!width || !height || frame.length != 4 * width * height) return NO;
  NSColor *paper = [v.backgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
  int rgb[] = {lround (paper.blueComponent * 255), lround (paper.greenComponent * 255),
               lround (paper.redComponent * 255)};
  for (int i = 0; i < 2; ++i)
    {
      NSRange label = [v.string rangeOfString:i ? @"b.txt" : @"a.txt"];
      if (!label.length) return NO;
      NSLayoutManager *layout = v.layoutManager;
      NSRange glyphs = [layout glyphRangeForCharacterRange:label actualCharacterRange:NULL];
      NSRect row = [layout lineFragmentRectForGlyphAtIndex:glyphs.location effectiveRange:NULL];
      NSInteger y = floor ((NSMidY (row) + v.textContainerOrigin.y - NSMinY (v.visibleRect))
                           * v.window.backingScaleFactor);
      if (y < 0 || y >= height) return NO;
      const unsigned char *pixel = (const unsigned char *)frame.bytes + 4 * (y * width + width * 3 / 4);
      int delta = abs (pixel[0] - rgb[0]) + abs (pixel[1] - rgb[1]) + abs (pixel[2] - rgb[2]);
      if (i == second ? delta < 35 : delta > 8) return NO;
    }
  return YES;
}

static void
checkDiredHighlight (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    if (++attempts > 60) { NSLog (@"Dired highlight timeout at %d", step); exit (2); }
    for (NSWindow *w in NSApp.windows)
      if ([w.firstResponder isKindOfClass:NSTextView.class])
        {
          NSTextView *v = (id)w.firstResponder;
          if (v.editable || ![v.string containsString:@"b.txt"]) continue;
          BOOL composite = !strcmp (getenv ("EMACS_COCOA_METAL") ?: "", "appkit");
          if (!diredRowColors (v, composite, step & 1)) return;
          if (step == 3)
            {
              NSLog (@"Dired current entry paints the whole row and follows n/p and clicks");
              exit (0);
            }
          if (step == 0) key (w, @"n", 45, 0);
          else if (step == 1) key (w, @"p", 35, 0);
          else
            {
              NSUInteger at = [v.string rangeOfString:@"b.txt"].location;
              [NSApp postEvent:dragEvent (v, NSEventTypeLeftMouseUp, at) atStart:YES];
              [v mouseDown:dragEvent (v, NSEventTypeLeftMouseDown, at)];
            }
          ++step;
          return;
        }
  }];
}

void
cf_ui_test (void)
{
  if (getenv ("CF_UI_DIRED")) { checkDiredHighlight (); return; }
  if (getenv ("CF_UI_EVIL")) { checkEvilReplace (); return; }
  if (getenv ("CF_UI_PREEDIT")) { checkOrgPreedit (); return; }
  if (getenv ("CF_UI_MIXED")) { checkMixedPanes (); return; }
  if (getenv ("CF_UI_EDIT")) { checkEditingUI (); return; }
  if (getenv ("CF_UI_SEQUENCE")) { checkSequenceUI (); return; }
  if (getenv ("CF_UI_COLORS")) { checkSourceColors (); return; }
  if (getenv ("CF_UI_ORG_COLORS")) { checkOrgColors (); return; }
  if (getenv ("CF_UI_LONG")) { checkLongTyping (); return; }
  if (getenv ("CF_UI_SOURCE")) { checkSourceUI (); return; }
  if (getenv ("CF_UI_ORG_EDIT")) { checkOrgEditingUI (); return; }
  if (getenv ("CF_UI_OUTLINE")) { checkOrgOutline (); return; }
  if (getenv ("CF_UI_LESSON")) { checkSchemeLesson (); return; }
  if (getenv ("CF_UI_CAPTURE")) { checkCaptureUI (); return; }
  if (getenv ("CF_UI_LSP")) { checkLanguageUI (); return; }
  [NSTimer scheduledTimerWithTimeInterval:0.18 repeats:YES block:^(NSTimer *timer) {
    static int step = -2, attempts;
    static NSTextView *pane;
    static NSWindow *original, *second;
    static NSUInteger anchor;
    static NSFont *fixed;
    static NSRect promptFrame;
    const NSEventModifierFlags ctrl = NSEventModifierFlagControl;
    const NSEventModifierFlags meta = NSEventModifierFlagOption;
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
    if (++attempts > 230) { NSLog (@"UI timeout at %d", step); exit (2); }
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if ([candidate.title hasSuffix:@"daily.org"] || find (candidate.contentView, @"ChezModeLine"))
        { w = candidate; break; }
    if (original) w = original;
    if (!w) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    if (step == -2)
      {
        if (![v isKindOfClass:NSTextView.class] || !ready (bar)) return;
        NSUInteger at = [v.string rangeOfString:@"[[file:folder/preview.png]]"].location;
        REQUIRE (at != NSNotFound && !w.documentEdited);
        NSImage *image = [v.textStorage attribute:@"CFOrgInline" atIndex:at effectiveRange:NULL];
        REQUIRE ([image isKindOfClass:NSImage.class] && image.size.width == 320);
        if (!ready (v)) return;
        static BOOL requested;
        NSUInteger math = [v.string rangeOfString:@"$E="].location;
        id formula = [v.textStorage attribute:@"CFOrgInline" atIndex:math effectiveRange:NULL];
        if (!requested) REQUIRE ([formula isEqual:@"E=mc²"]);
        if (NSProcessInfo.processInfo.environment[@"CHEZ_TEST_LATEX"])
          {
            if (!requested)
              {
                requested = YES;
                key (w, @"u", 32, ctrl);
                key (w, @"c", 8, ctrl);
                key (w, @"x", 7, ctrl);
                key (w, @"l", 37, ctrl);
                return;
              }
            if (![formula isKindOfClass:NSImage.class]) return;
            REQUIRE ([(NSImage *)formula size].width >= 20 && [(NSImage *)formula size].height >= 6);
            NSLog (@"Org typeset math preview passed");
          }
        capture (v, @"org-preview-metal.png");
        NSRect row = lineAt (v, @"#+AUTHOR", NO);
        REQUIRE (row.size.height >= image.size.height && row.size.height < image.size.height + 32);
        NSString *dir = NSProcessInfo.processInfo.environment[@"CHEZ_TEST_SNAPSHOT_DIR"];
        if (dir)
          {
            NSRect bounds = v.visibleRect;
            NSImage *snapshot = [NSImage imageWithSize:bounds.size flipped:YES drawingHandler:^BOOL(NSRect dst) {
              [v.backgroundColor setFill];
              NSRectFill (dst);
              NSPoint origin = v.textContainerOrigin;
              NSRange glyphs = [v.layoutManager glyphRangeForBoundingRect:NSOffsetRect (bounds, -origin.x, -origin.y)
                                                          inTextContainer:v.textContainer];
              [v.layoutManager drawGlyphsForGlyphRange:glyphs atPoint:origin];
              return YES;
            }];
            NSBitmapImageRep *buffer = [NSBitmapImageRep imageRepWithData:snapshot.TIFFRepresentation];
            NSData *png = [buffer representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            REQUIRE ([png writeToFile:[dir stringByAppendingPathComponent:@"org-preview.png"] atomically:YES]);
          }
        REQUIRE ([[v valueForKey:@"inlineHidden"] containsIndex:at + 1]);
        if (requested)
          {
            key (w, @"c", 8, ctrl);
            key (w, @"x", 7, ctrl);
            key (w, @"l", 37, ctrl);
          }
        for (int i = 0; i < 3; ++i) key (w, @"u", 32, ctrl);
        key (w, @"c", 8, ctrl);
        key (w, @"x", 7, ctrl);
        key (w, @"v", 9, ctrl);
        step++;
        return;
      }
    if (step == -1)
      {
        if (![v isKindOfClass:NSTextView.class] || !ready (bar)) return;
        static int previews;
        NSUInteger at = [v.string rangeOfString:@"[[file:folder/preview.png]]"].location;
        REQUIRE (at != NSNotFound && !w.documentEdited);
        id image = [v.textStorage attribute:@"CFOrgInline" atIndex:at effectiveRange:NULL];
        if ([image isKindOfClass:NSImage.class] != (previews == 1)) return;
        if (previews < 2)
          {
            // Verify preview toggling independently of the renderer.
            NSLog (@"Org previews %@", previews ? @"restored" : @"cleared");
            int count = previews++ ? 3 : 2;
            for (int i = 0; i < count; ++i) key (w, @"u", 32, ctrl);
            key (w, @"c", 8, ctrl);
            key (w, @"x", 7, ctrl);
            key (w, @"v", 9, ctrl);
            return;
          }
        if (!ready (v)) return;
        lineAt (v, @"First body", YES);
        lineAt (v, @"第二级", NO);
        lineAt (v, @"第三级", YES);
        NSUInteger child = [v.string rangeOfString:@"** 第二级"].location;
        CGFloat cell = v.defaultParagraphStyle.defaultTabInterval / 8;
        CGFloat left = glyphPosition (v, 0).x;
        CGFloat title = glyphPosition (v, child + 3).x;
        capture (v, @"org-startup.png");
        REQUIRE ([[v.textStorage attribute:@"CFOrgNumber" atIndex:child + 2 effectiveRange:NULL]
                   isEqual:@"1.1 "]);
        REQUIRE (fabs (title - left - 8 * cell) < 2);
        REQUIRE (hitsCharacter (v, child + 3));
        REQUIRE ([[v valueForKey:@"maskedStars"] containsIndex:child]);
        REQUIRE (![[v valueForKey:@"maskedStars"] containsIndex:child + 1]);
        REQUIRE (!w.documentEdited);
        for (int i = 0; i < 3; ++i) key (w, @"u", 32, ctrl);
        key (w, @"\t", 48, 0);
        step++;
        return;
      }
    if (!step)
      {
        if (![v isKindOfClass:NSTextView.class] || !ready (v) || !ready (bar)) return;
        NSUInteger body = [v.string rangeOfString:@"正文内容"].location;
        REQUIRE (fabs (glyphPosition (v, body).x - glyphPosition (v, 0).x
                       - v.defaultParagraphStyle.defaultTabInterval / 4) < 2);
        REQUIRE (hitsCharacter (v, body));
        NSUInteger link = [v.string rangeOfString:@"[[file:daily.org]"].location;
        REQUIRE ([[v valueForKey:@"inlineHidden"] containsIndex:link]);
        REQUIRE (![[v valueForKey:@"inlineHidden"] containsIndex:[v.string rangeOfString:@"返回文档"].location]);
        REQUIRE ([[v.textStorage attribute:@"CFOrgInline" atIndex:[v.string rangeOfString:@"\\alpha"].location
                             effectiveRange:NULL] isEqual:@"α"]);
        REQUIRE ([[v.textStorage attribute:@"CFOrgInline" atIndex:[v.string rangeOfString:@"2026-12-21"].location
                             effectiveRange:NULL] isEqual:@"12/21/26 Mon"]);
        capture (v, @"org-numbered.png");
        pane = v;
        fixed = [v valueForKey:@"fixedFace"];
        NSMenu *org = [NSApp.mainMenu itemWithTitle:@"Org"].submenu;
        REQUIRE ([org itemWithTitle:@"org-agenda"] && [org itemWithTitle:@"org-capture"]);
        REQUIRE ([[NSApp.mainMenu itemWithTitle:@"Project"].submenu itemWithTitle:@"Switch Project"]);
        NSFont *variable = [v valueForKey:@"variableFace"];
        REQUIRE (bar && !bar.editable && bar.string.length && !w.documentEdited);
        REQUIRE (w.titlebarAppearsTransparent && [w.backgroundColor isEqual:v.backgroundColor]);
        REQUIRE ([v.enclosingScrollView.contentView.backgroundColor isEqual:v.backgroundColor]);
        REQUIRE (v.enclosingScrollView.verticalScrollElasticity == NSScrollElasticityNone);
        REQUIRE ([[bar valueForKey:@"metalMetrics"][@"height"] integerValue] <= 32 * w.backingScaleFactor);
        REQUIRE ([bar.string containsString:@"daily.org"] && hasInk (bar, @"daily.org", v.textColor));
        if ([NSFont fontWithName:@"IBM Plex Mono" size:17])
          REQUIRE ([fixed.familyName isEqual:@"IBM Plex Mono"]);
        REQUIRE ([variable isEqual:fixed]);
        for (NSFont *face in @[fixed, variable])
          {
            REQUIRE (![face.fontName containsString:@"Medium"]);
            CTFontRef han = CTFontCreateForString ((__bridge CTFontRef)face, CFSTR ("中文"), CFRangeMake (0, 2));
            REQUIRE (han);
            NSString *name = CFBridgingRelease (CTFontCopyPostScriptName (han));
            CFRelease (han);
            if ([NSFont fontWithName:@"PingFangSC-Regular" size:17])
              REQUIRE ([name isEqual:@"PingFangSC-Regular"]);
          }
        NSMutableSet *colors = [NSMutableSet set];
        for (NSString *token in @[@"Review 本周", @"第二级", @"第三级", @"Next", @"Details",
                                  @"Implementation", @"Review\n", @"Finish"])
          {
            NSColor *ink = attribute (v, token, NSForegroundColorAttributeName);
            REQUIRE (ink && (traits (v, token) & NSBoldFontMask));
            REQUIRE (hasInk (v, token, ink));
            [colors addObject:ink];
          }
        REQUIRE (colors.count == 8);
        for (NSString *token in @[@"#+TITLE", @"一周计划", @":work:", @":tag:", @":PROPERTIES:",
                                  @":CUSTOM_ID:", @"weekly", @"SCHEDULED:", @"<2026", @"literal", @"code~"])
          REQUIRE (attribute (v, token, NSForegroundColorAttributeName)
                   && hasInk (v, token, attribute (v, token, NSForegroundColorAttributeName)));
        REQUIRE (traits (v, @"bold") & NSBoldFontMask);
        REQUIRE (traits (v, @"italic") & NSItalicFontMask);
        REQUIRE (!(traits (v, @"First body") & (NSBoldFontMask | NSItalicFontMask)));
        REQUIRE (hasInk (v, @"正文内容", v.textColor) && hasInk (v, @"First body", v.textColor));
        REQUIRE (attribute (v, @"strike", NSStrikethroughStyleAttributeName));
        REQUIRE (attribute (v, @"underlined", NSUnderlineStyleAttributeName));
        REQUIRE (attribute (v, @"返回文档", NSUnderlineStyleAttributeName));
        NSDictionary *stats = [v valueForKey:@"metalMetrics"];
        NSLog (@"Org pane %@", stats);
        REQUIRE ([stats[@"decorations"] integerValue] >= 3);
        REQUIRE ([stats[@"outlineGlyphs"] integerValue] > 100);
        REQUIRE ([stats[@"bitmapGlyphs"] integerValue] >= 2);
        REQUIRE ([stats[@"lastResortGlyphs"] isEqual:@0]);
        for (NSString *symbol in @[@"▸", @"▾", @"…", @"⌘", @"⌥", @"⇧", @"→", @"✓"])
          REQUIRE (hasInk (v, symbol, attribute (v, symbol, NSForegroundColorAttributeName) ?: v.textColor));
        REQUIRE (!attribute (v, @"Remote end", NSForegroundColorAttributeName));
        capture (v, @"org.png");
        capture (bar, @"line.png");
        v.selectedRange = [v.string rangeOfString:@"Notes"];
      }
    else if (step == 1)
      {
        REQUIRE ([[[v valueForKey:@"metalMetrics"] objectForKey:@"backgrounds"] integerValue] > 0);
        capture (v, @"selection.png");
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"f", 3, NSEventModifierFlagControl);
      }
    else if (step == 2 || step == 3)
      {
        NSView *mini = find (w.contentView, @"ChezMinibufferView");
        if (!mini || !ready (mini)) return;
        NSTextField *field = find (mini, @"ChezMinibuffer");
        NSButton *row = find (mini, @"ChezCandidate");
        REQUIRE (v.isFieldEditor && field.currentEditor == v);
        REQUIRE ([field.font.familyName isEqual:fixed.familyName]);
        REQUIRE ([v.font.familyName isEqual:fixed.familyName]);
        NSTextField *prompt = [mini valueForKey:@"prompt"];
        REQUIRE ([prompt.font isEqual:field.font]);
        if (step == 2) promptFrame = prompt.frame;
        else
          {
            REQUIRE (NSEqualRects (promptFrame, prompt.frame));
            REQUIRE ([v.string isEqualToString:@"daily"]);
            NSLayoutManager *manager = v.layoutManager;
            [manager ensureLayoutForTextContainer:v.textContainer];
            NSRect line = [manager lineFragmentRectForGlyphAtIndex:0 effectiveRange:NULL];
            NSPoint glyph = [manager locationForGlyphAtIndex:0];
            glyph.y += NSMinY (line) + v.textContainerOrigin.y;
            CGFloat baseline = NSMinY (prompt.frame) + prompt.lastBaselineOffsetFromBottom;
            CGFloat delta = fabs ([mini convertPoint:glyph fromView:v].y - baseline) * w.backingScaleFactor;
            NSLog (@"Find file baseline difference: %g backing pixels", delta);
            REQUIRE (delta <= 1);
          }
        REQUIRE (row.attributedTitle.length > 0);
        NSFont *face = [row.attributedTitle attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
        REQUIRE ([face.familyName isEqual:fixed.familyName] && face.pointSize == fixed.pointSize);
        capture (mini, step == 2 ? @"find.png" : @"filtered.png");
        if (step == 2) [v insertText:@"daily" replacementRange:v.selectedRange];
        else key (w, @"g", 5, NSEventModifierFlagControl);
      }
    else if (step == 4)
      {
        REQUIRE (v == pane);
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"d", 2, 0);
      }
    else if (step == 5)
      {
        if (!v.isFieldEditor) return;
        key (w, @"\r", 36, 0);
      }
    else if (step == 6)
      {
        if (v != pane || v.editable || ![v.string containsString:@"daily.org"] || !ready (v)) return;
        REQUIRE ([v.string containsString:@"folder"] && [v.string containsString:@"项目讨论材料"]);
        capture (v, @"dired.png");
        [w setContentSize:NSMakeSize (498, 468)];
      }
    else if (step == 7)
      {
        if (!ready (v)) return;
        REQUIRE ([v.string containsString:@"项目讨论材料"] && !v.editable);
        capture (v, @"compact.png");
        key (w, @"q", 12, 0);
      }
    else if (step == 8)
      {
        REQUIRE (v == pane && !w.documentEdited && [v.string hasPrefix:@"#+TITLE:"]);
        [v scrollRangeToVisible:[v.string rangeOfString:@"Remote end :far:\nFar body\n\n\n* Peer heading\nAnother body"]];
      }
    else if (step == 9)
      {
        NSColor *ink = attribute (v, @"Remote end", NSForegroundColorAttributeName);
        if (!ink || !ready (v) || !hasInk (v, @"Remote end", ink)) return;
        REQUIRE (hasInk (v, @"Far body", v.textColor) && hasInk (v, @"Another body", v.textColor));
        REQUIRE (traits (v, @"Review 本周") & NSBoldFontMask);
        REQUIRE (attribute (v, @"Review 本周", NSForegroundColorAttributeName));
        REQUIRE (v.selectedRange.location < 1024 && !w.documentEdited);
        capture (v, @"scroll.png");
        [v scrollPoint:NSZeroPoint];
        v.selectedRange = NSMakeRange (4, 0);
      }
    else if (step == 10 || step == 11)
      {
        if (step == 11) REQUIRE ([bar.string containsString:@"1:4"] && [bar.string containsString:@"1 selected"]);
        key (w, @"\uf702", 123, NSEventModifierFlagShift | NSEventModifierFlagFunction);
      }
    else if (step == 12)
      {
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (2, 2)));
        REQUIRE ([bar.string containsString:@"1:3"] && [bar.string containsString:@"2 selected"]);
        [w setContentSize:NSMakeSize (860, 600)];
        key (w, @"c", 8, NSEventModifierFlagControl);
        key (w, @";", 41, 0);
        key (w, @"n", 45, 0);
      }
    else if (step == 13)
      {
        NSRulerView *ruler = v.enclosingScrollView.verticalRulerView;
        if (!ruler || !ready (ruler)) return;
        NSFont *body = [v valueForKey:@"fixedFace"];
        REQUIRE ([[ruler valueForKey:@"labelFont"] isEqual:body]);
        REQUIRE ([(NSFont *)[ruler valueForKey:@"currentFont"] pointSize] == body.pointSize);
        REQUIRE ([[ruler valueForKey:@"metalMetrics"][@"outlineGlyphs"] integerValue] > 16);
        capture (ruler, @"numbers.png");
        key (w, @"c", 8, NSEventModifierFlagControl);
        key (w, @";", 41, 0);
        key (w, @"b", 11, 0);
      }
    else if (step == 14 || step == 15)
      {
        static __weak NSTextView *tree;
        NSTextView *side = find (w.contentView, @"ChezSidebar");
        if (!side || !ready (side)) return;
        REQUIRE (v == pane && !side.acceptsFirstResponder);
        if (step == 14)
          {
            REQUIRE ([side.string hasPrefix:@"Files "] && [side.string containsString:@"folder/"]);
            REQUIRE (attribute (side, @"daily.org", NSBackgroundColorAttributeName));
            tree = side;
            capture (side, @"sidebar.png");
            id folder = side.accessibilityChildren[1];
            REQUIRE ([[folder accessibilityLabel] hasSuffix:@"folder/"]
                     && [[folder accessibilityHelp] hasSuffix:@"/folder"] && [folder accessibilityPerformPress]);
          }
        else
          {
            static BOOL requestedReveal, requestedRefresh;
            static CGFloat fileY;
            if (![side.string containsString:@"preview.png"]) return;
            REQUIRE (side == tree && [side.string containsString:@"daily.org"]);
            NSRect row = lineAt (side, @"daily.org", NO);
            row.origin.y += side.textContainerOrigin.y;
            if (!requestedReveal)
              {
                REQUIRE (!NSIntersectsRect (side.visibleRect, row));
                key (w, @"c", 8, NSEventModifierFlagControl);
                key (w, @";", 41, 0);
                key (w, @"l", 37, 0);
                requestedReveal = YES;
                return;
              }
            if (!NSIntersectsRect (side.visibleRect, row)) return;
            REQUIRE (attribute (side, @"daily.org", NSBackgroundColorAttributeName));
            if (!requestedRefresh)
              {
                fileY = NSMinY (row) - NSMinY (side.visibleRect);
                NSString *folder = [side.accessibilityChildren[1] accessibilityHelp];
                REQUIRE ([@"" writeToFile:[folder stringByAppendingPathComponent:@"row-00.txt"]
                    atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
                key (w, @"c", 8, NSEventModifierFlagControl);
                key (w, @";", 41, 0);
                key (w, @"r", 15, 0);
                requestedRefresh = YES;
                return;
              }
            if (![side.string containsString:@"row-00.txt"]) return;
            CGFloat restoredY = NSMinY (row) - NSMinY (side.visibleRect);
            if (fabs (restoredY - fileY) >= 2)
              NSLog (@"Sidebar file row moved from %.1f to %.1f", fileY, restoredY);
            REQUIRE (fabs (restoredY - fileY) < 2);
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @";", 41, 0);
            key (w, @"b", 11, 0);
          }
      }
    else if (step == 16)
      {
        REQUIRE (!find (w.contentView, @"ChezSidebar"));
        key (w, @"W", 13, NSEventModifierFlagCommand | NSEventModifierFlagShift);
      }
    else if (step == 17)
      {
        if (v.editable || ![v.string hasPrefix:@"Workbench\n"]) return;
        REQUIRE ([v.string containsString:@"Actions\n"]
                 && [v.string containsString:@"Recent Files\n"]
                 && [v.string containsString:@"Projects\n"]);
        NSFont *heading = [v.textStorage attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
        REQUIRE (heading.pointSize > [(NSFont *)[v valueForKey:@"variableFace"] pointSize]);
        NSUInteger action = [v.string rangeOfString:@"Agenda"].location;
        REQUIRE (action != NSNotFound);
        REQUIRE ([v.textStorage attribute:@"CFWorkbenchLink" atIndex:action effectiveRange:NULL]);
        REQUIRE ([v.layoutManager temporaryAttributesAtCharacterIndex:action
                                                       effectiveRange:NULL][NSBackgroundColorAttributeName]);
        capture (v, @"workbench.png");
        key (w, @"q", 12, 0);
      }
    else if (step == 18)
      {
        if (!v.editable) return;
        REQUIRE (v == pane && !w.documentEdited && NSEqualRanges (v.selectedRange, NSMakeRange (2, 2)));
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"😀"].location, 0);
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"=", 24, 0);
      }
    else if (step == 19)
      {
        NSLog (@"Character at point %@", bar.string);
        REQUIRE ([bar.string containsString:@"U+1F600"] && [bar.string containsString:@"Emoji"]);
        REQUIRE ([bar.string containsString:@" pt "] && [bar.string containsString:@"pitch"]);
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"* TODO"].location, 0);
      }
    else if (step == 20 || step == 21 || step == 22 || step == 23)
      {
        BOOL folded = step == 21;
        BOOL children = step == 22;
        NSRect head = lineAt (v, @"Review 本周", NO);
        NSRect body = lineAt (v, @"First body", folded);
        REQUIRE (!w.documentEdited && NSMinY (body) == (folded ? NSMinY (head) : NSMaxY (head)));
        if (!folded) REQUIRE (hasInk (v, @"First body", v.textColor) && hasInk (v, @"正文内容", v.textColor));
        if (folded || children)
          {
            REQUIRE (!attribute (v, @"返回文档", NSUnderlineStyleAttributeName));
            REQUIRE (!attribute (v, @"strike", NSStrikethroughStyleAttributeName));
            NSRect peer = lineAt (v, @"Peer heading", NO);
            NSRect prev = folded ? head : lineAt (v, @"Remote end", NO);
            REQUIRE (oneSeparator (v, prev, peer));
            REQUIRE (hasInk (v, @"Peer heading", attribute (v, @"Peer heading", NSForegroundColorAttributeName)));
            REQUIRE (hasInk (v, @"Another body", v.textColor));
            if (children) REQUIRE (NSMinY (lineAt (v, @"Far body", YES)) == NSMinY (prev));
            if (folded)
              {
                static int move;
                NSUInteger next = [v.string rangeOfString:@"* Peer heading"].location;
                if (move == 1 || move == 3) REQUIRE (v.selectedRange.location == next - 1);
                if (move == 2) REQUIRE (v.selectedRange.location == next);
                if (move < 4)
                  {
                    BOOL down = move++ < 2;
                    key (w, down ? @"\uf701" : @"\uf700", down ? 125 : 126, NSEventModifierFlagFunction);
                    return;
                  }
                REQUIRE (v.selectedRange.location == [v.string rangeOfString:@"* TODO"].location);
                NSRulerView *ruler = v.enclosingScrollView.verticalRulerView;
                capture (ruler, @"fold-numbers.png");
                REQUIRE (!longLabel (ruler, v, head) && longLabel (ruler, v, peer));
              }
            capture (v, folded ? @"fold.png" : @"children.png");
          }
        else REQUIRE (attribute (v, @"返回文档", NSUnderlineStyleAttributeName));
        if (step < 23) key (w, @"\t", 48, 0);
        else [v setNeedsDisplayInRect:NSMakeRect (15, 15, 50, 9)];
      }
    else if (step == 24)
      {
        REQUIRE (hasInk (v, @"First body", v.textColor) && hasInk (v, @"正文内容", v.textColor));
        key (w, @"\t", 48, 0);
      }
    else if (step == 25 || step == 29)
      {
        REQUIRE (v == pane && !w.documentEdited);
        if (step == 25) REQUIRE (oneSeparator (v, lineAt (v, @"Review 本周", NO), lineAt (v, @"Peer heading", NO)));
        else REQUIRE (!v.string.length && [bar.string containsString:@"cpp"]);
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"b", 11, 0);
      }
    else if (step == 26 || step == 28 || step == 30 || step == 32 || step == 34 || step == 36)
      {
        if (!v.isFieldEditor) return;
        NSString *answer = step == 26 ? @"计划 draft.org" : step == 28 ? @"c++-mode" :
          step == 30 ? @"" : step == 32 ? @"org-show-all" : step == 34 ? @"text-mode" : @"org-mode";
        if (answer.length) [v insertText:answer replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 27 || step == 31 || step == 33 || step == 35)
      {
        REQUIRE (v == pane && !w.documentEdited);
        if (step == 27)
          {
            REQUIRE ([w.title isEqual:@"计划 draft.org"] && !v.string.length);
            REQUIRE ([bar.string containsString:@"fundamental"]);
          }
        else if (step == 31)
          {
            static int visit;
            // Workbench remains in the cycle after q. Traverse each
            // buffer in both directions and check its restored mode.
            if (visit > 0 && visit < 6)
              {
                if (visit == 1 || visit == 5)
                  REQUIRE (!v.editable && [bar.string containsString:@"dired"]);
                else if (visit == 2 || visit == 4)
                  REQUIRE (!v.editable && [w.title isEqual:@"*Workbench*"]
                           && [v.string hasPrefix:@"Workbench\n"]);
                else
                  REQUIRE (v.editable && [w.title isEqual:@"计划 draft.org"] && [bar.string containsString:@"cpp"]);
                BOOL forward = visit++ < 3;
                key (w, @"x", 7, NSEventModifierFlagControl);
                key (w, forward ? @"\uf703" : @"\uf702", forward ? 124 : 123, NSEventModifierFlagFunction);
                return;
              }
            REQUIRE ([w.title hasSuffix:@"daily.org"]);
            lineAt (v, @"First body", YES);
            REQUIRE (oneSeparator (v, lineAt (v, @"Review 本周", NO), lineAt (v, @"Peer heading", NO)));
            REQUIRE (hasInk (v, @"Another body", v.textColor));
            if (visit == 0)
              {
                ++visit;
                key (w, @"x", 7, NSEventModifierFlagControl);
                key (w, @"\uf703", 124, NSEventModifierFlagFunction);
                return;
              }
          }
        else
          {
            REQUIRE (hasInk (v, @"First body", v.textColor) && hasInk (v, @"正文内容", v.textColor));
            if (step == 35)
              {
                REQUIRE (!(traits (v, @"Review 本周") & NSBoldFontMask));
                REQUIRE (!attribute (v, @"Review 本周", NSForegroundColorAttributeName));
              }
          }
        key (w, @"x", 7, NSEventModifierFlagOption);
      }
    else if (step == 37 || step == 45)
      {
        REQUIRE (v == pane && !w.documentEdited);
        if (step == 37)
          {
            REQUIRE ([bar.string containsString:@"org"]);
            // Re-entering Org reapplies the file setting, even after
            // manually disabling the inline image before switching modes.
            static BOOL toggled;
            if (!toggled)
              {
                REQUIRE ([[v valueForKey:@"inlinePictures"] count] > 0);
                for (int i = 0; i < 3; ++i) key (w, @"u", 32, ctrl);
                key (w, @"c", 8, ctrl);
                key (w, @"x", 7, ctrl);
                key (w, @"v", 9, ctrl);
                toggled = YES;
                return;
              }
            if (!ready (v)) return;
            REQUIRE (traits (v, @"Review 本周") & NSBoldFontMask);
            REQUIRE (hasInk (v, @"First body", v.textColor) && hasInk (v, @"正文内容", v.textColor));
          }
        else REQUIRE (!v.string.length);
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"b", 11, 0);
      }
    else if (step == 38 || step == 46)
      {
        if (!v.isFieldEditor) return;
        if (step == 38) [v insertText:@"计划 draft.org" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 39)
      {
        REQUIRE (v == pane && [bar.string containsString:@"cpp"] && !v.string.length);
        [v insertText:@"int f() {\nreturn 1;\n}" replacementRange:v.selectedRange];
      }
    else if (step == 40)
      {
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"return"].location, 0);
        key (w, @"\t", 48, 0);
      }
    else if (step == 41)
      {
        REQUIRE ([v.string isEqualToString:@"int f() {\n  return 1;\n}"]);
        REQUIRE (hasInk (v, @"return", attribute (v, @"return", NSForegroundColorAttributeName)));
        key (w, @";", 41, NSEventModifierFlagOption);
      }
    else if (step >= 42 && step <= 44)
      {
        if (step == 42) REQUIRE ([v.string containsString:@" // \n"]);
        key (w, @"z", 6, NSEventModifierFlagCommand);
      }
    else if (step == 47)
      {
        REQUIRE (v == pane && [bar.string containsString:@"org"]);
        v.selectedRange = NSMakeRange (NSMaxRange ([v.string rangeOfString:@":work:计划:"]), 0);
        key (w, @"\r", 36, 0);
      }
    else if (step == 48)
      {
        REQUIRE ([v.string containsString:@":work:计划:\n\n正文内容"]);
        NSFont *foreign = [NSFont systemFontOfSize:23];
        NSDictionary *attrs = @{NSFontAttributeName:foreign, NSUnderlineStyleAttributeName:@1};
        NSAttributedString *marked = [[NSAttributedString alloc] initWithString:@"xin" attributes:attrs];
        NSRange here = v.selectedRange;
        CGFloat nextLine = NSMinY (lineAt (v, @"正文内容", NO));
        [v setMarkedText:marked selectedRange:NSMakeRange (3, 0) replacementRange:here];
        REQUIRE (v.hasMarkedText);
        NSFont *preedit = [v.textStorage attribute:NSFontAttributeName atIndex:here.location effectiveRange:NULL];
        REQUIRE ([preedit.fontName isEqual:fixed.fontName]);
        REQUIRE (NSMinY (lineAt (v, @"正文内容", NO)) == nextLine);
        NSUInteger glyph = [v.layoutManager glyphIndexForCharacterAtIndex:here.location];
        CGFloat baseline = [v.layoutManager locationForGlyphAtIndex:glyph].y;
        [v setMarkedText:@"新增" selectedRange:NSMakeRange (2, 0) replacementRange:v.markedRange];
        REQUIRE (v.hasMarkedText && NSMinY (lineAt (v, @"正文内容", NO)) == nextLine);
        REQUIRE ([v.layoutManager locationForGlyphAtIndex:glyph].y == baseline);
        NSAttributedString *commit = [[NSAttributedString alloc] initWithString:@"新增正文 New"
                                                                      attributes:attrs];
        [v insertText:commit replacementRange:v.markedRange];
        REQUIRE (!v.hasMarkedText);
        REQUIRE (NSMinY (lineAt (v, @"正文内容", NO)) == nextLine);
        REQUIRE ([v.layoutManager locationForGlyphAtIndex:glyph].y == baseline);
        [v insertText:@" paragraph" replacementRange:v.selectedRange];
      }
    else if (step == 49)
      {
        REQUIRE ([v.string containsString:@":work:计划:\n新增正文 New paragraph\n正文内容"]);
        REQUIRE (traits (v, @"Review 本周") & NSBoldFontMask);
        REQUIRE (!(traits (v, @"New paragraph") & (NSBoldFontMask | NSItalicFontMask)));
        NSRange english = [v.string rangeOfString:@"New paragraph"];
        for (NSUInteger i = english.location; i < NSMaxRange (english); ++i)
          {
            NSFont *font = [v.textStorage attribute:NSFontAttributeName atIndex:i effectiveRange:NULL];
            REQUIRE ([font.fontName isEqual:fixed.fontName] && font.pointSize == fixed.pointSize);
          }
        REQUIRE (!attribute (v, @"新增正文", NSForegroundColorAttributeName));
        REQUIRE (hasInk (v, @"新增正文", v.textColor) && hasInk (v, @"New paragraph", v.textColor));
        REQUIRE (NSMaxY (lineAt (v, @"Review 本周", NO)) == NSMinY (lineAt (v, @"新增正文", NO)));
        REQUIRE (NSMaxY (lineAt (v, @"新增正文", NO)) == NSMinY (lineAt (v, @"First body", NO)));
        capture (v, @"new-body.png");
        key (w, @"z", 6, NSEventModifierFlagCommand);
      }
    else if (step == 50 && w.documentEdited)
      {
        REQUIRE ([v.string containsString:@":work:计划:\n\n正文内容"]);
        key (w, @"z", 6, NSEventModifierFlagCommand);
      }
    else if (step <= 51)
      {
        REQUIRE (v == pane && !w.documentEdited && [v.string containsString:@":work:计划:\n正文内容"]);
        REQUIRE (hasInk (v, @"First body", v.textColor) && hasInk (v, @"正文内容", v.textColor));
        [v scrollRangeToVisible:[v.string rangeOfString:@"Remote end :far:\nFar body"]];
        step = 51;
      }
    else if (step == 52)
      {
        NSColor *ink = attribute (v, @"Remote end", NSForegroundColorAttributeName);
        if (!ink || !ready (v) || !hasInk (v, @"Remote end", ink)) return;
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"** Remote end"].location, 2);
      }
    else if (step == 53)
      {
        REQUIRE ([[v.string substringWithRange:v.selectedRange] isEqualToString:@"**"]);
        [v insertText:@"普通" replacementRange:v.selectedRange];
      }
    else if (step == 54)
      {
        REQUIRE (w.documentEdited && [v.string containsString:@"普通 Remote end"]);
        REQUIRE (!(traits (v, @"Remote end") & NSBoldFontMask));
        REQUIRE (!attribute (v, @"Remote end", NSForegroundColorAttributeName));
        REQUIRE (hasInk (v, @"普通 Remote end", v.textColor) && hasInk (v, @"Far body", v.textColor));
        REQUIRE (traits (v, @"Review 本周") & NSBoldFontMask);
        key (w, @"z", 6, NSEventModifierFlagCommand);
      }
    else if (step == 55)
      {
        REQUIRE (v == pane && !w.documentEdited && [v.string containsString:@"** Remote end"]);
        REQUIRE (v.selectedRange.location == [v.string rangeOfString:@"** Remote end"].location);
        REQUIRE (traits (v, @"Remote end") & NSBoldFontMask);
        REQUIRE (hasInk (v, @"Remote end", attribute (v, @"Remote end", NSForegroundColorAttributeName)));
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"b", 11, 0);
      }
    else if (step == 56)
      {
        if (!v.isFieldEditor) return;
        [v insertText:@"draft" replacementRange:v.selectedRange];
        key (w, @"j", 38, NSEventModifierFlagControl);
      }
    else if (step == 57)
      {
        REQUIRE (v == pane && !v.string.length && !w.documentEdited);
        REQUIRE ([w.title isEqualToString:@"draft"] && [bar.string containsString:@"fundamental"]);
        // Direct English commits from an IME need not have a marked phase.
        [v insertText:@"one two three\n你好" replacementRange:v.selectedRange];
        NSMutableDictionary *foreign = [v.typingAttributes mutableCopy];
        foreign[NSFontAttributeName] = [NSFont systemFontOfSize:23];
        v.typingAttributes = foreign;
        REQUIRE ([v.typingAttributes[NSFontAttributeName] isEqual:[v valueForKey:@"fixedFace"]]);
        [v insertText:[[NSAttributedString alloc] initWithString:@"abc" attributes:foreign]
           replacementRange:v.selectedRange];
        [v insertText:@"\n12345678\n" replacementRange:v.selectedRange];
      }
    else if (step == 58)
      {
        REQUIRE (w.documentEdited && v.selectedRange.location == v.string.length);
        NSRange english = [v.string rangeOfString:@"abc"];
        REQUIRE (english.length == 3);
        NSFont *body = [v valueForKey:@"fixedFace"];
        for (NSUInteger i = english.location; i < NSMaxRange (english); ++i)
          {
            NSFont *font = [v.textStorage attribute:NSFontAttributeName atIndex:i effectiveRange:NULL];
            REQUIRE ([font.fontName isEqual:body.fontName] && font.pointSize == body.pointSize);
          }
        key (w, @"<", 43, meta | NSEventModifierFlagShift);
      }
    else if (step == 59)
      {
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (0, 0)));
        key (w, @"u", 32, ctrl);
        key (w, @"3", 20, 0);
        key (w, @"f", 3, ctrl);
      }
    else if (step == 60)
      {
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (3, 0)));
        key (w, @"s", 1, ctrl);
      }
    else if (step == 61 || step == 64)
      {
        if (!v.isFieldEditor) return;
        [v insertText:step == 61 ? @"two" : @"one" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 62)
      {
        NSLog (@"Search accepted: %@ %@ %@", v.class, NSStringFromRange (v.selectedRange), bar.string);
        REQUIRE (v == pane && NSEqualRanges (v.selectedRange, NSMakeRange (7, 0)));
        key (w, @"z", 6, 0);
      }
    else if (step == 63)
      {
        REQUIRE ([v.string hasPrefix:@"one twoz three"]);
        key (w, @"z", 6, cmd);
        key (w, @"r", 15, ctrl);
      }
    else if (step == 65)
      {
        REQUIRE (v == pane && [v.string hasPrefix:@"one two three"]);
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (0, 0)));
        key (w, @"f", 3, meta);
        key (w, @"f", 3, meta);
        key (w, @"b", 11, meta);
      }
    else if (step == 66)
      {
        REQUIRE (NSEqualRanges (v.selectedRange, NSMakeRange (4, 0)));
        key (w, @"(", 25, NSEventModifierFlagShift);
        key (w, @")", 29, NSEventModifierFlagShift);
      }
    else if (step == 67)
      {
        REQUIRE ([v.string hasPrefix:@"one ()two"] && v.selectedRange.location == 6);
        key (w, @"z", 6, cmd);
        key (w, @"q", 12, ctrl);
      }
    else if (step == 68)
      {
        if (!v.isFieldEditor) return;
        key (w, @"\t", 48, 0);
      }
    else if (step == 69)
      {
        REQUIRE (v == pane && [v.string hasPrefix:@"one \ttwo"]);
        key (w, @"z", 6, cmd);
        key (w, @">", 47, meta | NSEventModifierFlagShift);
      }
    else if (step == 70)
      {
        REQUIRE (v.selectedRange.location == v.string.length && [v.string hasPrefix:@"one two"]);
        key (w, @"a", 0, 0);
        key (w, @"b", 11, 0);
        key (w, @"c", 8, 0);
      }
    else if (step == 71)
      {
        REQUIRE ([v.string hasSuffix:@"\nabc"]);
        key (w, @"z", 6, cmd);
      }
    else if (step == 72)
      {
        REQUIRE ([v.string hasSuffix:@"12345678\n"]);
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"你好"].location + 2, 0);
      }
    else if (step == 73) key (w, @"n", 45, ctrl);
    else if (step == 74)
      {
        NSUInteger source = [v.string rangeOfString:@"你好"].location + 2;
        NSUInteger dest = v.selectedRange.location;
        CGFloat goal = glyphPosition (v, source).x;
        REQUIRE (NSLocationInRange (dest, [v.string rangeOfString:@"12345678"]));
        REQUIRE (glyphPosition (v, dest).x <= goal + .02 && glyphPosition (v, dest + 1).x > goal);
        key (w, @"p", 35, ctrl);
      }
    else if (step == 75)
      {
        REQUIRE (v.selectedRange.location == [v.string rangeOfString:@"你好"].location + 2);
        NSString *words = [@"word " stringByPaddingToLength:500 withString:@"word " startingAtIndex:0];
        [v insertText:[@"\tq\n123456789\n" stringByAppendingString:words]
           replacementRange:NSMakeRange (0, v.string.length)];
      }
    else if (step == 76)
      {
        REQUIRE ([v.string hasPrefix:@"\tq\n123456789\nword "]);
        v.selectedRange = NSMakeRange (1, 0);
      }
    else if (step == 77) key (w, @"n", 45, ctrl);
    else if (step == 78)
      {
        REQUIRE (v.selectedRange.location == 11);
        v.selectedRange = NSMakeRange (15, 0);
      }
    else if (step == 79) key (w, @"n", 45, ctrl);
    else if (step == 80)
      {
        NSPoint start = glyphPosition (v, 15);
        REQUIRE (v.selectedRange.location < v.string.length);
        NSPoint end = glyphPosition (v, v.selectedRange.location);
        REQUIRE (end.y > start.y && fabs (end.x - start.x) < 1);
        key (w, @"p", 35, ctrl);
      }
    else if (step == 81)
      {
        REQUIRE (v.selectedRange.location == 15);
        key (w, @"z", 6, cmd);
      }
    else if (step == 82)
      {
        REQUIRE ([v.string hasPrefix:@"one two three\n你好abc\n"]);
        key (w, @"z", 6, cmd);
      }
    else if (step == 83)
      {
        REQUIRE (!v.string.length && !w.documentEdited);
        key (w, @"u", 32, ctrl);
        key (w, @"3", 20, 0);
        key (w, @"\r", 36, 0);
      }
    else if (step == 84)
      {
        REQUIRE ([v.string isEqualToString:@"\n\n\n"]);
        key (w, @"z", 6, cmd);
      }
    else if (step == 85)
      {
        REQUIRE (!v.string.length && !w.documentEdited);
        key (w, @":", 41, meta | NSEventModifierFlagShift);
      }
    else if (step == 86)
      {
        if (!v.isFieldEditor) return;
        [v insertText:@"(begin (set-local! 'ns-option-modifier 'none) "
                       "(local-set-key! \"M-f\" 'beginning-of-buffer))"
           replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 87)
      {
        REQUIRE (v == pane && !v.string.length);
        textKey (w, @"≈", @"x", 7, meta);
        textKey (w, @"ß", @"s", 1, meta);
        textKey (w, @"©", @"g", 5, meta);
        textKey (w, @"ƒ", @"f", 3, meta);
      }
    else if (step == 88)
      {
        REQUIRE (v == pane && [v.string isEqualToString:@"≈ß©"] && !v.selectedRange.location);
        key (w, @"z", 6, cmd);
        key (w, @"c", 8, ctrl);
        key (w, @"z", 6, 0);
        key (w, @":", 41, NSEventModifierFlagShift);
      }
    else if (step == 89)
      {
        if (!v.isFieldEditor) return;
        [v insertText:@"(kill-local-variable! 'ns-option-modifier)" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 90)
      {
        REQUIRE (v == pane && !v.string.length && !w.documentEdited);
        textKey (w, @"≈", @"x", 7, meta | NX_DEVICERALTKEYMASK);
      }
    else if (step == 91)
      {
        if (!v.isFieldEditor) return;
        [v insertText:@"special-mode" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 92)
      {
        REQUIRE (v == pane && !v.editable && [bar.string containsString:@"special"]);
        key (w, @"x", 7, ctrl);
      }
    else if (step == 93 && !v.editable)
      {
        NSTextField *keys = find (w.contentView, @"ChezWhichKey");
        if (!keys) return;
        REQUIRE ([keys.stringValue containsString:@"C-x"] && v == pane);
        key (w, @"q", 12, ctrl);
        return;
      }
    else if (step == 93)
      {
        REQUIRE (v.editable && !find (w.contentView, @"ChezWhichKey"));
        key (w, @"x", 7, ctrl);
        key (w, @"q", 12, ctrl);
      }
    else if (step == 94)
      {
        REQUIRE (!v.editable && !w.documentEdited);
        key (w, @"q", 12, 0);
      }
    else if (step == 95)
      {
        REQUIRE (v == pane && v.editable && [w.title hasSuffix:@"daily.org"]);
        key (w, @"<", 43, meta | NSEventModifierFlagShift);
        key (w, @"s", 1, ctrl);
        key (w, @"\r", 36, 0);
      }
    else if (step == 96)
      {
        if (!v.isFieldEditor) return;
        [v insertText:@"First" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 97)
      {
        // Closing the native minibuffer can leave the responder unset
        // for one event-loop turn. Assert on the document once restored.
        if (!v || v.isFieldEditor || v != pane)
          {
            NSLog (@"Search responder pending: %@  %@", v.class, bar.string);
            return;
          }
        REQUIRE (!w.documentEdited);
        REQUIRE (v.selectedRange.location == NSMaxRange ([v.string rangeOfString:@"First"]));
        key (w, @"%", 23, meta | NSEventModifierFlagShift);
      }
    else if (step == 98 || step == 99)
      {
        if (!v.isFieldEditor) return;
        [v insertText:step == 98 ? @"body" : @"section" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 100 || step == 101)
      {
        if (!v.isFieldEditor) return;
        REQUIRE ([[pane.string substringWithRange:pane.selectedRange] isEqualToString:@"body"]);
        if (step == 100) key (w, @"y", 16, 0);
        else key (w, @"q", 12, 0);
      }
    else if (step == 102)
      {
        REQUIRE (v == pane && w.documentEdited && [v.string containsString:@"First section line."]);
        REQUIRE ([v.string containsString:@"Far body"] && !v.selectedRange.length);
        key (w, @"z", 6, cmd);
      }
    else if (step == 103)
      {
        REQUIRE (v == pane && !w.documentEdited && [v.string containsString:@"First body line."]);
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"Review 本周"].location + 6, 0);
      }
    else if (step == 104) key (w, @"\t", 48, 0);
    else if (step == 105)
      {
        key (w, @"e", 14, 0);
        key (w, @"d", 2, 0);
      }
    else if (step >= 106 && step <= 109)
      {
        BOOL edited = step == 106 || step == 108;
        NSString *title = edited ? @"Reviewed 本周" : @"Review 本周";
        REQUIRE (w.documentEdited == edited && [v.string containsString:title]);
        NSRect group = lineAt (v, title, NO);
        NSRect peer = lineAt (v, @"Peer heading", NO);
        REQUIRE (NSMinY (lineAt (v, @"First body", YES)) == NSMinY (group));
        REQUIRE (oneSeparator (v, group, peer));
        REQUIRE (hasInk (v, @"Peer heading", attribute (v, @"Peer heading", NSForegroundColorAttributeName)));
        if (edited)
          {
            if (step == 106) capture (v, @"fold-edit.png");
            key (w, @"z", 6, cmd);
          }
        else if (step == 107)
          {
            key (w, @"z", 6, cmd | NSEventModifierFlagShift);
          }
        else
          {
            key (w, @"\t", 48, 0);
            key (w, @"\t", 48, 0);
          }
      }
    else if (step == 110)
      {
        static int tabStep;
        REQUIRE (!w.documentEdited);
        // A fresh Metal surface may still be waiting for its first frame.
        if (!ready (v) || !hasInk (v, @"First body", v.textColor)) return;
        REQUIRE (NSMaxY (lineAt (v, @"Review 本周", NO)) == NSMinY (lineAt (v, @"First body", NO)));
        // Switching tabs destroys the old text view. Closing the second
        // tab must recover the first pane's point in a fresh responder.
        switch (tabStep++)
          {
          case 0:
            anchor = v.selectedRange.location;
            REQUIRE (anchor > 0);
            key (w, @"x", 7, ctrl);
            key (w, @"t", 17, 0);
            key (w, @"2", 19, 0);
            return;
          case 1:
            REQUIRE ([bar.string containsString:@"Tab 2/2"]);
            REQUIRE (v.editable && v.selectedRange.location == anchor);
            key (w, @"b", 11, ctrl);
            return;
          case 2:
            REQUIRE (v.selectedRange.location < anchor);
            key (w, @"x", 7, ctrl);
            key (w, @"t", 17, 0);
            key (w, @"0", 29, 0);
            return;
          }
        REQUIRE (![bar.string containsString:@"Tab 2/2"]);
        REQUIRE (v.editable && v.selectedRange.location == anchor);
        original = w;
        key (w, @"x", 7, ctrl);
        key (w, @"5", 23, 0);
        key (w, @"2", 19, 0);
      }
    else if (step == 111)
      {
        for (NSWindow *candidate in NSApp.windows)
          if (candidate != original && find (candidate.contentView, @"ChezModeLine"))
            second = candidate;
        if (!second) return;
        NSTextView *other = (NSTextView *)second.firstResponder;
        REQUIRE (other != v && other.editable && [other.string isEqual:v.string]);
        REQUIRE (other.selectedRange.location == anchor && [second.title isEqual:original.title]);
        key (second, @"b", 11, ctrl);
        key (second, @"y", 16, 0);
      }
    else if (step == 112)
      {
        NSTextView *other = (NSTextView *)second.firstResponder;
        REQUIRE (original.documentEdited && second.documentEdited && [v.string isEqual:other.string]);
        REQUIRE (v.selectedRange.location == anchor + 1 && other.selectedRange.location == anchor);
        key (original, @"z", 6, cmd);
      }
    else if (step == 113)
      {
        REQUIRE (!original.documentEdited && !second.documentEdited);
        REQUIRE ([v.string isEqual:((NSTextView *)second.firstResponder).string]);
        [original performClose:nil];
      }
    else if (step == 114)
      {
        REQUIRE (!original.visible && second.visible && second.delegate);
        original = second;
        key (second, @"x", 7, ctrl);
        key (second, @"5", 23, 0);
        key (second, @"o", 31, 0);
      }
    else if (step == 115)
      {
        REQUIRE ([bar.string containsString:@"Only one frame"]);
        v.selectedRange = [v.string rangeOfString:@"First body"];
        [v insertText:@"Edited First body" replacementRange:v.selectedRange];
      }
    else if (step == 116)
      {
        v.selectedRange = [v.string rangeOfString:@"Another body"];
        [v insertText:@"Changed Another body" replacementRange:v.selectedRange];
      }
    else if (step == 117)
      {
        REQUIRE (w.documentEdited && [v.string containsString:@"Edited First body"] &&
                 [v.string containsString:@"Changed Another body"]);
        key (w, @"x", 7, meta);
      }
    else if (step == 118)
      {
        if (!v.isFieldEditor) return;
        [v insertText:@"ediff-current-file" replacementRange:v.selectedRange];
        key (w, @"\r", 36, 0);
      }
    else if (step == 119 || step == 120)
      {
        if (v.isFieldEditor) return;
        NSString *token = step == 119 ? @"First body" : @"Another body";
        REQUIRE ([v.string containsString:@"@@ -"]);
        REQUIRE (visibleComparisonSides (w.contentView, token) == 2);
        if (step == 119) key (w, @"n", 45, 0);
        else key (w, @"b", 11, 0);
      }
    else if (step == 121)
      {
        REQUIRE ([bar.string containsString:@"Copied B to A"]);
        key (w, @"q", 12, 0);
      }
    else if (step == 122)
      {
        REQUIRE ([v.string containsString:@"Edited First body"] && ![v.string containsString:@"Changed Another body"]);
        key (w, @"z", 6, cmd);
      }
    else if (step == 123)
      {
        NSLog (@"Ediff undo copy %@ %@", w.title, bar.string);
        REQUIRE (w.documentEdited && [v.string containsString:@"Edited First body"] && [v.string containsString:@"Changed Another body"]);
        key (w, @"z", 6, cmd);
      }
    else if (step == 124)
      {
        NSLog (@"Ediff undo second edit %@ %@", w.title, bar.string);
        REQUIRE (w.documentEdited && [v.string containsString:@"Edited First body"] && ![v.string containsString:@"Changed Another body"]);
        key (w, @"z", 6, cmd);
      }
    else if (step == 125)
      {
        NSLog (@"Ediff undo first edit %@ %@", w.title, bar.string);
        REQUIRE (!w.documentEdited && ![v.string containsString:@"Edited First body"]);
        for (int i = 0; i < 3; ++i) key (w, @"z", 6, cmd | NSEventModifierFlagShift);
        key (w, @"x", 7, ctrl);
        key (w, @"=", 24, 0);
      }
    else if (step == 126)
      {
        if (![bar.string containsString:@"U+"]) return;
        REQUIRE (w.documentEdited && [v.string containsString:@"Edited First body"] &&
                 ![v.string containsString:@"Changed Another body"]);
        for (int i = 0; i < 3; ++i) key (w, @"z", 6, cmd);
      }
    else
      {
        if (w.documentEdited) return;
        REQUIRE (![v.string containsString:@"Edited First body"] && ![v.string containsString:@"Changed Another body"]);
        NSLog (@"Ediff source scroll, copy, layout restoration and undo passed");
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}
