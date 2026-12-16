// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "snapshot.h"
#include <cstdint>
#include <deque>
#include <memory>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace emacs::text {

// A shared immutable root.  Views returned by span are valid while a
// copy of this storage survives.  Offsets into spans are bytes.
class TextStorage
{
  friend class Buffer;
  std::shared_ptr<const emacs_rope> root;
  explicit TextStorage (emacs_rope *p) : root (p, emacs_rope_release) {}

public:
  size_t bytes () const { return emacs_rope_end (root.get ()).byte; }
  size_t characters () const { return emacs_rope_end (root.get ()).character; }
  size_t copied () const { return emacs_rope_copied (root.get ()); }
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
  Snapshot (TextStorage text, std::uint64_t v) : storage (text), version (v) {}

public:
  const TextStorage &text () const { return storage; }
  std::uint64_t revision () const { return version; }
};

// Half-open Unicode scalar offsets in the original snapshot, ascending.
// Own the payloads so a producer can release its input before commit.
class Transaction
{
  friend class Buffer;
  struct Change { size_t start, end; std::string replacement; };
  Snapshot base;
  std::vector<Change> changes;

public:
  explicit Transaction (Snapshot source) : base (source) {}
  void replace (size_t start, size_t end, std::string_view text);
  void insert (size_t at, std::string_view text) { replace (at, at, text); }
  void erase (size_t start, size_t end) { replace (start, end, {}); }
};

enum class Result { committed, stale, invalid, too_large };

// One writer owns publication.  Readers can retain snapshots across edits,
// undo, reload and destruction of the buffer.
class Buffer
{
  Snapshot head;
  std::deque<TextStorage> history;
  size_t undo_limit;
  std::uint64_t next_version () const;
  static TextStorage capture (std::string_view text);

public:
  explicit Buffer (std::string_view text = {}, size_t undo_depth = 64);
  Buffer (const Buffer &) = delete;
  Buffer &operator= (const Buffer &) = delete;
  Snapshot snapshot () const { return head; }
  void reset (std::string_view text);
  Result commit (const Transaction &tx, size_t byte_limit = SIZE_MAX);
  bool undo ();
};
}
