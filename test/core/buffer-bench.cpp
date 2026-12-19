// SPDX-License-Identifier: GPL-3.0-or-later
// Run once per size so peak RSS belongs to exactly one workload.
#include "buffer.hpp"
#include <algorithm>
#include <array>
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
limit_bench (size_t size)
{
  Buffer buffer ("前𠀀後");
  auto base = buffer.snapshot ();
  Transaction tx (base);
  tx.replace (1, 2, std::string (size, 'a'));
  constexpr int trials = 5;
  auto start = Clock::now ();
  for (int i = 0; i < trials; ++i)
    if (buffer.commit (tx, size) != Result::too_large)
      return 1;
  double elapsed = us (start);
  if (buffer.snapshot ().revision () != base.revision () || buffer.undo ())
    return 1;
  std::printf ("%zu MiB rejected %.3f ms\n", size >> 20, elapsed / trials / 1000);
  return 0;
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

// Keep input generation and verification outside the timed sections.
static int
index_bench (size_t size)
{
  for (auto [name, row] : {
         std::pair {"ascii", "function call(arg) { return arg; }\n"},
         {"code", "let 名 = \"日本語한글😀\";\n"},
         {"han", "中文段落です。"},
         {"supplementary", "𠀀"}})
    {
      std::string_view line (row);
      std::string text;
      text.reserve (size);
      while (text.size () + line.size () <= size)
        text += line;
      size_t chars = 0;
      for (unsigned char c : line)
        chars += (c & 0xc0) != 0x80;
      chars *= text.size () / line.size ();
      auto data = reinterpret_cast<const unsigned char *> (text.data ());
      std::vector<unsigned char> copy (text.size ());
      std::array<double, 5> validate, capture, read;
      for (size_t i = 0; i < validate.size (); ++i)
        {
          auto start = Clock::now ();
          if (!emacs_utf8_valid (data, text.size ()))
            return 1;
          validate[i] = us (start);
          size_t allocated;
          start = Clock::now ();
          auto root = emacs_rope_capture (nullptr, chars, data, text.size (), &allocated);
          capture[i] = us (start);
          if (!root)
            return 1;
          start = Clock::now ();
          bool ok = emacs_rope_copy (root, 0, text.size (), copy.data ());
          read[i] = us (start);
          emacs_rope_release (root);
          if (!ok || !std::equal (copy.begin (), copy.end (), data))
            return 1;
        }
      auto median = [] (auto times) {
        std::ranges::sort (times);
        return times[2] / 1000;
      };
      std::printf ("%s %zu bytes validate %.3f capture %.3f read %.3f ms\n",
                   name, text.size (), median (validate), median (capture), median (read));
    }
  return 0;
}

// Split fresh leaves on one retained version.  Repeat one MiB of
// backing storage to isolate directory work from input and disk I/O.
static int
split_bench (size_t mib)
{
  std::string text (1 << 20, 'a');
  size_t bytes;
  auto seed = emacs_rope_from_utf8 (
    reinterpret_cast<const unsigned char *> (text.data ()), text.size (), &bytes);
  if (!seed)
    return 1;
  std::vector<const emacs_rope *> parts (mib, seed);
  auto root = emacs_rope_insert (nullptr, 0, parts.data (), parts.size (), &bytes);
  emacs_rope_release (seed);
  if (!root)
    return 1;
  std::array<double, 201> timings;
  std::array<size_t, 201> charges;
  size_t length = mib << 20;
  for (size_t i = 0; i < timings.size (); ++i)
    {
      size_t at = (1 + i * 37 % 201) * (length / 202) + 7;
      const unsigned char added[] = "中\n🙂";
      emacs_rope_edit_range edit {at, at, added, sizeof added - 1, 3};
      auto start = Clock::now ();
      auto next = emacs_rope_storage_edit (root, &edit, false, &charges[i]);
      timings[i] = us (start);
      if (!next || emacs_rope_end (next).byte != length + edit.bytes
          || emacs_rope_end (root).byte != length || emacs_rope_line_feeds (next) != 1)
        return 1;
      emacs_rope_release (next);
    }
  emacs_rope_release (root);
  std::ranges::sort (timings);
  std::ranges::sort (charges);
  std::printf ("%zu MiB split p50/p95 %.3f/%.3f us allocation p50/p95 %zu/%zu B\n",
               mib, timings[100], timings[190], charges[100], charges[190]);
  return 0;
}

// Keep only the baseline and the latest version. Count physical runs in
// the inserted range separately from the untouched sides of the file.
static int
binary_typing_bench (size_t size)
{
  constexpr size_t count = 20000, reads = 20;
  size_t at = size / 2 + 17, cost, copied = 0, charged = 0;
  std::vector<unsigned char> input (size, 'a'), output (count + 2);
  RopeRef original (emacs_rope_from_utf8 (input.data (), size, &cost));
  if (!original.get ())
    return 1;
  auto current = original;
  auto start = Clock::now ();
  for (size_t i = 0; i < count; ++i)
    {
      unsigned char value = i;
      RopeRef next (emacs_rope_binary_edit (current.get (), at + i, at + i,
                                            &value, 1, nullptr, 0, &cost));
      if (!next.get ())
        return 1;
      charged += cost;
      copied += emacs_rope_copied (next.get ());
      current = std::move (next);
    }
  double edits = us (start);
  start = Clock::now ();
  for (size_t i = 0; i < reads; ++i)
    if (!emacs_rope_copy (current.get (), at - 1, at + count + 1, output.data ()))
      return 1;
  double elapsed = us (start);
  size_t leaves = 0;
  for (size_t pos = at; pos < at + count; ++leaves)
    {
      size_t available;
      if (!emacs_rope_span (current.get (), pos, &available) || !available)
        return 1;
      pos += available;
    }
  if (output.front () != 'a' || output.back () != 'a'
      || emacs_rope_end (current.get ()).byte != size + count)
    return 1;
  for (size_t i = 0; i < count; ++i)
    if (output[i + 1] != static_cast<unsigned char> (i))
      return 1;
  std::printf ("%zu MiB binary writes=%zu leaves=%zu copied=%zu charged=%zu "
               "edit_ms=%.3f read_us=%.3f\n", size >> 20, count, leaves,
               copied, charged, edits / 1000, elapsed / reads);
  return 0;
}

// Exercise dispersed writes and a contiguous run starting at mid-buffer.
// A backspace pair restores the original bytes at every step.
static int
binary_overwrite_bench (size_t size, std::string_view mode)
{
  bool erase = mode == "binary-backspace";
  bool sequential = mode.starts_with ("binary-sequential");
  bool retain = mode.ends_with ("-history");
  struct Version { RopeRef root; size_t pos; unsigned char before; };
  std::vector<Version> history;
  constexpr size_t count = 20000;
  if (retain)
    history.reserve (count);
  std::vector<unsigned char> expected (size, 'a');
  size_t cost, charged = 0, copied = 0;
  RopeRef current (emacs_rope_from_utf8 (expected.data (), size, &cost));
  if (!current)
    return 1;
  auto start = Clock::now ();
  for (size_t i = 0; i < count; ++i)
    {
      size_t pos = sequential ? size / 2 + i : (i * 2654435761ULL + 17) % size;
      unsigned char value = i;
      RopeRef next (emacs_rope_binary_edit (current.get (), pos, pos + !erase,
                                            &value, 1, nullptr, 0, &cost));
      if (!next)
        return 1;
      charged += cost;
      copied += emacs_rope_copied (next.get ());
      if (retain)
        history.push_back ({std::move (current), pos, expected[pos]});
      current = std::move (next);
      if (erase)
        {
          current = RopeRef (emacs_rope_binary_edit (current.get (), pos, pos + 1,
                                                     nullptr, 0, nullptr, 0, &cost));
          if (!current)
            return 1;
          charged += cost;
          copied += emacs_rope_copied (current.get ());
        }
      else
        expected[pos] = value;
    }
  double edits = us (start);
  for (const auto &v : history)
    {
      unsigned char byte;
      if (!emacs_rope_copy (v.root.get (), v.pos, v.pos + 1, &byte) || byte != v.before)
        return 1;
    }
  if (emacs_rope_end (current.get ()).byte != size)
    return 1;
  size_t leaves = 0;
  for (size_t pos = 0; pos < size; ++leaves)
    {
      size_t n;
      auto data = emacs_rope_span (current.get (), pos, &n);
      if (!data || !n || n > size - pos
          || !std::equal (data, data + n, expected.data () + pos))
        return 1;
      pos += n;
    }
  std::printf ("%zu MiB %s edits=%zu leaves=%zu copied=%zu charged=%zu ms=%.3f\n",
               size >> 20, mode.data (), count, leaves,
               copied, charged, edits / 1000);
  return 0;
}

int
main (int argc, char **argv)
{
  int mib = argc == 2 || argc == 3 ? std::atoi (argv[1]) : 0;
  if (argc == 3 && std::string_view (argv[2]) == "split" && mib > 0 && mib <= 16384)
    return split_bench (mib);
  if (mib != 1 && mib != 16 && mib != 100 && mib != 500 && mib != 1024)
    return 2;
  int count = argc == 3 ? std::atoi (argv[2]) : 0;
  if (count < 0 || count > 100000)
    return 2;
  size_t size = size_t (mib) << 20;
  if (argc == 3)
    {
      std::string_view mode (argv[2]);
      if (mode == "binary-backspace" || mode == "binary-overwrite"
          || mode == "binary-sequential" || mode == "binary-overwrite-history"
          || mode == "binary-sequential-history")
        return binary_overwrite_bench (size, mode);
    }
  if (argc == 3 && std::string_view (argv[2]) == "binary-typing")
    return binary_typing_bench (size);
  if (argc == 3 && std::string_view (argv[2]) == "index")
    return index_bench (size);
  if (argc == 3 && std::string_view (argv[2]) == "limit")
    return limit_bench (size);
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
