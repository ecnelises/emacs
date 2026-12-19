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

  explicit Draft (std::string_view s) : buffer (s, 0), view (buffer.view ()) {}
  explicit Draft (const Draft &base)
    : stamp (base.stamp), buffer (base.buffer.snapshot (), 0), view (buffer.view ())
  { view.move (base.view.positions ().point.charpos); }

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
size_t cf_text_size (Draft *d) noexcept { return d->buffer.snapshot ().text ().characters (); }
size_t cf_text_point (Draft *d) noexcept { return d->view.positions ().point.charpos; }

// Describe one splice between snapshots. The old range addresses
// NSTextStorage (UTF-16), the new range addresses TextStorage (scalars).
int
cf_text_splice (Draft *before, Draft *after, unsigned char *out) noexcept
try
  {
    auto old = before->buffer.snapshot ();
    auto now = after->buffer.snapshot ();
    const auto &a = old.text ();
    const auto &b = now.text ();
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
    auto text = d->buffer.snapshot ();
    auto result = to_utf16 ? text.text ().utf16_offset (at)
                           : text.text ().character_at_utf16 (at);
    return result && *result <= PTRDIFF_MAX ? ptrdiff_t (*result) : -1;
  }
catch (...) { return -1; }

int
cf_text_move (Draft *d, size_t at) noexcept
try { d->view.move (at); return 1; }
catch (...) { return 0; }

ptrdiff_t
cf_text_read (Draft *d, size_t a, size_t b, char *out, size_t capacity) noexcept
try
  {
    auto s = d->buffer.snapshot ().text ().read (a, b);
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
    auto snapshot = d->buffer.snapshot ();
    const auto &text = snapshot.text ();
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
try { d->batch ().replace (a, b, std::string_view (s, length)); return 1; }
catch (...) { return 0; }

int
cf_text_slice (Draft *d, size_t a, size_t b, Draft *source, size_t lo, size_t hi) noexcept
try
  {
    d->batch ().replace (a, b, source->buffer.snapshot ().text ().slice (lo, hi));
    return 1;
  }
catch (...) { return 0; }

int
cf_text_commit (Draft *d) noexcept
try
  {
    if (!d->pending || d->view.commit (*d->pending) != Result::committed)
      return 0;
    d->stamp = ++serial;
    d->pending.reset ();
    return 1;
  }
catch (...) { return 0; }
}
