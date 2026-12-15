/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_SCENE_H
#define EMACS_CORE_SCENE_H

#include <stdbool.h>
#include <stddef.h>

/* One synchronous run.  No editor, font or graphics-context pointers
   cross this interface.  Coordinates are in logical display units.  */
enum emacs_run_kind
{
  EMACS_RUN_TEXT, EMACS_RUN_COMPOSITE, EMACS_RUN_GLYPHLESS,
  EMACS_RUN_STRETCH, EMACS_RUN_IMAGE, EMACS_RUN_WIDGET
};

struct emacs_rect
{
  double x, y, width, height;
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

#ifdef __cplusplus
extern "C"
#endif
struct emacs_scene emacs_plan_run (const struct emacs_run *run);
#endif
