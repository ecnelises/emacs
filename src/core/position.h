/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_POSITION_H
#define EMACS_CORE_POSITION_H

#include <stddef.h>

/* Express both the offset and the replacement in the same unit.  The
   C editor tracks characters and bytes.  Rope markers need only scalars.
   START and END address the original text, INSERTED is the new length.
   The caller validates the edit and the resulting document size.  */
enum emacs_position_bias
{
  EMACS_POSITION_BEFORE,
  EMACS_POSITION_AFTER,
  /* Point follows an insertion and moves to the end of a replacement
     when it was strictly inside the replaced text.  */
  EMACS_POSITION_POINT
};

static inline size_t
emacs_map_offset (size_t offset, size_t start, size_t end, size_t inserted,
                  enum emacs_position_bias bias)
{
  if (offset < start)
    return offset;
  if (offset == start)
    return start == end && bias != EMACS_POSITION_BEFORE
      ? start + inserted : start;
  if (offset < end)
    return bias == EMACS_POSITION_POINT ? start + inserted : start;
  return offset - (end - start) + inserted;
}

/* Exchange [a,b) with [c,d), carrying positions with the text.
   All four boundaries and the offset must use the same unit.  */
struct emacs_transposition
{
  size_t a, b, c, d;
};

static inline size_t
emacs_transpose_offset (size_t offset, struct emacs_transposition t)
{
  if (offset < t.a || offset >= t.d)
    return offset;
  if (offset < t.b)
    return offset + (t.d - t.b);
  if (offset < t.c)
    return offset - (t.b - t.a) + (t.d - t.c);
  return offset - (t.c - t.a);
}

#endif
