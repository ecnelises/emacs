// SPDX-License-Identifier: GPL-3.0-or-later
#include "newline.h"

#include <cstring>
#include <span>

emacs_line_scan
emacs_scan_lines (const unsigned char *data, size_t length, size_t limit)
{
  std::span bytes {data, length};
  size_t found = 0;
  while (!bytes.empty () && found < limit)
    {
      auto lf = static_cast<const unsigned char *> (
        std::memchr (bytes.data (), '\n', bytes.size ()));
      if (!lf)
        return {length, found};
      bytes = bytes.subspan (lf - bytes.data () + 1);
      ++found;
    }
  return {length - bytes.size (), found};
}
