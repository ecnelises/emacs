// SPDX-License-Identifier: GPL-3.0-or-later
// The native terminal owns the grid for the lifetime of the visible view.
#import <Cocoa/Cocoa.h>
#include "vt.h"

@interface CFGridView : NSView
@property struct emacs_vt *grid;
@property CGFloat wheelRemainder;
- (NSString *)inputForKey:(NSEvent *)event;
@end

// Fixed cell origins keep wide fallback glyphs and combining characters
// from changing the cursor position or the placement of later columns.
static const CGFloat gridX = 9, gridY = 19, inset = 8;

@implementation CFGridView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSString *)accessibilityRole { return NSAccessibilityTextAreaRole; }
- (NSString *)accessibilityLabel { return @"Project terminal"; }

- (void)scrollWheel:(NSEvent *)event
{
  if (!_grid || emacs_vt_state (_grid).alternate) return;
  if (event.phase == NSEventPhaseBegan) _wheelRemainder = 0;
  _wheelRemainder += event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? gridY : 1);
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
  return [NSColor colorWithSRGBRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0
                             blue:(rgb & 255) / 255.0 alpha:1];
}

- (void)drawRect:(NSRect)dirty
{
  NSColor *base = [NSColor colorWithWhite:0.10 alpha:1];
  [base setFill];
  NSRectFill (dirty);
  if (!_grid) return;
  NSFont *normal = [NSFont monospacedSystemFontOfSize:14 weight:NSFontWeightRegular];
  NSFont *bold = [NSFont monospacedSystemFontOfSize:14 weight:NSFontWeightBold];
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
          NSRect rect = NSMakeRect (inset + x * gridX, inset + y * gridY,
                                    gridX * MAX (1, c->width), gridY);
          if (!NSIntersectsRect (rect, dirty)) continue;
          NSColor *fg = ansi_color (a & 255, NSColor.whiteColor);
          NSColor *bg = ansi_color ((a >> 8) & 255, base);
          if ((a & 262144) != 0)
            { NSColor *old = fg; fg = bg; bg = old; }
          if (cursor)
            { fg = base; bg = NSColor.whiteColor; }
          if (bg != base)
            { [bg setFill]; NSRectFill (rect); }
          if (c->count)
            [cell_string (c) drawAtPoint:rect.origin withAttributes:@{
              NSFontAttributeName: a & 65536 ? bold : normal,
              NSForegroundColorAttributeName: fg,
              NSUnderlineStyleAttributeName: a & 131072 ? @1 : @0}];
        }
    }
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
