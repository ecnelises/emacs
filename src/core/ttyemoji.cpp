// SPDX-License-Identifier: GPL-3.0-or-later
#include "ttyemoji.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <iterator>

namespace {
constexpr unsigned sequences[][EMACS_TTY_EMOJI_MAX] = {
#include "ttyemoji.inc"
};
static_assert (std::size (sequences) > 2000 && std::size (sequences) < 65536);

static_assert ([] {
  for (auto &row : sequences)
    if (!emacs_tty_emoji_base (row[0]) || row[1] < 0x2000)
      return false;
  return true;
} ());

struct prefix
{
  std::uint16_t begin, end;
  unsigned char length;
};

// Only allocate slots for pages containing an emoji base.  Derive both
// the contiguous suffix range and the lookahead bound from Unicode data.
constexpr auto index_by_base = [] {
  std::array<std::array<prefix, 256>, 32> pages {};
  std::array<unsigned char, 0x1100> directory {};
  unsigned used = 0;
  for (unsigned i = 0; i < std::size (sequences); ++i)
    {
      auto &row = sequences[i];
      auto &page = directory[row[0] >> 8];
      if (!page)
        page = ++used;
      auto &entry = pages[page][row[0] & 255];
      if (!entry.end)
        entry.begin = i;
      entry.end = i + 1;
      unsigned char n = 2;
      while (n < EMACS_TTY_EMOJI_MAX && row[n])
        ++n;
      entry.length = std::max (entry.length, n);
    }
  return [pages, directory] (unsigned c) -> prefix {
    return c > 0x10ffff ? prefix {} : pages[directory[c >> 8]][c & 255];
  };
} ();
}

unsigned
emacs_tty_emoji_limit (unsigned base)
{
  return index_by_base (base).length;
}

unsigned
emacs_tty_emoji_length (const unsigned *text, unsigned count)
{
  if (count < 2)
    return 0;
  auto index = index_by_base (text[0]);
  auto first = sequences + index.begin, last = sequences + index.end;
  unsigned matched = 0;
  for (unsigned i = 1; i < count && i < index.length && text[i]; ++i)
    {
      if (last - first == 1)
        {
          if ((*first)[i] != text[i])
            break;
        }
      else
        {
          auto range = std::ranges::equal_range (first, last, text[i], {},
                                                 [i] (auto &row) { return row[i]; });
          if (range.empty ())
            break;
          first = range.begin ();
          last = range.end ();
        }
      if (i + 1 == EMACS_TTY_EMOJI_MAX || !(*first)[i + 1])
        matched = i + 1;
    }
  return matched;
}
