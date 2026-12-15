/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "snapshot.h"

#include <string.h>

#define CHECK(expr) do { if (!(expr)) return __LINE__; } while (0)

int
main (void)
{
  const unsigned char text[] = {0, 0x7f, 0xc2, 0x80, 0xed, 0x9f, 0xbf,
                                0xee, 0x80, 0x80, 0xf4, 0x8f, 0xbf, 0xbf};
  unsigned char result[sizeof text];
  CHECK (emacs_snapshot_copy (NULL, 0, 0, NULL, 0, NULL, 0));
  for (size_t gap = 0; gap <= sizeof text; ++gap)
    {
      bool boundary = gap == sizeof text || (text[gap] & 0xc0) != 0x80;
      memset (result, 42, sizeof result);
      CHECK (emacs_snapshot_copy (result, sizeof result, 6, text, gap,
                                  text + gap, sizeof text - gap) == boundary);
      if (boundary)
        CHECK (!memcmp (result, text, sizeof result));
      else
        CHECK (result[0] == 42);
    }
  CHECK (!emacs_snapshot_copy (result, sizeof result, 5, text, sizeof text, NULL, 0));
  CHECK (!emacs_snapshot_copy (result, 1, 6, text, sizeof text, NULL, 0));
  const unsigned char invalid[][4] = {
    {0x80}, {0xc0, 0x80}, {0xc1, 0xbf}, {0xe0, 0x9f, 0xbf}, {0xed, 0xa0, 0x80},
    {0xf0, 0x8f, 0xbf, 0xbf}, {0xf4, 0x90, 0x80, 0x80}, {0xf5, 0x80, 0x80, 0x80},
    {0xf0, 0x90, 0x80, 0x40}
  };
  for (size_t i = 0; i < sizeof invalid / sizeof *invalid; ++i)
    for (size_t n = 1; n <= 4; ++n)
      CHECK (!emacs_snapshot_copy (result, n, 1, invalid[i], n, NULL, 0));
  /* Apply from right to left.  Inserts sharing an offset keep their
     original order after the batch has been committed.  */
  struct emacs_edit_plan plan = {5, 5};
  CHECK (emacs_plan_edit (&plan, 3, 5, text, sizeof text, 6, 9) == EMACS_EDIT_OK);
  CHECK (plan.boundary == 3 && plan.characters == 9);
  CHECK (emacs_plan_edit (&plan, 2, 4, NULL, 0, 0, 9) == EMACS_EDIT_RANGE);
  CHECK (emacs_plan_edit (&plan, 3, 2, NULL, 0, 0, 9) == EMACS_EDIT_RANGE);
  CHECK (emacs_plan_edit (&plan, 3, 3, text, 1, 1, 9) == EMACS_EDIT_OVERFLOW);
  CHECK (emacs_plan_edit (&plan, 1, 2, invalid[0], 1, 1, 9) == EMACS_EDIT_ENCODING);
  CHECK (plan.boundary == 3 && plan.characters == 9);
  CHECK (emacs_plan_edit (&plan, 1, 3, NULL, 0, 0, 9) == EMACS_EDIT_OK);
  CHECK (emacs_plan_edit (&plan, 1, 1, text, 1, 1, 9) == EMACS_EDIT_OK);
  CHECK (emacs_plan_edit (&plan, 1, 1, text, 1, 1, 9) == EMACS_EDIT_OK);
  CHECK (plan.boundary == 1 && plan.characters == 9);
  plan.characters = (size_t) -1;
  CHECK (emacs_plan_edit (&plan, 1, 1, text, 1, 1, (size_t) -1)
         == EMACS_EDIT_OVERFLOW);
  return 0;
}
