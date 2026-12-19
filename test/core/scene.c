/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "scene.h"
#include <string.h>

#define CHECK(expr) do { if (!(expr)) return __LINE__; } while (0)

/* Check command order through the same C ABI used by Cocoa.  */
static bool
sequence (struct emacs_scene scene, const char *ops, size_t body)
{
  if (scene.count != strlen (ops) || scene.body != body)
    return false;
  for (size_t i = 0; i < scene.count; ++i)
    if ("BFGD"[scene.commands[i].op] != ops[i])
      return false;
  return true;
}

/* Check all open, thin and thick sides against a per-point model.  */
static bool
relief (int left, int top, int right, int bottom, bool raised)
{
  struct emacs_rect outer = {-3.5, 1.5, 12, 11};
  struct emacs_rect inner = {outer.x + left, outer.y + top,
                             12 - left - right, 11 - top - bottom};
  struct emacs_relief plan = emacs_plan_relief (outer, inner, raised);
  int map[11][12] = {0};
  if (plan.count > 12)
    return false;
  for (size_t i = 0; i < plan.count; ++i)
    {
      struct emacs_rect r = plan.parts[i].rect;
      if (r.x < outer.x || r.y < outer.y || r.width <= 0 || r.height <= 0
          || r.x + r.width > outer.x + 12 || r.y + r.height > outer.y + 11)
        return false;
      for (int y = r.y - outer.y; y < r.y - outer.y + r.height; ++y)
        for (int x = r.x - outer.x; x < r.x - outer.x + r.width; ++x)
          {
            if (map[y][x])
              return false;
            map[y][x] = 1 + plan.parts[i].ink;
          }
    }
  for (int y = 0; y < 11; ++y)
    for (int x = 0; x < 12; ++x)
      {
        bool h = (top > 1 && y == 0) || (bottom > 1 && y == 10);
        bool v = (left > 1 && x == 0) || (right > 1 && x == 11);
        bool first = x < left || y < top;
        bool second = x >= 12 - right || y >= 11 - bottom;
        int expected = h && v ? 1 + EMACS_RELIEF_CLEAR
          : h || v ? 1 + EMACS_RELIEF_DARK
          : first == second ? 0
          : 1 + (first == raised ? EMACS_RELIEF_LIGHT : EMACS_RELIEF_DARK);
        if (map[y][x] != expected)
          return false;
      }
  return true;
}

/* Replay the selected regions against old row identities, independently
   charging the exposed rows and checking protected rows.  */
static bool
check_moves (const unsigned *old, const unsigned *fresh, const int *draw, int rows,
             int expected)
{
  struct emacs_terminal_step steps[129];
  struct emacs_terminal_move_cost insert = {17, 2}, remove = {13, 1};
  emacs_plan_terminal_moves (old, fresh, draw, rows, insert, remove, steps);
  int moves = 0;
  int64_t saved = 0;
  for (int end = rows; end > 0; end = steps[end].prev)
    {
      int start = steps[end].prev, shift = steps[end].shift;
      if (start < 0 || start >= end)
        return false;
      if (!shift)
        {
          if (start != end - 1)
            return false;
          continue;
        }
      ++moves;
      int distance = shift > 0 ? shift : -shift;
      if (distance >= end - start)
        return false;
      struct emacs_terminal_move_cost cost = shift > 0 ? insert : remove;
      saved -= cost.first + (distance - 1) * cost.next;
      for (int i = start; i < end; ++i)
        {
          if (draw[i] < 0)
            return false;
          if (old[i] != fresh[i])
            saved += draw[i];
          int from = i - shift;
          if (from < start || from >= end)
            saved -= draw[i];
          else if (old[from] != fresh[i])
            return false;
        }
    }
  return saved >= 0 && steps[rows].gain == saved
    && (expected < 0 || moves == expected);
}

static bool
multiple_scrolls (void)
{
  unsigned old[128], fresh[128];
  int draw[128];
  for (int i = 0; i < 128; ++i)
    {
      old[i] = 1000 + i;
      draw[i] = 48;
    }
  for (int delta = 1; delta <= 32; ++delta)
    {
      for (int i = 0; i < 128; ++i)
        fresh[i] = (i < 63 - delta ? old[i + delta]
                    : i >= 65 + delta ? old[i - delta] : 2000 + i);
      draw[64] = -1;
      if (!check_moves (old, fresh, draw, 128, 2))
        return false;
    }

  /* Small and repetitive rows, barriers and collisions in the index.  */
  uint32_t state = 42;
  for (int trial = 0; trial < 4096; ++trial)
    {
      int rows = trial % 129;
      for (int i = 0; i < rows; ++i)
        {
          state = 1664525u * state + 1013904223u;
          draw[i] = (state >> 28) == 0 ? -1 : (state >> 16) % 80;
          old[i] = (state >> 8) % 5;
          fresh[i] = (state >> 18) % 5;
        }
      if (!check_moves (old, fresh, draw, rows, -1))
        return false;
    }
  return true;
}

int
main (void)
{
  CHECK (multiple_scrolls ());
  /* Uniform translations with independently changing edge labels.  */
  unsigned old[64], fresh[64];
  int draw[64];
  for (int i = 0; i < 64; ++i)
    old[i] = 100 + i, draw[i] = 40;
  for (int shift = -8; shift <= 8; ++shift)
    for (int top = 0; top <= 2; ++top)
      for (int bottom = 62; bottom <= 64; ++bottom)
        {
          for (int i = 0; i < 64; ++i)
            fresh[i] = i >= top && i < bottom && i - shift >= top && i - shift < bottom
              ? old[i - shift] : 500 + i;
          struct emacs_terminal_scroll plan
            = emacs_plan_terminal_scroll (old, fresh, draw, 64);
          CHECK (plan.shift == shift && !plan.disjoint);
          if (shift)
            {
              CHECK (plan.top == top && plan.rows == bottom - top);
              CHECK (plan.saved == 40 * (plan.rows - (shift > 0 ? shift : -shift)));
              fresh[32] = 0;
              plan = emacs_plan_terminal_scroll (old, fresh, draw, 64);
              CHECK (!plan.shift && !plan.disjoint);
            }
        }
  for (int i = 0; i < 64; ++i)
    fresh[i] = 900 + i;
  CHECK (emacs_plan_terminal_scroll (old, fresh, draw, 64).disjoint);
  fresh[61] = old[18];
  CHECK (!emacs_plan_terminal_scroll (old, fresh, draw, 64).disjoint);

  for (int i = 0; i < 512; ++i)
    CHECK (relief (i & 3, (i >> 2) & 3, (i >> 4) & 3, (i >> 6) & 3, i & 256));
  CHECK (!emacs_plan_relief ((struct emacs_rect){0, 0, 2, 2},
                             (struct emacs_rect){1, 1, 0, 0}, true).count);

  /* Exhaust every combination of dirt and old/new continuation bits.
     A column is written iff its cluster changed or it bridges a cheap gap.  */
  for (unsigned pattern = 0; pattern < (1u << 14); ++pattern)
    {
      uint8_t flags[7];
      bool dirty[7];
      for (int i = 0; i < 7; ++i)
        {
          flags[i] = (pattern >> (2 * i)) & 3;
          dirty[i] = flags[i] & EMACS_CELL_DIRTY;
          if (i && (flags[i] & EMACS_CELL_CONTINUATION))
            dirty[i] |= dirty[i - 1];
        }
      for (int i = 6; i > 0; --i)
        if (flags[i] & EMACS_CELL_CONTINUATION)
          dirty[i - 1] |= dirty[i];
      for (size_t motion = 0; motion <= 3; ++motion)
        {
          struct emacs_terminal_damage plan = {0};
          emacs_extend_terminal_damage (&plan, flags, 7, motion);
          for (size_t split = 0; split <= 7; ++split)
            {
              struct emacs_terminal_damage parts = {0};
              emacs_extend_terminal_damage (&parts, flags, split, motion);
              emacs_extend_terminal_damage (&parts, flags + split, 7 - split, motion);
              CHECK (parts.count == plan.count && parts.columns == 7);
              for (size_t j = 0; j < plan.count; ++j)
                CHECK (parts.writes[j].start == plan.writes[j].start
                       && parts.writes[j].end == plan.writes[j].end);
            }
          bool covered[7] = {false};
          CHECK (plan.count <= 7);
          for (size_t j = 0; j < plan.count; ++j)
            {
              struct emacs_terminal_write run = plan.writes[j];
              CHECK (run.start < run.end && run.end <= 7);
              CHECK (!j || run.start > plan.writes[j - 1].end + motion);
              for (size_t k = run.start; k < run.end; ++k)
                covered[k] = true;
            }
          for (size_t i = 0; i < 7; ++i)
            {
              size_t a = i, b = i;
              while (a && !dirty[a - 1]) --a;
              while (b < 7 && !dirty[b]) ++b;
              CHECK (covered[i] == (dirty[i] || (a && b < 7 && b - a <= motion)));
            }
        }
    }
  uint8_t alternating[101] = {0};
  for (size_t i = 0; i < sizeof alternating; i += 2)
    alternating[i] = EMACS_CELL_DIRTY;
  struct emacs_terminal_damage full = {0};
  emacs_extend_terminal_damage (&full, alternating, sizeof alternating, 0);
  CHECK (full.count == EMACS_TERMINAL_WRITES);
  CHECK (full.writes[full.count - 1].start == 2 * (full.count - 1));
  CHECK (full.writes[full.count - 1].end == sizeof alternating);

  for (int quarters = 4; quarters <= 12; ++quarters)
    for (int offset = -128; offset <= 128; ++offset)
      {
        double scale = quarters / 4.0;
        struct emacs_glyph_phase p = emacs_glyph_phase_for (offset, scale);
        CHECK (p.phase < EMACS_GLYPH_PHASES);
        double error = p.pixel * 256 + (int) p.phase - offset * scale;
        CHECK (error > -0.5 && error <= 0.5);
      }
  int total_height = 0;
  for (int j = 0; j < 300; ++j)
    total_height += emacs_row_height (61.0 / 3, j);
  CHECK (total_height == 6100);
  CHECK (emacs_glyph_phase_for (-32, 2).pixel == -1);
  CHECK (emacs_glyph_phase_for (-32, 2).phase == 192);

  for (size_t cap = 0; cap <= 12; ++cap)
    for (size_t used = 0; used <= cap; ++used)
      for (int flags = 0; flags < 4; ++flags)
        for (int kind = EMACS_RUN_TEXT; kind <= EMACS_RUN_WIDGET; ++kind)
          for (int width = 0; width <= 16; ++width)
            {
              bool border = flags & 1, rtl = flags & 2;
              struct emacs_terminal_span span
                = emacs_plan_terminal_run (kind, width, used, cap, border, rtl);
              size_t slots = kind == EMACS_RUN_COMPOSITE && width == 0 ? 1
                             : kind >= EMACS_RUN_IMAGE ? 0 : width;
              size_t count = 0;
              while (count < slots && used + count + border < cap)
                ++count;
              CHECK (span.count == count);
              CHECK (span.offset == (rtl ? 0 : used));
              CHECK (span.move_count == (rtl && count ? used : 0));
              CHECK (span.padding == ((kind == EMACS_RUN_TEXT
                                       || kind == EMACS_RUN_COMPOSITE) && count > 1));
            }

  double remainder = 0;
  CHECK (emacs_tab_width (INT64_MAX, 8, 1, &remainder) == 1);
  CHECK (emacs_tab_width (INT64_MIN, 8, 1, &remainder) == 8);
  CHECK (emacs_tab_width (-9, 8, 1, &remainder) == 1);
  CHECK (emacs_tab_width (INT64_C (4294967298), 8, 1, &remainder) == 6);
  int x = 0;
  CHECK (emacs_grid_capacity (74, 7.45) == 9);
  CHECK (emacs_grid_capacity (75, 7.45) == 10);
  CHECK (emacs_grid_capacity (74, 7.44) == 10);
  for (int i = 0; i < 510; ++i)
    {
      int offset, next;
      int wide = emacs_grid_span (7.25, i, i + 2, &offset);
      int first = emacs_grid_span (7.25, i, i + 1, &next);
      CHECK (offset == next && offset >= -128 && offset <= 128);
      CHECK (wide == first + emacs_grid_span (7.25, i + 1, i + 2, &next));
      CHECK (emacs_grid_span (7.25, i, i, &next) == 0);
    }
  /* One third is inexact even in double.  Snapping the accumulated
     boundary must recover every complete group of three.  */
  for (int i = 1; i <= 30000; ++i)
    {
      x += emacs_cell_width (31.0 / 3, &remainder);
      CHECK (x == (31 * i + 1) / 3);
    }
  remainder = 0;
  x = 0;
  for (int i = 1; i <= 10000; ++i)
    {
      x += emacs_cell_width (7.2, &remainder);
      CHECK (x == (int) (7.2 * i + 0.5));
    }
  remainder = 0;
  x = 0;
  for (int i = 0; i < 7; ++i)
    x += emacs_cell_width (7.5, &remainder);
  CHECK (x == 53);
  x += emacs_tab_width (x, 8, 7.5, &remainder);
  CHECK (x == 60 && remainder == 0);
  CHECK (emacs_tab_width (60, 8, 7.5, &remainder) == 60);
  CHECK (emacs_tab_width (57, 8, 7.5, &remainder) == 63);
  CHECK (emacs_tab_width (0, 8, 6.8, &remainder) == 54);
  CHECK (emacs_cell_width (6.8, &remainder) == 7);

  struct emacs_run run = {
    .kind = EMACS_RUN_TEXT, .x = -0.25, .y = 2.5, .width = 10.5,
    .height = 12, .background_width = 13, .decorated = true,
    .clips = {{-10, 0, 30, 6}, {1, 9, 20, 12}}
  };
  struct emacs_scene scene = emacs_plan_run (&run);
  CHECK (sequence (scene, "BGD", 0));
  CHECK (scene.commands[0].width == 13 && scene.commands[1].width == 10.5);
  CHECK (scene.commands[2].x == -0.25 && scene.commands[2].y == 2.5);
  CHECK (scene.body_clips[0].x == -10 && scene.body_clips[1].height == 12);
  run.boxed = run.clip_overhang = true;
  scene = emacs_plan_run (&run);
  CHECK (sequence (scene, "BFGD", 2));
  CHECK (scene.body_clips[0].x == -0.25 && scene.body_clips[0].width == 10.5);
  CHECK (scene.body_clips[0].y == 2.5 && scene.body_clips[0].height == 3.5);
  CHECK (scene.body_clips[1].width == 9.25 && scene.body_clips[1].height == 5.5);
  CHECK (run.clips[1].width == 20);
  run.clips[1].x = 10.25;
  run.overlap = true;
  scene = emacs_plan_run (&run);
  CHECK (sequence (scene, "G", 0) && scene.suppress_background);
  CHECK (scene.body_clips[1].width == 0);
  run.overlap = run.boxed = false;
  run.kind = EMACS_RUN_COMPOSITE;
  run.continuation = true;
  scene = emacs_plan_run (&run);
  CHECK (sequence (scene, "GD", 0) && scene.suppress_background);
  run.continuation = false;
  CHECK (sequence (emacs_plan_run (&run), "BGD", 0));
  run.kind = EMACS_RUN_STRETCH;
  CHECK (sequence (emacs_plan_run (&run), "GD", 0));
  run.boxed = true;
  scene = emacs_plan_run (&run);
  CHECK (sequence (scene, "GFD", 0) && scene.commands[2].width == 13);
  run.kind = EMACS_RUN_GLYPHLESS;
  CHECK (sequence (emacs_plan_run (&run), "BGF", 0));
  run.kind = EMACS_RUN_IMAGE;
  CHECK (sequence (emacs_plan_run (&run), "GF", 0));
  run.kind = EMACS_RUN_WIDGET;
  CHECK (sequence (emacs_plan_run (&run), "GF", 0));

  for (int kind = EMACS_RUN_TEXT; kind <= EMACS_RUN_WIDGET; ++kind)
    for (unsigned flags = 0; flags < 32; ++flags)
      {
        run.kind = kind;
        run.boxed = flags & 1;
        run.overlap = flags & 2;
        run.continuation = flags & 4;
        run.decorated = flags & 8;
        run.clip_overhang = flags & 16;
        scene = emacs_plan_run (&run);
        CHECK (scene.count <= 4 && scene.body < scene.count);
        int glyphs = 0, boxes = 0;
        for (size_t i = 0; i < scene.count; ++i)
          {
            glyphs += scene.commands[i].op == EMACS_PAINT_GLYPHS;
            boxes += scene.commands[i].op == EMACS_PAINT_BOX;
            if (scene.commands[i].op == EMACS_PAINT_DECORATIONS)
              CHECK (i + 1 == scene.count && run.decorated && !run.overlap);
          }
        CHECK (glyphs == 1 && boxes == (run.boxed && !run.overlap));
      }
  return 0;
}
