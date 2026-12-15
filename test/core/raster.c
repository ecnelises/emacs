/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "raster.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(x) do { if (!(x)) { fprintf (stderr, "failure at %d: %s\n", __LINE__, #x); return 1; } } while (0)

static int refs, font, calls;
static void
retain (const void *p)
{
  if (p != &font)
    abort ();
  ++refs;
}

static void
release (const void *p)
{
  if (p != &font || --refs < 0)
    abort ();
}

static int mismatch;
static void
draw (void *context)
{
  struct emacs_raster_run *r = context;
  unsigned char *pixels = r->pixels;
  calls++;
  pixels[r->stride + 3] ^= (unsigned char)r->ink;
  if (mismatch)
    pixels[0] ^= 42;
}

static void
fill (void *context)
{
  struct emacs_raster_run *r = context;
  memset (r->pixels, 255, r->rows * r->row_bytes);
}

int
main (void)
{
  unsigned char a[4][15], b[4][19];
  unsigned key = 0;
  struct emacs_raster_run r = {&font, 2, 17, &key, sizeof key, a, 12, 4, 15};
  CHECK (!emacs_raster_create (retain, NULL));
  struct emacs_raster_cache *cache = emacs_raster_create (retain, release);
  CHECK (cache);
#define PAINT(verify) emacs_raster_paint (cache, &r, verify, draw, &r)
  memset (a, 0, sizeof a);
  CHECK (PAINT (false) == EMACS_RASTER_DRAWN);
  CHECK (calls == 1 && refs == 1 && emacs_raster_pixel_bytes (cache) == 24);
  memset (b, 0, sizeof b);
  r.pixels = b;
  r.stride = 19;
  b[1][12] = 12;
  CHECK (PAINT (false) == EMACS_RASTER_REPLAY);
  CHECK (calls == 1 && b[1][3] == 17 && b[1][12] == 12);

  /* A single byte outside the output rows invalidates a repeated row.  */
  b[1][3] = 0;
  b[3][11] = 1;
  CHECK (PAINT (false) == EMACS_RASTER_DRAWN);
  CHECK (emacs_raster_pixel_bytes (cache) == 24 + 60);
  b[1][3] = 0;
  CHECK (PAINT (true) == EMACS_RASTER_REPLAY);
  CHECK (calls == 3 && b[3][11] == 1);
  b[1][3] = 0;
  mismatch = 1;
  CHECK (PAINT (true) == EMACS_RASTER_MISMATCH);
  CHECK (refs == 0 && b[0][0] == 42 && b[1][3] == 17);
  CHECK (emacs_raster_pixel_bytes (cache) == 0);
  mismatch = 0;

  r.stride = SIZE_MAX;
  CHECK (PAINT (false) == EMACS_RASTER_BYPASS);
  r.stride = 19;
  for (key = 0; key < 64; ++key)
    {
      b[1][3] = 0;
      CHECK (PAINT (false) == EMACS_RASTER_DRAWN);
    }
  key = 0;
  b[1][3] = 0;
  CHECK (PAINT (false) == EMACS_RASTER_REPLAY);
  key = 64;
  b[1][3] = 0;
  CHECK (PAINT (false) == EMACS_RASTER_DRAWN);
  CHECK (refs == 64);
  key = 0;
  b[1][3] = 0;
  CHECK (PAINT (false) == EMACS_RASTER_REPLAY);
  key = 1;
  b[1][3] = 0;
  CHECK (PAINT (false) == EMACS_RASTER_DRAWN);
  r.scale = 1;
  b[1][3] = 0;
  CHECK (PAINT (false) == EMACS_RASTER_DRAWN);
  r.ink = 21;
  b[1][3] = 0;
  CHECK (PAINT (false) == EMACS_RASTER_DRAWN);

  r.stride = r.row_bytes = 2048;
  r.rows = 256;
  r.pixels = malloc (r.row_bytes * r.rows);
  CHECK (r.pixels);
  for (key = 0; key < 12; ++key)
    {
      memset (r.pixels, 0, r.stride * r.rows);
      ((unsigned char *)r.pixels)[0] = 1;
      CHECK (emacs_raster_paint (cache, &r, false, fill, &r) == EMACS_RASTER_DRAWN);
      CHECK (emacs_raster_pixel_bytes (cache) <= 8 * 1024 * 1024);
    }
  CHECK (refs == 8);
  free (r.pixels);
  emacs_raster_destroy (cache);
  CHECK (!refs);
  return 0;
}
