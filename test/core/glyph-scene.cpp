// SPDX-License-Identifier: GPL-3.0-or-later
#include "glyph-scene.h"
#include <array>
#include <atomic>
#include <barrier>
#include <limits>
#include <thread>

#define CHECK(condition) do { if (!(condition)) return __LINE__; } while (false)

static bool
verify (const emacs::glyph_scene &frame, unsigned serial)
{
  if (frame.commands ().size () != 128 || frame.glyphs ().size () != 128 * 256)
    return false;
  unsigned i = 0;
  for (const auto &cmd : frame.commands ())
    {
      if (cmd.font != i % 3 || cmd.first != i * 256 || cmd.count != 256
          || cmd.ink != serial || cmd.scale != 1.5)
        return false;
      unsigned j = 0;
      for (const auto &g : frame.glyphs ().subspan (cmd.first, cmd.count))
        {
          if (g.glyph != j || g.phase != j % 4 || g.x != static_cast<int> (j) - 3
              || g.baseline != static_cast<int> (i + serial))
            return false;
          ++j;
        }
      ++i;
    }
  return true;
}

int
main ()
{
  emacs::glyph_recorder recorder;
  CHECK (!recorder.freeze ());
  std::array<emacs_scene_glyph, 256> input {};
  CHECK (!recorder.append (1, 2, 0, {}));
  CHECK (!recorder.append (1, std::numeric_limits<double>::infinity (), 0, input));
  CHECK (!recorder.append (1, 0, 0, input));
  CHECK (recorder.append (1, 2, 0, input));
  input.back ().phase = 4;
  CHECK (!recorder.append (1, 2, 0, input));
  CHECK (recorder.size () == 1);
  recorder.clear ();
  CHECK (!recorder.size ());

  auto build = [&] (unsigned serial) {
    for (unsigned i = 0; i < 128; ++i)
      {
        for (int j = 0; j < 256; ++j)
          input[j] = {uint16_t (j), uint16_t (j % 4), j - 3, int (i + serial)};
        if (!recorder.append (i % 3, 1.5, serial, input))
          return false;
      }
    return true;
  };
  CHECK (build (1));
  auto first = recorder.freeze ();
  CHECK (first && !recorder.size ());
  std::barrier gate (3);
  std::atomic<bool> ok = true;
  auto read = [&] {
    gate.arrive_and_wait ();
    for (int i = 0; i < 100; ++i)
      if (!verify (*first, 1))
        ok = false;
  };
  std::jthread left (read), right (read);
  gate.arrive_and_wait ();
  for (unsigned i = 2; i < 102; ++i)
    {
      CHECK (build (i));
      auto next = recorder.freeze ();
      CHECK (next && verify (*next, i));
    }
  left.join ();
  right.join ();
  CHECK (ok && verify (*first, 1));
}
