/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "newline.h"
#include <stdio.h>

/* Compare against a byte-at-a-time reference, splitting at every possible
   gap.  The C caller also checks the ABI of the C++ implementation.  */
int
main (void)
{
  unsigned char data[10];
  for (size_t len = 0; len <= sizeof data; ++len)
    for (unsigned mask = 0; mask < (1u << len); ++mask)
      {
        for (size_t i = 0; i < len; ++i)
          data[i] = mask & (1u << i) ? '\n' : i % 2 ? 0 : 0xff;
        for (size_t limit = 0; limit <= len + 1; ++limit)
          {
            size_t end = 0, found = 0;
            while (end < len && found < limit)
              found += data[end++] == '\n';
            for (size_t gap = 0; gap <= len; ++gap)
              {
                struct emacs_line_scan a = emacs_scan_lines (data, gap, limit);
                if (a.consumed > gap || a.found > limit)
                  return 1;
                struct emacs_line_scan b
                  = emacs_scan_lines (data + gap, len - gap, limit - a.found);
                if (a.consumed + b.consumed != end || a.found + b.found != found)
                  {
                    fprintf (stderr, "len=%zu mask=%u limit=%zu gap=%zu\n",
                             len, mask, limit, gap);
                    return 1;
                  }
              }
          }
      }
  return 0;
}
