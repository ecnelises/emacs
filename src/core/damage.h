/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_DAMAGE_H
#define EMACS_CORE_DAMAGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* All surfaces of one generation have identical dimensions and stride.
   Dimensions are positive, with width * 4 <= stride and height * stride
   representable in size_t.  Pixel data is BGRA.  Padding at the ends of
   rows is never copied.  */
struct emacs_surface_layout
{
  size_t width, height, stride;
};

/* Bounded grid of at most 64 by 64 tiles in backing coordinates.  */
struct emacs_damage
{
  uint64_t rows[64];
};

#ifdef __cplusplus
extern "C" {
#endif

/* Restrict the scan to bands intersecting [top, bottom).  Combine
   clips with OR.  Untracked writers must pass UINT64_MAX.  */
uint64_t emacs_damage_bands (size_t height, size_t top, size_t bottom);

/* Record differences between two complete surfaces.  Returns false
   for identical pixels within the selected bands.  Both images contain
   height * stride bytes.  */
bool emacs_surface_diff (struct emacs_surface_layout layout,
                         const void *previous, const void *current,
                         uint64_t bands, struct emacs_damage *out);
void emacs_damage_merge (struct emacs_damage *stale,
                         const struct emacs_damage *changes);
/* Copy stale tiles from the latest image into a distinct writer.
   A null mask requests a full copy.  Return the byte count.  */
size_t emacs_surface_repair (struct emacs_surface_layout layout,
                             const void *latest, void *writer,
                             const struct emacs_damage *stale);

#ifdef __cplusplus
}
#endif
#endif
