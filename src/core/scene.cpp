// SPDX-License-Identifier: GPL-3.0-or-later
#include "scene.h"

#include <algorithm>
#include <iterator>
#include <cmath>
#include <climits>

emacs_terminal_scroll
emacs_plan_terminal_scroll (const unsigned *before, const unsigned *after,
                            const int *draw, int rows)
{
  if (rows < 2)
    return {};

  // A short uniform scroll retains at least half the region.  Check
  // both directions before trying another distance.  Hashes guide the
  // move only.  The editor still compares every resulting glyph row.
  for (int distance = 1; distance <= std::min (8, rows / 2); ++distance)
    for (int shift : {-distance, distance})
      {
        int start = std::max (shift, 0);
        int end = rows + std::min (shift, 0);
        // Allow changing headers and mode lines outside the scroll.
        int top = 0, bottom = rows;
        while (top < 2 && start < end && after[start] != before[start - shift])
          ++start, ++top;
        while (bottom > rows - 2 && start < end
               && after[end - 1] != before[end - 1 - shift])
          --end, --bottom;
        if (end - start < rows / 2
            || !std::equal (after + start, after + end, before + (start - shift)))
          continue;

        int64_t saved = 0;
        for (int i = top; i < bottom; ++i)
          {
            if (before[i] != after[i])
              saved += draw[i];
            if (i < start || i >= end)
              saved -= draw[i];
          }
        if (saved > 0)
          return {shift, top, bottom - top, saved, false};
      }

  // A negative membership test is definitive even with collisions.
  // Small regions are cheap enough for the general planner.
  if (rows >= 32)
    {
      uint64_t seen[64] = {};
      auto bucket = [] (unsigned h) { return (h ^ (h >> 12) ^ (h >> 24)) & 4095u; };
      for (int i = 0; i < rows; ++i)
        {
          unsigned bit = bucket (before[i]);
          seen[bit / 64] |= uint64_t {1} << (bit % 64);
        }
      for (int i = 0; i < rows; ++i)
        {
          unsigned bit = bucket (after[i]);
          if (seen[bit / 64] & (uint64_t {1} << (bit % 64)))
            return {};
        }
      return {0, 0, 0, 0, true};
    }
  return {};
}

// Score disjoint scroll regions in one forward pass.  A candidate
// ending at bottom reuses the best prefix ending above its entire
// source AND destination.  Keeping the original row is always free.
void
emacs_plan_terminal_moves (const unsigned *before, const unsigned *after,
                           const int *draw, int rows,
                           emacs_terminal_move_cost insert,
                           emacs_terminal_move_cost remove,
                           emacs_terminal_step *steps)
{
  if (rows < 0)
    return;
  std::fill_n (steps, size_t (rows) + 1, emacs_terminal_step {});
  int barrier = 0;
  int continuing[2] = {};
  for (int i = 0; i < rows; ++i)
    {
      int bottom = i + 1;
      auto &step = steps[bottom];
      step.prev = i;
      step.gain = steps[i].gain;
      step.total = steps[i].total;
      step.changed = steps[i].changed;
      if (draw[i] < 0)
        {
          barrier = bottom;
          continue;
        }
      step.total += draw[i];
      if (before[i] != after[i])
        step.changed += draw[i];

      for (int down : {0, 1})
        {
          auto cost = down ? insert : remove;
          auto match = down ? before : after;
          unsigned target = down ? after[i] : before[i];
          auto consider = [&] (int distance) {
            int source = i - distance;
            if (distance <= 0 || source < barrier || match[source] != target)
              return;

            // Extend the diagonal only if the preceding pair matched.
            auto &run = steps[distance];
            if (run.last[down] != i)
              run.start[down] = source;
            run.last[down] = bottom;
            int top = run.start[down];
            int edge = down ? top : bottom - distance;
            int64_t exposed = steps[edge + distance].total - steps[edge].total;
            int64_t saved = step.changed - steps[top].changed - exposed;
            int64_t gain = steps[top].gain + saved - cost.first
              - (distance - 1) * cost.next;
            if (gain > step.gain)
              {
                step.prev = top;
                step.shift = down ? distance : -distance;
                step.gain = gain;
              }
          };

          for (int distance = 1; distance <= std::min (8, i - barrier); ++distance)
            consider (distance);

          // Probe one earlier row for longer jumps and keep following
          // a matching diagonal through repeated lines.  A collision
          // can miss an opportunity, never authorize a move on its own.
          auto recent = [&] (unsigned h) -> int & {
            return steps[(h * 2654435761u) % unsigned (rows)].recent[down];
          };
          int distance = bottom - recent (target);
          int prior = continuing[down];
          if (prior > 8)
            consider (prior);
          if (distance > 8 && distance != prior && distance <= i - barrier)
            consider (distance);
          if (distance > 8 && distance <= i - barrier
              && steps[distance].last[down] == bottom)
            continuing[down] = distance;
          recent (match[i]) = bottom;
        }
    }
}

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
  double units = std::floor (offset * scale + 0.5);
  int pixel = static_cast<int> (std::floor (units / int (EMACS_GLYPH_PHASES)));
  return {pixel, static_cast<unsigned> (units - EMACS_GLYPH_PHASES * pixel)};
}

// Difference adjacent rounded boundaries without converting the
// cumulative position to an integer.  A copied iterator needs only vpos.
int
emacs_row_height (double height, int row)
{
  if (!(height > 0 && height <= INT_MAX))
    return 0;
  double y = height * row;
  return static_cast<int> (std::floor (y + height + 0.5) - std::floor (y + 0.5));
}

// Use absolute edges so partial redisplay and measurement starting in
// the middle of a terminal row never depend on earlier glyph runs.
int
emacs_grid_span (double advance, int start, int end, int *offset)
{
  double x = advance * start;
  double left = std::floor (x + 0.5);
  *offset = std::lround ((x - left) * 256);
  return static_cast<int> (std::floor (advance * end + 0.5) - left);
}

int
emacs_grid_capacity (int pixels, double advance)
{
  if (pixels <= 0 || !(advance >= 1))
    return 0;
  int count = static_cast<int> (pixels / advance);
  return count + (std::floor ((count + 1.0) * advance + 0.5) <= pixels);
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

emacs_relief
emacs_plan_relief (emacs_rect outer, emacs_rect inner, bool raised)
{
  emacs_relief plan {};
  const double x = outer.x, y = outer.y;
  const double right = x + outer.width, bottom = y + outer.height;
  const double ix = inner.x, iy = inner.y;
  const double ir = ix + inner.width, ib = iy + inner.height;
  if (!(x <= ix && ix < ir && ir <= right && y <= iy && iy < ib && ib <= bottom))
    return plan;

  auto emit = [&] (double x0, double y0, double x1, double y1, emacs_relief_ink ink) {
    if (x1 > x0 && y1 > y0)
      plan.parts[plan.count++] = {{x0, y0, x1 - x0, y1 - y0}, ink};
  };

  // Thick sides have a one-point dark outer stroke.  Where two strokes
  // meet the writer clears a one-point square to the frame background.
  const double l = ix - x > 1, t = iy - y > 1;
  const double r = right - ir > 1, b = bottom - ib > 1;
  emit (x, y, x + l, y + t, EMACS_RELIEF_CLEAR);
  emit (right - r, y, right, y + t, EMACS_RELIEF_CLEAR);
  emit (x, bottom - b, x + l, bottom, EMACS_RELIEF_CLEAR);
  emit (right - r, bottom - b, right, bottom, EMACS_RELIEF_CLEAR);
  emit (x + l, y, right - r, y + t, EMACS_RELIEF_DARK);
  emit (x + l, bottom - b, right - r, bottom, EMACS_RELIEF_DARK);
  emit (x, y + t, x + l, bottom - b, EMACS_RELIEF_DARK);
  emit (right - r, y + t, right, bottom - b, EMACS_RELIEF_DARK);

  // Top left and bottom right have uniform ink.  Leave the two
  // diagonal joins to the antialiased path.
  auto first = raised ? EMACS_RELIEF_LIGHT : EMACS_RELIEF_DARK;
  auto second = raised ? EMACS_RELIEF_DARK : EMACS_RELIEF_LIGHT;
  emit (x + l, y + t, ir, iy, first);
  emit (x + l, iy, ix, ib, first);
  emit (ix, ib, right - r, bottom - b, second);
  emit (ir, iy, right - r, ib, second);
  return plan;
}
