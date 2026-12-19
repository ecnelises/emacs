/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_SCENE_H
#define EMACS_CORE_SCENE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* One synchronous run.  No editor, font or graphics-context pointers
   cross this interface.  Coordinates are in logical display units.  */
enum emacs_run_kind
{
  EMACS_RUN_TEXT, EMACS_RUN_COMPOSITE, EMACS_RUN_GLYPHLESS,
  EMACS_RUN_STRETCH, EMACS_RUN_IMAGE, EMACS_RUN_WIDGET
};

/* Wide text and compositions occupy one slot per column.  Only their
   leading slot emits bytes.  Preserve a zero-width composition's
   payload in one slot for the terminal encoder.  */
struct emacs_terminal_span
{
  size_t offset, count, move_count;
  bool padding;
};

static inline struct emacs_terminal_span
emacs_plan_terminal_run (enum emacs_run_kind kind, int width,
                         size_t used, size_t capacity,
                         bool reserve_border, bool reversed)
{
  if (reserve_border && capacity)
    --capacity;
  size_t available = capacity > used ? capacity - used : 0;
  size_t slots = 0;
  if (kind == EMACS_RUN_COMPOSITE)
    slots = width > 0 ? width : 1;
  else if (width > 0 && (kind == EMACS_RUN_TEXT || kind == EMACS_RUN_STRETCH
                         || kind == EMACS_RUN_GLYPHLESS))
    slots = width;
  if (slots > available)
    slots = available;
  struct emacs_terminal_span span = {
    reversed ? 0 : used, slots, reversed && slots ? used : 0,
    (kind == EMACS_RUN_TEXT || kind == EMACS_RUN_COMPOSITE) && slots > 1
  };
  return span;
}

struct emacs_rect
{
  double x, y, width, height;
};

/* Non-overlapping opaque parts of a bevel in logical coordinates.
   Equal inner and outer edges denote open sides.  */
enum emacs_relief_ink { EMACS_RELIEF_CLEAR, EMACS_RELIEF_DARK, EMACS_RELIEF_LIGHT };
struct emacs_relief_part
{
  struct emacs_rect rect;
  enum emacs_relief_ink ink;
};
struct emacs_relief
{
  struct emacs_relief_part parts[12];
  size_t count;
};

struct emacs_run
{
  enum emacs_run_kind kind;
  double x, y, width, height, background_width;
  bool boxed, overlap, continuation, decorated, clip_overhang;
  struct emacs_rect clips[2];
};

enum emacs_paint_op
{
  EMACS_PAINT_BACKGROUND, EMACS_PAINT_BOX, EMACS_PAINT_GLYPHS,
  EMACS_PAINT_DECORATIONS
};

struct emacs_paint
{
  enum emacs_paint_op op;
  double x, y, width, height;
};

/* A boxed text run starts with background and box under the original
   clip.  The remaining commands may be clipped to the run itself.  */
struct emacs_scene
{
  struct emacs_paint commands[4];
  size_t count, body;
  struct emacs_rect body_clips[2];
  bool suppress_background;
};

/* Continuations join a column to its predecessor in either matrix.  */
enum { EMACS_CELL_DIRTY = 1, EMACS_CELL_CONTINUATION = 2,
       EMACS_TERMINAL_WRITES = 16 };
struct emacs_terminal_write { size_t start, end; };
struct emacs_terminal_damage
{
  struct emacs_terminal_write writes[EMACS_TERMINAL_WRITES];
  size_t count, columns, cluster_start;
  bool cluster_dirty;
};

#ifdef __cplusplus
extern "C" {
#endif
/* A positive shift inserts blank rows at TOP.  ROWS includes the
   newly exposed lines but excludes changing edge labels.  Saved is the net
   number of columns avoided before paying terminal control costs.
   Disjoint proves no row can be reused.  Otherwise zero shift requests
   general planning.  */
struct emacs_terminal_scroll
{
  int shift, top, rows;
  int64_t saved;
  bool disjoint;
};
struct emacs_terminal_scroll emacs_plan_terminal_scroll (
  const unsigned *before, const unsigned *after, const int *draw, int rows);

/* The caller supplies ROWS + 1 entries.  Read the result backwards
   from STEPS[ROWS], following PREV to zero.  For a nonzero SHIFT move
   [PREV, current) within itself.  Negative draw costs protect a row.  */
struct emacs_terminal_step
{
  int prev, shift;
  int64_t gain;
  /* Private planner scratch, indexed by prefix, distance or bucket.  */
  int64_t total, changed;
  int recent[2], last[2], start[2];
};
struct emacs_terminal_move_cost
{
  int64_t first, next;
};
void emacs_plan_terminal_moves (const unsigned *before, const unsigned *after,
                                const int *draw, int rows,
                                struct emacs_terminal_move_cost insert,
                                struct emacs_terminal_move_cost remove,
                                struct emacs_terminal_step *steps);

/* Append consecutive cells to a zero-initialized plan.  A cluster may
   straddle calls.  Merge gaps costing at most MOTION columns.  */
void emacs_extend_terminal_damage (struct emacs_terminal_damage *plan,
                                   const uint8_t *cells, size_t columns,
                                   size_t motion);
struct emacs_relief emacs_plan_relief (struct emacs_rect outer,
                                       struct emacs_rect inner, bool raised);
struct emacs_scene emacs_plan_run (const struct emacs_run *run);

/* Round boundaries, carrying the signed remainder between adjacent
   cells.  For a tab, X is relative to the logical line origin.
   ADVANCE is at least one logical pixel.  */
int emacs_row_height (double height, int row);
int emacs_grid_capacity (int pixels, double advance);
int emacs_grid_span (double advance, int start, int end, int *offset);
int emacs_cell_width (double advance, double *remainder);
int emacs_tab_width (int64_t x, int columns, double advance, double *remainder);

enum { EMACS_GLYPH_PHASES = 256 };

/* Split an origin offset in 1/256 logical pixels into an integer
   backing pixel and a phase in [0, 255].  Negative offsets borrow a
   pixel so the phase can index the raster cache.  */
struct emacs_glyph_phase
{
  int pixel;
  unsigned phase;
};
struct emacs_glyph_phase emacs_glyph_phase_for (int offset, double scale);
#ifdef __cplusplus
}
#endif
#endif
