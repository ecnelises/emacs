/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_RASTER_H
#define EMACS_CORE_RASTER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct emacs_raster_cache;

/* One synchronous draw on a BGRA clip.  The geometry contains only
   initialized bytes and describes drawing positions relative to the clip.
   The caller owns the bitmap, geometry and draw context throughout.  */
struct emacs_raster_run
{
  const void *resource;
  double scale;
  uint64_t ink;
  const void *geometry;
  size_t geometry_bytes;
  void *pixels;
  size_t row_bytes, rows, stride;
};

enum emacs_raster_result
{
  EMACS_RASTER_BYPASS, /* Caller must draw.  */
  EMACS_RASTER_DRAWN,  /* Native draw completed.  */
  EMACS_RASTER_REPLAY, /* Cached output applied.  */
  EMACS_RASTER_MISMATCH /* Native result preserved and cache cleared.  */
};

#ifdef __cplusplus
extern "C" {
#endif

/* One thread and color space per cache.  Resource identities remain valid
   until the corresponding release.  Both callbacks may be null for
   externally owned resources.  */
struct emacs_raster_cache *emacs_raster_create (void (*retain) (const void *),
                                                void (*release) (const void *));
void emacs_raster_destroy (struct emacs_raster_cache *);
size_t emacs_raster_pixel_bytes (const struct emacs_raster_cache *);

/* Draw must finish synchronously, write only the clip and never reenter
   this cache.  Verification compares a fresh draw before every replay.  */
enum emacs_raster_result emacs_raster_paint (struct emacs_raster_cache *,
                                            const struct emacs_raster_run *,
                                            bool verify, void (*draw) (void *),
                                            void *context);
#ifdef __cplusplus
}
#endif
#endif
