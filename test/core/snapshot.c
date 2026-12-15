/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "snapshot.h"

#include <string.h>
#include <stdint.h>

#define CHECK(expr) do { if (!(expr)) return __LINE__; } while (0)

static bool
matches (const struct emacs_rope *rope, const unsigned char *text, size_t length)
{
  size_t n;
  for (size_t i = 0; i < length; )
    {
      const unsigned char *span = emacs_rope_span (rope, i, &n);
      if (!span || !n || n > length - i || memcmp (text + i, span, n))
        return false;
      i += n;
    }
  return !emacs_rope_span (rope, length, &n) && !n;
}

static int
versions (void)
{
  enum { size = 32768 * 8, pos = 100001 };
  static unsigned char original[size], changed[size + 4];
  for (size_t i = 0; i < size; ++i)
    original[i] = i % 127;
  memcpy (changed, original, pos);
  memcpy (changed + pos, "\xf0\x9f\x98\x80", 4);
  memcpy (changed + pos + 4, original + pos, size - pos);

  size_t allocated, n, m;
  struct emacs_rope *a = emacs_rope_capture (NULL, size, original, size,
                                             NULL, 0, &allocated);
  CHECK (a && allocated >= size && emacs_rope_copied (a) == size);
  struct emacs_rope *b = emacs_rope_capture (a, size + 1, changed, pos,
                                             changed + pos, size + 4 - pos, &allocated);
  CHECK (b && allocated < size / 2 && emacs_rope_copied (b) == 32768 + 4);
  CHECK (emacs_rope_span (a, 21, &n) == emacs_rope_span (b, 21, &m));
  CHECK (emacs_rope_span (a, size - 7, &n) == emacs_rope_span (b, size - 3, &m));
  CHECK (n == m && m == 7);
  CHECK (matches (a, original, size) && matches (b, changed, size + 4));
  CHECK (!emacs_rope_capture (b, size, changed, size + 4, NULL, 0, &allocated));
  CHECK (!emacs_rope_capture (b, size + 1, changed, pos + 1,
                              changed + pos + 1, size + 3 - pos, &allocated));
  emacs_rope_release (a);
  struct emacs_rope *c = emacs_rope_capture (b, size, original, 12,
                                             original + 12, size - 12, &allocated);
  CHECK (c && matches (b, changed, size + 4));
  emacs_rope_release (b);
  CHECK (matches (c, original, size));
  struct emacs_rope *d = emacs_rope_capture (c, 0, NULL, 0, NULL, 0, &allocated);
  CHECK (d && matches (d, NULL, 0));
  emacs_rope_release (d);
  emacs_rope_release (c);
  emacs_rope_release (NULL);
  return 0;
}

int
main (void)
{
  int failure = versions ();
  if (failure)
    return failure;
  size_t allocated;
  const unsigned char text[] = {0, 0x7f, 0xc2, 0x80, 0xed, 0x9f, 0xbf,
                                0xee, 0x80, 0x80, 0xf4, 0x8f, 0xbf, 0xbf};
  for (size_t gap = 0; gap <= sizeof text; ++gap)
    {
      bool boundary = gap == sizeof text || (text[gap] & 0xc0) != 0x80;
      struct emacs_rope *rope = emacs_rope_capture (NULL, 6, text, gap, text + gap,
                                                     sizeof text - gap, &allocated);
      CHECK ((rope != NULL) == boundary);
      if (rope)
        CHECK (matches (rope, text, sizeof text));
      emacs_rope_release (rope);
    }
  CHECK (!emacs_rope_capture (NULL, 5, text, sizeof text, NULL, 0, &allocated));
  CHECK (!emacs_rope_capture (NULL, 1, NULL, 1, NULL, 0, &allocated));
  const unsigned char invalid[][4] = {
    {0x80}, {0xc0, 0x80}, {0xc1, 0xbf}, {0xe0, 0x9f, 0xbf}, {0xed, 0xa0, 0x80},
    {0xf0, 0x8f, 0xbf, 0xbf}, {0xf4, 0x90, 0x80, 0x80}, {0xf5, 0x80, 0x80, 0x80},
    {0xf0, 0x90, 0x80, 0x40}
  };
  for (size_t i = 0; i < sizeof invalid / sizeof *invalid; ++i)
    for (size_t n = 1; n <= 4; ++n)
      {
        CHECK (!emacs_rope_capture (NULL, 1, invalid[i], n, NULL, 0, &allocated));
        CHECK (!allocated);
      }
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
