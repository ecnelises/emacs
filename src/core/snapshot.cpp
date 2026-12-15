// SPDX-License-Identifier: GPL-3.0-or-later
#include "snapshot.h"

#include <cstring>
#include <span>

namespace {
// Emacs raw bytes, surrogate code points and characters above Unicode
// must never reach a UTF-8 consumer at the original character offsets.
bool
consume (std::span<const unsigned char> bytes, size_t &remaining)
{
  while (!bytes.empty ())
    {
      if (!remaining)
        return false;
      --remaining;
      unsigned char lead = bytes.front ();
      bytes = bytes.subspan (1);
      if (lead < 0x80)
        continue;
      if (lead < 0xc2 || lead > 0xf4)
        return false;
      size_t count = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
      if (bytes.size () < count)
        return false;
      unsigned char second = bytes.front ();
      if ((lead == 0xe0 && second < 0xa0)
          || (lead == 0xed && second >= 0xa0)
          || (lead == 0xf0 && second < 0x90)
          || (lead == 0xf4 && second >= 0x90))
        return false;
      for (unsigned char c : bytes.first (count))
        if ((c & 0xc0) != 0x80)
          return false;
      bytes = bytes.subspan (count);
    }
  return true;
}
}

bool
emacs_snapshot_copy (unsigned char *output, size_t capacity, size_t characters,
                     const unsigned char *left, size_t left_size,
                     const unsigned char *right, size_t right_size)
{
  if (left_size > capacity || right_size != capacity - left_size
      || (capacity && !output) || (left_size && !left) || (right_size && !right)
      || !consume ({left, left_size}, characters)
      || !consume ({right, right_size}, characters) || characters)
    return false;
  if (left_size)
    std::memcpy (output, left, left_size);
  if (right_size)
    std::memcpy (output + left_size, right, right_size);
  return true;
}

emacs_edit_status
emacs_plan_edit (emacs_edit_plan *plan, size_t start, size_t end,
                 const unsigned char *text, size_t bytes, size_t characters,
                 size_t limit)
{
  if (start > end || end > plan->boundary || plan->boundary > plan->characters)
    return EMACS_EDIT_RANGE;
  size_t kept = plan->characters - (end - start);
  if (kept > limit || characters > limit - kept)
    return EMACS_EDIT_OVERFLOW;
  size_t remaining = characters;
  if ((bytes && !text) || !consume ({text, bytes}, remaining) || remaining)
    return EMACS_EDIT_ENCODING;
  *plan = {start, kept + characters};
  return EMACS_EDIT_OK;
}
