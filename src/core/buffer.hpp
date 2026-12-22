// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "rope-ref.hpp"
#include "markers.h"
#include <cstdint>
#include <deque>
#include <memory>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <utility>
#include <variant>
#include <vector>

namespace emacs::text {

// A shared immutable root.  Views returned by span are valid while a
// copy of this storage survives.  Offsets into spans are bytes.
class TextStorage
{
  friend class Buffer;
  RopeRef root;
  explicit TextStorage (emacs_rope *p) : root (p) {}

public:
  size_t bytes () const { return emacs_rope_end (root.get ()).byte; }
  size_t characters () const { return emacs_rope_end (root.get ()).character; }
  emacs_line_statistics line_statistics () const
  { return emacs_rope_line_statistics (root.get ()); }
  bool line_at (size_t at, size_t &line) const
  { return emacs_rope_line_at (root.get (), at, &line); }
  bool line_range (size_t line, emacs_rope_range &range) const
  { return emacs_rope_line_range (root.get (), line, &range); }
  // Compare scalar-aligned edges of two immutable storage versions.
  size_t common_edge (const TextStorage &other, size_t count, bool suffix) const
  {
    if (count > characters () || count > other.characters ())
      return 0;
    return emacs_rope_common_edge (root.get (), suffix ? characters () - count : 0,
                                   other.root.get (), suffix ? other.characters () - count : 0,
                                   count, suffix);
  }
  size_t copied () const { return emacs_rope_copied (root.get ()); }
  // Zero-based offsets, including EOF.  Interior UTF-8 bytes belong to
  // their enclosing scalar.  A split UTF-16 surrogate pair has no offset.
  std::optional<size_t> byte_offset (size_t character) const;
  std::optional<size_t> character_at_byte (size_t byte) const;
  std::optional<size_t> utf16_offset (size_t character) const;
  std::optional<size_t> character_at_utf16 (size_t units) const;
  std::span<const unsigned char> span (size_t offset) const;
  TextStorage slice (size_t begin, size_t end) const;
  std::string read (size_t begin, size_t end) const;
  void digest (char out[65]) const;
};

class Snapshot
{
  friend class Buffer;
  TextStorage storage;
  std::uint64_t version;
  Snapshot (TextStorage text, std::uint64_t v) : storage (std::move (text)), version (v) {}

public:
  const TextStorage &text () const { return storage; }
  std::uint64_t revision () const { return version; }
};

// Half-open Unicode scalar offsets in the original snapshot, ascending.
// Own the payloads so a producer can release its input before commit.
class Transaction
{
  friend class Buffer;
  friend class View;
  struct Change { size_t start, end; std::variant<std::string, TextStorage> replacement; };
  Snapshot base;
  std::vector<Change> changes;
  std::optional<emacs_transposition> exchange;

public:
  explicit Transaction (Snapshot source) : base (std::move (source)) {}
  // A transposition is a complete transaction, with its own marker map.
  void transpose (size_t a, size_t b, size_t c, size_t d);
  void replace (size_t start, size_t end, std::string_view text);
  void replace (size_t start, size_t end, const TextStorage &fragment);
  void insert (size_t at, std::string_view text) { replace (at, at, text); }
  void erase (size_t start, size_t end) { replace (start, end, std::string_view {}); }
};

enum class Result { committed, stale, invalid, too_large };

// A live scalar offset on the writer thread.  Like a view's point it
// follows edits.  Reset and destruction detach it from the document.
class Marker final : private emacs_marker
{
  friend class View;
  friend class Buffer;
  emacs_marker **chain;
  std::weak_ptr<Marker> self;
  std::uint64_t manual_revision = 0;
  Marker (emacs_marker **head, size_t at, size_t byte, emacs_position_bias affinity)
    : emacs_marker {}, chain (head)
  {
    local.charpos = at;
    local.bytepos = byte;
    bias = affinity;
    emacs_marker_link (head, this);
  }

public:
  Marker (const Marker &) = delete;
  Marker &operator= (const Marker &) = delete;
  ~Marker () { if (chain) emacs_marker_unlink (chain, this); }
  std::optional<size_t> position () const
  { return chain ? std::optional<size_t> (local.charpos) : std::nullopt; }
  std::optional<size_t> byte_position () const
  { return chain ? std::optional<size_t> (local.bytepos) : std::nullopt; }
};

// A live, writer-thread view.  Every coordinate is zero-based and
// absolute in the document, even while the accessible range is narrow.
class View final
{
  friend class Buffer;
  class Buffer *owner;
  emacs_view state;
  std::shared_ptr<Marker> point, begin, end;
  explicit View (Buffer &buffer);
  void require_live () const;

public:
  View (const View &) = delete;
  View &operator= (const View &) = delete;
  bool live () const { return point->chain != nullptr; }
  emacs_view positions () const { require_live (); return state; }
  void move (size_t at);
  void narrow (size_t first, size_t last);
  void widen ();
  TextStorage text () const;
  // Optionally return the validated absolute splices, without retaining
  // their payloads. Failed commits leave the caller's vector untouched.
  Result commit (const Transaction &tx, size_t byte_limit = SIZE_MAX,
                 std::vector<emacs_rope_delta> *applied = nullptr);
};

// One writer owns publication.  Readers can retain snapshots across edits,
// undo, reload and destruction of the buffer.
class Buffer
{
  friend class View;
  std::shared_ptr<Marker> make_marker (size_t at, emacs_position_bias bias);
  Snapshot head;
  struct Restore
  {
    std::weak_ptr<Marker> marker;
    emacs_location position;
    std::uint64_t manual_revision;
  };
  struct Undo
  {
    // Commit revisions identify nodes even when replay gives the same
    // storage a fresh publication revision.
    std::uint64_t parent, child;
    TextStorage storage;
    std::vector<emacs_rope_delta> changes;
    std::vector<Restore> collapsed;
    std::optional<emacs_transposition> inverse;
  };
  std::deque<Undo> history, future;
  std::uint64_t node = 1;
  bool replay (bool backward, std::uint64_t branch = 0);
  emacs_marker *markers = nullptr;
  void detach_markers () noexcept;
  Result commit_from (emacs_view *writer, const Transaction &tx, size_t limit,
                      std::vector<emacs_rope_delta> *applied = nullptr);
  void publish (emacs_view *writer, Snapshot next, std::vector<emacs_rope_delta> &changes,
                std::optional<emacs_transposition> exchange);
  size_t undo_limit;
  std::uint64_t next_version () const;
  static TextStorage capture (std::string_view text);

public:
  explicit Buffer (std::string_view text = {}, size_t undo_depth = 64);
  // A fresh writer with independent revision space and shared immutable pages.
  explicit Buffer (const Snapshot &base, size_t undo_depth = 64);
  ~Buffer () { detach_markers (); }
  Buffer (const Buffer &) = delete;
  Buffer &operator= (const Buffer &) = delete;
  Snapshot snapshot () const { return head; }
  View view () { return View (*this); }
  std::shared_ptr<const Marker> track (size_t at, emacs_position_bias bias);
  void reset (std::string_view text);
  Result commit (const Transaction &tx, size_t byte_limit = SIZE_MAX);
  bool undo ();
  // Most recently undone child first. IDs are local to this writer.
  std::vector<std::uint64_t> redo_branches () const;
  bool redo ();
  bool redo (std::uint64_t branch);
};
}
