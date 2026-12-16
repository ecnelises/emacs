// SPDX-License-Identifier: GPL-3.0-or-later
#include "buffer.hpp"
#include <algorithm>
#include <stdexcept>

namespace emacs::text {

std::optional<size_t>
TextStorage::byte_offset (size_t position) const
{
  size_t result;
  if (!emacs_rope_byte_offset (root.get (), position, &result))
    return std::nullopt;
  return result;
}

std::optional<size_t>
TextStorage::character_at_byte (size_t position) const
{
  size_t result;
  if (!emacs_rope_character_at_byte (root.get (), position, &result))
    return std::nullopt;
  return result;
}

std::optional<size_t>
TextStorage::utf16_offset (size_t position) const
{
  size_t result;
  if (!emacs_rope_utf16_offset (root.get (), position, &result))
    return std::nullopt;
  return result;
}

std::optional<size_t>
TextStorage::character_at_utf16 (size_t position) const
{
  size_t result;
  if (!emacs_rope_utf16_character (root.get (), position, &result))
    return std::nullopt;
  return result;
}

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
  auto first = byte_offset (begin), last = byte_offset (end);
  if (begin > end || !first || !last)
    throw std::out_of_range ("character range");
  std::string result (*last - *first, '\0');
  if (!emacs_rope_copy (root.get (), *first, *last,
                        reinterpret_cast<unsigned char *> (result.data ())))
    throw std::logic_error ("invalid rope range");
  return result;
}

void
Transaction::transpose (size_t a, size_t b, size_t c, size_t d)
{
  if (exchange)
    throw std::logic_error ("transaction already has a transposition");
  exchange = emacs_transposition {a, b, c, d};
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
  detach_markers ();
}

Result
Buffer::commit (const Transaction &tx, size_t limit)
{
  if (tx.base.version != head.version || tx.base.storage.root != head.storage.root)
    return Result::stale;
  // One exchange or a nonempty splice batch, never both.
  if ((tx.exchange && !tx.changes.empty ())
      || (!tx.exchange && tx.changes.empty ()))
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
  auto root = tx.exchange
    ? emacs_rope_transpose (head.storage.root.get (), *tx.exchange, &allocated)
    : emacs_rope_edit (head.storage.root.get (), edits.data (), edits.size (),
                       nullptr, &allocated);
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
  publish (next, edits, tx.exchange);
  return Result::committed;
}

std::shared_ptr<const Marker>
Buffer::track (size_t at, emacs_position_bias bias)
{
  if (at > head.storage.characters ())
    throw std::out_of_range ("marker offset");
  auto marker = std::shared_ptr<Marker> (new Marker (at, bias));
  if (markers.size () == markers.capacity ())
    std::erase_if (markers, [] (const auto &m) { return m.expired (); });
  markers.emplace_back (marker);
  return marker;
}

void
Buffer::detach_markers () noexcept
{
  for (auto &ref : markers)
    if (auto marker = ref.lock ())
      marker->offset.reset ();
  markers.clear ();
}

void
Buffer::publish (Snapshot next, std::span<const emacs_rope_edit_range> edits,
                 std::optional<emacs_transposition> exchange)
{
  std::erase_if (markers, [] (const auto &m) { return m.expired (); });
  // Perform all fallible work before changing a live position.  The
  // inverse also maps markers created after the original transaction.
  if (undo_limit)
    {
      Undo record {head.storage, {}, {}, {}};
      if (exchange)
        {
          auto [a, b, c, d] = *exchange;
          record.inverse = emacs_transposition {a, a + (d - c), d - (b - a), d};
        }
      record.changes.reserve (edits.size ());
      for (auto &e : edits)
        record.changes.push_back ({e.start, e.end - e.start, e.characters});
      // A pure insertion batch never collapses positions.
      auto first = std::find_if (edits.begin (), edits.end (),
                                 [] (auto &e) { return e.start != e.end; });
      if (first != edits.end ())
        for (auto &ref : markers)
          if (auto m = ref.lock ())
            {
              size_t at = *m->offset;
              for (auto it = first; it != edits.end () && it->start <= at; ++it)
                if (at <= it->end && it->start != it->end)
                  {
                    record.collapsed.push_back ({ref, at});
                    break;
                  }
            }
      history.push_back (std::move (record));
      if (history.size () > undo_limit)
        history.pop_front ();
    }
  // Coordinates refer to the original version.  Apply right to left,
  // exactly as the editor does when dispatching modification hooks.
  for (auto &ref : markers)
    if (auto m = ref.lock ())
      {
        if (exchange)
          m->offset = emacs_transpose_offset (*m->offset, *exchange);
        else
          for (auto it = edits.rbegin (); it != edits.rend (); ++it)
            m->offset = emacs_map_offset (*m->offset, it->start, it->end,
                                          it->characters, m->bias);
      }
  head = next;
}

bool
Buffer::undo ()
{
  if (history.empty ())
    return false;
  auto &record = history.back ();
  Snapshot previous (record.storage, next_version ());
  for (auto &ref : markers)
    if (auto m = ref.lock ())
      {
        if (record.inverse)
          m->offset = emacs_transpose_offset (*m->offset, *record.inverse);
        else
          for (auto &e : record.changes)
            m->offset = emacs_map_offset (*m->offset, e.start, e.start + e.inserted,
                                          e.removed, m->bias);
      }
  // An inverse edit cannot infer where a collapsed position came from.
  for (auto &saved : record.collapsed)
    if (auto m = saved.marker.lock ())
      m->offset = saved.offset;
  head = previous;
  history.pop_back ();
  return true;
}
}
