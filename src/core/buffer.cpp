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
  return commit_from (nullptr, tx, limit);
}

Result
Buffer::commit_from (emacs_view *writer, const Transaction &tx, size_t limit)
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
  publish (writer, next, edits, tx.exchange);
  return Result::committed;
}

std::shared_ptr<const Marker>
Buffer::track (size_t at, emacs_position_bias bias)
{
  return make_marker (at, bias);
}

std::shared_ptr<Marker>
Buffer::make_marker (size_t at, emacs_position_bias bias)
{
  auto byte = head.storage.byte_offset (at);
  if (!byte)
    throw std::out_of_range ("marker offset");
  auto marker = std::shared_ptr<Marker> (new Marker (&markers, at, *byte, bias));
  marker->self = marker;
  return marker;
}

View::View (Buffer &buffer)
  : owner (&buffer), state {},
    point (buffer.make_marker (0, EMACS_POSITION_BEFORE)),
    begin (buffer.make_marker (0, EMACS_POSITION_BEFORE)),
    end (buffer.make_marker (buffer.head.text ().characters (), EMACS_POSITION_AFTER))
{
  state.end = end->local;
  emacs_view_bind (&state, point.get (), begin.get (), end.get ());
}

void
View::require_live () const
{
  if (!live ())
    throw std::logic_error ("detached buffer view");
}

void
View::move (size_t at)
{
  require_live ();
  if (at < size_t (state.begin.charpos) || at > size_t (state.end.charpos))
    throw std::out_of_range ("point outside accessible text");
  point->manual_revision = owner->head.revision ();
  state.point = {ptrdiff_t (at), ptrdiff_t (*owner->head.text ().byte_offset (at))};
}

void
View::narrow (size_t first, size_t last)
{
  require_live ();
  auto &text = owner->head.text ();
  auto a = text.byte_offset (first), b = text.byte_offset (last);
  if (!a || !b)
    throw std::out_of_range ("restriction outside document");
  begin->manual_revision = end->manual_revision = owner->head.revision ();
  auto previous = state.point.charpos;
  emacs_view_restrict (&state, {ptrdiff_t (first), ptrdiff_t (*a)},
                       {ptrdiff_t (last), ptrdiff_t (*b)});
  if (previous != state.point.charpos)
    point->manual_revision = owner->head.revision ();
}

void
View::widen ()
{
  require_live ();
  narrow (0, owner->head.text ().characters ());
}

TextStorage
View::text () const
{
  require_live ();
  return owner->head.text ().slice (state.begin.charpos, state.end.charpos);
}

Result
View::commit (const Transaction &tx, size_t limit)
{
  if (!live () || tx.base.revision () != owner->head.revision ())
    return Result::stale;
  auto outside = [&] (size_t a, size_t b) {
    return a < size_t (state.begin.charpos) || b > size_t (state.end.charpos);
  };
  if (tx.exchange && outside (tx.exchange->a, tx.exchange->d))
    return Result::invalid;
  for (const auto &edit : tx.changes)
    if (outside (edit.start, edit.end))
      return Result::invalid;
  return owner->commit_from (&state, tx, limit);
}

void
Buffer::detach_markers () noexcept
{
  while (markers)
    {
      auto *marker = static_cast<Marker *> (markers);
      emacs_marker_unlink (&markers, marker);
      marker->chain = nullptr;
    }
}

// All bounds have been validated against the original storage.
// Applying a batch right to left (undo left to right) leaves both
// coordinates of each remaining start equal to their original values.
static void
relocate (emacs_marker *markers, emacs_view *writer, const TextStorage &original,
          size_t start, size_t end, size_t chars, size_t bytes, bool inverse)
{
  size_t first = *original.byte_offset (start);
  size_t last = start == end ? first : *original.byte_offset (end);
  if (inverse)
    emacs_markers_replace (markers, nullptr, start, first, start + chars, first + bytes,
                           end - start, last - first, false);
  else
    {
      if (writer)
        emacs_view_replace (writer, {ptrdiff_t (start), ptrdiff_t (first)},
                            {ptrdiff_t (end), ptrdiff_t (last)},
                            {ptrdiff_t (chars), ptrdiff_t (bytes)}, EMACS_POSITION_POINT);
      emacs_markers_replace (markers, writer, start, first, end, last, chars, bytes, false);
    }
}

static void
exchange_positions (emacs_marker *markers, const TextStorage &text,
                    emacs_transposition t)
{
  emacs_markers_transpose (markers, nullptr, t,
                           {*text.byte_offset (t.a), *text.byte_offset (t.b),
                            *text.byte_offset (t.c), *text.byte_offset (t.d)});
}

void
Buffer::publish (emacs_view *writer, Snapshot next, std::span<const emacs_rope_edit_range> edits,
                 std::optional<emacs_transposition> exchange)
{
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
        record.changes.push_back ({e.start, e.end - e.start, e.characters, e.bytes});
      // A pure insertion batch never collapses positions.
      auto first = std::find_if (edits.begin (), edits.end (),
                                 [] (auto &e) { return e.start != e.end; });
      if (exchange || first != edits.end ())
        for (auto *m = markers; m; m = m->next)
          {
            // Clipping a view after a transposition can lose its old point.
            if (exchange && m->anchor == EMACS_LOCAL)
              continue;
            auto *pos = emacs_marker_at (m);
            size_t at = pos->charpos;
            bool save = exchange.has_value ();
            for (auto it = first; it != edits.end () && it->start <= at; ++it)
              if (at <= it->end && it->start != it->end)
                {
                  save = true;
                  break;
                }
            if (save)
              {
                auto *marker = static_cast<Marker *> (m);
                record.collapsed.push_back ({marker->self, *pos, marker->manual_revision});
              }
          }
      history.push_back (std::move (record));
      if (history.size () > undo_limit)
        history.pop_front ();
    }
  // Coordinates refer to the original version.  Apply right to left,
  // exactly as the editor does when dispatching modification hooks.
  if (markers && exchange)
    exchange_positions (markers, head.storage, *exchange);
  else if (markers)
    for (auto it = edits.rbegin (); it != edits.rend (); ++it)
      relocate (markers, writer, head.storage, it->start, it->end,
                it->characters, it->bytes, false);
  head = next;
}

bool
Buffer::undo ()
{
  if (history.empty ())
    return false;
  auto &record = history.back ();
  Snapshot previous (record.storage, next_version ());
  if (markers && record.inverse)
    exchange_positions (markers, head.storage, *record.inverse);
  else if (markers)
    for (auto &e : record.changes)
      relocate (markers, nullptr, record.storage, e.start, e.start + e.removed,
                e.inserted, e.inserted_bytes, true);
  // An inverse edit cannot infer where a collapsed position came from.
  for (auto &saved : record.collapsed)
    if (auto m = saved.marker.lock (); m && m->manual_revision == saved.manual_revision)
      *emacs_marker_at (m.get ()) = saved.position;
  // A user may have moved point or changed a restriction since the edit.
  if (!record.collapsed.empty ())
    for (auto *m = markers; m; m = m->next)
      if (m->anchor == EMACS_VIEW_POINT)
        emacs_view_restrict (m->view, m->view->begin, m->view->end);
  head = previous;
  history.pop_back ();
  return true;
}
}
