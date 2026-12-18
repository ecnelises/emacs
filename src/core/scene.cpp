// SPDX-License-Identifier: GPL-3.0-or-later
#include "scene.h"

#include <algorithm>
#include <iterator>
#include <cmath>
#include <climits>

void
emacs_extend_terminal_damage (emacs_terminal_damage *plan, const uint8_t *cells,
                              size_t columns, size_t motion)
{
  auto &p = *plan;
  for (size_t i = 0; i < columns; ++i, ++p.columns)
    {
      if (!(cells[i] & EMACS_CELL_CONTINUATION))
        {
          p.cluster_start = p.columns;
          p.cluster_dirty = false;
        }
      if (!p.cluster_dirty)
        {
          if (!(cells[i] & EMACS_CELL_DIRTY))
            continue;
          // A dirty continuation also invalidates its earlier columns.
          // At capacity, cover all remaining edits with the last write.
          if (!p.count || (p.count < std::size (p.writes)
                           && p.cluster_start - p.writes[p.count - 1].end > motion))
            p.writes[p.count++].start = p.cluster_start;
          p.cluster_dirty = true;
        }
      p.writes[p.count - 1].end = p.columns + 1;
    }
}

namespace {
constexpr emacs_rect
intersection (emacs_rect a, const emacs_run &b)
{
  double x = std::max (a.x, b.x), y = std::max (a.y, b.y);
  double right = std::min (a.x + a.width, b.x + b.width);
  double bottom = std::min (a.y + a.height, b.y + b.height);
  if (right <= x || bottom <= y)
    return {};
  return {x, y, right - x, bottom - y};
}

constexpr emacs_scene
plan (const emacs_run &run)
{
  emacs_scene scene {};
  auto emit = [&] (emacs_paint_op op, double width) {
    scene.commands[scene.count++] = {op, run.x, run.y, width, run.height};
  };

  const bool text = run.kind == EMACS_RUN_TEXT || run.kind == EMACS_RUN_COMPOSITE;
  const bool stretch = run.kind == EMACS_RUN_STRETCH;
  const bool box = run.boxed && !run.overlap;
  const bool continuation = run.kind == EMACS_RUN_COMPOSITE && run.continuation;
  for (size_t i = 0; i < std::size (run.clips); ++i)
    scene.body_clips[i] = run.clip_overhang
      ? intersection (run.clips[i], run) : run.clips[i];
  scene.suppress_background = (text || run.kind == EMACS_RUN_GLYPHLESS)
    && (run.overlap || continuation);

  if (text && box)
    {
      emit (EMACS_PAINT_BACKGROUND, run.background_width);
      emit (EMACS_PAINT_BOX, run.background_width);
      scene.body = scene.count;
    }
  else if ((text || run.kind == EMACS_RUN_GLYPHLESS) && !scene.suppress_background)
    emit (EMACS_PAINT_BACKGROUND, run.background_width);

  // Images and widgets own their interior.  Stretch fills are also
  // backend-specific because a cursor can split them in either direction.
  emit (EMACS_PAINT_GLYPHS, stretch ? run.background_width : run.width);
  if (!text && box)
    emit (EMACS_PAINT_BOX, run.background_width);
  if ((text || stretch) && !run.overlap && run.decorated)
    emit (EMACS_PAINT_DECORATIONS, stretch ? run.background_width : run.width);
  return scene;
}

// Exercise the maximum sequence at compile time, including array bounds.
constexpr auto boxed = plan ({EMACS_RUN_TEXT, 0, 0, 1, 1, 1,
                              true, false, false, true, false, {}});
static_assert (boxed.count == std::size (boxed.commands));
}

emacs_scene
emacs_plan_run (const emacs_run *run)
{
  return plan (*run);
}

emacs_glyph_phase
emacs_glyph_phase_for (int offset, double scale)
{
  // Nearest quarter, with half-way cases rounded toward positive X.
  double quarters = std::floor (offset * scale / 64 + 0.5);
  int pixel = static_cast<int> (std::floor (quarters / 4));
  return {pixel, static_cast<unsigned> (quarters - 4 * pixel)};
}

int
emacs_cell_width (double advance, double *remainder)
{
  double sum = advance + *remainder;
  int width = static_cast<int> (sum + 0.5);
  *remainder = sum - width;
  return width;
}

int
emacs_tab_width (int64_t x, int columns, double advance, double *remainder)
{
  // Terminal cells need no floating-point rounding or next-stop sum.
  if (advance == 1 && *remainder == 0)
    {
      int residual = x % columns;
      return residual < 0 ? -residual : columns - residual;
    }
  double interval = advance * columns;
  double start = x + *remainder;
  double stop = (std::floor (start / interval) + 1) * interval;
  // Compare snapped boundaries so a full last cell still fits even
  // when it is one pixel narrower than the rounded space width.
  if (std::floor (stop + 0.5) < std::floor (start + advance + 0.5))
    stop += interval;
  double width = std::floor (stop + 0.5) - x;
  *remainder = stop - (x + width);
  return static_cast<int> (std::min (width, double (INT_MAX)));
}
