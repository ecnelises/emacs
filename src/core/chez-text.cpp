// SPDX-License-Identifier: GPL-3.0-or-later
// Synchronous Chez FFI. The caller scopes each draft to one workspace.
// Never retain pointers to Scheme bytevectors or unwind across the ABI.
#include "buffer.hpp"
#include <algorithm>
#include <cstring>
#include <atomic>

using namespace emacs::text;

namespace {
std::atomic<uint64_t> serial {0};
struct Draft
{
  uint64_t stamp = 0;
  Buffer buffer;
  View view;
  std::optional<Transaction> pending;
  uint64_t restriction = 0;
  std::optional<TextStorage> window;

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
  // The active pane uses view. The inactive pane follows every splice
  // through ordinary buffer markers, including multi-range transactions.
  uint64_t split = 0;
  bool bottom = false;
  std::shared_ptr<const Marker> peer_point, peer_mark;

  void remember (size_t p, ptrdiff_t mark)
  {
    auto cursor = buffer.track (p, EMACS_POSITION_BEFORE);
    auto anchor = mark < 0 ? nullptr : buffer.track (mark, EMACS_POSITION_BEFORE);
    peer_point = std::move (cursor);
    peer_mark = std::move (anchor);
  }

  ptrdiff_t anchor () const
  {
    return peer_mark ? ptrdiff_t (peer_mark->position ().value ()) : -1;
  }

  explicit Draft (std::string_view s) : buffer (s, 0), view (buffer.view ()) {}
  explicit Draft (const Draft &base)
    : stamp (base.stamp), buffer (base.buffer.snapshot (), 0), view (buffer.view ())
  {
    restriction = base.restriction;
    if (restriction)
      {
        view.narrow (base.start (), base.end ());
        window = base.window;
      }
    view.move (base.view.positions ().point.charpos);
    if (base.split)
      {
        remember (base.peer_point->position ().value (), base.anchor ());
        split = base.split;
        bottom = base.bottom;
      }
  }

  Transaction &batch ()
  {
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

void cf_text_free (Draft *d) noexcept { delete d; }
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
        if (d->split)
          {
            ptrdiff_t m = d->anchor ();
            d->remember (std::clamp (*d->peer_point->position (), a, b),
                         m < 0 ? -1 : std::clamp (m, ptrdiff_t (a), ptrdiff_t (b)));
          }
        d->view.narrow (a, b);
        d->restriction = ++serial;
      }
    d->window.reset ();
    return 1;
  }
catch (...) { return 0; }

static size_t absolute_point (Draft *d) { return d->view.positions ().point.charpos; }
size_t cf_text_point (Draft *d) noexcept { return absolute_point (d) - d->start (); }

// A fresh split clones the selection. History frames from this same
// split remember which pane was writing, even after a focus change.
// Return the active mark, -1 for no mark, or -2 for failure.
ptrdiff_t
cf_text_pane (Draft *d, uint64_t split, int bottom, ptrdiff_t mark) noexcept
try
  {
    if (!split)
      {
        d->peer_point.reset ();
        d->peer_mark.reset ();
      }
    else if (split != d->split)
      d->remember (absolute_point (d), mark < 0 ? -1 : mark + ptrdiff_t (d->start ()));
    else if (bool (bottom) != d->bottom)
      {
        auto p = d->peer_point->position ().value ();
        auto m = d->anchor ();
        d->remember (absolute_point (d), mark < 0 ? -1 : mark + ptrdiff_t (d->start ()));
        d->view.move (p);
        mark = m < 0 ? -1 : m - ptrdiff_t (d->start ());
      }
    d->split = split;
    d->bottom = bottom;
    return mark;
  }
catch (...) { return -2; }

ptrdiff_t
cf_text_peer_position (Draft *d, int mark) noexcept
{
  if (!d->split)
    return -1;
  auto at = mark ? d->anchor () : ptrdiff_t (*d->peer_point->position ());
  return at < 0 ? -1 : at - ptrdiff_t (d->start ());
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
    size_t line = index;
    emacs_rope_range range;
    if ((by_offset && !text.line_at (index, line)) || !text.line_range (line, range))
      return 0;
    uint64_t fields[] = {line, text.line_statistics ().lines,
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
    d->batch ().replace (d->start () + a, d->start () + b, std::string_view (s, length));
    return 1;
  }
catch (...) { return 0; }

int
cf_text_slice (Draft *d, size_t a, size_t b, Draft *source, size_t lo, size_t hi) noexcept
try
  {
    if (a > b || b > d->length () || lo > hi || hi > source->length ())
      return 0;
    d->batch ().replace (d->start () + a, d->start () + b, source->visible ().slice (lo, hi));
    return 1;
  }
catch (...) { return 0; }

int
cf_text_commit (Draft *d) noexcept
try
  {
    if (!d->pending || d->view.commit (*d->pending) != Result::committed)
      return 0;
    d->window.reset ();
    d->stamp = ++serial;
    d->pending.reset ();
    return 1;
  }
catch (...) { return 0; }
}
