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
constexpr size_t block = EMACS_ROPE_BLOCK_BYTES;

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
  size_t end, character_end;
};
}

struct emacs_rope
{
  std::vector<Entry> index;
  size_t characters = 0, copied = 0;
  bool local = false;

  void append (const Leaf &leaf)
  {
    size_t start = index.empty () ? 0 : index.back ().end;
    characters += leaf.characters;
    index.push_back ({leaf, start + leaf.size, characters});
  }

  size_t allocation () const
  {
    return sizeof *this + index.capacity () * sizeof (Entry) + copied;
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
{
  return emacs_rope_recapture (previous, characters, left, left_size, right,
                               right_size, nullptr, 0, allocated);
}

// Translate a leaf start through edits in successive coordinate spaces.
// Even an incomplete history is safe: this only predicts where to compare.
static bool
relocate (size_t &pos, std::span<const emacs_rope_change> changes)
{
  for (const auto &change : changes)
    if (change.start <= pos)
      {
        if (pos - change.start < change.removed)
          return false;
        pos -= change.removed;
        if (change.inserted > SIZE_MAX - pos)
          return false;
        pos += change.inserted;
      }
  return true;
}

emacs_rope *
emacs_rope_recapture (const emacs_rope *previous, size_t characters,
                      const unsigned char *left, size_t left_size,
                      const unsigned char *right, size_t right_size,
                      const emacs_rope_change *changes, size_t change_count,
                      size_t *allocated)
try
  {
    *allocated = 0;
    if ((change_count && !changes) || (left_size && !left) || (right_size && !right)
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
    size_t interior_begin = prefix, interior_end = suffix;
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
    // Reuse interior leaves after ordinary editing and undo.  Only
    // accept disjoint hits and rebuild the text between them.
    for (size_t i = interior_begin; i < interior_end; ++i)
      {
        const auto &entry = previous->index[i];
        const auto &leaf = entry.leaf;
        size_t pos = entry.end - leaf.size;
        if (leaf.size < block / 4 || !relocate (pos, {changes, change_count})
            || pos < begin || pos > end || leaf.size > end - pos
            || !gap.matches (pos, leaf.bytes ()))
          continue;
        if (!result->fill (gap, begin, pos))
          return nullptr;
        result->append (leaf);
        begin = pos + leaf.size;
      }
    if (!result->fill (gap, begin, end))
      return nullptr;
    for (size_t i = suffix; i < count; ++i)
      result->append (previous->index[i].leaf);
    if (result->characters != characters)
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_splice (const emacs_rope *previous, size_t characters,
                   const unsigned char *left, size_t left_size,
                   const unsigned char *right, size_t right_size,
                   emacs_rope_change change, size_t *allocated)
try
  {
    *allocated = 0;
    if (!previous || (left_size && !left) || (right_size && !right)
        || right_size > SIZE_MAX - left_size
        || (right_size && (right[0] & 0xc0) == 0x80))
      return nullptr;
    const auto &entries = previous->index;
    size_t original = entries.empty () ? 0 : entries.back ().end;
    size_t total = left_size + right_size;
    if (change.start > original || change.removed > original - change.start
        || change.inserted > total || original - change.removed != total - change.inserted)
      return nullptr;

    // Include an adjacent leaf at an exact boundary to avoid accumulating
    // tiny leaves while typing.  Prefix entries retain both offsets.
    auto first = std::lower_bound (entries.begin (), entries.end (), change.start,
                                   [] (const Entry &e, size_t p) { return e.end < p; });
    auto last = std::upper_bound (first, entries.end (), change.start + change.removed,
                                  [] (size_t p, const Entry &e) { return p < e.end; });
    if (last != entries.end ())
      ++last;
    size_t begin = first == entries.begin () ? 0 : first[-1].end;
    size_t suffix = last == entries.end () ? 0 : original - last[-1].end;
    size_t end = total - suffix;
    auto result = std::make_unique<emacs_rope> ();
    result->local = true;
    result->index.reserve ((first - entries.begin ()) + (entries.end () - last)
                           + (end - begin) / block + 2);
    result->index.insert (result->index.end (), entries.begin (), first);
    if (first != entries.begin ())
      result->characters = first[-1].character_end;
    if (!result->fill ({{left, left_size}, {right, right_size}}, begin, end))
      return nullptr;
    for (; last != entries.end (); ++last)
      result->append (last->leaf);
    if (result->characters != characters)
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

bool
emacs_rope_local (const emacs_rope *rope)
{
  return rope->local;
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

namespace {
// One forward pass over the source.  Retain whole leaves between edits,
// and pack adjacent fragments together so dense edits do not produce
// one leaf per character.  The scratch buffer holds at most two blocks.
struct Editor
{
  const emacs_rope &source;
  emacs_rope &result;
  size_t slot = 0, character = 0, offset = 0;
  std::vector<unsigned char> pending;

  bool flush ()
  {
    if (!result.fill ({pending, {}}, 0, pending.size ()))
      return false;
    pending.clear ();
    return true;
  }

  bool write (Bytes bytes)
  {
    if (bytes.empty ())
      return true;
    if (bytes.size () > block)
      return flush () && result.fill ({bytes, {}}, 0, bytes.size ());
    pending.insert (pending.end (), bytes.begin (), bytes.end ());
    return pending.size () < block || flush ();
  }

  bool advance (size_t target, bool keep)
  {
    const auto &entries = source.index;
    if (!keep && character < target && entries[slot].character_end <= target)
      {
        // Skip even a large deletion without decoding its interior.
        auto next = std::upper_bound (entries.begin () + slot, entries.end (), target,
                                      [] (size_t pos, const Entry &e) {
                                        return pos < e.character_end;
                                      });
        slot = next - entries.begin ();
        character = entries[slot - 1].character_end;
        offset = 0;
      }
    while (character < target)
      {
        const auto &entry = entries[slot];
        const auto &leaf = entry.leaf;
        if (entry.character_end <= target)
          {
            if (keep && !offset && leaf.size >= block / 4)
              {
                if (!flush ())
                  return false;
                result.append (leaf);
              }
            else if (keep && !write (leaf.bytes ().subspan (offset)))
              return false;
            character = entry.character_end;
            ++slot;
            offset = 0;
          }
        else
          {
            // The source contains validated scalars.  Continue from the
            // previous endpoint when several edits occupy the same leaf.
            size_t begin = offset;
            if (leaf.characters == leaf.size)
              offset += target - character;
            else
              for (size_t i = character; i < target; ++i)
                {
                  unsigned char lead = leaf.data[offset];
                  offset += lead < 0x80 ? 1 : lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;
                }
            if (keep && !write (leaf.bytes ().subspan (begin, offset - begin)))
              return false;
            character = target;
          }
      }
    return true;
  }
};
}

emacs_rope *
emacs_rope_edit (const emacs_rope *source, const emacs_rope_edit_range *edits,
                 size_t count, size_t *allocated)
try
  {
    *allocated = 0;
    if (!source || (count && !edits))
      return nullptr;
    emacs_edit_plan plan {source->characters, source->characters};
    for (size_t i = count; i > 0; --i)
      {
        const auto &e = edits[i - 1];
        if (emacs_plan_edit (&plan, e.start, e.end, e.text, e.bytes,
                             e.characters, SIZE_MAX / 4) != EMACS_EDIT_OK)
          return nullptr;
      }
    auto root = std::make_unique<emacs_rope> ();
    root->index.reserve (std::min (source->index.size (),
                                   plan.characters / (block / 4) + 1));
    Editor editor {*source, *root, 0, 0, 0, {}};
    for (size_t i = 0; i < count; ++i)
      {
        const auto &e = edits[i];
        if (!editor.advance (e.start, true) || !editor.advance (e.end, false)
            || !editor.write ({e.text, e.bytes}))
          return nullptr;
      }
    if (!editor.advance (source->characters, true) || !editor.flush ()
        || root->characters != plan.characters)
      return nullptr;
    *allocated = root->allocation ();
    return root.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

bool
emacs_rope_matches (const emacs_rope *rope, size_t characters,
                    const unsigned char *left, size_t left_size,
                    const unsigned char *right, size_t right_size)
{
  if (!rope || characters != rope->characters || (left_size && !left)
      || (right_size && !right) || right_size > SIZE_MAX - left_size
      || (right_size && (right[0] & 0xc0) == 0x80))
    return false;
  size_t bytes = rope->index.empty () ? 0 : rope->index.back ().end;
  if (bytes != left_size + right_size)
    return false;
  Gap gap {{left, left_size}, {right, right_size}};
  for (const auto &entry : rope->index)
    if (!gap.matches (entry.end - entry.leaf.size, entry.leaf.bytes ()))
      return false;
  return true;
}
