/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "damage.h"
#include <stdlib.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) return __LINE__; } while (0)

static int
exercise (size_t width, size_t height)
{
  size_t stride = width * 4 + 17, size = stride * height;
  struct emacs_surface_layout layout = {width, height, stride};
  struct emacs_damage changes, stale = {0};
  unsigned char *a = calloc (size, 1), *b = calloc (size, 1);
  unsigned char *writer = malloc (size);
  CHECK (a && b && writer);
  memset (writer, 0xab, size);
  CHECK (emacs_surface_repair (layout, a, writer, NULL) == width * height * 4);
  CHECK (!emacs_surface_diff (layout, writer, a, UINT64_MAX, &changes));
  CHECK (!emacs_surface_repair (layout, a, writer, &changes));

  // A writer sits out several frames, including changes that cancel out.
  for (size_t i = 0; i < 17; ++i)
    {
      memcpy (b, a, size);
      size_t y = i ? (i * 137) % height : height - 1;
      size_t x = i ? (i * 251) % width : width - 1;
      b[y * stride + 4 * x + i % 4] ^= 0x5a;
      uint64_t bands = emacs_damage_bands (height, y, y + 1);
      CHECK (!emacs_surface_diff (layout, a, b, ~bands, &changes));
      CHECK (emacs_surface_diff (layout, a, b, bands, &changes));
      emacs_damage_merge (&stale, &changes);
      unsigned char *tmp = a;
      a = b;
      b = tmp;
    }
  size_t copied = emacs_surface_repair (layout, a, writer, &stale);
  CHECK (copied && copied <= width * height * 4);
  if (width >= 1024 && height >= 512)
    CHECK (copied < width * height * 4 / 10);
  for (size_t y = 0; y < height; ++y)
    {
      CHECK (!memcmp (a + y * stride, writer + y * stride, width * 4));
      CHECK (writer[y * stride + width * 4] == 0xab);
    }

  memset (b, 0xff, size);
  CHECK (emacs_surface_diff (layout, a, b, UINT64_MAX, &changes));
  CHECK (emacs_surface_repair (layout, b, writer, &changes) == width * height * 4);
  CHECK (!emacs_surface_diff (layout, b, writer, UINT64_MAX, &changes));
  free (a);
  free (b);
  free (writer);
  return 0;
}

int
main (void)
{
  CHECK (!emacs_damage_bands (0, 0, 5));
  CHECK (!emacs_damage_bands (512, 512, 999));
  CHECK (emacs_damage_bands (512, 0, 512) == UINT64_MAX);
  CHECK (emacs_damage_bands (512, 7, 9) == 3);
  CHECK (emacs_damage_bands (512, 511, 900) == (UINT64_C (1) << 63));
  return exercise (1, 1) || exercise (17, 9) || exercise (1024, 512)
    || exercise (2047, 1081) || exercise (3840, 2160);
}
