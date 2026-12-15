/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_REGIONS_H
#define EMACS_CORE_REGIONS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Half-open rectangles in backing pixels.  Initialize width and height
   and zero the remaining fields before recording draws.  */
struct emacs_pixel_rect
{
  uint32_t x, y, width, height;
};

enum { EMACS_MAX_REGIONS = 128, EMACS_MAX_COPIES = 3 * EMACS_MAX_REGIONS + 1 };

struct emacs_regions
{
  uint32_t width, height;
  size_t count;
  struct emacs_pixel_rect drawn[EMACS_MAX_REGIONS];
};

#ifdef __cplusplus
extern "C" {
#endif
/* Reserve a disjoint rectangle before encoding a draw.  Rejected draws
   leave the plan unchanged and their unclaimed pixels will be copied.  */
bool emacs_regions_add (struct emacs_regions *, struct emacs_pixel_rect);

/* Write the exact complement in at most EMACS_MAX_COPIES rectangles.
   Returns SIZE_MAX for an invalid plan.  */
size_t emacs_regions_copies (const struct emacs_regions *,
                             struct emacs_pixel_rect *copies);
#ifdef __cplusplus
}
#endif
#endif
