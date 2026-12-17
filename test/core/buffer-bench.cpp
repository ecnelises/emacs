// SPDX-License-Identifier: GPL-3.0-or-later
// Run once per size so peak RSS belongs to exactly one workload.
#include "buffer.hpp"
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>

using namespace emacs::text;
using Clock = std::chrono::steady_clock;

static double
us (Clock::time_point start)
{
  return std::chrono::duration<double, std::micro> (Clock::now () - start).count ();
}

static int
restore_bench (const void *data, size_t size)
{
  // Capture a whole-buffer undo fragment and restore it into an empty
  // document.  Include both handles and their destruction, but no gap.
  size_t allocated;
  auto source = emacs_rope_from_utf8 (static_cast<const unsigned char *> (data),
                                      size, &allocated);
  auto empty = emacs_rope_from_utf8 (nullptr, 0, &allocated);
  if (!source || !empty)
    return 1;
  size_t chars = emacs_rope_end (source).character;
  constexpr int trials = 2000;
  size_t overhead = 0;
  auto start = Clock::now ();
  for (int i = 0; i < trials; ++i)
    {
      auto part = emacs_rope_slice (source, 0, chars, &allocated);
      if (!part)
        return 1;
      overhead += allocated;
      auto restored = emacs_rope_replace_range (empty, 0, 0, part, 0,
                                                chars, &allocated);
      overhead += allocated;
      emacs_rope_release (part);
      if (!restored || emacs_rope_end (restored).byte != size)
        return 1;
      emacs_rope_release (restored);
    }
  double restore = us (start);
  emacs_rope_release (source);
  emacs_rope_release (empty);
  std::printf ("%zu MiB restore_ns=%.1f restore_bytes=%zu\n",
               size >> 20, restore * 1000 / trials, overhead / trials);
  return 0;
}

int
main (int argc, char **argv)
{
  int mib = argc == 2 || argc == 3 ? std::atoi (argv[1]) : 0;
  if (mib != 1 && mib != 16 && mib != 100 && mib != 500 && mib != 1024)
    return 2;
  int count = argc == 3 ? std::atoi (argv[2]) : 0;
  if (count < 0 || count > 100000)
    return 2;
  size_t size = size_t (mib) << 20;
  FILE *file = std::tmpfile ();
  if (!file)
    return 1;
  std::string row = "😀中" + std::string (56, 'x') + "\n", block;
  for (int i = 0; i < 1024; ++i)
    block += row;
  for (size_t i = 0; i < size; i += block.size ())
    if (std::fwrite (block.data (), 1, block.size (), file) != block.size ())
      return 1;
  if (std::fflush (file))
    return 1;
  auto start = Clock::now ();
  auto data = mmap (nullptr, size, PROT_READ, MAP_PRIVATE, fileno (file), 0);
  if (data == MAP_FAILED)
    return 1;
  if (argc == 3 && std::string_view (argv[2]) == "restore")
    {
      int status = restore_bench (data, size);
      munmap (data, size);
      std::fclose (file);
      return status;
    }
  Buffer b ({static_cast<const char *> (data), size});
  munmap (data, size);
  std::fclose (file);
  double load = us (start);
  auto original = b.snapshot ();
  if (original.text ().bytes () != size || original.text ().read (0, 2) != "😀中")
    return 1;
  start = Clock::now ();
  std::uint64_t check = 0;
  for (int i = 0; i < 100000; ++i)
    check += b.snapshot ().revision ();
  double capture = us (start);
  if (check != 100000)
    return 1;
  std::vector<std::shared_ptr<const Marker>> markers;
  size_t stride = original.text ().characters () / (count + 1);
  for (int i = 0; i < count; ++i)
    markers.push_back (b.track (i * stride, EMACS_POSITION_AFTER));
  double edit = 0, undo = 0, redo = 0;
  size_t copied = 0;
  for (size_t i = 0; i < 100; ++i)
    {
      size_t at = ((i * 37) % 101) * (original.text ().characters () / 101);
      start = Clock::now ();
      Transaction tx (b.snapshot ());
      tx.insert (at, "文");
      if (b.commit (tx) != Result::committed)
        return 1;
      edit += us (start);
      auto changed = b.snapshot ();
      if (changed.text ().read (at, at + 1) != "文")
        return 1;
      copied += changed.text ().copied ();
      start = Clock::now ();
      if (!b.undo ())
        return 1;
      undo += us (start);
      if (b.snapshot ().text ().bytes () != size)
        return 1;
      start = Clock::now ();
      if (!b.redo ())
        return 1;
      redo += us (start);
      if (b.snapshot ().text ().span (0).data () != changed.text ().span (0).data ()
          || !b.undo ())
        return 1;
    }
  for (int i = 0; i < count; ++i)
    if (markers[i]->position () != i * stride)
      return 1;
  struct rusage usage {};
  if (getrusage (RUSAGE_SELF, &usage))
    return 1;
  double rss = usage.ru_maxrss / 1024.0;
#ifdef __APPLE__
  rss /= 1024;
#endif
  std::printf ("%d MiB markers=%d load_ms=%.2f snapshot_ns=%.2f edit_us=%.2f undo_us=%.3f redo_us=%.3f "
               "copied_bytes=%.0f peak_MiB=%.1f\n",
               mib, count, load / 1000, capture / 100, edit / 100, undo / 100, redo / 100,
               copied / 100.0, rss);
}
