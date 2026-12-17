/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsmetal.h"
#include <stdio.h>
#include "core/jank.h"

/* The standalone benchmark never submits a surface.  */
struct jank_frame jank_capture_frame (void) { return (struct jank_frame){0}; }

/* Time the main-thread handoff, excluding rasterization and presentation.
   A nil presenter records candidates without touching a bitmap.  */
int
main (void)
{
  @autoreleasepool
    {
      CTFontRef font = CTFontCreateWithName (CFSTR ("Menlo"), 13, NULL);
      CGGlyph glyphs[80];
      CGPoint positions[80];
      for (int i = 0; i < 80; ++i)
        {
          glyphs[i] = 42 + i;
          positions[i] = CGPointMake (i * 7.25, 0);
        }
      EmacsMetalRecorder *runs = [EmacsMetalRecorder new];
      CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
      CGContextRef ctx = CGBitmapContextCreate (NULL, 1200, 2560, 8, 0, space,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
      const CGFloat rgb[] = {0.1, 0.2, 0.3, 1};
      CGColorRef color = CGColorCreate (space, rgb);
      if (!ctx || !color)
        return 1;
      for (int trial = 0; trial < 18; ++trial)
        {
          int fills = trial % 3 == 1 ? 80 : 0;
          int backdrops = trial % 3 == 2 ? 80 : 0;
          double start = CACurrentMediaTime ();
          for (int frame = 0; frame < 2000; ++frame)
            @autoreleasepool
              {
                [runs removeAllObjects];
                for (int row = 0; row < 80; ++row)
                  emacs_metal_record (runs, nil, NULL, 1, font, 2,
                                      CGPointMake (0, row * 16), glyphs,
                                      positions, 80,
                                      backdrops ? CGRectMake (0, row * 16, 580, 16)
                                      : CGRectZero, NULL, NULL);
                for (int row = 0; row < fills; ++row)
                  [runs fill:CGRectMake (0, row * 16, 580, 1) color:color
                        kind:EMACS_FILL_DECORATION scale:2 context:ctx];
                EmacsMetalScene *scene = [runs freeze];
                if (scene.fillCount != fills || scene.count != 80
                    || scene.commands[79].backdrop.width != (backdrops ? 1160 : 0))
                  return 1;
              }
          printf ("%d fills %d backdrops %.3f us/frame\n", fills, backdrops,
                  (CACurrentMediaTime () - start) * 500);
        }
      CGColorRelease (color);
      CGContextRelease (ctx);
      CGColorSpaceRelease (space);
      CFRelease (font);
    }
  return 0;
}
