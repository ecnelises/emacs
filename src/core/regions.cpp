// SPDX-License-Identifier: GPL-3.0-or-later
#include "regions.h"

#include <algorithm>
#include <array>
#include <tuple>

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
