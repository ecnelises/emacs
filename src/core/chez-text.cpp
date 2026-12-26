// SPDX-License-Identifier: GPL-3.0-or-later
// Synchronous Chez FFI. The caller scopes each draft to one workspace.
// Never retain pointers to Scheme bytevectors or unwind across the ABI.
#include "buffer.hpp"
#include <algorithm>
#include <cstring>
#include <atomic>
#include <map>
#include <vector>

using namespace emacs::text;

namespace {
std::atomic<uint64_t> serial {0};
// Adjacent typing events may share one undo step. Preserve each
// transaction's original coordinate space. This map contains scalar
// deltas only, never an old snapshot or replacement text.
struct EditMap
{
  std::shared_ptr<const EditMap> previous;
  std::vector<std::vector<emacs_rope_delta>> batches;

  size_t forward (size_t at, emacs_position_bias bias = EMACS_POSITION_BEFORE) const noexcept
  {
    if (previous)
      at = previous->forward (at, bias);
    for (const auto &changes : batches)
      for (auto i = changes.rbegin (); i != changes.rend (); ++i)
        if (i->start <= at)
          at = emacs_map_offset (at, i->start, i->end, i->characters, bias);
    return at;
  }
  size_t backward (size_t at, emacs_position_bias bias = EMACS_POSITION_BEFORE) const noexcept
  {
    for (auto batch = batches.rbegin (); batch != batches.rend (); ++batch)
      for (const auto &e : *batch)
        {
          if (e.start > at)
            break;
          at = emacs_map_offset (at, e.start, e.start + e.characters, e.end - e.start, bias);
        }
    return previous ? previous->backward (at, bias) : at;
  }

  // A property on a character is different from a marker between
  // characters. Preserve the exact surviving pieces of the old text,
  // even when a replacement repeats the same bytes. Each batch uses
  // the coordinates in effect immediately before that batch.
  struct Run { size_t start, end, target; };
  std::vector<Run> survivors (size_t length) const
  {
    std::vector<const EditMap *> chain;
    for (auto step = this; step; step = step->previous.get ())
      chain.push_back (step);
    std::vector<Run> runs, next;
    if (length) runs.push_back ({0, length, 0});
    for (auto step = chain.rbegin (); step != chain.rend (); ++step)
      for (const auto &batch : (*step)->batches)
        {
          if (runs.empty ()) return runs;
          next.clear ();
          size_t from = 0, to = 0;
          auto run = runs.begin ();
          // Intersect each retained gap with the ordered runs from
          // earlier batches. Completely new text has no source range.
          auto retain = [&] (size_t end) {
            while (run != runs.end () && run->target < end)
              {
                auto limit = run->target + (run->end - run->start);
                auto a = std::max (from, run->target);
                auto b = std::min (end, limit);
                if (a < b)
                  next.push_back ({run->start + (a - run->target),
                                   run->start + (b - run->target), to + (a - from)});
                if (limit > end) break;
                ++run;
              }
            to += end - from;
          };
          for (const auto &edit : batch)
            {
              retain (edit.start);
              from = edit.end;
              to += edit.characters;
            }
          retain (length);
          length = to;
          runs.swap (next);
        }
    return runs;
  }
};

struct Draft
{
  uint64_t stamp = 0;
  Buffer buffer;
  View view;
  std::optional<Transaction> pending;
  uint64_t restriction = 0;
  std::optional<TextStorage> window;
  // A minimal text diff cannot distinguish inserting 'a' at the beginning
  // of "aaaa" from appending it. Preserve the untouched edges of the real
  // transaction across point-only branches, including undo and redo.
  struct Edit
  {
    uint64_t parent, scope;
    size_t prefix, suffix;
    std::shared_ptr<EditMap> positions;
    // The immediately preceding typing draft no longer has a journal
    // entry after a join. Retain only its stamp and unchanged prefix.
    uint64_t typing_parent = 0;
    size_t typing_prefix = 0;
  };
  std::optional<Edit> edit;
  bool editing = false;

  size_t start () const { return view.positions ().begin.charpos; }
  size_t end () const { return view.positions ().end.charpos; }
  size_t length () const { return end () - start (); }

  // Keep the rope slice for repeated line and UTF-16 queries. Never use
  // this projection for persistence or for constructing a transaction.
  TextStorage visible ()
  {
    if (!restriction)
      return buffer.snapshot ().text ();
    if (!window)
      window.emplace (view.text ());
    return *window;
  }
  // History and the editor can share untouched drafts. The Scheme
  // session owns all references on one thread and detaches before mutation.
  size_t owners = 1;
  struct Selection
  {
    std::shared_ptr<const Marker> point, mark;
    ptrdiff_t anchor () const
    {
      return mark ? ptrdiff_t (mark->position ().value ()) : -1;
    }
  };
  std::map<uint64_t, Selection> others;

  Selection track (size_t p, ptrdiff_t m)
  {
    return { buffer.track (p, EMACS_POSITION_BEFORE),
             m < 0 ? nullptr : buffer.track (m, EMACS_POSITION_BEFORE) };
  }

  explicit Draft (std::string_view s) : buffer (s, 0), view (buffer.view ()) {}
  explicit Draft (const Draft &base, bool copy_view = true)
    : stamp (base.stamp), buffer (base.buffer.snapshot (), 0), view (buffer.view ())
  {
    edit = base.edit;
    if (!copy_view)
      return;
    restriction = base.restriction;
    if (restriction)
      {
        view.narrow (base.start (), base.end ());
        window = base.window;
      }
    view.move (base.view.positions ().point.charpos);
    for (auto &[id, selection] : base.others)
      others.emplace (id, track (*selection.point->position (), selection.anchor ()));
  }

  Transaction &batch (size_t a, size_t b)
  {
    if (!editing)
      {
        edit = Edit { stamp, restriction, a, length () - b, std::make_shared<EditMap> () };
        editing = true;
      }
    else
      {
        edit->prefix = std::min (edit->prefix, a);
        edit->suffix = std::min (edit->suffix, length () - b);
      }
    if (!pending)
      pending.emplace (buffer.snapshot ());
    return *pending;
  }
};
}

extern "C" {
Draft *
cf_text_new (const char *data, size_t length) noexcept
try { return new Draft (std::string_view (data, length)); }
catch (...) { return nullptr; }

Draft *
cf_text_branch (const Draft *base) noexcept
try { return new Draft (*base); }
catch (...) { return nullptr; }

Draft *cf_text_share (Draft *d) noexcept { ++d->owners; return d; }
int cf_text_shared (const Draft *d) noexcept { return d->owners > 1; }
void cf_text_free (Draft *d) noexcept { if (d && !--d->owners) delete d; }
uint64_t cf_text_stamp (Draft *d) noexcept { return d->stamp; }
size_t cf_text_total (Draft *d) noexcept { return d->buffer.snapshot ().text ().characters (); }
size_t cf_text_origin (Draft *d) noexcept { return d->start (); }
size_t cf_text_size (Draft *d) noexcept { return d->length (); }
uint64_t cf_text_scope (Draft *d) noexcept { return d->restriction; }

int
cf_text_restrict (Draft *d, size_t a, size_t b, int widen) noexcept
try
  {
    if (widen)
      {
        d->view.widen ();
        d->restriction = 0;
      }
    else
      {
        if (a >= b || b > d->length ())
          return 0;
        a += d->start ();
        b += d->start ();
        auto clamped = d->others;
        for (auto &entry : clamped)
          {
            auto &selection = entry.second;
            auto m = selection.anchor ();
            selection = d->track (std::clamp (*selection.point->position (), a, b),
                                  m < 0 ? -1 : std::clamp (m, ptrdiff_t (a), ptrdiff_t (b)));
          }
        d->others.swap (clamped);
        d->view.narrow (a, b);
        d->restriction = ++serial;
      }
    d->window.reset ();
    return 1;
  }
catch (...) { return 0; }

static size_t absolute_point (Draft *d) { return d->view.positions ().point.charpos; }
size_t cf_text_point (Draft *d) noexcept { return absolute_point (d) - d->start (); }

// IDs are ordered with the writer first. All other selections track
// text changes through markers owned by this draft, including undo frames.
ptrdiff_t
cf_text_panes (Draft *d, const unsigned char *ids, size_t count, ptrdiff_t mark) noexcept
try
  {
    auto origin = ptrdiff_t (d->start ());
    uint64_t active = 0;
    decltype (d->others) next;
    if (count)
      std::memcpy (&active, ids, 8);
    for (size_t i = 1; i < count; ++i)
      {
        uint64_t id;
        std::memcpy (&id, ids + 8 * i, 8);
        auto it = d->others.find (id);
        next.emplace (id, it == d->others.end ()
                          ? d->track (absolute_point (d), mark < 0 ? -1 : mark + origin)
                          : it->second);
      }
    if (auto it = d->others.find (active); it != d->others.end ())
      {
        d->view.move (*it->second.point->position ());
        auto m = it->second.anchor ();
        mark = m < 0 ? -1 : m - origin;
      }
    d->others.swap (next);
    return mark;
  }
catch (...) { return -2; }

// Restore a saved selection after layout has assigned the pane to its
// document. The active point and mark are held by the writer in Scheme.
int
cf_text_restore_peer (Draft *d, uint64_t id, size_t point, ptrdiff_t mark) noexcept
try
  {
    auto it = d->others.find (id);
    if (it == d->others.end ()) return 0;
    if (point > d->length () || mark > ptrdiff_t (d->length ())) return -1;
    auto origin = d->start ();
    it->second = d->track (point + origin, mark < 0 ? -1 : mark + ptrdiff_t (origin));
    return 1;
  }
catch (...) { return -1; }

ptrdiff_t
cf_text_peer_position (Draft *d, uint64_t id, int mark) noexcept
{
  auto it = d->others.find (id);
  if (it == d->others.end ())
    return -1;
  auto at = mark ? it->second.anchor () : ptrdiff_t (*it->second.point->position ());
  return at < 0 ? -1 : at - ptrdiff_t (d->start ());
}

// Coalescing self-inserts drops the intermediate undo frame. Compose
// its unchanged edges *after* observers have seen the individual edit.
// This also handles repeated characters, where a text diff is ambiguous.
void
cf_text_join_edits (const Draft *middle, Draft *child) noexcept
{
  auto &next = child->edit;
  const auto &prior = middle->edit;
  if (next && prior && next->parent == middle->stamp
      && next->scope == prior->scope && next->scope == middle->restriction
      && next->scope == child->restriction)
    {
      // Indirect buffers share the delta chain, but keep independent
      // restriction-relative edges. Link the same predecessor only once.
      if ((next->positions->previous && next->positions->previous != prior->positions)
          || next->positions == prior->positions)
        return;
      next->positions->previous = prior->positions;
      next->typing_parent = next->parent;
      next->typing_prefix = next->prefix;
      next->parent = prior->parent;
      next->prefix = std::min (prior->prefix, next->prefix);
      next->suffix = std::min (prior->suffix, next->suffix);
    }
}

// A display cache can refer to the last rendered key in an undo group.
// Zero is a valid unchanged prefix. A negative result needs history.
ptrdiff_t
cf_text_change_start (const Draft *d, uint64_t previous) noexcept
{
  if (const auto &e = d->edit; e && e->scope == d->restriction)
    {
      if (previous == e->parent) return e->prefix;
      if (e->typing_parent && previous == e->typing_parent)
        return e->typing_prefix;
    }
  return -1;
}

// Absolute scalar positions include text outside a temporary restriction.
// The two drafts must be adjacent in this buffer's undo journal.
ptrdiff_t
cf_text_relocate (const Draft *before, const Draft *after, size_t at) noexcept
{
  if (at > before->buffer.snapshot ().text ().characters ())
    return -1;
  if (before->stamp == after->stamp)
    return at;
  if (after->edit && after->edit->parent == before->stamp)
    return after->edit->positions->forward (at);
  if (before->edit && before->edit->parent == after->stamp)
    return before->edit->positions->backward (at);
  return -1;
}

// Triples of absolute scalar positions (old start, old end, new start).
// A short output buffer receives nothing and the caller gets the number
// of triples needed. Reversing an edit exchanges the two coordinates.
ptrdiff_t
cf_text_surviving_ranges (const Draft *before, const Draft *after,
                          unsigned char *out, size_t capacity) noexcept
try
  {
    bool undo = before->stamp > after->stamp;
    const auto *parent = undo ? after : before;
    const auto *child = undo ? before : after;
    auto length = parent->buffer.snapshot ().text ().characters ();
    std::vector<EditMap::Run> runs;
    if (parent->stamp == child->stamp)
      {
        if (length) runs.push_back ({0, length, 0});
      }
    else if (child->edit && child->edit->parent == parent->stamp)
      runs = child->edit->positions->survivors (length);
    else
      return -1;
    if (runs.size () <= capacity && out)
      for (auto [a, b, target] : runs)
        {
          auto size = b - a;
          if (undo) std::swap (a, target);
          uint64_t row[] = {a, a + size, target};
          std::memcpy (out, row, sizeof row);
          out += sizeof row;
        }
    return ptrdiff_t (runs.size ());
  }
catch (...) { return -1; }

// Reuse the writer's rope and journal, never its accessible range or
// window selections. Both ends of a restriction include boundary inserts.
// Undo of an edit predating this view uses the same map in reverse.
Draft *
cf_text_project (const Draft *old, const Draft *writer) noexcept
try
  {
    auto next = std::make_unique<Draft> (*writer, false);
    bool same = old->stamp == writer->stamp;
    bool forward = writer->edit && writer->edit->parent == old->stamp;
    if (!same && !forward && !(old->edit && old->edit->parent == writer->stamp))
      return nullptr;
    auto mapped = [&] (size_t at, emacs_position_bias bias = EMACS_POSITION_BEFORE) {
      if (same)
        return at;
      return forward ? writer->edit->positions->forward (at, bias)
                     : old->edit->positions->backward (at, bias);
    };
    next->restriction = old->restriction;
    if (next->restriction)
      next->view.narrow (mapped (old->start ()), mapped (old->end (), EMACS_POSITION_AFTER));
    next->view.move (mapped (old->view.positions ().point.charpos));
    // A new clone starts without any windows of its own.
    if (!same)
      for (auto &[id, s] : old->others)
        next->others.emplace (id, next->track (mapped (*s.point->position ()),
                                               s.mark ? ptrdiff_t (mapped (s.anchor ())) : -1));
    if (auto &edit = next->edit; edit && !same)
      {
        // The shared delta map is absolute. Its display edges, however,
        // are expressed relative to the writer's potentially different view.
        size_t before = old->buffer.snapshot ().text ().characters () - old->end ();
        size_t after = next->buffer.snapshot ().text ().characters () - next->end ();
        bool valid = forward && edit->scope == writer->restriction;
        size_t left = valid ? writer->start () + edit->prefix : 0;
        size_t right = valid ? next->buffer.snapshot ().text ().characters ()
                               - writer->end () + edit->suffix : 0;
        edit->scope = next->restriction;
        edit->typing_parent = 0;
        size_t limit = std::min (old->length (), next->length ());
        edit->prefix = old->start () == next->start () && left > next->start ()
                         ? std::min (left - next->start (), limit) : 0;
        edit->suffix = before == after && right > after
                         ? std::min (right - after, limit - edit->prefix) : 0;
      }
    return next.release ();
  }
catch (...) { return nullptr; }

// Only used within one buffer. Unknown ancestry invalidates decorations
// conservatively. Keep redisplay's cross-buffer UTF-16 diff independent.
void
cf_text_edit_bounds (Draft *before, Draft *after, unsigned char *out) noexcept
{
  const Draft *child = before->stamp > after->stamp ? before : after;
  const Draft *parent = child == after ? before : after;
  size_t left = 0, right = 0;
  if (const auto &edit = child->edit;
      edit && edit->parent == parent->stamp && edit->scope == parent->restriction
      && edit->scope == child->restriction)
    {
      left = edit->prefix;
      right = edit->suffix;
    }
  uint64_t fields[] = { left, before->length () - right, after->length () - right };
  std::memcpy (out, fields, sizeof fields);
}

// Describe one splice between snapshots. The old range addresses
// NSTextStorage (UTF-16), the new range addresses TextStorage (scalars).
int
cf_text_splice (Draft *before, Draft *after, unsigned char *out) noexcept
try
  {
    auto a = before->visible ();
    auto b = after->visible ();
    size_t n = std::min (a.characters (), b.characters ());
    size_t left = a.common_edge (b, n, false);
    size_t right = a.common_edge (b, n - left, true);
    auto start = a.utf16_offset (left);
    auto end = a.utf16_offset (a.characters () - right);
    if (!start || !end)
      return 0;
    uint64_t fields[] = {*start, *end, left, b.characters () - right};
    std::memcpy (out, fields, sizeof fields);
    return 1;
  }
catch (...) { return 0; }

// AppKit NSRange uses UTF-16 code units. Never round a split surrogate.
ptrdiff_t
cf_text_convert (Draft *d, size_t at, int to_utf16) noexcept
try
  {
    auto text = d->visible ();
    auto result = to_utf16 ? text.utf16_offset (at) : text.character_at_utf16 (at);
    return result && *result <= PTRDIFF_MAX ? ptrdiff_t (*result) : -1;
  }
catch (...) { return -1; }

int
cf_text_move (Draft *d, size_t at) noexcept
try
  {
    if (at > d->length ())
      return 0;
    d->view.move (d->start () + at);
    return 1;
  }
catch (...) { return 0; }

ptrdiff_t
cf_text_read_range (Draft *d, size_t a, size_t b, char *out, size_t capacity, int full) noexcept
try
  {
    auto text = full ? d->buffer.snapshot ().text () : d->visible ();
    auto s = text.read (a, b);
    if (s.size () > capacity || s.size () > PTRDIFF_MAX)
      return -1;
    std::memcpy (out, s.data (), s.size ());
    return s.size ();
  }
catch (...) { return -1; }

int
cf_text_line (Draft *d, size_t index, int by_offset, unsigned char *out) noexcept
try
  {
    auto text = d->visible ();
    size_t line = index, last;
    emacs_rope_range range;
    // Statistics count physical lines, excluding the empty one after
    // a final LF. The editor can place point on that line (and at offset
    // zero in an empty view). LF rank at EOF is constant time.
    if ((by_offset && !text.line_at (index, line)) || !text.line_range (line, range)
        || !text.line_at (text.characters (), last))
      return 0;
    uint64_t fields[] = {line, last + 1,
                         range.start.character, range.end.character};
    std::memcpy (out, fields, sizeof fields);
    return 1;
  }
catch (...) { return 0; }

int
cf_text_replace (Draft *d, size_t a, size_t b, const char *s, size_t length) noexcept
try
  {
    if (a > b || b > d->length ())
      return 0;
    d->batch (a, b).replace (d->start () + a, d->start () + b, std::string_view (s, length));
    return 1;
  }
catch (...) { return 0; }

int
cf_text_slice (Draft *d, size_t a, size_t b, Draft *source, size_t lo, size_t hi) noexcept
try
  {
    if (a > b || b > d->length () || lo > hi || hi > source->length ())
      return 0;
    d->batch (a, b).replace (d->start () + a, d->start () + b, source->visible ().slice (lo, hi));
    return 1;
  }
catch (...) { return 0; }

int
cf_text_commit (Draft *d) noexcept
try
  {
    if (!d->pending)
      return 0;
    auto &deltas = d->edit->positions->batches.emplace_back ();
    if (d->view.commit (*d->pending, SIZE_MAX, &deltas) != Result::committed)
      return 0;
    d->window.reset ();
    d->stamp = ++serial;
    d->pending.reset ();
    return 1;
  }
catch (...) { return 0; }
}
