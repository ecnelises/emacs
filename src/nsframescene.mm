/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsmetal.h"
#include "core/regions.h"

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
- (CTFontRef)fontAtIndex:(NSUInteger)index { return (__bridge CTFontRef)_fonts[index]; }
@end

@implementation EmacsMetalRecorder
{
  emacs::glyph_recorder _recorder;
  NSMutableArray *_fonts;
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
{
  if (!font || !glyphs || !count || count > 256 || _recorder.size () >= EMACS_MAX_REGIONS)
    return NO;
  id resource = (__bridge id)font;
  bool reuse = _fonts.lastObject == resource;
  uint32_t index = (uint32_t)_fonts.count - reuse;
  if (!_recorder.append (index, scale, ink, {glyphs, count}))
    return NO;
  if (!reuse)
    [_fonts addObject:resource];
  return YES;
}

- (EmacsMetalScene *)freeze
{
  if (!_recorder.size ())
    return nil;
  EmacsMetalScene *scene = [[EmacsMetalScene alloc] initWithRecorder:_recorder fonts:_fonts];
  [_fonts removeAllObjects];
  return scene;
}
@end
