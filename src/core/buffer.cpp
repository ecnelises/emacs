// SPDX-License-Identifier: GPL-3.0-or-later
#include "buffer.hpp"
#include <algorithm>
#include <stdexcept>

namespace emacs::text {

std::span<const unsigned char>
TextStorage::span (size_t offset) const
{
  if (offset > bytes ())
    throw std::out_of_range ("byte offset");
  size_t count;
  auto data = emacs_rope_span (root.get (), offset, &count);
  return {data, count};
}

TextStorage
TextStorage::slice (size_t begin, size_t end) const
{
  size_t allocated;
  auto part = emacs_rope_slice (root.get (), begin, end, &allocated);
  if (!part)
    {
      if (allocated == SIZE_MAX)
        throw std::bad_alloc ();
      throw std::out_of_range ("character range");
    }
  return TextStorage (part);
}

std::string
TextStorage::read (size_t begin, size_t end) const
{
  size_t first, last;
  if (begin > end || !emacs_rope_byte_offset (root.get (), begin, &first)
      || !emacs_rope_byte_offset (root.get (), end, &last))
    throw std::out_of_range ("character range");
  std::string result (last - first, '\0');
  if (!emacs_rope_copy (root.get (), first, last,
                        reinterpret_cast<unsigned char *> (result.data ())))
    throw std::logic_error ("invalid rope range");
  return result;
}

void
Transaction::replace (size_t start, size_t end, std::string_view text)
{
  changes.push_back ({start, end, std::string (text)});
}

TextStorage
Buffer::capture (std::string_view text)
{
  size_t allocated;
  auto root = emacs_rope_from_utf8 (
    reinterpret_cast<const unsigned char *> (text.data ()), text.size (), &allocated);
  if (!root)
    {
      if (allocated == SIZE_MAX)
        throw std::bad_alloc ();
      throw std::invalid_argument ("invalid UTF-8");
    }
  return TextStorage (root);
}

Buffer::Buffer (std::string_view text, size_t depth)
  : head (capture (text), 1), undo_limit (depth)
{}

std::uint64_t
Buffer::next_version () const
{
  if (head.version == UINT64_MAX)
    throw std::overflow_error ("buffer revision exhausted");
  return head.version + 1;
}

void
Buffer::reset (std::string_view text)
{
  head = Snapshot (capture (text), next_version ());
  history.clear ();
}

Result
Buffer::commit (const Transaction &tx, size_t limit)
{
  if (tx.base.version != head.version || tx.base.storage.root != head.storage.root)
    return Result::stale;
  if (tx.changes.empty ())
    return Result::invalid;
  std::vector<emacs_rope_edit_range> edits;
  edits.reserve (tx.changes.size ());
  for (const auto &[a, b, s] : tx.changes)
    {
      auto data = reinterpret_cast<const unsigned char *> (s.data ());
      size_t chars = std::count_if (s.begin (), s.end (),
                                   [] (unsigned char c) { return (c & 0xc0) != 0x80; });
      edits.push_back ({a, b, data, s.size (), chars});
    }
  size_t allocated;
  auto root = emacs_rope_edit (head.storage.root.get (), edits.data (),
                               edits.size (), &allocated);
  if (!root)
    {
      if (allocated == SIZE_MAX)
        throw std::bad_alloc ();
      return Result::invalid;
    }
  TextStorage storage (root);
  Snapshot next (storage, next_version ());
  if (next.storage.bytes () > limit)
    return Result::too_large;
  if (undo_limit)
    {
      history.push_back (head.storage);
      if (history.size () > undo_limit)
        history.pop_front ();
    }
  head = next;
  return Result::committed;
}

bool
Buffer::undo ()
{
  if (history.empty ())
    return false;
  head = Snapshot (history.back (), next_version ());
  history.pop_back ();
  return true;
}
}
