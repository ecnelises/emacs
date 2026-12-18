// SPDX-License-Identifier: GPL-3.0-or-later
#include "regions.h"

#include <algorithm>
#include <array>
#include <tuple>
#include <cstring>

namespace {
bool
fits (const emacs_regions &plan, emacs_pixel_rect r)
{
  return r.width && r.height && r.x < plan.width && r.y < plan.height
    && r.width <= plan.width - r.x && r.height <= plan.height - r.y;
}

struct edge
{
  uint32_t y, left, right;
  bool enter;
};

struct gap
{
  uint32_t left, right, top;
};
}

bool
emacs_regions_add (emacs_regions *plan, emacs_pixel_rect r)
{
  if (plan->count >= EMACS_MAX_REGIONS || !fits (*plan, r))
    return false;
  for (size_t i = 0; i < plan->count; ++i)
    {
      auto a = plan->drawn[i];
      if (r.x < a.x + a.width && a.x < r.x + r.width
          && r.y < a.y + a.height && a.y < r.y + r.height)
        return false;
    }
  plan->drawn[plan->count++] = r;
  return true;
}

static bool
solid_pixels (emacs_pixel_rect r, uint32_t bgra,
              const unsigned char *pixels, size_t stride)
{
  if (!r.width || !r.height)
    return true;
  for (size_t y = r.y; y < r.y + r.height; ++y)
    {
      const auto *row = pixels + y * stride + size_t (r.x) * 4;
      for (size_t x = 0; x < r.width; ++x)
        {
          uint32_t pixel;
          std::memcpy (&pixel, row + x * 4, 4);
          if (pixel != bgra)
            return false;
        }
    }
  return true;
}

bool
emacs_regions_add_solid (emacs_regions *plan, emacs_pixel_rect r,
                         uint32_t bgra, const unsigned char *pixels, size_t stride)
{
  if (!pixels || (bgra >> 24) != 255 || !fits (*plan, r)
      || stride / 4 < plan->width || stride > SIZE_MAX / plan->height
      || plan->count >= EMACS_MAX_REGIONS)
    return false;
  if (!solid_pixels (r, bgra, pixels, stride))
    return false;
  return emacs_regions_add (plan, r);
}

bool
emacs_regions_add_pattern (emacs_regions *plan, emacs_pixel_rect r,
                           uint32_t ink, uint32_t segment,
                           const unsigned char *pixels, size_t stride,
                           uint32_t *gap)
{
  if (!pixels || !gap || !segment || (ink >> 24) != 255 || !fits (*plan, r)
      || stride / 4 < plan->width || stride > SIZE_MAX / plan->height
      || plan->count >= EMACS_MAX_REGIONS)
    return false;

  // Preserve the absolute dash phase through both clipped edges.
  // Keep a bounded list of ink runs in case gaps cannot be replayed
  // as one opaque color.  Long uniform lines still need only one quad.
  std::array<emacs_pixel_rect, 8> runs;
  size_t count = 0;
  uint32_t background = 0;
  bool uniform = true;
  for (uint32_t x = r.x, end = r.x + r.width; x < end; )
    {
      const uint32_t length = std::min (end - x, segment - x % segment);
      const emacs_pixel_rect part {x, r.y, length, r.height};
      if (!((x / segment) & 1))
        {
          if (!solid_pixels (part, ink, pixels, stride))
            return false;
          if (count < runs.size ())
            runs[count] = part;
          ++count;
        }
      else if (uniform)
        {
          if (!background)
            std::memcpy (&background, pixels + size_t (r.y) * stride + size_t (x) * 4, 4);
          uniform = (background >> 24) == 255 && solid_pixels (part, background, pixels, stride);
        }
      if (!uniform && count > runs.size ())
        return false;
      x += length;
    }
  if (!count)
    return false;
  if (uniform && background && emacs_regions_add (plan, r))
    {
      *gap = background;
      return true;
    }

  // Leave gaps to earlier draws or the complementary surface copies.
  // Roll back all runs if a later one collides with an existing draw.
  const size_t start = plan->count;
  if (count > runs.size () || count > EMACS_MAX_REGIONS - start)
    return false;
  for (size_t i = 0; i < count; ++i)
    if (!emacs_regions_add (plan, runs[i]))
      {
        plan->count = start;
        return false;
      }
  *gap = 0;
  return true;
}

bool
emacs_regions_add_wave (emacs_regions *plan, emacs_pixel_rect r, uint32_t period,
                        const unsigned char *pixels, size_t stride,
                        emacs_wave_tile *tile)
{
  if (!tile || !pixels || (period != 4 && period != 8)
      || r.height > period / 4 * 3
      || !fits (*plan, r) || stride / 4 < plan->width
      || stride > SIZE_MAX / plan->height || plan->count >= EMACS_MAX_REGIONS)
    return false;

  // Cocoa antialiases both slopes.  Preserve its exact coverage and
  // color space by sampling a period, then verify every repetition.
  if (r.width < 2 * period)
    return false;
  emacs_wave_tile sample {};
  bool varied = false;
  for (size_t y = 0; y < r.height; ++y)
    {
      const auto *row = pixels + (r.y + y) * stride + size_t (r.x) * 4;
      auto *first = sample.pixels + y * period;
      std::memcpy (first, row, period * 4);
      for (size_t x = 0; x < period; ++x)
        {
          if ((first[x] >> 24) != 255)
            return false;
          varied |= first[x] != first[0];
        }
      if (std::memcmp (row, row + period * 4, (r.width - period) * 4))
        return false;
    }
  if (!varied || !emacs_regions_add (plan, r))
    return false;
  sample.period = period;
  sample.height = r.height;
  *tile = sample;
  return true;
}

bool
emacs_regions_add_wave_crop (emacs_regions *plan, emacs_pixel_rect r, uint32_t period,
                             const unsigned char *pixels, size_t stride,
                             const emacs_wave_tile *source, emacs_wave_tile *tile)
{
  if (!source || !tile || !pixels || (period != 4 && period != 8)
      || source->period != period || source->height > period / 4 * 3
      || r.height > source->height || r.width >= 2 * period
      || !fits (*plan, r) || stride / 4 < plan->width
      || stride > SIZE_MAX / plan->height || plan->count >= EMACS_MAX_REGIONS)
    return false;

  // A window edge can remove either slope and any number of rows.
  // Match a single phase for the entire crop, including partial cycles.
  // No new style can be inferred from this short sample alone.
  const auto *base = pixels + size_t (r.y) * stride + size_t (r.x) * 4;
  auto matches = [&] (size_t top, size_t phase) {
    for (size_t y = 0; y < r.height; ++y)
      {
        const auto *row = source->pixels + (top + y) * period;
        for (size_t x = 0; x < r.width; ++x)
          {
            uint32_t value;
            std::memcpy (&value, base + y * stride + x * 4, 4);
            if ((value >> 24) != 255 || value != row[(phase + x) % period])
              return false;
          }
      }
    return true;
  };
  for (size_t top = 0; top + r.height <= source->height; ++top)
    for (size_t phase = 0; phase < period; ++phase)
      if (matches (top, phase))
        {
          if (!emacs_regions_add (plan, r))
            return false;
          emacs_wave_tile crop {};
          crop.period = period;
          crop.height = r.height;
          for (size_t y = 0; y < r.height; ++y)
            for (size_t x = 0; x < period; ++x)
              crop.pixels[y * period + x]
                = source->pixels[(top + y) * period + (phase + x) % period];
          *tile = crop;
          return true;
        }
  return false;
}

bool
emacs_regions_add_backdrop (emacs_regions *plan, emacs_pixel_rect outer,
                            emacs_pixel_rect ink, uint32_t bgra,
                            const unsigned char *pixels, size_t stride, size_t *budget)
{
  if (!pixels || !budget || (bgra >> 24) != 255 || !fits (*plan, outer)
      || !fits (*plan, ink) || stride / 4 < plan->width
      || stride > SIZE_MAX / plan->height || plan->count >= EMACS_MAX_REGIONS
      || outer.width > UINT16_MAX || outer.height > UINT16_MAX
      || ink.x < outer.x || ink.y < outer.y
      || ink.x + ink.width > outer.x + outer.width
      || ink.y + ink.height > outer.y + outer.height)
    return false;
  size_t area = size_t (outer.width) * outer.height - size_t (ink.width) * ink.height;
  if (!area || area > *budget)
    return false;
  *budget -= area;
  auto right = ink.x + ink.width, bottom = ink.y + ink.height;
  const emacs_pixel_rect margins[] = {
    {outer.x, outer.y, outer.width, ink.y - outer.y},
    {outer.x, bottom, outer.width, outer.y + outer.height - bottom},
    {outer.x, ink.y, ink.x - outer.x, ink.height},
    {right, ink.y, outer.x + outer.width - right, ink.height}
  };
  for (auto margin : margins)
    if (!solid_pixels (margin, bgra, pixels, stride))
      return false;
  return emacs_regions_add (plan, outer);
}

size_t
emacs_regions_copies (const emacs_regions *plan, emacs_pixel_rect *copies)
{
  if (!plan->width || !plan->height || plan->count > EMACS_MAX_REGIONS)
    return SIZE_MAX;
  std::array<edge, 2 * EMACS_MAX_REGIONS> edges;
  size_t n = 0;
  for (size_t i = 0; i < plan->count; ++i)
    {
      auto r = plan->drawn[i];
      if (!fits (*plan, r))
        return SIZE_MAX;
      edges[n++] = {r.y, r.x, r.x + r.width, true};
      edges[n++] = {r.y + r.height, r.x, r.x + r.width, false};
    }
  // Close old rectangles before opening new ones on a shared edge.
  std::sort (edges.begin (), edges.begin () + n, [] (edge a, edge b) {
    return std::tie (a.y, a.enter, a.left) < std::tie (b.y, b.enter, b.left);
  });

  // Track only uncovered intervals.  A start splits one gap and an
  // end joins two.  Unaffected gaps continue vertically without new
  // copies.  Zero-width gaps preserve adjacency at touching edges.
  std::array<gap, EMACS_MAX_REGIONS + 1> gaps;
  gaps[0] = {0, plan->width, 0};
  size_t active = 1, used = 0;
  auto close = [&] (gap g, uint32_t y) {
    if (g.left < g.right && g.top < y)
      copies[used++] = {g.left, g.top, g.right - g.left, y - g.top};
  };
  for (size_t k = 0; k < n; ++k)
    {
      edge e = edges[k];
      size_t i = 0;
      if (e.enter)
        {
          while (i < active && gaps[i].right < e.right)
            ++i;
          if (i == active || gaps[i].left > e.left)
            return SIZE_MAX;
          gap g = gaps[i];
          close (g, e.y);
          for (size_t j = active++; j > i + 1; --j)
            gaps[j] = gaps[j - 1];
          gaps[i] = {g.left, e.left, e.y};
          gaps[i + 1] = {e.right, g.right, e.y};
        }
      else
        {
          while (i + 1 < active && gaps[i].right != e.left)
            ++i;
          if (i + 1 >= active || gaps[i + 1].left != e.right)
            return SIZE_MAX;
          close (gaps[i], e.y);
          close (gaps[i + 1], e.y);
          gaps[i] = {gaps[i].left, gaps[i + 1].right, e.y};
          for (size_t j = i + 1; j + 1 < active; ++j)
            gaps[j] = gaps[j + 1];
          --active;
        }
    }
  close (gaps[0], plan->height);
  return used;
}
