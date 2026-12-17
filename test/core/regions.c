/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "regions.h"
#include <stdio.h>

#define CHECK(x) do { if (!(x)) { fprintf (stderr, "failure at line %d: %s\n", __LINE__, #x); return 1; } } while (0)

static int
check_cover (const struct emacs_regions *plan)
{
  unsigned char seen[64][64] = {0};
  struct emacs_pixel_rect copies[EMACS_MAX_COPIES];
  size_t n = emacs_regions_copies (plan, copies);
  CHECK (n <= 3 * plan->count + 1);
  for (size_t i = 0; i < plan->count + n; i++)
    {
      struct emacs_pixel_rect r = i < plan->count ? plan->drawn[i] : copies[i - plan->count];
      CHECK (r.width && r.height && r.x + r.width <= plan->width
             && r.y + r.height <= plan->height);
      for (size_t y = r.y; y < r.y + r.height; y++)
        for (size_t x = r.x; x < r.x + r.width; x++)
          CHECK (!seen[y][x]++);
    }
  for (size_t y = 0; y < plan->height; y++)
    for (size_t x = 0; x < plan->width; x++)
      CHECK (seen[y][x] == 1);
  return 0;
}

static unsigned
next_value (void)
{
  static uint32_t state = 19;
  state = state * 1664525u + 1013904223u;
  return state >> 16;
}

int
main (void)
{
  struct emacs_regions solid = {.width = 4, .height = 3};
  const struct emacs_pixel_rect bar = {1, 1, 2, 2};
  uint32_t data[3][6] = {{0}, {0, 0xff123456, 0xff123456}, {0, 0xff123456, 0}};
  const unsigned char *bytes = (const unsigned char *)data;
  CHECK (!emacs_regions_add_solid (&solid, bar, 0xff123456, bytes, sizeof data[0]));
  data[2][2] = 0xff123456;
  CHECK (!emacs_regions_add_solid (&solid, bar, 0xff123456, bytes, 12));
  CHECK (!emacs_regions_add_solid (&solid, bar, 0xff123456, bytes, SIZE_MAX));
  CHECK (!emacs_regions_add_solid (&solid, bar, 0xff123456, NULL, 24));
  CHECK (!solid.count);
  CHECK (emacs_regions_add_solid (&solid, bar, 0xff123456, bytes, sizeof data[0]));
  CHECK (!emacs_regions_add_solid (&solid, bar, 0xff123456, bytes, sizeof data[0]));
  CHECK (solid.count == 1 && !check_cover (&solid));

  struct emacs_regions plan = {.width = 64, .height = 64};
  CHECK (!check_cover (&plan));
  CHECK (!emacs_regions_add (&plan, (struct emacs_pixel_rect){1, 1, UINT32_MAX, 1}));
  CHECK (!emacs_regions_add (&plan, (struct emacs_pixel_rect){0, 0, 0, 2}));
  for (unsigned i = 0; i < EMACS_MAX_REGIONS; i++)
    {
      unsigned j = i * 37 % EMACS_MAX_REGIONS;
      struct emacs_pixel_rect r = {j % 16 * 4, j / 16 * 8, 4, 8};
      CHECK (emacs_regions_add (&plan, r));
      CHECK (!emacs_regions_add (&plan, r));
      CHECK (!check_cover (&plan));
    }
  struct emacs_pixel_rect copies[EMACS_MAX_COPIES];
  CHECK (!emacs_regions_copies (&plan, copies));
  plan.drawn[1] = plan.drawn[0];
  CHECK (emacs_regions_copies (&plan, copies) == SIZE_MAX);
  for (unsigned trial = 0; trial < 300; trial++)
    {
      plan.count = 0;
      unsigned char covered[64][64] = {0};
      for (unsigned j = 0; j < 400; j++)
        {
          struct emacs_pixel_rect r;
          r.x = next_value () % 64;
          r.y = next_value () % 64;
          r.width = 1 + next_value () % 12;
          r.height = 1 + next_value () % 12;
          bool accept = plan.count < EMACS_MAX_REGIONS
            && r.x + r.width <= 64 && r.y + r.height <= 64;
          for (size_t y = r.y; accept && y < r.y + r.height; y++)
            for (size_t x = r.x; x < r.x + r.width; x++)
              if (covered[y][x])
                accept = false;
          size_t count = plan.count;
          CHECK (emacs_regions_add (&plan, r) == accept);
          CHECK (plan.count == count + accept);
          if (accept)
            for (size_t y = r.y; y < r.y + r.height; y++)
              for (size_t x = r.x; x < r.x + r.width; x++)
                covered[y][x] = 1;
        }
      CHECK (!check_cover (&plan));
    }
  return 0;
}
