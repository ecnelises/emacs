// SPDX-License-Identifier: GPL-3.0-or-later
#include "scene.h"

#include <algorithm>
#include <iterator>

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
