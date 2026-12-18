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

/* Reserve a solid draw only if every final BGRA pixel agrees.  PIXELS
   holds HEIGHT rows of STRIDE bytes and is borrowed for this call.  */
bool emacs_regions_add_solid (struct emacs_regions *, struct emacs_pixel_rect,
                              uint32_t bgra, const unsigned char *pixels,
                              size_t stride);

/* Validate alternating SEGMENT-wide runs.  On success, an opaque GAP
   reserves the whole rectangle.  Zero GAP reserves only the ink runs
   appended to DRAWN.  On failure COUNT and GAP are unchanged.  */
bool emacs_regions_add_pattern (struct emacs_regions *, struct emacs_pixel_rect,
                                uint32_t ink, uint32_t segment,
                                const unsigned char *pixels, size_t stride,
                                uint32_t *gap);

/* One four-point wave period at 1x or 2x.  The first column is
   anchored at the candidate's left edge.  Only visible rows are stored.  */
struct emacs_wave_tile
{
  uint32_t pixels[8 * 6];
  uint32_t period, height;
};
bool emacs_regions_add_wave (struct emacs_regions *, struct emacs_pixel_rect,
                             uint32_t period,
                             const unsigned char *pixels, size_t stride,
                             struct emacs_wave_tile *tile);

/* Match a short crop against an earlier verified period.  Rebase its
   rows and phase to the crop.  Failure leaves TILE and PLAN unchanged.  */
bool emacs_regions_add_wave_crop (struct emacs_regions *, struct emacs_pixel_rect,
                                  uint32_t period, const unsigned char *pixels,
                                  size_t stride, const struct emacs_wave_tile *source,
                                  struct emacs_wave_tile *tile);

/* INK has already passed coverage validation.  Reserve OUTER only if
   its margins are solid.  Charge the scan even when a pixel differs.  */
bool emacs_regions_add_backdrop (struct emacs_regions *, struct emacs_pixel_rect outer,
                                 struct emacs_pixel_rect ink, uint32_t bgra,
                                 const unsigned char *pixels, size_t stride,
                                 size_t *budget);

/* Write the exact complement in at most EMACS_MAX_COPIES rectangles.
   Returns SIZE_MAX for an invalid plan.  */
size_t emacs_regions_copies (const struct emacs_regions *,
                             struct emacs_pixel_rect *copies);
#ifdef __cplusplus
}
#endif
#endif
