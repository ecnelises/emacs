// SPDX-License-Identifier: GPL-3.0-or-later
#include "damage.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <vector>

// Alternate two buffers.  Each writer missed exactly the preceding edit.
static std::vector<unsigned char>
measure (size_t width, size_t height, bool full, bool incremental)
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

      uint64_t bands = UINT64_MAX;
      if (full)
        std::memset (writer.data (), i, bytes);
      else
        {
          const size_t top = i * 17 % (height - 16);
          const size_t left = i * 113 % width;
          for (size_t y = top; y < top + 16; ++y)
            writer[y * layout.stride + left * 4] ^= 255;
          if (incremental)
            bands = emacs_damage_bands (height, top, top + 16);
        }

      if (incremental)
        emacs_surface_diff (layout, source.data (), writer.data (), bands,
                            &stale);
      source.swap (writer);
      duration<double, std::micro> elapsed = steady_clock::now () - start;
      if (i >= 10)
        samples.push_back (elapsed.count ());
    }
  std::sort (samples.begin (), samples.end ());
  std::printf ("%zux%zu %s %s p50 %.1f us p95 %.1f us\n", width, height,
               full ? "full" : "cursor", incremental ? "repair+scan" : "copy",
               samples[75], samples[142]);
  return source;
}

int
main ()
{
  for (size_t width : {1920, 3840})
    for (bool full : {false, true})
      {
        const size_t height = width * 9 / 16;
        auto baseline = measure (width, height, full, false);
        if (baseline != measure (width, height, full, true))
          return 1;
      }
}
