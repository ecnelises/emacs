// SPDX-License-Identifier: GPL-3.0-or-later
// Main-thread adapter. No Scheme callback or borrowed bytevector
// survives an FFI call. Scheme pulls edits after AppKit dispatch.
#import "chez-grid.h"
#import "chez-metal.h"
#import <ImageIO/ImageIO.h>
#import <IOKit/hidsystem/IOLLEvent.h>

@interface CFCodeView : CFMetalTextView <NSLayoutManagerDelegate, CFTerminalTarget>
@property (copy) NSIndexSet *maskedStars, *inlineHidden, *inlineLabels;
@property (copy) NSIndexSet *inlinePictures;
@property BOOL hasOrgLayout, hasOrgNumbers, hasInlayHints;
@property NSFont *fixedFace, *variableFace;
@property CGFloat documentLineHeight, documentBaseline;
@property NSArray<NSFont *> *styleFonts;
@property NSUInteger styledEnd;
@property BOOL prepareFonts, estimateHeight;
@property BOOL foregroundOnly;
@property BOOL bindPrintableKeys;
@property (weak) NSTextView *terminalInput;
@property NSArray *orgColors;
@property NSUInteger anchor;
@property NSTrackingArea *workbenchTracking;
@property NSRange workbenchHover, workbenchPoint;
- (void)highlightWorkbench:(NSRange)hover;
@property (copy) NSArray<NSValue *> *preeditRules;
@property NSRange pendingPreedit;
@end

@interface CFEditingWindow : NSObject
  <NSApplicationDelegate, NSWindowDelegate, NSTextStorageDelegate>
@property CFMetalWindow *window;
@property int frameID;
@property NSTextView *view;
@property NSMutableDictionary<NSNumber *, NSScrollView *> *panes;
@property NSString *tree;
@property CFGridView *terminal;
@property CFTerminalInput *terminalInput;
@property NSSplitView *split;
@property NSScrollView *sidebar;
@property CFMetalTextView *status;
@property NSArray<NSColor *> *syntaxColors;
@property NSMenu *commands;
@property NSSet<NSString *> *keyRoots, *rightKeyRoots;
@property NSTextField *keyHints;
@property NSMutableDictionary<NSString *, NSMenu *> *groups;
@property NSMutableArray<NSString *> *files;
@property int action;
@property BOOL syncing, pendingKey, suggestion, numericArgument, recordingMacro, writingMode, pageMode;
@property unsigned termSession;
@property BOOL scrolled;
@property CFTimeInterval lastScrollPaint;
@property NSUInteger prefix, suffix, baseLength;
@property NSUInteger clickOffset;
@property NSRange lastSelection;
@property NSUInteger inputAnchor, inputPoint;
@property NSData *payload;
// A changed selection is delivered and acknowledged before a queued key.
// Keep its input independent of the payload of the event being delivered.
@property NSData *pendingInput;
@property NSData *copied;
@property BOOL pasted, composed;
@end

// Scheme owns frame lifetimes. The active host consumes input, while
// passive painting temporarily points host at another frame on this thread.
static CFEditingWindow *host, *applicationHost;
static NSMutableDictionary<NSNumber *, CFEditingWindow *> *frames;
static int pendingFrame, closingFrame;
// Quit belongs to the application, even when focus moves to another
// frame or a command is reading input in the minibuffer.
static BOOL quitPending;

// A prefix is still being read by the document. This overlay must not
// become first responder, intercept a click, or modify the text storage.
@interface CFKeyHints : NSTextField
@end
@implementation CFKeyHints
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

// NSTextView.font can be nil for mixed text, or reflect the fallback
// face at point. Widgets must always start with the configured family.
static NSFont *
pane_font (CFCodeView *v, BOOL proportional, CGFloat delta, BOOL bold)
{
  NSFont *face = proportional ? v.variableFace : v.fixedFace;
  face = face ?: v.font ?: [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];
  NSFontManager *fonts = NSFontManager.sharedFontManager;
  if (delta) face = [fonts convertFont:face toSize:MAX (11, face.pointSize + delta)] ?: face;
  if (bold) face = [fonts convertFont:face toHaveTrait:NSBoldFontMask] ?: face;
  return face;
}

static NSFont *
editor_font (BOOL proportional, CGFloat delta, BOOL bold)
{
  return pane_font ((CFCodeView *)host.view, proportional, delta, bold);
}

// Family matching can return Medium or Text even for a zero weight trait.
// Prefer a named Regular face, including families whose PostScript name
// omits the suffix (e.g. IBMPlexMono).
static NSFont *
family_face (NSString *name, CGFloat size, NSFontWeight weight)
{
  NSFontManager *manager = NSFontManager.sharedFontManager;
  NSFont *named = [NSFont fontWithName:name size:size];
  NSString *family = named.familyName ?: name;
  if (weight == NSFontWeightRegular)
    for (NSArray *member in [manager availableMembersOfFontFamily:family])
      if ([member[1] caseInsensitiveCompare:@"Regular"] == NSOrderedSame)
        {
          NSFont *regular = [NSFont fontWithName:member[0] size:size];
          if (regular) return regular;
        }
  NSFontDescriptor *descriptor = [NSFontDescriptor fontDescriptorWithFontAttributes:
    @{NSFontFamilyAttribute:family, NSFontTraitsAttribute:@{NSFontWeightTrait:@(weight)}}];
  NSFont *matched = [NSFont fontWithDescriptor:descriptor size:size];
  return [matched.familyName isEqual:family] ? matched : named;
}

static NSFont *
configured_font (const char *name, CGFloat size, const char *han, BOOL variable,
                 NSFontWeight weight, NSFontWeight han_weight)
{
  NSFont *font = family_face ([NSString stringWithUTF8String:name], size, weight);
  if (!font) font = variable ? [NSFont systemFontOfSize:size weight:weight] :
    [NSFont monospacedSystemFontOfSize:size weight:weight];
  NSMutableArray *cascade = [NSMutableArray array];
  // Specifying a single Han face as the entire cascade cuts off symbol
  // and emoji fallback. Retain Core Text's language-aware list too.
  if (*han)
    {
      NSFont *fallback = family_face ([NSString stringWithUTF8String:han], size, han_weight);
      if (fallback) [cascade addObject:fallback.fontDescriptor];
    }
  for (NSString *fallback in @[@"Apple Symbols", @"Apple Color Emoji"])
    [cascade addObject:[NSFontDescriptor fontDescriptorWithFontAttributes:@{NSFontFamilyAttribute:fallback}]];
  NSArray *defaults = CFBridgingRelease (CTFontCopyDefaultCascadeListForLanguages (
    (__bridge CTFontRef)font, NULL));
  if (defaults) [cascade addObjectsFromArray:defaults];
  NSFontDescriptor *face = [font.fontDescriptor fontDescriptorByAddingAttributes:
    @{NSFontCascadeListAttribute:cascade}];
  return [NSFont fontWithDescriptor:face size:size] ?: font;
}

// Reserve space for both scripts before typing the first Han character.
// Use the configured cascade, including a system fallback when no Han
// family was specified. Measure once per appearance, never per keystroke.
static void
measure_document_lines (CFCodeView *view)
{
  NSLayoutManager *layout = view.layoutManager;
  NSString *sample = @"中";
  NSFont *han = CFBridgingRelease (CTFontCreateForString ((__bridge CTFontRef)view.fixedFace,
                                                          (__bridge CFStringRef)sample, CFRangeMake (0, 1)));
  CGFloat above = 0, below = 0;
  for (NSFont *face in [view.styleFonts arrayByAddingObject:han ?: view.fixedFace])
    {
      CGFloat baseline = [layout defaultBaselineOffsetForFont:face];
      above = MAX (above, baseline);
      below = MAX (below, [layout defaultLineHeightForFont:face] - baseline);
    }
  view.documentBaseline = ceil (above);
  view.documentLineHeight = view.documentBaseline + ceil (below);
}

// Let TextKit shape the actual face, including its fallback cascade. A
// simulated stroke changes the shape of small counters and CJK strokes.
static NSFont *
styled_font (NSFont *base, NSFontTraitMask traits, const char *han)
{
  NSFontManager *fonts = NSFontManager.sharedFontManager;
  NSFont *face = [fonts convertFont:base toHaveTrait:traits] ?: base;
  NSMutableArray *cascade = [[base.fontDescriptor objectForKey:NSFontCascadeListAttribute] mutableCopy];
  if (!cascade.count) return face;
  if (*han && (traits & NSBoldFontMask))
    {
      NSFont *cjk = [fonts fontWithFamily:[NSString stringWithUTF8String:han]
                                 traits:NSBoldFontMask weight:9 size:base.pointSize];
      if (cjk) cascade[0] = cjk.fontDescriptor;
    }
  NSFontDescriptor *descriptor = [face.fontDescriptor fontDescriptorByAddingAttributes:
    @{NSFontCascadeListAttribute:cascade}];
  return [NSFont fontWithDescriptor:descriptor size:base.pointSize] ?: face;
}

// The tag follows insertions/deletions in the native text storage. Only
// change fonts where a style actually changed, so scrolling and editing
// don't repeatedly invalidate the layout of the entire document.
static NSAttributedStringKey const styledFace = @"CFStyledFace";

// Bound searches for stale font tags by the last place a tag could
// have moved to. Deletions can leave a conservative overestimate until
// the next styling pass. Track native input and mirrored splices alike.
static void
extend_style_bound (CFCodeView *v, NSUInteger start, NSInteger delta)
{
  if (delta > 0 && start < v.styledEnd) v.styledEnd += (NSUInteger)delta;
}

// An insertion can inherit the font run just before it (including a Han
// fallback face) even when the input method supplied no marked text. Only
// inspect the inserted range. The usual single, unstyled run needs no edit.
static void
plain_inserted_face (CFCodeView *v, NSRange range)
{
  if (!range.length || !v.fixedFace) return;
  NSTextStorage *storage = v.textStorage;
  NSRange run;
  NSDictionary *attrs = [storage attributesAtIndex:range.location effectiveRange:&run];
  if (NSMaxRange (run) >= NSMaxRange (range) && !attrs[styledFace]
      && [v.fixedFace isEqual:attrs[NSFontAttributeName]])
    return;
  [storage beginEditing];
  [storage removeAttribute:styledFace range:range];
  [storage addAttribute:NSFontAttributeName value:v.fixedFace range:range];
  [storage endEditing];
}

static void
apply_face (CFCodeView *v, NSRange range, unsigned traits)
{
  if (!traits)
    {
      if (range.location >= v.styledEnd) return;
      range.length = MIN (range.length, v.styledEnd - range.location);
    }
  NSTextStorage *storage = v.textStorage;
  NSFont *face = v.styleFonts[traits];
  NSUInteger end = NSMaxRange (range);
  while (range.location < end)
    {
      NSRange run;
      NSFont *old = [storage attribute:styledFace atIndex:range.location
                 longestEffectiveRange:&run inRange:range];
      if (traits ? ![face isEqual:old] : old != nil)
        {
          if (traits) [storage addAttribute:styledFace value:face range:run];
          else [storage removeAttribute:styledFace range:run];
          [storage addAttribute:NSFontAttributeName value:face range:run];
        }
      range = NSMakeRange (NSMaxRange (run), end - NSMaxRange (run));
    }
}

// The clip view remains visible past the end of short documents and
// while TextKit recomputes the document height after a font change.
static void
viewport_background (NSScrollView *scroll, NSColor *paper)
{
  scroll.drawsBackground = YES;
  scroll.backgroundColor = paper;
  scroll.contentView.drawsBackground = YES;
  scroll.contentView.backgroundColor = paper;
  scroll.verticalScrollElasticity = NSScrollElasticityNone;
  scroll.horizontalScrollElasticity = NSScrollElasticityNone;
}

#import "chez-minibuffer.h"

// Match the rope's LF rank. TextKit also breaks at bare CR and Unicode
// paragraph separators, but those fragments still belong to the same row.
static NSUInteger
logical_line_end (NSString *s, NSUInteger pos)
{
  NSRange lf = [s rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange (pos, s.length - pos)];
  return lf.location == NSNotFound ? s.length : NSMaxRange (lf);
}

// These labels belong to the viewport, not the text storage. A pinned
// heading must never move text offsets, cover the insertion point, or
// appear in a save, find, clipboard or input method composition.
@interface CFTableRuler : NSRulerView
@property (copy) NSArray<NSString *> *lines;
@property NSFont *labelFont;
@property CGFloat lineHeight;
@end

@implementation CFTableRuler
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty
{
  // A dirty region can include the sibling clip view on Sonoma.
  // Constrain labels and the separator as well as the opaque fill.
  dirty = NSIntersectionRect (dirty, self.bounds);
  if (NSIsEmptyRect (dirty)) return;
  [NSGraphicsContext saveGraphicsState];
  NSRectClip (dirty);
  NSTextView *view = (NSTextView *)self.clientView;
  NSColor *fg = view.textColor ?: NSColor.textColor;
  [(view.backgroundColor ?: NSColor.textBackgroundColor) setFill];
  NSRectFill (dirty);
  [[fg colorWithAlphaComponent:0.065] setFill];
  NSRectFillUsingOperation (dirty, NSCompositingOperationSourceOver);
  NSDictionary *attributes = @{NSFontAttributeName:self.labelFont, NSForegroundColorAttributeName:fg};
  CGFloat x = view.textContainerOrigin.x + view.textContainer.lineFragmentPadding;
  CGFloat y = 3;
  for (NSString *s in self.lines)
    {
      [s drawAtPoint:NSMakePoint (x, y) withAttributes:attributes];
      y += self.lineHeight;
    }
  [[fg colorWithAlphaComponent:0.23] setFill];
  NSRectFillUsingOperation (NSMakeRect (0, NSMaxY (self.bounds) - 1, self.bounds.size.width, 1),
                            NSCompositingOperationSourceOver);
  [NSGraphicsContext restoreGraphicsState];
}
@end

static void
rulers_visible (NSScrollView *scroll, BOOL numbers)
{
  BOOL visible = numbers || scroll.hasHorizontalRuler;
  if (scroll.hasVerticalRuler != numbers) scroll.hasVerticalRuler = numbers;
  if (scroll.rulersVisible != visible) scroll.rulersVisible = visible;
}

// Save the line containing each 4K UTF-16 boundary. A distant drag
// then needs one linear scan of new blocks, not one NSString search
// per intervening line on each reversal.
enum { rulerStride = 4096 };
typedef struct { NSUInteger start, row; } RulerCheckpoint;

// Draw only visible logical lines. Wrapped fragments never receive
// additional numbers. Keep a nearby line start as the scroll anchor.
@interface CFLineRuler : NSRulerView
@property NSUInteger anchor, row, diagnostic;
@property NSMutableData *checkpoints;
@property NSUInteger numberStyle, currentLine, digits;
@property (copy) NSDictionary<NSNumber *, NSNumber *> *buildLines;
@property NSFont *labelFont, *currentFont;
@property NSColor *numberColor;
@property CFMetalCanvas *canvas;
@property CFTextFrame *packet;
@property BOOL metalFailed;
@end

@implementation CFLineRuler
- (BOOL)isFlipped { return YES; }
- (NSColor *)backgroundColor { return [(NSTextView *)self.clientView backgroundColor]; }
- (NSDictionary *)metalMetrics { return self.canvas.metrics; }
- (NSData *)metalReadback { return self.canvas.readback; }
- (void)viewWillMoveToWindow:(NSWindow *)window
{
  if (window != self.window)
    {
      [self.canvas detach];
      self.canvas = nil;
    }
  [super viewWillMoveToWindow:window];
}
- (void)viewDidEndLiveResize
{
  [super viewDidEndLiveResize];
  self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)rect
{
  if (((CFMetalWindow *)self.window).drawingSnapshot)
    {
      [super drawRect:rect];
      return;
    }
  CGFloat scale = self.window.backingScaleFactor;
  NSRect visible = NSIntersectionRect (self.visibleRect, self.bounds);
  BOOL direct = !self.metalFailed && CFMetalTextView.rendererMode == 1
    && NSGraphicsContext.currentContext.isDrawingToScreen
    && !NSIsEmptyRect (visible) && self.numberStyle && self.layer && scale > 0;
  // Match the text viewport so Core Animation never stretches the
  // rounded drawable to a fractional gutter width or height.
  if (direct)
    visible = [self convertRectFromBacking:NSIntegralRect ([self convertRectToBacking:visible])];
  if (self.canvas && (!direct || ![self.canvas matches:self visible:visible scale:scale]))
    {
      [self.canvas detach];
      self.canvas = nil;
    }
  if (direct)
    {
      [CATransaction begin];
      [CATransaction setDisableActions:YES];
      if (!self.canvas)
        self.canvas = [[CFMetalCanvas alloc] initWithView:self visible:visible scale:scale];
      if (!self.canvas || self.canvas.failed)
        {
          [self.canvas detach];
          self.canvas = nil;
          self.metalFailed = YES;
        }
      else
        {
          CFTimeInterval start = CACurrentMediaTime ();
          self.packet = [[CFTextFrame alloc] initWithView:self visible:visible scale:scale];
          [self drawHashMarksAndLabelsInRect:visible];
          [self.canvas submit:self.packet visible:visible start:start];
          self.packet = nil;
          [CATransaction commit];
          return;
        }
      [CATransaction commit];
    }
  [super drawRect:rect];
}
- (void)measure
{
  CGFloat advance = [@"0" sizeWithAttributes:@{NSFontAttributeName:self.currentFont}].width;
  CGFloat width = ceil (self.digits * advance) + 14;
  if (self.ruleThickness != width)
    self.ruleThickness = width;
}
- (NSUInteger)numberForLine:(NSUInteger)line
{
  if (self.numberStyle != 2 || line == self.currentLine)
    return line;
  return line > self.currentLine ? line - self.currentLine : self.currentLine - line;
}
- (void)drawLine:(NSUInteger)line fragment:(NSRect)r problem:(BOOL)problem
{
  NSTextView *v = (NSTextView *)self.clientView;
  NSPoint p = [self convertPoint:NSMakePoint (0, NSMinY (r) + v.textContainerOrigin.y) fromView:v];
  BOOL current = line == self.currentLine;
  NSString *text = [NSString stringWithFormat:@"%lu", (unsigned long)[self numberForLine:line]];
  NSInteger level = self.buildLines[@(line)].integerValue;
  NSColor *color = problem || level == 2 ? host.syntaxColors[6] : level == 1 ? host.syntaxColors[4]
                     : current ? v.insertionPointColor : self.numberColor;
  if (self.packet)
    {
      NSFont *font = current ? self.currentFont : self.labelFont;
      CTFontRef face = (__bridge CTFontRef)font;
      NSUInteger n = text.length;
      if (n > 24) return;
      UniChar digits[24];
      CGGlyph glyphs[24];
      CGPoint points[24];
      CGSize advances[24];
      [text getCharacters:digits range:NSMakeRange (0, n)];
      CTFontGetGlyphsForCharacters (face, digits, glyphs, n);
      CGFloat width = CTFontGetAdvancesForGlyphs (face, kCTFontOrientationHorizontal, glyphs, advances, n);
      CGFloat x = self.ruleThickness - width - 7;
      CGFloat y = p.y + (NSHeight (r) + font.ascender + font.descender) * .5;
      for (NSUInteger i = 0; i < n; i++)
        {
          points[i] = CGPointMake (x, y);
          x += advances[i].width;
        }
      [self.packet glyphs:glyphs positions:points count:n font:font ink:color bold:NO italic:NO];
      return;
    }
  NSDictionary *attrs = @{NSFontAttributeName: current ? self.currentFont : self.labelFont,
                          NSForegroundColorAttributeName:color};
  NSSize size = [text sizeWithAttributes:attrs];
  [text drawAtPoint:NSMakePoint (self.ruleThickness - size.width - 7,
                                 p.y + (NSHeight (r) - size.height) / 2)
     withAttributes:attrs];
}
- (void)seekNear:(NSUInteger)start text:(NSString *)text
{
  NSUInteger target = start / rulerStride;
  NSUInteger count = self.checkpoints.length / sizeof (RulerCheckpoint);
  RulerCheckpoint mark = {0, 0};
  if (target)
    {
      if (!self.checkpoints) self.checkpoints = [NSMutableData data];
      if (count)
        mark = ((const RulerCheckpoint *)self.checkpoints.bytes)[MIN (count, target) - 1];
      unichar buffer[rulerStride];
      for (NSUInteger block = count; block < target; ++block)
        {
          NSUInteger at = block * rulerStride;
          [text getCharacters:buffer range:NSMakeRange (at, rulerStride)];
          for (NSUInteger i = 0; i < rulerStride; ++i)
            if (buffer[i] == '\n') { mark.start = at + i + 1; ++mark.row; }
          [self.checkpoints appendBytes:&mark length:sizeof mark];
        }
    }
  self.anchor = mark.start;
  self.row = mark.row;
}

- (void)drawHashMarksAndLabelsInRect:(NSRect)rect
{
  if (!self.numberStyle) return;
  NSTextView *v = (NSTextView *) self.clientView;
  if (!self.packet)
    {
      [v.backgroundColor setFill];
      NSRectFill (NSIntersectionRect (rect, self.bounds));
    }
  if (self.numberStyle == 3) return; // Reserved, blank terminal gutter.
  NSString *s = v.string;
  NSLayoutManager *layout = v.layoutManager;
  NSIndexSet *hidden = ((CFCodeView *)v).hiddenCharacters;
  NSRect visible = NSOffsetRect (v.visibleRect, -v.textContainerOrigin.x, -v.textContainerOrigin.y);
  NSRange glyphs = [layout glyphRangeForBoundingRect:visible inTextContainer:v.textContainer];
  // Empty buffers and the blank line following a final newline have
  // no glyph of their own. TextKit gives them an extra line fragment.
  BOOL extra = (!s.length || [s characterAtIndex:s.length - 1] == '\n')
    && layout.extraLineFragmentTextContainer == v.textContainer
    && NSIntersectsRect (visible, layout.extraLineFragmentRect);
  if (!glyphs.length && !extra) return;
  NSUInteger start = glyphs.length ? [layout characterIndexForGlyphAtIndex:glyphs.location] : s.length;
  if (layout.allowsNonContiguousLayout
      && (start < self.anchor || start - self.anchor >= rulerStride))
    [self seekNear:start text:s];
  else if (self.anchor > s.length || start < self.anchor / 2)
    self.anchor = self.row = 0;
  NSUInteger pos = self.anchor, line = self.row;
  while (pos > start)
    {
      NSRange lf = [s rangeOfString:@"\n" options:NSLiteralSearch | NSBackwardsSearch
                              range:NSMakeRange (0, pos - 1)];
      pos = lf.location == NSNotFound ? 0 : NSMaxRange (lf);
      --line;
    }
  while (pos < start)
    {
      NSUInteger end = logical_line_end (s, pos);
      if (end > start) break;
      pos = end;
      ++line;
    }
  self.anchor = pos;
  self.row = line;
  while (pos < s.length)
    {
      NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:pos];
      if (glyph >= NSMaxRange (glyphs)) break;
      NSUInteger end = logical_line_end (s, pos);
      ++line;
      // A folded section keeps its final newline. When the final line
      // is empty that glyph is visible, but it still ends the heading.
      if (!(pos && [hidden containsIndex:pos - 1])
          && !([layout propertyForGlyphAtIndex:glyph] & NSGlyphPropertyNull))
        {
          NSRect r = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
          [self drawLine:line fragment:r problem:pos <= self.diagnostic && self.diagnostic < end];
        }
      pos = end;
    }
  if (extra && pos == s.length)
    [self drawLine:line + 1 fragment:layout.extraLineFragmentRect problem:NO];
}
@end

static void
invalidate_lines (NSTextView *view, NSUInteger start)
{
  CFLineRuler *ruler = (CFLineRuler *)view.enclosingScrollView.verticalRulerView;
  if (![ruler isKindOfClass:CFLineRuler.class]) return;
  if (start <= ruler.anchor)
    ruler.anchor = ruler.row = 0;
  NSUInteger valid = start / rulerStride * sizeof (RulerCheckpoint);
  if (ruler.checkpoints.length > valid) ruler.checkpoints.length = valid;
  ruler.needsDisplay = YES;
}

static NSColor *
rgb (unsigned value)
{
  return [NSColor colorWithSRGBRed:(value >> 16) / 255.0 green:((value >> 8) & 255) / 255.0
                              blue:(value & 255) / 255.0 alpha:1];
}

static BOOL
long_input_line (NSString *text, NSUInteger point)
{
  // Bound both searches. Look away from the insertion site so a short
  // line in a large file only examines its adjacent characters.
  const NSUInteger span = 32768;
  if (text.length < span || point > text.length) return NO;
  NSCharacterSet *breaks = NSCharacterSet.newlineCharacterSet;
  return (point >= span
          && [text rangeOfCharacterFromSet:breaks options:NSBackwardsSearch
                                     range:NSMakeRange (point - span, span)].location == NSNotFound)
    || (text.length - point >= span
        && [text rangeOfCharacterFromSet:breaks options:0
                                   range:NSMakeRange (point, span)].location == NSNotFound);
}

// Let AppKit resolve input methods and key bindings before interpreting
// newline and tab. Paste and marked-text commits remain literal input.
@implementation CFCodeView
- (NSTextInputContext *)inputContext { return self.terminalInput.inputContext ?: super.inputContext; }
// Explicit AppKit scroll selectors remain viewport-only.
// Animating a long jump asks TextKit and the syntax engine to visit every
// intervening viewport. Scroll once, without changing the selection.
- (void)jumpToVerticalPosition:(CGFloat)y
{
  NSScrollView *scroll = self.enclosingScrollView;
  NSClipView *clip = scroll.contentView;
  NSRect target = clip.bounds;
  NSPoint old = target.origin;
  target.origin.y = y;
  [clip scrollToPoint:[clip constrainBoundsRect:target].origin];
  [scroll reflectScrolledClipView:clip];
  // A discrete jump has no intermediate views to coalesce. Publish
  // the final viewport even if the preceding scroll just finished.
  if (!NSEqualPoints (old, clip.bounds.origin)
      && [self.window.delegate isKindOfClass:CFEditingWindow.class])
    ((CFEditingWindow *)self.window.delegate).lastScrollPaint = 0;
}

- (void)scrollToBeginningOfDocument:(id)sender
{
  // Let the clip view include a pinned header's negative top inset.
  [self jumpToVerticalPosition:NSMinY (self.bounds) - NSHeight (self.visibleRect)];
}

- (void)scrollToEndOfDocument:(id)sender
{
  // Background layout may still be growing the view on the first End.
  if (self.layoutManager.allowsNonContiguousLayout && self.string.length)
    [self.layoutManager ensureLayoutForCharacterRange:NSMakeRange (self.string.length - 1, 1)];
  else if (self.layoutManager.firstUnlaidCharacterIndex < self.string.length)
    [self.layoutManager ensureLayoutForTextContainer:self.textContainer];
  [self jumpToVerticalPosition:NSMaxY (self.bounds)];
}

// TextKit publishes an ordered range. Preserve the fixed endpoint
// through shift-extension and through a drag in either direction.
- (NSUInteger)activeEnd
{
  NSRange r = self.selectedRange;
  return self.anchor == NSMaxRange (r) ? r.location : NSMaxRange (r);
}

- (void)publishSelection:(uint64_t *)fields
{
  NSRange r = self.selectedRange;
  NSUInteger point = self.activeEnd;
  if (self.workbenchTracking) [self highlightWorkbench:self.workbenchHover];
  self.anchor = point == r.location ? NSMaxRange (r) : r.location;
  fields[2] = self.anchor;
  fields[3] = point;
}

// AppKit can change the selection and insert text in a single event.
// Once text storage has changed, the old endpoints no longer refer to
// its string. Capture them before the first replacement, including IME
// composition, so undo can restore the selection the user typed over.
- (void)rememberInputSelectionForPreedit:(BOOL)preedit
{
  if (self != host.view || host.syncing || host.composed || self.hasMarkedText
      || host.prefix != NSNotFound) return;
  NSRange r = self.selectedRange;
  host.inputAnchor = 0;
  if (r.location == NSNotFound || NSMaxRange (r) > host.baseLength
      || ((!preedit || !r.length) && NSEqualRanges (r, host.lastSelection))) return;
  host.inputPoint = self.activeEnd;
  host.inputAnchor = 1 + (host.inputPoint == r.location ? NSMaxRange (r) : r.location);
}

- (void)viewportMoved:(NSNotification *)note
{
  [super viewportMoved:note];
  if (self.workbenchHover.length) [self highlightWorkbench:NSMakeRange (0, 0)];
  if ([self.window.delegate isKindOfClass:CFEditingWindow.class])
    ((CFEditingWindow *)self.window.delegate).scrolled = YES;
}

// Scrolling is independent of point. Let the user read elsewhere while
// composing, but expose the insertion line before the next IME query.
// TextKit can return an empty firstRect for an offscreen selection.
- (void)revealComposition
{
  NSRange selection = self.selectedRange;
  NSRect rect = [self firstRectForCharacterRange:NSMakeRange (selection.location, 0) actualRange:NULL];
  NSRect local = [self convertRect:[self.window convertRectFromScreen:rect] fromView:nil];
  local.size.width = 1;
  if (NSHeight (local) > 0 && NSContainsRect (self.visibleRect, local)) return;
  [self scrollRangeToVisible:selection];
  CFCompositionMoved (self);
}

int cf_gui_scrolled (void)
{
  BOOL moved = host.scrolled;
  host.scrolled = NO;
  if (moved) host.lastScrollPaint = CACurrentMediaTime ();
  return moved;
}

void cf_gui_input_state (int pane, int inputMode, int cursor, int emphasis, int capture)
{
  CFCodeView *v = host.panes[@(pane)].documentView;
  if (!v) return;
  BOOL readOnly = inputMode == 1;
  v.bindPrintableKeys = inputMode == 2;
  v.cursorStyle = cursor;
  v.emphasizeCaret = emphasis != 0;
  v.captureDraft = capture != 0;
  if (!v.hasMarkedText && v.editable != !readOnly)
    {
      v.editable = !readOnly;
      v.selectable = YES;
      v.needsDisplay = YES;
    }
}

void cf_gui_highlight_line (int pane, size_t position)
{
  CFCodeView *v = host.panes[@(pane)].documentView;
  v.highlightedLinePosition = position;
}

void cf_gui_whitespace_marks (int pane, int flags)
{
  CFCodeView *v = host.panes[@(pane)].documentView;
  if (!v || v.whitespaceMarks == flags) return;
  v.whitespaceMarks = flags;
  [v setNeedsDisplayInRect:v.visibleRect];
}

void cf_gui_viewport (int pane, unsigned char *out)
{
  @autoreleasepool
    {
      NSTextView *v = host.panes[@(pane)].documentView;
      NSPoint p = v.textContainerOrigin;
      NSRange glyphs = [v.layoutManager glyphRangeForBoundingRect:
        NSOffsetRect (v.visibleRect, -p.x, -p.y) inTextContainer:v.textContainer];
      NSRange chars = [v.layoutManager characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
      uint64_t range[] = {MIN (chars.location, v.string.length), MIN (NSMaxRange (chars), v.string.length)};
      memcpy (out, range, sizeof range);
    }
}

// Follow TextKit line fragments, including soft wraps. A fallback Han
// font or emoji often has a non-integral multiple of the Latin advance.
// Preserve the original horizontal position across short intervening rows.
int
cf_gui_vertical (int pane, size_t index, int delta, double goal, unsigned char *out)
{
  @autoreleasepool
    {
      CFCodeView *v = host.panes[@(pane)].documentView;
      NSString *s = v.string;
      if (!v || v.hasMarkedText || !s.length || index > s.length || v.hiddenCharacters.count
          || delta == 0 || abs (delta) > 256) return 0;
      NSLayoutManager *manager = v.layoutManager;
      NSUInteger glyph = [manager glyphIndexForCharacterAtIndex:MIN (index, s.length - 1)];
      NSRange range;
      NSRect fragment = [manager lineFragmentRectForGlyphAtIndex:glyph effectiveRange:&range];
      BOOL trailing = [s characterAtIndex:s.length - 1] == '\n';
      BOOL extra = trailing && index == s.length;
      if (goal < 0)
        {
          if (extra) goal = 0;
          else if (index == s.length)
            goal = NSMaxX ([manager lineFragmentUsedRectForGlyphAtIndex:glyph effectiveRange:NULL])
              - NSMinX (fragment);
          else goal = [manager locationForGlyphAtIndex:glyph].x;
        }
      for (int step = 0; step < abs (delta); ++step)
        {
          if (extra && delta < 0) { extra = NO; continue; }
          if (delta < 0 && !range.location) break;
          if (!range.length) return 0;
          if (delta > 0 && (extra || NSMaxRange ([manager characterRangeForGlyphRange:range
                                                actualGlyphRange:NULL]) == s.length))
            {
              if (trailing) extra = YES;
              break;
            }
          NSUInteger next = delta < 0 ? range.location - 1 : NSMaxRange (range);
          fragment = [manager lineFragmentRectForGlyphAtIndex:next effectiveRange:&range];
        }
      uint64_t target = s.length;
      if (!extra)
        {
          NSRange chars = [manager characterRangeForGlyphRange:range actualGlyphRange:NULL];
          NSUInteger limit = NSMaxRange (chars);
          while (limit > chars.location && ([s characterAtIndex:limit - 1] == '\n'
                                             || [s characterAtIndex:limit - 1] == '\r')) --limit;
          NSPoint at = NSMakePoint (NSMinX (fragment) + goal + .01, NSMidY (fragment));
          NSUInteger pos = [manager characterIndexForPoint:at inTextContainer:v.textContainer
                 fractionOfDistanceBetweenInsertionPoints:NULL];
          target = MAX (chars.location, MIN (limit, pos));
          if (target == NSMaxRange (chars) && target < s.length && target > chars.location) --target;
          if (target < s.length) target = [s rangeOfComposedCharacterSequenceAtIndex:target].location;
        }
      memcpy (out, &target, sizeof target);
      memcpy (out + sizeof target, &goal, sizeof goal);
      return 1;
    }
}

void cf_gui_reveal_caret (int pane, int enteringCapture)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      CFCodeView *view = (CFCodeView *)scroll.documentView;
      if (!view || view.hasMarkedText) return;
      if (enteringCapture && view == host.view && !mini && !host.terminal && view.editable)
        {
          // Choosing a template can replace the buffer without changing
          // the pane tree. In that case cf_gui_layout never runs, and a
          // field editor left by M-x must not keep the next keystroke.
          if (view.window.firstResponder != view)
            [view.window makeFirstResponder:view];
          // A reused clip view may still be scrolled far into the source.
          // Start the fresh capture at the top, then reveal %? below.
          [view scrollPoint:NSZeroPoint];
        }
      [scroll layoutSubtreeIfNeeded];
      NSRange caret = NSMakeRange (view.activeEnd, 0);
      if (enteringCapture)
        {
          // A bare %? or a prompt just after the last newline sits in
          // TextKit's extra line fragment, outside the character range.
          NSRange line = [view.string lineRangeForRange:caret];
          if (!line.length)
            [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
          else
            [view.layoutManager ensureLayoutForCharacterRange:line];
        }
      [view scrollRangeToVisible:caret];
      view.needsDisplay = YES;
    }
}

void cf_gui_scroll_to (int pane, size_t index)
{
  @autoreleasepool
    {
      NSTextView *v = host.panes[@(pane)].documentView;
      if (!v || !v.string.length || v.hasMarkedText) return;
      NSLayoutManager *manager = v.layoutManager;
      NSUInteger glyph = [manager glyphIndexForCharacterAtIndex:MIN (index, v.string.length - 1)];
      NSRect line = [manager lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
      [v scrollPoint:NSMakePoint (NSMinX (v.visibleRect), NSMinY (line))];
    }
}

// The buffer, selection, input method and undo manager always address the
// original string. Suppress both the glyphs and control character actions.
// Otherwise TextKit can still break a line at the first hidden newline
// even though it has a visible ellipsis glyph instead.
- (NSControlCharacterAction)layoutManager:(NSLayoutManager *)manager
                          shouldUseAction:(NSControlCharacterAction)action
               forControlCharacterAtIndex:(NSUInteger)index
{
  return ([self.hiddenCharacters containsIndex:index] || [self.inlineHidden containsIndex:index]) ? NSControlCharacterActionZeroAdvancement : action;
}

- (BOOL)layoutManager:(NSLayoutManager *)manager
      shouldBreakLineByWordBeforeCharacterAtIndex:(NSUInteger)index
{
  return ![self.hiddenCharacters containsIndex:index] && ![self.inlineHidden containsIndex:index];
}

- (NSUInteger)layoutManager:(NSLayoutManager *)manager
       shouldGenerateGlyphs:(const CGGlyph *)glyphs properties:(const NSGlyphProperty *)props
           characterIndexes:(const NSUInteger *)indices font:(NSFont *)font
              forGlyphRange:(NSRange)range
{
  NSIndexSet *hidden = self.hiddenCharacters;
  NSIndexSet *stars = self.maskedStars;
  NSIndexSet *suppressed = self.inlineHidden, *labels = self.inlineLabels;
  if ((!hidden.count && !stars.count && !suppressed.count && !labels.count) || !range.length) return 0;
  NSUInteger lo = indices[0], hi = indices[range.length - 1];
  if (lo <= hi && ![hidden intersectsIndexesInRange:NSMakeRange (lo, hi - lo + 1)]
      && ![suppressed intersectsIndexesInRange:NSMakeRange (lo, hi - lo + 1)]
      && ![labels intersectsIndexesInRange:NSMakeRange (lo, hi - lo + 1)]
      && ![stars intersectsIndexesInRange:NSMakeRange (lo, hi - lo + 1)])
    return 0;
  NSMutableData *g = [NSMutableData dataWithBytes:glyphs length:sizeof *glyphs * range.length];
  NSMutableData *p = [NSMutableData dataWithBytes:props length:sizeof *props * range.length];
  CGGlyph *out = g.mutableBytes;
  NSGlyphProperty *properties = p.mutableBytes;
  UniChar blank = ' ';
  CGGlyph space = 0;
  if (stars.count || labels.count) CTFontGetGlyphsForCharacters ((__bridge CTFontRef)font, &blank, &space, 1);
  UniChar dots = 0x2026;
  CGGlyph marker = 0;
  CTFontGetGlyphsForCharacters ((__bridge CTFontRef)font, &dots, &marker, 1);
  for (NSUInteger i = 0; i < range.length; ++i)
    {
      NSUInteger pos = indices[i];
      // Folds, links and hidden stars are indexed in the committed
      // document. A growing IME run can overlap any of those offsets.
      if (NSLocationInRange (pos, self.pendingPreedit)) continue;
      if (![hidden containsIndex:pos])
        {
          if ([suppressed containsIndex:pos])
            {
              out[i] = 0;
              properties[i] = NSGlyphPropertyNull;
            }
          else if (space && ([stars containsIndex:pos] || [labels containsIndex:pos]))
            out[i] = space;
          continue;
        }
      BOOL first = marker && (!pos || ![hidden containsIndex:pos - 1]);
      out[i] = first ? marker : 0;
      properties[i] = first ? 0 : NSGlyphPropertyNull;
    }
  [manager setGlyphs:out properties:properties characterIndexes:indices font:font forGlyphRange:range];
  return range.length;
}

- (BOOL)layoutManager:(NSLayoutManager *)manager shouldSetLineFragmentRect:(inout NSRectPointer)rect
  lineFragmentUsedRect:(inout NSRectPointer)used baselineOffset:(inout CGFloat *)offset
       inTextContainer:(NSTextContainer *)container forGlyphRange:(NSRange)range
{
  // A fixed paragraph height alone still lets TextKit move the baseline
  // as the IME replaces Latin phonetics with glyphs from a fallback font.
  BOOL fixed = self.editable && self.documentLineHeight > 0;
  if (fixed)
    {
      rect->size.height = used->size.height = self.documentLineHeight;
      *offset = self.documentBaseline;
    }
  NSIndexSet *pictures = self.inlinePictures;
  if (!pictures.count || !range.length) return fixed;
  NSRange chars = [manager characterRangeForGlyphRange:range actualGlyphRange:NULL];
  // TextKit asks once per line fragment. Only inspect picture anchors
  // within this fragment, including multiple images on the same line.
  NSTextStorage *store = manager.textStorage;
  NSUInteger end = MIN (NSMaxRange (chars), store.length);
  CGFloat height = 0;
  for (NSUInteger i = [pictures indexGreaterThanOrEqualToIndex:chars.location];
       i < end; i = [pictures indexGreaterThanIndex:i])
    if (![self.hiddenCharacters containsIndex:i])
      {
        id label = [store attribute:CFOrgInlineAttribute atIndex:i effectiveRange:NULL];
        if ([label isKindOfClass:NSImage.class])
          height = MAX (height, [(NSImage *)label size].height);
      }
  if (height <= *offset) return fixed;
  CGFloat extra = ceil (height - *offset + 2);
  rect->size.height += extra;
  used->size.height += extra;
  *offset += extra;
  return YES;
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board type:(NSPasteboardType)type
{
  BOOL ok = [super writeSelectionToPasteboard:board type:type];
  if (ok && !host.copied && self == host.view && self.selectedRange.length && !self.hasMarkedText)
    host.copied = [[self.string substringWithRange:self.selectedRange]
                    dataUsingEncoding:NSUTF8StringEncoding];
  return ok;
}
- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)board type:(NSPasteboardType)type
{
  [self rememberInputSelectionForPreedit:NO];
  BOOL ok = [super readSelectionFromPasteboard:board type:type];
  // Record only the text AppKit actually committed. Never poll or read
  // the system pasteboard in the background.
  if (ok && self == host.view && host.prefix != NSNotFound && !self.hasMarkedText)
    host.pasted = YES;
  return ok;
}
- (NSUInteger)glyphAtEvent:(NSEvent *)event
{
  NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
  point.x -= self.textContainerOrigin.x;
  point.y -= self.textContainerOrigin.y;
  NSLayoutManager *layout = self.layoutManager;
  NSUInteger glyph = [layout glyphIndexForPoint:point inTextContainer:self.textContainer];
  if (![layout isValidGlyphIndex:glyph]
      || !NSPointInRect (point, [layout boundingRectForGlyphRange:NSMakeRange (glyph, 1)
                                                   inTextContainer:self.textContainer]))
    return NSNotFound;
  return [layout characterIndexForGlyphAtIndex:glyph];
}

- (NSRange)workbenchLink:(NSUInteger)index
{
  if (index >= self.string.length) return NSMakeRange (0, 0);
  NSValue *link = [self.textStorage attribute:@"CFWorkbenchLink" atIndex:index effectiveRange:NULL];
  return link ? link.rangeValue : NSMakeRange (0, 0);
}

- (void)highlightWorkbench:(NSRange)hover
{
  NSLayoutManager *layout = self.layoutManager;
  for (NSValue *old in @[[NSValue valueWithRange:self.workbenchPoint],
                         [NSValue valueWithRange:self.workbenchHover]])
    if (old.rangeValue.length && NSMaxRange (old.rangeValue) <= self.string.length)
      [layout removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:old.rangeValue];
  self.workbenchHover = hover;
  if (hover.length)
    [layout addTemporaryAttribute:NSBackgroundColorAttributeName
                            value:[self.insertionPointColor colorWithAlphaComponent:0.15]
                forCharacterRange:hover];
  NSRange point = [self workbenchLink:self.selectedRange.location];
  self.workbenchPoint = point;
  if (point.length && !self.selectedRange.length)
    [layout addTemporaryAttribute:NSBackgroundColorAttributeName
                            value:self.selectedTextAttributes[NSBackgroundColorAttributeName]
                forCharacterRange:point];
  self.needsDisplay = YES;
}

- (void)mouseMoved:(NSEvent *)event
{
  [super mouseMoved:event];
  if (!self.workbenchTracking) return;
  NSRange hover = [self workbenchLink:[self glyphAtEvent:event]];
  if (!NSEqualRanges (hover, self.workbenchHover)) [self highlightWorkbench:hover];
  if (hover.length) [NSCursor.pointingHandCursor set];
}

- (void)mouseExited:(NSEvent *)event
{
  [super mouseExited:event];
  if (self.workbenchTracking && event.trackingArea == self.workbenchTracking)
    [self highlightWorkbench:NSMakeRange (0, 0)];
}

- (void)mouseDown:(NSEvent *)event
{
  // Let AppKit track drags and composition. Only offer a plain click on
  // an actual glyph to Scheme, which checks the Org list syntax and mode.
  BOOL single = self == host.view && event.clickCount == 1 && !self.hasMarkedText
    && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl
                                | NSEventModifierFlagShift | NSEventModifierFlagOption));
  if (event.clickCount == 1 && !(event.modifierFlags & NSEventModifierFlagShift))
    self.anchor = [self characterIndexForInsertionAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
  [super mouseDown:event];
  if (!single || self.hasMarkedText || self.selectedRange.length || host.action)
    return;
  NSUInteger i = [self glyphAtEvent:event];
  if (i == NSNotFound || (self.workbenchTracking && ![self workbenchLink:i].length)) return;
  if (!self.editable && host.pageMode)
    {
      host.clickOffset = i;
      host.action = 54;
      return;
    }
  NSString *s = self.string;
  for (NSUInteger a = i > 1 ? i - 2 : 0; a <= i && a + 2 < s.length; ++a)
    if ([s characterAtIndex:a] == '[' && [s characterAtIndex:a + 2] == ']')
      {
        host.clickOffset = i;
        host.action = 42;
        break;
      }
}
// AppKit can derive typing attributes from the last Han fallback run, or
// an input method's attributed preedit. Neither is a document style.
- (void)setTypingAttributes:(NSDictionary<NSAttributedStringKey, id> *)attributes
{
  if (self.fixedFace && attributes
      && (attributes[styledFace] || attributes[CFOrgNumberAttribute] || attributes[CFOrgInlineAttribute]
          || attributes[CFInlayHintAttribute] || ![self.fixedFace isEqual:attributes[NSFontAttributeName]]))
    {
      NSMutableDictionary *typing = [attributes mutableCopy];
      [typing removeObjectForKey:styledFace];
      [typing removeObjectForKey:CFOrgNumberAttribute];
      [typing removeObjectForKey:CFOrgInlineAttribute];
      [typing removeObjectForKey:CFInlayHintAttribute];
      [typing removeObjectForKey:NSKernAttributeName];
      typing[NSFontAttributeName] = self.fixedFace;
      attributes = typing;
    }
  [super setTypingAttributes:attributes];
}
// A fallback glyph elsewhere on the line can enlarge TextKit's ink
// bounds for a Pinyin run. Offer the IME the actual insertion edges of
// a single horizontal Latin run. Keep native geometry for other ranges.
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual
{
  // An empty capture has no character from which AppKit can derive an
  // insertion rect. During the first split layout it can still report
  // the previous viewport. Use TextKit's visible extra line in that case.
  if (self.captureDraft && !range.location && !range.length && !self.string.length && self.window)
    {
      NSRect native = [super firstRectForCharacterRange:range actualRange:actual];
      NSRect local = [self convertRect:[self.window convertRectFromScreen:native] fromView:nil];
      local.size.width = 2;
      if (NSHeight (local) > 0 && NSContainsRect (self.visibleRect, local)) return native;
      NSRect line = self.layoutManager.extraLineFragmentUsedRect;
      line.origin.x += self.textContainerOrigin.x;
      line.origin.y += self.textContainerOrigin.y;
      line.size.width = 2;
      if (NSHeight (line) <= 0 || !NSContainsRect (self.visibleRect, line)) return native;
      if (actual) *actual = range;
      line.size.width = 0;
      return [self.window convertRectToScreen:[self convertRect:line toView:nil]];
    }
  if (!range.length || !self.hasMarkedText || !NSEqualRanges (range, self.markedRange))
    return [super firstRectForCharacterRange:range actualRange:actual];
  NSRange covered = NSMakeRange (NSNotFound, 0);
  NSRect rect = [super firstRectForCharacterRange:range actualRange:&covered];
  if (actual) *actual = covered;
  NSString *string = self.string;
  if (!NSEqualRanges (range, covered) || NSWidth (rect) <= 0 || NSMaxRange (range) > string.length)
    return rect;
  for (NSUInteger i = range.location; i < NSMaxRange (range); ++i)
    {
      unichar c = [string characterAtIndex:i];
      if (c < ' ' || c > '~') return rect;
    }
  NSRect start = [super firstRectForCharacterRange:NSMakeRange (range.location, 0) actualRange:NULL];
  NSRect end = [super firstRectForCharacterRange:NSMakeRange (NSMaxRange (range), 0) actualRange:NULL];
  if (NSMinY (start) != NSMinY (end) || NSMinX (end) <= NSMinX (start)
      || NSHeight (start) <= 0 || NSMinX (start) < NSMinX (rect) || NSMinX (end) > NSMaxX (rect))
    return rect;
  start.size.width = NSMinX (end) - NSMinX (start);
  return start;
}

// Keep fallback decoration out of the document, undo and typing attributes.
// Remove it before AppKit replaces the old UTF-16 range.
- (void)clearPreeditRules
{
  for (NSValue *value in self.preeditRules)
    if (NSMaxRange (value.rangeValue) <= self.string.length)
      [self.layoutManager removeTemporaryAttribute:NSUnderlineStyleAttributeName
                                forCharacterRange:value.rangeValue];
  self.preeditRules = nil;
  self.pendingPreedit = NSMakeRange (0, 0);
}
- (void)unmarkText
{
  [self clearPreeditRules];
  [super unmarkText];
}
- (void)setMarkedText:(id)text selectedRange:(NSRange)selection replacementRange:(NSRange)range
{
  [self rememberInputSelectionForPreedit:YES];
  [self clearPreeditRules];
  if (self == host.view) host.composed = YES;
  // At the beginning of an Org body line, typing attributes can still
  // describe the preceding heading or the unindented default paragraph.
  // Preserve the target line's geometry for both plain and styled input.
  NSUInteger at = range.location;
  if (at == NSNotFound)
    at = self.hasMarkedText ? self.markedRange.location : self.selectedRange.location;
  if (self.hasOrgLayout)
    {
      BOOL trailing = at && at == self.string.length && [self.string characterAtIndex:at - 1] == '\n';
      if (at < self.textStorage.length || trailing)
        {
          NSParagraphStyle *style = [self.textStorage attribute:NSParagraphStyleAttributeName
                                                        atIndex:trailing ? at - 1 : at effectiveRange:NULL];
          if (trailing && style.firstLineHeadIndent != style.headIndent)
            {
              NSMutableParagraphStyle *body = [style mutableCopy];
              body.firstLineHeadIndent = style.headIndent;
              style = body;
            }
          if (style && ![style isEqual:self.typingAttributes[NSParagraphStyleAttributeName]])
            {
              NSMutableDictionary *typing = [self.typingAttributes mutableCopy];
              typing[NSParagraphStyleAttributeName] = style;
              self.typingAttributes = typing;
            }
        }
    }
  // Keep clause boundaries, underlines and input-method metadata intact.
  if (self.fixedFace && [text isKindOfClass:NSAttributedString.class])
    {
      NSMutableAttributedString *marked = [text mutableCopy];
      NSRange all = NSMakeRange (0, marked.length);
      [marked removeAttribute:styledFace range:all];
      [marked removeAttribute:NSBaselineOffsetAttributeName range:all];
      NSParagraphStyle *paragraph = self.typingAttributes[NSParagraphStyleAttributeName]
        ?: self.defaultParagraphStyle;
      if (paragraph) [marked addAttribute:NSParagraphStyleAttributeName value:paragraph range:all];
      [marked addAttribute:NSFontAttributeName value:self.fixedFace range:all];
      text = marked;
    }
  // AppKit can synchronously generate glyphs before updating markedRange.
  self.pendingPreedit = NSMakeRange (at, [text length]);
  [super setMarkedText:text selectedRange:selection replacementRange:range];
  self.pendingPreedit = self.markedRange;
  if (!self.hasMarkedText) return;
  NSMutableArray *rules = [NSMutableArray array];
  NSRange marked = self.markedRange;
  for (NSUInteger i = marked.location; i < NSMaxRange (marked); )
    {
      NSRange base, temporary;
      NSNumber *style = [self.textStorage attribute:NSUnderlineStyleAttributeName atIndex:i
                                    effectiveRange:&base];
      NSDictionary *attrs = [self.layoutManager temporaryAttributesAtCharacterIndex:i
                                                                    effectiveRange:&temporary];
      NSUInteger end = MIN (NSMaxRange (marked), MIN (NSMaxRange (base), NSMaxRange (temporary)));
      if (end <= i) break;
      if (!style.integerValue && !attrs[NSUnderlineStyleAttributeName])
        {
          NSRange run = NSMakeRange (i, end - i);
          [self.layoutManager addTemporaryAttribute:NSUnderlineStyleAttributeName
                                              value:@(NSUnderlineStyleSingle) forCharacterRange:run];
          [rules addObject:[NSValue valueWithRange:run]];
        }
      i = end;
    }
  self.preeditRules = rules;
}
- (void)insertText:(id)text replacementRange:(NSRange)range
{
  [self clearPreeditRules];
  // Let the input source produce committed text first. Unmarked prefix
  // input goes through Scheme without an intermediate document mutation.
  if (self == host.view && !self.hasMarkedText && !host.composed && !host.syncing
      && !host.action && host.prefix == NSNotFound
      && (range.location == NSNotFound || NSEqualRanges (range, self.selectedRange)))
    {
      NSString *s = [text isKindOfClass:NSAttributedString.class] ? [text string] : text;
      if (host.numericArgument || host.writingMode || (s.length == 1 && [@"()[]{}\"'" containsString:s]))
        {
          host.pendingInput = [s dataUsingEncoding:NSUTF8StringEncoding];
          host.action = host.pendingInput ? (host.numericArgument ? 59 : 61) : -1;
          return;
        }
      // NSTextView's ordinary insertText: can scan an entire wrapped
      // paragraph before returning. Send a plain key through the same
      // gui-edit command and mirror its splice back into TextKit once.
      // Keep selection replacements, paste and IME commits with AppKit.
      NSRange at = self.selectedRange;
      if (self.editable && s.length == 1 && [s characterAtIndex:0] >= ' ' && [s characterAtIndex:0] <= '~'
          && !at.length && NSEqualRanges (at, host.lastSelection) && long_input_line (self.string, at.location))
        {
          NSEvent *event = NSApp.currentEvent;
          if (event.type == NSEventTypeKeyDown
              && !(event.modifierFlags & (NSEventModifierFlagControl | NSEventModifierFlagCommand))
              && [event.characters isEqualToString:s])
            {
              host.pendingInput = [s dataUsingEncoding:NSUTF8StringEncoding];
              host.action = 64;
              return;
            }
        }
    }
  // This is a plain-text editor. A commit may carry a proportional font
  // even without a preceding setMarkedText: (e.g. direct English input).
  if ([text isKindOfClass:NSAttributedString.class]) text = [text string];
  [self rememberInputSelectionForPreedit:NO];
  [super insertText:text replacementRange:range];
}
- (void)insertNewline:(id)sender
{
  if (self == host.view && !self.hasMarkedText)
    host.action = 19;
  else
    [super insertNewline:sender];
}
- (void)insertTab:(id)sender
{
  if (self == host.view && !self.hasMarkedText)
    host.action = 20;
  else
    [super insertTab:sender];
}
@end

static void
present_window (NSWindow *window)
{
  if (!window || getenv ("CHEZ_EDITOR_TEST_BACKGROUND")) return;
  [NSApp unhide:nil];
  if (window.miniaturized) [window deminiaturize:nil];
  [window makeKeyAndOrderFront:nil];
  [NSApp activateIgnoringOtherApps:YES];
}

@implementation CFEditingWindow
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible
{
  present_window (host.window);
  return YES;
}
- (void)application:(NSApplication *)sender openFiles:(NSArray<NSString *> *)paths
{
  // During finishLaunching AppKit also replays argv as Open Documents.
  // Scheme has already consumed those arguments, including support files.
  NSMutableSet *startup = nil;
  if (!self.window)
    {
      startup = [NSMutableSet set];
      for (NSString *arg in NSProcessInfo.processInfo.arguments)
        [startup addObject:[NSURL fileURLWithPath:arg].standardizedURL.path];
    }
  for (NSString *path in paths)
    if (![startup containsObject:[NSURL fileURLWithPath:path].standardizedURL.path])
      [self.files addObject:path];
  [sender replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}
- (BOOL)windowShouldClose:(NSWindow *)sender
{
  if (frames.count == 1 && getenv ("REV_EMACS_DAEMON"))
    [sender orderOut:nil];
  else if (frames.count > 1)
    closingFrame = self.frameID;
  else
    quitPending = YES;
  return NO;
}
- (void)windowDidBecomeKey:(NSNotification *)note
{
  if (self != host && frames[@(self.frameID)] && !getenv ("CHEZ_EDITOR_TEST_BACKGROUND"))
    pendingFrame = self.frameID;
}
- (void)windowDidChangeScreen:(NSNotification *)note { [self windowDidMove:note]; }
- (void)windowDidChangeBackingProperties:(NSNotification *)note { [self windowDidMove:note]; }
- (void)windowDidResize:(NSNotification *)note { [self windowDidMove:note]; }
- (void)windowDidMove:(NSNotification *)note
{
  // A window move can change the candidate anchor in screen coordinates
  // without moving the document inside its clip view.
  NSTextView *view = (id)self.window.firstResponder;
  if (view == self.terminalInput.superview) view = self.terminalInput;
  if ([view isKindOfClass:NSTextView.class]) CFCompositionMoved (view);
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
  // The Scheme event loop must flush edits and check all buffers first.
  quitPending = YES;
  return NSTerminateCancel;
}
- (void)request:(NSMenuItem *)sender
{
  if (sender.tag == 1) quitPending = YES;
  else host.action = (int)sender.tag;
}
- (void)textStorage:(NSTextStorage *)storage
  didProcessEditing:(NSTextStorageEditActions)mask
              range:(NSRange)range changeInLength:(NSInteger)delta
{
  if (self.syncing || !(mask & NSTextStorageEditedCharacters))
    return;
  extend_style_bound ((CFCodeView *)self.view, range.location, delta);
  invalidate_lines (self.view, range.location);
  if (((CFCodeView *)self.view).captureDraft)
    [self.view setNeedsDisplayInRect:self.view.visibleRect avoidAdditionalLayout:YES];
  // The shortest untouched prefix and suffix bound all splices in
  // an event, including repeated replacements during composition.
  self.prefix = MIN (self.prefix, range.location);
  self.suffix = MIN (self.suffix, storage.length - NSMaxRange (range));
}
- (void)acknowledge
{
  self.baseLength = self.view.string.length;
  self.prefix = self.suffix = NSNotFound;
  self.lastSelection = self.view.selectedRange;
  self.inputAnchor = self.inputPoint = 0;
  self.payload = nil;
  self.pasted = NO;
  self.composed = NO;
}
@end

static NSMenu *
submenu (NSString *title)
{
  NSMenuItem *item = [NSApp.mainMenu addItemWithTitle:title action:nil keyEquivalent:@""];
  item.submenu = [[NSMenu alloc] initWithTitle:title];
  return item.submenu;
}

static void
command (NSMenu *menu, NSString *title, NSString *key, NSInteger tag)
{
  NSMenuItem *item = [menu addItemWithTitle:title action:@selector(request:) keyEquivalent:key];
  item.target = applicationHost;
  item.tag = tag;
}

static NSTextView *
new_pane (void)
{
  NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:host.split.bounds];
  scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSNoBorder;
  NSTextView *v = [[CFCodeView alloc] initWithFrame:(NSRect){NSZeroPoint, scroll.contentSize}];
  v.layoutManager.delegate = (CFCodeView *)v;
  v.richText = NO;
  // Org guides own the horizontal ruler. Keep AppKit paragraph controls off it.
  v.usesRuler = NO;
  v.allowsUndo = NO;
  v.importsGraphics = NO;
  v.automaticQuoteSubstitutionEnabled = NO;
  v.automaticDashSubstitutionEnabled = NO;
  v.automaticSpellingCorrectionEnabled = NO;
  v.automaticTextReplacementEnabled = NO;
  v.continuousSpellCheckingEnabled = NO;
  v.font = [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];
  v.textContainerInset = NSMakeSize (14, 14);
  v.verticallyResizable = YES;
  v.horizontallyResizable = NO;
  v.autoresizingMask = NSViewWidthSizable;
  v.maxSize = NSMakeSize (CGFLOAT_MAX, CGFLOAT_MAX);
  v.textContainer.containerSize = NSMakeSize (scroll.contentSize.width, CGFLOAT_MAX);
  v.textContainer.widthTracksTextView = YES;
  scroll.documentView = v;
  [host.split addSubview:scroll];
  return v;
}

// Consume the editor's preorder tree. Retain scroll views by pane id
// while reparenting so a split or focus change cannot reset text state.
static void
arrange (NSSplitView *parent, NSScanner *scanner,
         NSMutableDictionary<NSNumber *, NSScrollView *> *panes, BOOL root)
{
  NSInteger token;
  if (![scanner scanInteger:&token])
    return;
  if (token > 0)
    {
      NSScrollView *scroll = host.panes[@(token)] ?: new_pane ().enclosingScrollView;
      [scroll removeFromSuperview];
      scroll.frame = parent.bounds;
      [parent addSubview:scroll];
      panes[@(token)] = scroll;
      return;
    }
  NSSplitView *split = root ? parent : [[NSSplitView alloc] initWithFrame:parent.bounds];
  if (!root)
    [parent addSubview:split];
  split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  split.vertical = token == -1;
  arrange (split, scanner, panes, NO);
  arrange (split, scanner, panes, NO);
  [split adjustSubviews];
  [split setPosition:(split.vertical ? NSWidth (split.bounds) : NSHeight (split.bounds)) / 2
     ofDividerAtIndex:0];
}

void
cf_gui_layout (const char *tree, int focus, int balance)
{
  @autoreleasepool
    {
      NSString *spec = [NSString stringWithUTF8String:tree];
      host.view.textStorage.delegate = nil;
      if (balance || ![spec isEqual:host.tree])
        {
          NSMutableDictionary *panes = [NSMutableDictionary dictionary];
          for (NSView *v in host.split.subviews.copy)
            [v removeFromSuperview];
          arrange (host.split, [NSScanner scannerWithString:spec], panes, YES);
          host.tree = spec;
          host.panes = panes;
        }
      host.view = host.panes[@(focus)].documentView;
      for (NSScrollView *scroll in host.panes.allValues)
        [(NSTextView *) scroll.documentView setEditable:scroll.documentView == host.view];
      host.view.textStorage.delegate = host;
      [host.window makeFirstResponder:host.view];
      [host acknowledge];
    }
}

static void
create_window (BOOL testing)
{
  NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
    | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable;
  CFMetalWindow *window = [[CFMetalWindow alloc] initWithContentRect:NSMakeRect (0, 0, 860, 600)
                                                          styleMask:style
                                                            backing:NSBackingStoreBuffered defer:NO];
  host.window = window;
  [window useEditorAppearance:nil];
  window.collectionBehavior |= NSWindowCollectionBehaviorFullScreenPrimary;
  window.titlebarAppearsTransparent = YES;
  if (@available(macOS 11.0, *)) window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
  window.releasedWhenClosed = NO;
  window.delegate = host;
  window.contentMinSize = NSMakeSize (360, 180);
  [window center];
  if (frames.count > 1)
    [window setFrameOrigin:NSMakePoint (window.frame.origin.x + 22 * (frames.count % 6),
                                        window.frame.origin.y - 22 * (frames.count % 6))];
  host.split = [[NSSplitView alloc] initWithFrame:NSMakeRect (0, 28, 860, 572)];
  host.split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  host.split.vertical = NO;
  [window.contentView addSubview:host.split];
  NSTextView *v = host.view = new_pane ();
  host.panes = [@{@1: v.enclosingScrollView} mutableCopy];
  host.tree = @"1";
  host.status = [[CFMetalTextView alloc] initWithFrame:NSMakeRect (0, 0, 860, 28)];
  host.status.identifier = @"ChezModeLine";
  host.status.editable = NO;
  host.status.selectable = NO;
  host.status.allowsUndo = NO;
  host.status.verticallyResizable = NO;
  host.status.horizontallyResizable = NO;
  host.status.minSize = NSZeroSize;
  host.status.maxSize = NSMakeSize (CGFLOAT_MAX, CGFLOAT_MAX);
  host.status.textContainerInset = NSMakeSize (10, 4);
  host.status.textContainer.containerSize = NSMakeSize (840, CGFLOAT_MAX);
  host.status.textContainer.widthTracksTextView = YES;
  host.status.textContainer.maximumNumberOfLines = 1;
  host.status.textContainer.lineBreakMode = NSLineBreakByTruncatingTail;
  host.status.accessibilityLabel = @"Mode line";
  host.status.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
  [window.contentView addSubview:host.status];
  v.textStorage.delegate = host;
  [host acknowledge];
  [window makeFirstResponder:v];
  if (frames.count == 1 && getenv ("REV_EMACS_DAEMON")) return;
  // The test driver posts keys to this window directly. Keep it behind
  // other applications from the start, including while opening a large
  // file, before the input timer can check the first document view.
  if (testing)
    {
      window.ignoresMouseEvents = YES;
      [window orderBack:nil];
      // AppKit routes posted text through the key window even when
      // the application is inactive. A second frame needs its own
      // input context, without ordering it in front of other apps.
      [window makeKeyWindow];
    }
  else
    {
      [window makeKeyAndOrderFront:nil];
      [NSApp activateIgnoringOtherApps:YES];
    }
}

void
cf_gui_present (int visible)
{
  @autoreleasepool
    {
      if (!visible)
        [host.window orderOut:nil];
      else
        present_window (host.window);
    }
}

int
cf_gui_open (void)
{
  @autoreleasepool
    {
      if (host || !NSThread.isMainThread)
        return 0;
      [NSApplication sharedApplication];
      applicationHost = host = [CFEditingWindow new];
      host.frameID = 1;
      frames = [@{@1: host} mutableCopy];
      host.files = [NSMutableArray new];
      NSApp.delegate = host;
      // The opt-in AppKit probe posts events to its own window. Do not
      // pull unrelated desktop keystrokes into a test document on launch.
      BOOL testing = getenv ("CHEZ_EDITOR_TEST_BACKGROUND") != NULL;
      [NSApp setActivationPolicy:testing ? NSApplicationActivationPolicyAccessory
                                       : NSApplicationActivationPolicyRegular];
      NSApp.mainMenu = [NSMenu new];
      NSMenu *app = submenu (@"Rev Emacs");
      [app addItemWithTitle:@"Hide" action:@selector(hide:) keyEquivalent:@"h"];
      command (app, @"Quit", @"q", 1);
      NSMenu *file = submenu (@"File");
      command (file, @"New Buffer", @"n", 34);
      command (file, @"Open Path…", @"o", 14);
      command (file, @"Save", @"s", 2);
      command (file, @"Save As New File…", @"s", 35);
      [file itemWithTag:35].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
      command (file, @"Save All", @"s", 36);
      [file itemWithTag:36].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
      command (file, @"Switch Buffer…", @"b", 16);
      command (file, @"Next Buffer", @"]", 3);
      command (file, @"Reload Scheme Profile", @"R", 13);
      command (file, @"Close Buffer", @"w", 15);
      NSMenu *edit = submenu (@"Edit");
      command (edit, @"Execute Scheme Command…", @"p", 37);
      [edit itemWithTag:37].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
      command (edit, @"Undo", @"z", 4);
      command (edit, @"Redo", @"z", 5);
      [edit itemWithTag:5].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
      [edit addItem:NSMenuItem.separatorItem];
      [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
      [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
      [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
      [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
      command (edit, @"Narrow to Selection", @"j", 17);
      command (edit, @"Widen", @"k", 18);
      host.groups = [NSMutableDictionary dictionary];
      host.commands = submenu (@"Scheme");
      [NSApp finishLaunching];

      create_window (testing);
      return 1;
    }
}

static void
close_frame (CFEditingWindow *frame)
{
  [frame.terminalInput finish];
  frame.view.textStorage.delegate = nil;
  frame.window.delegate = nil;
  [frame.window close];
  frame.window = nil;
  frame.view = nil;
  frame.panes = nil;
  frame.status = nil;
  frame.sidebar = nil;
  frame.split = nil;
}

int
cf_gui_frame (int operation, int identifier)
{
  @autoreleasepool
    {
      NSNumber *key = @(identifier);
      CFEditingWindow *frame = frames[key];
      BOOL testing = getenv ("CHEZ_EDITOR_TEST_BACKGROUND") != NULL;
      if (operation == 2)
        {
          if (!frame || frame == host) return 0;
          if (pendingFrame == identifier) pendingFrame = 0;
          if (closingFrame == identifier) closingFrame = 0;
          [frames removeObjectForKey:key];
          close_frame (frame);
        }
      else if (operation == 1 && !frame)
        {
          frame = [CFEditingWindow new];
          frame.frameID = identifier;
          frame.files = applicationHost.files;
          frame.groups = applicationHost.groups;
          frame.commands = applicationHost.commands;
          frame.keyRoots = host.keyRoots;
          frame.rightKeyRoots = host.rightKeyRoots;
          frame.syntaxColors = host.syntaxColors;
          frames[key] = host = frame;
          pendingFrame = 0;
          create_window (testing);
        }
      else
        {
          if (!frame) return 0;
          host = frame;
          if (operation == 1)
            {
              pendingFrame = 0;
              if (!host.window.isKeyWindow)
                {
                  if (testing) [host.window makeKeyWindow];
                  else [host.window makeKeyAndOrderFront:nil];
                }
            }
        }
      return 1;
    }
}

unsigned
cf_gui_terminal_size (void)
{
  return [CFGridView packedSize:host.split.bounds.size font:editor_font (NO, 0, NO)];
}

static void
end_terminal_input (void)
{
  [host.terminalInput finish];
  host.terminalInput = nil;
}

void
cf_gui_term_mode (unsigned session)
{
  // Switching buffers can reuse the same text view for a different PTY.
  if (host.termSession != session && !host.terminal) end_terminal_input ();
  host.termSession = session;
}

// Rows are (kind, start, split, end) in UTF-16. Only attributes change.
// Keep AppKit selection, clipboard and Scheme point on the same string.
void
cf_gui_workbench (int pane, int columns, const unsigned char *bytes, int count)
{
  @autoreleasepool
    {
      CFCodeView *v = host.panes[@(pane)].documentView;
      if (!v || v.hasMarkedText || columns < 1 || columns > 4) return;
      NSTextStorage *storage = v.textStorage;
      NSColor *ink = v.orgColors.firstObject ?: NSColor.textColor;
      NSColor *muted = [ink colorWithAlphaComponent:0.68];
      NSColor *accent = host.syntaxColors[1] ?: NSColor.linkColor;
      NSFont *normal = v.variableFace;
      NSFont *small = pane_font (v, YES, -2, NO);
      NSFont *title = pane_font (v, YES, 7, YES);
      NSFont *section = pane_font (v, YES, 1, YES);
      CGFloat width = MAX (1, v.textContainer.containerSize.width - 2 * v.textContainer.lineFragmentPadding - 4);
      [storage beginEditing];
      for (int i = 0; i < count; ++i)
        {
          uint32_t row[4];
          memcpy (row, bytes + i * sizeof row, sizeof row);
          unsigned kind = row[0];
          NSUInteger a = row[1], b = row[2], end = row[3];
          if (a > b || b > end || end > storage.length || a == end) continue;
          NSRange range = NSMakeRange (a, end - a);
          NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
          style.paragraphSpacingBefore = kind == 0 ? 14 : 0;
          style.paragraphSpacing = kind == 7 || kind == 0 ? 5 : 2;
          style.minimumLineHeight = ceil (normal.pointSize * 1.45);
          if (kind == 6 || kind == 2)
            {
              style.tabStops = @[];
              style.defaultTabInterval = MAX (1, floor (width / (kind == 6 ? columns : 2)));
            }
          if (kind == 2 || kind == 5) style.lineBreakMode = NSLineBreakByTruncatingMiddle;
          NSFont *face = kind == 7 ? title : kind == 0 ? section : kind == 4 ? small : normal;
          NSColor *color = kind == 4 ? muted : kind == 2 || kind == 5 ? accent : ink;
          [storage addAttributes:@{NSFontAttributeName:face, NSForegroundColorAttributeName:color,
                                   NSParagraphStyleAttributeName:style} range:range];
          if (end < storage.length)
            [storage addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange (end, 1)];
          if (kind == 6)
            [storage addAttributes:@{NSFontAttributeName:v.styleFonts[1], NSForegroundColorAttributeName:accent}
                             range:NSMakeRange (a, b - a)];
          if (kind == 2 && b < end)
            [storage addAttributes:@{NSFontAttributeName:small, NSForegroundColorAttributeName:muted}
                             range:NSMakeRange (b, end - b)];
          if (kind == 6 || kind == 2 || kind == 5)
            [storage addAttribute:@"CFWorkbenchLink" value:[NSValue valueWithRange:range] range:range];
        }
      [storage endEditing];
      if (!v.workbenchTracking)
        {
          v.workbenchTracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
            options:NSTrackingInVisibleRect | NSTrackingActiveInKeyWindow | NSTrackingMouseMoved
                    | NSTrackingMouseEnteredAndExited owner:v userInfo:nil];
          [v addTrackingArea:v.workbenchTracking];
        }
      [v highlightWorkbench:v.workbenchHover];
    }
}

void
cf_gui_page_mode (int flag)
{
  if (host) host.pageMode = flag != 0;
}

unsigned
cf_gui_pane_term_size (int pane_id)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane_id)];
      if (!scroll) return 0;
      return [CFGridView packedSize:scroll.contentSize font:editor_font (NO, 0, NO)];
    }
}

void
cf_gui_terminal (struct emacs_vt *grid)
{
  @autoreleasepool
    {
      if (host.terminal.grid != grid) end_terminal_input ();
      if (!grid)
        {
          host.terminal.grid = NULL;
          [host.terminal removeFromSuperview];
          host.terminal = nil;
          [host.window makeFirstResponder:host.view];
          return;
        }
      if (!host.terminal)
        {
          host.terminal = [[CFGridView alloc] initWithFrame:host.split.frame];
          CFCodeView *code = (CFCodeView *)host.view;
          [host.terminal applyTheme:code accents:code.orgColors];
          host.terminal.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
          [host.window.contentView addSubview:host.terminal];
          [host.window makeFirstResponder:host.terminal];
        }
      host.terminal.font = editor_font (NO, 0, NO);
      host.terminal.grid = grid;
      host.terminal.needsDisplay = YES;
    }
}

void
cf_gui_clear_commands (void)
{
  @autoreleasepool
    {
      [host.commands removeAllItems];
      for (NSMenu *menu in host.groups.allValues)
        [NSApp.mainMenu removeItemAtIndex:[NSApp.mainMenu indexOfItemWithSubmenu:menu]];
      [host.groups removeAllObjects];
    }
}

void
cf_gui_command (const char *group, const char *title, const char *key, int tag)
{
  @autoreleasepool
    {
      NSString *name = [NSString stringWithUTF8String:group];
      NSMenu *menu = [name isEqualToString:@"Scheme"] ? host.commands : host.groups[name];
      if (!menu)
        {
          host.groups[name] = menu = submenu (name);
          if ([name isEqualToString:@"View"])
            {
              NSMenuItem *fullScreen = [menu addItemWithTitle:@"Enter Full Screen"
                action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
              fullScreen.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagCommand;
              [menu addItem:NSMenuItem.separatorItem];
            }
        }
      command (menu, [NSString stringWithUTF8String:title],
               [NSString stringWithUTF8String:key], tag);
    }
}

#import "chez-sidebar.h"

void
cf_gui_close (void)
{
  @autoreleasepool
    {
      for (CFEditingWindow *frame in frames.allValues) close_frame (frame);
      NSApp.delegate = nil;
      frames = nil;
      applicationHost = host = nil;
      pendingFrame = closingFrame = 0;
      quitPending = NO;
    }
}

// The embedded editor calls this after Scheme has unwound the session,
// removed the delegate and shut down its runtime. No second quit request.
void
cf_gui_terminate (void)
{
  @autoreleasepool { [NSApp terminate:nil]; }
}

void
cf_gui_status (const char *path, const char *status, const char *message, int dirty)
{
  @autoreleasepool
    {
      host.window.title = [NSString stringWithUTF8String:path];
      host.window.documentEdited = dirty;
      NSColor *ink = host.view.textColor ?: NSColor.textColor;
      NSColor *paper = host.view.backgroundColor ?: NSColor.textBackgroundColor;
      NSColor *accent = host.syntaxColors[dirty ? 4 : 1] ?: NSColor.controlAccentColor;
      host.status.backgroundColor = [paper blendedColorWithFraction:0.09 ofColor:ink] ?: paper;
      NSString *fields = [NSString stringWithUTF8String:status];
      NSString *echo = [NSString stringWithUTF8String:message];
      NSFont *font = editor_font (NO, -3, NO);
      NSFont *messageFont = editor_font (YES, -2, NO);
      NSMutableAttributedString *line = [[NSMutableAttributedString alloc] initWithString:fields
        attributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:ink}];
      NSRange sep = [fields rangeOfString:@"   "];
      if (sep.location != NSNotFound)
        [line addAttributes:@{NSForegroundColorAttributeName:accent,
                              NSFontAttributeName:editor_font (NO, -3, YES)}
                      range:NSMakeRange (0, sep.location)];
      if (echo.length)
        {
          echo = [[echo componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
                  componentsJoinedByString:@" "];
          // Keep long errors and command results readable on narrow splits.
          NSAttributedString *msg = [[NSAttributedString alloc] initWithString:echo attributes:
            @{NSFontAttributeName:messageFont, NSForegroundColorAttributeName:ink}];
          if (line.size.width + msg.size.width + 64 > NSWidth (host.status.bounds))
            [line setAttributedString:msg];
          else
            {
              [line appendAttributedString:[[NSAttributedString alloc] initWithString:@"    "
                attributes:@{NSFontAttributeName:font}]];
              [line appendAttributedString:msg];
            }
        }
      host.status.toolTip = echo.length ? echo : fields;
      if (![host.status.textStorage isEqualToAttributedString:line])
        [host.status.textStorage setAttributedString:line];
      // Measure the actual single line, including bold and fallback glyphs.
      // Keep a stable minimum when the echo area appears or disappears.
      NSLayoutManager *layout = host.status.layoutManager;
      NSTextContainer *container = host.status.textContainer;
      [layout ensureLayoutForTextContainer:container];
      CGFloat leading = MAX ([layout defaultLineHeightForFont:font],
                             [layout defaultLineHeightForFont:messageFont]);
      CGFloat used = MAX (leading, NSMaxY ([layout usedRectForTextContainer:container]));
      CGFloat height = MAX (28, ceil (used + 2 * host.status.textContainerInset.height));
      NSRect bar = NSMakeRect (0, 0, NSWidth (host.window.contentView.bounds), height);
      if (!NSEqualRects (host.status.frame, bar))
        {
          host.status.frame = bar;
          cf_sidebar_layout ();
        }
      cf_sidebar_sync ();
    }
}

const char *
cf_gui_font_families (void)
{
  static NSMutableData *bytes;
  @autoreleasepool
    {
      NSArray *families = NSFontManager.sharedFontManager.availableFontFamilies;
      NSString *names = [[families sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]
                         componentsJoinedByString:@"\n"];
      bytes = [[names dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
      [bytes appendBytes:"" length:1];
      return bytes.bytes;
    }
}

static NSFontWeight
font_weight (int weight)
{
  switch (weight)
    {
    case 1: return NSFontWeightMedium;
    case 2: return NSFontWeightSemibold;
    case 3: return NSFontWeightBold;
    default: return NSFontWeightRegular;
    }
}

// Query the application, since an editor window may have a fixed palette.
int
cf_gui_system_dark (void)
{
  @autoreleasepool
    {
      return [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:
        @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
    }
}

// Display settings never modify the Scheme document or its undo state.
void
cf_gui_appearance (int pane, int theme, int numbers, const char *family, int size, const char *han,
                   const char *variable, int weight, int han_weight,
                   const unsigned char *colors)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      NSTextView *v = scroll.documentView;
      if (!v || v.hasMarkedText) return;
      BOOL dark = theme == 2;
      NSAppearance *appearance = theme ? [NSAppearance appearanceNamed:
        dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua] : nil;
      [host.window useEditorAppearance:appearance];
      scroll.appearance = appearance;
      CFCodeView *code = (CFCodeView *)v;
      NSFontWeight faceWeight = font_weight (weight);
      NSFontWeight hanWeight = font_weight (han_weight);
      code.fixedFace = configured_font (family, size, han, NO, faceWeight, hanWeight);
      code.variableFace = !strcmp (variable, family) ? code.fixedFace
        : configured_font (variable, size, han, YES, faceWeight, hanWeight);
      code.styleFonts = @[code.fixedFace, styled_font (code.fixedFace, NSBoldFontMask, han),
                          styled_font (code.fixedFace, NSItalicFontMask, han),
                          styled_font (code.fixedFace, NSBoldFontMask | NSItalicFontMask, han)];
      if (code.styledEnd)
        [v.textStorage removeAttribute:styledFace range:NSMakeRange (0, v.string.length)];
      code.styledEnd = 0;
      code.prepareFonts = code.estimateHeight = YES;
      code.foregroundOnly = NO;
      v.font = code.fixedFace;
      NSMutableParagraphStyle *style = [NSParagraphStyle.defaultParagraphStyle mutableCopy];
      measure_document_lines (code);
      // Also cover the empty paragraph after a final newline, which has
      // no glyphs and may not reach the line fragment delegate.
      style.minimumLineHeight = style.maximumLineHeight = code.documentLineHeight;
      style.tabStops = @[];
      style.defaultTabInterval = [@"        " sizeWithAttributes:@{NSFontAttributeName:code.fixedFace}].width;
      v.defaultParagraphStyle = style;
      if (v.string.length)
        [v.textStorage addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange (0, v.string.length)];
      NSMutableDictionary *attributes = [v.typingAttributes mutableCopy];
      attributes[NSFontAttributeName] = code.fixedFace;
      attributes[NSParagraphStyleAttributeName] = style;
      // Matches pack in (cf palette). Copy into AppKit values before
      // returning to Chez. Rendering another keystroke needs no decoding.
      uint32_t p[23];
      memcpy (p, colors, sizeof p);
      // An empty draft has no storage run to recolor. Give the first
      // insertion the new foreground even when the previous pane was dark.
      NSColor *foreground = theme ? rgb (p[0]) : NSColor.textColor;
      v.textColor = foreground;
      attributes[NSForegroundColorAttributeName] = foreground;
      v.typingAttributes = attributes;
      v.backgroundColor = theme ? rgb (p[1]) : NSColor.textBackgroundColor;
      host.window.backgroundColor = v.backgroundColor;
      viewport_background (scroll, v.backgroundColor);
      v.insertionPointColor = theme ? rgb (p[2]) : NSColor.textColor;
      v.selectedTextAttributes = @{NSBackgroundColorAttributeName:
         theme ? rgb (p[3]) : NSColor.selectedTextBackgroundColor};
      host.syntaxColors = theme
        ? @[v.textColor, rgb (p[10]), rgb (p[7]), rgb (p[4]), rgb (p[8]), rgb (p[9]), rgb (p[6])]
        : @[v.textColor, NSColor.systemBlueColor, NSColor.systemGreenColor, NSColor.secondaryLabelColor,
            NSColor.systemOrangeColor, NSColor.systemBlueColor, NSColor.systemRedColor];
      BOOL night = theme ? dark : [[v.effectiveAppearance bestMatchFromAppearancesWithNames:
        @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
      code.orgColors = theme
        ? @[v.textColor, rgb (p[11]), rgb (p[12]), rgb (p[13]), rgb (p[14]),
            rgb (p[15]), rgb (p[16]), rgb (p[17]), rgb (p[18]),
            rgb (p[19]), rgb (p[20]), rgb (p[21]), rgb (p[22])]
        : night
        ? @[v.textColor, rgb (0x83bdff), rgb (0x55d6c7), rgb (0xc2a1ff), rgb (0xf3bc68),
            rgb (0xf297ce), rgb (0x91d080), rgb (0x9aaaff), rgb (0xff887f),
            host.syntaxColors[5], rgb (0x55d6c7), v.textColor, rgb (0x83bdff)]
        : @[v.textColor, rgb (0x175baf), rgb (0x006d69), rgb (0x7041aa), rgb (0x935310),
            rgb (0xa12a71), rgb (0x337230), rgb (0x4843ae), rgb (0xb53330),
            host.syntaxColors[5], rgb (0x006d69), v.textColor, rgb (0x175baf)];
      if (v == host.view && host.terminal)
        [host.terminal applyTheme:code accents:code.orgColors];
      CFLineRuler *ruler = (CFLineRuler *)scroll.verticalRulerView;
      if (![ruler isKindOfClass:CFLineRuler.class])
        {
          ruler = [[CFLineRuler alloc] initWithScrollView:scroll orientation:NSVerticalRuler];
          if (@available (macOS 14.0, *)) ruler.clipsToBounds = YES;
          ruler.wantsLayer = YES;
          ruler.clientView = v;
          ruler.diagnostic = NSNotFound;
          ruler.digits = 3;
          ruler.currentLine = 1;
          scroll.verticalRulerView = ruler;
          scroll.hasHorizontalRuler = NO;
          scroll.hasVerticalRuler = YES;
        }
      ruler.labelFont = code.fixedFace;
      ruler.currentFont = code.styleFonts[1];
      ruler.numberColor = theme ? rgb (p[5]) : NSColor.secondaryLabelColor;
      ruler.numberStyle = numbers ? (ruler.numberStyle ?: 1) : 0;
      [ruler measure];
      rulers_visible (scroll, numbers);
      ruler.needsDisplay = YES;
      v.needsDisplay = YES;
    }
}

// Scheme supplies logical, one-based coordinates for this pane. Moving
// point only repaints the ruler, without touching fonts or syntax spans.
void
cf_gui_table_guides (int pane, const char *first, const char *second)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      CFCodeView *view = (CFCodeView *)scroll.documentView;
      CFLineRuler *vertical = (CFLineRuler *)scroll.verticalRulerView;
      if (!view || ![vertical isKindOfClass:CFLineRuler.class]) return;
      if (!first[0])
        {
          if (!scroll.hasHorizontalRuler) return;
          scroll.hasHorizontalRuler = NO;
        }
      else
        {
          CFTableRuler *ruler = (CFTableRuler *)scroll.horizontalRulerView;
          if (![ruler isKindOfClass:CFTableRuler.class])
            {
              ruler = [[CFTableRuler alloc] initWithScrollView:scroll orientation:NSHorizontalRuler];
              if (@available (macOS 14.0, *)) ruler.clipsToBounds = YES;
              ruler.reservedThicknessForMarkers = 0;
              ruler.clientView = view;
              scroll.horizontalRulerView = ruler;
            }
          NSString *label = [NSString stringWithUTF8String:first];
          ruler.lines = second[0] ? @[label, [NSString stringWithUTF8String:second]] : @[label];
          ruler.labelFont = view.fixedFace ?: view.font;
          ruler.lineHeight = ceil ([view.layoutManager defaultLineHeightForFont:ruler.labelFont]);
          ruler.ruleThickness = ruler.lineHeight * ruler.lines.count + 6;
          ruler.needsDisplay = YES;
          if (!scroll.hasHorizontalRuler) scroll.hasHorizontalRuler = YES;
        }
      rulers_visible (scroll, vertical.numberStyle != 0);
    }
}

void
cf_gui_build_lines (int pane, const uint32_t *data, int count)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      CFLineRuler *ruler = (CFLineRuler *)scroll.verticalRulerView;
      if (![ruler isKindOfClass:CFLineRuler.class]) return;
      NSMutableDictionary *rows = [NSMutableDictionary dictionaryWithCapacity:count];
      for (int i = 0; i < count; ++i)
        rows[@(data[2 * i] + 1)] = @(data[2 * i + 1]);
      ruler.buildLines = rows;
      ruler.needsDisplay = YES;
    }
}

// TextKit initially sizes a large document to its laid-out prefix.
// Seed the scroll range once, after the gutter has its final width.
// Counting fixed-pitch cells avoids shaping the entire file at open.
static void
seed_scroll_height (CFCodeView *view)
{
  if (!view.estimateHeight) return;
  view.estimateHeight = NO;
  NSString *text = view.string;
  NSUInteger n = text.length;
  if (view.layoutManager.allowsNonContiguousLayout)
    {
      // TextKit owns the estimated geometry of gaps. Giving it a
      // different frame height creates blank regions. Lay out just the
      // tail so dragging to 100% reaches the final line on the first try.
      NSUInteger tail = MIN (n, 4096);
      if (tail) [view.layoutManager ensureLayoutForCharacterRange:NSMakeRange (n - tail, tail)];
      return;
    }
  if (n <= 262144 || view.hiddenCharacters.count || view.hasOrgLayout
      || view.hasVirtualLabels || view.documentLineHeight <= 0
      || view.layoutManager.firstUnlaidCharacterIndex >= n) return;
  NSTextContainer *container = view.textContainer;
  CGFloat width = MIN (container.containerSize.width, NSWidth (view.bounds))
    - 2 * container.lineFragmentPadding;
  CGFloat cell = [@"0" sizeWithAttributes:@{NSFontAttributeName:view.fixedFace}].width;
  if (cell <= 0 || width < cell) return;
  NSUInteger columns = floor (width / cell), rows = 1, col = 0;
  unichar buf[4096], previous = 0;
  for (NSUInteger at = 0; at < n; )
    {
      NSUInteger count = MIN (n - at, 4096);
      [text getCharacters:buf range:NSMakeRange (at, count)];
      for (NSUInteger i = 0; i < count; ++i)
        {
          unichar c = buf[i];
          if (c == '\r' || c == '\n' || c == 0x2028 || c == 0x2029)
            {
              if (c != '\n' || previous != '\r') ++rows;
              col = 0;
            }
          else
            {
              if (col >= columns) { ++rows; col = 0; }
              col += c == '\t' ? 8 - col % 8 : 1;
            }
          previous = c;
        }
      at += count;
    }
  NSSize size = view.frame.size;
  size.height = rows * view.documentLineHeight + 2 * view.textContainerInset.height;
  if (size.height > NSHeight (view.frame)) [view setFrameSize:size];
}

void
cf_gui_line_numbers (int pane, int style, int digits, int currentLine, int lineCount)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      CFLineRuler *ruler = (CFLineRuler *)scroll.verticalRulerView;
      if (![ruler isKindOfClass:CFLineRuler.class]) return;
      NSUInteger width = 1;
      for (int n = lineCount; n >= 10; n /= 10) ++width;
      width = MAX (width, (NSUInteger)MAX (1, MIN (12, digits)));
      NSUInteger line = MAX (1, currentLine);
      NSUInteger kind = style == 3 ? 3 : style == 2 ? 2 : style == 1 ? 1 : 0;
      if (kind == 3) width = ruler.digits;
      if (ruler.numberStyle != kind || ruler.currentLine != line || ruler.digits != width)
        {
          ruler.numberStyle = kind;
          ruler.currentLine = line;
          if (ruler.digits != width)
            {
              ruler.digits = width;
              [ruler measure];
            }
          rulers_visible (scroll, kind != 0);
          ruler.needsDisplay = YES;
        }
      seed_scroll_height ((CFCodeView *)scroll.documentView);
    }
}

// Numbering and inline displays share the advance attribute. Never
// remove the other owner's kerning when point moves onto a link.
static void
clear_labels (NSTextStorage *store, NSAttributedStringKey key)
{
  NSRange all = NSMakeRange (0, store.length);
  [store enumerateAttribute:key inRange:all options:0 usingBlock:^(id value, NSRange range, BOOL *stop) {
    if (value) [store removeAttribute:NSKernAttributeName range:range];
  }];
  [store removeAttribute:key range:all];
}

// Only preview bounded raster files within the document directory.
// Do not follow a link out of it, fetch URLs or launch a helper.
static NSImage *
org_picture (NSString *directory, NSString *name)
{
  if (!directory.isAbsolutePath || [directory isEqual:@"/"] || !name.length) return nil;
  NSString *path = name.isAbsolutePath ? name : [directory stringByAppendingPathComponent:name];
  path = path.stringByResolvingSymlinksInPath;
  if (![path hasPrefix:[directory stringByAppendingString:@"/"]]) return nil;
  NSDictionary *info = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
  if (![info.fileType isEqual:NSFileTypeRegular] || info.fileSize > (16 << 20)) return nil;
  static NSCache *cache;
  if (!cache)
    {
      cache = [NSCache new];
      cache.totalCostLimit = 32 << 20;
    }
  NSArray *key = @[path, info.fileModificationDate, @(info.fileSize)];
  NSImage *image = [cache objectForKey:key];
  if (image) return image;
  CGImageSourceRef source = CGImageSourceCreateWithURL ((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
  if (!source) return nil;
  NSDictionary *options = @{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                            (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@640,
                            (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES};
  CGImageRef bitmap = CGImageSourceCreateThumbnailAtIndex (source, 0, (__bridge CFDictionaryRef)options);
  CFRelease (source);
  if (!bitmap) return nil;
  CGFloat w = CGImageGetWidth (bitmap), h = CGImageGetHeight (bitmap);
  CGFloat scale = MIN (1, MIN (320 / w, 200 / h));
  image = [[NSImage alloc] initWithCGImage:bitmap size:NSMakeSize (ceil (w * scale), ceil (h * scale))];
  CGImageRelease (bitmap);
  if (image) [cache setObject:image forKey:key cost:(NSUInteger)(4 * w * h)];
  return image;
}

// TeX returns 280 dpi transparent PNGs, with a 12 pt reference face.
// Preserve the bitmap's native resolution and tint its alpha on draw.
static NSImage *
org_formula (CFCodeView *view, const unsigned char *bytes, NSUInteger size)
{
  if (size < 24 || size > (16 << 20) || memcmp (bytes, "\211PNG\r\n\032\n", 8)) return nil;
  NSData *data = [NSData dataWithBytes:bytes length:size];
  CGImageSourceRef src = CGImageSourceCreateWithData ((__bridge CFDataRef)data, NULL);
  if (!src) return nil;
  NSDictionary *info = CFBridgingRelease (CGImageSourceCopyPropertiesAtIndex (src, 0, NULL));
  CGFloat w = [info[(__bridge id)kCGImagePropertyPixelWidth] doubleValue];
  CGFloat h = [info[(__bridge id)kCGImagePropertyPixelHeight] doubleValue];
  CGImageRef bitmap = (w > 0 && h > 0 && w <= 8192 && h <= 2048 && w * h <= (2 << 20))
                      ? CGImageSourceCreateImageAtIndex (src, 0, NULL) : NULL;
  CFRelease (src);
  if (!bitmap) return nil;
  CGFloat scale = MIN (view.fixedFace.pointSize * 72.27 / (280 * 12), MIN (740 / w, 240 / h));
  NSSize dims = NSMakeSize (ceil (w * scale), ceil (h * scale));
  NSImage *mask = [[NSImage alloc] initWithCGImage:bitmap size:dims];
  CGImageRelease (bitmap);
  NSColor *ink = view.textColor ?: NSColor.textColor;
  return [NSImage imageWithSize:dims flipped:YES drawingHandler:^BOOL(NSRect dst) {
    [mask drawInRect:dst fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nil];
    [ink setFill];
    NSRectFillUsingOperation (dst, NSCompositingOperationSourceIn);
    return YES;
  }];
}

void
cf_gui_org_inline (int pane, const unsigned char *bytes, ptrdiff_t length, int count, const char *source)
{
  @autoreleasepool
    {
      CFCodeView *v = host.panes[@(pane)].documentView;
      if (!v || v.hasMarkedText || count < 0 || length < 16LL * count) return;
      NSTextStorage *store = v.textStorage;
      NSMutableIndexSet *hidden = [NSMutableIndexSet indexSet], *labels = [NSMutableIndexSet indexSet];
      NSMutableIndexSet *pictures = [NSMutableIndexSet indexSet];
      NSString *directory = nil;
      NSUInteger tail = 16ULL * count;
      NSUInteger attempts = 0;
      [store beginEditing];
      if (v.inlineLabels.count) clear_labels (store, CFOrgInlineAttribute);
      if (v.hasInlayHints) clear_labels (store, CFInlayHintAttribute);
      v.hasInlayHints = NO;
      for (int i = 0; i < count; ++i)
        {
          uint32_t span[4];
          memcpy (span, bytes + i * sizeof span, sizeof span);
          NSUInteger a = span[0], b = span[1], size = span[2];
          if (a > b || b > store.length || tail + size > (NSUInteger)length) break;
          if (span[3] == 3)
            {
              // A hint reserves advance on the preceding grapheme. Keep
              // the original glyph, insertion points and all text intact.
              NSString *hint = [[NSString alloc] initWithBytes:bytes + tail length:size
                                                       encoding:NSUTF8StringEncoding];
              tail += size;
              if (!hint.length || a != b || !store.length) continue;
              NSString *s = store.string;
              BOOL leading = !a || [NSCharacterSet.controlCharacterSet characterIsMember:[s characterAtIndex:a - 1]];
              if (leading && (a == s.length || [NSCharacterSet.controlCharacterSet characterIsMember:[s characterAtIndex:a]]))
                continue;
              NSRange r = [s rangeOfComposedCharacterSequenceAtIndex:leading ? a : a - 1];
              if ((leading ? r.location : NSMaxRange (r)) != a) continue;
              NSDictionary *style = @{NSFontAttributeName:v.fixedFace};
              CGFloat advance = [[s substringWithRange:r] sizeWithAttributes:style].width;
              CGFloat extra = [hint sizeWithAttributes:style].width;
              NSArray *neighbor = [store attribute:CFInlayHintAttribute atIndex:r.location effectiveRange:NULL];
              if (neighbor)
                extra += [[store attribute:NSKernAttributeName atIndex:r.location effectiveRange:NULL] doubleValue];
              if (leading)
                {
                  // At column zero the first glyph anchors both the hint
                  // and the source character. Its neighbor may already be
                  // using the same anchor for a following hint.
                  hint = [hint stringByAppendingString:[s substringWithRange:r]];
                  if (neighbor) hint = [hint stringByAppendingString:neighbor.firstObject];
                  [labels addIndex:r.location];
                  if (r.length > 1) [hidden addIndexesInRange:NSMakeRange (r.location + 1, r.length - 1)];
                  extra += advance - v.defaultParagraphStyle.defaultTabInterval / 8;
                  advance = 0;
                }
              else if (neighbor)
                {
                  hint = [neighbor.firstObject stringByAppendingString:hint];
                  advance = 0;
                }
              [store addAttributes:@{CFInlayHintAttribute:@[hint, @(advance)], NSKernAttributeName:@(extra)}
                             range:r];
              v.hasInlayHints = YES;
              continue;
            }
          if (a == b) break;
          if (size)
            {
              const unsigned char *label = bytes + tail;
              tail += size;
              NSString *text = nil;
              NSImage *image = nil;
              if (span[3] == 2)
                image = org_formula (v, label, size);
              else
                {
                  text = [[NSString alloc] initWithBytes:label length:size encoding:NSUTF8StringEncoding];
                  if (!text) continue;
                }
              if (span[3] == 1)
                {
                  if (++attempts > 32 || !source) continue;
                  if (!directory)
                    directory = [NSString stringWithUTF8String:source].stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath;
                  image = org_picture (directory, text);
                }
              if (span[3])
                {
                  if (!image) continue;
                  [pictures addIndex:a];
                }
              CGFloat width = image ? image.size.width : [text sizeWithAttributes:@{NSFontAttributeName:v.fixedFace}].width;
              CGFloat pad = width - v.defaultParagraphStyle.defaultTabInterval / 8;
              [labels addIndex:a];
              [store addAttributes:@{CFOrgInlineAttribute:(id)image ?: text, NSKernAttributeName:@(pad)}
                             range:NSMakeRange (a, 1)];
              ++a;
            }
          if (a < b) [hidden addIndexesInRange:NSMakeRange (a, b - a)];
        }
      v.inlineHidden = hidden;
      v.inlineLabels = labels;
      v.inlinePictures = pictures;
      v.hasVirtualLabels = labels.count || v.hasOrgLayout || v.hasInlayHints;
      [store endEditing];
      NSRange all = NSMakeRange (0, store.length);
      [v.layoutManager invalidateGlyphsForCharacterRange:all changeInLength:0 actualCharacterRange:NULL];
      [v.layoutManager invalidateLayoutForCharacterRange:all actualCharacterRange:NULL];
      v.needsDisplay = YES;
    }
}

// TextKit moves existing attributes with a splice. Rewriting the same
// paragraph styles on every heading invalidates the entire document.
// Check every run, including a pasted fragment inside an ordinary body.
static void
org_paragraph (NSTextStorage *store, NSParagraphStyle *style, NSUInteger start, NSUInteger end)
{
  while (start < end)
    {
      NSRange run;
      id prior = [store attribute:NSParagraphStyleAttributeName atIndex:start effectiveRange:&run];
      NSUInteger next = MIN (end, NSMaxRange (run));
      if (![prior isEqual:style])
        [store addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange (start, next - start)];
      start = next;
    }
}

// A verified single-line edit leaves every later paragraph attached
// to its old text. The hidden stars live outside NSTextStorage, so move
// their UTF-16 offsets explicitly, including across emoji insertions.
int
cf_gui_org_line (int pane, NSUInteger start, NSUInteger end, NSInteger delta, int first, int body)
{
  @autoreleasepool
    {
      CFCodeView *v = host.panes[@(pane)].documentView;
      if (!v || !v.hasOrgLayout || v.hasOrgNumbers || v.hasMarkedText
          || start > end || end > v.string.length || delta > (NSInteger)(end - start))
        return 0;
      if (delta && v.maskedStars.count)
        {
          NSMutableIndexSet *stars = [v.maskedStars mutableCopy];
          [stars shiftIndexesStartingAtIndex:(NSUInteger)((NSInteger)end - delta) by:delta];
          v.maskedStars = stars;
        }
      NSParagraphStyle *style = v.defaultParagraphStyle;
      if (body)
        {
          CGFloat unit = style.defaultTabInterval / 8;
          NSMutableParagraphStyle *indented = [style mutableCopy];
          indented.firstLineHeadIndent = first * unit;
          indented.headIndent = body * unit;
          style = indented;
        }
      [v.textStorage beginEditing];
      org_paragraph (v.textStorage, style, start, end);
      [v.textStorage endEditing];
      return 1;
    }
}

// Paragraph geometry belongs to the displayed document. Do not insert
// any prefix characters into the editable string or shift IME offsets.
void
cf_gui_org_layout (int pane, const unsigned char *bytes, ptrdiff_t length, int count)
{
  @autoreleasepool
    {
      CFCodeView *v = host.panes[@(pane)].documentView;
      if (!v || v.hasMarkedText || count < 0 || length < 24LL * count) return;
      NSTextStorage *store = v.textStorage;
      NSString *text = store.string;
      NSRange all = NSMakeRange (0, store.length);
      NSMutableIndexSet *stars = [NSMutableIndexSet indexSet];
      CGFloat unit = v.defaultParagraphStyle.defaultTabInterval / 8;
      NSUInteger tail = count * 24ULL;
      NSMutableDictionary *styles = [NSMutableDictionary dictionary];
      [store beginEditing];
      if (v.hasOrgNumbers) clear_labels (store, CFOrgNumberAttribute);
      v.hasOrgNumbers = NO;
      NSUInteger styled = 0;
      for (int i = 0; i < count; ++i)
        {
          uint32_t h[6], next;
          memcpy (h, bytes + i * sizeof h, sizeof h);
          NSUInteger at = h[0], depth = h[1], end = text.length;
          if (i + 1 < count)
            {
              memcpy (&next, bytes + (i + 1) * sizeof h, sizeof next);
              end = next;
            }
          if (at + depth > end || end > text.length || h[4] > depth || tail + h[5] > (NSUInteger)length)
            break;
          if (h[4]) [stars addIndexesInRange:NSMakeRange (at, h[4])];
          if (h[3])
            {
              org_paragraph (store, v.defaultParagraphStyle, styled, at);
              NSUInteger body = logical_line_end (text, at);
              for (int part = 0; part < 2; ++part)
                {
                  NSUInteger start = part ? body : at, stop = part ? end : body;
                  if (stop <= start || stop > end) continue;
                  NSNumber *key = @(part ? -(int64_t)depth : (int64_t)depth);
                  NSMutableParagraphStyle *style = styles[key];
                  if (!style)
                    {
                      style = [v.defaultParagraphStyle mutableCopy];
                      style.firstLineHeadIndent = unit * (part ? h[3] : h[2]);
                      style.headIndent = unit * h[3];
                      styles[key] = style;
                    }
                  org_paragraph (store, style, start, stop);
                }
              styled = end;
            }
          if (h[5] && at + depth < end)
            {
              v.hasOrgNumbers = YES;
              NSString *number = [[NSString alloc] initWithBytes:bytes + tail length:h[5]
                                                        encoding:NSASCIIStringEncoding];
              if (number)
                [store addAttributes:@{CFOrgNumberAttribute:number, NSKernAttributeName:@(h[5] * unit)}
                               range:NSMakeRange (at + depth, 1)];
            }
          tail += h[5];
        }
      if (v.hasOrgLayout) org_paragraph (store, v.defaultParagraphStyle, styled, store.length);
      BOOL changed = ![stars isEqualToIndexSet:v.maskedStars];
      v.hasOrgLayout = count > 0;
      v.hasVirtualLabels = v.hasOrgLayout || v.inlineLabels.count || v.hasInlayHints;
      v.maskedStars = stars;
      [store endEditing];
      // Paragraph and numbering changes are tracked by NSTextStorage.
      // Hidden stars also change glyph generation outside the storage.
      if (!changed) return;
      [v.layoutManager invalidateGlyphsForCharacterRange:all changeInLength:0 actualCharacterRange:NULL];
      [v.layoutManager invalidateLayoutForCharacterRange:all actualCharacterRange:NULL];
      invalidate_lines (v, 0);
      v.needsDisplay = YES;
    }
}

void
cf_gui_folds (int pane, const unsigned char *bytes, int count)
{
  @autoreleasepool
    {
      CFCodeView *v = host.panes[@(pane)].documentView;
      if (!v || v.hasMarkedText || (!count && !v.hiddenCharacters.count)) return;
      NSMutableIndexSet *next = [NSMutableIndexSet indexSet];
      for (int i = 0; i < count; ++i)
        {
          uint32_t row[2];
          memcpy (row, bytes + i * sizeof row, sizeof row);
          if (row[0] < row[1] && row[1] <= v.string.length)
            [next addIndexesInRange:NSMakeRange (row[0], row[1] - row[0])];
        }
      if ([v.hiddenCharacters isEqual:next]) return;
      NSUInteger start = MIN (v.hiddenCharacters.count ? v.hiddenCharacters.firstIndex : NSNotFound,
                              next.firstIndex);
      v.hiddenCharacters = next;
      if (start < v.string.length)
        {
          start = [v.string lineRangeForRange:NSMakeRange (start, 0)].location;
          NSRange dirty = NSMakeRange (start, v.string.length - start);
          [v.layoutManager invalidateGlyphsForCharacterRange:dirty changeInLength:0 actualCharacterRange:NULL];
          [v.layoutManager invalidateLayoutForCharacterRange:dirty actualCharacterRange:NULL];
        }
      invalidate_lines (v, 0);
      if (v == host.view) [v scrollRangeToVisible:NSMakeRange (((CFCodeView *)v).activeEnd, 0)];
      v.needsDisplay = YES;
    }
}

// AppKit can move, split or discard temporary runs when editing. Compare
// the actual ink, including gaps, instead of trusting last frame's ranges.
static void
sync_ink (NSLayoutManager *layout, NSUInteger start, NSUInteger end, NSColor *ink)
{
  while (start < end)
    {
      NSRange run;
      NSColor *old = [layout temporaryAttribute:NSForegroundColorAttributeName
                              atCharacterIndex:start effectiveRange:&run];
      if ((old != ink && ![old isEqual:ink]) || NSMaxRange (run) <= start)
        {
          NSRange range = NSMakeRange (start, end - start);
          if (ink)
            [layout addTemporaryAttribute:NSForegroundColorAttributeName value:ink forCharacterRange:range];
          else
            [layout removeTemporaryAttribute:NSForegroundColorAttributeName forCharacterRange:range];
          return;
        }
      start = NSMaxRange (run);
    }
}

// A sorted, disjoint map can have one temporary foreground per run.
// Font traits live in the text storage, independent of temporary ink.
// Underlines, backgrounds and strikethroughs require the full path.
static BOOL
foreground_map (const unsigned char *bytes, int count, NSUInteger length,
                NSUInteger colors, NSUInteger accents, BOOL *faces)
{
  uint32_t end = 0;
  for (int i = 0; i < count; ++i)
    {
      uint32_t row[3];
      memcpy (row, bytes + i * sizeof row, sizeof row);
      if (row[0] < end || row[0] >= row[1] || row[1] > length
          || (row[2] & (8 | 16 | 128)) || (row[2] & 7) >= colors || (row[2] >> 8) >= accents)
        return NO;
      if (row[2] & (32 | 64)) *faces = YES;
      end = row[1];
    }
  return YES;
}

static void
refresh_ink (CFCodeView *code, const unsigned char *bytes, int count, NSArray *palette)
{
  NSLayoutManager *layout = code.layoutManager;
  NSUInteger start = 0;
  for (int i = 0; i < count; ++i)
    {
      uint32_t row[3];
      memcpy (row, bytes + i * sizeof row, sizeof row);
      sync_ink (layout, start, row[0], nil);
      unsigned color = row[2] & 7, extended = row[2] >> 8;
      NSColor *ink = extended ? code.orgColors[extended] : color ? palette[color] : nil;
      sync_ink (layout, row[0], row[1], ink);
      start = row[1];
    }
  sync_ink (layout, start, code.string.length, nil);
}

static void
clear_temporary_styles (NSLayoutManager *layout, NSUInteger length)
{
  // Removing even an absent attribute invalidates every laid-out glyph
  // in the range. Skip plain gaps and preserve attributes owned by AppKit.
  NSArray *keys = @[NSForegroundColorAttributeName, NSBackgroundColorAttributeName,
                    NSUnderlineStyleAttributeName, NSUnderlineColorAttributeName,
                    NSStrikethroughStyleAttributeName];
  for (NSUInteger pos = 0; pos < length; )
    {
      NSRange run = {0, 0};
      NSDictionary *old = [layout temporaryAttributesAtCharacterIndex:pos effectiveRange:&run];
      if (!NSLocationInRange (pos, run))
        {
          for (NSString *key in keys)
            [layout removeTemporaryAttribute:key forCharacterRange:NSMakeRange (pos, length - pos)];
          break;
        }
      NSUInteger end = MIN (length, NSMaxRange (run));
      if (old.count)
        {
          NSMutableDictionary *other = [old mutableCopy];
          [other removeObjectsForKeys:keys];
          if (other.count != old.count)
            [layout setTemporaryAttributes:other forCharacterRange:NSMakeRange (pos, end - pos)];
        }
      pos = end;
    }
}

static void
repaint_styles (NSScrollView *scroll, ptrdiff_t diagnostic)
{
  [scroll.documentView setNeedsDisplay:YES];
  CFLineRuler *ruler = (CFLineRuler *)scroll.verticalRulerView;
  if ([ruler isKindOfClass:CFLineRuler.class])
    {
      ruler.diagnostic = diagnostic < 0 ? NSNotFound : (NSUInteger) diagnostic;
      ruler.needsDisplay = YES;
    }
}

void
cf_gui_styles (int pane, int theme, const unsigned char *bytes, int count, ptrdiff_t diagnostic,
               ptrdiff_t focus, ptrdiff_t focusEnd, ptrdiff_t preserve)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      NSTextView *v = scroll.documentView;
      if (!v || v.hasMarkedText) return;
      NSLayoutManager *layout = v.layoutManager;
      NSUInteger n = v.string.length;
      CFCodeView *code = (CFCodeView *)v;
      // TextKit merges a new edit with a still-unfixed suffix. An edit
      // at the top then fixes the first 64K UTF-16 units on every key.
      // Finish a bounded initial pass once per document or font change.
      if (code.prepareFonts)
        {
          code.prepareFonts = NO;
          if (n >= 65536 && n <= 262144)
            [v.textStorage ensureAttributesAreFixedInRange:NSMakeRange (0, n)];
        }
      BOOL previous = code.foregroundOnly, faces = NO;
      // A scroll adds styles without removing earlier ones. Only a
      // complete repaint can retire an older, more complex map.
      // Plain Org paragraph indents do not own temporary colors. Virtual
      // labels, images and numbering still require a complete repaint.
      code.foregroundOnly = (preserve >= 0 || previous) && diagnostic < 0 && focus < 0 && !code.hiddenCharacters.count
        && !code.hasOrgNumbers && !code.inlineHidden.count && !code.inlineLabels.count
        && !code.inlinePictures.count && !code.hasInlayHints && !code.workbenchTracking
        && foreground_map (bytes, count, n, host.syntaxColors.count, code.orgColors.count, &faces);
      BOOL compare = previous && code.foregroundOnly && preserve >= 0;
      if (compare && !faces && !code.styledEnd)
        {
          refresh_ink (code, bytes, count, host.syntaxColors);
          repaint_styles (scroll, diagnostic);
          return;
        }
      // A negative prefix extends the same document's styled viewport.
      // On edits clear stale fonts from the start of the changed line.
      NSUInteger keep = preserve < 0 ? n : MIN ((NSUInteger)preserve, n);
      if (preserve > 0 && keep)
        keep = [v.string lineRangeForRange:NSMakeRange (keep, 0)].location;
      NSUInteger offset = 0;
      [v.textStorage beginEditing];
      for (int i = 0; i < count; ++i)
        {
          uint32_t row[3];
          memcpy (row, bytes + i * sizeof row, sizeof row);
          unsigned traits = (row[2] >> 5) & 3;
          if (!traits || row[0] < offset || row[1] > n || row[0] >= row[1]
              || [code.hiddenCharacters containsIndexesInRange:NSMakeRange (row[0], row[1] - row[0])])
            continue;
          NSUInteger clear = MAX (offset, keep);
          if (row[0] > clear) apply_face (code, NSMakeRange (clear, row[0] - clear), 0);
          apply_face (code, NSMakeRange (row[0], row[1] - row[0]), traits);
          offset = row[1];
        }
      NSUInteger clear = MAX (offset, keep);
      if (n > clear) apply_face (code, NSMakeRange (clear, n - clear), 0);
      code.styledEnd = MAX (offset, MIN (keep, code.styledEnd));
      NSRange edited = v.textStorage.editedRange;
      [v.textStorage endEditing];
      // TextKit invalidates individual paragraphs after changing a font.
      // A collapsed subtree joins several paragraphs to one visual line.
      // Retypeset from its heading so a suffix can't form a second row.
      if (code.hiddenCharacters.count && edited.location != NSNotFound)
        {
          NSUInteger start = MIN (code.hiddenCharacters.firstIndex, edited.location);
          start = [v.string lineRangeForRange:NSMakeRange (start, 0)].location;
          [layout invalidateLayoutForCharacterRange:NSMakeRange (start, n - start) actualCharacterRange:NULL];
        }
      if (compare)
        {
          refresh_ink (code, bytes, count, host.syntaxColors);
          repaint_styles (scroll, diagnostic);
          return;
        }
      if (preserve >= 0) clear_temporary_styles (layout, n);
      NSArray *palette = host.syntaxColors;
      NSArray *org = ((CFCodeView *)v).orgColors;
      NSMutableDictionary *styles = [NSMutableDictionary dictionary];
      for (int i = 0; i < count; ++i)
        {
          uint32_t row[3];
          memcpy (row, bytes + i * sizeof row, sizeof row);
          unsigned color = row[2] & 7;
          unsigned extended = row[2] >> 8;
          if (row[1] > n || row[0] >= row[1] || color >= palette.count || extended >= org.count) continue;
          NSRange range = NSMakeRange (row[0], row[1] - row[0]);
          NSNumber *key = @(row[2]);
          NSMutableDictionary *attrs = styles[key];
          if (!attrs)
            {
              styles[key] = attrs = [NSMutableDictionary dictionary];
              NSColor *ink = extended ? org[extended] : palette[color];
              if (row[2] & 16) attrs[NSBackgroundColorAttributeName] = [ink colorWithAlphaComponent:0.27];
              else if (color || extended) attrs[NSForegroundColorAttributeName] = ink;
              if (row[2] & 8)
                {
                  attrs[NSUnderlineStyleAttributeName] = @(NSUnderlineStyleSingle);
                  attrs[NSUnderlineColorAttributeName] = ink;
                }
              if (row[2] & 128) attrs[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
            }
          [layout addTemporaryAttributes:attrs forCharacterRange:range];
        }
      if (focus >= 0 && focusEnd >= focus && (NSUInteger) focusEnd <= n)
        {
          NSRange line = NSMakeRange (focus, focusEnd - focus);
          NSColor *muted = theme ? palette[3] : [v.textColor colorWithAlphaComponent:0.42];
          if (line.location)
            [layout addTemporaryAttribute:NSForegroundColorAttributeName value:muted
                        forCharacterRange:NSMakeRange (0, line.location)];
          if (NSMaxRange (line) < n)
            [layout addTemporaryAttribute:NSForegroundColorAttributeName value:muted
                        forCharacterRange:NSMakeRange (NSMaxRange (line), n - NSMaxRange (line))];
        }
      if (diagnostic >= 0 && (NSUInteger) diagnostic < n)
        {
          NSRange range = [v.string rangeOfComposedCharacterSequenceAtIndex:diagnostic];
          [layout addTemporaryAttributes:@{NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
                                           NSUnderlineColorAttributeName: palette[6]}
                       forCharacterRange:range];
        }
      // Decorations on a hidden body would be painted at its collapsed
      // position, e.g. the underlines of every link over the ellipsis.
      [code.hiddenCharacters enumerateRangesUsingBlock:^(NSRange r, BOOL *stop) {
        [layout setTemporaryAttributes:@{} forCharacterRange:r];
      }];
      repaint_styles (scroll, diagnostic);
    }
}

// Replace only the changed span, preserving layout outside it. Full
// reconciliation is reserved for initial display and error recovery.
int
cf_gui_show_pane (const void *bytes, size_t length, int pane, int flags, NSUInteger start,
             NSUInteger end, NSUInteger anchor, NSUInteger point)
{
  @autoreleasepool
    {
      NSUInteger a = MIN (anchor, point), b = MAX (anchor, point);
      NSString *s = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
      NSTextView *v = host.panes[@(pane)].documentView;
      BOOL peer = v != host.view;
      BOOL full = flags & 1, reveal = flags & 2;
      if (!v)
        return 0;
      NSUInteger n = v.string.length;
      if (full)
        {
          start = 0;
          end = n;
        }
      if (!s || end < start || end > n || b < a || b > n - (end - start) + s.length)
        return 0;
      host.syncing = YES;
      @try
        {
          if (full)
            {
              CFCodeView *code = (CFCodeView *)v;
              if (code.workbenchTracking)
                {
                  [code removeTrackingArea:code.workbenchTracking];
                  code.workbenchTracking = nil;
                  code.workbenchPoint = code.workbenchHover = NSMakeRange (0, 0);
                }
              // Let TextKit map the viewport directly to a distant
              // paragraph. Idle prefix layout would keep moving the thumb.
              code.layoutManager.allowsNonContiguousLayout = (flags & 4) != 0;
              code.layoutManager.backgroundLayoutEnabled = !code.layoutManager.allowsNonContiguousLayout;
              code.hiddenCharacters = nil;
              code.maskedStars = nil;
              code.inlineHidden = code.inlineLabels = nil;
              code.inlinePictures = nil;
              code.hasOrgLayout = code.hasOrgNumbers = NO;
              code.hasInlayHints = NO;
              code.hasVirtualLabels = NO;
              code.styledEnd = 0;
              code.prepareFonts = code.estimateHeight = YES;
              code.foregroundOnly = NO;
              // A pane may be switching away from a styled heading or
              // selection. Don't inherit its font, color or private tags.
              if (code.fixedFace && code.orgColors.count)
                {
                  NSDictionary *base = @{ NSFontAttributeName:code.fixedFace,
                                          NSParagraphStyleAttributeName:v.defaultParagraphStyle,
                                          NSForegroundColorAttributeName:code.orgColors.firstObject };
                  [v.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:s attributes:base]];
                  v.typingAttributes = base;
                }
              else v.string = s;
              v.needsDisplay = YES;
            }
          else if (end != start || s.length)
            {
              [v.textStorage replaceCharactersInRange:NSMakeRange (start, end - start)
                                            withString:s];
              extend_style_bound ((CFCodeView *)v, start, (NSInteger)s.length - (NSInteger)(end - start));
              plain_inserted_face ((CFCodeView *)v, NSMakeRange (start, s.length));
            }
          if (full || end != start || s.length)
            invalidate_lines (v, start);
          ((CFCodeView *)v).anchor = anchor;
          if (!NSEqualRanges (v.selectedRange, NSMakeRange (a, b - a)))
            v.selectedRange = NSMakeRange (a, b - a);
          CFCodeView *code = (CFCodeView *)v;
          if (code.workbenchTracking) [code highlightWorkbench:code.workbenchHover];
          if (!peer || full || reveal)
            [v scrollRangeToVisible:NSMakeRange (point, 0)];
        }
      @finally
        {
          host.syncing = NO;
        }
      if (!peer)
        [host acknowledge];
      return 1;
    }
}

unsigned
cf_gui_hint_size (void)
{
  @autoreleasepool
    {
      NSFont *font = editor_font (NO, -2, NO);
      CGFloat cell = [@"0" sizeWithAttributes:@{NSFontAttributeName:font}].width;
      NSRect bounds = host.window.contentView.bounds;
      int cols = (NSWidth (bounds) - 32) / MAX (1, cell);
      int rows = NSHeight (bounds) / (2 * ceil (font.ascender - font.descender + font.leading + 2));
      return (MIN (12, MAX (2, rows)) << 16) | MIN (65535, MAX (1, cols));
    }
}

void
cf_gui_which_key (const char *text)
{
  @autoreleasepool
    {
      [host.keyHints removeFromSuperview];
      host.keyHints = nil;
      if (!text || !*text) return;
      NSView *parent = host.window.contentView;
      CFKeyHints *hints = [[CFKeyHints alloc] initWithFrame:NSZeroRect];
      hints.identifier = @"ChezWhichKey";
      hints.editable = hints.selectable = hints.bezeled = hints.bordered = NO;
      hints.drawsBackground = YES;
      hints.backgroundColor = host.status.backgroundColor;
      hints.textColor = host.view.textColor ?: NSColor.textColor;
      hints.font = editor_font (NO, -2, NO);
      hints.lineBreakMode = NSLineBreakByClipping;
      hints.stringValue = [NSString stringWithUTF8String:text];
      hints.accessibilityLabel = @"Available keys";
      CGFloat width = NSWidth (parent.bounds) - 16;
      NSSize size = [hints.cell cellSizeForBounds:NSMakeRect (0, 0, width, CGFLOAT_MAX)];
      hints.frame = NSMakeRect (8, NSMaxY (host.status.frame) + 4, width,
                                MIN (ceil (size.height) + 8, NSHeight (parent.bounds) * 0.65));
      hints.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
      [parent addSubview:hints positioned:NSWindowAbove relativeTo:nil];
      host.keyHints = hints;
    }
}

// The effective keymaps include built-ins and any profile overrides.
void
cf_gui_keymap (const char *tokens, const char *right)
{
  @autoreleasepool
    {
      host.keyRoots = tokens && *tokens ? [NSSet setWithArray:
        [[NSString stringWithUTF8String:tokens] componentsSeparatedByCharactersInSet:
          NSCharacterSet.whitespaceAndNewlineCharacterSet]] : nil;
      host.rightKeyRoots = right && *right ? [NSSet setWithArray:
        [[NSString stringWithUTF8String:right] componentsSeparatedByCharactersInSet:
          NSCharacterSet.whitespaceAndNewlineCharacterSet]] : nil;
    }
}

static NSString *
modified_key (NSEvent *event, BOOL ctrl, BOOL option, BOOL shift)
{
  NSString *name = event.charactersIgnoringModifiers;
  switch (event.keyCode)
    {
    case 36: case 76: name = shift ? @"S-RET" : @"RET"; break;
    case 48: name = @"TAB"; break;
    case 49: name = @"SPC"; break;
    case 51: name = shift ? @"S-DEL" : @"DEL"; break;
    case 117: name = shift ? @"S-delete" : @"delete"; break;
    case 115: name = shift ? @"S-home" : @"home"; break;
    case 119: name = shift ? @"S-end" : @"end"; break;
    case 123: case 124: case 125: case 126:
      name = @[@"left", @"right", @"down", @"up"][event.keyCode - 123];
      if (shift) name = [@"S-" stringByAppendingString:name];
      break;
    default: name = shift ? name.uppercaseString : name.lowercaseString;
    }
  if (!ctrl && !option) return name;
  return [(ctrl ? (option ? @"C-M-" : @"C-") : @"M-") stringByAppendingString:name];
}

static int
publish_key (NSString *token, unsigned char *result, int action)
{
  host.payload = [token dataUsingEncoding:NSUTF8StringEncoding];
  uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
  memcpy (result, fields, sizeof fields);
  return action;
}

void
cf_gui_key_state (int prefix, int suggestion, int numeric)
{
  host.pendingKey = prefix;
  host.suggestion = suggestion;
  host.numericArgument = numeric & 1;
  host.recordingMacro = (numeric & 2) != 0;
  host.writingMode = (numeric & 4) != 0;
}

// Never carry preedit or a late commit from one PTY into another.
static CFTerminalInput *
terminal_input (CFCodeView *view)
{
  CFTerminalInput *input = host.terminalInput;
  NSView<CFTerminalTarget> *target = host.terminal;
  if (!target && host.termSession) target = view;
  if (!target && !input) return nil;
  if (target != host.window.firstResponder || host.action || quitPending || pendingFrame || closingFrame)
    target = nil;
  if (target && target == input.superview) return input;
  end_terminal_input ();
  if (target)
    {
      host.terminalInput = [[CFTerminalInput alloc] initWithFrame:NSMakeRect (0, 0, 60, 24)];
      [host.terminalInput beginIn:target font:editor_font (NO, 0, NO)];
    }
  return host.terminalInput;
}

// 6 = committed replacement, 7 = selection only. Publish these before
// requests so Save and buffer switching see all committed input.
int
cf_gui_next (unsigned char *result)
{
  BOOL escapedPreedit = NO;
  for (;;)
    @autoreleasepool
      {
        CFCodeView *v = (CFCodeView *)host.view;
        CFTerminalInput *terminal = terminal_input (v);
        NSData *commit = [terminal takeCommit];
        if (commit.length)
          {
            [host.terminal clearSelection];
            host.payload = commit;
            uint64_t fields[] = {0, 0, 0, 0, commit.length};
            memcpy (result, fields, sizeof fields);
            return 40;
          }
        NSResponder *responder = host.window.firstResponder;
        NSNumber *clicked = nil;
        if (responder != v && [responder isKindOfClass:CFCodeView.class])
          clicked = [host.panes allKeysForObject:((NSTextView *) responder).enclosingScrollView].firstObject;
        if ((quitPending || host.action || clicked || pendingFrame || closingFrame) && v.hasMarkedText)
          [v unmarkText];
        NSTimeInterval wait = host.terminal ? 0.012 : 0.05;
        if (!v.hasMarkedText)
          {
            NSRange sel = v.selectedRange;
            BOOL edit = host.prefix != NSNotFound;
            if (edit || !NSEqualRanges (sel, host.lastSelection))
              {
                NSUInteger a = edit ? host.prefix : 0;
                NSUInteger b = edit ? host.baseLength - host.suffix : 0;
                if (edit)
                  {
                    NSRange range = NSMakeRange (a, v.string.length - host.suffix - a);
                    // An IME can also commit by unmarking in place. Only
                    // repair the changed span, after composition has ended.
                    plain_inserted_face ((CFCodeView *)v, range);
                    NSString *s = [v.string substringWithRange:range];
                    host.payload = [s dataUsingEncoding:NSUTF8StringEncoding];
                    if (!host.payload)
                      return -1;
                  }
                uint64_t fields[] = {a, b, 0, 0, host.payload.length, host.inputAnchor, host.inputPoint};
                [(CFCodeView *)v publishSelection:fields];
                memcpy (result, fields, sizeof fields);
                if (edit && escapedPreedit) return 65;
                return edit ? (host.pasted ? 44 : host.composed ? 60 : 6) : 7;
              }
            if (quitPending && (!host.action || host.action == 15))
              {
                // Quit supersedes a queued Close Buffer, including on Cancel.
                host.action = 0;
                quitPending = NO;
                return 1;
              }
            if (host.copied)
              {
                host.payload = host.copied;
                host.copied = nil;
                uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                memcpy (result, fields, sizeof fields);
                return 43;
              }
            if (clicked)
              {
                uint64_t fields[] = {clicked.unsignedIntValue, 0, 0, 0, 0};
                [(CFCodeView *)responder publishSelection:fields];
                memcpy (result, fields, sizeof fields);
                return 11;
              }
            // Flush any pending replacement before changing the editor's
            // active writer. Only Scheme may discard a frame's pane tree.
            if (!host.action && (closingFrame || pendingFrame))
              {
                int action = closingFrame ? 63 : 62;
                int identifier = closingFrame ?: pendingFrame;
                if (closingFrame) closingFrame = 0;
                else pendingFrame = 0;
                if (frames[@(identifier)] && (action == 63 || identifier != host.frameID))
                  {
                    uint64_t fields[] = {identifier, 0, 0, 0, 0};
                    memcpy (result, fields, sizeof fields);
                    return action;
                  }
              }
            if (host.files.count && !host.action)
              {
                // Finder can open a document in an already running, hidden
                // application. Wait for any pending frame switch above.
                present_window (host.window);
                host.payload = [host.files.firstObject dataUsingEncoding:NSUTF8StringEncoding];
                [host.files removeObjectAtIndex:0];
                uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                memcpy (result, fields, sizeof fields);
                return 38;
              }
            if (host.action)
              {
                int action = host.action;
                host.action = 0;
                if (action == 42 || action == 52 || action == 54)
                  {
                    uint64_t index = host.clickOffset;
                    memcpy (result, &index, sizeof index);
                  }
                else if (action == 59 || action == 61 || action == 64)
                  {
                    host.payload = host.pendingInput;
                    host.pendingInput = nil;
                    uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                    memcpy (result, fields, sizeof fields);
                  }
                return action;
              }
            // Continuous trackpad events must not starve fontification.
            // Return a viewport notification, never a false idle tick.
            if (host.scrolled && !host.terminal)
              {
                // Wake for the trailing viewport even when no further
                // event arrives. The normal idle timeout is 50 ms.
                wait = host.lastScrollPaint + 1.0 / 60 - CACurrentMediaTime ();
                if (wait <= 0) return 58;
              }
          }
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                            untilDate:[NSDate dateWithTimeIntervalSinceNow:wait]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        // Waiting can run a timer, input service or accessibility action.
        // Deliver its completed edit/selection before interpreting the
        // next chord, otherwise the delayed selection cancels the prefix.
        if (event.type == NSEventTypeKeyDown && !v.hasMarkedText
            && (host.prefix != NSNotFound || quitPending || host.action || host.copied
                || !NSEqualRanges (v.selectedRange, host.lastSelection)
                || (terminal.string.length && !terminal.hasMarkedText)
                || host.window.firstResponder != responder))
          {
            [NSApp postEvent:event atStart:YES];
            continue;
          }
        if (event.window && event.window != host.window
            && (event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeKeyDown
                || event.type == NSEventTypeRightMouseDown)
            && [event.window.delegate isKindOfClass:CFEditingWindow.class])
          {
            int target = ((CFEditingWindow *)event.window.delegate).frameID;
            if (frames[@(target)])
              {
                pendingFrame = target;
                [NSApp postEvent:event atStart:YES];
                continue;
              }
          }
        if (event.type == NSEventTypeKeyDown && v.inputTimer)
          [v.inputTimer dequeuedKeyAt:event.timestamp];
        // Some input sources report lower-case key equivalents even
        // with Shift held. Dispatch history and reload explicitly.
        NSString *key = event.type == NSEventTypeKeyDown
          ? event.charactersIgnoringModifiers.lowercaseString : nil;
        // A single offscreen window can have number zero. AppKit then
        // leaves the window of a posted key event unset.
        BOOL documentKey = key && (event.window == host.window
          || (!event.window && !event.windowNumber && !host.window.windowNumber && frames.count == 1));
        // Globe-F can arrive as an ordinary function-modified F. Catch
        // it before the terminal or an editor prefix consumes the key.
        NSEventModifierFlags mods = event.modifierFlags
          & (NSEventModifierFlagControl | NSEventModifierFlagCommand | NSEventModifierFlagShift
             | NSEventModifierFlagOption | NSEventModifierFlagFunction);
        if (documentKey && [key isEqualToString:@"f"]
            && (mods == NSEventModifierFlagFunction
                || mods == (NSEventModifierFlagControl | NSEventModifierFlagCommand)))
          {
            if (!event.isARepeat) [host.window toggleFullScreen:nil];
            continue;
          }
        // A pending editor prefix must never consume the application shortcut.
        if ([key isEqualToString:@"q"]
            && (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl
                                       | NSEventModifierFlagOption | NSEventModifierFlagShift))
               == NSEventModifierFlagCommand)
          {
            quitPending = YES;
            continue;
          }
        NSSet *roots = (mods & NSEventModifierFlagOption) && (event.modifierFlags & NX_DEVICERALTKEYMASK)
          ? host.rightKeyRoots : host.keyRoots;
        // These editor prefixes also work during terminal composition.
        // Discard the unfinished syllable before dispatching the prefix.
        BOOL termPrefix = host.termSession && !host.terminal
          && (((mods & NSEventModifierFlagControl) && ([key isEqualToString:@"x"] || [key isEqualToString:@"c"]))
              || (mods == NSEventModifierFlagOption && [key isEqualToString:@"x"] && [roots containsObject:@"M-x"]));
        if (terminal.hasMarkedText && documentKey
            && !(mods & NSEventModifierFlagCommand))
          {
            if (termPrefix)
              end_terminal_input ();
            else
              {
                [host.window handleTerminalKey:event client:terminal];
                continue;
              }
          }
        // Forward modified navigation as symbolic keys. Scheme encodes
        // the same terminal sequences for both kinds of PTY.
        if (documentKey && (host.terminal || (host.termSession && !host.pendingKey
                                               && host.window.firstResponder == v))
            && !(mods & NSEventModifierFlagCommand)
            && (mods & (NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift))
            && ((event.keyCode >= 123 && event.keyCode <= 126)
                || event.keyCode == 115 || event.keyCode == 119))
          return publish_key (modified_key (event, (mods & NSEventModifierFlagControl) != 0,
                                             (mods & NSEventModifierFlagOption) != 0,
                                             (mods & NSEventModifierFlagShift) != 0), result, 67);
        if (host.terminal && documentKey)
          {
            BOOL cmd = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
            if (mods == NSEventModifierFlagCommand && [key isEqualToString:@"a"])
              { [host.terminal selectAll:nil]; continue; }
            if (mods == NSEventModifierFlagCommand && [key isEqualToString:@"c"])
              { [host.terminal copy:nil]; continue; }
            if (mods == NSEventModifierFlagCommand && [key isEqualToString:@"b"]) return 16;
            if ((cmd && ([key isEqualToString:@"4"] || [key isEqualToString:@"w"]))
                || [event.characters isEqualToString:@"\035"])
              return 39;
            if (!cmd && (event.modifierFlags & NSEventModifierFlagShift))
              {
                if (event.keyCode == 116) return 48;
                if (event.keyCode == 121) return 49;
              }
            if (!cmd || [key isEqualToString:@"v"])
              {
                if ([terminal handlePrintableKey:event]) continue;
                NSString *input = [host.terminal inputForKey:event];
                host.payload = [input dataUsingEncoding:NSUTF8StringEncoding];
                uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                memcpy (result, fields, sizeof fields);
                return 40;
              }
          }
        BOOL editorCommand = documentKey
            && host.window.firstResponder == v && !v.hasMarkedText
            && (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl
                                       | NSEventModifierFlagOption)) == NSEventModifierFlagCommand;
        // Capture only explicit prefixes and active suggestions. AppKit
        // still owns composition, ordinary Tab, and unmodified editing.
        if (documentKey && host.window.firstResponder == v
            && !v.hasMarkedText && !host.terminal)
          {
            BOOL ctrl = (event.modifierFlags & NSEventModifierFlagControl) != 0;
            if (editorCommand && host.termSession && [key isEqualToString:@"v"])
              {
                NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
                if (text) return publish_key (text, result, 66);
                continue;
              }
            if (editorCommand && [key isEqualToString:@"+"]) return 46;
            if (host.suggestion && event.keyCode == 48 && !ctrl
                && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption)))
              return event.modifierFlags & NSEventModifierFlagShift ? 51 : 50;
            if ((event.keyCode == 53 || (ctrl && [key isEqualToString:@"g"]))
                && (!host.termSession || host.pendingKey)) return 47;
            BOOL option = (event.modifierFlags & NSEventModifierFlagOption) != 0;
            BOOL shift = (event.modifierFlags & NSEventModifierFlagShift) != 0;
            BOOL command = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
            // Match the unmodified key on either side. Unbound Option
            // combinations still go to AppKit, including dead keys.
            if (host.termSession && !host.pendingKey && !command && !termPrefix)
              {
                if ([terminal handlePrintableKey:event]) continue;
                NSString *input = [CFGridView vtInputForKey:event application:NO paste:NO];
                if (input.length)
                  {
                    host.payload = [input dataUsingEncoding:NSUTF8StringEncoding];
                    uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                    memcpy (result, fields, sizeof fields);
                    return 40;
                  }
              }
            if (!command && host.window.firstResponder == v && !v.hasMarkedText)
              {
                NSString *s = event.charactersIgnoringModifiers;
                unichar ch = s.length == 1 ? [s characterAtIndex:0] : 0;
                if (ch >= NSF1FunctionKey && ch <= NSF12FunctionKey)
                  {
                    NSString *token = [NSString stringWithFormat:@"%@%@%@F%d", ctrl ? @"C-" : @"",
                                       option ? @"M-" : @"", shift ? @"S-" : @"", (int) (ch - NSF1FunctionKey + 1)];
                    if (host.pendingKey || [roots containsObject:token]) return publish_key (token, result, 45);
                  }
              }
            if (!host.pendingKey && !command)
              {
                if (!ctrl && !option && host.window.firstResponder == v
                    && (!v.editable || (v.bindPrintableKeys && !v.hasMarkedText)))
                  {
                    // Keymaps use symbolic names for navigation keys. Keep
                    // the original case of ordinary printable characters.
                    NSString *token = (event.keyCode == 36 || event.keyCode == 76
                                       || event.keyCode == 49 || event.keyCode == 117
                                       || (event.keyCode >= 123 && event.keyCode <= 126))
                      ? modified_key (event, NO, NO, shift) : event.charactersIgnoringModifiers;
                    if ([host.keyRoots containsObject:token])
                      return publish_key (token, result, 45);
                  }
                if (!option && !ctrl && event.keyCode == 48 && host.window.firstResponder == v)
                  {
                    NSString *token = shift ? @"S-TAB" : @"TAB";
                    if ([host.keyRoots containsObject:token]) return publish_key (token, result, 45);
                  }
                // In documents M-x follows the effective Scheme keymap,
                // including local replacements, just like other Meta keys.
                if (host.pageMode && option && !ctrl && !shift && [key isEqualToString:@"x"]
                    && [roots containsObject:@"M-x"]) return 37;
                if (!option && !ctrl && !shift && host.window.firstResponder == v
                    && event.keyCode == 51 && [host.keyRoots containsObject:@"DEL"])
                  return publish_key (@"DEL", result, 45);
                if ((host.numericArgument || (host.recordingMacro && !shift))
                    && !option && !ctrl && host.window.firstResponder == v)
                  {
                    switch (event.keyCode)
                      {
                      case 51: return publish_key (@"DEL", result, 45);
                      case 123: return publish_key (@"C-b", result, 45);
                      case 124: return publish_key (@"C-f", result, 45);
                      case 125: return publish_key (@"C-n", result, 45);
                      case 126: return publish_key (@"C-p", result, 45);
                      }
                  }
                // Read-only projections can bind plain arrows, for example
                // moving a field in the Org property grid. Keep ordinary
                // document navigation and input methods in AppKit.
                BOOL edge = !host.pageMode && (event.keyCode == 115 || event.keyCode == 119);
                if ((edge || ctrl || option || ((shift || !v.editable) && event.keyCode >= 123 && event.keyCode <= 126))
                    && host.window.firstResponder == v && roots.count)
                  {
                    NSString *token = modified_key (event, ctrl, option, shift);
                    if ([roots containsObject:token])
                      return publish_key (token, result, 45);
                  }
                if (ctrl && !option && [key isEqualToString:@"s"]) return 56;
                if (ctrl && !option && [key isEqualToString:@"r"]) return publish_key (@"C-r", result, 45);
              }
            if (host.pageMode && !command && !host.pendingKey
                && host.window.firstResponder == v
                && !(option && ([@[@"x", @"w"] containsObject:key]))
                && !(ctrl && ([@[@";", @"x", @"c", @"h", @"s", @"r"] containsObject:key])))
              {
                NSString *token = nil;
                switch (event.keyCode)
                  {
                  case 36: case 76: token = @"return"; break;
                  case 48: token = shift ? @"backtab" : @"tab"; break;
                  case 51: token = @"backspace"; break;
                  case 116: token = @"page-up"; break;
                  case 121: token = @"page-down"; break;
                  case 115: token = @"home"; break;
                  case 119: token = @"end"; break;
                  case 123: token = shift ? (ctrl ? @"C-S-left" : @"shift-left") : @"left"; break;
                  case 124: token = shift ? (ctrl ? @"C-S-right" : @"shift-right") : @"right"; break;
                  case 125: token = option ? @"M-down" : shift ? @"shift-down" : @"down"; break;
                  case 126: token = option ? @"M-up" : shift ? @"shift-up" : @"up"; break;
                  default:
                    if (ctrl)
                      token = [key isEqualToString:@"n"] ? @"down"
                        : [key isEqualToString:@"p"] ? @"up"
                        : [key isEqualToString:@"a"] ? @"home"
                        : [key isEqualToString:@"e"] ? @"end"
                        : [key isEqualToString:@"k"] ? @"kill-line"
                        : (event.keyCode == 27 || event.keyCode == 44) ? @"undo" : @"unknown";
                    else
                      token = shift ? event.charactersIgnoringModifiers.uppercaseString
                                    : event.charactersIgnoringModifiers;
                  }
                return publish_key (token, result, 55);
              }
            if (ctrl && !command && !host.pendingKey
                && ([key isEqualToString:@"/"] || [key isEqualToString:@"_"]))
              return option ? 5 : 4;
            if (option && !ctrl && !command && !host.pendingKey
                && event.keyCode >= 123 && event.keyCode <= 126)
              return publish_key (modified_key (event, ctrl, option, shift), result, 45);
            if (host.pendingKey || (ctrl && !command && !option
                                    && [@[@";", @"x", @"c", @".", @"h"] containsObject:key]))
              {
                NSString *token = ctrl || option ? modified_key (event, ctrl, option, shift)
                  : event.keyCode == 49 ? @"SPC" : event.keyCode == 36 ? @"RET"
                  : event.keyCode == 48 ? @"TAB" : event.keyCode == 51 ? @"DEL"
                  : (event.keyCode >= 123 && event.keyCode <= 126)
                    ? modified_key (event, NO, NO, shift)
                  : shift ? event.charactersIgnoringModifiers.uppercaseString : event.charactersIgnoringModifiers;
                return publish_key (token, result, 45);
              }
          }
        // The target window can receive a key event before AppKit's
        // global responder chain has caught up with its first responder.
        if (editorCommand && [key isEqualToString:@"a"]
            && !(event.modifierFlags & NSEventModifierFlagShift))
          [v selectAll:nil];
        else if (editorCommand && (event.modifierFlags & NSEventModifierFlagShift)
                 && ([key isEqualToString:@"p"] || [key isEqualToString:@"s"]))
          host.action = [key isEqualToString:@"p"] ? 37 : 35;
        else if (editorCommand && ([key isEqualToString:@"z"]
                || ([key isEqualToString:@"r"] && (event.modifierFlags & NSEventModifierFlagShift))))
          host.action = [key isEqualToString:@"r"] ? 13
            : (event.modifierFlags & NSEventModifierFlagShift ? 5 : 4);
        else if (event)
          {
            // Let the input source consume Escape. Apple Chinese can
            // delete a selection along with the marked run. Scheme can
            // distinguish that deletion from a real commit.
            BOOL escape = documentKey && event.keyCode == 53 && !mods
              && host.window.firstResponder == v && host.composed && host.inputAnchor && v.hasMarkedText;
            NSUInteger start = escape ? v.markedRange.location : NSNotFound;
            if (documentKey && host.window.firstResponder == v
                && v.hasMarkedText && !(mods & NSEventModifierFlagCommand) && event.keyCode != 53)
              [v revealComposition];
            [NSApp sendEvent:event];
            escapedPreedit = escape && !v.hasMarkedText && v == host.view
              && NSEqualRanges (v.selectedRange, NSMakeRange (start, 0));
          }
        [NSApp updateWindows];
        if (!event && !v.hasMarkedText && !quitPending && !host.action && host.prefix == NSNotFound
            && (!host.scrolled || host.terminal))
          return 12;
      }
}

void cf_gui_ack (void) { @autoreleasepool { [host acknowledge]; } }

// Main-thread renderer control. New splits inherit the same preference.
int
cf_gui_metal (int mode)
{
  @autoreleasepool
    {
      if (mode >= 0 && mode <= 2)
        {
          CFMetalTextView.rendererMode = mode;
          for (CFEditingWindow *frame in frames.allValues)
            {
              [frame.status applyRendererMode];
              [(CFMetalTextView *)frame.sidebar.documentView applyRendererMode];
              for (NSScrollView *scroll in frame.panes.allValues)
                {
                  [(CFMetalTextView *)scroll.documentView applyRendererMode];
                  if ([scroll.verticalRulerView isKindOfClass:CFLineRuler.class])
                    ((CFLineRuler *)scroll.verticalRulerView).metalFailed = NO;
                  scroll.verticalRulerView.needsDisplay = YES;
                }
            }
        }
      return CFMetalTextView.rendererMode;
    }
}

// Diagnose font fallback without reading the screen or modifying text.
// Shape the complete cluster so emoji joiners and accents stay together.
const char *
cf_gui_font_at (NSUInteger point)
{
  @autoreleasepool
    {
      NSTextView *v = host.view;
      if (point >= v.string.length) return "";
      NSRange range = [v.string rangeOfComposedCharacterSequenceAtIndex:point];
      if (range.length > 256) return "   Long combining sequence";
      NSAttributedString *cluster = [v.textStorage attributedSubstringFromRange:range];
      CTLineRef line = CTLineCreateWithAttributedString ((__bridge CFAttributedStringRef)cluster);
      if (!line) return "";
      NSMutableOrderedSet *fonts = [NSMutableOrderedSet orderedSet];
      for (id value in (__bridge NSArray *)CTLineGetGlyphRuns (line))
        {
          NSDictionary *attrs = (__bridge NSDictionary *)CTRunGetAttributes ((__bridge CTRunRef)value);
          NSFont *font = attrs[NSFontAttributeName];
          if (font.fontName.length)
            [fonts addObject:[NSString stringWithFormat:@"%@  %g pt  %@", font.fontName,
                              (double)font.pointSize, [font isFixedPitch] ? @"fixed pitch" : @"variable pitch"]];
        }
      CFRelease (line);
      if (!fonts.count) return "";
      static NSString *answer;
      answer = [@"   " stringByAppendingString:[fonts.array componentsJoinedByString:@" + "]];
      return answer.UTF8String;
    }
}

const char *
cf_gui_metal_status (void)
{
  @autoreleasepool
    {
      int mode = CFMetalTextView.rendererMode;
      if (!mode) return "AppKit / TextKit";
      NSDictionary *m = [(CFMetalTextView *)host.view metalMetrics];
      if (!m) return "Metal requested, AppKit active (pending redraw or fallback)";
      if ([m[@"failed"] boolValue]) return "Metal unavailable. AppKit fallback active";
      static char status[384];
      NSString *time = [m[@"presented"] unsignedIntegerValue]
        ? [NSString stringWithFormat:@"%@ presented, P95 %.2f ms from offer", m[@"presented"],
            [m[@"offerToDisplayP95ms"] doubleValue]]
        : @"display timing unavailable";
      NSString *gpu = [m[@"gpuSamples"] unsignedIntegerValue]
        ? [NSString stringWithFormat:@"GPU %.2f ms", [m[@"gpuP95ms"] doubleValue]]
        : @"GPU timing unavailable";
      NSString *message = [m[@"direct"] boolValue] ? [NSString stringWithFormat:
        @"Metal direct  %@ frames, %@ outline glyphs, %@ bitmap glyphs, %@ hinted masks, %@ readbacks, prepare %.2f ms, %@, %@",
        m[@"completed"], m[@"outlineGlyphs"], m[@"bitmapGlyphs"], m[@"hintedMasks"], m[@"readbacks"],
        [m[@"prepareP95ms"] doubleValue], gpu, time] : [NSString stringWithFormat:
        @"Metal%@  %@ completed, P95 prepare %.2f ms, %@, %@, %@ atlas glyphs, %@ checked, %@ repair errors",
        mode == 2 ? @" (verify)" : @"", m[@"completed"], [m[@"prepareP95ms"] doubleValue],
        gpu, time, m[@"atlasGlyphs"], m[@"checked"], m[@"errors"]];
      if ([m[@"lastResortGlyphs"] integerValue])
        message = [NSString stringWithFormat:@"Missing font coverage   C-x = inspects point   %@", message];
      snprintf (status, sizeof status, "%s", message.UTF8String);
      return status;
    }
}

int
cf_gui_payload (unsigned char *out, size_t len)
{
  if (host.payload.length != len)
    return 0;
  if (len)
    memcpy (out, host.payload.bytes, len);
  return 1;
}
