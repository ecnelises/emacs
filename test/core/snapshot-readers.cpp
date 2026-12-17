// SPDX-License-Identifier: GPL-3.0-or-later
#include "buffer.hpp"
#include <array>
#include <barrier>
#include <cstdlib>
#include <random>
#include <thread>

using namespace emacs::text;

static void check (bool ok) { if (!ok) std::abort (); }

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

int main ()
{
  std::string original (32767, 'a');
  original += "𠀀中\n";
  original.append (32768, 'z');
  Buffer writer (original);
  auto base = writer.snapshot ();
  std::barrier start (3);
  auto read = [&, base] {
    Buffer branch (base);
    check (branch.snapshot ().text ().span (0).data () == base.text ().span (0).data ());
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
