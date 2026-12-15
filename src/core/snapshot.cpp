// SPDX-License-Identifier: GPL-3.0-or-later
#include "snapshot.h"

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <memory>
#include <vector>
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

namespace {
using Bytes = std::span<const unsigned char>;
constexpr size_t block = 32768;

// Borrow both gap-buffer spans only while the editor is stopped in capture.
struct Gap
{
  Bytes left, right;

  unsigned char at (size_t pos) const
  {
    return pos < left.size () ? left[pos] : right[pos - left.size ()];
  }

  // A run can cross the gap, including when the new gap moved into a
  // previously shared leaf.  The caller guarantees the full run fits.
  bool transfer (size_t pos, size_t size, auto op) const
  {
    size_t first = pos < left.size () ? std::min (size, left.size () - pos) : 0;
    if (first && !op (0, left.data () + pos, first))
      return false;
    return first == size || op (first, right.data () + (pos + first - left.size ()),
                                size - first);
  }

  bool matches (size_t pos, Bytes bytes) const
  {
    return transfer (pos, bytes.size (), [&] (size_t i, auto data, size_t n) {
      return std::memcmp (data, bytes.data () + i, n) == 0;
    });
  }
};

struct Leaf
{
  std::shared_ptr<const unsigned char[]> data;
  size_t size, characters;
  Bytes bytes () const { return {data.get (), size}; }
};

struct Entry
{
  Leaf leaf;
  size_t end;
};
}

struct emacs_rope
{
  std::vector<Entry> index;
  size_t characters = 0, copied = 0;

  void append (const Leaf &leaf)
  {
    size_t start = index.empty () ? 0 : index.back ().end;
    index.push_back ({leaf, start + leaf.size});
    characters += leaf.characters;
  }

  bool fill (Gap gap, size_t pos, size_t end)
  {
    while (pos < end)
      {
        // Balance the final two leaves to avoid a tiny tail.
        size_t remaining = end - pos;
        size_t n = remaining <= block ? remaining
                   : remaining < 2 * block ? remaining / 2 : block;
        if (n < remaining)
          {
            size_t boundary = n;
            while ((gap.at (pos + n) & 0xc0) == 0x80)
              {
                if (boundary - n == 3)
                  return false;
                --n;
              }
          }
        auto data = std::make_shared_for_overwrite<unsigned char[]> (n);
        gap.transfer (pos, n, [&] (size_t i, auto source, size_t count) {
          std::memcpy (data.get () + i, source, count);
          return true;
        });
        size_t unused = n;
        if (!consume ({data.get (), n}, unused))
          return false;
        append ({std::move (data), n, n - unused});
        copied += n;
        pos += n;
      }
    return true;
  }
};

emacs_rope *
emacs_rope_capture (const emacs_rope *previous, size_t characters,
                    const unsigned char *left, size_t left_size,
                    const unsigned char *right, size_t right_size,
                    size_t *allocated)
try
  {
    *allocated = 0;
    if ((left_size && !left) || (right_size && !right)
        || right_size > SIZE_MAX - left_size
        || (right_size && (right[0] & 0xc0) == 0x80))
      return nullptr;
    Gap gap {{left, left_size}, {right, right_size}};
    auto result = std::make_unique<emacs_rope> ();
    size_t begin = 0, end = left_size + right_size;
    size_t count = previous ? previous->index.size () : 0;
    size_t prefix = 0, suffix = count;
    // Compare exact bytes, since arbitrary editor changes may have
    // occurred between captures.  Match the suffix from its new end.
    while (prefix < count)
      {
        const auto &leaf = previous->index[prefix].leaf;
        if (leaf.size > end - begin || !gap.matches (begin, leaf.bytes ()))
          break;
        begin += leaf.size;
        ++prefix;
      }
    while (suffix > prefix)
      {
        const auto &leaf = previous->index[suffix - 1].leaf;
        if (leaf.size > end - begin || !gap.matches (end - leaf.size, leaf.bytes ()))
          break;
        end -= leaf.size;
        --suffix;
      }
    // Merge small edits at existing boundaries with an adjacent leaf.
    if (end > begin && end - begin < block / 2)
      {
        if (prefix)
          begin -= previous->index[--prefix].leaf.size;
        else if (suffix < count)
          end += previous->index[suffix++].leaf.size;
      }
    result->index.reserve (prefix + (count - suffix) + (end - begin) / block + 2);
    for (size_t i = 0; i < prefix; ++i)
      result->append (previous->index[i].leaf);
    if (!result->fill (gap, begin, end))
      return nullptr;
    for (size_t i = suffix; i < count; ++i)
      result->append (previous->index[i].leaf);
    if (result->characters != characters)
      return nullptr;
    *allocated = sizeof (emacs_rope) + result->index.capacity () * sizeof (Entry)
                 + result->copied;
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

void
emacs_rope_release (emacs_rope *rope)
{
  delete rope;
}

size_t
emacs_rope_copied (const emacs_rope *rope)
{
  return rope->copied;
}

const unsigned char *
emacs_rope_span (const emacs_rope *rope, size_t offset, size_t *available)
{
  auto it = std::upper_bound (rope->index.begin (), rope->index.end (), offset,
                              [] (size_t byte, const Entry &e) { return byte < e.end; });
  if (it == rope->index.end ())
    {
      *available = 0;
      return nullptr;
    }
  *available = it->end - offset;
  return it->leaf.data.get () + (it->leaf.size - *available);
}
