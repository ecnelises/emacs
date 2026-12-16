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

int
main (int argc, char **argv)
{
  int mib = argc == 2 || argc == 3 ? std::atoi (argv[1]) : 0;
  if (mib != 1 && mib != 16 && mib != 100 && mib != 500)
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
  double edit = 0, undo = 0;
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
  std::printf ("%d MiB markers=%d load_ms=%.2f snapshot_ns=%.2f edit_us=%.2f undo_us=%.3f "
               "copied_bytes=%.0f peak_MiB=%.1f\n",
               mib, count, load / 1000, capture / 100, edit / 100, undo / 100,
               copied / 100.0, rss);
}
