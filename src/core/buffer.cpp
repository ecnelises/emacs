// SPDX-License-Identifier: GPL-3.0-or-later
#include "buffer.hpp"
#include <algorithm>
#include <iterator>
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

void
Transaction::replace (size_t start, size_t end, const TextStorage &fragment)
{
  changes.push_back ({start, end, fragment});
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

Buffer::Buffer (const Snapshot &base, size_t depth)
  : head (base.text ().slice (0, base.text ().characters ()), 1), undo_limit (depth)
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
  node = head.version;
  history.clear ();
  future.clear ();
  detach_markers ();
}

Result
Buffer::commit (const Transaction &tx, size_t limit)
{
  return commit_from (nullptr, tx, limit);
}

Result
Buffer::commit_from (emacs_view *writer, const Transaction &tx, size_t limit,
                     std::vector<emacs_rope_delta> *applied)
{
  if (tx.base.version != head.version || tx.base.storage.root != head.storage.root)
    return Result::stale;
  // One exchange or a nonempty splice batch, never both.
  if ((tx.exchange && !tx.changes.empty ())
      || (!tx.exchange && tx.changes.empty ()))
    return Result::invalid;
  std::vector<emacs_rope_edit_range> edits;
  edits.reserve (tx.changes.size ());
  std::vector<const emacs_rope *> fragments;
  for (const auto &[a, b, payload] : tx.changes)
    {
      if (auto part = std::get_if<TextStorage> (&payload))
        {
          if (fragments.empty ())
            fragments.resize (tx.changes.size ());
          fragments[edits.size ()] = part->root.get ();
          edits.push_back ({a, b, nullptr, part->bytes (), part->characters ()});
          continue;
        }
      const auto &s = std::get<std::string> (payload);
      auto data = reinterpret_cast<const unsigned char *> (s.data ());
      size_t chars = std::count_if (s.begin (), s.end (),
                                   [] (unsigned char c) { return (c & 0xc0) != 0x80; });
      edits.push_back ({a, b, data, s.size (), chars});
    }
  size_t allocated;
  std::vector<emacs_rope_delta> changes (markers || undo_limit || applied ? edits.size () : 0);
  bool too_large = false;
  auto root = tx.exchange
    ? emacs_rope_transpose (head.storage.root.get (), *tx.exchange, &allocated)
    : emacs_rope_transaction (head.storage.root.get (), edits.data (),
                              fragments.empty () ? nullptr : fragments.data (),
                              false, edits.size (),
                              changes.empty () ? nullptr : changes.data (),
                              limit, SIZE_MAX, &too_large, &allocated);
  if (!root)
    {
      if (allocated == SIZE_MAX)
        throw std::bad_alloc ();
      return too_large ? Result::too_large : Result::invalid;
    }
  TextStorage storage (root);
  Snapshot next (std::move (storage), next_version ());
  if (next.storage.bytes () > limit)
    return Result::too_large;
  // A writer with its own undo journal can take the existing vector.
  // With native undo, publish transfers ownership to the history record.
  std::vector<emacs_rope_delta> copy;
  if (applied && undo_limit)
    copy = changes;
  publish (writer, std::move (next), changes, tx.exchange);
  if (applied)
    applied->swap (undo_limit ? copy : changes);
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
View::commit (const Transaction &tx, size_t limit,
              std::vector<emacs_rope_delta> *applied)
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
  return owner->commit_from (&state, tx, limit, applied);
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
relocate (emacs_marker *markers, emacs_view *writer, const emacs_rope_delta &edit,
          bool inverse)
{
  ptrdiff_t from = edit.start, byte = edit.first_byte;
  ptrdiff_t to = edit.end, last = edit.last_byte;
  ptrdiff_t chars = edit.characters, bytes = edit.bytes;
  buffer_splice splice = inverse
    ? buffer_splice {from, byte, from + chars, byte + bytes, to - from, last - byte}
    : buffer_splice {from, byte, to, last, chars, bytes};
  emacs_publish_positions (markers, writer, splice,
                           EMACS_POSITION_POINT, EMACS_MARKER_NORMAL);
}

static void
exchange_positions (emacs_marker *markers, const TextStorage &text,
                    emacs_transposition t)
{
  emacs_markers_transpose (markers, nullptr, t,
                           {*text.byte_offset (t.a), *text.byte_offset (t.b),
                            *text.byte_offset (t.c), *text.byte_offset (t.d)});
}

static emacs_transposition
inverted (emacs_transposition t)
{
  auto [a, b, c, d] = t;
  return {a, a + (d - c), d - (b - a), d};
}

// Splice endpoints are in original coordinates.  Locate each inserted
// interval in the result without signed deltas or scanning text.
static bool
touches_splice (size_t at, std::span<const emacs_rope_delta> edits, bool backward)
{
  size_t consumed = 0, produced = 0;
  for (auto &e : edits)
    {
      size_t begin = backward ? produced + (e.start - consumed) : e.start;
      size_t end = backward ? begin + e.characters : e.end;
      if (at < begin)
        return false;
      if (at <= end)
        return true;
      consumed = e.end;
      produced = end;
    }
  return false;
}

void
Buffer::publish (emacs_view *writer, Snapshot next, std::vector<emacs_rope_delta> &changes,
                 std::optional<emacs_transposition> exchange)
{
  // Perform all fallible work before changing a live position.  The
  // inverse also maps markers created after the original transaction.
  std::span<const emacs_rope_delta> edits (changes);
  if (undo_limit)
    {
      Undo record {node, next.version, head.storage, std::move (changes), {}, {}};
      if (exchange)
        record.inverse = inverted (*exchange);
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
      // Every undone descendant precedes its parent in future.  Its
      // front is always a leaf, so pruning cannot orphan any children.
      if (history.size () + future.size () > undo_limit)
        (future.empty () ? history : future).pop_front ();
      node = next.version;
    }
  // Coordinates refer to the original version.  Apply right to left,
  // exactly as the editor does when dispatching modification hooks.
  if (markers && exchange)
    exchange_positions (markers, head.storage, *exchange);
  else if (markers)
    for (auto it = edits.rbegin (); it != edits.rend (); ++it)
      relocate (markers, writer, *it, false);
  head = std::move (next);
}

bool Buffer::undo () { return replay (true); }
bool Buffer::redo () { return replay (false); }

bool Buffer::redo (std::uint64_t branch)
{
  return branch && replay (false, branch);
}

std::vector<std::uint64_t>
Buffer::redo_branches () const
{
  std::vector<std::uint64_t> result;
  for (auto it = future.rbegin (); it != future.rend (); ++it)
    if (it->parent == node)
      result.push_back (it->child);
  return result;
}

bool
Buffer::replay (bool backward, std::uint64_t branch)
{
  auto &from = backward ? history : future;
  auto &to = backward ? future : history;
  if (from.empty ())
    return false;
  auto selected = from.rbegin ();
  if (!backward)
    {
      selected = std::find_if (selected, from.rend (), [this, branch] (const Undo &edge) {
        return edge.parent == node && (!branch || edge.child == branch);
      });
      if (selected == from.rend ())
        return false;
    }
  auto &record = *selected;
  Snapshot next (record.storage, next_version ());

  // Positions created since publication may collapse during either
  // direction of replay. Save weak anchors before changing any of them.
  Undo reverse {record.parent, record.child, head.storage, {}, {}, {}};
  for (auto *m = markers; m; m = m->next)
    {
      auto *marker = static_cast<Marker *> (m);
      auto pos = *emacs_marker_at (m);
      // View clipping can also move point outside the replaced range.
      if (m->anchor != EMACS_LOCAL
          || (!record.inverse && touches_splice (pos.charpos, record.changes, backward)))
        reverse.collapsed.push_back ({marker->self, pos, marker->manual_revision});
    }
  if (record.inverse)
    reverse.inverse = inverted (*record.inverse);
  to.push_back (std::move (reverse));
  auto &changes = to.back ().changes;
  changes.swap (record.changes);
  if (markers && record.inverse)
    exchange_positions (markers, head.storage, *record.inverse);
  else if (markers && backward)
    for (auto &e : changes)
      relocate (markers, nullptr, e, true);
  else if (markers)
    for (auto it = changes.rbegin (); it != changes.rend (); ++it)
      relocate (markers, nullptr, *it, false);
  // An inverse edit cannot infer where a collapsed position came from.
  for (auto &saved : record.collapsed)
    if (auto m = saved.marker.lock (); m && m->manual_revision == saved.manual_revision)
      *emacs_marker_at (m.get ()) = saved.position;
  // A user may have moved point or changed a restriction since the edit.
  if (!record.collapsed.empty ())
    for (auto *m = markers; m; m = m->next)
      if (m->anchor == EMACS_VIEW_POINT)
        emacs_view_restrict (m->view, m->view->begin, m->view->end);
  node = backward ? record.parent : record.child;
  head = std::move (next);
  if (selected == from.rbegin ())
    from.pop_back ();
  else
    from.erase (std::prev (selected.base ()));
  return true;
}
}
