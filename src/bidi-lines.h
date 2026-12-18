/* Paragraph boundaries in editor text.  */
/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_BIDI_LINES_H
#define EMACS_BIDI_LINES_H

#ifdef EMACS_CORE
# include "snapshot-history.h"
#endif
#include "text-reader.h"

/* Return the byte length of a blank suffix ending at LF or LIMIT,
   or -1 for a nonblank suffix.  The default paragraph start accepts
   a single form feed on its own line.  Separators and trailing space
   also allow form feeds interspersed with spaces and tabs.  */
static inline ptrdiff_t
bidi_blank_suffix (struct text_reader *reader, ptrdiff_t byte,
                   ptrdiff_t limit, bool start)
{
  ptrdiff_t first = byte;
  while (byte < limit)
    {
      const unsigned char *p = text_reader_at (reader, byte);
      ptrdiff_t stop = min (reader->end, limit);
      for (; byte < stop; byte++, p++)
        {
          if (*p == ' ' || *p == '\t' || (!start && *p == '\f'))
            continue;
          if (*p == '\n')
            return byte - first;
          if (start && *p == '\f' && byte == first
              && (byte + 1 == limit || *text_reader_at (reader, byte + 1) == '\n'))
            return 1;
          return -1;
        }
    }
  return byte - first;
}

/* If point precedes only horizontal whitespace and a newline, use the
   preceding nonblank character for the direction query.  Whitespace
   here is ASCII, so each skipped byte accounts for one character.  */
static inline void
bidi_previous_content (ptrdiff_t *pos, ptrdiff_t *byte)
{
  struct text_reader reader = storage_reader_for (current_buffer);
  ptrdiff_t length = bidi_blank_suffix (&reader, *byte, ZV_BYTE, false);
  if (length < 0 || *byte + length == ZV_BYTE)
    return;

  ptrdiff_t at = *byte;
  while (at > BEGV_BYTE)
    {
      const unsigned char *p = text_reader_at (&reader, at - 1) + 1;
      ptrdiff_t lower = max (BEGV_BYTE, reader.start);
      while (at > lower)
        {
          --p;
          if (*p != ' ' && *p != '\t' && *p != '\f' && *p != '\n')
            {
              *pos -= *byte - at + 1;
              text_reader_previous (&reader, &at);
              *byte = at;
              return;
            }
          --at;
        }
    }
  *byte = BEGV_BYTE;
  *pos = BEGV;
}

#endif
