/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsmetal.h"
#include <algorithm>

/* ARC owns the native font table alongside the sealed geometry.  Only
   the recorder is mutable.  No editor callbacks enter this bridge.  */
@implementation EmacsMetalScene
{
  std::unique_ptr<const emacs::glyph_scene> _frame;
  NSArray *_fonts;
}

- (instancetype)initWithRecorder:(emacs::glyph_recorder &)recorder fonts:(NSArray *)fonts
{
  if ((self = [super init]))
    {
      _frame = recorder.freeze ();
      _fonts = [fonts copy];
    }
  return self;
}

- (NSUInteger)count { return _frame ? _frame->commands ().size () : 0; }
- (const struct emacs_glyph_command *)commands { return _frame ? _frame->commands ().data () : nullptr; }
- (const struct emacs_scene_glyph *)glyphs { return _frame ? _frame->glyphs ().data () : nullptr; }
- (NSUInteger)fillCount { return _frame ? _frame->fills ().size () : 0; }
- (const struct emacs_scene_fill *)fills { return _frame ? _frame->fills ().data () : nullptr; }
- (CTFontRef)fontAtIndex:(NSUInteger)index { return (__bridge CTFontRef)_fonts[index]; }
@end

@implementation EmacsMetalRecorder
{
  emacs::glyph_recorder _recorder;
  NSMutableArray *_fonts;
  // Retain both immutable keys so a recycled address cannot hit.
  // Only the converted bytes enter the render queue.
  id _lastColor, _lastSpace;
  uint32_t _lastBGRA;
}

- (instancetype)init
{
  if ((self = [super init]))
    _fonts = [NSMutableArray array];
  return self;
}

- (NSUInteger)count { return _recorder.size (); }

- (void)removeAllObjects
{
  _recorder.clear ();
  [_fonts removeAllObjects];
}

- (BOOL)append:(const struct emacs_scene_glyph *)glyphs count:(NSUInteger)count
          font:(CTFontRef)font scale:(CGFloat)scale ink:(uint64_t)ink
      backdrop:(struct emacs_pixel_rect)backdrop
{
  if (!font || !glyphs || !count || count > 256 || _recorder.size () >= EMACS_MAX_REGIONS)
    return NO;
  id resource = (__bridge id)font;
  bool reuse = _fonts.lastObject == resource;
  uint32_t index = (uint32_t)_fonts.count - reuse;
  if (!_recorder.append (index, scale, ink, {glyphs, count}, backdrop))
    return NO;
  if (!reuse)
    [_fonts addObject:resource];
  return YES;
}

- (void)fill:(CGRect)rect color:(CGColorRef)color kind:(enum emacs_fill_kind)kind
       scale:(CGFloat)scale context:(CGContextRef)ctx
{
  if (!ctx || !color || _recorder.fill_count () >= EMACS_MAX_REGIONS
      || CGColorGetAlpha (color) != 1 || CGColorGetPattern (color))
    return;
  // Derive the period before clipping.  The atlas checks the visible
  // rows for holes in nonrectangular clips and later overdraw.
  uint32_t period = 0;
  if (kind == EMACS_FILL_WAVE || kind == EMACS_FILL_DOTS || kind == EMACS_FILL_DASHES)
    {
      CGFloat thickness = rect.size.height * scale;
      if (!(thickness > 0 && thickness <= UINT16_MAX) || floor (thickness) != thickness)
        return;
      if (kind == EMACS_FILL_WAVE)
        {
          if (thickness != 3 && thickness != 6)
            return;
          period = uint32_t (thickness) / 3 * 4;
        }
      else
        period = uint32_t (thickness) * (kind == EMACS_FILL_DOTS ? 2 : 6);
    }
  if (kind != EMACS_FILL_BACKGROUND)
    {
      CGRect visible = CGRectIntersection (rect, CGContextGetClipBoundingBox (ctx));
      if (CGRectIsEmpty (visible))
        return;
      rect = visible;
    }
  CGFloat x = rect.origin.x * scale, y = rect.origin.y * scale;
  CGFloat w = rect.size.width * scale, h = rect.size.height * scale;
  if (!(x >= 0 && y >= 0 && w > 0 && h > 0 && w * h <= 65536
        && x + w <= CGBitmapContextGetWidth (ctx)
        && y + h <= CGBitmapContextGetHeight (ctx))
      || floor (x) != x || floor (y) != y || floor (w) != w || floor (h) != h)
    return;
  CGColorSpaceRef space = CGBitmapContextGetColorSpace (ctx);
  emacs_pixel_rect bounds {uint32_t (x), uint32_t (y), uint32_t (w), uint32_t (h)};
  if (_lastColor == (__bridge id)color && _lastSpace == (__bridge id)space)
    {
      _recorder.fill ({bounds, _lastBGRA, kind, period});
      return;
    }
  CGColorRef target = CGColorCreateCopyByMatchingToColorSpace (
    space, kCGRenderingIntentDefault, color, nullptr);
  if (!target)
    return;
  if (CGColorGetNumberOfComponents (target) == 4)
    {
      const CGFloat *rgb = CGColorGetComponents (target);
      if (!std::isfinite (rgb[0]) || !std::isfinite (rgb[1])
          || !std::isfinite (rgb[2]))
        {
          CGColorRelease (target);
          return;
        }
      auto channel = [] (CGFloat c) -> uint32_t {
        return std::lround (std::clamp (c, 0.0, 1.0) * 255);
      };
      uint32_t bgra = 0xff000000u | (channel (rgb[0]) << 16)
        | (channel (rgb[1]) << 8) | channel (rgb[2]);
      _lastColor = (__bridge id)color;
      _lastSpace = (__bridge id)space;
      _lastBGRA = bgra;
      _recorder.fill ({bounds, bgra, kind, period});
    }
  CGColorRelease (target);
}

- (EmacsMetalScene *)freeze
{
  if (!_recorder.size () && !_recorder.fill_count ())
    return nil;
  EmacsMetalScene *scene = [[EmacsMetalScene alloc] initWithRecorder:_recorder fonts:_fonts];
  [_fonts removeAllObjects];
  return scene;
}
@end
