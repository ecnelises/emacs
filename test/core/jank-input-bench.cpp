// SPDX-License-Identifier: GPL-3.0-or-later
#include "jank.h"
#include <algorithm>
#include <array>
#include <cstdio>

int main ()
{
  constexpr int count = 200000;
  std::array<double, 11> samples;
  for (auto &sample : samples)
    {
      jank_clear ();
      jank_frames frames {};
      auto start = jank_clock ();
      for (int i = 0; i < count; ++i)
        {
          jank_input_from (jank_clock ());
          auto f = jank_frame_start ();
          jank_track_frame (&frames, f);
          jank_finish_frame (&frames, f.id, JANK_PRESENT, f.start + 9100000,
                             f.start + 9000000);
        }
      sample = double (jank_clock () - start) / count;
      if (jank_session_get (JANK_DISPLAY).count != count || frames.count)
        return 1;
    }
  std::sort (samples.begin (), samples.end ());
  std::printf ("%.2f ns per input and frame\n", samples[samples.size () / 2]);
}
