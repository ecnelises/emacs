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
#if __has_include("core/glyph-scene.h")
      EmacsMetalRecorder *runs = [EmacsMetalRecorder new];
#else
      NSMutableArray *runs = [NSMutableArray array];
#endif
      for (int trial = 0; trial < 6; ++trial)
        {
          double start = CACurrentMediaTime ();
          for (int frame = 0; frame < 2000; ++frame)
            @autoreleasepool
              {
                [runs removeAllObjects];
                for (int row = 0; row < 80; ++row)
                  emacs_metal_record (runs, nil, NULL, 1, font, 2,
                                      CGPointMake (0, row * 16), glyphs,
                                      positions, 80, NULL, NULL);
#if __has_include("core/glyph-scene.h")
                EmacsMetalScene *scene = [runs freeze];
#else
                NSArray *scene = [runs copy];
#endif
                if (scene.count != 80)
                  return 1;
              }
          printf ("%.3f us/frame\n", (CACurrentMediaTime () - start) * 500);
        }
      CFRelease (font);
    }
  return 0;
}
