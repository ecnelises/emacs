/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "utf16.h"

int
main (void)
{
  /* NUL, raw byte, BMP, first supplementary, emoji, last Unicode,
     then two non-Unicode characters.  Split only at character boundaries.  */
  const unsigned char text[] = {
    0, 0xc0, 0x80, 0xe4, 0xb8, 0xad, 0xf0, 0x90, 0x80, 0x80,
    0xf0, 0x9f, 0x98, 0x80, 0xf4, 0x8f, 0xbf, 0xbf,
    0xf4, 0x90, 0x80, 0x80, 0xf8, 0x88, 0x80, 0x80, 0x80
  };
  const size_t offsets[] = { 0, 1, 3, 6, 10, 14, 18, 22, sizeof text };
  const size_t extra[] = { 0, 0, 0, 0, 1, 2, 3, 3, 3 };
  for (size_t end = 0; end < sizeof offsets / sizeof *offsets; ++end)
    for (size_t start = 0; start <= end; ++start)
      if (emacs_utf16_extra (text + offsets[start], offsets[end] - offsets[start])
          != extra[end] - extra[start])
        return 1;
  return 0;
}
