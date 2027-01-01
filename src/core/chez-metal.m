// SPDX-License-Identifier: GPL-3.0-or-later
#import "chez-metal.h"
#import "chez-canvas.h"
#import "../nsmetal.h"
#include "jank.h"

NSAttributedStringKey const CFOrgNumberAttribute = @"CFOrgNumber";
NSAttributedStringKey const CFOrgInlineAttribute = @"CFOrgInline";
NSAttributedStringKey const CFInlayHintAttribute = @"CFInlayHint";

// A scrolling NSTextView can receive only skipped drawable callbacks
// when its window inherits a nil appearance on macOS. Assign the resolved
// appearance to the window itself, including for the system palette.
// Do not freeze the user's light/dark choice at window creation.
static char appearanceContext;
@interface CFMetalWindow (CompositionTracking)
- (void)trackComposition:(NSTextView *)client;
@end

void
CFCompositionMoved (NSTextView *client)
{
  if (!client.hasMarkedText) return;
  if ([client.window isKindOfClass:CFMetalWindow.class])
    [(CFMetalWindow *)client.window trackComposition:client];
  else
    [client.inputContext invalidateCharacterCoordinates];
}

@implementation CFMetalWindow
{
  BOOL followsApp;
  __weak NSTextView *compositionClient;
  NSRect compositionAnchor;
  __weak NSTextView *movingClient;
  NSTimer *geometryTimer;
  BOOL reportingGeometry;
}

// Clip changes, ruler layout and window moves can all arrive during
// AppKit tracking. Pair start/end once per burst, even when the last
// change switches screens or the input client resigns before settling.
- (void)finishCompositionGeometry
{
  NSTextView *client = movingClient;
  movingClient = nil;
  [geometryTimer invalidate];
  geometryTimer = nil;
  if (client)
    {
      NSTextInputContext *context = client.inputContext;
      if (@available (macOS 14.0, *)) [context textInputClientDidEndScrollingOrZooming];
      if (client.window == self && client.hasMarkedText)
        [context invalidateCharacterCoordinates];
    }
}

- (void)trackComposition:(NSTextView *)client
{
  if (reportingGeometry || !client.hasMarkedText || client.window != self) return;
  reportingGeometry = YES;
  @try
    {
      NSTextInputContext *context = client.inputContext;
      if (geometryTimer && movingClient != client) [self finishCompositionGeometry];
      if (!geometryTimer)
        {
          movingClient = client;
          __weak CFMetalWindow *window = self;
          geometryTimer = [NSTimer timerWithTimeInterval:0.06 repeats:NO block:^(NSTimer *timer) {
            [window finishCompositionGeometry];
          }];
          [NSRunLoop.mainRunLoop addTimer:geometryTimer forMode:NSRunLoopCommonModes];
          if (@available (macOS 14.0, *)) [context textInputClientWillStartScrollingOrZooming];
        }
      else geometryTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:0.06];
      [context invalidateCharacterCoordinates];
      if (@available (macOS 15.4, *))
        {
          [context textInputClientDidScroll];
          [context textInputClientDidUpdateSelection];
        }
    }
  @finally { reportingGeometry = NO; }
}

static NSRect
composition_anchor (NSTextView *view)
{
  return [view firstRectForCharacterRange:NSMakeRange (view.markedRange.location, 0) actualRange:NULL];
}

// Apple Shuangpin can keep the first syllable's screen position after
// invalidateCharacterCoordinates. Reacquire it only when extending a
// plain phonetic run. Doing this on a move itself hides the candidates
// and can turn the user's subsequent Space into a raw Latin commit.
- (BOOL)shouldReanchorComposition:(NSTextView *)view event:(NSEvent *)event
{
  if (!compositionClient || view != compositionClient || !view.hasMarkedText
      || !self.isKeyWindow || event.window != self
      || (event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask)
      || event.characters.length != 1) return NO;
  unichar key = [event.characters characterAtIndex:0];
  if (key < 'a' || key > 'z') return NO;
  NSRange run = view.markedRange;
  if (!NSEqualRanges (view.selectedRange, NSMakeRange (NSMaxRange (run), 0))) return NO;
  NSRect now = composition_anchor (view);
  if (NSHeight (now) <= 0
      || (fabs (NSMinX (now) - NSMinX (compositionAnchor)) < 1
          && fabs (NSMinY (now) - NSMinY (compositionAnchor)) < 1)) return NO;
  for (NSUInteger i = run.location; i < NSMaxRange (run); ++i)
    {
      unichar c = [view.string characterAtIndex:i];
      if (c != ' ' && (c < 'a' || c > 'z')) return NO;
    }
  return YES;
}

- (void)prepareComposition:(NSTextView *)view event:(NSEvent *)event
{
  if (geometryTimer) [self finishCompositionGeometry];
  if (![self shouldReanchorComposition:view event:event]) return;
  NSTextInputContext *context = view.inputContext;
  if (context != NSTextInputContext.currentInputContext
      || ![context.selectedKeyboardInputSource isEqual:@"com.apple.inputmethod.SCIM.Shuangpin"]) return;
  [context deactivate];
  [context activate];
}

- (void)rememberComposition:(NSTextView *)view
{
  compositionClient = nil;
  if (!view.hasMarkedText || view.window != self) return;
  compositionAnchor = composition_anchor (view);
  if (NSHeight (compositionAnchor) > 0) compositionClient = view;
}

- (void)sendEvent:(NSEvent *)event
{
  if (event.type != NSEventTypeKeyDown || ![self.firstResponder isKindOfClass:NSTextView.class])
    {
      [super sendEvent:event];
      return;
    }
  NSTextView *client = (id)self.firstResponder;
  [self prepareComposition:client event:event];
  [super sendEvent:event];
  [self rememberComposition:client];
}

- (BOOL)handleTerminalKey:(NSEvent *)event client:(NSTextView *)client
{
  [self prepareComposition:client event:event];
  BOOL handled = [client.inputContext handleEvent:event];
  [self rememberComposition:client];
  return handled;
}

// A layer-backed bitmap cache can report isDrawingToScreen even for
// an offscreen replay. Draw the subtree into the requested bitmap without
// submitting or retiring live Metal frames.
- (void)cacheView:(NSView *)view toBitmapImageRep:(NSBitmapImageRep *)rep
{
  BOOL prior = _drawingSnapshot;
  _drawingSnapshot = YES;
  @try { [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep]; }
  @finally { _drawingSnapshot = prior; }
}

- (void)useEditorAppearance:(NSAppearance *)appearance
{
  BOOL follow = appearance == nil;
  if (follow != followsApp)
    {
      followsApp = follow;
      if (follow)
        [NSApp addObserver:self forKeyPath:@"effectiveAppearance" options:0 context:&appearanceContext];
      else
        [NSApp removeObserver:self forKeyPath:@"effectiveAppearance" context:&appearanceContext];
    }
  self.appearance = appearance ?: NSApp.effectiveAppearance;
}

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object
                       change:(NSDictionary *)change context:(void *)context
{
  if (context == &appearanceContext)
    self.appearance = NSApp.effectiveAppearance;
  else
    [super observeValueForKeyPath:path ofObject:object change:change context:context];
}

- (void)dealloc
{
  if (followsApp)
    [NSApp removeObserver:self forKeyPath:@"effectiveAppearance" context:&appearanceContext];
}
@end

// TextKit knows the actual fallback font, shaped glyph IDs and positions.
// Only copied geometry and retained CTFonts cross the queue boundary.
@interface CFMetalLayoutManager : NSLayoutManager
@property CFTextFrame *frame;
@property EmacsMetalRecorder *scene;
@property CGFloat scale;
@property NSPoint origin;
@end

@implementation CFMetalLayoutManager
// TextKit creates a separate fragment after the last newline. There is
// no character there to carry the Org body's first-line paragraph style.
// Use the preceding paragraph's continuation margin for the empty row.
- (void)setExtraLineFragmentRect:(NSRect)fragment usedRect:(NSRect)used
                   textContainer:(NSTextContainer *)container
{
  NSUInteger n = self.textStorage.length;
  if (n && container && [self.textStorage.string characterAtIndex:n - 1] == '\n')
    {
      NSParagraphStyle *style = [self.textStorage attribute:NSParagraphStyleAttributeName
                                                   atIndex:n - 1 effectiveRange:NULL];
      if (style.headIndent > 0)
        used.origin.x = style.headIndent;
    }
  [super setExtraLineFragmentRect:fragment usedRect:used textContainer:container];
}

// TextKit splits on temporary style boundaries, but the glyph callback
// supplies the underlying storage attributes. Resolve each run against
// the actual layout, including bidirectional runs and fallback fonts.
- (NSDictionary *)temporaryAt:(CGPoint)p
{
  NSTextContainer *container = self.textContainers.firstObject;
  NSPoint origin = container.textView.textContainerOrigin;
  CGPoint pos = CGPointMake (p.x - origin.x + 0.125, p.y - origin.y - 1);
  NSUInteger glyph = [self glyphIndexForPoint:pos inTextContainer:container];
  if (![self isValidGlyphIndex:glyph]) return nil;
  NSUInteger at = [self characterIndexForGlyphAtIndex:glyph];
  if (at >= self.textStorage.length) return nil;
  return [self temporaryAttributesAtCharacterIndex:at effectiveRange:NULL];
}

- (void)showCGGlyphs:(const CGGlyph *)glyphs positions:(const CGPoint *)positions
               count:(NSInteger)count font:(NSFont *)font textMatrix:(CGAffineTransform)matrix
          attributes:(NSDictionary<NSAttributedStringKey, id> *)attributes
           inContext:(CGContextRef)context
{
  if (_frame)
    {
      if (!font || count <= 0) return;
      NSDictionary *temp = [self temporaryAt:positions[0]];
      NSColor *ink = temp[NSForegroundColorAttributeName] ?: attributes[NSForegroundColorAttributeName]
        ?: self.textContainers.firstObject.textView.textColor ?: NSColor.textColor;
      CTFontSymbolicTraits traits = CTFontGetSymbolicTraits ((__bridge CTFontRef)font);
      [_frame glyphs:glyphs positions:positions count:count font:font ink:ink
               bold:[temp[NSStrokeWidthAttributeName] doubleValue] < 0 && !(traits & kCTFontBoldTrait)
             italic:fabs (matrix.c) > 0.01 && !(traits & kCTFontItalicTrait)];
      return;
    }
  if (_scene)
    {
      CGContextSaveGState (context);
      CGContextSetShouldSmoothFonts (context, true);
      CGContextSetShouldSubpixelPositionFonts (context, true);
      CGContextSetShouldSubpixelQuantizeFonts (context, false);
    }
  [super showCGGlyphs:glyphs positions:positions count:count font:font
           textMatrix:matrix attributes:attributes inContext:context];
  if (_scene) CGContextRestoreGState (context);
  if (!_scene || !font || count <= 0) return;

  // Keep the size bounded and split at changes in baseline. Device space
  // uses top-down bitmap rows regardless of TextKit's current text matrix.
  struct emacs_scene_glyph batch[128];
  for (NSInteger first = 0; first < count && _scene.count < EMACS_MAX_REGIONS;)
    {
      NSUInteger n = 0;
      while (first < count && n < 128)
        {
          CGPoint p = CGContextConvertPointToDeviceSpace (context, positions[first]);
          if (n && round (p.y) != batch[0].baseline) break;
          ++first;
          if (!(p.x >= -64 && p.x <= 65536 && p.y >= 0 && p.y <= 65536)) break;
          int x = lround (p.x * EMACS_GLYPH_PHASES);
          int left = floor ((double)x / EMACS_GLYPH_PHASES);
          batch[n++] = (struct emacs_scene_glyph){
            glyphs[first - 1], x - left * EMACS_GLYPH_PHASES, left, lround (p.y)};
        }
      if (n)
        [_scene append:batch count:n font:(__bridge CTFontRef)font
                 scale:_scale ink:0 backdrop:(struct emacs_pixel_rect){0}];
    }
}

// Shape each kind of whitespace mark once per paint. Use the same
// baseline and fallback fonts as the other virtual labels.
- (void)drawLabel:(NSString *)text font:(NSFont *)font ink:(NSColor *)ink
               at:(NSPoint)pos cache:(NSMutableDictionary *)cache
{
  id shaped = cache[text];
  if (!shaped)
    {
      NSDictionary *style = @{NSFontAttributeName:font, NSForegroundColorAttributeName:ink};
      if (!self.frame)
        {
          [text drawAtPoint:NSMakePoint (pos.x, pos.y - [self defaultBaselineOffsetForFont:font])
              withAttributes:style];
          return;
        }
      NSAttributedString *string = [[NSAttributedString alloc] initWithString:text attributes:style];
      shaped = CFBridgingRelease (CTLineCreateWithAttributedString ((__bridge CFAttributedStringRef)string));
      if (!shaped) return;
      cache[text] = shaped;
    }
  for (id item in (__bridge NSArray *)CTLineGetGlyphRuns ((__bridge CTLineRef)shaped))
    {
      CTRunRef run = (__bridge CTRunRef)item;
      NSDictionary *attributes = (__bridge NSDictionary *)CTRunGetAttributes (run);
      CFIndex count = CTRunGetGlyphCount (run);
      for (CFIndex i = 0; i < count; i += 64)
        {
          CGGlyph glyphs[64];
          CGPoint points[64];
          CFRange part = CFRangeMake (i, MIN (64, count - i));
          CTRunGetGlyphs (run, part, glyphs);
          CTRunGetPositions (run, part, points);
          for (CFIndex j = 0; j < part.length; ++j)
            {
              points[j].x += pos.x;
              points[j].y = pos.y - points[j].y;
            }
          [self.frame glyphs:glyphs positions:points count:part.length
                        font:attributes[NSFontAttributeName] ?: font ink:ink bold:NO italic:NO];
        }
    }
}

// The first fragment of a logical line owns its guides. Walking the
// visible fragments avoids rescanning a long line for each glyph.
- (void)drawIndentBars:(NSRange)range at:(NSPoint)origin inView:(CFMetalTextView *)view
{
  NSUInteger step = (unsigned)view.whitespaceMarks >> 3;
  NSColor *ink = [view.textColor blendedColorWithFraction:0.78 ofColor:view.backgroundColor];
  if (!step || !ink || !view.font) return;
  NSString *text = self.textStorage.string;
  CGFloat cell = [@"        " sizeWithAttributes:@{NSFontAttributeName:view.font}].width / 8;
  if (cell <= 0) return;
  NSRect visible = view.visibleRect;
  NSRange marked = view.markedRange;
  [self enumerateLineFragmentsForGlyphRange:range
    usingBlock:^(NSRect line, NSRect used, NSTextContainer *container, NSRange glyphs, BOOL *stop) {
      if (!glyphs.length || !line.size.height) return;
      NSRange chars = [self characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
      NSUInteger start = chars.location;
      if (start >= text.length || (marked.length && NSIntersectionRange (chars, marked).length)) return;
      if (start)
        {
          unichar prev = [text characterAtIndex:start - 1];
          if (prev != '\n' && prev != '\r') return;
        }
      CGFloat x = origin.x + NSMinX (line) + [self locationForGlyphAtIndex:glyphs.location].x;
      NSUInteger column = 0, next = step;
      for (NSUInteger i = start; i < NSMaxRange (chars); ++i)
        {
          unichar c = [text characterAtIndex:i];
          if (c == ' ') ++column;
          else if (c == '\t') column += 8 - column % 8;
          else break;
          if ([view.hiddenCharacters containsIndex:i]) break;
          while (column >= next)
            {
              CGFloat left = floor (x + (next - step + 0.5) * cell);
              if (left >= NSMaxX (visible)) return;
              NSRect bar = NSMakeRect (left, NSMinY (line) + origin.y, 1, NSHeight (line));
              if (NSIntersectsRect (visible, bar))
                [self fillBackgroundRectArray:&bar count:1 forCharacterRange:NSMakeRange (i, 1)
                                        color:ink];
              next += step;
            }
        }
    }];
}

- (void)drawWhitespace:(NSRange)range at:(NSPoint)origin inView:(CFMetalTextView *)view
{
  int flags = view.whitespaceMarks;
  NSFont *font = view.font;
  NSColor *ink = [view.textColor blendedColorWithFraction:0.45 ofColor:view.backgroundColor] ?: view.textColor;
  if (!font || !ink) return;
  NSString *text = self.textStorage.string;
  NSRange marked = view.markedRange;
  NSMutableDictionary *cache = self.frame ? [NSMutableDictionary dictionary] : nil;
  NSUInteger afterCR = NSNotFound;
  for (NSUInteger g = range.location; g < NSMaxRange (range); ++g)
    {
      NSUInteger i = [self characterIndexForGlyphAtIndex:g];
      if (i >= text.length) continue;
      unichar c = [text characterAtIndex:i];
      NSString *mark = nil;
      if ((flags & 1) && c == ' ') mark = @"·";
      else if ((flags & 1) && c == 0xa0) mark = @"°";
      else if ((flags & 2) && c == '\t') mark = @"→";
      else if ((flags & 4) && (c == '\r' || (c == '\n' && i != afterCR))) mark = @"↵";
      if (!mark || NSLocationInRange (i, marked) || [view.hiddenCharacters containsIndex:i]
          || ([self propertyForGlyphAtIndex:g] & NSGlyphPropertyNull)) continue;
      if (c == '\r') afterCR = i + 1;
      NSRect line = [self lineFragmentRectForGlyphAtIndex:g effectiveRange:NULL];
      NSPoint pos = [self locationForGlyphAtIndex:g];
      pos.x += origin.x + line.origin.x;
      pos.y += origin.y + line.origin.y;
      [self drawLabel:mark font:font ink:ink at:pos cache:cache];
    }
}

// Numbering occupies the extra advance on the heading separator.
// Draw at the TextKit baseline in both the AppKit and atlas paths.
- (void)drawGlyphsForGlyphRange:(NSRange)range atPoint:(NSPoint)origin
{
  CFMetalTextView *view = (CFMetalTextView *)self.textContainers.firstObject.textView;
  if (range.length && (view.whitespaceMarks >> 3))
    [self drawIndentBars:range at:origin inView:view];
  [super drawGlyphsForGlyphRange:range atPoint:origin];
  if (!range.length) return;
  if (view.whitespaceMarks & 7) [self drawWhitespace:range at:origin inView:view];
  if (!view.hasVirtualLabels) return;
  NSRange chars = [self characterRangeForGlyphRange:range actualGlyphRange:NULL];
  [self.textStorage enumerateAttributesInRange:chars options:0
    usingBlock:^(NSDictionary *attrs, NSRange r, BOOL *stop) {
      NSString *number = attrs[CFOrgNumberAttribute];
      NSArray *hint = attrs[CFInlayHintAttribute];
      id label = hint.firstObject ?: number ?: attrs[CFOrgInlineAttribute];
      if (!label) return;
      NSUInteger glyph = [self glyphIndexForCharacterAtIndex:r.location];
      if ([self propertyForGlyphAtIndex:glyph] & NSGlyphPropertyNull) return;
      NSFont *font = attrs[NSFontAttributeName];
      NSColor *ink = [self temporaryAttribute:NSForegroundColorAttributeName atCharacterIndex:r.location
                               effectiveRange:NULL] ?: self.textContainers.firstObject.textView.textColor;
      if (!font || !ink) return;
      NSRect line = [self lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
      NSPoint pos = [self locationForGlyphAtIndex:glyph];
      pos.x += origin.x + line.origin.x;
      pos.y += origin.y + line.origin.y;
      if ([label isKindOfClass:NSImage.class])
        {
          NSImage *image = label;
          NSRect rect = NSMakeRect (pos.x, pos.y - image.size.height, image.size.width, image.size.height);
          if (self.frame) [self.frame image:image inRect:rect];
          else [image drawInRect:rect
                   fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
             respectFlipped:YES hints:nil];
          return;
        }
      NSString *text = label;
      if (!text.length) return;
      if (number) pos.x += [attrs[NSKernAttributeName] doubleValue] / number.length;
      if (hint)
        {
          pos.x += [hint[1] doubleValue];
          ink = [view.textColor blendedColorWithFraction:0.38 ofColor:view.backgroundColor] ?: ink;
        }
      [self drawLabel:text font:font ink:ink at:pos cache:nil];
    }];
}

- (void)drawBackgroundForGlyphRange:(NSRange)glyphs atPoint:(NSPoint)origin
{
  CFMetalTextView *view = (CFMetalTextView *)self.textContainers.firstObject.textView;
  if ([view isKindOfClass:CFMetalTextView.class] && view.highlightedLinePosition
      && view.highlightedLinePosition <= self.textStorage.length + 1)
    {
      NSRange line = [view.string lineRangeForRange:NSMakeRange (view.highlightedLinePosition - 1, 0)];
      NSRange visible = NSIntersectionRange (glyphs,
        [self glyphRangeForCharacterRange:line actualCharacterRange:NULL]);
      if (visible.length)
        {
          NSRect first = [self lineFragmentRectForGlyphAtIndex:visible.location effectiveRange:NULL];
          NSRect last = [self lineFragmentRectForGlyphAtIndex:NSMaxRange (visible) - 1 effectiveRange:NULL];
          NSRect rect = NSUnionRect (first, last), viewport = view.visibleRect;
          rect.origin.x = NSMinX (viewport);
          rect.origin.y += origin.y;
          rect.size.width = NSWidth (viewport);
          NSColor *accent = view.selectedTextAttributes[NSBackgroundColorAttributeName]
            ?: NSColor.selectedTextBackgroundColor;
          NSColor *color = [view.backgroundColor blendedColorWithFraction:0.72 ofColor:accent] ?: accent;
          [self fillBackgroundRectArray:&rect count:1 forCharacterRange:line color:color];
        }
    }
  [super drawBackgroundForGlyphRange:glyphs atPoint:origin];
}

- (void)fillBackgroundRectArray:(const NSRect *)rects count:(NSUInteger)count
              forCharacterRange:(NSRange)range color:(NSColor *)color
{
  if (_frame)
    {
      for (NSUInteger i = 0; i < count; i++) [_frame fill:rects[i] color:color above:NO];
      return;
    }
  [super fillBackgroundRectArray:rects count:count forCharacterRange:range color:color];
  if (!_scene) return;
  CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
  for (NSUInteger i = 0; i < count; ++i)
    [_scene fill:NSOffsetRect (rects[i], -_origin.x, -_origin.y) color:color.CGColor
             kind:EMACS_FILL_BACKGROUND scale:_scale context:ctx];
}

- (void)rule:(NSRange)glyphs line:(NSRect)line origin:(NSPoint)origin strike:(BOOL)strike
       style:(NSUnderlineStyle)style
{
  if (!glyphs.length || ![self isValidGlyphIndex:glyphs.location]) return;
  NSTextContainer *container = self.textContainers.firstObject;
  NSUInteger at = [self characterIndexForGlyphAtIndex:glyphs.location];
  if (at >= self.textStorage.length) return;
  NSDictionary *temp = [self temporaryAttributesAtCharacterIndex:at effectiveRange:NULL];
  NSDictionary *base = [self.textStorage attributesAtIndex:at effectiveRange:NULL];
  NSString *attr = strike ? NSStrikethroughColorAttributeName : NSUnderlineColorAttributeName;
  NSColor *ink = temp[attr] ?: base[attr] ?: temp[NSForegroundColorAttributeName]
    ?: base[NSForegroundColorAttributeName] ?: container.textView.textColor;
  NSFont *font = base[NSFontAttributeName] ?: container.textView.font;
  CGFloat y = NSMinY (line) + origin.y + [self locationForGlyphAtIndex:glyphs.location].y;
  y += strike ? -font.xHeight * 0.5 : MAX (1, -font.underlinePosition);
  NSRect r = [self boundingRectForGlyphRange:glyphs inTextContainer:container];
  CGFloat thickness = MAX (1, font.underlineThickness);
  if (style & NSUnderlineStyleThick) thickness *= 2;
  NSRect rule = NSMakeRect (NSMinX (r) + origin.x, y, NSWidth (r), thickness);
  [_frame fill:rule color:ink above:YES];
  if ((style & NSUnderlineStyleDouble) == NSUnderlineStyleDouble)
    [_frame fill:NSOffsetRect (rule, 0, 2 * thickness) color:ink above:YES];
}

- (void)drawUnderlineForGlyphRange:(NSRange)r underlineType:(NSUnderlineStyle)kind
                    baselineOffset:(CGFloat)b lineFragmentRect:(NSRect)line
            lineFragmentGlyphRange:(NSRange)range containerOrigin:(NSPoint)origin
{
  if (_frame) [self rule:r line:line origin:origin strike:NO style:kind];
  else [super drawUnderlineForGlyphRange:r underlineType:kind baselineOffset:b
                        lineFragmentRect:line lineFragmentGlyphRange:range containerOrigin:origin];
}

- (void)drawStrikethroughForGlyphRange:(NSRange)r strikethroughType:(NSUnderlineStyle)kind
                        baselineOffset:(CGFloat)b lineFragmentRect:(NSRect)line
                lineFragmentGlyphRange:(NSRange)range containerOrigin:(NSPoint)origin
{
  if (_frame) [self rule:r line:line origin:origin strike:YES style:kind];
  else [super drawStrikethroughForGlyphRange:r strikethroughType:kind baselineOffset:b
                             lineFragmentRect:line lineFragmentGlyphRange:range containerOrigin:origin];
}
@end

@interface CFMetalTextView ()
- (void)addCursorTo:(CFTextFrame *)packet;
@end

// One generation per pane and backing size. Rendering a complete scrolling
// document into its own texture would make memory scale with the file size.
@interface CFMetalViewport : NSObject
@property CALayer *owner;
@property EmacsMetalPresenter *presenter;
@property NSMutableArray *writers;
@property NSRect viewport;
@property CGFloat scale;
@property BOOL verify;
@end

@implementation CFMetalViewport
- (void)detach
{
  [_presenter detach];
  [_owner removeFromSuperlayer];
}
- (void)dealloc { [self detach]; }

- (IOSurfaceRef)writer:(size_t)width height:(size_t)height
{
  for (id entry in _writers)
    {
      IOSurfaceRef s = (__bridge IOSurfaceRef)entry;
      if (![_presenter ownsSurface:s] && !IOSurfaceIsInUse (s)) return s;
    }
  // Two queued pairs, one pending pair, and the current CPU writer.
  if (_writers.count >= 7) return NULL;
  IOSurfaceRef surface = [_presenter takeSpareSurface];
  if (!surface)
    surface = IOSurfaceCreate ((__bridge CFDictionaryRef)@{
      (__bridge id)kIOSurfaceWidth: @(width),
      (__bridge id)kIOSurfaceHeight: @(height),
      (__bridge id)kIOSurfaceBytesPerRow: @(IOSurfaceAlignProperty (kIOSurfaceBytesPerRow, width * 4)),
      (__bridge id)kIOSurfaceBytesPerElement: @4,
      (__bridge id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
  if (surface) [_writers addObject:CFBridgingRelease (surface)];
  return surface;
}

// Never let TextKit or the recorder escape with a reference to the
// borrowed bitmap. Draw and release it synchronously on the main thread.
- (void)paint:(NSRect)rect view:(CFMetalTextView *)view context:(CGContextRef)ctx
        scene:(EmacsMetalRecorder *)scene
{
  CFMetalLayoutManager *manager = (CFMetalLayoutManager *)view.layoutManager;
  [NSGraphicsContext saveGraphicsState];
  @try
    {
      NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:ctx
                                                                               flipped:YES];
      CGContextTranslateCTM (ctx, 0, CGBitmapContextGetHeight (ctx));
      CGContextScaleCTM (ctx, _scale, -_scale);
      CGContextTranslateCTM (ctx, -_viewport.origin.x, -_viewport.origin.y);
      CGContextClipToRect (ctx, rect);
      CGContextSetAllowsFontSubpixelPositioning (ctx, true);
      CGContextSetShouldSubpixelPositionFonts (ctx, true);
      CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
      [view.backgroundColor setFill];
      NSRectFill (rect);
      manager.scale = _scale;
      manager.origin = _viewport.origin;
      manager.scene = scene;
      NSPoint origin = view.textContainerOrigin;
      NSRange glyphs = [manager glyphRangeForBoundingRect:NSOffsetRect (rect, -origin.x, -origin.y)
                                         inTextContainer:view.textContainer];
      [manager drawBackgroundForGlyphRange:glyphs atPoint:origin];
      [manager drawGlyphsForGlyphRange:glyphs atPoint:origin];
      if (view.emphasizeCaret) [view addCursorTo:nil];
      CGContextFlush (ctx);
    }
  @finally
    {
      manager.scene = nil;
      [NSGraphicsContext restoreGraphicsState];
    }
}

- (BOOL)draw:(NSRect)dirty view:(CFMetalTextView *)view visible:(NSRect)visible
{
  uint64_t start = jank_clock ();
  size_t width = lround (NSWidth (visible) * _scale);
  size_t height = lround (NSHeight (visible) * _scale);
  // Bound IOSurface allocation even on pathological external display sizes.
  if (!width || !height || width > 16384 || height > 16384 || width * height > 16000000)
    return NO;
  if (!_writers) _writers = [NSMutableArray array];
  IOSurfaceRef writer = [self writer:width height:height];
  if (!writer || IOSurfaceLock (writer, 0, NULL) != kIOReturnSuccess) return NO;
  EmacsMetalRecorder *scene = [EmacsMetalRecorder new];
  struct emacs_scroll_plan scroll = {0};
  BOOL changed = NO;
  CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
  CGContextRef bitmap = CGBitmapContextCreate (IOSurfaceGetBaseAddress (writer), width, height,
    8, IOSurfaceGetBytesPerRow (writer), space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
  @try
    {
      if (!bitmap) return NO;
      if (!_presenter)
        {
          _owner = [CALayer layer];
          _owner.contentsScale = _scale;
          _owner.frame = visible;
          _presenter = [[EmacsMetalPresenter alloc] initWithParent:_owner surface:writer
                                                       colorSpace:space verify:_verify];
          if (!_presenter) return NO;
          [view.layer insertSublayer:_owner atIndex:0];
        }
      IOSurfaceRef old = _presenter.latestSurface;
      NSRect paint = visible;
      if (old && NSEqualRects (visible, _viewport))
        {
          NSRect clip = NSIntersectionRect (visible, NSIntegralRect (dirty));
          if (!NSIsEmptyRect (clip) && !NSEqualRects (clip, visible)
              && IOSurfaceLock (old, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess)
            {
              [_presenter repair:writer defer:NO];
              IOSurfaceUnlock (old, kIOSurfaceLockReadOnly, NULL);
              paint = clip;
            }
        }
      else if (old && NSMinX (visible) == NSMinX (_viewport))
        {
          // Hint only. The C++ damage engine verifies every retained row
          // against the complete new image before a history blit is legal.
          long dy = lround ((NSMinY (visible) - NSMinY (_viewport)) * _scale);
          if (dy && labs (dy) < height)
            {
              scroll.count = 1;
              scroll.moves[0] = (struct emacs_scroll_blit){
                0, MAX (dy, 0), MAX (-dy, 0), width, height - labs (dy)};
            }
        }
      _viewport = visible;
      _owner.frame = visible;
      [self paint:paint view:view context:bitmap scene:scene];
      struct emacs_damage clips = {0};
      NSRect pixels = NSIntegralRect (CGContextConvertRectToDeviceSpace (bitmap, paint));
      uint64_t bands = emacs_damage_bands (height, NSMinY (pixels), NSMaxY (pixels));
      emacs_damage_clip (&clips, width, bands, NSMinX (pixels), NSMaxX (pixels));
      changed = [_presenter recordChanges:writer bands:bands clips:&clips
                                    scroll:&scroll trace:NULL after:0];
    }
  @finally
    {
      if (bitmap) CGContextRelease (bitmap);
      CGColorSpaceRelease (space);
      IOSurfaceUnlock (writer, 0, NULL);
    }
  if (changed)
    [_presenter submit:writer scene:[scene freeze] scroll:scroll drawStart:start];
  return YES;
}
@end

static int requested = -1;

@implementation CFMetalTextView
{
  CFMetalViewport *metal;
  CFMetalCanvas *canvas;
  BOOL failed;
  BOOL enabled, verify;
  __weak NSClipView *clip;
  NSMutableArray *cursorObservers;
}

+ (int)rendererMode
{
  if (requested < 0)
    {
      const char *option = getenv ("EMACS_COCOA_METAL");
      requested = option && !strcmp (option, "verify") ? 2 :
        option && (!strcmp (option, "0") || !strcmp (option, "appkit")) ? 0 : 1;
    }
  return requested;
}

+ (void)setRendererMode:(int)mode
{
  if (mode >= 0 && mode <= 2) requested = mode;
}

- (void)updateRedrawPolicy
{
  // Background layout grows long documents below the viewport. Only
  // redraw for each size change while AppKit is reflowing live text.
  self.layerContentsRedrawPolicy = enabled && !verify && !self.inLiveResize
    ? NSViewLayerContentsRedrawOnSetNeedsDisplay : NSViewLayerContentsRedrawDuringViewResize;
}

- (void)applyRendererMode
{
  [canvas detach];
  canvas = nil;
  failed = NO;
  metal = nil;
  enabled = CFMetalTextView.rendererMode != 0;
  verify = CFMetalTextView.rendererMode == 2;
  if (enabled) self.wantsLayer = YES;
  [self updateRedrawPolicy];
  self.needsDisplay = YES;
}

- (void)setFrameSize:(NSSize)size
{
  NSSize old = self.visibleRect.size;
  [super setFrameSize:size];
  if (!NSEqualSizes (old, self.visibleRect.size)) CFCompositionMoved (self);
  if (canvas && !NSEqualSizes (old, self.visibleRect.size))
    [self setNeedsDisplayInRect:self.visibleRect];
}

- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame]))
    {
      // Set up the layout manager once, before the editor installs its
      // fold delegate and temporary attributes. A live renderer switch
      // must leave the TextKit object graph and selection untouched.
      [self.textContainer replaceLayoutManager:[CFMetalLayoutManager new]];
      [self applyRendererMode];
    }
  return self;
}

- (NSDictionary *)metalMetrics
{
  if (failed) return @{@"failed":@YES};
  return canvas ? canvas.metrics : metal.presenter.metrics;
}
- (NSData *)metalReadback { return canvas.readback; }

- (void)viewDidMoveToSuperview
{
  [super viewDidMoveToSuperview];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  if (clip)
    [center removeObserver:self name:NSViewBoundsDidChangeNotification object:clip];
  clip = self.enclosingScrollView.contentView;
  if (clip)
    {
      clip.postsBoundsChangedNotifications = YES;
      [center addObserver:self selector:@selector(viewportMoved:)
                     name:NSViewBoundsDidChangeNotification object:clip];
    }
}

- (void)viewDidChangeBackingProperties
{
  [super viewDidChangeBackingProperties];
  CFCompositionMoved (self);
  if (enabled) [self setNeedsDisplayInRect:self.visibleRect];
}

- (void)viewportMoved:(NSNotification *)note
{
  CFCompositionMoved (self);
  if (metal || canvas) [self setNeedsDisplayInRect:self.visibleRect];
}

- (void)viewWillStartLiveResize
{
  [super viewWillStartLiveResize];
  if (!enabled) return;
  // Width changes can reflow every visible line, even on a shrink.
  self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
  [self setNeedsDisplayInRect:self.visibleRect];
}

- (void)viewDidEndLiveResize
{
  [super viewDidEndLiveResize];
  [self updateRedrawPolicy];
  if (enabled) [self setNeedsDisplayInRect:self.visibleRect];
}

- (void)viewWillMoveToWindow:(NSWindow *)window
{
  if (window != self.window)
    {
      metal = nil;
      [canvas detach];
      canvas = nil;
      [self removeCursorObservers];
      if (window)
        {
          cursorObservers = [NSMutableArray array];
          __weak CFMetalTextView *weak = self;
          for (NSString *name in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                                   NSTextViewDidChangeSelectionNotification])
            {
              id source = [name isEqual:NSTextViewDidChangeSelectionNotification] ? (id)self : window;
              [cursorObservers addObject:[NSNotificationCenter.defaultCenter addObserverForName:name
                object:source queue:nil usingBlock:^(NSNotification *note) { [weak refreshCursor:note]; }]];
            }
        }
    }
  [super viewWillMoveToWindow:window];
}

- (void)removeCursorObservers
{
  for (id token in cursorObservers) [NSNotificationCenter.defaultCenter removeObserver:token];
  cursorObservers = nil;
}

- (void)dealloc
{
  [self removeCursorObservers];
}

- (void)refreshCursor:(NSNotification *)notification
{
  // A selection notification can arrive while NSTextStorage is still
  // editing. Asking for glyph bounds then can typeset a whole paragraph
  // just before TextKit invalidates it again.
  if (self.emphasizeCaret || (canvas && self.editable))
    [self setNeedsDisplayInRect:self.visibleRect avoidAdditionalLayout:YES];
}

- (void)setEmphasizeCaret:(BOOL)value
{
  if (_emphasizeCaret == value) return;
  _emphasizeCaret = value;
  [self setNeedsDisplayInRect:self.visibleRect];
}

- (void)setHighlightedLinePosition:(NSUInteger)position
{
  if (_highlightedLinePosition == position) return;
  _highlightedLinePosition = position;
  [self setNeedsDisplayInRect:self.visibleRect avoidAdditionalLayout:YES];
}

- (void)setCursorStyle:(NSInteger)value
{
  if (_cursorStyle == value) return;
  _cursorStyle = value;
  [self refreshCursor:nil];
}

- (BOOL)becomeFirstResponder
{
  BOOL ok = [super becomeFirstResponder];
  if (ok) [self refreshCursor:nil];
  return ok;
}

- (BOOL)resignFirstResponder
{
  BOOL ok = [super resignFirstResponder];
  if (ok) [self refreshCursor:nil];
  return ok;
}

// TextKit supplies insertion geometry for bidi and composed characters.
// Only a box or underline needs the width of the next cluster.
- (NSRect)caretRectForStyle:(CFCursorStyle)style
{
  NSRect r = [self firstRectForCharacterRange:self.selectedRange actualRange:NULL];
  r = [self convertRect:[self.window convertRectFromScreen:r] fromView:nil];
  if (style == CFCursorBar || style == CFCursorWideBar) return r;
  NSUInteger at = self.selectedRange.location;
  NSFont *font = self.typingAttributes[NSFontAttributeName] ?: self.font;
  r.size.width = font ? [@"0" sizeWithAttributes:@{NSFontAttributeName:font}].width : 8;
  if (at < self.string.length && ![NSCharacterSet.newlineCharacterSet characterIsMember:[self.string characterAtIndex:at]])
    {
      NSRange cluster = [self.string rangeOfComposedCharacterSequenceAtIndex:at];
      NSRect glyph = [self firstRectForCharacterRange:cluster actualRange:NULL];
      if (glyph.size.width > 0 && glyph.size.width < 3 * r.size.height)
        r = [self convertRect:[self.window convertRectFromScreen:glyph] fromView:nil];
    }
  return r;
}

- (void)addCursorTo:(CFTextFrame *)packet
{
  // A live PTY owns the caret in its read-only transcript.
  if ((!self.editable && !self.emphasizeCaret) || self.window.firstResponder != self || self.selectedRange.length
      || (!self.window.isKeyWindow && !self.emphasizeCaret)) return;
  CFCursorStyle style = self.cursorStyle;
  if (self.hasMarkedText) style = CFCursorBar;
  else if (self.emphasizeCaret && style == CFCursorBar) style = CFCursorWideBar;
  cf_draw_cursor (packet, [self caretRectForStyle:style], self.insertionPointColor,
                  style, self.window.backingScaleFactor);
}

- (void)drawDirect:(NSRect)visible scale:(CGFloat)scale
{
  CFTimeInterval start = CACurrentMediaTime ();
  if (!canvas) canvas = [[CFMetalCanvas alloc] initWithView:self visible:visible scale:scale];
  if (!canvas || canvas.failed)
    {
      [canvas detach];
      canvas = nil;
      enabled = NO;
      failed = YES;
      self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
      self.needsDisplay = YES;
      return;
    }
  CFTextFrame *packet = [[CFTextFrame alloc] initWithView:self visible:visible scale:scale];
  if (_inputTimer) packet.timer = [_inputTimer frameStartingAt:start];
  CFMetalLayoutManager *manager = (CFMetalLayoutManager *)self.layoutManager;
  NSPoint origin = self.textContainerOrigin;
  NSRange glyphs = [manager glyphRangeForBoundingRect:NSOffsetRect (visible, -origin.x, -origin.y)
                                     inTextContainer:self.textContainer];
  // TextKit calls the layout primitives above. They emit only geometry
  // and colors. In particular there is no bitmap proportional to the view.
  [NSGraphicsContext saveGraphicsState];
  manager.frame = packet;
  @try
    {
      [manager drawBackgroundForGlyphRange:glyphs atPoint:origin];
      [manager drawGlyphsForGlyphRange:glyphs atPoint:origin];
    }
  @finally
    {
      manager.frame = nil;
      [NSGraphicsContext restoreGraphicsState];
    }
  [self addCursorTo:packet];
  [canvas submit:packet visible:visible start:start];
}

- (void)drawInsertionPointInRect:(NSRect)r color:(NSColor *)color turnedOn:(BOOL)on
{
  if (canvas || (self.emphasizeCaret && !self.hasMarkedText)) return;
  [super drawInsertionPointInRect:r color:color turnedOn:on];
}

// Keep AppKit blinking and marked text native. Steady carets use the
// same TextKit geometry during fallback, live resize and renderer changes.
- (void)drawBacking:(NSRect)dirty
{
  [super drawRect:dirty];
  if (self.emphasizeCaret && !self.hasMarkedText) [self addCursorTo:nil];
}

- (void)drawRect:(NSRect)dirty
{
  if (!NSGraphicsContext.currentContext.isDrawingToScreen
      || ([self.window isKindOfClass:CFMetalWindow.class] && ((CFMetalWindow *)self.window).drawingSnapshot))
    {
      if (self.captureDraft) [self drawBacking:dirty];
      else [super drawRect:dirty];
      return;
    }
  if (!enabled)
    {
      CFFrameTimer timer = _inputTimer ? [_inputTimer frameStartingAt:CACurrentMediaTime ()] : nil;
      [self drawBacking:dirty];
      if (timer) timer (CFFrameAppKitDrawn, CACurrentMediaTime ());
      return;
    }
  CGFloat scale = self.window.backingScaleFactor;
  NSRect clipped = NSIntersectionRect (self.bounds, self.visibleRect);
  NSRect visible = [self convertRectFromBacking:NSIntegralRect ([self convertRectToBacking:clipped])];
  if (!verify)
    {
      [CATransaction begin];
      [CATransaction setDisableActions:YES];
      BOOL ready = self.layer && self.drawsBackground && scale > 0
        && !NSIsEmptyRect (visible) && [self.layoutManager isKindOfClass:CFMetalLayoutManager.class];
      if (canvas && (!ready || ![canvas matches:self visible:visible scale:scale]))
        {
          [canvas detach];
          canvas = nil;
        }
      BOOL prime = !canvas;
      if (ready) [self drawDirect:visible scale:scale];
      [CATransaction commit];
      if ((!canvas || prime) && !NSIsEmptyRect (visible)) [self drawBacking:dirty];
      return;
    }
  BOOL ready = !self.inLiveResize && !self.hasMarkedText && !NSIsEmptyRect (visible)
    && self.layer && self.drawsBackground && (scale == 1 || scale == 2)
    && [self.layoutManager isKindOfClass:CFMetalLayoutManager.class];
  BOOL drew = NO;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  if (metal && (!ready || !NSEqualSizes (visible.size, metal.viewport.size)
                || scale != metal.scale || metal.owner.superlayer != self.layer))
    {
      metal = nil;
      [self setNeedsDisplayInRect:visible];
    }
  if (ready)
    {
      BOOL first = !metal;
      if (first)
        {
          metal = [CFMetalViewport new];
          metal.scale = scale;
          metal.verify = verify;
        }
      if (![metal draw:dirty view:self visible:visible])
        {
          enabled = NO;
          metal = nil;
          [self setNeedsDisplayInRect:visible];
        }
      else
        drew = !first;
    }
  [CATransaction commit];
  // Prime the backing during first drawable acquisition. TextKit stays
  // live for the native caret, hit testing, accessibility and marked text.
  if (!drew) [self drawBacking:dirty];
}
@end
