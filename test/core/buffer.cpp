// SPDX-License-Identifier: GPL-3.0-or-later
#include "buffer.hpp"
#include "blake3.h"

#include <algorithm>
#include <cstdlib>
#include <random>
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

// A flat string per node, explicit children and an independent leaf
// eviction rule.  The writer itself stores only the two edge deques.
static void
random_history ()
{
  struct Node
  {
    std::string text;
    std::uint64_t parent, last_undo;
    std::vector<std::uint64_t> children;
  };
  std::mt19937 rng (421);
  for (size_t limit : {1, 3, 17, 64})
    {
      Buffer b ("中", limit);
      std::vector<Node> tree (2);
      tree[1].text = "中";
      std::uint64_t at = 1, root = 1, revision = 1;
      size_t retained = 0;
      for (int i = 0; i < 3000; ++i)
        {
          auto &n = tree[at];
          auto options = b.redo_branches ();
          check (options == n.children);
          auto op = rng () % 10;
          if (op < 4 && at != root)
            {
              check (b.undo ());
              n.last_undo = ++revision;
              auto &siblings = tree[n.parent].children;
              std::erase (siblings, at);
              siblings.insert (siblings.begin (), at);
              at = n.parent;
            }
          else if (op < 7 && !options.empty ())
            {
              size_t index = rng () % options.size ();
              check (index ? b.redo (options[index]) : b.redo ());
              at = options[index];
              ++revision;
            }
          else
            {
              auto text = n.text;
              auto pos = rng () % (text.size () - 2);
              auto removed = rng () % (text.size () - 2 - pos);
              char c = 'a' + rng () % 26;
              Transaction edit (b.snapshot ());
              edit.replace (1 + pos, 1 + pos + removed, std::string (1, c));
              check (b.commit (edit) == Result::committed);
              text.replace (3 + pos, removed, 1, c);
              n.children.insert (n.children.begin (), ++revision);
              tree.resize (revision + 1);
              tree[revision] = {text, at, 0, {}};
              at = revision;
              if (++retained > limit)
                {
                  std::uint64_t leaf = 0;
                  for (auto j = root; j < at; ++j)
                    if (tree[j].last_undo && tree[j].children.empty ()
                        && (!leaf || tree[j].last_undo < tree[leaf].last_undo))
                      leaf = j;
                  if (leaf)
                    {
                      std::erase (tree[tree[leaf].parent].children, leaf);
                      tree[leaf] = {};
                    }
                  else
                    {
                      check (tree[root].children.size () == 1);
                      root = tree[root].children.front ();
                    }
                  --retained;
                }
            }
          check (b.snapshot ().revision () == revision);
          verify (b.snapshot (), tree[at].text);
        }
    }
}

static void
branch_history ()
{
  Buffer b ("a中😀z", 4);
  auto anchor = b.track (2, EMACS_POSITION_AFTER);
  auto view = b.view ();
  view.narrow (1, 3);
  view.move (2);
  Transaction cut (b.snapshot ());
  cut.erase (1, 3);
  check (b.commit (cut) == Result::committed);
  auto left = b.snapshot ();
  auto late = b.track (1, EMACS_POSITION_BEFORE);
  Transaction add (left);
  add.insert (1, "ß");
  check (b.commit (add) == Result::committed);
  auto leaf = b.snapshot ();
  check (b.undo () && b.undo ());
  check (anchor->position () == 2 && anchor->byte_position () == 4);
  check (view.positions ().point.charpos == 2);
  Transaction exchange (b.snapshot ());
  exchange.transpose (0, 1, 3, 4);
  check (b.commit (exchange) == Result::committed);
  auto right = b.snapshot ();
  verify (right, "z中😀a");
  check (!b.redo () && !b.redo (leaf.revision ()));
  check (b.undo ());
  auto choices = b.redo_branches ();
  check (choices == std::vector<std::uint64_t> {right.revision (), left.revision ()});
  auto base = b.snapshot ();
  check (!b.redo (0) && !b.redo (leaf.revision ()) && !b.redo (UINT64_MAX));
  check (b.snapshot ().revision () == base.revision ());
  check (b.commit (exchange) == Result::stale && b.redo_branches () == choices);
  check (b.redo (left.revision ()));
  check (b.snapshot ().text ().span (0).data () == left.text ().span (0).data ());
  check (b.snapshot ().revision () > base.revision () && b.commit (add) == Result::stale);
  check (anchor->position () == 1 && late->position () == 1);
  check (b.redo () && !b.redo ());
  verify (b.snapshot (), "aßz");
  check (b.undo () && b.undo () && b.redo (right.revision ()));
  verify (b.snapshot (), "z中😀a");
  check (b.undo () && b.redo () && b.undo ());
  check (b.redo_branches () == choices);

  // Evict the oldest leaf before its parent, retaining the active path.
  for (int i = 0; i < 2; ++i)
    {
      Transaction next (b.snapshot ());
      next.insert (0, "x");
      check (b.commit (next) == Result::committed);
    }
  check (b.undo () && b.undo () && b.redo (left.revision ()));
  check (!b.redo () && b.redo_branches ().empty ());
  verify (leaf, "aßz");
  b.reset ("reset");
  check (!b.redo () && !b.undo () && b.redo_branches ().empty ());
  check (!anchor->position () && !view.live ());
}

static void
shared_transactions ()
{
  Buffer doc ("<ab中>");
  auto view = doc.view ();
  view.narrow (1, 4);
  auto mark = doc.track (4, EMACS_POSITION_AFTER);
  auto old = doc.snapshot ();
  Transaction tx (old);
  std::string payload (3 * EMACS_ROPE_BLOCK_BYTES, 'x');
  payload += "𠀀";
  {
    Buffer donor (payload);
    auto part = donor.snapshot ();
    tx.replace (1, 2, part.text ());
    tx.replace (2, 3, "語");
    tx.replace (3, 4, part.text ());
  }
  auto expected = "<" + payload + "語" + payload + ">";
  check (view.commit (tx, expected.size () - 1) == Result::too_large);
  check (doc.snapshot ().revision () == old.revision () && !doc.undo ());
  check (view.commit (tx, expected.size ()) == Result::committed);
  auto next = doc.snapshot ();
  verify (next, expected);
  check (next.text ().span (1).data ()
         == next.text ().span (1 + payload.size () + 3).data ());
  check (next.text ().copied () < 128 && mark->byte_position () == expected.size () - 1);
  check (doc.undo () && mark->byte_position () == 6);
  check (view.commit (tx) == Result::stale);
  verify (doc.snapshot (), "<ab中>");
  check (doc.redo ());
  verify (doc.snapshot (), expected);
  Transaction restricted (doc.snapshot ());
  restricted.replace (0, 1, old.text ());
  check (view.commit (restricted) == Result::invalid);
  Transaction single (doc.snapshot ());
  single.replace (0, next.text ().characters (), old.text ());
  check (doc.commit (single) == Result::committed);
  verify (doc.snapshot (), "<ab中>");
  check (doc.undo ());
  verify (doc.snapshot (), expected);
}

static void
bounded_transactions ()
{
  Buffer doc ("𠀀字a");
  auto marker = doc.track (1, EMACS_POSITION_BEFORE);
  Transaction first (doc.snapshot ());
  first.insert (3, "!");
  check (doc.commit (first) == Result::committed && doc.undo ());
  auto original = doc.snapshot ();
  Transaction tx (original);
  tx.erase (0, 1);
  tx.insert (3, "é");
  check (doc.commit (tx, 5) == Result::too_large);
  check (doc.snapshot ().revision () == original.revision ());
  check (marker->position () == 1 && marker->byte_position () == 4);
  verify (doc.snapshot (), "𠀀字a");
  check (doc.redo ());
  verify (doc.snapshot (), "𠀀字a!");
  check (doc.undo ());
  check (doc.commit (tx, 6) == Result::stale);
  Transaction retry (doc.snapshot ());
  retry.erase (0, 1);
  retry.insert (3, "é");
  check (doc.commit (retry, 6) == Result::committed && !doc.redo ());
  verify (doc.snapshot (), "字aé");
  check (marker->position () == 0 && marker->byte_position () == 0);
  check (doc.undo () && marker->byte_position () == 4);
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
  auto check_bytes = [&] {
    for (auto &marker : markers)
      if (marker)
        check (marker->byte_position () == b.snapshot ().text ().byte_offset (*marker->position ()));
  };
  check_bytes ();
  Transaction batch (b.snapshot ());
  batch.replace (1, 3, "新");
  batch.insert (4, "😺z");
  check (b.commit (batch, 1) == Result::too_large);
  for (size_t i = 0; i < markers.size (); ++i)
    check (markers[i]->position () == i / 3);
  check (b.commit (batch) == Result::committed);
  verify (b.snapshot (), "a新b😺zc");
  check_bytes ();
  const size_t expected[] = {0,0,0, 1,1,1, 1,1,2, 2,2,2, 3,5,5, 6,6,6};
  check (b.commit (batch) == Result::stale);
  for (size_t i = 0; i < markers.size (); ++i)
    check (markers[i]->position () == expected[i]);
  auto late = b.track (4, EMACS_POSITION_AFTER);
  check (b.undo () && late->position () == 4 && late->byte_position () == 9);
  check_bytes ();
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
  check (!before->byte_position () && !after->byte_position ());
  Handle orphan;
  {
    Buffer tmp ("", 0);
    orphan = tmp.track (0, EMACS_POSITION_POINT);
    Transaction add (tmp.snapshot ());
    add.insert (0, "😀");
    check (tmp.commit (add) == Result::committed && orphan->position () == 1);
  }
  check (!orphan->position () && !orphan->byte_position ());
}

static void
transpositions ()
{
  // The original characters also identify every possible marker.
  Buffer b ("abcdef");
  std::vector<std::shared_ptr<const Marker>> markers;
  for (size_t i = 0; i <= 6; ++i)
    markers.push_back (b.track (i, EMACS_POSITION_AFTER));
  for (size_t a = 0; a <= 6; ++a)
    for (size_t x = a; x <= 6; ++x)
      for (size_t y = x; y <= 6; ++y)
        for (size_t d = y; d <= 6; ++d)
          {
            Transaction tx (b.snapshot ());
            tx.transpose (a, x, y, d);
            check (b.commit (tx) == Result::committed);
            std::string s = "abcdef";
            auto result = s.substr (0, a) + s.substr (y, d - y)
              + s.substr (x, y - x) + s.substr (a, x - a) + s.substr (d);
            verify (b.snapshot (), result);
            for (size_t i = 0; i < 6; ++i)
              check (markers[i]->position () == result.find (s[i]));
            check (markers[6]->position () == 6);
            auto late = b.track (2, EMACS_POSITION_POINT);
            check (b.undo () && late->position () == s.find (result[2]));
            for (size_t i = 0; i <= 6; ++i)
              check (markers[i]->position () == i);
          }

  Buffer mixed ("前𠀀xyかな한後");
  auto old = mixed.snapshot ();
  auto moving = mixed.track (1, EMACS_POSITION_BEFORE);
  auto middle = mixed.track (2, EMACS_POSITION_AFTER);
  Transaction tx (old), overlap (old), past (old), both (old);
  overlap.transpose (0, 3, 2, 4);
  past.transpose (0, 2, 4, 9);
  both.insert (0, "a");
  both.transpose (0, 2, 4, 6);
  check (mixed.commit (overlap) == Result::invalid);
  check (mixed.commit (past) == Result::invalid);
  check (mixed.commit (both) == Result::invalid);
  tx.transpose (1, 2, 4, 7);
  check (mixed.commit (tx, 1) == Result::too_large && !mixed.undo ());
  check (mixed.commit (tx) == Result::committed);
  check (mixed.commit (tx) == Result::stale);
  auto swapped = mixed.snapshot ();
  verify (swapped, "前かな한xy𠀀後");
  check (moving->position () == 6 && moving->byte_position () == 14);
  check (middle->position () == 4 && middle->byte_position () == 12);
  check (swapped.text ().copied () == 0);
  check (swapped.text ().span (3).data () == old.text ().span (9).data ());
  auto created = mixed.track (6, EMACS_POSITION_AFTER);
  check (mixed.undo ());
  check (moving->byte_position () == 3 && created->byte_position () == 3);
  check (middle->byte_position () == 7);
  verify (mixed.snapshot (), "前𠀀xyかな한後");
  verify (swapped, "前かな한xy𠀀後");
  check (mixed.redo () && moving->byte_position () == 14);
  check (created->byte_position () == 14 && !mixed.redo ());
  verify (mixed.snapshot (), "前かな한xy𠀀後");
}

static void
writing_view ()
{
  Buffer b ("a漢𠀀한z");
  auto writer = b.view ();
  auto sibling = b.view ();
  writer.narrow (1, 4);
  writer.move (2);
  sibling.move (2);
  Transaction batch (b.snapshot ());
  batch.replace (1, 3, "日本");
  batch.insert (4, "𠀀");
  check (writer.commit (batch, 1) == Result::too_large);
  check (writer.positions ().point.bytepos == 4 && writer.positions ().end.bytepos == 11);
  check (writer.commit (batch) == Result::committed);
  auto pos = writer.positions ();
  check (pos.begin.charpos == 1 && pos.begin.bytepos == 1);
  check (pos.point.charpos == 3 && pos.point.bytepos == 7);
  check (pos.end.charpos == 5 && pos.end.bytepos == 14);
  check (sibling.positions ().point.bytepos == 1);
  check (writer.text ().read (0, 4) == "日本한𠀀");
  check (b.undo ());
  check (writer.positions ().point.bytepos == 4 && writer.positions ().end.bytepos == 11);
  check (sibling.positions ().point.bytepos == 4);

  check (b.redo ());
  check (writer.positions ().point.bytepos == 7 && writer.positions ().end.bytepos == 14);
  check (sibling.positions ().point.bytepos == 1);
  check (b.undo ());
  writer.narrow (2, 2);
  Transaction add (b.snapshot ());
  add.insert (2, "𠀀");
  check (writer.commit (add) == Result::committed);
  pos = writer.positions ();
  check (pos.begin.bytepos == 4 && pos.point.bytepos == 8 && pos.end.bytepos == 8);
  check (sibling.positions ().point.bytepos == 4);
  check (b.undo () && writer.text ().bytes () == 0);
  // A document-wide edit has no writing point, even after a view commit.
  Transaction external (b.snapshot ());
  external.insert (2, "字");
  check (b.commit (external) == Result::committed && !b.redo ());
  check (writer.positions ().point.bytepos == 4 && writer.positions ().end.bytepos == 7);
}

static void
views ()
{
  Buffer b ("a漢𠀀한z");
  auto writer = b.view ();
  auto sibling = b.view ();
  sibling.move (5);
  sibling.narrow (4, 1);
  auto pos = sibling.positions ();
  check (pos.begin.bytepos == 1 && pos.end.bytepos == 11);
  check (pos.point.charpos == 4 && pos.point.bytepos == 11);
  try { sibling.move (0); std::abort (); }
  catch (const std::out_of_range &) {}
  try { sibling.narrow (0, 6); std::abort (); }
  catch (const std::out_of_range &) {}
  auto frozen = sibling.text ();
  check (frozen.copied () == 0 && frozen.read (0, 3) == "漢𠀀한");
  writer.move (2);
  sibling.move (2);
  Transaction outside (b.snapshot ());
  outside.insert (2, "字");
  outside.erase (4, 5);
  check (sibling.commit (outside) == Result::invalid);
  check (b.snapshot ().revision () == 1 && !b.undo ());
  Transaction add (b.snapshot ());
  add.insert (2, "文");
  check (writer.commit (add, 1) == Result::too_large);
  check (writer.commit (add) == Result::committed);
  check (writer.positions ().point.charpos == 3 && writer.positions ().point.bytepos == 7);
  check (sibling.positions ().point.charpos == 2 && sibling.positions ().end.bytepos == 14);
  check (sibling.commit (add) == Result::stale);
  check (b.undo ());
  Transaction remove (b.snapshot ());
  remove.erase (0, 5);
  check (writer.commit (remove) == Result::committed);
  check (sibling.text ().bytes () == 0);
  check (b.undo ());
  check (sibling.positions ().point.bytepos == 4 && sibling.positions ().end.bytepos == 11);
  check (sibling.text ().read (0, 3) == "漢𠀀한");
  sibling.widen ();
  Transaction flip (b.snapshot ());
  flip.transpose (0, 1, 2, 4);
  check (writer.commit (flip) == Result::committed);
  check (sibling.text ().characters () == 5);
  check (b.undo ());
  sibling.narrow (0, 2);
  sibling.move (0);
  Transaction again (b.snapshot ());
  again.transpose (0, 1, 2, 4);
  check (writer.commit (again) == Result::committed);
  check (b.undo ());
  check (sibling.positions ().begin.charpos == 0 && sibling.positions ().end.charpos == 2);
  check (sibling.positions ().point.charpos == 0);
  Transaction cut (b.snapshot ());
  cut.erase (0, 2);
  check (writer.commit (cut) == Result::committed);
  sibling.widen ();
  sibling.move (3);
  check (b.undo ());
  check (sibling.positions ().point.charpos == 5 && sibling.positions ().point.bytepos == 12);
  check (sibling.text ().characters () == 5);
  b.reset ("新");
  check (!writer.live () && !sibling.live ());
  check (sibling.commit (add) == Result::stale);
  try { sibling.widen (); std::abort (); }
  catch (const std::logic_error &) {}
  check (frozen.read (0, 3) == "漢𠀀한");
  auto expired = Buffer ("temporary").view ();
  check (!expired.live ());
}

static void
replay_anchors ()
{
  Buffer doc ("ab中de𠀀gh", 2);
  Transaction tx (doc.snapshot ());
  tx.insert (0, "123");
  tx.replace (2, 4, "語");
  tx.insert (6, "甲乙丙");
  check (doc.commit (tx) == Result::committed);
  auto late = doc.track (9, EMACS_POSITION_BEFORE);
  auto moved = doc.view ();
  moved.move (9);
  check (doc.undo ());
  auto restored = doc.track (3, EMACS_POSITION_AFTER);
  moved.move (1);
  check (doc.redo ());
  check (late->position () == 9 && late->byte_position () == 16);
  check (moved.positions ().point.charpos == 4);
  check (doc.undo ());
  check (restored->position () == 3 && restored->byte_position () == 5);
  check (doc.redo ());
  check (doc.undo ());
  Transaction divergence (doc.snapshot ());
  divergence.erase (1, 2);
  check (doc.commit (divergence) == Result::committed && !doc.redo ());
}

static void
published_splices ()
{
  for (size_t history : {0, 2})
    {
      Buffer doc ("a中b𠀀cdef", history);
      auto view = doc.view ();
      view.narrow (1, 7);
      Transaction tx (doc.snapshot ());
      tx.replace (2, 3, "Test");
      tx.insert (5, "🙂");
      std::vector<emacs_rope_delta> applied;
      check (view.commit (tx, SIZE_MAX, &applied) == Result::committed);
      check (applied.size () == 2);
      check (applied[0].start == 2 && applied[0].end == 3
             && applied[0].characters == 4 && applied[0].first_byte == 4);
      check (applied[1].start == 5 && applied[1].end == 5
             && applied[1].characters == 1 && applied[1].bytes == 4);
      check (view.commit (tx, SIZE_MAX, &applied) == Result::stale);
      Transaction tx2 (doc.snapshot ());
      tx2.insert (0, "x");
      check (view.commit (tx2, SIZE_MAX, &applied) == Result::invalid);
      check (applied.size () == 2 && applied[1].start == 5);
      if (history)
        {
          check (doc.undo () && doc.snapshot ().text ().read (0, 8) == "a中b𠀀cdef");
          check (doc.redo () && doc.snapshot ().text ().read (0, 12) == "a中Test𠀀c🙂def");
        }
    }
}

int
main ()
{
  published_splices ();
  random_history ();
  branch_history ();
  shared_transactions ();
  bounded_transactions ();
  replay_anchors ();
  writing_view ();
  views ();
  {
    auto text = Buffer ("語𠀀한").snapshot ().text ();
    check (text.byte_offset (2) == 7 && text.character_at_byte (6) == 1);
    check (text.utf16_offset (2) == 3 && !text.character_at_utf16 (2));
    check (text.character_at_utf16 (3) == 2 && text.character_at_byte (10) == 3);
    check (!text.byte_offset (4) && !text.character_at_byte (11));
    check (!text.utf16_offset (4) && !text.character_at_utf16 (5));
  }
  {
    Buffer doc ("a\n中\n𠀀");
    auto old = doc.snapshot ();
    Transaction edit (old);
    edit.erase (1, 2);
    edit.insert (5, "\n");
    check (doc.commit (edit) == Result::committed);
    auto current = doc.snapshot ();
    auto stats = current.text ().line_statistics ();
    check (stats.lines == 2 && stats.longest == 4 && stats.content_bytes == 8);
    check (old.text ().line_statistics ().lines == 3);
    check (current.text ().slice (1, 3).line_statistics ().longest == 3);
    check (doc.undo () && doc.snapshot ().text ().line_statistics ().lines == 3);
    check (current.text ().line_statistics ().lines == 2);
  }
  transpositions ();
  cursor_edits ();
  positions ();
  Buffer b ("中😀abc", 2), other ("中😀abc");
  auto first = b.snapshot ();
  check (first.text ().read (1, 2) == "😀");
  Buffer branch (first);
  Transaction tx (first);
  tx.insert (0, "!");
  check (branch.commit (tx) == Result::stale);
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
  check (b.redo () && !b.redo ());
  check (b.snapshot ().text ().span (0).data () == second.text ().span (0).data ());
  check (b.undo ());
  b.reset ("");
  check (!b.redo ());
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
