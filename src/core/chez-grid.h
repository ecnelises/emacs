// SPDX-License-Identifier: GPL-3.0-or-later
// The native terminal owns the grid for the lifetime of the visible view.
#import <Cocoa/Cocoa.h>
#import "chez-canvas.h"
#import "chez-metal.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#include "vt.h"

@interface CFGridView : NSView
@property struct emacs_vt *grid;
@property CGFloat wheelRemainder;
@property (nonatomic) NSFont *font;
@property (readonly) NSColor *backgroundColor;
@property (readonly) NSDictionary *metalMetrics;
@property (readonly) NSData *metalReadback;
+ (unsigned)packedSize:(NSSize)size font:(NSFont *)font;
- (NSString *)inputForKey:(NSEvent *)event;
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
  return NSMakeSize (ceil (MAX (advance, font.pointSize * .5)),
                     ceil (font.ascender - font.descender + MAX (font.leading, 0) + 2));
}

@implementation CFGridView
{
  NSFont *boldFont;
  NSSize cell;
  CGGlyph ascii[2][95];
  NSCache *clusters[2];
  CFMetalCanvas *canvas;
  BOOL failed;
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
- (NSColor *)backgroundColor { return [NSColor colorWithWhite:0.10 alpha:1]; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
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

static NSColor *
ansi_color (unsigned color, NSColor *fallback)
{
  if (!color || color > 16) return fallback;
  static const unsigned colors[] = {
    0x24292e, 0xe06c75, 0x98c379, 0xe5c07b, 0x61afef, 0xc678dd, 0x56b6c2, 0xabb2bf,
    0x5c6370, 0xff858b, 0xb6e890, 0xffda90, 0x82c7ff, 0xe399fa, 0x79d8e3, 0xffffff
  };
  unsigned rgb = colors[color - 1];
  static NSColor *palette[16];
  if (!palette[color - 1])
    palette[color - 1] = [NSColor colorWithSRGBRed:(rgb >> 16) / 255.0
      green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
  return palette[color - 1];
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
          BOOL cursor = s.visible && s.x == x && s.y == y;
          if (!cursor && (!c->width || (!a && !c->count))) continue;
          NSRect rect = NSMakeRect (gridInset + x * cell.width, gridInset + y * cell.height,
                                    cell.width * MAX (1, c->width), cell.height);
          if (!NSIntersectsRect (rect, dirty)) continue;
          NSColor *fg = ansi_color (a & 255, NSColor.whiteColor);
          NSColor *bg = ansi_color ((a >> 8) & 255, base);
          if ((a & 262144) != 0)
            { NSColor *old = fg; fg = bg; bg = old; }
          if (cursor)
            { fg = base; bg = NSColor.whiteColor; }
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
  BOOL enabled = !self.inLiveResize && CFMetalTextView.rendererMode == 1 && self.layer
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

- (NSString *)inputForKey:(NSEvent *)event
{
  struct emacs_vt_info s = emacs_vt_state (_grid);
  if (event.modifierFlags & NSEventModifierFlagCommand)
    {
      NSString *paste = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
      if (!paste) return nil;
      return s.paste ? [NSString stringWithFormat:@"\033[200~%@\033[201~", paste] : paste;
    }
  switch (event.keyCode)
    {
    case 123: return s.application ? @"\033OD" : @"\033[D";
    case 124: return s.application ? @"\033OC" : @"\033[C";
    case 125: return s.application ? @"\033OB" : @"\033[B";
    case 126: return s.application ? @"\033OA" : @"\033[A";
    case 115: return @"\033[H";
    case 119: return @"\033[F";
    case 117: return @"\033[3~";
    case 116: return @"\033[5~";
    case 121: return @"\033[6~";
    case 51: return @"\177";
    default: return event.characters;
    }
}
@end
