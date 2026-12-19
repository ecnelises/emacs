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
  if (frame.fills ().size () != EMACS_MAX_REGIONS)
    return false;
  for (unsigned k = 0; k < EMACS_MAX_REGIONS; ++k)
    {
      auto &fill = frame.fills ()[k];
      if (fill.rect.x != k || fill.rect.y != serial
          || fill.bgra != (0xff000000u | serial) || fill.kind != EMACS_FILL_DECORATION)
        return false;
    }
  unsigned i = 0;
  for (const auto &cmd : frame.commands ())
    {
      if (cmd.font != i % 3 || cmd.first != i * 256 || cmd.count != 256
          || cmd.fills_before != i + 1 || cmd.ink != serial || cmd.scale != 1.5
          || cmd.backdrop.x != i || cmd.backdrop.y != serial
          || cmd.backdrop.width != 256 || cmd.backdrop.height != 20)
        return false;
      unsigned j = 0;
      for (const auto &g : frame.glyphs ().subspan (cmd.first, cmd.count))
        {
          if (g.glyph != j || g.phase != j || g.x != static_cast<int> (j) - 3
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
  CHECK (!recorder.fill ({{0, 0, 0, 1}, 0xffffffff, EMACS_FILL_BACKGROUND}));
  CHECK (!recorder.fill ({{UINT32_MAX, 0, 1, 1}, 0xffffffff, EMACS_FILL_CURSOR}));
  CHECK (!recorder.fill ({{0, 0, 1, 1}, 0x7fffffff, EMACS_FILL_CURSOR}));
  CHECK (!recorder.fill ({{0, 0, 65536, 1}, 0xffffffff, EMACS_FILL_CURSOR}));
  CHECK (!recorder.fill ({{0, 0, 8, 1}, 0xffffffff, EMACS_FILL_DOTS, 3}));
  CHECK (!recorder.fill ({{0, 0, 8, 3}, 0xffffffff, EMACS_FILL_DASHES, 12}));
  CHECK (!recorder.fill ({{0, 0, 8, 4}, 0xffffffff, EMACS_FILL_WAVE, 4}));
  CHECK (!recorder.fill ({{0, 0, 8, 1}, 0xffffffff, EMACS_FILL_CURSOR, 2}));
  CHECK (recorder.fill ({{0, 0, 8, 1}, 0xffffffff, EMACS_FILL_DASHES, 12}));
  auto pattern = recorder.freeze ();
  CHECK (pattern && pattern->fills ().size () == 1 && pattern->fills ()[0].period == 12);
  CHECK (recorder.fill ({{0, 0, 2, 20}, 0xff123456, EMACS_FILL_CURSOR}));
  auto cursor = recorder.freeze ();
  CHECK (cursor && cursor->commands ().empty () && cursor->fills ().size () == 1);
  CHECK (recorder.fill ({{0, 0, 8, 20}, 0xff123456, EMACS_FILL_BACKGROUND}));
  std::array<emacs_scene_glyph, 256> input {};
  CHECK (!recorder.append (1, 2, 0, {}));
  CHECK (!recorder.append (1, std::numeric_limits<double>::infinity (), 0, input));
  CHECK (!recorder.append (1, 0, 0, input));
  CHECK (recorder.append (1, 2, 0, input));
  input.back ().phase = EMACS_GLYPH_PHASES;
  CHECK (!recorder.append (1, 2, 0, input));
  CHECK (recorder.size () == 1);
  recorder.clear ();
  CHECK (!recorder.size () && !recorder.fill_count ());

  input.back ().phase = 0;
  CHECK (recorder.append (1, 2, 0, input));
  CHECK (recorder.fill ({{0, 0, 8, 20}, 0xff123456, EMACS_FILL_BACKGROUND}));
  CHECK (!recorder.append (2, 0, 0, input));
  CHECK (recorder.fill ({{0, 18, 8, 1}, 0xff002244, EMACS_FILL_DECORATION}));
  CHECK (recorder.append (2, 2, 0, input));
  CHECK (recorder.append (3, 2, 0, input));
  CHECK (recorder.fill ({{1, 1, 1, 20}, 0xff123456, EMACS_FILL_CURSOR}));
  auto mixed = recorder.freeze ();
  CHECK (mixed && mixed->commands ().size () == 3 && mixed->fills ().size () == 3);
  CHECK (!mixed->commands ()[0].fills_before && mixed->commands ()[1].fills_before == 2
         && mixed->commands ()[2].fills_before == 2);
  CHECK (mixed->fills ().back ().kind == EMACS_FILL_CURSOR);

  auto build = [&] (unsigned serial) {
    for (unsigned i = 0; i < EMACS_MAX_REGIONS; ++i)
      {
        if (!recorder.fill ({{i, serial, 1, 1}, 0xff000000u | serial, EMACS_FILL_DECORATION}))
          return false;
        for (int j = 0; j < 256; ++j)
          input[j] = {uint16_t (j), uint16_t (j), j - 3, int (i + serial)};
        if (!recorder.append (i % 3, 1.5, serial, input, {i, serial, 256, 20}))
          return false;
      }
    return !recorder.fill ({{1, 1, 2, 20}, 0xff123456, EMACS_FILL_CURSOR});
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
