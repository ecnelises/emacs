// SPDX-License-Identifier: GPL-3.0-or-later
#include "scroll.h"
#include <cstdlib>
#include <cstdio>
#include <initializer_list>

#define CHECK(expr) check ((expr), #expr, __LINE__)

static void
check (bool ok, const char *expression, int line)
{
  if (!ok)
    {
      std::fprintf (stderr, "%d: %s\n", line, expression);
      std::abort ();
    }
}

int
main ()
{
  emacs_scroll_state first {}, second {};
  emacs_scroll_event e {0, .25, 10, 1, SCROLL_CHANGE, false, true, false, true};
  auto move = [&] { return emacs_scroll_update (&first, e); };
  for (int i = 1; i < 40; ++i)
    CHECK (move ().kind == SCROLL_SKIP);
  CHECK (emacs_scroll_update (&second, e).kind == SCROLL_SKIP);
  auto r = move ();
  CHECK (r.kind == SCROLL_WHEEL && r.lines == 1 && r.y == 10 && r.positive);
  CHECK (second.y == .25 && first.y == 0);

  e.y = -29.5;
  e.x = 7;
  r = move ();
  CHECK (!r.horizontal && !r.positive && r.lines == 2 && r.y == -20);
  CHECK (first.y == -9.5 && first.x == 0);
  e.x = 0;
  e.y = 1;
  CHECK (move ().kind == SCROLL_SKIP && first.y == -8.5);
  e.phase = SCROLL_END;
  e.y = 0;
  CHECK (move ().kind == SCROLL_SKIP);
  e.phase = SCROLL_BEGIN;
  e.momentum = true;
  e.y = -1.5;
  CHECK (move ().y == -10);
  e.phase = SCROLL_END;
  e.y = 19;
  CHECK (move ().y == 10 && first.y == 0);
  e.momentum = false;
  e.phase = SCROLL_NONE;
  e.y = 9;
  CHECK (move ().kind == SCROLL_SKIP);
  e.phase = SCROLL_BEGIN;
  CHECK (move ().kind == SCROLL_SKIP);
  e.phase = SCROLL_CANCEL;
  CHECK (move ().kind == SCROLL_SKIP && first.y == 0);

  e = {-.25, 0, 10, .5, SCROLL_NONE, false, true, true, true};
  for (int i = 1; i < 8; ++i)
    CHECK (move ().kind == SCROLL_SKIP);
  r = move ();
  CHECK (r.horizontal && !r.positive && r.x == -1 && r.lines == 0);
  e.x = 61.5;
  e.accelerate = false;
  r = move ();
  CHECK (r.x == 30 && r.lines == 1 && first.x == .75);
  e.allow_momentum = false;
  e.momentum = true;
  e.phase = SCROLL_BEGIN;
  CHECK (move ().kind == SCROLL_TOUCH_END);
  e.phase = SCROLL_CHANGE;
  CHECK (move ().kind == SCROLL_SKIP && first.x == 0);
  e.phase = SCROLL_END;
  CHECK (move ().kind == SCROLL_SKIP);
  e.momentum = false;
  e.phase = SCROLL_BEGIN;
  e.x = 0;
  CHECK (move ().kind == SCROLL_SKIP);
  e.height = 0;
  e.y = 1;
  CHECK (move ().kind == SCROLL_SKIP);
  e.height = 1;
  e.scale = INFINITY;
  CHECK (move ().kind == SCROLL_SKIP);
  e.scale = 1;
  e.y = NAN;
  CHECK (move ().kind == SCROLL_SKIP);
  e.y = 1e100;
  e.accelerate = true;
  CHECK (move ().lines == INT_MAX);

  first = {};
  e = {0, -1, 10, .1, SCROLL_CHANGE, false, true, true, true};
  for (int i = 0; i < 9; ++i)
    CHECK (move ().kind == SCROLL_SKIP);
  CHECK (move ().y == -1 && first.y == 0);
  e.scale = .75;
  CHECK (move ().kind == SCROLL_SKIP);
  e.scale = .5;
  CHECK (move ().kind == SCROLL_SKIP && first.y == -.5);
  e.pixels = false;
  e.y = -9.5;
  CHECK (move ().kind == SCROLL_SKIP && first.y == -9.5);
  e.height = 5;
  e.y = 0;
  CHECK (move ().kind == SCROLL_SKIP && first.y == 0);

  // Every packetization of the same movement preserves the signed sum.
  for (bool pixels : {false, true})
    {
      first = {};
      e = {0, 0, 13, .5, SCROLL_CHANGE, false, true, pixels, true};
      double total = 0, sent = 0;
      for (int i = 0; i < 100000; ++i)
        {
          e.y = ((i * 113) % 599 - 297) / 16.0;
          total += e.y * e.scale;
          auto event = move ();
          sent += event.y;
          CHECK (total == sent + first.y * (pixels ? 1 : e.scale));
          CHECK (fabs (first.y) < (pixels ? 1 : e.height));
        }
    }
}
