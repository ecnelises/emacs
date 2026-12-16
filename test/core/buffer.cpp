// SPDX-License-Identifier: GPL-3.0-or-later
#include "buffer.hpp"
#include "blake3.h"

#include <cstdlib>
#include <stdexcept>

using namespace emacs::text;

static void
check (bool ok)
{
  if (!ok)
    std::abort ();
}

static void
verify (Snapshot s, std::string_view bytes)
{
  auto &text = s.text ();
  check (text.bytes () == bytes.size ());
  check (text.read (0, text.characters ()) == bytes);
  check (text.span (bytes.size ()).empty ());
  char flat[65], tree[65];
  emacs_blake3_hex (reinterpret_cast<const unsigned char *> (bytes.data ()),
                    bytes.size (), flat);
  text.digest (tree);
  check (std::string_view (tree) == flat);
}

static void
cursor_edits ()
{
  // Split a large leaf inside its UTF-8 payload.  The two unaffected
  // sides keep their old bytes even after a long run of adjacent edits.
  std::string left (12000, 'x'), right (12000, 'y');
  Buffer b (left + "😀" + right, 4);
  auto initial = b.snapshot ();
  for (size_t i = 0; i < 1600; ++i)
    {
      Transaction tx (b.snapshot ());
      tx.insert (left.size () + 1 + i, "中");
      check (b.commit (tx) == Result::committed);
      auto next = b.snapshot ();
      check (next.text ().copied () <= 1024 + 3);
      check (next.text ().span (0).data () == initial.text ().span (0).data ());
      check (next.text ().span (12004 + 3 * (i + 1)).data ()
             == initial.text ().span (12004).data ());
    }
  Transaction remove (b.snapshot ());
  remove.erase (12001, 13601);
  check (b.commit (remove) == Result::committed);
  verify (b.snapshot (), left + "😀" + right);
  check (b.snapshot ().text ().copied () == 0);
  check (b.undo ());
  check (b.snapshot ().text ().read (13600, 13602) == "中y");
  verify (initial, left + "😀" + right);
}

static void
positions ()
{
  using Handle = std::shared_ptr<const Marker>;
  Buffer b ("a中😀bc");
  std::vector<Handle> markers;
  for (size_t i = 0; i <= 5; ++i)
    for (auto bias : {EMACS_POSITION_BEFORE, EMACS_POSITION_AFTER,
                      EMACS_POSITION_POINT})
      markers.push_back (b.track (i, bias));
  Transaction batch (b.snapshot ());
  batch.replace (1, 3, "新");
  batch.insert (4, "😺z");
  check (b.commit (batch, 1) == Result::too_large);
  for (size_t i = 0; i < markers.size (); ++i)
    check (markers[i]->position () == i / 3);
  check (b.commit (batch) == Result::committed);
  verify (b.snapshot (), "a新b😺zc");
  const size_t expected[] = {0,0,0, 1,1,1, 1,1,2, 2,2,2, 3,5,5, 6,6,6};
  check (b.commit (batch) == Result::stale);
  for (size_t i = 0; i < markers.size (); ++i)
    check (markers[i]->position () == expected[i]);
  auto late = b.track (4, EMACS_POSITION_AFTER);
  check (b.undo () && late->position () == 4);
  for (size_t i = 0; i < markers.size (); ++i)
    check (markers[i]->position () == i / 3);

  Transaction erase (b.snapshot ());
  erase.erase (0, 5);
  check (b.commit (erase) == Result::committed);
  for (auto &m : markers)
    check (m->position () == 0);
  auto before = b.track (0, EMACS_POSITION_BEFORE);
  auto after = b.track (0, EMACS_POSITION_AFTER);
  markers[4].reset ();
  check (b.undo () && before->position () == 0 && after->position () == 5);
  for (size_t i = 0; i < markers.size (); ++i)
    if (markers[i])
      check (markers[i]->position () == i / 3);
  try { b.track (6, EMACS_POSITION_AFTER); std::abort (); }
  catch (const std::out_of_range &) {}
  b.reset ("new");
  check (!before->position () && !after->position ());
  Handle orphan;
  {
    Buffer tmp ("", 0);
    orphan = tmp.track (0, EMACS_POSITION_POINT);
    Transaction add (tmp.snapshot ());
    add.insert (0, "😀");
    check (tmp.commit (add) == Result::committed && orphan->position () == 1);
  }
  check (!orphan->position ());
}

int
main ()
{
  {
    auto text = Buffer ("語𠀀한").snapshot ().text ();
    check (text.byte_offset (2) == 7 && text.character_at_byte (6) == 1);
    check (text.utf16_offset (2) == 3 && !text.character_at_utf16 (2));
    check (text.character_at_utf16 (3) == 2 && text.character_at_byte (10) == 3);
    check (!text.byte_offset (4) && !text.character_at_byte (11));
    check (!text.utf16_offset (4) && !text.character_at_utf16 (5));
  }
  cursor_edits ();
  positions ();
  Buffer b ("中😀abc", 2), other ("中😀abc");
  auto first = b.snapshot ();
  check (first.text ().read (1, 2) == "😀");
  Transaction tx (first);
  tx.insert (0, "!");
  tx.replace (1, 2, std::string ("x\0y", 3));
  tx.erase (3, 5);
  check (other.commit (tx) == Result::stale);
  check (b.commit (tx, 7) == Result::too_large);
  check (!b.undo ());
  check (b.commit (tx, 8) == Result::committed);
  auto second = b.snapshot ();
  verify (second, std::string ("!中x\0ya", 8));
  check (b.commit (tx) == Result::stale);
  check (b.undo ());
  verify (b.snapshot (), "中😀abc");
  check (b.snapshot ().revision () == 3 && b.commit (tx) == Result::stale);
  check (!b.undo ());
  Transaction bad (b.snapshot ());
  bad.insert (0, "prefix");
  bad.insert (1, "\xED\xA0\x80");
  check (b.commit (bad) == Result::invalid);
  Transaction overlap (b.snapshot ());
  overlap.erase (1, 3);
  overlap.erase (2, 4);
  check (b.commit (overlap) == Result::invalid);
  try { b.reset ("\xff"); std::abort (); }
  catch (const std::invalid_argument &) {}
  verify (b.snapshot (), "中😀abc");
  check (b.snapshot ().revision () == 3 && !b.undo ());
  b.reset ("");
  verify (b.snapshot (), "");
  for (int i = 0; i < 3; ++i)
    {
      Transaction add (b.snapshot ());
      add.insert (i, "字");
      check (b.commit (add) == Result::committed);
    }
  check (b.undo () && b.undo () && !b.undo ());
  verify (b.snapshot (), "字");
  verify (first, "中😀abc");
  verify (second, std::string ("!中x\0ya", 8));

  // Vary both BLAKE3 chunk alignment and UTF-8 leaf boundaries.
  std::string input (32767, 'a');
  input += "😀";
  input.append (1024 * 1024, 'b');
  auto retained = [&] {
    Buffer large (input, 0);
    auto original = large.snapshot ();
    Transaction edit (original);
    edit.insert (32768, "新");
    check (large.commit (edit) == Result::committed && !large.undo ());
    verify (original, input);
    return large.snapshot ();
  } ();
  input.insert (32771, "新");
  verify (retained, input);
  check (retained.text ().copied () < 70000);

  // The head, interior and tail all alias the original UTF-8 bytes.
  auto &text = retained.text ();
  auto view = text.slice (2, text.characters () - 2);
  check (view.copied () == 0);
  check (view.read (0, view.characters ()) == input.substr (2, input.size () - 4));
  for (size_t pos = 0; pos < view.bytes (); )
    {
      auto part = view.span (pos);
      check (!part.empty () && part.data () == text.span (pos + 2).data ());
      pos += part.size ();
    }
  auto nested = view.slice (32765, 32767);
  check (nested.read (0, 2) == "😀新" && nested.copied () == 0);
  check (view.slice (0, 0).bytes () == 0);
  check (view.slice (view.characters (), view.characters ()).bytes () == 0);
  try { view.slice (3, 2); std::abort (); }
  catch (const std::out_of_range &) {}
  try { view.slice (0, view.characters () + 1); std::abort (); }
  catch (const std::out_of_range &) {}
  auto orphan = Buffer ("a😀b").snapshot ().text ().slice (1, 2);
  check (orphan.read (0, 1) == "😀");
  auto aligned = Buffer (std::string (3 * 32768, 'x')).snapshot ();
  for (size_t a : {0u, 1u, 32768u, 32769u})
    for (size_t z : {32769u, 65536u, 65537u, 98304u})
      {
        auto range = aligned.text ().slice (a, z);
        check (range.bytes () == z - a && range.copied () == 0);
      }
}
