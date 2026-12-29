// SPDX-License-Identifier: GPL-3.0-or-later
// The native terminal owns the grid for the lifetime of the visible view.
#import <Cocoa/Cocoa.h>
#import "chez-canvas.h"
#import "chez-metal.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#include "vt.h"

@protocol CFTerminalTarget
@property (weak) NSTextView *terminalInput;
@end

@interface CFGridView : NSView <CFTerminalTarget>
@property (nonatomic) struct emacs_vt *grid;
@property (weak) NSTextView *terminalInput;
@property CGFloat wheelRemainder;
@property (nonatomic) NSFont *font;
@property NSColor *textColor, *backgroundColor, *cursorColor, *selectionColor;
@property NSInteger cursorStyle;
@property (copy) NSArray<NSColor *> *ansiColors;
@property (readonly) NSString *selectedText;
- (void)applyTheme:(CFMetalTextView *)view accents:(NSArray<NSColor *> *)accents;
- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board;
- (void)copy:(id)sender;
- (void)selectAll:(id)sender;
@property (readonly) NSDictionary *metalMetrics;
@property (readonly) NSData *metalReadback;
+ (unsigned)packedSize:(NSSize)size font:(NSFont *)font;
- (void)clearSelection;
- (NSString *)inputForKey:(NSEvent *)event;
- (NSRect)cursorRect;
+ (NSString *)vtInputForKey:(NSEvent *)event application:(BOOL)application paste:(BOOL)paste;
@end

// Fixed cell origins keep wide fallback glyphs and combining characters
// from changing the cursor position or the placement of later columns.
static const CGFloat gridInset = 8;
static NSSize
grid_cell_size (NSFont *font)
{
  UniChar zero = '0';
  CGGlyph glyph;
  CTFontRef face = (__bridge CTFontRef)font;
  CGFloat advance = CTFontGetGlyphsForCharacters (face, &zero, &glyph, 1)
    ? CTFontGetAdvancesForGlyphs (face, kCTFontOrientationHorizontal, &glyph, NULL, 1)
    : font.pointSize * .6;
  // Keep the font's fractional advance. Rounding every column up adds
  // almost a whole point of tracking at common editor font sizes.
  return NSMakeSize (advance > 0 ? advance : font.pointSize * .6,
                     ceil (font.ascender - font.descender + MAX (font.leading, 0)));
}

@implementation CFGridView
{
  NSFont *boldFont;
  NSSize cell;
  CGGlyph ascii[2][95];
  NSCache *clusters[2];
  CFMetalCanvas *canvas;
  BOOL failed;
  NSRange selection, anchor;
  struct emacs_vt_info previous;
}

+ (unsigned)packedSize:(NSSize)size font:(NSFont *)font
{
  NSSize step = grid_cell_size (font);
  int w = MAX (2, MIN (512, (int)((size.width - 2 * gridInset) / step.width)));
  int h = MAX (1, MIN (256, (int)((size.height - 2 * gridInset) / step.height)));
  return (h << 16) | w;
}

- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame]))
    {
      self.wantsLayer = YES;
      _textColor = _cursorColor = NSColor.textColor;
      _backgroundColor = NSColor.textBackgroundColor;
      _selectionColor = NSColor.selectedTextBackgroundColor;
      self.font = [NSFont monospacedSystemFontOfSize:14 weight:NSFontWeightRegular];
    }
  return self;
}

- (void)setFont:(NSFont *)font
{
  if (!font || [_font isEqual:font]) return;
  _font = font;
  boldFont = [NSFontManager.sharedFontManager convertFont:font toHaveTrait:NSBoldFontMask] ?: font;
  cell = grid_cell_size (font);
  UniChar chars[95];
  for (unsigned i = 0; i < 95; ++i) chars[i] = 32+i;
  for (unsigned i = 0; i < 2; ++i)
    {
      CTFontGetGlyphsForCharacters ((__bridge CTFontRef)(i ? boldFont : font), chars, ascii[i], 95);
      clusters[i] = [NSCache new];
      clusters[i].countLimit = 1024;
    }
  self.needsDisplay = YES;
}

- (NSDictionary *)metalMetrics { return canvas.metrics; }
- (NSData *)metalReadback { return canvas.readback; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (NSTextInputContext *)inputContext { return self.terminalInput.inputContext ?: super.inputContext; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityTextAreaRole; }
- (NSString *)accessibilityLabel { return @"Project terminal"; }

- (void)scrollWheel:(NSEvent *)event
{
  if (!_grid || emacs_vt_state (_grid).alternate) return;
  if (event.phase == NSEventPhaseBegan) _wheelRemainder = 0;
  _wheelRemainder += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? cell.height : 1);
  int lines = (int) _wheelRemainder;
  if (lines)
    {
      _wheelRemainder -= lines;
      emacs_vt_scroll_view (_grid, lines);
      self.needsDisplay = YES;
    }
}

static NSString *
cell_string (const struct emacs_vt_cell *c)
{
  return [[NSString alloc] initWithBytes:c->text length:4 * c->count
                                encoding:NSUTF32LittleEndianStringEncoding];
}

- (NSString *)accessibilityValue
{
  if (!_grid) return @"";
  struct emacs_vt_info s = emacs_vt_state (_grid);
  NSMutableString *text = [NSMutableString string];
  for (int y = 0; y < s.rows; ++y)
    {
      const struct emacs_vt_cell *row = emacs_vt_row (_grid, y - s.offset, false);
      for (int x = 0; x < s.cols; ++x)
        if (row[x].width)
          [text appendString:row[x].count ? cell_string (row + x) : @" "];
      [text appendString:@"\n"];
    }
  return text;
}

- (void)applyTheme:(CFMetalTextView *)view accents:(NSArray<NSColor *> *)colors
{
  self.textColor = view.textColor ?: NSColor.textColor;
  self.backgroundColor = view.backgroundColor ?: NSColor.textBackgroundColor;
  self.cursorColor = view.insertionPointColor ?: _textColor;
  self.cursorStyle = view.cursorStyle;
  self.selectionColor = view.selectedTextAttributes[NSBackgroundColorAttributeName]
    ?: NSColor.selectedTextBackgroundColor;
  // The editor's extended palette supplies red, green, yellow, blue,
  // magenta and cyan in both light and dark appearances.
  NSArray *normal = colors.count >= 9
    ? @[NSColor.blackColor, colors[8], colors[6], colors[4],
        colors[1], colors[5], colors[2], NSColor.lightGrayColor]
    : @[NSColor.blackColor, NSColor.systemRedColor, NSColor.systemGreenColor,
        NSColor.systemYellowColor, NSColor.systemBlueColor, NSColor.systemPurpleColor,
        NSColor.systemTealColor, NSColor.lightGrayColor];
  NSMutableArray *ansi = [normal mutableCopy];
  [ansi addObject:NSColor.grayColor];
  for (NSUInteger i = 1; i <= 6; ++i)
    [ansi addObject:[normal[i] blendedColorWithFraction:0.24 ofColor:_textColor] ?: normal[i]];
  [ansi addObject:NSColor.whiteColor];
  self.ansiColors = ansi;
  self.needsDisplay = YES;
}

- (void)setGrid:(struct emacs_vt *)grid
{
  struct emacs_vt_info next = grid ? emacs_vt_state (grid) : (struct emacs_vt_info){0};
  if (_grid != grid || previous.cols != next.cols || previous.rows != next.rows
      || previous.alternate != next.alternate || previous.history > next.history)
    selection = anchor = NSMakeRange (0, 0);
  else if (next.discarded != previous.discarded)
    {
      NSUInteger lost = (next.discarded - previous.discarded) * next.cols;
      if (selection.location >= lost) selection.location -= lost;
      else selection = NSMakeRange (0, 0);
      if (anchor.location >= lost) anchor.location -= lost;
      else anchor = NSMakeRange (0, 0);
    }
  previous = next;
  _grid = grid;
}

// Selection coordinates start at the oldest history row. Scrolling the
// viewport does not retarget the selection to different text.
- (NSRange)cellForEvent:(NSEvent *)event
{
  struct emacs_vt_info s = emacs_vt_state (_grid);
  NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
  int x = MIN (s.cols - 1, MAX (0, (int)floor ((p.x - gridInset) / cell.width)));
  int y = MIN (s.rows - 1, MAX (0, (int)floor ((p.y - gridInset) / cell.height))) - s.offset;
  const struct emacs_vt_cell *row = emacs_vt_row (_grid, y, false);
  if (x && !row[x].width) --x;
  return NSMakeRange ((s.history + y) * s.cols + x, MAX (1, row[x].width));
}

- (void)mouseDown:(NSEvent *)event
{
  if (!_grid) return;
  [self.window makeFirstResponder:self];
  anchor = [self cellForEvent:event];
  selection = NSMakeRange (0, 0);
  if (event.clickCount >= 2)
    {
      struct emacs_vt_info s = emacs_vt_state (_grid);
      int y = (int)(anchor.location / s.cols);
      const struct emacs_vt_cell *row = emacs_vt_row (_grid, y - s.history, false);
      int a = anchor.location % s.cols, b = a + (int)anchor.length;
      if (event.clickCount >= 3) { a = 0; b = s.cols; }
      else
        {
          while (a && (!row[a-1].width || (row[a-1].count && row[a-1].text[0] != ' '))) --a;
          while (b < s.cols && (!row[b].width || (row[b].count && row[b].text[0] != ' '))) ++b;
        }
      selection = anchor = NSMakeRange (y * s.cols + a, b - a);
    }
  self.needsDisplay = YES;
}

- (void)mouseDragged:(NSEvent *)event
{
  if (!_grid || !anchor.length) return;
  selection = NSUnionRange (anchor, [self cellForEvent:event]);
  self.needsDisplay = YES;
}

- (void)selectAll:(id)sender
{
  if (!_grid) return;
  struct emacs_vt_info s = emacs_vt_state (_grid);
  int rows = s.rows;
  while (rows)
    {
      const struct emacs_vt_cell *row = emacs_vt_row (_grid, rows - 1, false);
      int x = 0;
      while (x < s.cols && !row[x].count) ++x;
      if (x < s.cols) break;
      --rows;
    }
  selection = NSMakeRange (0, (s.history + rows) * s.cols);
  self.needsDisplay = YES;
}

- (NSString *)selectedText
{
  if (!_grid || !selection.length) return @"";
  int a = (int)selection.location, b = (int)NSMaxRange (selection);
  size_t n = emacs_vt_copy (_grid, a, b, NULL, 0);
  if (!n) return @"";
  NSMutableData *text = [NSMutableData dataWithLength:n * sizeof (uint32_t)];
  emacs_vt_copy (_grid, a, b, text.mutableBytes, n);
  return [[NSString alloc] initWithData:text encoding:NSUTF32LittleEndianStringEncoding] ?: @"";
}

- (NSString *)accessibilitySelectedText { return self.selectedText; }

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board
{
  NSString *text = self.selectedText;
  if (!text.length) return NO;
  [board clearContents];
  return [board setString:text forType:NSPasteboardTypeString];
}

- (void)copy:(id)sender
{
  [self writeSelectionToPasteboard:NSPasteboard.generalPasteboard];
}

// Contiguous runs share an encoder call. Positions stay tied to the VT
// column even when Core Text uses more than one glyph for a cluster.
struct grid_run
{
  NSFont *font;
  NSColor *ink;
  unsigned count;
  CGGlyph glyphs[64];
  CGPoint points[64];
};

static void
grid_flush (CFTextFrame *frame, struct grid_run *run)
{
  if (!run->count) return;
  [frame glyphs:run->glyphs positions:run->points count:run->count
           font:run->font ink:run->ink bold:NO italic:NO];
  run->count = 0;
}

static void
grid_append (CFTextFrame *frame, struct grid_run *run,
             NSFont *font, NSColor *ink, CGGlyph glyph, CGPoint point)
{
  if (run->count == 64 || run->font != font || run->ink != ink)
    {
      grid_flush (frame, run);
      run->font = font;
      run->ink = ink;
    }
  run->glyphs[run->count] = glyph;
  run->points[run->count++] = point;
}

// A cell can hold a base, combining marks, variation selectors and ZWJ
// sequences. Shape that complete string before resolving fallback fonts.
- (void)cluster:(const struct emacs_vt_cell *)c at:(CGPoint)point width:(CGFloat)width
           bold:(BOOL)bold ink:(NSColor *)ink frame:(CFTextFrame *)frame run:(struct grid_run *)run
{
  NSString *key = cell_string (c);
  NSFont *face = bold ? boldFont : _font;
  id entry = [clusters[bold] objectForKey:key];
  if (!entry)
    {
      NSAttributedString *text = [[NSAttributedString alloc] initWithString:key
        attributes:@{NSFontAttributeName:face}];
      entry = CFBridgingRelease (CTLineCreateWithAttributedString ((__bridge CFAttributedStringRef)text));
      [clusters[bold] setObject:entry forKey:key];
    }
  CTLineRef line = (__bridge CTLineRef)entry;
  CGFloat advance = CTLineGetTypographicBounds (line, NULL, NULL, NULL);
  CGFloat ratio = advance > width ? width / advance : 1;
  point.x += MAX (0, (width - advance) * .5);
  for (id object in (__bridge NSArray *)CTLineGetGlyphRuns (line))
    {
      CTRunRef part = (__bridge CTRunRef)object;
      NSDictionary *attrs = (__bridge NSDictionary *)CTRunGetAttributes (part);
      NSFont *font = attrs[NSFontAttributeName] ?: face;
      if (ratio < 1)
        font = [NSFontManager.sharedFontManager convertFont:font toSize:font.pointSize * ratio] ?: font;
      CFIndex count = CTRunGetGlyphCount (part);
      for (CFIndex i = 0; i < count; i += 32)
        {
          CGGlyph ids[32];
          CGPoint offsets[32];
          CFRange r = CFRangeMake (i, MIN (count - i, 32));
          CTRunGetGlyphs (part, r, ids);
          CTRunGetPositions (part, r, offsets);
          for (CFIndex j = 0; j < r.length; ++j)
            grid_append (frame, run, font, ink, ids[j],
              CGPointMake (point.x + offsets[j].x * ratio, point.y - offsets[j].y * ratio));
        }
    }
}

- (void)paint:(NSRect)dirty frame:(CFTextFrame *)frame
{
  NSColor *base = self.backgroundColor;
  if (!frame) { [base setFill]; NSRectFill (dirty); }
  if (!_grid) return;
  struct grid_run batch = {};
  CGFloat baseline = round ((cell.height + _font.ascender + _font.descender) * .5);
  struct emacs_vt_info s = emacs_vt_state (_grid);
  for (int y = 0; y < s.rows; ++y)
    {
      const struct emacs_vt_cell *row = emacs_vt_row (_grid, y - s.offset, false);
      for (int x = 0; x < s.cols; ++x)
        {
          const struct emacs_vt_cell *c = row + x;
          unsigned a = c->style;
          BOOL selected = NSLocationInRange ((s.history + y - s.offset) * s.cols + x, selection);
          if (!c->width || (!selected && !a && !c->count)) continue;
          NSRect rect = NSMakeRect (gridInset + x * cell.width, gridInset + y * cell.height,
                                    cell.width * MAX (1, c->width), cell.height);
          if (!NSIntersectsRect (rect, dirty)) continue;
          unsigned f = a & 255, b = (a >> 8) & 255;
          NSColor *fg = f && f <= _ansiColors.count ? _ansiColors[f - 1] : _textColor;
          NSColor *bg = b && b <= _ansiColors.count ? _ansiColors[b - 1] : base;
          if ((a & 262144) != 0)
            { NSColor *old = fg; fg = bg; bg = old; }
          if (selected)
            { fg = _textColor; bg = _selectionColor; }
          if (bg != base)
            {
              if (frame) [frame fill:rect color:bg above:NO];
              else { [bg setFill]; NSRectFill (rect); }
            }
          if (!c->count) continue;
          BOOL bold = (a & 65536) != 0;
          NSFont *font = bold ? boldFont : _font;
          if (!frame)
            {
              [cell_string (c) drawAtPoint:rect.origin withAttributes:@{
                NSFontAttributeName:font, NSForegroundColorAttributeName:fg,
                NSUnderlineStyleAttributeName:a & 131072 ? @1 : @0}];
              continue;
            }
          CGPoint point = CGPointMake (rect.origin.x, rect.origin.y + baseline);
          unsigned scalar = c->text[0];
          if (c->count == 1 && scalar >= 32 && scalar <= 126 && ascii[bold][scalar - 32])
            {
              if (scalar != ' ')
                grid_append (frame, &batch, font, fg, ascii[bold][scalar - 32], point);
            }
          else
            [self cluster:c at:point width:rect.size.width bold:bold ink:fg frame:frame run:&batch];
          if (a & 131072)
            [frame fill:NSMakeRect (point.x, MIN (point.y + 1, NSMaxY (rect) - 1),
                                    rect.size.width, 1) color:fg above:YES];
        }
    }
  grid_flush (frame, &batch);
  if (s.visible && !selection.length)
    cf_draw_cursor (frame, self.cursorRect, _cursorColor, _cursorStyle, self.window.backingScaleFactor);
}

- (NSRect)cursorRect
{
  if (!_grid) return NSZeroRect;
  struct emacs_vt_info s = emacs_vt_state (_grid);
  const struct emacs_vt_cell *row = emacs_vt_row (_grid, s.y, false);
  int x = s.x && !row[s.x].width ? s.x - 1 : s.x;
  return NSMakeRect (gridInset + x * cell.width, gridInset + s.y * cell.height,
                     cell.width * MAX (1, row[x].width), cell.height);
}

- (void)viewWillMoveToWindow:(NSWindow *)window
{
  if (window != self.window)
    {
      [canvas detach];
      canvas = nil;
      failed = NO;
    }
  [super viewWillMoveToWindow:window];
}

- (void)viewDidEndLiveResize
{
  [super viewDidEndLiveResize];
  self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty
{
  if (!NSGraphicsContext.currentContext.isDrawingToScreen)
    {
      [self paint:dirty frame:nil];
      return;
    }
  CFTimeInterval start = CACurrentMediaTime ();
  CGFloat scale = self.window.backingScaleFactor;
  // A titled window may report visibility above the content bounds.
  NSRect clip = NSIntersectionRect (self.bounds, self.visibleRect);
  NSRect visible = [self convertRectFromBacking:NSIntegralRect ([self convertRectToBacking:clip])];
  BOOL enabled = CFMetalTextView.rendererMode == 1 && self.layer
    && scale > 0 && !NSIsEmptyRect (visible);
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  if (canvas.failed) failed = YES;
  if (!enabled) failed = NO;
  if (canvas && (failed || !enabled || ![canvas matches:self visible:visible scale:scale]))
    {
      [canvas detach];
      canvas = nil;
      self.needsDisplay = YES;
    }
  if (enabled && !failed)
    {
      if (!canvas)
        canvas = [[CFMetalCanvas alloc] initWithView:self visible:visible scale:scale];
      if (canvas)
        {
          CFTextFrame *packet = [[CFTextFrame alloc] initWithView:self visible:visible scale:scale];
          [self paint:visible frame:packet];
          [canvas submit:packet visible:visible start:start];
        }
      else failed = YES;
    }
  [CATransaction commit];
  if (!canvas) [self paint:dirty frame:nil];
}

+ (NSString *)vtInputForKey:(NSEvent *)event application:(BOOL)application paste:(BOOL)paste
{
  if (event.modifierFlags & NSEventModifierFlagCommand)
    {
      if (![event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"v"]) return nil;
      NSString *pasteText = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
      if (!pasteText) return nil;
      return paste ? [NSString stringWithFormat:@"\033[200~%@\033[201~", pasteText] : pasteText;
    }
  switch (event.keyCode)
    {
    case 123: return application ? @"\033OD" : @"\033[D";
    case 124: return application ? @"\033OC" : @"\033[C";
    case 125: return application ? @"\033OB" : @"\033[B";
    case 126: return application ? @"\033OA" : @"\033[A";
    case 115: return @"\033[H";
    case 119: return @"\033[F";
    case 117: return @"\033[3~";
    case 116: return @"\033[5~";
    case 121: return @"\033[6~";
    case 51: return @"\177";
    case 48: return (event.modifierFlags & NSEventModifierFlagShift) ? @"\033[Z" : @"\t";
    default: return event.characters;
    }
}
- (void)clearSelection
{
  if (selection.length)
    {
      selection = anchor = NSMakeRange (0, 0);
      self.needsDisplay = YES;
    }
}
- (NSString *)inputForKey:(NSEvent *)event
{
  struct emacs_vt_info s = emacs_vt_state (_grid);
  [self clearSelection];
  return [CFGridView vtInputForKey:event application:s.application paste:s.paste];
}
@end

// Keep terminal preedit out of both the read-only scrollback and the PTY.
// The terminal keeps first responder for selection and VT keys. Its
// input context must be active before the first printable key arrives.
@interface CFTerminalInput : NSTextView
- (void)positionAtCursor;
- (void)beginIn:(NSView<CFTerminalTarget> *)target font:(NSFont *)font;
- (BOOL)handlePrintableKey:(NSEvent *)event;
- (NSData *)takeCommit;
- (void)finish;
@end

@implementation CFTerminalInput
- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame]))
    {
      self.identifier = @"ChezTerminalInput";
      self.alphaValue = 0;
      self.richText = self.allowsUndo = NO;
      self.automaticQuoteSubstitutionEnabled = self.automaticDashSubstitutionEnabled = NO;
      self.automaticSpellingCorrectionEnabled = self.automaticTextReplacementEnabled = NO;
      self.continuousSpellCheckingEnabled = NO;
      self.horizontallyResizable = self.verticallyResizable = NO;
      self.textContainerInset = NSZeroSize;
      self.textContainer.lineFragmentPadding = 0;
      self.textContainer.widthTracksTextView = NO;
      self.textContainer.containerSize = NSMakeSize (CGFLOAT_MAX, CGFLOAT_MAX);
      self.wantsLayer = YES;
    }
  return self;
}

- (NSView *)hitTest:(NSPoint)p { return nil; }

// Keep glyph coordinates fixed while the bounds pan horizontally.
- (NSPoint)textContainerOrigin { return NSZeroPoint; }

// AppKit only blinks a caret in the first responder, which remains the
// terminal. Draw the composition caret at the input method's selection.
- (void)drawRect:(NSRect)dirty
{
  [super drawRect:dirty];
  if (!self.hasMarkedText || self.selectedRange.length || self.window.firstResponder != self.superview) return;
  NSRect r = [self firstRectForCharacterRange:self.selectedRange actualRange:NULL];
  r = [self convertRect:[self.window convertRectFromScreen:r] fromView:nil];
  cf_draw_cursor (nil, r, self.insertionPointColor, CFCursorBar, self.window.backingScaleFactor);
}

- (void)setSelectedRange:(NSRange)range affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)selecting
{
  [super setSelectedRange:range affinity:affinity stillSelecting:selecting];
  if (self.hasMarkedText) self.needsDisplay = YES;
}

- (void)positionAtCursor
{
  if (self.hasMarkedText && !self.alphaValue) self.alphaValue = 1;
  NSView *target = self.superview;
  NSRect visible = target.visibleRect;
  if (NSIsEmptyRect (visible)) return;
  NSRect caret;
  if ([target isKindOfClass:CFGridView.class])
    caret = ((CFGridView *)target).cursorRect;
  else
    {
      NSTextView *v = (NSTextView *)target;
      NSRect r = [v firstRectForCharacterRange:NSMakeRange (v.selectedRange.location, 0) actualRange:NULL];
      caret = [v convertRect:[v.window convertRectFromScreen:r] fromView:nil];
    }
  CGFloat line = ceil (self.font.ascender - self.font.descender + self.font.leading);
  CGFloat height = MIN (NSHeight (visible), MAX (NSHeight (caret), line));
  CGFloat preferred = ceil (self.textStorage.size.width) + self.font.pointSize;
  CGFloat width = MIN (NSWidth (visible), preferred);
  NSRect frame = NSMakeRect (MAX (NSMinX (visible), MIN (NSMinX (caret), NSMaxX (visible) - width)),
                             MAX (NSMinY (visible), MIN (NSMinY (caret), NSMaxY (visible) - height)),
                             width, height);
  BOOL moved = !NSEqualRects (frame, self.frame);
  if (moved) self.frame = frame;
  // The overlay is one line high. Pan only the preedit, keeping the
  // terminal's own cursor and scrollback still.
  CGFloat offset = 0;
  if (preferred > width && self.hasMarkedText)
    {
      // firstRectForCharacterRange: can be empty for an offscreen caret.
      NSLayoutManager *layout = self.layoutManager;
      [layout ensureLayoutForTextContainer:self.textContainer];
      NSUInteger point = self.selectedRange.location;
      CGFloat end = NSMaxX ([layout usedRectForTextContainer:self.textContainer]);
      CGFloat x = point < self.string.length
        ? [layout locationForGlyphAtIndex:[layout glyphIndexForCharacterAtIndex:point]].x
        : end;
      offset = MIN (NSMinX (self.bounds), ceil (end + 2 - width));
      if (x < offset) offset = floor (x);
      if (x + 2 > offset + width) offset = ceil (x + 2 - width);
      offset = MAX (0, offset);
    }
  if (NSMinX (self.bounds) != offset)
    {
      [self setBoundsOrigin:NSMakePoint (offset, 0)];
      moved = YES;
    }
  if (moved && self.hasMarkedText) [self.inputContext invalidateCharacterCoordinates];
}

- (void)setMarkedText:(id)text selectedRange:(NSRange)selection replacementRange:(NSRange)replacement
{
  [super setMarkedText:text selectedRange:selection replacementRange:replacement];
  // The IME may query the new anchor before the event loop resumes.
  if (self.hasMarkedText) [self positionAtCursor];
}

- (void)beginIn:(NSView<CFTerminalTarget> *)target font:(NSFont *)font
{
  self.font = font;
  if ([target isKindOfClass:CFGridView.class])
    {
      CFGridView *grid = (CFGridView *)target;
      self.backgroundColor = grid.backgroundColor;
      self.textColor = grid.textColor;
      self.insertionPointColor = grid.cursorColor;
    }
  else
    {
      NSTextView *view = (NSTextView *)target;
      self.backgroundColor = view.backgroundColor;
      self.textColor = view.textColor;
      self.insertionPointColor = view.insertionPointColor;
    }
  [target addSubview:self];
  [self positionAtCursor];
  target.terminalInput = self;
  [self.inputContext activate];
}

- (BOOL)handlePrintableKey:(NSEvent *)event
{
  if (!self.superview || (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl
                                                 | NSEventModifierFlagFunction))) return NO;
  if (event.characters.length)
    {
      unichar c = [event.characters characterAtIndex:0];
      if (c < 32 || c == 127 || (c >= 0xf700 && c <= 0xf8ff)) return NO;
    }
  else if (!(event.modifierFlags & NSEventModifierFlagOption)) return NO;
  [self positionAtCursor];
  if ([self.window isKindOfClass:CFMetalWindow.class])
    return [(CFMetalWindow *)self.window handleTerminalKey:event client:self];
  return [self.inputContext handleEvent:event];
}

- (NSData *)takeCommit
{
  if (self.hasMarkedText)
    {
      [self positionAtCursor];
      return nil;
    }
  if (self.alphaValue) self.alphaValue = 0;
  if (!self.string.length) return nil;
  NSData *text = [self.string dataUsingEncoding:NSUTF8StringEncoding];
  self.string = @"";
  return text;
}

- (void)finish
{
  if (!self.superview) return;
  if (self.hasMarkedText)
    {
      [self unmarkText];
      [self.inputContext discardMarkedText];
    }
  [self.inputContext deactivate];
  [(NSView<CFTerminalTarget> *)self.superview setTerminalInput:nil];
  self.alphaValue = 0;
  self.string = @"";
  [self removeFromSuperview];
}
@end
