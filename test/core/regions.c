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

static int
check_ink (struct emacs_regions *plan, struct emacs_pixel_rect line,
           uint32_t ink, unsigned segment, unsigned char *pixels, size_t stride)
{
  unsigned runs = 0;
  for (unsigned x = line.x; x < line.x + line.width; ++x)
    if (!(x / segment % 2) && (x == line.x || x % segment == 0))
      ++runs;
  uint32_t gap = 42;
  bool ok = emacs_regions_add_pattern (plan, line, ink, segment, pixels, stride, &gap);
  CHECK (ok == (runs > 0 && runs <= 8));
  if (!ok)
    {
      CHECK (gap == 42 && !plan->count);
      return 0;
    }
  CHECK (!gap && plan->count == runs && !check_cover (plan));
  for (unsigned x = line.x; x < line.x + line.width; ++x)
    {
      bool drawn = false;
      for (size_t i = 0; i < plan->count; ++i)
        {
          struct emacs_pixel_rect r = plan->drawn[i];
          CHECK (r.y == line.y && r.height == line.height);
          drawn |= x >= r.x && x < r.x + r.width;
        }
      CHECK (drawn == !(x / segment % 2));
    }
  plan->count = 0;
  return 0;
}

int
main (void)
{
  for (unsigned scale = 1; scale <= 2; ++scale)
    {
      struct emacs_regions plan = {.width = 48, .height = 9};
      struct emacs_pixel_rect wave = {3, 2, 39, 3 * scale};
      struct emacs_wave_tile tile = {0};
      uint32_t image[9][53] = {0};
      unsigned char *pixels = (unsigned char *)image;
      size_t stride = sizeof image[0];
      unsigned period = 4 * scale;
      for (unsigned y = 0; y < wave.height; ++y)
        for (unsigned x = 0; x < wave.width; ++x)
          image[2 + y][3 + x] = 0xff000000 | (y << 8) | (x % period);
      CHECK (!emacs_regions_add_wave (&plan, wave, 0, pixels, stride, &tile));
      CHECK (!emacs_regions_add_wave (&plan, wave, 12, pixels, stride, &tile));
      struct emacs_pixel_rect tall = {3, 0, 39, 3 * scale + 1};
      CHECK (!emacs_regions_add_wave (&plan, tall, period, pixels, stride, &tile));
      image[2][41] ^= 1;
      CHECK (!emacs_regions_add_wave (&plan, wave, period, pixels, stride, &tile));
      image[2][41] ^= 1;
      for (unsigned x = 3; x < 42; x += period)
        image[3][x] ^= 0xff000000;
      CHECK (!emacs_regions_add_wave (&plan, wave, period, pixels, stride, &tile));
      for (unsigned x = 3; x < 42; x += period)
        image[3][x] ^= 0xff000000;
      CHECK (!emacs_regions_add_wave (&plan, wave, period, pixels, stride / 2, &tile));
      CHECK (!emacs_regions_add_wave (&plan, wave, period, pixels, SIZE_MAX, &tile));
      CHECK (!emacs_regions_add_wave (&plan, wave, period, pixels, stride, NULL));
      wave.width = period * 2 - 1;
      CHECK (!emacs_regions_add_wave (&plan, wave, period, pixels, stride, &tile));
      CHECK (!plan.count && !tile.pixels[0]);
      wave.width = 39;
      CHECK (emacs_regions_add_wave (&plan, wave, period, pixels, stride, &tile));
      for (unsigned y = 0; y < wave.height; ++y)
        for (unsigned x = 0; x < period; ++x)
          CHECK (tile.pixels[y * period + x] == image[2 + y][3 + x]);
      CHECK (!emacs_regions_add_wave (&plan, wave, period, pixels, stride, &tile));
      CHECK (plan.count == 1 && !check_cover (&plan));
      CHECK (tile.period == period && tile.height == wave.height);
      struct emacs_wave_tile short_tile = {0};
      for (unsigned top = 0; top < wave.height; ++top)
        for (unsigned h = 1; top + h <= wave.height; ++h)
          for (unsigned phase = 0; phase < period; ++phase)
            for (unsigned w = 1; w < 2 * period; ++w)
              {
                plan.count = 0;
                struct emacs_pixel_rect part = {3 + phase, 2 + top, w, h};
                CHECK (emacs_regions_add_wave_crop (&plan, part, period, pixels, stride,
                                                    &tile, &short_tile));
                CHECK (short_tile.period == period && short_tile.height == h);
                for (unsigned y = 0; y < h; ++y)
                  for (unsigned x = 0; x < period; ++x)
                    CHECK (short_tile.pixels[y * period + x]
                           == image[part.y + y][part.x + x]);
                CHECK (!emacs_regions_add_wave_crop (&plan, part, period, pixels, stride,
                                                     &tile, &short_tile));
                CHECK (plan.count == 1 && !check_cover (&plan));
                plan.count = 0;
                image[part.y + h - 1][part.x + w - 1] ^= 0x10000;
                short_tile.height = 0;
                CHECK (!emacs_regions_add_wave_crop (&plan, part, period, pixels, stride,
                                                     &tile, &short_tile));
                CHECK (!plan.count && !short_tile.height);
                image[part.y + h - 1][part.x + w - 1] ^= 0x10000;
              }
      struct emacs_pixel_rect narrow = {3, 2, 3, 2};
      CHECK (!emacs_regions_add_wave_crop (&plan, narrow, 12, pixels, stride, &tile, &short_tile));
      CHECK (!emacs_regions_add_wave_crop (&plan, narrow, period, pixels, 0, &tile, &short_tile));
      CHECK (!emacs_regions_add_wave_crop (&plan, narrow, period, pixels, stride, NULL, &short_tile));
      CHECK (!emacs_regions_add_wave_crop (&plan, wave, period, pixels, stride, &tile, &short_tile));
      CHECK (!plan.count);
      for (unsigned h = 1; h < wave.height; ++h)
        {
          plan.count = 0;
          struct emacs_pixel_rect crop = {4, 3, 38, h};
          CHECK (emacs_regions_add_wave (&plan, crop, period, pixels, stride, &tile));
          for (unsigned y = 0; y < h; ++y)
            for (unsigned x = 0; x < period; ++x)
              CHECK (tile.pixels[y * period + x] == image[3 + y][4 + x]);
          CHECK (!tile.pixels[h * period]);
        }
    }

  for (unsigned scale = 1; scale <= 3; ++scale)
    for (unsigned segment = scale; segment <= 3 * scale; segment += 2 * scale)
      {
        struct emacs_regions plan = {.width = 48, .height = 5};
        struct emacs_pixel_rect line = {5, 1, 41, scale};
        uint32_t image[5][51] = {0}, ink = 0xffabcdef, gap = 0;
        unsigned char *pixels = (unsigned char *)image;
        size_t stride = sizeof image[0];
        for (unsigned y = 1; y <= scale; ++y)
          for (unsigned x = 5; x < 46; ++x)
            image[y][x] = x / segment % 2 ? 0xff112233 : ink;
        CHECK (!emacs_regions_add_pattern (&plan, line, ink, 0, pixels, stride, &gap));
        CHECK (!emacs_regions_add_pattern (&plan, line, ink, segment, pixels, 48, &gap));
        CHECK (!emacs_regions_add_pattern (&plan, line, ink, segment, pixels, SIZE_MAX, &gap));
        CHECK (!emacs_regions_add_pattern (&plan, line, ink + 1, segment, pixels, stride, &gap));
        /* Vary one gap, restore a uniform background, then use translucent gaps.  */
        unsigned last = 45;
        while (!(last / segment % 2))
          --last;
        image[scale][last]++;
        CHECK (!check_ink (&plan, line, ink, segment, pixels, stride));
        image[scale][last]--;
        CHECK (!gap && !plan.count);
        CHECK (emacs_regions_add_pattern (&plan, line, ink, segment, pixels, stride, &gap));
        CHECK (gap == 0xff112233 && plan.count == 1 && !check_cover (&plan));
        gap = 0;
        CHECK (!emacs_regions_add_pattern (&plan, line, ink, segment, pixels, stride, &gap));
        CHECK (!gap && plan.count == 1);
        plan.count = 0;
        for (unsigned y = 1; y <= scale; ++y)
          for (unsigned x = 5; x < 46; ++x)
            if (x / segment % 2)
              image[y][x] = 0xaa112233;
        CHECK (!check_ink (&plan, line, ink, segment, pixels, stride));
        for (unsigned x = 5; x < 46; ++x)
          for (unsigned w = 1; w <= 46 - x; ++w)
            CHECK (!check_ink (&plan, (struct emacs_pixel_rect){x, 1, w, scale},
                               ink, segment, pixels, stride));
      }

  /* A prior draw occupies the final dot.  Rejection must not leave
     earlier dots reserved, even when all ink colors agree.  */
  {
    struct emacs_regions plan = {.width = 16, .height = 1};
    uint32_t image[16] = {0}, gap = 42;
    for (unsigned i = 0; i < 16; i += 2)
      image[i] = 0xff123456;
    CHECK (emacs_regions_add (&plan, (struct emacs_pixel_rect){14, 0, 1, 1}));
    CHECK (!emacs_regions_add_pattern (&plan, (struct emacs_pixel_rect){0, 0, 16, 1},
                                       image[0], 1, (unsigned char *)image, sizeof image, &gap));
    CHECK (plan.count == 1 && plan.drawn[0].x == 14 && gap == 42 && !check_cover (&plan));
  }

  /* The final two region slots cannot accommodate three ink runs.
     The same slots remain available for a shorter clipped candidate.  */
  {
    struct emacs_regions plan = {.width = 16, .height = 10};
    for (unsigned i = 0; i < EMACS_MAX_REGIONS - 2; ++i)
      CHECK (emacs_regions_add (&plan, (struct emacs_pixel_rect){i % 16, i / 16, 1, 1}));
    uint32_t image[10][16] = {0}, gap = 42;
    for (unsigned i = 0; i < 6; i += 2)
      image[9][i] = 0xff123456;
    CHECK (!emacs_regions_add_pattern (&plan, (struct emacs_pixel_rect){0, 9, 6, 1},
                                       image[9][0], 1, (unsigned char *)image, sizeof image[0], &gap));
    CHECK (plan.count == EMACS_MAX_REGIONS - 2 && gap == 42);
    CHECK (emacs_regions_add_pattern (&plan, (struct emacs_pixel_rect){0, 9, 4, 1},
                                      image[9][0], 1, (unsigned char *)image, sizeof image[0], &gap));
    CHECK (plan.count == EMACS_MAX_REGIONS && !gap && !check_cover (&plan));
  }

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

  /* The center already belongs to the glyph pass.  Check every possible
     single-pixel overwrite of the surrounding selection, with padding.  */
  struct emacs_regions text = {.width = 8, .height = 6};
  const struct emacs_pixel_rect outer = {1, 1, 6, 4}, ink = {2, 2, 4, 2};
  uint32_t rows[6][11] = {0};
  const uint32_t color = 0xff345678;
  for (int y = 1; y < 5; ++y)
    for (int x = 1; x < 7; ++x)
      if (y == 1 || y == 4 || x == 1 || x == 6)
        rows[y][x] = color;
  size_t budget = 15;
#define RESERVE(r) emacs_regions_add_backdrop (&text, outer, r, color, \
                        (const unsigned char *)rows, sizeof rows[0], &budget)
  CHECK (!RESERVE (ink) && budget == 15);
  budget = 16;
  CHECK (!RESERVE (outer));
  CHECK (!RESERVE (((struct emacs_pixel_rect){0, 2, 4, 2})));
  CHECK (!RESERVE (((struct emacs_pixel_rect){2, 2, UINT32_MAX, 2})));
  CHECK (budget == 16 && text.count == 0);
  for (int y = 1; y < 5; ++y)
    for (int x = 1; x < 7; ++x)
      if (rows[y][x])
        {
          rows[y][x] = 0;
          budget = 16;
          CHECK (!RESERVE (ink) && !text.count && !budget);
          rows[y][x] = color;
        }
  budget = 32;
  CHECK (RESERVE (ink) && budget == 16 && text.count == 1);
  CHECK (text.drawn[0].width == outer.width && !check_cover (&text));
  CHECK (!RESERVE (ink) && !budget && text.count == 1);
#undef RESERVE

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
