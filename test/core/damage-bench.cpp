// SPDX-License-Identifier: GPL-3.0-or-later
#include "damage.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

// Alternate two buffers.  Each writer missed exactly the preceding edit.
static std::vector<unsigned char>
measure (size_t width, size_t height, bool full, bool incremental, bool clipped = false)
{
  using namespace std::chrono;
  const emacs_surface_layout layout {width, height, width * 4};
  const size_t bytes = layout.stride * height;
  std::vector<unsigned char> source (bytes, 42), writer (source);
  emacs_damage stale {};
  std::vector<double> samples;
  for (size_t i = 0; i < 160; ++i)
    {
      const auto start = steady_clock::now ();
      if (incremental)
        emacs_surface_repair (layout, source.data (), writer.data (), &stale);
      else
        std::memcpy (writer.data (), source.data (), bytes);

      emacs_damage clips {};
      uint64_t bands = UINT64_MAX;
      if (full)
        {
          std::memset (writer.data (), i, bytes);
          if (clipped)
            emacs_damage_clip (&clips, width, bands, 0, width);
        }
      else
        {
          const size_t top = i * 17 % (height - 16);
          const size_t left = i * 113 % width;
          for (size_t y = top; y < top + 16; ++y)
            writer[y * layout.stride + left * 4] ^= 255;
          if (incremental)
            bands = emacs_damage_bands (height, top, top + 16);
          if (clipped)
            emacs_damage_clip (&clips, width, bands, left, left + 1);
        }

      if (clipped)
        emacs_surface_diff_tiles (layout, source.data (), writer.data (), bands,
                                  &clips, &stale);
      else if (incremental)
        emacs_surface_diff (layout, source.data (), writer.data (), bands,
                            &stale);
      source.swap (writer);
      duration<double, std::micro> elapsed = steady_clock::now () - start;
      if (i >= 10)
        samples.push_back (elapsed.count ());
    }
  std::sort (samples.begin (), samples.end ());
  std::printf ("%zux%zu %s %s p50 %.1f us p95 %.1f us\n", width, height,
               full ? "full" : "cursor", clipped ? "repair+tiles"
               : incremental ? "repair+scan" : "copy",
               samples[75], samples[142]);
  return source;
}

static std::vector<unsigned char>
scroll (unsigned width, bool dense, bool compare)
{
  using namespace std::chrono;
  unsigned height = width * 9 / 16;
  const emacs_surface_layout layout {width, height, width * 4};
  std::vector<unsigned char> pixels (layout.stride * height);
  for (unsigned y = 0; y < height; ++y)
    for (unsigned x = 0; x < layout.stride; ++x)
      pixels[y * layout.stride + x] = (x < 64 || dense) ? y : (y % 32) ^ x;
  std::vector<double> samples;
  std::vector<double> finish;
  size_t written = 0;
  auto last = pixels;
  emacs_damage changes {};
  emacs_scroll_blit verified {};
  for (unsigned i = 0; i < 110; ++i)
    {
      unsigned from = i % 2 ? 32 : 0, to = 32 - from;
      emacs_scroll_blit move {0, from, to, width, height - 32};
      last = pixels;
      emacs_scroll_trace trace {};
      auto start = steady_clock::now ();
      size_t bytes = (height - 32) * layout.stride;
      if (compare && i)
        bytes = emacs_scroll_surface (layout, pixels.data (), move, verified, &changes, 0, &trace);
      else
        for (unsigned j = 0; j < height - 32; ++j)
          {
            unsigned row = to ? height - 33 - j : j;
            std::memmove (pixels.data () + (row + to) * layout.stride,
                          pixels.data () + (row + from) * layout.stride, layout.stride);
          }
      duration<double, std::micro> elapsed = steady_clock::now () - start;
      emacs_scroll_plan plan {1, {move}};
      const auto submitted = steady_clock::now ();
      emacs_surface_finish (layout, last.data (), pixels.data (), UINT64_MAX, nullptr,
                            compare ? &trace : nullptr, 0, &changes, &plan);
      duration<double, std::micro> scanned = steady_clock::now () - submitted;
      verified = plan.count ? plan.moves[0] : emacs_scroll_blit {};
      if (i >= 10)
        {
          samples.push_back (elapsed.count ());
          finish.push_back (scanned.count ());
          written += bytes;
        }
    }
  std::sort (samples.begin (), samples.end ());
  std::sort (finish.begin (), finish.end ());
  std::printf ("%u scroll %s %s p50 %.1f us p95 %.1f us %zu bytes finish %.1f/%.1f us\n", width,
               dense ? "dense" : "sparse", compare ? "reuse" : "move",
               samples[49], samples[94], written / 100, finish[49], finish[94]);
  return pixels;
}

// Alternate two writers.  The idle one is missing exactly the last
// frame's changes.  Include both repair and scroll in the timed section.
static std::vector<unsigned char>
repair_scroll (unsigned width, bool dense, bool fused, bool original = false)
{
  using namespace std::chrono;
  unsigned height = width * 9 / 16;
  const emacs_surface_layout layout {width, height, width * 4};
  std::vector<unsigned char> latest (layout.stride * height);
  for (unsigned y = 0; y < height; ++y)
    for (unsigned x = 0; x < layout.stride; ++x)
      latest[y * layout.stride + x] = (dense || x < 64) ? y : (y % 32) ^ x;
  auto writer = latest;
  std::vector<double> samples;
  size_t total = 0;
  emacs_damage stale {};
  emacs_scroll_blit verified {};
  for (unsigned i = 0; i < 110; ++i)
    {
      unsigned from = i % 2 ? 32 : 0, to = 32 - from;
      emacs_scroll_blit move {0, from, to, width, height - 32};
      emacs_scroll_trace trace {};
      size_t repaired = 0, copied;
      const auto start = steady_clock::now ();
      if (!i)
        {
          copied = layout.stride * move.height;
          std::memmove (writer.data () + to * layout.stride,
                        writer.data () + from * layout.stride, copied);
        }
      else if (fused)
        copied = emacs_repair_and_scroll (layout, writer.data (), move, verified,
                                          &stale, 0, &trace, latest.data (), &stale, &repaired,
                                          original);
      else
        {
          repaired = emacs_surface_repair (layout, latest.data (), writer.data (), &stale);
          copied = emacs_scroll_surface (layout, writer.data (), move, verified,
                                         &stale, 0, &trace);
        }
      duration<double, std::micro> elapsed = steady_clock::now () - start;
      emacs_scroll_plan plan {1, {move}};
      emacs_surface_finish (layout, latest.data (), writer.data (), UINT64_MAX, nullptr,
                            i ? &trace : nullptr, 0, &stale, &plan);
      if (copied == SIZE_MAX || plan.count != 1)
        std::abort ();
      verified = plan.moves[0];
      latest.swap (writer);
      if (i >= 10)
        {
          samples.push_back (elapsed.count ());
          total += repaired + copied;
        }
    }
  std::sort (samples.begin (), samples.end ());
  std::printf ("%u repair-scroll %s %s p50 %.1f us p95 %.1f us %zu bytes\n", width,
               dense ? "dense" : "sparse", original ? "retained" : fused ? "fused" : "separate",
               samples[49], samples[94], total / 100);
  return latest;
}

// AppKit can group two identical editor steps in one frame.  Alternate
// two writers and replenish the exposed strip after each step.
static std::vector<unsigned char>
paired (unsigned width, bool dense, bool fused)
{
  using namespace std::chrono;
  constexpr unsigned step = 32;
  unsigned height = width * 9 / 16;
  emacs_surface_layout layout {width, height, width * 4};
  emacs_scroll_blit move {0, step, 0, width, height - step};
  std::vector<unsigned char> latest (layout.stride * height);
  auto paint = [&] (unsigned char *line, unsigned row) {
    for (size_t x = 0; x < layout.stride; ++x)
      line[x] = (dense || x < 64) ? row : (row % step) ^ x;
  };
  for (unsigned y = 0; y < height; ++y)
    paint (latest.data () + y * layout.stride, y);
  auto writer = latest;
  emacs_damage stale {};
  emacs_scroll_steps cache {};
  const uint64_t writes = emacs_damage_bands (height, height - step, height);
  std::vector<double> samples;
  size_t total = 0;
  for (unsigned i = 0; i < 110; ++i)
    {
      emacs_scroll_trace trace {};
      size_t repaired, copied;
      auto start = steady_clock::now ();
      if (fused)
        copied = emacs_repair_and_repeat (layout, writer.data (), move, writes,
                                          &cache, 0, &trace, latest.data (), &stale, &repaired);
      else
        {
          repaired = emacs_surface_repair (layout, latest.data (), writer.data (), &stale);
          copied = emacs_scroll_repeated (layout, writer.data (), move, writes, &cache,
                                           0, &trace);
        }
      duration<double, std::micro> elapsed = steady_clock::now () - start;
      if (copied == SIZE_MAX)
        std::abort ();
      if (i >= 10)
        {
          samples.push_back (elapsed.count ());
          total += repaired + copied;
        }
      for (unsigned j = 0; j < 2; ++j)
        {
          if (j)
            emacs_scroll_repeated (layout, writer.data (), move, writes, &cache,
                                   UINT64_MAX, &trace);
          for (unsigned y = height - step; y < height; ++y)
            paint (writer.data () + y * layout.stride, y + (2 * i + j + 1) * step);
        }
      emacs_surface_diff (layout, latest.data (), writer.data (), UINT64_MAX, &stale);
      latest.swap (writer);
    }
  std::sort (samples.begin (), samples.end ());
  std::printf ("%u paired %s %s p50 %.1f us p95 %.1f us %zu bytes\n", width,
               dense ? "dense" : "sparse", fused ? "fused" : "separate",
               samples[49], samples[94], total / 100);
  return latest;
}

// First scroll in a pane, before a matching translation is cached.
// Rotate the original row copy, clipped comparison and tracked copy
// through all six orders on identical input pixels.
static void
pane_scroll (unsigned width, bool split)
{
  using namespace std::chrono;
  const unsigned height = width * 9 / 16;
  const emacs_surface_layout layout {width, height, width * 4};
  std::vector<unsigned char> old (layout.stride * height);
  for (size_t y = 0; y < height; ++y)
    std::memset (old.data () + y * layout.stride, y, 256);
  auto now = old;
  const emacs_scroll_blit move {0, 32, 0, split ? width / 2 - 3 : width, height - 32};
  uint64_t bands = emacs_damage_bands (height, 0, move.height);
  std::vector<double> samples[3];
  for (unsigned i = 0; i < 114; ++i)
    {
      emacs_damage changes[3];
      for (unsigned j = 0; j < 3; ++j)
        {
          unsigned mode = (i + (i % 2 ? 2 : 1) * j) % 3;
          now = old;
          emacs_scroll_plan plan {1, {move}};
          auto start = steady_clock::now ();
          emacs_scroll_trace trace {};
          emacs_damage clips {};
          if (mode == 2)
            {
              if (emacs_scroll_copy (layout, now.data (), move, 0, &trace) == SIZE_MAX)
                std::abort ();
              emacs_damage_merge (&clips, &trace.copied);
            }
          else
            {
              for (size_t y = 0; y < move.height; ++y)
                std::memmove (now.data () + y * layout.stride,
                              now.data () + (y + 32) * layout.stride, move.width * 4);
              if (mode == 1)
                emacs_damage_clip (&clips, width, bands, 0, move.width);
            }
          bool changed = emacs_surface_finish (layout, old.data (), now.data (), bands,
                                               mode ? &clips : nullptr,
                                               mode == 2 ? &trace : nullptr, 0,
                                               &changes[mode], &plan);
          duration<double, std::micro> elapsed = steady_clock::now () - start;
          if (!changed || plan.count != 1 || plan.moves[0].height != move.height)
            std::abort ();
          if (i >= 12)
            samples[mode].push_back (elapsed.count ());
        }
      for (unsigned mode : {1, 2})
        if (std::memcmp (&changes[0], &changes[mode], sizeof changes[0]))
          std::abort ();
    }
  for (auto &v : samples)
    std::sort (v.begin (), v.end ());
  std::printf ("%u %s first scroll bands %.1f/%.1f tiles %.1f/%.1f tracked %.1f/%.1f us\n",
               width, split ? "split" : "full", samples[0][50], samples[0][96],
               samples[1][50], samples[1][96], samples[2][50], samples[2][96]);
}

// Alternate directions before the unchanged exposed strip fills the image.
static std::vector<unsigned char>
cocoa_scroll (unsigned width, unsigned percent, bool fused)
{
  using namespace std::chrono;
  const unsigned height = width * 9 / 16;
  const emacs_surface_layout layout {width, height, width * 4};
  std::vector<unsigned char> front (layout.stride * height);
  for (unsigned y = 0; y < height; ++y)
    std::memset (front.data () + y * layout.stride, y, layout.stride * percent / 100);
  auto writer = front;
  std::vector<double> samples;
  emacs_damage stale {};
  size_t stores = 0;
  for (unsigned i = 0; i < 110; ++i)
    {
      unsigned from = i % 16 < 8 ? 32 : 0;
      emacs_scroll_blit move {0, from, 32 - from, width, height - 32};
      const auto start = steady_clock::now ();
      size_t bytes;
      if (fused)
        {
          emacs_damage dirty {};
          bytes = emacs_scroll_from_front (layout, writer.data (), front.data (), &stale,
                                           0, move, &dirty);
          stale = dirty;
        }
      else
        {
          bytes = emacs_surface_repair (layout, front.data (), writer.data (), &stale);
          emacs_scroll_trace trace;
          bytes += emacs_scroll_copy (layout, writer.data (), move, 0, &trace);
          stale = trace.copied;
        }
      front.swap (writer);
      duration<double, std::micro> elapsed = steady_clock::now () - start;
      if (i >= 10)
        {
          samples.push_back (elapsed.count ());
          stores += bytes;
        }
    }
  std::sort (samples.begin (), samples.end ());
  std::printf ("%u %u%% %s %.2f MB P50/P95 %.1f/%.1f us\n", width, percent,
               fused ? "fused" : "copy", stores / 1e8, samples[49], samples[94]);
  return front;
}

// Compare the published tile mask with an independent per-pixel oracle.
// Include a partial last tile and differing row padding.
static void
measure_damage (unsigned width, unsigned mode)
{
  using namespace std::chrono;
  const size_t height = width * 9 / 16;
  const emacs_surface_layout layout {width, height, width * 4 + 64};
  std::vector<unsigned char> front (layout.stride * height), writer (front);
  const size_t tile = ((width + 1023) / 1024) * 16;
  const size_t band = (height + 63) / 64;
  emacs_damage expected {};
  for (size_t y = 0; y < height; ++y)
    {
      writer[y * layout.stride + width * 4] = 1;
      for (size_t x = 0; x < width; ++x)
        {
          bool ink = false;
          switch (mode)
            {
            case 0: break;
            case 1: ink = x < width / 3; break;
            case 2: ink = x >= width / 3 && x < width / 2; break;
            case 3: ink = (x / tile) % 2; break;
            case 4: ink = true; break;
            case 5: ink = x < (y % band + 1) * tile || (y % band == band - 1 && x == width - 1); break;
            }
          if (ink)
            {
              writer[y * layout.stride + x * 4 + 3] = 1;
              expected.rows[y / band] |= uint64_t (1) << (x / tile);
            }
        }
    }
  std::vector<double> samples;
  for (unsigned i = 0; i < 110; ++i)
    {
      emacs_damage actual {};
      auto start = steady_clock::now ();
      bool changed = emacs_surface_diff (layout, front.data (), writer.data (),
                                         UINT64_MAX, &actual);
      duration<double, std::micro> elapsed = steady_clock::now () - start;
      if (changed != (mode != 0) || std::memcmp (&actual, &expected, sizeof actual))
        std::abort ();
      if (i >= 10)
        samples.push_back (elapsed.count ());
    }
  std::sort (samples.begin (), samples.end ());
  const char *names[] = {"equal", "prefix", "center", "striped", "full", "growing"};
  std::printf ("%u %-8s %.1f/%.1f us\n", width, names[mode], samples[49], samples[94]);
}

int
main (int argc, char **argv)
{
  if (argc == 2 && !std::strcmp (argv[1], "--diff"))
    {
      for (unsigned width : {1919, 3839})
        for (unsigned mode = 0; mode < 6; ++mode)
          measure_damage (width, mode);
      return 0;
    }
  if (argc == 2 && !std::strcmp (argv[1], "--reverse"))
    {
      for (unsigned width : {1920, 3840})
        for (bool dense : {false, true})
          {
            auto reference = repair_scroll (width, dense, true);
            if (reference != repair_scroll (width, dense, true, true))
              return 1;
          }
      return 0;
    }
  if (argc == 2 && !std::strcmp (argv[1], "--cocoa"))
    {
      for (unsigned width : {1920, 3840})
        for (unsigned percent : {25, 50, 100})
          if (cocoa_scroll (width, percent, false) != cocoa_scroll (width, percent, true))
            return 1;
      return 0;
    }
  for (unsigned width : {1920, 3840})
    for (bool split : {false, true})
      pane_scroll (width, split);
  for (size_t width : {1920, 3840})
    for (bool full : {false, true})
      {
        const size_t height = width * 9 / 16;
        auto baseline = measure (width, height, full, false);
        if (baseline != measure (width, height, full, true)
            || baseline != measure (width, height, full, true, true))
          return 1;
        if (paired (width, full, false) != paired (width, full, true))
          return 1;
        auto moved = scroll (width, full, false);
        if (moved != scroll (width, full, true))
          return 1;
        if (moved != repair_scroll (width, full, false)
            || moved != repair_scroll (width, full, true)
            || moved != repair_scroll (width, full, true, true))
          return 1;
      }
}
