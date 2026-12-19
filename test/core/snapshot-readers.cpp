// SPDX-License-Identifier: GPL-3.0-or-later
#include "buffer.hpp"
#include <algorithm>
#include <array>
#include <barrier>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <source_location>
#include <thread>

using namespace emacs::text;

static void check (bool ok, std::source_location at = std::source_location::current ())
{
  if (!ok)
    {
      std::fprintf (stderr, "check failed at %s:%u\n", at.file_name (), at.line ());
      std::abort ();
    }
}

static void
compare (const Snapshot &snapshot, const std::string &expected)
{
  auto &text = snapshot.text ();
  check (text.bytes () == expected.size ());
  check (text.read (0, text.characters ()) == expected);
  size_t chars = 0, units = 0;
  for (size_t i = 0; i < expected.size (); ++i)
    {
      unsigned char ch = expected[i];
      if ((ch & 0xc0) == 0x80)
        continue;
      if (chars % 53 == 0)
        {
          check (text.byte_offset (chars) == i);
          check (text.character_at_byte (i) == chars);
          check (text.utf16_offset (chars) == units);
          check (text.character_at_utf16 (units) == chars);
        }
      units += ch >= 0xf0 ? 2 : 1;
      ++chars;
    }
  check (text.characters () == chars && text.utf16_offset (chars) == units);
}

// Publish a short rewritten leaf inside a full page.  Concurrent
// branches must preserve the override even when sharing whole pages,
// switching slots, or extending the final leaf.
static void
rewrite_branches ()
{
  using Root = RopeRef;
  auto own = [] (emacs_rope *p) {
    check (p != nullptr);
    return Root (p);
  };
  constexpr size_t block = EMACS_ROPE_BLOCK_BYTES;
  std::string text (68 * block + 100, 'a');
  constexpr size_t at = 3 * block + 7;
  text[at + 8] = '\n';
  text[at + 31] = '\n';
  size_t allocated;
  auto base = own (emacs_rope_from_utf8 (
    reinterpret_cast<const unsigned char *> (text.data ()), text.size (), &allocated));
  auto change = [&] (const Root &root, size_t pos, unsigned char value) {
    size_t first, after, bytes;
    const unsigned char from = 'a';
    auto result = own (emacs_rope_substitute (root.get (), pos, pos + 1,
                                               &from, &value, 1, &first,
                                               &after, &bytes));
    check (first == pos && after == pos + 1);
    return result;
  };
  auto copy = [] (const Root &root) {
    std::string result (emacs_rope_end (root.get ()).byte, ' ');
    check (emacs_rope_copy (root.get (), 0, result.size (),
                            reinterpret_cast<unsigned char *> (result.data ())));
    return result;
  };
  auto split = change (base, at, 'b');
  auto saved = change (split, at + 1, 'c');
  auto extra = change (saved, at + 2, '\n');
  constexpr size_t far = 50 * block + 21;
  auto distant = change (extra, far, 'z');
  auto pair = change (change (distant, far + 1, '\n'), at + 3, '\n');
  auto pair_text = copy (pair);
  const unsigned char emoji[] = "🙂", cjk[] = "字";
  const emacs_rope_edit_range edits[] = {
    {at, at + 2, emoji, 4, 1}, {at + 5, at + 5, nullptr, 0, 0},
    {far, far + 2, cjk, 3, 1}
  };
  emacs_rope_delta changes[3];
  bool large;
  auto batch = own (emacs_rope_transaction (pair.get (), edits, nullptr, true,
                                             3, changes,
                                             SIZE_MAX, SIZE_MAX, &large, &allocated));
  auto edited = pair_text;
  edited.replace (far, 2, "字").replace (at, 2, "🙂");
  check (!large && copy (batch) == edited);
  auto original_piece = own (emacs_rope_undo_slice (pair.get (), far, far + 2,
                                                    batch.get (), &allocated));
  check (emacs_rope_shared_pages (saved.get ()) >= 2 && copy (base) == text);
  text[at] = 'b';
  text[at + 1] = 'c';
  emacs_rope *removed;
  auto rest = own (emacs_rope_cut (saved.get (), at, at + block, &removed, &allocated));
  auto part = own (removed);
  // Split inside the overridden leaf.  Each worker will edit across
  // the join and append independently while retaining the original.
  auto joined = own (emacs_rope_batch_step (saved.get (), at + 9, base.get (),
                                             at + 9, &allocated));
  auto isolated = own (emacs_rope_batch_step (base.get (), at + 9, saved.get (),
                                               at + 9, &allocated));
  check (copy (isolated) == copy (base));
  base.reset ();
  split.reset ();
  std::barrier start (2);
  auto branch = [&] (unsigned char value) {
    start.arrive_and_wait ();
    size_t cost;
    emacs_rope_edit_range inverse {at, at + 1,
      reinterpret_cast<const unsigned char *> ("bc"), 2, 2};
    auto middle = own (emacs_rope_storage_edit (batch.get (), &inverse, false, &cost));
    auto partial_text = pair_text;
    partial_text.replace (far, 2, "字");
    check (copy (middle) == partial_text && !emacs_rope_copied (middle.get ()));
    auto original = own (emacs_rope_storage_replace_range (
      middle.get (), far, far + 1, original_piece.get (), 0, 2, &cost));
    check (copy (original) == pair_text && emacs_rope_shared_pages (original.get ()) >= 2);
    auto forward = own (emacs_rope_storage_edit (original.get (), edits + 2, false, &cost));
    auto final = own (emacs_rope_storage_edit (forward.get (), edits, false, &cost));
    check (copy (final) == edited && !emacs_rope_copied (final.get ()));
    // Same byte and character lengths, different edit and fragment.
    auto wrong = own (emacs_rope_undo_slice (pair.get (), at, at + 2, batch.get (), &cost));
    auto sibling_text = own (emacs_rope_storage_replace_range (
      middle.get (), far, far + 1, wrong.get (), 0, 2, &cost));
    partial_text.replace (far, 3, "bc");
    check (copy (sibling_text) == partial_text && copy (middle) != partial_text);
    // Both branches share the surrounding line summaries.  Only one
    // adds a second LF, moving the line origin of all later pages.
    auto forked = change (extra, at + 3, value == 'd' ? '\n' : value);
    size_t origin;
    check (emacs_rope_line_at (forked.get (), 60 * block, &origin)
           && origin == (value == 'd' ? 4u : 3u));
    check (emacs_rope_line_at (extra.get (), 60 * block, &origin) && origin == 3);
    auto expected = text;
    size_t bytes;
    // Independent branches shift later pages by different byte, scalar,
    // line and UTF-16 deltas while retaining the same sealed directory.
    std::string payload = value == 'd' ? "😀\n" : "中";
    emacs_rope_edit_range grow {at + 4, at + 4,
      reinterpret_cast<const unsigned char *> (payload.data ()), payload.size (),
      value == 'd' ? 2u : 1u};
    auto resized = own (emacs_rope_storage_edit (forked.get (), &grow, false, &bytes));
    check (bytes < 2048 && copy (resized) == copy (forked).insert (at + 4, payload));
    size_t shifted = 60 * block + grow.characters;
    check (emacs_rope_byte_offset (resized.get (), shifted, &origin)
           && origin == 60 * block + payload.size ());
    check (emacs_rope_utf16_offset (resized.get (), shifted, &origin)
           && origin == shifted + (value == 'd'));
    check (emacs_rope_line_at (resized.get (), shifted, &origin)
           && origin == (value == 'd' ? 5u : 3u));
    // Two simultaneous writers on independent branches revisit the
    // same two overridden leaves in opposite orders.
    auto local = pair;
    auto model = pair_text;
    for (size_t i = 0; i < 2; ++i)
      {
        bool left = (i == 0) == (value == 'd');
        size_t pos = left ? at + 5 : far + 2;
        grow.start = grow.end = pos + (!left && i ? grow.characters : 0);
        model.insert (pos + (!left && i ? payload.size () : 0), payload);
        local = own (emacs_rope_storage_edit (local.get (), &grow, false, &bytes));
        check (bytes < 2048 && copy (local) == model && copy (pair) == pair_text);
      }
    check (emacs_rope_line_at (local.get (), 60 * block, &origin)
           && origin == (value == 'd' ? 7u : 5u));
    // Concurrent inverses must recover the exact overridden leaf,
    // including its line summaries, even with the same page directory.
    emacs_rope_edit_range key {at, at, &value, 1, 1};
    auto typed = own (emacs_rope_storage_edit_grouped (
      forked.get (), &key, false, at, &bytes));
    emacs_rope_edit_range back {at, at + 1, nullptr, 0, 0};
    auto prior = own (emacs_rope_storage_edit (typed.get (), &back, false, &bytes));
    check (copy (prior) == copy (forked));
    auto replay = own (emacs_rope_storage_edit (prior.get (), &key, false, &bytes));
    check (copy (replay) == copy (typed));
    unsigned char different = value + 1;
    emacs_rope_edit_range alternate {at, at, &different, 1, 1};
    auto sibling = own (emacs_rope_storage_edit (prior.get (), &alternate, false, &bytes));
    check (copy (sibling) == copy (forked).insert (at, 1, different));
    check (emacs_rope_line_at (prior.get (), 60 * block, &origin)
           && origin == (value == 'd' ? 4u : 3u));
    auto current = own (emacs_rope_replace_range (rest.get (), at, at,
                                                  part.get (), 0, block, &bytes));
    check (copy (current) == text);
    emacs_rope *fragment;
    auto redo = own (emacs_rope_cut (current.get (), at, at + block, &fragment, &bytes));
    auto deleted = own (fragment);
    check (copy (redo) == copy (rest) && copy (deleted) == copy (part));
    // A private editor branch can include byte8 escapes.  A strict
    // slice can share its unaffected pages without admitting escapes.
    unsigned char raw[] = {128, 191, 192, 255};
    emacs_rope_edit_range insert {at, at, raw, 4, 4};
    auto mixed = own (emacs_rope_storage_edit (joined.get (), &insert, true, &bytes));
    check (emacs_rope_has_byte8 (mixed.get ()));
    check (!emacs_rope_has_byte8 (joined.get ()));
    check (emacs_rope_shared_pages (mixed.get ()) > 0);
    check (copy (mixed) == text.substr (0, at) + "\xc0\x80\xc0\xbf\xc1\x80\xc1\xbf"
           + text.substr (at));
    // Cut through the run of escapes at different scalar boundaries.
    // An intermediate can outlive its two input handles.
    size_t keep = value == 'd' ? 0 : 4;
    auto intermediate = own (emacs_rope_storage_batch_step (
      mixed.get (), at + keep, mixed.get (), at + 8, &bytes));
    check (emacs_rope_has_byte8 (intermediate.get ()) == (keep != 0));
    check (emacs_rope_unicode_range (intermediate.get (), 0, at));
    check (emacs_rope_unicode_range (intermediate.get (), at, at + 1) == !keep);
    check (emacs_rope_unicode_range (intermediate.get (), at + keep / 2,
                                     text.size () + keep / 2));
    check (copy (intermediate) == copy (mixed).substr (0, at + keep) + text.substr (at));
    auto rejoined = own (emacs_rope_storage_batch_step (
      intermediate.get (), at, extra.get (), at, &bytes));
    check (!emacs_rope_has_byte8 (rejoined.get ()) && copy (rejoined) == copy (extra));
    check (!emacs_rope_slice (mixed.get (), 1, text.size (), &bytes));
    check (!emacs_rope_cut (mixed.get (), at, at + 4, &fragment, &bytes));
    check (!fragment && !bytes);
    for (size_t skip : {size_t {0}, size_t {1}})
      {
        auto remaining = own (emacs_rope_storage_cut (
          mixed.get (), at + skip, at + 4, &fragment, &bytes));
        auto undo = own (fragment);
        check (emacs_rope_has_byte8 (remaining.get ()) == bool (skip));
        check (emacs_rope_has_byte8 (undo.get ()));
        check (emacs_rope_shared_pages (remaining.get ()) > 0);
        check (!emacs_rope_replace_range (remaining.get (), at + skip, at + skip,
                                          undo.get (), 0, 4 - skip, &bytes));
        auto replay = own (emacs_rope_storage_replace_range (
          remaining.get (), at + skip, at + skip, undo.get (), 0, 4 - skip, &bytes));
        check (emacs_rope_has_byte8 (replay.get ()) && copy (replay) == copy (mixed));
        auto recut = own (emacs_rope_storage_cut (
          replay.get (), at + skip, at + 4, &fragment, &bytes));
        auto again = own (fragment);
        check (emacs_rope_has_byte8 (recut.get ()) == bool (skip));
        check (emacs_rope_has_byte8 (again.get ()) && copy (again) == copy (undo));
        check (copy (recut) == copy (remaining));
      }
    auto clean = own (emacs_rope_slice (mixed.get (), at + 4, text.size () + 4, &bytes));
    check (!emacs_rope_has_byte8 (clean.get ()) && copy (clean) == text.substr (at));
    emacs_rope_edit_range erase {at, at + 4, nullptr, 0, 0};
    auto fixed = own (emacs_rope_storage_edit (mixed.get (), &erase, false, &bytes));
    check (!emacs_rope_has_byte8 (fixed.get ()) && copy (fixed) == text);
    auto clipped = own (emacs_rope_slice (joined.get (), at - 3, at + 36, &bytes));
    check (copy (clipped) == text.substr (at - 3, 39));
    // Read both versions of the leaf at the join while a sibling
    // branch can start editing.  Verify shared and flat encodings.
    auto dos = own (emacs_rope_encode_ascii (joined.get (), at - 3, at + 36,
                                              EMACS_UTF8_CRLF, &bytes));
    auto lines = text.substr (at - 3, 39);
    lines.insert (34, "\r");
    lines.insert (11, "\r");
    check (copy (dos) == lines);
    emacs_unicode_output format {EMACS_UTF8_CRLF, false, false, false};
    std::string flat (emacs_rope_encoded_size (joined.get (), at - 3, at + 36,
                                                format), ' ');
    check (emacs_rope_encode_exact (joined.get (), at - 3, at + 36, format,
                                     reinterpret_cast<unsigned char *> (flat.data ()),
                                     flat.size ()) && flat == lines);
    format.utf16 = true;
    auto wide = own (emacs_rope_storage_encode_fragment (
      joined.get (), at - 3, at + 36, format, 0, &bytes));
    auto output = copy (wide);
    check (output.size () == lines.size () * 2);
    for (size_t i = 0; i < lines.size (); ++i)
      check (!output[2 * i] && output[2 * i + 1] == lines[i]);
    format.signature = true;
    auto signed_text = own (emacs_rope_storage_encode_fragment (
      joined.get (), at - 3, at + 36, format, 0, &bytes));
    auto escaped = copy (signed_text);
    check (escaped == "\xc1\xbe\xc1\xbf" + output);
    auto encoded = own (emacs_rope_storage_replace_range (
      mixed.get (), at + 1, at + 3, signed_text.get (), 0, output.size () + 2, &bytes));
    check (emacs_rope_has_byte8 (encoded.get ()) && emacs_rope_shared_pages (encoded.get ()));
    auto stored = copy (mixed);
    stored.replace (at + 2, 4, escaped);
    check (copy (encoded) == stored && copy (joined) == text);
    check (!emacs_rope_replace_range (mixed.get (), at, at + 4, joined.get (),
                                      at, at + 1, &bytes));
    check (!emacs_rope_replace_range (joined.get (), at, at + 1, mixed.get (),
                                      at, at + 4, &bytes));
    auto copied = own (emacs_rope_storage_replace_range (
      joined.get (), at, at, mixed.get (), at, at + 4, &bytes));
    check (emacs_rope_has_byte8 (copied.get ()) && copy (copied) == copy (mixed));
    check (emacs_rope_copied (copied.get ()) == 0);
    auto shared = RopeRef::retain (copied.get ());
    check (shared == copied);
    copied.reset ();
    check (emacs_rope_has_byte8 (shared.get ()) && copy (shared) == copy (mixed));
    check (emacs_rope_shared_pages (shared.get ()) && !emacs_rope_copied (shared.get ()));
    check (!emacs_rope_slice (shared.get (), 0, emacs_rope_end (shared.get ()).character,
                              &bytes));
    auto overlap = own (emacs_rope_storage_replace_range (
      mixed.get (), at, at + 2, mixed.get (), at + 1, at + 3, &bytes));
    auto duplicate = copy (mixed);
    duplicate.replace (at, 4, duplicate.substr (at + 2, 4));
    check (copy (overlap) == duplicate);
    auto strict = own (emacs_rope_storage_replace_range (
      mixed.get (), at, at + 5, mixed.get (), at + 4, at + 5, &bytes));
    check (!emacs_rope_has_byte8 (strict.get ()) && copy (strict) == text);
    auto partway = own (emacs_rope_storage_replace_range (
      mixed.get (), at + 1, at + 3, joined.get (), at, at + 1, &bytes));
    check (emacs_rope_has_byte8 (partway.get ()));
    check (copy (partway) == text.substr (0, at) + "\xc0\x80" + text[at] + "\xc1\xbf"
           + text.substr (at));
    auto restored = own (emacs_rope_storage_replace_range (
      partway.get (), at, at + 4, joined.get (), at, at + 1, &bytes));
    check (!emacs_rope_has_byte8 (restored.get ()) && copy (restored) == text);
    check (emacs_rope_shared_pages (restored.get ()) > 0);
    auto stats = emacs_rope_line_statistics (joined.get ());
    check (stats.lines == 3 && stats.longest == text.size () - at - 32);
    current = joined;
    for (size_t i = 2; i < 500; ++i)
      {
        if (expected[at + i] == '\n')
          continue;
        current = change (current, at + i, value);
        expected[at + i] = value;
      }
    for (int i = 0; i < 2; ++i)
      {
        size_t n = expected.size (), bytes;
        emacs_rope_edit_range edit {n, n, &value, 1, 1};
        current = own (emacs_rope_edit (current.get (), &edit, 1, nullptr, &bytes));
        expected += value;
      }
    current = change (current, expected.size () - 3, 'z');
    expected[expected.size () - 3] = 'z';
    current = change (current, at + 501, 'q');
    expected[at + 501] = 'q';
    emacs_rope_range line;
    check (emacs_rope_line_range (current.get (), 1, &line)
           && line.start.byte == at + 9 && line.end.byte == at + 32);
    check (copy (current) == expected && copy (saved) == text && copy (joined) == text);
  };
  std::jthread first (branch, 'd'), second (branch, 'e');
}

// Each site replaces one original ASCII scalar.  A flat table of
// replacements is enough to check the logical 4 GiB document without
// materializing it, including positions on both sides of page edges.
static void
directory_branches ()
{
  if (sizeof (size_t) < 8)
    return;
  using Root = RopeRef;
  auto own = [] (emacs_rope *p) {
    check (p != nullptr);
    return Root (p);
  };
  constexpr size_t mib = 1 << 20;
  std::string seed (mib, 'x');
  size_t allocated;
  auto base = own (emacs_rope_from_utf8 (
    reinterpret_cast<const unsigned char *> (seed.data ()), seed.size (), &allocated));
  for (int i = 0; i < 12; ++i)
    {
      const emacs_rope *parts[] = {base.get (), base.get ()};
      base = own (emacs_rope_insert (nullptr, 0, parts, 2, &allocated));
    }
  constexpr size_t length = 4096 * mib;
  check (emacs_rope_end (base.get ()).byte == length);
  auto exercise = [&] (unsigned key) {
    struct Piece { std::string_view text; size_t chars, units; };
    constexpr Piece choices[] = {{"x", 1, 1}, {"", 0, 0}, {"中", 1, 1},
                                 {"🙂", 1, 2}, {"\n", 1, 1}, {"a🙂\n", 3, 4}};
    std::array<Piece, 63> model;
    model.fill (choices[0]);
    auto site = [] (size_t i) { return (i + 1) * 64 * mib + (i * 9973 % 65537) - 32768; };
    auto root = base;
    std::mt19937 rng (key);
    for (size_t step = 0; step < 400; ++step)
      {
        size_t index = rng () % model.size (), at = site (index);
        for (size_t i = 0; i < index; ++i)
          at = at - 1 + model[i].chars;
        auto value = choices[rng () % std::size (choices)];
        if (value.text == model[index].text)
          continue;
        emacs_rope_edit_range edit {at, at + model[index].chars,
          reinterpret_cast<const unsigned char *> (value.text.data ()),
          value.text.size (), value.chars};
        size_t cost;
        root = own (emacs_rope_storage_edit (root.get (), &edit, false, &cost));
        check (cost < 128 * 1024 && emacs_rope_shared_pages (root.get ()) >= 4000);
        model[index] = value;
        size_t bytes = 0, chars = 0, units = 0, feeds = 0, last = 0, longest = 0;
        for (size_t i = 0; i < model.size (); ++i)
          {
            auto p = model[i];
            size_t gap = site (i) - (i ? site (i - 1) + 1 : 0);
            bytes += gap;
            chars += gap;
            units += gap;
            size_t n;
            check (emacs_rope_byte_offset (root.get (), chars, &n) && n == bytes);
            check (emacs_rope_character_at_byte (root.get (), bytes, &n) && n == chars);
            check (emacs_rope_utf16_offset (root.get (), chars, &n) && n == units);
            check (emacs_rope_utf16_character (root.get (), units, &n) && n == chars);
            check (emacs_rope_line_at (root.get (), chars, &n) && n == feeds);
            std::string expected = "xx" + std::string (p.text) + "xx";
            std::string actual (expected.size (), ' ');
            check (emacs_rope_copy (root.get (), bytes - 2, bytes + p.text.size () + 2,
                                    reinterpret_cast<unsigned char *> (actual.data ())));
            check (actual == expected);
            bytes += p.text.size ();
            chars += p.chars;
            units += p.units;
            if (p.text.ends_with ('\n'))
              {
                emacs_rope_range range;
                check (emacs_rope_line_range (root.get (), ++feeds, &range));
                check (range.start.byte == bytes && range.start.character == chars);
                longest = std::max (longest, bytes - last - 1);
                last = bytes;
              }
          }
        bytes += length - site (model.size () - 1) - 1;
        auto stats = emacs_rope_line_statistics (root.get ());
        check (stats.lines == feeds + 1 && stats.content_bytes == bytes - feeds);
        check (stats.longest == std::max (longest, bytes - last));
        check (emacs_rope_line_feeds (base.get ()) == 0);
      }
  };
  std::jthread one (exercise, 17), two (exercise, 1337);
}

// Only reader-owned references remain after the barrier.  Exercise
// concurrent retain/release and last-owner destruction on either thread.
static void
handoff ()
{
  const unsigned char bytes[] = "漢𠀀";
  size_t allocated;
  auto source = emacs_rope_from_utf8 (bytes, sizeof bytes - 1, &allocated);
  check (source && !emacs_rope_retain (nullptr));
  std::barrier ready (3);
  auto read = [&ready] (RopeRef owned) {
    ready.arrive_and_wait ();
    for (int i = 0; i < 10000; ++i)
      {
        auto copy = owned;
        auto same = RopeRef::retain (copy.get ());
        check (same == owned);
        copy.reset ();
        owned = std::move (same);
        check (!same && emacs_rope_end (owned.get ()).character == 2);
        size_t off;
        check (emacs_rope_byte_offset (owned.get (), 1, &off) && off == 3);
      }
  };
  std::jthread a (read, RopeRef::retain (source)), b (read, RopeRef::retain (source));
  emacs_rope_release (source);
  ready.arrive_and_wait ();
}

// Both branches compete for the same unused tail.  A losing writer
// must detach, and no later claim may change a published byte.
static void
binary_append_branches ()
{
  auto append = [] (const RopeRef &root, unsigned char byte) {
    size_t cost, end = emacs_rope_end (root.get ()).byte;
    RopeRef next (emacs_rope_binary_edit (root.get (), end, end, &byte, 1,
                                          nullptr, 0, &cost));
    check (next.get () && emacs_rope_end (next.get ()).byte == end + 1);
    return next;
  };
  size_t cost;
  RopeRef empty (emacs_rope_from_utf8 (nullptr, 0, &cost));
  auto shared = append (append (empty, 'a'), 'b');
  std::barrier start (2);
  auto write = [&] (unsigned char value) {
    auto root = shared;
    start.arrive_and_wait ();
    for (size_t i = 0; i < 20000; ++i)
      root = append (root, value);
    check (emacs_rope_binary_utf8_p (root.get ()) == (value < 128));
    size_t leaves = 0;
    for (size_t pos = 0; pos < 20002; )
      {
        size_t first, last;
        auto data = emacs_rope_leaf (root.get (), pos, &first, &last);
        check (data && first == pos && last > pos && last <= 20002);
        for (; pos < last; ++pos)
          check (data[pos - first] == (pos < 2 ? 'a' + pos : value));
        ++leaves;
      }
    check (leaves <= 4);
    unsigned char original[2];
    check (emacs_rope_end (shared.get ()).byte == 2
           && emacs_rope_copy (shared.get (), 0, 2, original)
           && original[0] == 'a' && original[1] == 'b');
  };
  std::jthread ascii (write, 'x'), binary (write, 255);
}

// Race two writers at the same interior byte boundary. The old suffix
// must move in each branch's index without moving in the original.
static void
binary_interior_branches ()
{
  size_t cost;
  auto insert = [] (const RopeRef &base, size_t at, std::string_view bytes) {
    size_t allocated;
    RopeRef next (emacs_rope_binary_edit (
      base.get (), at, at, reinterpret_cast<const unsigned char *> (bytes.data ()),
      bytes.size (), nullptr, 0, &allocated));
    check (next.get () && allocated);
    return next;
  };
  auto verify = [] (const RopeRef &root, const std::string &expected) {
    std::string actual (expected.size (), ' ');
    check (emacs_rope_end (root.get ()).byte == expected.size ());
    check (emacs_rope_copy (root.get (), 0, actual.size (),
                            reinterpret_cast<unsigned char *> (actual.data ())));
    check (actual == expected);
  };
  // Split a scalar, backspace in stages and recover the sealed text
  // directory even after the original handle has gone away.
  {
    auto erase = [&] (const RopeRef &root, size_t first, size_t last) {
      RopeRef next (emacs_rope_binary_edit (root.get (), first, last, nullptr,
                                            0, nullptr, 0, &cost));
      check (next.get () && !emacs_rope_copied (next.get ()));
      return next;
    };
    std::string text = "A🙂B";
    RopeRef root (emacs_rope_from_utf8 (
      reinterpret_cast<const unsigned char *> (text.data ()), text.size (), &cost));
    size_t n;
    auto data = emacs_rope_span (root.get (), 0, &n);
    check (n == text.size ());
    root = insert (root, 3, "ab");
    auto typed = insert (root, 5, "cd");
    check (!emacs_rope_binary_utf8_p (typed.get ()));
    auto restored = erase (erase (typed, 6, 7), 3, 6);
    verify (restored, text);
    check (emacs_rope_binary_utf8_p (restored.get ()));
    check (emacs_rope_span (restored.get (), 0, &n) == data && n == text.size ());
    verify (typed, text.substr (0, 3) + "abcd" + text.substr (3));
    auto moved = insert (typed, text.size () + 4, "!");
    verify (erase (moved, 3, 7), text + "!");
    auto opaque = erase (insert (root, 0, "X"), 0, 1);
    verify (opaque, text.substr (0, 3) + "ab" + text.substr (3));
    check (!emacs_rope_binary_utf8_p (opaque.get ()));
  }
  // A full checkpoint per insertion, with directory pages on both sides.
  // Keep every version alive until two append blocks have filled.
  {
    constexpr size_t at = 66 * EMACS_ROPE_BLOCK_BYTES + 7;
    std::string initial (2 * at, 'a');
    initial.back () = '\n';
    std::vector<RopeRef> versions;
    versions.emplace_back (emacs_rope_from_utf8 (
      reinterpret_cast<const unsigned char *> (initial.data ()), initial.size (), &cost));
    check (versions.back ().get ());
    std::string chunk = "🙂\n" + std::string (1019, 'x');
    for (size_t i = 0; i < 18; ++i)
      versions.push_back (insert (versions.back (), at + i * chunk.size (), chunk));
    for (size_t i = versions.size (); i-- > 0; )
      {
        auto root = versions.back ().get ();
        size_t bytes = at + i * chunk.size (), chars = at + i * 1021;
        size_t offset, units;
        check (emacs_rope_binary_utf8_p (root));
        check (emacs_rope_byte_offset (root, chars, &offset) && offset == bytes);
        check (emacs_rope_utf16_offset (root, chars, &units) && units == chars + i);
        check (emacs_rope_line_feeds (root) == i + 1);
        check (emacs_rope_line_statistics (root).longest == (i ? at + 1018 : 2 * at - 1));
        std::string expected;
        for (size_t j = 0; j < i; ++j)
          expected += chunk;
        verify (versions.back (), initial.substr (0, at) + expected + initial.substr (at));
        versions.pop_back ();
      }
  }

  const unsigned char text[] = "Lxy";
  RopeRef original (emacs_rope_from_utf8 (text, 3, &cost));
  auto shared = insert (insert (original, 1, "a"), 2, "b");
  // The final leaf and the growing interior leaf both have length two.
  auto moved = insert (shared, 5, "!");
  verify (moved, "Labxy!");
  verify (shared, "Labxy");

  std::barrier start (2);
  auto branch = [&] (std::string_view value, bool valid) {
    auto root = shared;
    std::string expected = "Lab";
    start.arrive_and_wait ();
    for (size_t i = 0; i < 20000; ++i)
      {
        root = insert (root, expected.size (), value);
        expected += value;
        if (i % 1024 == 0)
          verify (shared, "Labxy");
      }
    check (emacs_rope_binary_utf8_p (root.get ()) == valid);
    size_t leaves = 0;
    for (size_t pos = 1; pos < expected.size (); ++leaves)
      {
        size_t n;
        check (emacs_rope_span (root.get (), pos, &n) && n);
        pos += n;
      }
    // Allow a short initial leaf for the writer losing the first claim.
    check (leaves <= (valid ? 14 : 6));
    if (valid)
      {
        size_t units, offset;
        check (emacs_rope_line_feeds (root.get ()) == 20000);
        check (emacs_rope_byte_offset (root.get (), 40003, &offset)
               && offset == expected.size ());
        check (emacs_rope_utf16_offset (root.get (), 40005, &units)
               && units == 60005);
      }
    verify (root, expected + "xy");
    verify (shared, "Labxy");
    verify (original, "Lxy");
  };
  std::jthread unicode (branch, "🙂\n", true);
  std::jthread opaque (branch, std::string_view ("\xff\0", 2), false);
}

int main ()
{
  binary_interior_branches ();
  binary_append_branches ();
  handoff ();
  directory_branches ();
  rewrite_branches ();
  std::string original (32767, 'a');
  original += "𠀀中\n";
  original.append (32768, 'z');
  Buffer writer (original);
  auto base = writer.snapshot ();
  std::barrier start (3);
  auto read = [&, base] {
    Buffer branch (base);
    check (branch.snapshot ().text ().span (0).data () == base.text ().span (0).data ());
    Transaction foreign (base);
    foreign.insert (0, "!");
    check (branch.snapshot ().revision () == base.revision ());
    check (branch.commit (foreign) == Result::stale);
    Transaction edit (branch.snapshot ());
    edit.insert (32768, "分支");
    start.arrive_and_wait ();
    check (branch.commit (edit) == Result::committed);
    for (int i = 0; i < 48; ++i)
      {
        compare (base, original);
        check (branch.undo () && branch.redo ());
        check (branch.snapshot ().text ().read (32768, 32770) == "分支");
      }
  };
  std::jthread first (read), second (read);
  std::mt19937 rng (1337);
  constexpr std::array<std::string_view, 7> tokens {
    "中", "a", "𠀀", "か", "\n", "\u0301", std::string_view ("\0", 1)
  };
  std::vector<std::string_view> model {"𠀀", "中", "\n"};
  auto flat = [&] {
    std::string bytes = original.substr (0, 32767);
    for (auto scalar : model) bytes += scalar;
    return bytes + original.substr (32775);
  };
  start.arrive_and_wait ();
  for (int i = 0; i < 1200; ++i)
    {
      size_t at = rng () % (model.size () + 1);
      size_t count = std::min<size_t> (rng () % 3, model.size () - at);
      auto added = tokens[rng () % tokens.size ()];
      Transaction tx (writer.snapshot ());
      tx.replace (32767 + at, 32767 + at + count, added);
      check (writer.commit (tx) == Result::committed);
      if (i % 17 == 0)
        {
          check (writer.undo ());
          compare (writer.snapshot (), flat ());
          check (writer.redo ());
        }
      model.erase (model.begin () + at, model.begin () + at + count);
      model.insert (model.begin () + at, added);
      if (i % 23 == 0)
        compare (writer.snapshot (), flat ());
      check (writer.commit (tx) == Result::stale);
    }
  compare (writer.snapshot (), flat ());
}
