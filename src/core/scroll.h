/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_SCROLL_H
#define EMACS_CORE_SCROLL_H

#include <float.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>

/* One zero-initialized state per view.  No references to the input event
   or editor objects survive the dispatch.  */
struct emacs_scroll_state
{
  double x, y, scale, height;
  bool pixels, momentum, ended;
};

enum emacs_scroll_phase
{
  SCROLL_NONE, SCROLL_BEGIN, SCROLL_CHANGE, SCROLL_END, SCROLL_CANCEL
};

struct emacs_scroll_event
{
  double x, y, height, scale;
  enum emacs_scroll_phase phase;
  bool momentum, allow_momentum, pixels, accelerate;
};

enum emacs_scroll_kind
{
  SCROLL_SKIP, SCROLL_WHEEL, SCROLL_TOUCH_END
};

struct emacs_scroll_result
{
  enum emacs_scroll_kind kind;
  int lines;
  double x, y;
  bool horizontal, positive;
};

/* Line mode accumulates in device units.  Pixel mode accumulates after
   scaling because the pixel-scroll consumer rounds each delivered delta.
   Share this small reducer with the standalone Objective-C build.  */
static inline struct emacs_scroll_result
emacs_scroll_update (struct emacs_scroll_state *s, struct emacs_scroll_event e)
{
  struct emacs_scroll_result result = { SCROLL_SKIP, 0, 0, 0, false, false };
  if (e.phase == SCROLL_CANCEL || !isfinite (e.x) || !isfinite (e.y)
      || !isfinite (e.scale) || !isfinite (e.height) || e.height <= 0)
    {
      s->x = s->y = 0;
      s->momentum = s->ended = false;
      return result;
    }
  if (e.momentum && !e.allow_momentum)
    {
      if (!s->momentum)
        result.kind = SCROLL_TOUCH_END;
      s->momentum = e.phase != SCROLL_END;
      s->x = s->y = 0;
      return result;
    }

  /* A lift may be followed by momentum.  Preserve the remainder across
     that boundary only.  Phase-less devices also need a clean restart.  */
  if ((!e.momentum && (e.phase == SCROLL_BEGIN || s->momentum || s->ended))
      || e.pixels != s->pixels || e.scale != s->scale || e.height != s->height)
    s->x = s->y = 0;
  s->height = e.height;
  s->scale = e.scale;
  s->pixels = e.pixels;
  s->momentum = e.momentum;
  s->ended = e.phase == SCROLL_END;

  double factor = e.pixels ? fabs (e.scale) : 1;
  double x = s->x + e.x * factor, y = s->y + e.y * factor;
  bool horizontal = fabs (x) > fabs (y);
  double delta = horizontal ? x : y;
  double step = e.pixels ? 1 : e.height;
  /* Ten 0.1 pixel samples may sum to just under one pixel.  Snap
     roundoff at a step boundary before computing both outputs.  */
  double ratio = delta / step;
  double nearest = round (ratio);
  if (fabs (ratio - nearest) <= 8 * DBL_EPSILON)
    delta = nearest * step;
  double units = trunc (delta / step);
  if (!isfinite (units) || (e.momentum && s->ended))
    s->x = s->y = 0;
  else if (units == 0)
    {
      s->x = x;
      s->y = y;
    }
  else
    {
      double remainder = fmod (delta, step);
      s->x = horizontal ? remainder : 0;
      s->y = horizontal ? 0 : remainder;
    }
  if (!isfinite (units) || units == 0)
    return result;

  double distance = units * step;
  double pixels = e.pixels ? (e.scale < 0 ? -distance : distance)
    : distance * e.scale;
  if (!isfinite (pixels))
    return result;
  double lines = e.pixels ? trunc (fabs (delta) / factor / e.height)
    : fabs (units);
  result.kind = SCROLL_WHEEL;
  result.lines = lines >= INT_MAX ? INT_MAX : (int) lines;
  if (!e.accelerate && result.lines > 1)
    result.lines = 1;
  result.horizontal = horizontal;
  result.positive = delta > 0;
  result.x = horizontal ? pixels : 0;
  result.y = horizontal ? 0 : pixels;
  return result;
}
#endif
