/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsmetal.h"
#include <stdio.h>
#include <string.h>
#include "core/jank.h"

/* The standalone benchmark never submits a surface.  */
struct jank_frame jank_capture_frame (void) { return (struct jank_frame){0}; }

/* Time the main-thread handoff, excluding rasterization and presentation.
   A nil presenter records candidates without touching a bitmap.  */
int
main (int argc, char **argv)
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
      /* An intervening invalid fill must not advance the run boundary.
         Reuse the same color across a target change, then change color.  */
      CGColorSpaceRef linear = CGColorSpaceCreateWithName (kCGColorSpaceLinearSRGB);
      CGContextRef other = CGBitmapContextCreate (NULL, 64, 64, 8, 0, linear,
                                                    (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
      if (!other)
        return 1;
      CGRect cell = CGRectMake (0, 0, 8, 12);
      [runs fill:cell color:color kind:EMACS_FILL_BACKGROUND scale:1 context:ctx];
      [runs fill:CGRectZero color:color kind:EMACS_FILL_CURSOR scale:1 context:ctx];
      emacs_metal_record (runs, nil, NULL, 1, font, 1, CGPointZero, glyphs,
                          positions, 1, CGRectZero, NULL, NULL);
      [runs fill:cell color:color kind:EMACS_FILL_DECORATION scale:1 context:other];
      [runs fill:cell color:color kind:EMACS_FILL_CURSOR scale:1 context:other];
      [runs fill:cell color:CGColorGetConstantColor (kCGColorWhite)
             kind:EMACS_FILL_CURSOR scale:1 context:other];
      EmacsMetalScene *sample = [runs freeze];
      if (sample.count != 1 || sample.fillCount != 4 || sample.commands[0].fills_before != 1
          || sample.fills[0].bgra == sample.fills[1].bgra
          || sample.fills[1].bgra != sample.fills[2].bgra
          || sample.fills[3].bgra != 0xffffffff)
        return 1;
      /* Clip in logical units before scaling.  A horizontal crop keeps
         the dash phase.  Vertical crops must preserve the period.  */
      CGContextScaleCTM (other, 2, 2);
      CGContextClipToRect (other, CGRectMake (2.5, 3, 15, 4));
      [runs fill:cell color:color kind:EMACS_FILL_CURSOR scale:2 context:other];
      [runs fill:CGRectMake (-4, 4, 24, 1) color:color
            kind:EMACS_FILL_DASHES scale:2 context:other];
      [runs fill:CGRectMake (4, 2, 12, 3) color:color
            kind:EMACS_FILL_WAVE scale:2 context:other];
      [runs fill:CGRectMake (1, 6, 10, 2) color:color
            kind:EMACS_FILL_DOTS scale:2 context:other];
      [runs fill:CGRectMake (0, 2, 12, 2) color:color
            kind:EMACS_FILL_DASHES scale:2 context:other];
      [runs fill:CGRectMake (0, 7, 12, 1) color:color
            kind:EMACS_FILL_DECORATION scale:2 context:other];
      EmacsMetalScene *crop = [runs freeze];
      printf ("Visible clip candidates: %lu\n", (unsigned long)crop.fillCount);
      if (crop.fillCount != 5 || crop.fills[0].kind != EMACS_FILL_CURSOR
          || crop.fills[0].rect.x != 5 || crop.fills[0].rect.y != 6
          || crop.fills[0].rect.width != 11 || crop.fills[0].rect.height != 8
          || crop.fills[1].kind != EMACS_FILL_DASHES || crop.fills[1].rect.x != 5
          || crop.fills[1].rect.width != 30 || crop.fills[1].rect.height != 2
          || crop.fills[1].period != 12
          || crop.fills[2].kind != EMACS_FILL_WAVE || crop.fills[2].period != 8
          || crop.fills[2].rect.y != 6 || crop.fills[2].rect.height != 4
          || crop.fills[3].kind != EMACS_FILL_DOTS || crop.fills[3].period != 8
          || crop.fills[3].rect.y != 12 || crop.fills[3].rect.height != 2
          || crop.fills[4].kind != EMACS_FILL_DASHES || crop.fills[4].period != 24
          || crop.fills[4].rect.y != 6 || crop.fills[4].rect.height != 2)
        return 1;
      CGContextRelease (other);
      CGColorSpaceRelease (linear);
      int trials = argc == 2 && !strcmp (argv[1], "--check") ? 0 : 18;
      for (int trial = 0; trial < trials; ++trial)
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
