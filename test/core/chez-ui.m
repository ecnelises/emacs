// SPDX-License-Identifier: GPL-3.0-or-later
// Inspect pixels produced by the default editor, never a reference bitmap.
#import <Cocoa/Cocoa.h>

static void
key (NSWindow *w, NSString *s, int code, NSEventModifierFlags flags)
{
  [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
      modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
      context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code] atStart:NO];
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

static BOOL
ready (NSView *v)
{
  NSDictionary *stats = [v valueForKey:@"metalMetrics"];
  return [stats[@"direct"] boolValue] && [stats[@"readbacks"] integerValue] > 0
    && ![stats[@"failed"] boolValue];
}

// Sample the exact glyph bounds, so all-one-color draws cannot pass
// simply because the attributed string contains the right attributes.
static BOOL
hasInk (NSTextView *v, NSString *token, NSColor *color)
{
  NSRange text = [v.string rangeOfString:token];
  if (!text.length) return NO;
  NSRange glyphs = [v.layoutManager glyphRangeForCharacterRange:text actualCharacterRange:NULL];
  NSRect bounds = [v.layoutManager boundingRectForGlyphRange:glyphs inTextContainer:v.textContainer];
  NSRect viewport = NSIntersectionRect (v.bounds, v.visibleRect);
  NSPoint origin = v.textContainerOrigin;
  bounds = NSOffsetRect (bounds, origin.x - viewport.origin.x, origin.y - viewport.origin.y);
  CGFloat scale = v.window.backingScaleFactor;
  NSDictionary *stats = [v valueForKey:@"metalMetrics"];
  NSInteger width = [stats[@"width"] integerValue], height = [stats[@"height"] integerValue];
  NSData *bytes = [v valueForKey:@"metalReadback"];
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

// Optional images contain only this test fixture.
static void
capture (NSView *v, NSString *name)
{
  if (!getenv ("CHEZ_TEST_SNAPSHOT_DIR")) return;
  NSString *dir = [NSString stringWithUTF8String:getenv ("CHEZ_TEST_SNAPSHOT_DIR")];
  NSDictionary *stats = [v valueForKey:@"metalMetrics"];
  NSUInteger width = [stats[@"width"] integerValue], height = [stats[@"height"] integerValue];
  NSData *bytes = [v valueForKey:@"metalReadback"];
  if (bytes.length != 4 * width * height || !width) exit (9);
  CGDataProviderRef data = CGDataProviderCreateWithCFData ((__bridge CFDataRef)bytes);
  CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
  CGImageRef image = CGImageCreate (width, height, 8, 32, width*4, space,
     kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little, data, NULL, false, kCGRenderingIntentDefault);
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
  NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  if (![png writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingWithoutOverwriting error:nil])
    exit (10);
  CGImageRelease (image);
  CGColorSpaceRelease (space);
  CGDataProviderRelease (data);
}

#define REQUIRE(expr) do { if (!(expr)) { NSLog (@"UI test step %d failed: %s", step, #expr); exit (3); } } while (0)
void
cf_ui_test (void)
{
  [NSTimer scheduledTimerWithTimeInterval:0.18 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    static NSTextView *pane;
    static NSFont *fixed;
    static CGFloat column;
    if (++attempts > 85) { NSLog (@"UI timeout at %d", step); exit (2); }
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if ([candidate.title hasSuffix:@"daily.org"] || find (candidate.contentView, @"ChezModeLine"))
        { w = candidate; break; }
    if (!w) return;
    NSTextView *v = (NSTextView *)w.firstResponder;
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    if (!step)
      {
        if (![v isKindOfClass:NSTextView.class] || !ready (v) || !ready (bar)) return;
        pane = v;
        fixed = [v valueForKey:@"fixedFace"];
        NSFont *variable = [v valueForKey:@"variableFace"];
        REQUIRE (bar && !bar.editable && bar.string.length && !w.documentEdited);
        REQUIRE ([[bar valueForKey:@"metalMetrics"][@"height"] integerValue] <= 32 * w.backingScaleFactor);
        REQUIRE ([bar.string containsString:@"daily.org"] && hasInk (bar, @"daily.org", v.textColor));
        if ([NSFont fontWithName:@"IBM Plex Mono" size:17])
          REQUIRE ([fixed.familyName isEqual:@"IBM Plex Mono"]);
        if ([NSFont fontWithName:@"IBM Plex Sans" size:17])
          REQUIRE ([variable.familyName isEqual:@"IBM Plex Sans"]);
        NSMutableSet *colors = [NSMutableSet set];
        for (NSString *token in @[@"Review 本周", @"第二级", @"第三级", @"Next", @"Details",
                                  @"Implementation", @"Review\n", @"Finish"])
          {
            NSColor *ink = attribute (v, token, NSForegroundColorAttributeName);
            REQUIRE (ink && [attribute (v, token, NSStrokeWidthAttributeName) doubleValue] < 0);
            REQUIRE (hasInk (v, token, ink));
            [colors addObject:ink];
          }
        REQUIRE (colors.count == 8);
        for (NSString *token in @[@"#+TITLE", @"一周计划", @":work:", @":tag:", @":PROPERTIES:",
                                  @":CUSTOM_ID:", @"weekly", @"SCHEDULED:", @"<2026", @"literal", @"code~"])
          REQUIRE (attribute (v, token, NSForegroundColorAttributeName)
                   && hasInk (v, token, attribute (v, token, NSForegroundColorAttributeName)));
        REQUIRE ([attribute (v, @"bold", NSStrokeWidthAttributeName) doubleValue] < 0);
        REQUIRE (attribute (v, @"italic", NSObliquenessAttributeName));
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
        REQUIRE (row.attributedTitle.length > 0);
        NSFont *face = [row.attributedTitle attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
        REQUIRE ([face.familyName isEqual:fixed.familyName] && face.pointSize == fixed.pointSize);
        capture (mini, step == 2 ? @"find.png" : @"filtered.png");
        if (step == 2) [v insertText:@"d" replacementRange:v.selectedRange];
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
        if (![v.identifier isEqual:@"ChezPage"] || !ready (v)) return;
        REQUIRE ([v.string containsString:@"daily.org"] && [v.string containsString:@"folder"]);
        REQUIRE ([[v valueForKey:@"dired"] boolValue]);
        capture (v, @"dired.png");
        column = [[v valueForKey:@"detailColumn"] doubleValue];
        [w setContentSize:NSMakeSize (498, 468)];
      }
    else if (step == 7)
      {
        if (!ready (v)) return;
        REQUIRE ([[v valueForKey:@"detailColumn"] doubleValue] < column - 150);
        REQUIRE ([v.string containsString:@"项目讨论材料"]);
        capture (v, @"compact.png");
        key (w, @"q", 12, 0);
      }
    else if (step == 8)
      {
        REQUIRE (v == pane && !w.documentEdited && [v.string hasPrefix:@"#+TITLE:"]);
        [v scrollRangeToVisible:[v.string rangeOfString:@"Remote end"]];
      }
    else if (step == 9)
      {
        NSColor *ink = attribute (v, @"Remote end", NSForegroundColorAttributeName);
        if (!ink || !ready (v) || !hasInk (v, @"Remote end", ink)) return;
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
        REQUIRE ([[ruler valueForKey:@"metalMetrics"][@"outlineGlyphs"] integerValue] > 16);
        capture (ruler, @"numbers.png");
        key (w, @"c", 8, NSEventModifierFlagControl);
        key (w, @";", 41, 0);
        key (w, @"b", 11, 0);
      }
    else if (step == 14 || step == 15)
      {
        NSTextView *side = find (w.contentView, @"ChezSidebar");
        if (!side || !ready (side)) return;
        REQUIRE (v == pane && !side.acceptsFirstResponder);
        if (step == 14)
          {
            REQUIRE ([side.string containsString:@"daily.org"] && [side.string containsString:@"folder/"]);
            capture (side, @"sidebar.png");
            id folder = side.accessibilityChildren[1];
            REQUIRE ([[folder accessibilityLabel] isEqual:@"folder/"] && [folder accessibilityPerformPress]);
          }
        else
          {
            REQUIRE (![side.string containsString:@"daily.org"]);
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
        if (![v.identifier isEqual:@"ChezPage"] || !ready (v)) return;
        REQUIRE ([v.string hasPrefix:@"Workbench\n"]);
        NSFont *title = [v.textStorage attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
        REQUIRE ([title.familyName isEqual:[[pane valueForKey:@"variableFace"] familyName]]);
        capture (v, @"workbench.png");
        key (w, @"q", 12, 0);
      }
    else if (step == 18)
      {
        REQUIRE (v == pane && !w.documentEdited && NSEqualRanges (v.selectedRange, NSMakeRange (2, 2)));
        v.selectedRange = NSMakeRange ([v.string rangeOfString:@"😀"].location, 0);
        key (w, @"x", 7, NSEventModifierFlagControl);
        key (w, @"=", 24, 0);
      }
    else
      {
        NSLog (@"Character at point %@", bar.string);
        REQUIRE ([bar.string containsString:@"U+1F600"] && [bar.string containsString:@"Emoji"]);
        REQUIRE (!w.documentEdited);
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}
