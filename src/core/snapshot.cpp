// SPDX-License-Identifier: GPL-3.0-or-later
#include "snapshot.h"
#include "unicode-stream.hpp"

#include <algorithm>
#include <atomic>
#include <bit>
#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
# include <arm_neon.h>
#endif
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <numeric>
#include <vector>
#include <span>
#include <utility>
#if defined __APPLE__ || defined __linux__
# include <sys/mman.h>
# include <unistd.h>
#endif
#ifdef __APPLE__
# include <mach/mach.h>
# include <mach/mach_vm.h>
#endif

namespace {
// Line fragments on the two sides of a join form one candidate line.
// Without LF the whole range is both its leading and trailing fragment.
template<typename T> struct Lines
{
  T feeds = 0, first = 0, last = 0, longest = 0;

  template<typename U> void append (const Lines<U> &right)
  {
    longest = std::max ({longest, T (right.longest), T (last + right.first)});
    if (!feeds)
      first += right.first;
    last = right.feeds ? right.last : last + right.last;
    feeds += right.feeds;
  }
};

// Collect line lengths in the UTF-8 validation pass.  Prefix checkpoints
// split a leaf into short spans, so keep the line start relative to BASE.
struct LeafScan
{
  const unsigned char *base;
  Lines<uint16_t> lines {};
  size_t start = 0, pairs = 0;
  uint16_t escapes = 0;

  void newlines (const unsigned char *lf, size_t count)
  {
    size_t at = lf - base;
    uint16_t length = at - start;
    if (!lines.feeds)
      lines.first = length;
    lines.feeds += count;
    lines.longest = std::max (lines.longest, length);
    start = at + count;
  }
};

#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
// A lead requires continuation bytes one, two or three lanes ahead.
// Keep the previous vector to check sequences crossing a vector boundary.
// Zero padding at the end also rejects incomplete final scalars.
template<bool allow_byte8>
bool
consume_vectors (std::span<const unsigned char> bytes, size_t &remaining,
                 LeafScan *scan)
{
  const auto zero = vdupq_n_u8 (0);
  auto previous = zero, errors = zero;
  size_t escapes = 0;
  size_t chars = bytes.size (), pairs = 0;
  auto check = [&] (uint8x16_t v, const unsigned char *at) {
    // The previous block may end in an unfinished UTF-8 sequence.
    if (vmaxvq_u8 (previous | v) >= 0x80)
      {
        auto p1 = vextq_u8 (previous, v, 15);
        auto p2 = vextq_u8 (previous, v, 14);
        auto p3 = vextq_u8 (previous, v, 13);
        auto expected = vcgeq_u8 (p1, vdupq_n_u8 (0xc0))
                        | vcgeq_u8 (p2, vdupq_n_u8 (0xe0))
                        | vcgeq_u8 (p3, vdupq_n_u8 (0xf0));
        auto continuation = vceqq_u8 (vshrq_n_u8 (v, 6), vdupq_n_u8 (2));
        errors |= expected ^ continuation;
        // Track C0/C1 separately.  Exclude F5..FF, overlong encodings, surrogate code points
        // and values above U+10FFFF.
        auto below_a0 = vcltq_u8 (v, vdupq_n_u8 (0xa0));
        auto below_90 = vcltq_u8 (v, vdupq_n_u8 (0x90));
        auto raw = vceqq_u8 (vshrq_n_u8 (v, 1), vdupq_n_u8 (0x60));
        if constexpr (allow_byte8)
          escapes += vaddvq_u8 (vshrq_n_u8 (raw, 7));
        else
          errors |= raw;
        errors |= vcgtq_u8 (v, vdupq_n_u8 (0xf4))
                  | (vceqq_u8 (p1, vdupq_n_u8 (0xe0)) & below_a0)
                  | (vceqq_u8 (p1, vdupq_n_u8 (0xed)) & ~below_a0)
                  | (vceqq_u8 (p1, vdupq_n_u8 (0xf0)) & below_90)
                  | (vceqq_u8 (p1, vdupq_n_u8 (0xf4)) & ~below_90);
        chars -= vaddvq_u8 (vshrq_n_u8 (continuation, 7));
        if (scan)
          pairs += vaddvq_u8 (vshrq_n_u8 (vcgeq_u8 (v, vdupq_n_u8 (0xf0)), 7));
      }
    previous = v;
    if (scan)
      {
        // One nibble per byte.  Collapse each consecutive run of LFs.
        auto feeds = vceqq_u8 (v, vdupq_n_u8 ('\n'));
        uint64_t mask = vget_lane_u64 (vreinterpret_u64_u8 (
          vshrn_n_u16 (vreinterpretq_u16_u8 (feeds), 4)), 0);
        while (mask)
          {
            unsigned first = std::countr_zero (mask);
            unsigned count = std::countr_one (mask >> first);
            scan->newlines (at + first / 4, count / 4);
            mask &= mask + (uint64_t (1) << first);
          }
      }
  };
  while (bytes.size () >= 16)
    {
      check (vld1q_u8 (bytes.data ()), bytes.data ());
      bytes = bytes.subspan (16);
      // Bound work on malformed streams without reducing every vector.
      if ((bytes.size () & 1023) < 16 && vmaxvq_u8 (errors))
        return false;
    }
  unsigned char tail[16] {};
  std::memcpy (tail, bytes.data (), bytes.size ());
  check (vld1q_u8 (tail), bytes.data ());
  if (bytes.size () > 13)
    check (zero, bytes.data ());
  if (vmaxvq_u8 (errors) || chars > remaining)
    return false;
  remaining -= chars;
  if (scan)
    {
      scan->pairs += pairs;
      if constexpr (allow_byte8)
        scan->escapes += escapes;
    }
  return true;
}
#endif

// Emacs raw bytes, surrogate code points and characters above Unicode
// must never reach a UTF-8 consumer at the original character offsets.
bool
consume (std::span<const unsigned char> bytes, size_t &remaining, LeafScan *scan = nullptr,
         bool allow_byte8 = false)
{
#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
  if (bytes.size () >= 64)
    return allow_byte8 ? consume_vectors<true> (bytes, remaining, scan)
                       : consume_vectors<false> (bytes, remaining, scan);
#endif
  while (!bytes.empty ())
    {
      if (!remaining)
        return false;
      --remaining;
      unsigned char lead = bytes.front ();
      if (lead < 0x80)
        {
          if (scan && lead == '\n')
            scan->newlines (bytes.data (), 1);
          bytes = bytes.subspan (1);
          // Skip plain ASCII in words.  XOR turns LF into a zero
          // byte.  Subtracting one sets its high bit, and OR with
          // the original word also stops at every non-ASCII byte.
          while (bytes.size () >= 8 && remaining >= 8)
            {
              uint64_t word;
              std::memcpy (&word, bytes.data (), sizeof word);
              constexpr uint64_t ones = UINT64_MAX / 255;
              constexpr uint64_t feeds = ones * '\n';
              if (word == feeds)
                {
                  if (scan)
                    scan->newlines (bytes.data (), 8);
                }
              else if ((word | ((word ^ feeds) - ones)) & (ones * 0x80))
                break;
              remaining -= 8;
              bytes = bytes.subspan (8);
            }
          continue;
        }
      bytes = bytes.subspan (1);
      if (lead < (allow_byte8 ? 0xc0 : 0xc2) || lead > 0xf4)
        return false;
      if (allow_byte8 && lead < 0xc2 && scan)
        ++scan->escapes;
      if (scan && lead >= 0xf0)
        ++scan->pairs;
      size_t count = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
      if (bytes.size () < count)
        return false;
      unsigned char second = bytes.front ();
      if ((lead == 0xe0 && second < 0xa0)
          || (lead == 0xed && second >= 0xa0)
          || (lead == 0xf0 && second < 0x90)
          || (lead == 0xf4 && second >= 0x90))
        return false;
      for (unsigned char c : bytes.first (count))
        if ((c & 0xc0) != 0x80)
          return false;
      bytes = bytes.subspan (count);
    }
  return true;
}
}

// Exchange disjoint runs using fixed scratch space.  Equal lengths can
// straddle a storage split in the untouched middle.
void
emacs_exchange_bytes (unsigned char *a, size_t n, unsigned char *b, size_t m)
{
  unsigned char scratch[4096];
  auto swap_runs = [&] (unsigned char *p, unsigned char *q, size_t count)
    {
      while (count)
        {
          size_t chunk = std::min (count, sizeof scratch);
          std::memcpy (scratch, p, chunk);
          std::memcpy (p, q, chunk);
          std::memcpy (q, scratch, chunk);
          p += chunk;
          q += chunk;
          count -= chunk;
        }
    };

  size_t common = std::min (n, m);
  swap_runs (a, b + (m - common), common);
  if (n == m)
    return;

  // A1 A2 M B becomes B A2 M A1.  Rotate A2 past M A1.
  // A M B1 B2 becomes B2 M B1 A.  Rotate B1 before B2 M.
  auto p = n > m ? a + m : a;
  size_t left = n > m ? n - m : b - a;
  size_t right = n > m ? b - a - n + m : m - n;
  // A rotation with a large common stride can copy each block directly
  // to its final position.  Keep small strides on sequential runs.
  if (left > sizeof scratch && right > sizeof scratch)
    {
      size_t stride = std::gcd (left, right);
      if (stride >= 256)
        {
          for (size_t offset = 0; offset < stride; )
            {
              size_t chunk = std::min (stride - offset, sizeof scratch);
              std::memcpy (scratch, p + offset, chunk);
              size_t dest = offset;
              for (;;)
                {
                  size_t src = dest < right ? dest + left : dest - right;
                  if (src == offset)
                    break;
                  std::memcpy (p + dest, p + src, chunk);
                  dest = src;
                }
              std::memcpy (p + dest, scratch, chunk);
              offset += chunk;
            }
          return;
        }
    }
  while (left > sizeof scratch && right > sizeof scratch)
    {
      if (left == right)
        {
          swap_runs (p, p + left, left);
          return;
        }
      if (left < right)
        {
          swap_runs (p, p + left, left);
          p += left;
          right -= left;
        }
      else
        {
          swap_runs (p + left - right, p + left, right);
          left -= right;
        }
    }
  if (left <= right)
    {
      std::memcpy (scratch, p, left);
      std::memmove (p, p + left, right);
      std::memcpy (p + right, scratch, left);
    }
  else
    {
      std::memcpy (scratch, p + left, right);
      std::memmove (p + right, p, left);
      std::memcpy (p, scratch, right);
    }
}

// Every successful block maps 64 scalars to 64 bytes.  A high bit in
// either the input or its mapping selects the caller's scalar path.
// Do not write even a partial result on failure.
bool
emacs_ascii_map64 (const unsigned char *input, const unsigned char *table,
                   unsigned char *output, uint64_t *changes)
{
  uint64_t mask = 0;
#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
  const auto lo = vld1q_u8_x4 (table);
  const auto hi = vld1q_u8_x4 (table + 64);
  const auto src = vld1q_u8_x4 (input);
  uint8x16x4_t dst;
  auto invalid = vdupq_n_u8 (0);
  auto different = vdupq_n_u8 (0);
  for (unsigned i = 0; i < 4; ++i)
    {
      auto x = src.val[i];
      auto y = vqtbl4q_u8 (lo, x) | vqtbl4q_u8 (hi, x - vdupq_n_u8 (64));
      dst.val[i] = y;
      invalid |= x | y;
      different |= x ^ y;
    }
  if (vmaxvq_u8 (invalid) >= 128)
    return false;
  if (vmaxvq_u8 (different))
    {
      const uint8x16_t bits = {1, 2, 4, 8, 16, 32, 64, 128,
                               1, 2, 4, 8, 16, 32, 64, 128};
      for (unsigned i = 0; i < 4; ++i)
        {
          auto d = bits & ~vceqq_u8 (src.val[i], dst.val[i]);
          mask |= uint64_t (vaddv_u8 (vget_low_u8 (d))) << (16 * i);
          mask |= uint64_t (vaddv_u8 (vget_high_u8 (d))) << (16 * i + 8);
        }
      vst1q_u8_x4 (output, dst);
    }
#else
  unsigned char mapped[64];
  for (unsigned i = 0; i < 64; ++i)
    {
      unsigned char x = input[i];
      if (x >= 128 || table[x] >= 128)
        return false;
      mapped[i] = table[x];
      mask |= uint64_t (mapped[i] != x) << i;
    }
  if (mask)
    std::memcpy (output, mapped, 64);
#endif
  *changes = mask;
  return true;
}

bool
emacs_utf8_measure (const unsigned char *data, size_t bytes, size_t *characters)
{
  size_t remaining = bytes;
  if ((bytes && !data) || !consume ({data, bytes}, remaining))
    return false;
  if (characters)
    *characters = bytes - remaining;
  return true;
}

bool
emacs_utf8_valid (const unsigned char *data, size_t bytes)
{
  return emacs_utf8_measure (data, bytes, nullptr);
}

static emacs_edit_status
plan_edit_bounds (emacs_edit_plan *plan, size_t start, size_t end,
                  size_t characters, size_t limit)
{
  if (start > end || end > plan->boundary || plan->boundary > plan->characters)
    return EMACS_EDIT_RANGE;
  size_t kept = plan->characters - (end - start);
  if (kept > limit || characters > limit - kept)
    return EMACS_EDIT_OVERFLOW;
  *plan = {start, kept + characters};
  return EMACS_EDIT_OK;
}

emacs_edit_status
emacs_plan_edit (emacs_edit_plan *plan, size_t start, size_t end,
                 const unsigned char *text, size_t bytes, size_t characters,
                 size_t limit)
{
  auto next = *plan;
  auto status = plan_edit_bounds (&next, start, end, characters, limit);
  if (status != EMACS_EDIT_OK)
    return status;
  size_t remaining = characters;
  if ((bytes && !text) || !consume ({text, bytes}, remaining) || remaining)
    return EMACS_EDIT_ENCODING;
  *plan = next;
  return EMACS_EDIT_OK;
}

namespace {
using Bytes = std::span<const unsigned char>;
constexpr size_t block = EMACS_ROPE_BLOCK_BYTES;

// Borrow a contiguous source only for the duration of capture.
struct Contiguous
{
  Bytes bytes;
  unsigned char at (size_t pos) const { return bytes[pos]; }

  void transfer (size_t pos, size_t size, auto op) const
  {
    op (0, bytes.data () + pos, size);
  }

  bool matches (size_t pos, Bytes leaf) const
  {
    return std::memcmp (bytes.data () + pos, leaf.data (), leaf.size ()) == 0;
  }
};

#if defined __APPLE__ || defined __linux__
// Keep a short slice from pinning the entire input.  A leaf straddling
// a window boundary holds both owners, never overlapping mappings.
struct Mapping : Contiguous
{
  static constexpr size_t window = 1024 * 1024;
  struct Window
  {
    unsigned char *base = nullptr;
    size_t size = 0;
    ~Window ()
    {
      if (base && munmap (base, size) != 0)
        std::abort ();
    }
  };
  using Owner = std::shared_ptr<Window>;
  std::span<const Owner> windows;
  size_t offset;

  std::shared_ptr<const unsigned char[]> freeze (size_t pos, size_t n) const
  {
    size_t first = (offset + pos) / window;
    size_t last = (offset + pos + n - 1) / window;
    auto data = bytes.data () + pos;
    if (first == last)
      return {windows[first], data};
    return {std::make_shared<std::pair<Owner, Owner>> (windows[first], windows[last]),
            data};
  }
};
#endif

// Anchor each KiB at a scalar boundary.  Each checkpoint records escape counts
// and follows the immutable leaf across page splits and reused versions.
constexpr size_t stride = 1024;
static_assert (block <= UINT16_MAX);
struct Prefix
{
  uint16_t byte, character, line_feeds, units, escapes;
};

// Only a successful claim can write beyond the published end.  Every
// existing leaf keeps its byte length and checkpoint count.  A concurrent
// branch that loses the claim builds its own leaf through the normal splice.
struct AppendBlock
{
  static constexpr size_t capacity = 8 * stride;
  std::atomic<size_t> used;
  Prefix prefixes[capacity / stride - 1];
  unsigned char data[capacity];
};

// Count scalar starts in a validated span.  Its ends can split a
// scalar, including an escaped byte.  Never read beyond the span.
template<size_t N>
static inline size_t
scalar_starts (const unsigned char *p)
{
  static_assert (N == 16 || N == 64);
#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
  // Continuations are exactly the signed bytes below -64.  Each
  // matching lane contributes -1 to the horizontal sum.
  uint8x16_t sum = vdupq_n_u8 (0);
  for (size_t i = 0; i < N; i += 16)
    sum = vaddq_u8 (sum, vcltq_s8 (vreinterpretq_s8_u8 (vld1q_u8 (p + i)),
                                   vdupq_n_s8 (-64)));
  return N + vaddvq_s8 (vreinterpretq_s8_u8 (sum));
#else
  size_t count = N;
  for (size_t i = 0; i < N; i += 8)
    {
      uint64_t word;
      std::memcpy (&word, p + i, sizeof word);
      count -= std::popcount (word & ~(word << 1) & 0x8080808080808080ULL);
    }
  return count;
#endif
}

struct Leaf
{
  std::shared_ptr<const unsigned char[]> data;
  std::shared_ptr<const Prefix[]> prefixes;
  size_t size, characters;
  Lines<uint16_t> lines;
  uint32_t units;
  uint16_t escapes = 0;
  bool opaque = false; // Only a byte length is available.
  Bytes bytes () const { return {data.get (), size}; }

  // Equality at the UTF-8 width bounds proves uniformity.  With no
  // surrogate pairs, three bytes is the maximum scalar width.  An
  // average of two bytes does not distinguish mixed ASCII and CJK.
  size_t uniform_width () const
  {
    if (size == characters)
      return 1;
    if (size == 3 * characters && units == characters)
      return 3;
    return size == 4 * characters ? 4 : 0;
  }

  template<size_t N>
  void skip_groups (size_t target, size_t &character, size_t &byte) const
  {
    // Every N bytes contain at least N / 4 scalar starts.
    while (target - character >= N / 4 && size - byte >= N)
      {
        size_t starts = scalar_starts<N> (data.get () + byte);
        if (starts > target - character)
          break;
        byte += N;
        character += starts;
      }
  }

  // Start near the target for random seeks.  Dense edits can instead
  // supply their most recent scalar and byte positions in this leaf.
  size_t byte_at (size_t target, size_t character = 0, size_t byte = 0) const
  {
    if (size_t width = uniform_width ())
      return target * width;
    if (target - character > stride / 4)
      {
        auto base = prefix (target, &Prefix::character);
        if (base.character > character)
          {
            byte = base.byte;
            character = base.character;
          }
      }
    if (target - character >= 16)
      {
        // Skip whole groups of starts, then finish any split scalar
        // once before advancing the remaining short distance.
        skip_groups<64> (target, character, byte);
        skip_groups<16> (target, character, byte);
        while (byte < size && (data[byte] & 0xc0) == 0x80)
          ++byte;
      }
    for (; character < target; ++character)
      {
        unsigned char lead = data[byte];
        byte += lead < 0x80 ? 1 : lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;
      }
    return byte;
  }

  Prefix prefix (size_t target, auto member) const
  {
    if (!prefixes)
      return {};
    auto first = prefixes.get ();
    auto next = std::upper_bound (first, first + (size - 1) / stride, target,
                                  [=] (size_t n, const Prefix &p) {
                                    return n < p.*member;
                                  });
    return next == first ? Prefix {} : next[-1];
  }
};

struct Entry
{
  Leaf leaf;
  size_t end, character_end;
};

// Only private editor layouts and sample mappings permit page replacement.
// Lisp strings, files and other copy destinations always use memcpy.
static void
restore_run (unsigned char *dest, const unsigned char *src, size_t n)
{
#ifdef __APPLE__
  uintptr_t mask = vm_page_size - 1;
  uintptr_t address = reinterpret_cast<uintptr_t> (src);
  if (n >= 2 * block && !((address ^ reinterpret_cast<uintptr_t> (dest)) & mask))
    {
      size_t prefix = -address & mask;
      size_t pages = (n - prefix) & ~mask;
      if (mach_vm_copy (mach_task_self (), address + prefix, pages,
                        reinterpret_cast<uintptr_t> (dest + prefix)) == KERN_SUCCESS)
        {
          std::memcpy (dest, src, prefix);
          size_t tail = prefix + pages;
          std::memcpy (dest + tail, src + tail, n - tail);
          return;
        }
    }
#endif
  std::memcpy (dest, src, n);
}

// Page entries are relative to their page. An immutable AVL directory
// aggregates page counts and coordinates without absolute suffix offsets.
class Index
{
  static constexpr size_t width = 32;
  static_assert (width * block <= UINT32_MAX);
  // Leaf pages contain relative ends. Internal nodes own no text and
  // summarize both children, so an edit can share a whole shifted suffix.
  using Page = std::vector<Entry>;
  struct Directory;
  using Tree = std::shared_ptr<const Directory>;
  struct Directory
  {
    Tree left, right;
    Page page;
    size_t slots = 0, bytes = 0, chars = 0, units = 0, escapes = 0;
    Lines<size_t> lines;
    size_t count = 1;
    int height = 1;
  };
  // Borrowed only while descending an immutable directory. All origins
  // are in the sealed version before applying cursor overrides.
  struct Ref
  {
    const Page *page = nullptr;
    size_t first = 0, byte = 0, character = 0, line_start = 0;
    size_t units = 0, escapes_before_slot = 0;

    void skip (const Directory &tree)
    {
      first += tree.slots;
      byte += tree.bytes;
      character += tree.chars;
      line_start += tree.lines.feeds;
      units += tree.units;
      escapes_before_slot += tree.escapes;
    }
  };
  std::vector<Tree> draft;
  Tree pages;
  std::shared_ptr<Directory> tail;
  // A bounded sorted set of cursor leaves shares one sealed directory.
  // Each replacement is relative to the sealed entry, never a prior root.
  static constexpr size_t max_changes = 8;
  size_t change_count = 0;
  struct Surroundings
  {
    Lines<size_t> before, after;
    size_t byte, character;
    size_t original_bytes, original_chars, original_units, original_feeds;
  };
  struct Override : Entry
  {
    size_t slot;
    std::shared_ptr<const Surroundings> context;
  };
  std::shared_ptr<const Override[]> changed;

  std::span<const Override> changes () const
  {
    return {changed.get (), change_count};
  }

  bool modified (size_t first, size_t last) const
  {
    for (const auto &edit : changes ())
      {
        if (edit.slot >= last)
          break;
        if (edit.slot >= first)
          return true;
      }
    return false;
  }

  size_t line_origin (const Ref &ref) const
  {
    size_t line = ref.line_start;
    for (const auto &edit : changes ())
      if (ref.first > edit.slot && edit.context)
        line = line - edit.context->original_feeds + edit.leaf.lines.feeds;
    return line;
  }

  // A descending transaction has only one moving boundary.  Both
  // sides refer directly to sealed indexes, never to the preceding
  // intermediate version.  SLOT counts the leaves before the seam
  // on the left, and the discarded complete leaves on the right.
  struct Side
  {
    std::shared_ptr<const Index> index;
    size_t slot, byte, character, units, feeds;
    Leaf edge {};
  };
  struct Seam { Side left, right; };
  std::shared_ptr<const Seam> seam;

  const Entry &entry_at (const Ref &ref, size_t i) const
  {
    for (const auto &edit : changes ())
      if (edit.slot == ref.first + i)
        return edit;
    return (*ref.page)[i];
  }

  size_t slots = 0, length = 0, chars = 0, shared = 0, owned = 0, units = 0;
  Lines<size_t> lines;
  size_t escape_count = 0;

  void seal ()
  {
    if (tail)
      {
        owned += sizeof (Directory) + tail->page.capacity () * sizeof (Entry);
        draft.push_back (std::move (tail));
      }
  }

  Tree branch (const Tree &a, const Tree &b)
  {
    auto node = std::make_shared<Directory> ();
    owned += sizeof (Directory);
    node->left = a;
    node->right = b;
    node->slots = a->slots + b->slots;
    node->bytes = a->bytes + b->bytes;
    node->chars = a->chars + b->chars;
    node->units = a->units + b->units;
    node->escapes = a->escapes + b->escapes;
    node->lines = a->lines;
    node->lines.append (b->lines);
    node->count = a->count + b->count;
    node->height = 1 + std::max (a->height, b->height);
    return node;
  }

  // After a recursive concatenation the taller child grew by at most
  // one level. Rotate by copying nodes, never mutating published paths.
  Tree balance (const Tree &a, const Tree &b)
  {
    if (a->height > b->height + 1)
      {
        const auto &inner = a->right;
        if (a->left->height >= inner->height)
          return branch (a->left, branch (inner, b));
        return branch (branch (a->left, inner->left), branch (inner->right, b));
      }
    if (b->height > a->height + 1)
      {
        const auto &inner = b->left;
        if (b->right->height >= inner->height)
          return branch (branch (a, inner), b->right);
        return branch (branch (a, inner->left), branch (inner->right, b->right));
      }
    return branch (a, b);
  }

  Tree concatenate (const Tree &a, const Tree &b)
  {
    if (a->height > b->height + 1)
      return balance (a->left, concatenate (a->right, b));
    if (b->height > a->height + 1)
      return balance (concatenate (a, b->left), b->right);
    return branch (a, b);
  }

  Tree assemble (std::span<const Tree> parts)
  {
    if (parts.size () == 1)
      return parts.front ();
    size_t mid = parts.size () / 2;
    return concatenate (assemble (parts.first (mid)), assemble (parts.subspan (mid)));
  }

  template<typename Before>
  Ref seek (Before before) const
  {
    Ref origin;
    auto node = pages.get ();
    while (node->left)
      {
        Ref right = origin;
        right.skip (*node->left);
        if (before (right))
          node = node->left.get ();
        else
          {
            origin = right;
            node = node->right.get ();
          }
      }
    origin.page = &node->page;
    return origin;
  }

  Ref page_for (size_t slot) const
  {
    return seek ([slot] (const Ref &r) { return slot < r.first; });
  }

  // Start at the page covering SLOT and walk successors in order.
  // Returning false from the callback stops before the next page.
  template<typename Fn>
  static bool scan_pages (const Directory &node, Ref origin, size_t slot, Fn &fn)
  {
    if (!node.left)
      {
        origin.page = &node.page;
        return fn (origin);
      }
    if (slot < origin.first + node.left->slots
        && !scan_pages (*node.left, origin, slot, fn))
      return false;
    origin.skip (*node.left);
    return scan_pages (*node.right, origin, slot, fn);
  }

  // Joins use sealed, unjoined inputs. Count escapes in whole leaves
  // before SLOT, consulting overrides in the one partial page.
  size_t escapes_before_slot (size_t slot) const
  {
    if (!slot || !escape_count)
      return 0;
    if (slot == slots)
      return escape_count;
    const auto &ref = page_for (slot);
    size_t n = ref.escapes_before_slot;
    for (size_t i = 0; i < slot - ref.first; ++i)
      n += entry_at (ref, i).leaf.escapes;
    return n;
  }

public:
  // Retain scalar summaries but no text.  Directory identity alone
  // cannot distinguish versions with different overrides.
  struct Saved
  {
    std::weak_ptr<const Directory> directory;
    std::weak_ptr<const Override[]> entry;
    size_t count, slots, length, chars, units;
    Lines<size_t> lines;
    size_t escape_count;

    explicit Saved (const Index &index)
      : directory (index.pages), entry (index.changed), count (index.change_count),
        slots (index.slots), length (index.length), chars (index.chars),
        units (index.units), lines (index.lines), escape_count (index.escape_count)
    {}

    bool matches (const Index &index) const
    {
      return index.pages && directory.lock () == index.pages
        && count == index.change_count && entry.lock () == index.changed;
    }

    bool restore (Index &result) const
    {
      auto pages = directory.lock ();
      auto changed = entry.lock ();
      if (!pages || (count && !changed))
        return false;
      result.pages = std::move (pages);
      result.changed = std::move (changed);
      result.change_count = count;
      result.shared = result.pages->count;
      result.slots = slots;
      result.length = length;
      result.chars = chars;
      result.units = units;
      result.lines = lines;
      result.escape_count = escape_count;
      return true;
    }
  };

  struct View
  {
    const Leaf &leaf;
    size_t end, character_end;
  };

  bool mixed () const { return escape_count != 0; }
  // A range endpoint needs at most one partial checkpoint.  Joined
  // versions keep both original coordinates at the transaction seam.
  size_t escapes_before (size_t position) const
  {
    if (!position || !escape_count)
      return 0;
    if (position == chars)
      return escape_count;
    if (seam)
      {
        const auto &[a, b] = *seam;
        if (position <= a.character)
          return a.index->escapes_before (position);
        size_t from = b.character + (position - a.character);
        return escape_count - (b.index->escape_count - b.index->escapes_before (from));
      }
    size_t slot = locate (position, true);
    auto entry = (*this)[slot];
    const auto &leaf = entry.leaf;
    size_t count = escapes_before_slot (slot);
    size_t local = position - (entry.character_end - leaf.characters);
    if (!leaf.escapes || !local)
      return count;
    if (leaf.escapes == leaf.characters)
      return count + local;
    auto base = leaf.prefix (local, &Prefix::character);
    const auto *p = leaf.data.get ();
    return count + base.escapes
      + std::count_if (p + base.byte, p + leaf.byte_at (local),
                       [] (unsigned char c) { return (c & 0xfe) == 0xc0; });
  }

  // Convert a byte offset in the external binary stream to a scalar
  // boundary. Escaped octets each occupy one input byte. An interior
  // offset in a valid UTF-8 scalar advances to the next character.
  size_t decoded_position (size_t pos) const
  {
    if (pos == binary_bytes ())
      return chars;
    if (chars == binary_bytes ())
      return pos;
    if (seam)
      {
        const auto &[a, b] = *seam;
        size_t cut = a.byte - a.index->escapes_before (a.character);
        if (pos < cut)
          return a.index->decoded_position (pos);
        size_t start = b.byte - b.index->escapes_before (b.character);
        return a.character + (b.index->decoded_position (start + (pos - cut)) - b.character);
      }
    auto origin = [this] (const Ref &r) {
      return adjusted (r.first, r.byte, false) - r.escapes_before_slot;
    };
    auto ref = seek ([&] (const Ref &r) { return pos < origin (r); });
    pos -= origin (ref);
    size_t out = adjusted (ref.first, ref.character, true);
    for (size_t i = 0; i < ref.page->size (); ++i)
      {
        const auto &leaf = entry_at (ref, i).leaf;
        size_t span = leaf.size - leaf.escapes;
        if (pos >= span)
          {
            pos -= span;
            out += leaf.characters;
            continue;
          }
        if (span == leaf.characters)
          return out + pos;
        if (size_t width = leaf.uniform_width ())
          return out + (pos + width - 1) / width;
        Prefix base {};
        if (auto first = leaf.prefixes.get ())
          {
            auto next = std::upper_bound (first, first + (leaf.size - 1) / stride,
                                          pos, [] (size_t n, const Prefix &p) {
                                            return n < size_t (p.byte - p.escapes);
                                          });
            if (next != first)
              base = next[-1];
          }
        size_t input = base.byte - base.escapes;
        out += base.character;
        for (size_t at = base.byte; input < pos; ++out)
          {
            unsigned char c = leaf.data[at];
            size_t width = c < 0x80 ? 1 : c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4;
            at += width;
            input += width - ((c & 0xfe) == 0xc0);
          }
        return out;
      }
    return SIZE_MAX;
  }

  bool joined () const { return bool (seam); }

  bool can_patch_interior (size_t slot) const
  {
    // At the override limit rewrite folds the touched paths into the
    // tree. Keep the small cursor leaf available for the next edit.
    return pages && pages->count > 1 && slot + 1 < slots;
  }

  // Validate a character range without constructing a slice.  A join
  // routes at most once because its two sides are sealed indexes.
  bool unicode_range (size_t start, size_t end) const
  {
    if (start > end || end > chars)
      return false;
    if (!escape_count || start == end)
      return true;
    if (seam)
      {
        const auto &[a, b] = *seam;
        if (start < a.character
            && !a.index->unicode_range (start, std::min (end, a.character)))
          return false;
        if (end <= a.character)
          return true;
        size_t offset = start > a.character ? start - a.character : 0;
        return b.index->unicode_range (b.character + offset,
                                       b.character + (end - a.character));
      }

    size_t first = locate (start, true), last = locate (end - 1, true);
    if (first + 1 < last && escapes_before_slot (last) != escapes_before_slot (first + 1))
      return false;
    auto clean = [&] (size_t slot) {
      auto [leaf, byte_end, char_end] = (*this)[slot];
      if (!leaf.escapes)
        return true;
      size_t origin = char_end - leaf.characters;
      if (start <= origin && end >= char_end)
        return false;
      size_t from = start <= origin ? 0 : leaf.byte_at (start - origin);
      size_t to = end >= char_end ? leaf.size : leaf.byte_at (end - origin);
      const auto *data = leaf.data.get () + from;
      // C0 and C1 only occur as escape heads in indexed storage.
      return !std::memchr (data, 0xc0, to - from)
        && !std::memchr (data, 0xc1, to - from);
    };
    return clean (first) && (first == last || clean (last));
  }

  template<typename Clip>
  bool join (const Index &original, size_t prefix, const Index &result,
             size_t suffix, Clip clip)
  {
    auto split = std::make_shared<Seam> ();
    auto side = [&] (Side &s, const Index &source, size_t byte, bool left) {
      auto index = std::make_shared<Index> ();
      index->share (source);
      s.index = std::move (index);
      s.byte = byte;
      s.slot = source.locate (byte);
      if (s.slot == source.size ())
        {
          s.character = source.chars;
          s.units = source.units;
          s.feeds = source.lines.feeds;
          return true;
        }
      auto entry = source[s.slot];
      const auto &leaf = entry.leaf;
      size_t start = entry.end - leaf.size;
      size_t offset = byte - start;
      s.character = entry.character_end - leaf.characters;
      if (offset)
        {
          if ((leaf.data[offset] & 0xc0) == 0x80
              || !clip (leaf, left ? 0 : offset, left ? offset : leaf.size - offset,
                        &s.edge))
            return false;
          s.character += left ? s.edge.characters : leaf.characters - s.edge.characters;
          s.slot += left;
        }
      s.feeds = source.line_at (byte, false);
      return source.convert<false> (s.character, s.units);
    };
    auto &[a, b] = *split;
    if (!side (a, original, prefix, true) || !side (b, result, suffix, false))
      return false;
    slots = a.slot + (result.slots - b.slot);
    length = prefix + (result.length - suffix);
    chars = a.character + (result.chars - b.character);
    units = a.units + (result.units - b.units);
    lines.feeds = a.feeds + (result.lines.feeds - b.feeds);
    // Only retained portions count. A clipped edge can exclude the
    // last escape even when both source leaves contain escaped bytes.
    escape_count = original.escapes_before_slot (a.slot - (a.edge.size != 0))
      + a.edge.escapes + b.edge.escapes
      + (result.escape_count - result.escapes_before_slot (b.slot + (b.edge.size != 0)));
    shared = a.index->shared + b.index->shared;
    owned = sizeof (Seam) + 2 * sizeof (Index);
    seam = std::move (split);
    return true;
  }

  size_t exclusive_changes () const
  {
    return changed.use_count () == 1 ? change_count * sizeof (Override) : 0;
  }

  size_t size () const { return slots; }
  size_t bytes () const { return length; }
  size_t binary_bytes () const { return length - escape_count; }
  size_t characters () const { return chars; }
  size_t utf16_units () const { return units; }
  size_t line_feeds () const { return lines.feeds; }
  emacs_line_statistics statistics () const
  {
    if (seam)
      {
        // Only aggregate statistics require the longest line on both
        // sides.  Ordinary line queries use the two existing indexes.
        Lines<size_t> total;
        auto add = [&] (const auto &entry) { total.append (entry.lines); };
        auto page = [&] (const Tree &t) { add (*t); return true; };
        visit (0, slots, page, add);
        return {total.feeds + (total.last != 0), total.longest, length - total.feeds};
      }
    return {lines.feeds + (lines.last != 0), lines.longest, length - lines.feeds};
  }
  size_t shared_pages () const { return shared; }
  void reserve (size_t leaves)
  {
    draft.reserve (std::min (leaves / width + 1, size_t (32)));
  }

  size_t finish ()
  {
    seal ();
    if (!draft.empty ())
      pages = assemble (draft);
    owned += draft.capacity () * sizeof (Tree);
    std::vector<Tree> ().swap (draft);
    return owned;
  }

  // The source is sealed.  Its page counts and prefix summaries are
  // valid without rebasing, including the last partially filled page.
  void share (const Index &source)
  {
    seam = source.seam;
    pages = source.pages;
    change_count = source.change_count;
    changed = source.changed;
    shared = seam ? source.shared : pages ? pages->count : 0;
    slots = source.slots;
    length = source.length;
    chars = source.chars;
    units = source.units;
    escape_count = source.escape_count;
    lines = source.lines;
  }

  void extend (const Index &source, const Leaf &previous, Leaf leaf,
               Lines<uint16_t> suffix)
  {
    share (source);
    length += leaf.size - previous.size;
    chars += leaf.characters - previous.characters;
    units += leaf.units - previous.units;
    escape_count += leaf.escapes - previous.escapes;
    lines.append (suffix);
    const auto ref = page_for (slots - 1);
    change_count = 1;
    auto edits = std::make_shared<Override[]> (1);
    edits[0] = {{std::move (leaf), length - ref.byte, chars - ref.character}, slots - 1, {}};
    changed = std::move (edits);
    owned += sizeof (Override);
  }

  // Each cursor owns the gap on its left. Only the final cursor also
  // contributes a suffix. Adding a cursor splits one existing gap.
  void summarize (const Index &source, std::span<Override> edits, size_t at)
  {
    for (size_t i = 0; i < edits.size (); ++i)
      {
        auto &edit = edits[i];
        if (edit.context && i != at + 1)
          continue;
        size_t first = i ? edits[i - 1].slot + 1 : 0;
        const auto &ref = page_for (edit.slot);
        const auto &base = (*ref.page)[edit.slot - ref.first];
        auto sides = std::make_shared<Surroundings> ();
        sides->byte = ref.byte + base.end - base.leaf.size;
        sides->character = ref.character + base.character_end - base.leaf.characters;
        sides->original_bytes = base.leaf.size;
        sides->original_chars = base.leaf.characters;
        sides->original_units = base.leaf.units;
        sides->original_feeds = base.leaf.lines.feeds;
        auto before = [&] (const auto &item) { sides->before.append (item.lines); };
        auto prefix = [&] (const Tree &t) { before (*t); return true; };
        source.visit (first, edit.slot, prefix, before);
        if (edit.context)
          sides->after = edit.context->after;
        else if (i + 1 == edits.size ())
          {
            auto after = [&] (const auto &item) { sides->after.append (item.lines); };
            auto suffix = [&] (const Tree &t) { after (*t); return true; };
            source.visit (edit.slot + 1, slots, suffix, after);
          }
        edit.context = std::move (sides);
        owned += sizeof (Surroundings);
      }
  }

  void rewrite (const Index &source, size_t slot, const Leaf &original, Leaf leaf)
  {
    size_t at = 0;
    while (at < source.change_count && source.changed[at].slot < slot)
      ++at;
    bool insert = at == source.change_count || source.changed[at].slot != slot;
    if (source.seam || (insert && source.change_count == max_changes)
        || original.escapes != leaf.escapes)
      {
        retain (source, 0, slot);
        append (leaf);
        retain (source, slot + 1, source.size ());
        return;
      }
    share (source);
    const auto &ref = page_for (slot);
    const auto &old = source.entry_at (ref, slot - ref.first);
    length = length - old.leaf.size + leaf.size;
    chars = chars - old.leaf.characters + leaf.characters;
    units = units - old.leaf.units + leaf.units;
    size_t end = old.end - old.leaf.size + leaf.size;
    size_t char_end = old.character_end - old.leaf.characters + leaf.characters;
    change_count += insert;
    auto edits = std::make_shared_for_overwrite<Override[]> (change_count);
    for (size_t i = 0; i < change_count; ++i)
      if (i != at)
        edits[i] = source.changed[i - (insert && i > at)];
    edits[at] = {{std::move (leaf), end, char_end}, slot,
                 insert ? nullptr : source.changed[at].context};
    const auto &next = edits[at].leaf;
    if ((insert && change_count > 1)
        || next.size != old.leaf.size || next.characters != old.leaf.characters
        || next.units != old.leaf.units || next.lines.feeds != old.leaf.lines.feeds
        || next.lines.first != old.leaf.lines.first || next.lines.last != old.leaf.lines.last
        || next.lines.longest != old.leaf.lines.longest)
      {
        if (!edits[at].context)
          summarize (source, {edits.get (), change_count}, at);
        lines = {};
        for (size_t i = 0; i < change_count; ++i)
          {
            lines.append (edits[i].context->before);
            lines.append (edits[i].leaf.lines);
          }
        lines.append (edits[change_count - 1].context->after);
      }
    changed = std::move (edits);
    owned += change_count * sizeof (Override);
  }

  // The entry itself includes its new extent.  Apply only earlier deltas.
  size_t adjusted (size_t slot, size_t pos, bool scalar) const
  {
    for (const auto &edit : changes ())
      {
        if (edit.slot >= slot)
          break;
        if (edit.context)
          pos = scalar ? pos - edit.context->original_chars + edit.leaf.characters
                       : pos - edit.context->original_bytes + edit.leaf.size;
      }
    return pos;
  }

  View operator[] (size_t slot) const
  {
    if (seam)
      {
        const auto &[a, b] = *seam;
        if (slot < a.slot)
          {
            if (slot + 1 == a.slot && a.edge.size)
              return {a.edge, a.byte, a.character};
            return (*a.index)[slot];
          }
        auto entry = (*b.index)[slot - a.slot + b.slot];
        return {slot == a.slot && b.edge.size ? b.edge : entry.leaf,
                a.byte + (entry.end - b.byte),
                a.character + (entry.character_end - b.character)};
      }
    return view_at (page_for (slot), slot);
  }

  View view_at (const Ref &ref, size_t slot) const
  {
    const auto &e = entry_at (ref, slot - ref.first);
    return {e.leaf, adjusted (slot, ref.byte + e.end, false),
            adjusted (slot, ref.character + e.character_end, true)};
  }

  // Return the leaf containing POS or size() at EOF.
  size_t locate (size_t pos, bool by_character = false) const
  {
    if (pos >= (by_character ? chars : length))
      return slots;
    if (seam)
      {
        const auto &[a, b] = *seam;
        size_t cut = by_character ? a.character : a.byte;
        if (pos < cut)
          return a.index->locate (pos, by_character);
        size_t offset = pos - cut + (by_character ? b.character : b.byte);
        return a.slot + (b.index->locate (offset, by_character) - b.slot);
      }
    return locate_sealed (pos, by_character, nullptr);
  }

  // The caller has excluded EOF. Clip joined leaves in source coordinates
  // before translating the right side into the joined version.
  View lookup (size_t pos, bool by_character = false) const
  {
    if (seam)
      {
        const auto &[a, b] = *seam;
        size_t cut = by_character ? a.character : a.byte;
        if (pos < cut)
          {
            auto entry = a.index->lookup (pos, by_character);
            return entry.end > a.byte ? View {a.edge, a.byte, a.character} : entry;
          }
        auto entry = b.index->lookup (pos - cut + (by_character ? b.character : b.byte),
                                      by_character);
        bool clipped = entry.end - entry.leaf.size < b.byte;
        return {clipped ? b.edge : entry.leaf, a.byte + (entry.end - b.byte),
                a.character + (entry.character_end - b.character)};
      }
    Ref ref;
    size_t slot = locate_sealed (pos, by_character, &ref);
    return view_at (ref, slot);
  }

private:
  // Resolve the page and slot in the same descent. An override can
  // identify its slot before we have visited the directory at all.
  size_t locate_sealed (size_t pos, bool by_character, Ref *found) const
  {
    // Undo each preceding shift before comparing the next sealed origin.
    for (const auto &edit : changes ())
      {
        if (!edit.context)
          continue;
        const auto &c = *edit.context;
        size_t begin = by_character ? c.character : c.byte;
        if (pos < begin)
          break;
        size_t span = by_character ? edit.leaf.characters : edit.leaf.size;
        if (pos - begin < span)
          {
            if (found)
              *found = page_for (edit.slot);
            return edit.slot;
          }
        pos = pos - span + (by_character ? c.original_chars : c.original_bytes);
      }
    auto ref = seek ([=] (const Ref &r) {
      return pos < (by_character ? r.character : r.byte);
    });
    if (found)
      *found = ref;
    pos -= by_character ? ref.character : ref.byte;
    auto it = std::upper_bound (ref.page->begin (), ref.page->end (), pos,
                                [=] (size_t p, const Entry &e) {
                                  return p < (by_character ? e.character_end : e.end);
                                });
    // A position past the sealed page end but below this version's
    // limit belongs to the extended final slot.
    if (it == ref.page->end ())
      return slots - 1;
    return ref.first + (it - ref.page->begin ());
  }

public:
  // Find the page containing the preceding LF.  Several pages may
  // start on the same line, including pages after its last byte.
  emacs_rope_position line_start (size_t line) const
  {
    if (!line)
      return {0, 0};
    if (seam)
      {
        const auto &[a, b] = *seam;
        if (line <= a.feeds)
          return a.index->line_start (line);
        auto pos = b.index->line_start (line - a.feeds + b.feeds);
        return {a.byte + (pos.byte - b.byte), a.character + (pos.character - b.character)};
      }
    auto ref = seek ([&] (const Ref &r) { return line <= line_origin (r); });
    line -= line_origin (ref);
    for (size_t i = 0; i < ref.page->size (); ++i)
      {
        const auto &entry = entry_at (ref, i);
        const auto &leaf = entry.leaf;
        if (line > leaf.lines.feeds)
          {
            line -= leaf.lines.feeds;
            continue;
          }
        auto base = leaf.prefix (line - 1, &Prefix::line_feeds);
        line -= base.line_feeds;
        size_t byte = adjusted (ref.first + i, ref.byte + entry.end, false)
          - leaf.size + base.byte;
        size_t character = adjusted (ref.first + i, ref.character + entry.character_end, true)
          - leaf.characters + base.character;
        for (unsigned char c : leaf.bytes ().subspan (base.byte))
          {
            ++byte;
            character += (c & 0xc0) != 0x80;
            if (c == '\n' && --line == 0)
              return {byte, character};
          }
      }
    std::abort (); // A published root must match its leaf counts.
  }

  // LF rank before an offset.  Redisplay supplies byte bounds, which
  // need not be character boundaries.  Neither path decodes a full leaf.
  size_t line_at (size_t offset, bool scalar = true) const
  {
    if (offset == (scalar ? chars : length))
      return lines.feeds;
    if (seam)
      {
        const auto &[a, b] = *seam;
        size_t cut = scalar ? a.character : a.byte;
        if (offset < cut)
          return a.index->line_at (offset, scalar);
        offset = offset - cut + (scalar ? b.character : b.byte);
        return a.feeds + (b.index->line_at (offset, scalar) - b.feeds);
      }
    Ref ref;
    locate_sealed (offset, scalar, &ref);
    size_t line = line_origin (ref);
    offset -= adjusted (ref.first, scalar ? ref.character : ref.byte, scalar);
    for (size_t i = 0; i < ref.page->size (); ++i)
      {
        const auto &entry = entry_at (ref, i);
        const auto &leaf = entry.leaf;
        size_t span = scalar ? leaf.characters : leaf.size;
        if (offset >= span)
          {
            offset -= span;
            line += leaf.lines.feeds;
            continue;
          }
        if (!leaf.lines.feeds)
          break;
        size_t remaining = offset;
        auto base = leaf.prefix (remaining, scalar ? &Prefix::character : &Prefix::byte);
        line += base.line_feeds;
        remaining -= scalar ? base.character : base.byte;
        if (leaf.lines.feeds != base.line_feeds)
          for (unsigned char c : leaf.bytes ().subspan (base.byte))
            {
              if (!remaining)
                break;
              remaining -= !scalar || (c & 0xc0) != 0x80;
              line += c == '\n';
            }
        break;
      }
    return line;
  }

  // Convert an absolute scalar offset to UTF-16 or vice versa.  Both
  // coordinates are monotonic and no wider than the validated UTF-8.
  template<bool reverse>
  bool convert (size_t pos, size_t &result) const
  {
    size_t limit = reverse ? units : chars;
    if (pos > limit)
      return false;
    if (pos == limit || units == chars)
      {
        result = pos == limit ? (reverse ? chars : units) : pos;
        return true;
      }
    if (seam)
      {
        const auto &[a, b] = *seam;
        size_t cut = reverse ? a.units : a.character;
        if (pos < cut)
          return a.index->convert<reverse> (pos, result);
        size_t in = pos - cut + (reverse ? b.units : b.character), out;
        if (!b.index->convert<reverse> (in, out))
          return false;
        result = (reverse ? a.character : a.units) + (out - (reverse ? b.character : b.units));
        return true;
      }
    auto origin = [this] (const Ref &ref, bool utf16) {
      if (!utf16)
        return adjusted (ref.first, ref.character, true);
      size_t units = ref.units;
      for (const auto &edit : changes ())
        if (ref.first > edit.slot && edit.context)
          units = units - edit.context->original_units + edit.leaf.units;
      return units;
    };
    auto ref = seek ([&] (const Ref &r) { return pos < origin (r, reverse); });
    pos -= origin (ref, reverse);
    size_t out = origin (ref, !reverse);
    for (size_t i = 0; i < ref.page->size (); ++i)
      {
        const auto &entry = entry_at (ref, i);
        const auto &leaf = entry.leaf;
        size_t span = reverse ? leaf.units : leaf.characters;
        if (pos >= span)
          {
            pos -= span;
            out += reverse ? leaf.characters : leaf.units;
            continue;
          }
        if (leaf.units != leaf.characters)
          {
            auto base = leaf.prefix (pos, reverse ? &Prefix::units : &Prefix::character);
            pos -= reverse ? base.units : base.character;
            out += reverse ? base.character : base.units;
            for (auto c : leaf.bytes ().subspan (base.byte))
              {
                if (!pos)
                  break;
                if ((c & 0xc0) == 0x80)
                  continue;
                size_t width = 1 + (c >= 0xf0);
                if (reverse && pos < width)
                  return false; // Between the two halves of a surrogate pair.
                pos -= reverse ? width : 1;
                out += reverse ? 1 : width;
              }
          }
        result = out + pos;
        return true;
      }
    std::abort ();
  }

  void append (const Leaf &leaf)
  {
    if (!tail || tail->slots == width)
      {
        seal ();
        tail = std::make_shared<Directory> ();
      }
    length += leaf.size;
    chars += leaf.characters;
    units += leaf.units;
    escape_count += leaf.escapes;
    lines.append (leaf.lines);
    ++slots;
    tail->bytes += leaf.size;
    tail->chars += leaf.characters;
    tail->units += leaf.units;
    tail->escapes += leaf.escapes;
    tail->lines.append (leaf.lines);
    ++tail->slots;
    tail->page.push_back ({leaf, tail->bytes, tail->chars});
  }

  // Copy directly from immutable pages without allocating or retaining.
  template<bool restore = false>
  bool copy (size_t start, size_t end, unsigned char *dest) const
  {
    if (start > end || end > length || (!dest && start != end))
      return false;
    if (start == end)
      return true;
    if (seam)
      {
        const auto &[a, b] = *seam;
        if (start < a.byte
            && !a.index->copy<restore> (start, std::min (a.byte, end), dest))
          return false;
        if (end <= a.byte)
          return true;
        size_t at = std::max (a.byte, start);
        return b.index->copy<restore> (at - a.byte + b.byte, end - a.byte + b.byte,
                                       dest + (at - start));
      }
    const Leaf *run = nullptr;
    const unsigned char *data = nullptr;
    size_t pending = 0;
    size_t slot = locate (start);
    auto read = [&] (const Ref &ref) {
      const auto &page = *ref.page;
      for (size_t i = slot - ref.first; i < page.size () && start < end; ++i)
        {
          const auto &entry = entry_at (ref, i);
          size_t limit = adjusted (slot, ref.byte + entry.end, false);
          size_t offset = entry.leaf.size - (limit - start);
          size_t n = std::min (limit, end) - start;
          auto source = entry.leaf.data.get () + offset;
          if constexpr (restore)
            {
              // Scalar-aligned leaves need not end at page boundaries.
              // Merge adjacent slices only within the same owner.
              if (!run || data + pending != source
                  || run->data.owner_before (entry.leaf.data)
                  || entry.leaf.data.owner_before (run->data))
                {
                  if (pending)
                    restore_run (dest, data, pending);
                  dest += pending;
                  run = &entry.leaf;
                  data = source;
                  pending = 0;
                }
              pending += n;
            }
          else
            {
              std::memcpy (dest, source, n);
              dest += n;
            }
          start += n;
          ++slot;
        }
      return start < end;
    };
    scan_pages (*pages, {}, slot, read);
    if constexpr (restore)
      restore_run (dest, data, pending);
    return true;
  }

  void retain (const Index &source, size_t first, size_t last)
  {
    auto page = [&] (const Tree &tree) { append_tree (tree); return true; };
    auto leaf = [&] (const Leaf &entry) { append (entry); };
    source.visit (first, last, page, leaf);
  }

  // Descend only into pages with escaped octets. The destination's
  // current length gives the output origin for the optional undo mask.
  template<typename Convert>
  void export_binary (const Index &source, Convert convert)
  {
    auto page = [&] (const Tree &tree) {
      if (tree->escapes)
        return false;
      append_tree (tree);
      return true;
    };
    auto leaf = [&] (const Leaf &entry) {
      if (entry.escapes)
        convert (entry, length);
      else
        append (entry);
    };
    source.visit (0, source.slots, page, leaf);
  }

private:
  void append_tree (const Tree &tree)
  {
    seal ();
    draft.push_back (tree);
    escape_count += tree->escapes;
    units += tree->units;
    lines.append (tree->lines);
    shared += tree->count;
    slots += tree->slots;
    length += tree->bytes;
    chars += tree->chars;
  }

  // A page callback returns false to request its children instead.
  // Deliver complete reusable pages and individual boundary leaves.
  // Both retention and aggregate statistics must honor clipped edges,
  // overridden entries and extensions of the final leaf.
  template<typename PageFn, typename LeafFn>
  void visit (size_t first, size_t last, PageFn &page, LeafFn &leaf) const
  {
    if (first == last)
      return;
    if (seam)
      {
        const auto &[a, b] = *seam;
        size_t whole = a.slot - (a.edge.size != 0);
        if (first < whole)
          a.index->visit (first, std::min (whole, last), page, leaf);
        if (a.edge.size && first < a.slot && last >= a.slot)
          leaf (a.edge);
        if (last > a.slot)
          {
            size_t begin = std::max (first, a.slot) - a.slot;
            if (!begin && b.edge.size)
              {
                leaf (b.edge);
                ++begin;
              }
            b.index->visit (b.slot + begin, b.slot + (last - a.slot), page, leaf);
          }
        return;
      }
    visit_tree (pages, 0, first, last, page, leaf);
  }

  template<typename PageFn, typename LeafFn>
  void visit_tree (const Tree &tree, size_t base, size_t first, size_t last,
                   PageFn &page, LeafFn &leaf) const
  {
    size_t end = base + tree->slots;
    if (first <= base && end <= last && tree->slots >= width / 4
        && !modified (base, end) && page (tree))
      return;
    if (tree->left)
      {
        size_t split = base + tree->left->slots;
        if (first < split)
          visit_tree (tree->left, base, first, last, page, leaf);
        if (last > split)
          visit_tree (tree->right, split, first, last, page, leaf);
        return;
      }
    Ref ref {&tree->page, base};
    for (size_t i = std::max (first, base); i < std::min (last, end); ++i)
      leaf (entry_at (ref, i - base).leaf);
  }
};
}

struct emacs_rope
{
  // Private builders use unique ownership until publication.  Only the
  // reference count can change through a published immutable handle.
  mutable std::atomic<size_t> owners {1};

  // Every replay state is a prefix of BEFORE and a suffix of AFTER.
  // Only immutable coordinates survive collection of either endpoint.
  struct Batch
  {
    Index::Saved before, after;
    std::vector<emacs_rope_delta> edits;
    // Only independently allocated checkpoints, never text or aliases
    // into an append block.  Uniform clips already cost constant time.
    struct Edges { Leaf left {}, right {}; };
    std::vector<Edges> edges;
  };
  enum class Role { version, removed, inserted };
  std::shared_ptr<const Batch> batch;
  size_t cursor = 0; // Number undone, or the edit owning this fragment.
  Role role = Role::version;

  // A fragment and its restored version can share one cut record.
  // Never retain a previous handle or chain records across edits.
  struct Cut
  {
    size_t at;
    Index::Saved before, after, removed;
  };
  Index index;
  std::shared_ptr<const Cut> cut;

  // Consecutive keystrokes share one weak baseline.  The inserted
  // interval has length index.characters () - before.chars.  Never
  // carry this proof across a replacement or an unrelated insertion.
  struct Typing
  {
    size_t at;
    Index::Saved before;
    std::weak_ptr<const Typing> prior;
  };
  std::shared_ptr<const Typing> typing;

  // A deletion can carry a candidate for reinsertion.  The group
  // describes the exact insertion, but doesn't own its text.  Weak links
  // in both directions prevent retaining a history of expired versions.
  struct Replay
  {
    Index::Saved after;
    std::shared_ptr<const Typing> group;
    std::weak_ptr<const Replay> next;
  };
  std::shared_ptr<const Replay> replay;

  // Save only whole, undo-sized insertions.  The editor records smaller
  // deletions as strings and never requests a paired cut for them.
  size_t remember_insertion (size_t at, const Index &base, const Index &part)
  {
    if (!base.characters () || part.bytes () < block)
      return 0;
    cut = std::make_shared<const Cut> (at, Index::Saved (index),
                                       Index::Saved (base), Index::Saved (part));
    return sizeof (Cut);
  }

  size_t copied = 0, extra_bytes = 0;
  // Only the private storage builder admits C0/C1 byte escapes.
  bool allow_byte8 = false;
  // A byte splice can bisect a scalar or introduce malformed UTF-8.
  // Such a directory is private to byte readers until decoded again.
  bool binary_only = false;
  bool local = false;
  AppendBlock *extension = nullptr; // Owned by the growing leaf's data pointer.
  // An insertion keeps every original byte alive anyway. Hold just its
  // sealed directory, never a prior handle or a chain of typing groups.
  struct BinaryRun
  {
    Index before;
    size_t at;
    bool opaque;

    BinaryRun (const emacs_rope &base, size_t offset)
      : at (offset), opaque (base.binary_only)
    {
      before.share (base.index);
    }
  };
  std::shared_ptr<const BinaryRun> binary_run;

  void append (const Leaf &leaf) { index.append (leaf); }

  size_t allocation ()
  {
    // An append block was charged in full by its first version.
    return sizeof *this + index.finish () + extra_bytes + (extension ? 0 : copied);
  }

  // Uniform, single-line text has the same checkpoints from every
  // scalar boundary.  Reuse the prefix of the existing table even
  // when a cut starts in the middle of a leaf.
  bool retain_edge (const Leaf &leaf, size_t start, size_t length, Leaf *out = nullptr)
  {
    std::shared_ptr<const unsigned char[]> data {leaf.data, leaf.data.get () + start};
    size_t width = leaf.uniform_width ();
    if (!width || leaf.lines.feeds)
      return index_leaf (std::move (data), length, nullptr, nullptr, out);
    auto n = static_cast<uint16_t> (length);
    size_t chars = length / width;
    Leaf part {std::move (data), leaf.prefixes, length, chars,
               {0, n, n, n}, uint32_t (width == 4 ? 2 * chars : chars)};
    if (out)
      *out = std::move (part);
    else
      append (part);
    return true;
  }

  // Index either newly copied bytes or an immutable subrange of a leaf.
  bool index_leaf (std::shared_ptr<const unsigned char[]> owner, size_t n,
                   const Leaf *previous = nullptr,
                   const Index *base = nullptr, Leaf *out = nullptr)
  {
    auto data = owner.get ();
    size_t unused = n, begin = 0;
    LeafScan scan {data};
    auto &lines = scan.lines;
    size_t count = (n - 1) / stride;
    std::shared_ptr<Prefix[]> prefixes;
    size_t checkpoints = 0;
    if (previous)
      {
        // Resume at a validated scalar boundary.  All earlier summaries
        // belong to immutable bytes and need no further validation.
        begin = previous->size;
        unused -= previous->characters;
        scan.start = begin;
        scan.pairs = previous->units - previous->characters;
        scan.escapes = previous->escapes;
        checkpoints = (begin - 1) / stride;
        if (count)
          prefixes = {owner, extension->prefixes};
      }
    else if (count)
      {
        prefixes.reset (new Prefix[count]);
        extra_bytes += count * sizeof (Prefix);
      }
    for (size_t i = checkpoints; i <= count; ++i)
      {
        size_t stop = i == count ? n : (i + 1) * stride;
        while (stop < n && stop > begin && (data[stop] & 0xc0) == 0x80)
          --stop;
        // A newly exposed checkpoint may equal the old end exactly.
        if ((!previous && stop == begin)
            || !consume ({data + begin, stop - begin}, unused, &scan, allow_byte8))
          return false;
        if (i < count)
          prefixes[i] = {uint16_t (stop), uint16_t (n - unused),
                         uint16_t (lines.feeds + (previous ? previous->lines.feeds : 0)),
                         uint16_t (n - unused + scan.pairs), scan.escapes};
        begin = stop;
      }
    lines.last = n - scan.start;
    if (!lines.feeds)
      lines.first = lines.last;
    lines.longest = std::max (lines.longest, lines.last);
    auto total = lines;
    if (previous)
      {
        total = previous->lines;
        total.append (lines);
      }
    Leaf leaf {std::move (owner), std::move (prefixes), n, n - unused, total,
               uint32_t (n - unused + scan.pairs), scan.escapes};
    if (out)
      *out = std::move (leaf);
    else if (base)
      index.extend (*base, *previous, std::move (leaf), lines);
    else
      append (leaf);
    return true;
  }

  template<typename Source = Contiguous>
  bool fill (Source input, size_t pos, size_t end)
  {
#ifdef __APPLE__
    Mapping::Owner window;
    size_t used = 0;
#endif
    while (pos < end)
      {
        // Balance the final two leaves to avoid a tiny tail.
        size_t remaining = end - pos;
        size_t n = remaining <= block ? remaining
                   : remaining < 2 * block ? remaining / 2 : block;
        if (n < remaining)
          {
            size_t boundary = n;
            while ((input.at (pos + n) & 0xc0) == 0x80)
              {
                if (boundary - n == 3)
                  return false;
                --n;
              }
          }
        if constexpr (requires { input.freeze (pos, n); })
          {
            if (!index_leaf (input.freeze (pos, n), n))
              return false;
            pos += n;
            continue;
          }
        // Keep full leaves at the allocator's 32 KiB size class.  Putting
        // a shared_ptr control block in the same allocation can round
        // each one up to another OS page.
        std::shared_ptr<unsigned char[]> data;
#ifdef __APPLE__
        // Group large copies into bounded owners.  Match the document
        // offset within a VM page so restore_run can share whole pages.
        if (window && n > window->size - used)
          window.reset ();
        if (!window && remaining >= 8 * block)
          {
            const size_t mask = vm_page_size - 1;
            used = index.bytes () & mask;
            size_t size = std::min (Mapping::window, (remaining + used + mask) & ~mask);
            auto owner = std::make_shared<Mapping::Window> ();
            void *base = mmap (nullptr, size, PROT_READ | PROT_WRITE,
                               MAP_ANON | MAP_PRIVATE, -1, 0);
            if (base != MAP_FAILED)
              {
                owner->base = static_cast<unsigned char *> (base);
                owner->size = size;
                extra_bytes += size + sizeof (Mapping::Window);
                window = std::move (owner);
              }
          }
        if (window)
          {
            data = {window, window->base + used};
            used += n;
            extra_bytes -= n; // Payload is counted by copied below.
          }
        else
#endif
          data.reset (new unsigned char[n]);
        input.transfer (pos, n, [&] (size_t i, auto source, size_t count) {
          std::memcpy (data.get () + i, source, count);
          return true;
        });
        if (!index_leaf (std::move (data), n))
          return false;
        copied += n;
        pos += n;
      }
    return true;
  }
};

namespace {
// A new handle has its own copy accounting and edit provenance.  It
// never retains the source handle, so chains of restores stay flat.
emacs_rope *
share_version (const emacs_rope &source, bool local, size_t *allocated)
{
  auto result = std::make_unique<emacs_rope> ();
  result->index.share (source.index);
  result->local = local;
  *allocated = sizeof *result;
  return result.release ();
}

// fill reads sequentially except for lookahead at scalar boundaries.
// Peek from the current chunk so tiny deliveries still take linear time.
struct ChunkCursor
{
  std::span<const emacs_utf8_chunk> chunks;
  size_t base = 0;

  unsigned char at (size_t pos) const
  {
    size_t offset = pos - base;
    for (const auto &chunk : chunks)
      {
        if (offset < chunk.size)
          return chunk.data[offset];
        offset -= chunk.size;
      }
    std::abort ();
  }

  void transfer (size_t pos, size_t size, auto op)
  {
    for (size_t written = 0; written < size; )
      {
        const auto &chunk = chunks.front ();
        size_t offset = pos + written - base;
        size_t n = std::min (size - written, chunk.size - offset);
        if (n)
          op (written, chunk.data + offset, n);
        written += n;
        if (offset + n == chunk.size)
          {
            base += chunk.size;
            chunks = chunks.subspan (1);
          }
      }
  }
};
}

namespace {
// A bare LF anywhere selects Unix.  Otherwise a pair takes precedence
// over isolated CRs.  The reader keeps every pair in the same leaf.
emacs_utf8_eol
observe_endings (Bytes bytes, emacs_utf8_eol seen)
{
  const auto *p = bytes.data ();
  const auto *end = p + bytes.size ();
  while (p < end)
    {
      const auto *lf = static_cast<const unsigned char *> (std::memchr (p, '\n', end - p));
      if (!lf)
        break;
      if (lf == p || lf[-1] != '\r')
        return EMACS_UTF8_LF;
      seen = EMACS_UTF8_CRLF;
      p = lf + 1;
    }
  if (seen == EMACS_UTF8_AUTO && std::memchr (p, '\r', end - p))
    return EMACS_UTF8_CR;
  return seen;
}

} // namespace

// Only the producer owns these bytes.  Once indexed they are immutable.
size_t
emacs_normalize_endings (unsigned char *data, size_t n, emacs_utf8_eol eol)
{
  if (eol != EMACS_UTF8_CR && eol != EMACS_UTF8_CRLF)
    return n;
  auto *first = static_cast<unsigned char *> (std::memchr (data, '\r', n));
  if (!first)
    return n;
  if (eol == EMACS_UTF8_CR)
    {
      std::replace (first, data + n, '\r', '\n');
      return n;
    }
  size_t used = first - data;
  for (size_t i = used; i < n; ++i)
    if (!(data[i] == '\r' && i + 1 < n && data[i + 1] == '\n'))
      data[used++] = data[i];
  return used;
}

static bool append_range (emacs_rope &, const emacs_rope &, size_t, size_t);

namespace {
// Compare in decoded byte coordinates.  A partial scalar must never
// acquire validity merely by matching a prefix of a published leaf.
bool
matches_run (const emacs_rope &base, size_t pos, Bytes bytes)
{
  if (pos > base.index.bytes () || bytes.size () > base.index.bytes () - pos)
    return false;
  while (!bytes.empty ())
    {
      size_t available;
      auto p = emacs_rope_span (&base, pos, &available);
      size_t n = std::min (available, bytes.size ());
      if (!n || (*p & 0xc0) == 0x80 || std::memcmp (p, bytes.data (), n))
        return false;
      if (n < available && (p[n] & 0xc0) == 0x80)
        return false;
      pos += n;
      bytes = bytes.subspan (n);
    }
  return true;
}

// A file size is only a hint for locating a displaced suffix.  Use
// decoded units on both sides, independent of decoder read-ahead.
struct ReloadRange
{
  size_t end = 0, disk_bytes = SIZE_MAX;
  bool utf16 = false;
  size_t crlf_extra = SIZE_MAX, end_units = SIZE_MAX;

  bool candidate (const emacs_rope &base, size_t begin, const Index &output,
                  bool stripped, emacs_utf8_eol ending, size_t &pos)
  {
    size_t extra = stripped ? (utf16 ? 1 : 3) : 0;
    if (ending == EMACS_UTF8_CRLF)
      {
        if (crlf_extra == SIZE_MAX)
          crlf_extra = base.index.line_at (end, false)
            - base.index.line_at (begin, false);
        extra += crlf_extra;
      }
    size_t total = utf16 ? disk_bytes / 2 : disk_bytes;
    size_t produced = utf16 ? output.utf16_units () : output.bytes ();
    if (extra > total || produced > total - extra)
      return false;
    size_t left = total - extra - produced;
    if (!utf16)
      {
        if (left > end - begin)
          return false;
        pos = end - left;
        return true;
      }

    size_t character;
    if (end_units == SIZE_MAX
        && (!emacs_rope_character_at_byte (&base, end, &character)
            || !emacs_rope_utf16_offset (&base, character, &end_units)))
      return false;
    // If the estimate lands between surrogates there is no candidate.
    return left <= end_units
      && emacs_rope_utf16_character (&base, end_units - left, &character)
      && emacs_rope_byte_offset (&base, character, &pos)
      && pos >= begin && pos <= end;
  }
};

emacs_rope *
read_rope (emacs_utf8_reader read, void *context, size_t limit,
           emacs_utf8_format *format, size_t *allocated,
           const emacs_rope *base, size_t offset, emacs_utf8_eol *retry,
           size_t estimate = SIZE_MAX, ReloadRange range = {})
try
  {
    *allocated = 0;
    auto predicted = retry ? std::exchange (*retry, EMACS_UTF8_AUTO) : EMACS_UTF8_AUTO;
    if (!format || format->eol != EMACS_UTF8_AUTO)
      predicted = EMACS_UTF8_AUTO;
    if (!read)
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    struct Draft
    {
      std::shared_ptr<unsigned char[]> bytes;
      size_t size, capacity;
    };
    std::vector<Draft> waiting;
    auto mode = format ? format->eol : EMACS_UTF8_LF;
    auto seen = mode;
    bool strip = format && format->strip_bom;
    // Coalesce consecutive matches before retaining index pages.  A
    // changed block transfers its allocation to the new version.
    size_t matched = 0;
    bool shifted = false;
    const bool align_end = base && offset <= range.end && range.end <= base->index.bytes ()
      && range.disk_bytes != SIZE_MAX && (!range.utf16 || range.disk_bytes % 2 == 0);
    const size_t begin = offset;
    bool stripped = false;
    std::shared_ptr<unsigned char[]> scratch;
    auto retain = [&] {
      if (!matched)
        return true;
      size_t first, last;
      if (!emacs_rope_character_at_byte (base, offset, &first)
          || !emacs_rope_character_at_byte (base, offset + matched, &last)
          || !append_range (*result, *base, first, last)
          // A mixed base can match malformed input byte for byte.
          // Retained full leaves bypass the strict edge scanner.
          || result->index.mixed ())
        return false;
      offset += matched;
      matched = 0;
      return true;
    };
    auto publish = [&] (Draft &leaf) {
      auto ending = retry && predicted != EMACS_UTF8_AUTO ? predicted : seen;
      size_t used = emacs_normalize_endings (leaf.bytes.get (), leaf.size, ending);
      if (base)
        {
          Bytes bytes {leaf.bytes.get (), used};
          bool equal = matches_run (*base, offset + matched, bytes);
          // After a mismatch all preceding blocks have been indexed.
          size_t candidate;
          if (!equal && shifted && align_end
              && range.candidate (*base, begin, result->index, stripped, ending, candidate)
              && candidate != offset && used <= range.end - candidate
              && matches_run (*base, candidate, bytes))
            {
              offset = candidate;
              equal = true;
            }
          // One changed scalar can shift the rest by up to four bytes.
          // Probe only after a mismatch.  Every candidate must match
          // the complete block, including both scalar boundaries.
          if (!equal && shifted)
            for (size_t d = 1; d <= 4; ++d)
              {
                if (offset >= d && matches_run (*base, offset - d, bytes))
                  {
                    offset -= d;
                    equal = true;
                    break;
                  }
                if (d <= base->index.bytes () - offset
                    && matches_run (*base, offset + d, bytes))
                  {
                    offset += d;
                    equal = true;
                    break;
                  }
              }
          shifted = !equal;
          if (equal)
            {
              matched += used;
              scratch = std::move (leaf.bytes);
              return true;
            }
          if (!retain ())
            return false;
          if (offset > base->index.bytes () || used > base->index.bytes () - offset)
            {
              if (align_end)
                offset = range.end;
              else
                base = nullptr;
            }
          else
            offset += used;
        }
      result->extra_bytes += leaf.capacity - used;
      result->copied += used;
      return result->index_leaf (std::move (leaf.bytes), used);
    };
    auto flush = [&] {
      for (auto &leaf : waiting)
        if (!publish (leaf))
          return false;
      waiting.clear ();
      return true;
    };
    unsigned char pending[3];
    size_t carry = 0;
    while (limit)
      {
        // Allow one byte of lookahead for growth.  Leave room for a
        // signature and at least one complete scalar before any carry.
        size_t capacity = std::min (limit, block);
        if (estimate < block)
          capacity = std::min (capacity, std::max<size_t> (8, estimate + 1));
        auto data = std::move (scratch);
        if (!data)
          data.reset (new unsigned char[capacity]);
        std::memcpy (data.get (), pending, carry);
        size_t n = read (context, data.get () + carry, capacity - carry);
        if (n > capacity - carry)
          return nullptr;
        n += carry;
        if (!n)
          break;
        bool final = n < capacity || capacity == limit;
        carry = 0;
        if (!final && (mode == EMACS_UTF8_AUTO || mode == EMACS_UTF8_CRLF)
            && data[n - 1] == '\r')
          {
            pending[0] = '\r';
            carry = 1;
            --n;
          }
        else if (!final && data[n - 1] >= 0x80)
          {
            // Retain an incomplete scalar for the next leaf.  index_leaf
            // validates the complete prefix, including overlong forms.
            size_t lead = n - 1;
            while ((data[lead] & 0xc0) == 0x80)
              {
                if (n - lead >= 4)
                  return nullptr;
                --lead;
              }
            size_t width = data[lead] < 0xc0 ? 1 : data[lead] < 0xe0 ? 2
                           : data[lead] < 0xf0 ? 3 : 4;
            if (width > n - lead)
              {
                carry = n - lead;
                std::memcpy (pending, data.get () + lead, carry);
                n = lead;
              }
          }
        limit -= n;
        if (estimate != SIZE_MAX)
          estimate = n < estimate ? estimate - n : SIZE_MAX;
        if (strip)
          {
            strip = false;
            if (n >= 3 && !std::memcmp (data.get (), "\xef\xbb\xbf", 3))
              {
                stripped = true;
                n -= 3;
                if (!n)
                  break;
                std::memmove (data.get (), data.get () + 3, n);
              }
          }
        Draft leaf {std::move (data), n, capacity};
        if (mode == EMACS_UTF8_AUTO)
          {
            Bytes bytes {leaf.bytes.get (), n};
            seen = observe_endings (bytes, seen);
            // A previous mixed file preserves CR bytes.  Probe just
            // the first ending so an unrelated edit in the same block
            // cannot hide it.  Sharing still checks entire blocks.
            if (retry && predicted == EMACS_UTF8_AUTO && seen != EMACS_UTF8_AUTO)
              {
                predicted = seen;
                if (!final && base && seen != EMACS_UTF8_LF)
                  {
                    bool pair = seen == EMACS_UTF8_CRLF;
                    auto p = std::find (bytes.begin (), bytes.end (), pair ? '\n' : '\r');
                    size_t at = p - bytes.begin () - pair;
                    size_t pos = offset + matched;
                    if (pos <= base->index.bytes () && at < base->index.bytes () - pos
                        && matches_run (*base, pos + at, bytes.subspan (at, 1 + pair)))
                      predicted = EMACS_UTF8_LF;
                  }
              }
            // A bare LF settles detection.  A pair rules out CR but
            // can still be superseded by a later bare LF.
            if (retry && seen != predicted
                && (seen == EMACS_UTF8_LF
                    || (seen == EMACS_UTF8_CRLF && predicted == EMACS_UTF8_CR)))
              {
                *retry = seen;
                return nullptr;
              }
            if (seen == EMACS_UTF8_LF)
              {
                mode = seen;
                if (!flush ())
                  return nullptr;
              }
          }
        if (mode == EMACS_UTF8_AUTO && !retry)
          waiting.push_back (std::move (leaf));
        else if (!publish (leaf))
          return nullptr;
        if (final)
          break;
      }
    // A prediction may have depended on a line ending that never
    // appeared.  Discard the entire draft before telling C to rewind.
    if (retry && format && format->eol == EMACS_UTF8_AUTO
        && seen != EMACS_UTF8_AUTO && seen != predicted)
      {
        *retry = seen;
        return nullptr;
      }
    if (!flush () || !retain ())
      return nullptr;
    *allocated = result->allocation ();
    if (format)
      format->eol = seen;
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

}

emacs_rope *
emacs_rope_from_reader (emacs_utf8_reader read, void *context, size_t limit,
                        emacs_utf8_format *format, size_t *allocated)
{
  return read_rope (read, context, limit, format, allocated, nullptr, 0, nullptr);
}

namespace {
using emacs_unicode::Utf16Input;
}

emacs_rope *
emacs_rope_from_utf16_reader (emacs_utf8_reader read, void *context, size_t bytes,
                              bool little_endian, emacs_utf8_format *format,
                              size_t *allocated)
{
  *allocated = 0;
  if (!read || bytes % 2 || bytes / 2 > SIZE_MAX / 3)
    return nullptr;
  Utf16Input input {read, context, bytes, little_endian, true, {}, 0, 0, {}};
  return emacs_rope_from_reader (Utf16Input::deliver, &input, bytes / 2 * 3,
                                 format, allocated);
}

emacs_rope *
emacs_rope_from_utf16_stream (emacs_utf8_reader read, void *context, size_t limit,
                              size_t estimate, bool little_endian,
                              emacs_utf8_format *format, size_t *allocated)
{
  *allocated = 0;
  if (!read)
    return nullptr;
  Utf16Input input {read, context, limit, little_endian, false, {}, 0, 0, {}};
  // Bound input in unit ().  The output can expand beyond the input
  // limit, including when the last scalar straddles a leaf boundary.
  return emacs_rope_from_sized_reader (Utf16Input::deliver, &input, SIZE_MAX,
                                       estimate, format, allocated);
}

emacs_rope *
emacs_rope_reload_utf16 (emacs_utf8_reader read, void *context, size_t limit,
                         bool little_endian, emacs_utf8_format *format,
                         size_t *allocated, const emacs_rope *base,
                         size_t offset, emacs_utf8_eol *retry)
{
  Utf16Input input {read, context, limit, little_endian, false, {}, 0, 0, {}};
  return read_rope (read ? Utf16Input::deliver : nullptr, &input, SIZE_MAX,
                    format, allocated, base, offset, retry);
}

emacs_rope *
emacs_rope_reload_utf16_range (emacs_utf8_reader read, void *context, size_t limit,
                               bool little_endian, emacs_utf8_format *format,
                               size_t *allocated, const emacs_rope *base,
                               size_t offset, size_t end, size_t disk_bytes,
                               emacs_utf8_eol *retry)
{
  Utf16Input input {read, context, limit, little_endian, false, {}, 0, 0, {}};
  return read_rope (read ? Utf16Input::deliver : nullptr, &input, SIZE_MAX,
                    format, allocated, base, offset, retry, SIZE_MAX,
                    {end, disk_bytes, true});
}

emacs_rope *
emacs_rope_from_sized_reader (emacs_utf8_reader read, void *context, size_t limit,
                              size_t estimate, emacs_utf8_format *format,
                              size_t *allocated)
{
  return read_rope (read, context, limit, format, allocated, nullptr, 0, nullptr,
                    estimate);
}

emacs_rope *
emacs_rope_reload (emacs_utf8_reader read, void *context, size_t limit,
                   emacs_utf8_format *format, size_t *allocated,
                   const emacs_rope *base, size_t offset, emacs_utf8_eol *retry)
{
  return read_rope (read, context, limit, format, allocated, base, offset, retry);
}

emacs_rope *
emacs_rope_reload_range (emacs_utf8_reader read, void *context, size_t limit,
                         emacs_utf8_format *format, size_t *allocated,
                         const emacs_rope *base, size_t offset, size_t end,
                         size_t disk_bytes, emacs_utf8_eol *retry)
{
  return read_rope (read, context, limit, format, allocated, base, offset,
                    retry, SIZE_MAX, {end, disk_bytes, false});
}

emacs_rope *
emacs_rope_from_utf8 (const unsigned char *data, size_t bytes, size_t *allocated)
{
  emacs_utf8_chunk chunk {data, bytes};
  return emacs_rope_from_chunks (&chunk, 1, bytes, allocated);
}

#if defined __APPLE__ || defined __linux__
enum class MappingKind { unicode, storage, binary };

static emacs_rope *
take_mapping (unsigned char *base, size_t size, size_t offset, size_t bytes,
              size_t characters, size_t *allocated, MappingKind kind)
try
  {
    *allocated = 0;
    size_t page = getpagesize ();
    if (!base || !bytes || size > PTRDIFF_MAX || offset > size || bytes > size - offset
        || uintptr_t (base) % page || size % page || Mapping::window % page)
      return nullptr;
    // Only pages intersecting the payload need owners.  Defer trimming
    // both ends until validation and every allocation have succeeded.
    size_t first = offset - offset % page;
    size_t end = (offset + bytes + page - 1) / page * page;
    size_t count = 1 + (end - first - 1) / Mapping::window;
    std::vector<Mapping::Owner> windows (count);
    for (auto &owner : windows)
      owner = std::make_shared<Mapping::Window> ();
    Mapping input {{{base + offset, bytes}}, windows, offset - first};
    auto result = std::make_unique<emacs_rope> ();
    if (kind == MappingKind::binary)
      {
        result->binary_only = result->local = true;
        for (size_t at = 0; at < bytes; at += block)
          {
            size_t n = std::min (bytes - at, block);
            result->append ({input.freeze (at, n), {}, n, n, {}, uint32_t (n), 0, true});
          }
      }
    else
      {
        result->allow_byte8 = kind == MappingKind::storage;
        if (!result->fill (input, 0, bytes)
            || (characters != SIZE_MAX && characters != result->index.characters ()))
          return nullptr;
      }
    size_t cost = result->allocation ();
    size_t pos = first;
    for (auto &owner : windows)
      {
        owner->base = base + pos;
        owner->size = std::min (end - pos, Mapping::window);
        pos += owner->size;
      }
    if ((first && munmap (base, first) != 0)
        || (end < size && munmap (base + end, size - end) != 0))
      std::abort ();
    *allocated = cost + (end - first) + count * sizeof (Mapping::Window);
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_take_mapping (unsigned char *base, size_t size, size_t offset,
                         size_t bytes, size_t characters, size_t *allocated)
{
  return take_mapping (base, size, offset, bytes, characters, allocated, MappingKind::unicode);
}

emacs_rope *
emacs_rope_storage_take_mapping (unsigned char *base, size_t size, size_t offset,
                                 size_t bytes, size_t characters, size_t *allocated)
{
  return take_mapping (base, size, offset, bytes, characters, allocated, MappingKind::storage);
}

emacs_rope *
emacs_rope_binary_take_mapping (unsigned char *base, size_t size, size_t bytes,
                                size_t *allocated)
{
  return take_mapping (base, size, 0, bytes, bytes, allocated, MappingKind::binary);
}
#endif

emacs_rope *
emacs_rope_from_chunks (const emacs_utf8_chunk *chunks, size_t count,
                        size_t limit, size_t *allocated)
try
  {
    *allocated = 0;
    if (count && !chunks)
      return nullptr;
    ChunkCursor input {{chunks, count}};
    size_t bytes = 0;
    for (const auto &chunk : input.chunks)
      {
        if ((chunk.size && !chunk.data) || chunk.size > SIZE_MAX - bytes)
          return nullptr;
        bytes += chunk.size;
      }
    if (bytes > limit)
      {
        bytes = limit;
        while ((input.at (bytes) & 0xc0) == 0x80)
          {
            if (!bytes || limit - bytes == 3)
              return nullptr;
            --bytes;
          }
        if (!bytes)
          return nullptr;
      }
    auto result = std::make_unique<emacs_rope> ();
    if (!result->fill (input, 0, bytes))
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_capture (const emacs_rope *previous, size_t characters,
                    const unsigned char *data, size_t bytes,
                    size_t *allocated)
{
  return emacs_rope_recapture (previous, characters, data, bytes, nullptr, 0, allocated);
}

// Translate a leaf start through edits in successive coordinate spaces.
// Even an incomplete history is safe: this only predicts where to compare.
static bool
relocate (size_t &pos, std::span<const emacs_rope_change> changes)
{
  for (const auto &change : changes)
    if (change.start <= pos)
      {
        if (pos - change.start < change.removed)
          return false;
        pos -= change.removed;
        if (change.inserted > SIZE_MAX - pos)
          return false;
        pos += change.inserted;
      }
  return true;
}

emacs_rope *
emacs_rope_recapture (const emacs_rope *previous, size_t characters,
                      const unsigned char *data, size_t bytes,
                      const emacs_rope_change *changes, size_t change_count,
                      size_t *allocated)
try
  {
    *allocated = 0;
    if (emacs_rope_has_byte8 (previous) || (change_count && !changes)
        || (bytes && !data) || bytes > PTRDIFF_MAX)
      return nullptr;
    Contiguous input {{data, bytes}};
    size_t begin = 0, end = bytes;
    size_t count = previous ? previous->index.size () : 0;
    size_t prefix = 0, suffix = count;
    // Compare exact bytes, since arbitrary editor changes may have
    // occurred between captures.  Match the suffix from its new end.
    while (prefix < count)
      {
        const auto &leaf = previous->index[prefix].leaf;
        if (leaf.size > end - begin || !input.matches (begin, leaf.bytes ()))
          break;
        begin += leaf.size;
        ++prefix;
      }
    if (previous && prefix == count && begin == end)
      return previous->index.characters () == characters
        ? share_version (*previous, false, allocated) : nullptr;
    while (suffix > prefix)
      {
        const auto &leaf = previous->index[suffix - 1].leaf;
        if (leaf.size > end - begin || !input.matches (end - leaf.size, leaf.bytes ()))
          break;
        end -= leaf.size;
        --suffix;
      }
    size_t interior_begin = prefix, interior_end = suffix;
    // Merge small edits at existing boundaries with an adjacent leaf.
    if (end > begin && end - begin < block / 2)
      {
        if (prefix)
          begin -= previous->index[--prefix].leaf.size;
        else if (suffix < count)
          end += previous->index[suffix++].leaf.size;
      }
    auto result = std::make_unique<emacs_rope> ();
    result->index.reserve (prefix + (count - suffix) + (end - begin) / block + 2);
    if (prefix)
      result->index.retain (previous->index, 0, prefix);
    // Reuse interior leaves after ordinary editing and undo.  Only
    // accept disjoint hits and rebuild the text between them.
    size_t run = interior_begin;
    for (size_t i = interior_begin; i < interior_end; ++i)
      {
        const auto &entry = previous->index[i];
        const auto &leaf = entry.leaf;
        size_t pos = entry.end - leaf.size;
        bool hit = (leaf.size >= block / 4 && relocate (pos, {changes, change_count})
                    && pos >= begin && pos <= end && leaf.size <= end - pos
                    && input.matches (pos, leaf.bytes ()));
        if (!hit || pos != begin)
          {
            result->index.retain (previous->index, run, i);
            run = hit ? i : i + 1;
            if (!hit)
              continue;
            if (!result->fill (input, begin, pos))
              return nullptr;
          }
        begin = pos + leaf.size;
      }
    if (run < interior_end)
      result->index.retain (previous->index, run, interior_end);
    if (!result->fill (input, begin, end))
      return nullptr;
    if (suffix < count)
      result->index.retain (previous->index, suffix, count);
    if (result->index.characters () != characters)
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

namespace {
// A run describes original bytes still present in the current version.
// Split and shift it using each edit's coordinates at the time it was made.
struct Run
{
  size_t source, current, size;
};

bool
map_runs (std::vector<Run> &runs, size_t original, size_t total,
          std::span<const emacs_rope_change> changes)
{
  size_t length = original;
  std::vector<Run> next;
  if (length)
    runs.push_back ({0, 0, length});
  for (const auto &c : changes)
    {
      if (c.start > length || c.removed > length - c.start
          || c.inserted > SIZE_MAX - (length - c.removed))
        return false;
      length = length - c.removed + c.inserted;
      size_t end = c.start + c.removed;
      next.clear ();
      for (const auto &run : runs)
        {
          size_t stop = run.current + run.size;
          if (run.current < c.start)
            next.push_back ({run.source, run.current, std::min (stop, c.start) - run.current});
          if (stop > end)
            {
              size_t right = std::max (end, run.current);
              next.push_back ({run.source + (right - run.current),
                               right - c.removed + c.inserted, stop - right});
            }
        }
      runs.swap (next);
    }
  return length == total;
}
}

bool
emacs_rope_changes_within (const emacs_rope *base,
                           const emacs_rope_change *changes, size_t count,
                           emacs_rope_position prefix, emacs_rope_position suffix,
                           size_t bytes)
{
  if (!base || !changes || !count)
    return false;
  auto original = emacs_rope_end (base);
  size_t left, right;
  if (suffix.character > original.character
      || prefix.character > original.character - suffix.character
      || !emacs_rope_byte_offset (base, prefix.character, &left)
      || !emacs_rope_byte_offset (base, original.character - suffix.character, &right)
      || left != prefix.byte || original.byte - right != suffix.byte)
    return false;

  // The suffix moves after each splice.  Test the input range before
  // updating its boundary, even when the net length change is zero.
  for (const auto &edit : std::span {changes, count})
    {
      if (edit.start < left || edit.start > right
          || edit.removed > right - edit.start
          || edit.inserted > SIZE_MAX - suffix.byte - (right - edit.removed))
        return false;
      right = right - edit.removed + edit.inserted;
    }
  return right + suffix.byte == bytes;
}

emacs_rope *
emacs_rope_splice (const emacs_rope *previous, size_t characters,
                        const unsigned char *data, size_t bytes,
                        const emacs_rope_change *changes, size_t count,
                        size_t *allocated)
try
  {
    *allocated = 0;
    if (!previous || previous->index.mixed () || !changes || !count
        || (bytes && !data) || bytes > PTRDIFF_MAX)
      return nullptr;
    const auto &entries = previous->index;
    size_t original = entries.bytes (), total = bytes;
    std::vector<Run> runs;
    if (!map_runs (runs, original, total, {changes, count}))
      return nullptr;

    Contiguous input {{data, bytes}};
    auto result = std::make_unique<emacs_rope> ();
    result->local = true;
    result->index.reserve (total / block);
    size_t written = 0;
    for (const auto &run : runs)
      {
        // Rebuild both seams, including adjacent leaves when an edit
        // falls exactly on a boundary.  Only keep whole interior leaves.
        size_t stop = run.source + run.size;
        size_t first = !run.source && !run.current ? 0 : entries.locate (run.source) + 1;
        size_t last = stop == original && run.current + run.size == total
                      ? entries.size () : entries.locate (stop - 1);
        if (first >= last)
          continue;
        size_t begin = first ? entries[first - 1].end : 0;
        size_t pos = run.current + (begin - run.source);
        if (!result->fill (input, written, pos))
          return nullptr;
        result->index.retain (entries, first, last);
        written = pos + (entries[last - 1].end - begin);
      }
    if (!result->fill (input, written, total) || result->index.characters () != characters
        || result->index.bytes () != total)
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope_position
emacs_rope_end (const emacs_rope *rope)
{
  return rope ? emacs_rope_position {rope->index.bytes (), rope->index.characters ()}
              : emacs_rope_position {};
}

// Append a validated character range, including partial boundary leaves.
// An empty range needs no lookup, even at the end of an empty root.
static bool
append_range (emacs_rope &result, const emacs_rope &source,
              size_t start, size_t end)
{
  if (start < end)
    {
      const auto &index = source.index;
      size_t first = index.locate (start, true);
      size_t last = index.locate (end, true);
      auto edge = [&] (size_t slot, size_t from, size_t to) {
        auto entry = index[slot];
        const Leaf &leaf = entry.leaf;
        size_t origin = entry.character_end - leaf.characters;
        size_t a = leaf.byte_at (from - origin);
        size_t b = leaf.byte_at (to - origin);
        return result.retain_edge (leaf, a, b - a);
      };
      auto entry = index[first];
      if (first < last && start > entry.character_end - entry.leaf.characters)
        {
          if (!edge (first, start, entry.character_end))
            return false;
          ++first;
        }
      if (first < last)
        result.index.retain (index, first, last);
      if (last < index.size ())
        {
          auto tail = index[last];
          size_t origin = tail.character_end - tail.leaf.characters;
          if (end > origin && !edge (last, std::max (origin, start), end))
            return false;
        }
    }
  return true;
}

// Extend a single leaf without copying its published prefix.  Moving
// to another leaf ends the run, even when its length is identical.
static bool
claim_tail (const emacs_rope &source, emacs_rope &result, const Leaf &leaf,
            size_t bytes, std::shared_ptr<const unsigned char[]> &data,
            size_t minimum)
{
  size_t end = leaf.size + bytes;
  if (auto *block = source.extension)
    {
      size_t expected = leaf.size;
      if (leaf.data.get () != block->data || end > AppendBlock::capacity
          || !block->used.compare_exchange_strong (expected, end,
                                                    std::memory_order_relaxed))
        return false;
      result.extension = block;
      data = leaf.data;
    }
  else
    {
      if (leaf.size < minimum || leaf.size > stride)
        return false;
      auto fresh = std::make_shared_for_overwrite<AppendBlock> ();
      fresh->used.store (end, std::memory_order_relaxed);
      std::memcpy (fresh->data, leaf.data.get (), leaf.size);
      result.extension = fresh.get ();
      data = {fresh, fresh->data};
      result.copied += leaf.size;
      result.extra_bytes += sizeof (AppendBlock);
    }
  return true;
}

bool
emacs_rope_binary_utf8_p (const emacs_rope *root)
{
  return root && !root->binary_only && !root->index.mixed ();
}

emacs_rope *
emacs_rope_binary_as_utf8 (const emacs_rope *source, size_t *allocated)
try
  {
    *allocated = 0;
    if (!source || source->index.mixed ())
      return nullptr;
    if (!source->binary_only)
      return share_version (*source, true, allocated);

    auto result = std::make_unique<emacs_rope> ();
    result->local = true;
    const auto &index = source->index;
    for (size_t pos = 0; pos < index.bytes (); )
      {
        auto entry = index.lookup (pos);
        const auto &leaf = entry.leaf;
        size_t n = entry.end - pos;
        if (!leaf.opaque && n == leaf.size)
          {
            result->append (leaf);
            pos = entry.end;
            continue;
          }
        // A binary edit may split a scalar across up to four leaves.
        // Borrow the aligned prefix and copy only that trailing scalar.
        const auto *data = leaf.data.get () + (leaf.size - n);
        size_t stop = n;
        size_t width = 0;
        if (entry.end < index.bytes () && data[n - 1] >= 0x80)
          {
            size_t tail = n - 1;
            while (tail && n - tail < 4 && (data[tail] & 0xc0) == 0x80)
              --tail;
            unsigned char c = data[tail];
            width = c < 0xc2 || c > 0xf4 ? 0 : c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4;
            if (width > n - tail)
              stop = tail;
          }
        if (stop && !result->index_leaf ({leaf.data, data}, stop))
          return nullptr;
        pos += stop;
        if (stop < n)
          {
            unsigned char bridge[4];
            if (width > index.bytes () - pos
                || !emacs_rope_copy (source, pos, pos + width, bridge)
                || !result->fill ({{bridge, width}}, 0, width))
              return nullptr;
            pos += width;
          }
      }
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

static void
append_binary_leaf (emacs_rope &result, std::shared_ptr<const unsigned char[]> bytes,
                    size_t n)
{
  if (!result.binary_only && result.index_leaf (bytes, n))
    return;
  // No scalar checkpoints exist for opaque bytes.  Only the byte
  // aggregate is used, including when sharing whole directory pages.
  result.binary_only = true;
  result.append ({std::move (bytes), {}, n, n, {}, uint32_t (n), 0, true});
}

static void
share_binary (emacs_rope &result, const emacs_rope &source, size_t a, size_t b)
{
  if (a == b)
    return;
  const auto &index = source.index;
  size_t i = a ? index.locate (a) : 0;
  size_t j = index.locate (b);
  auto edge = [&] (Index::View entry, size_t begin, size_t end) {
    const auto &leaf = entry.leaf;
    size_t skip = begin - (entry.end - leaf.size);
    size_t n = end - begin;
    // Byte endpoints need not be scalar boundaries. Only aligned
    // uniform text can reuse its checkpoints without revalidation.
    size_t width = leaf.uniform_width ();
    if (!result.binary_only && !leaf.opaque && !leaf.lines.feeds
        && width && !(skip % width) && !(n % width))
      result.retain_edge (leaf, skip, n);
    else
      append_binary_leaf (result, {leaf.data, leaf.data.get () + skip}, n);
  };
  if (i == j)
    {
      edge (index[i], a, b);
      return;
    }
  if (a)
    {
      auto head = index[i];
      if (a > head.end - head.leaf.size)
        {
          edge (head, a, head.end);
          ++i;
        }
    }
  if (i < j)
    {
      result.binary_only |= source.binary_only;
      result.index.retain (index, i, j);
    }
  if (j < index.size ())
    {
      auto tail = index[j];
      size_t start = tail.end - tail.leaf.size;
      if (start < b)
        edge (tail, start, b);
    }
}

emacs_rope *
emacs_rope_binary_transpose (const emacs_rope *source, emacs_transposition t,
                             size_t *allocated)
try
  {
    *allocated = 0;
    if (!source || source->index.mixed () || t.a > t.b || t.b > t.c
        || t.c > t.d || t.d > source->index.bytes ())
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->local = true;
    share_binary (*result, *source, 0, t.a);
    share_binary (*result, *source, t.c, t.d);
    share_binary (*result, *source, t.b, t.c);
    share_binary (*result, *source, t.a, t.b);
    share_binary (*result, *source, t.d, source->index.bytes ());
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

static void
append_binary_bytes (emacs_rope &result, const unsigned char *data, size_t size)
{
  for (size_t pos = 0; pos < size; )
    {
      size_t n = std::min (block, size - pos);
      // Keep valid UTF-8 eligible for zero-copy promotion.  An
      // arbitrary run of continuation bytes must still make progress.
      if (n < size - pos && !result.binary_only)
        while (block - n < 3 && (data[pos + n] & 0xc0) == 0x80)
          --n;
      auto bytes = std::make_shared_for_overwrite<unsigned char[]> (n);
      std::memcpy (bytes.get (), data + pos, n);
      append_binary_leaf (result, std::move (bytes), n);
      result.copied += n;
      pos += n;
    }
}

// A Lisp coding callback can retain text or replace the input buffer.
// Give the sample independent byte owners without indexing its encoding.
emacs_rope *
emacs_rope_binary_sample (const unsigned char *data, size_t bytes, size_t *allocated)
try
  {
    *allocated = 0;
    if ((!data && bytes) || bytes > PTRDIFF_MAX)
      return nullptr;
#ifdef __APPLE__
    if (bytes >= 2 * block && !(uintptr_t (data) % vm_page_size))
      {
        size_t size = (bytes + vm_page_size - 1) & ~(size_t (vm_page_size) - 1);
        void *base = mmap (nullptr, size, PROT_READ | PROT_WRITE,
                           MAP_ANON | MAP_PRIVATE, -1, 0);
        if (base != MAP_FAILED)
          {
            Mapping::Window pending {static_cast<unsigned char *> (base), size};
            restore_run (pending.base, data, bytes);
            if (auto *sample = emacs_rope_binary_take_mapping (pending.base, size, bytes,
                                                              allocated))
              {
                pending.base = nullptr;
                sample->copied = bytes;
                return sample;
              }
            if (*allocated == SIZE_MAX)
              return nullptr;
          }
      }
#endif
    auto result = std::make_unique<emacs_rope> ();
    result->local = result->binary_only = true;
    append_binary_bytes (*result, data, bytes);
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_binary_read (const emacs_rope *base, size_t first, size_t last,
                        emacs_utf8_reader read, void *context, size_t bytes,
                        size_t *allocated)
try
  {
    *allocated = 0;
    if (!base || !read || base->index.mixed () || first > last
        || last > base->index.bytes ()
        || bytes > SIZE_MAX - (base->index.bytes () - (last - first)))
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->local = true;
    share_binary (*result, *base, 0, first);
    while (bytes)
      {
        size_t n = std::min (block, bytes);
        auto data = std::make_shared_for_overwrite<unsigned char[]> (n);
        if (read (context, data.get (), n) != n)
          return nullptr;
        append_binary_leaf (*result, std::move (data), n);
        result->copied += n;
        bytes -= n;
      }
    unsigned char extra;
    if (read (context, &extra, 1))
      return nullptr;
    share_binary (*result, *base, last, base->index.bytes ());
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

// Consecutive observable edits target one scalar at a time.  Split a
// bounded window once, then replace just its payload.  Rebuild its
// summaries when LF or byte escape membership can change.
static bool
rewrite_scalar (emacs_rope &result, const Index &source, size_t slot,
                const Leaf &leaf, size_t hit, Bytes replacement, bool preserve)
{
  constexpr size_t window = stride / 4;
  size_t begin = leaf.size <= window ? 0 : hit;
  size_t stop = std::min (leaf.size, begin + window);
  while (stop < leaf.size && (leaf.data[stop] & 0xc0) == 0x80)
    --stop;
  auto data = std::make_shared_for_overwrite<unsigned char[]> (stop - begin);
  std::memcpy (data.get (), leaf.data.get () + begin, stop - begin);
  std::memcpy (data.get () + (hit - begin), replacement.data (), replacement.size ());
  result.copied = stop - begin;
  if (!begin && stop == leaf.size)
    {
      Leaf changed = leaf;
      if (preserve)
        changed.data = std::move (data);
      else if (!result.index_leaf (std::move (data), leaf.size, nullptr, nullptr,
                                   &changed))
        return false;
      result.index.rewrite (source, slot, leaf, std::move (changed));
      return true;
    }
  result.index.retain (source, 0, slot);
  if ((begin && !result.retain_edge (leaf, 0, begin))
      || !result.index_leaf (std::move (data), stop - begin)
      || (stop < leaf.size && !result.retain_edge (leaf, stop, leaf.size - stop)))
    return false;
  result.index.retain (source, slot + 1, source.size ());
  return true;
}

// Keep scattered byte overwrites from splitting short leaves into
// three pieces. Copy at most one checkpoint, sharing the longer side
// when the edit is near an edge and both sides for a distant hit.
static void
overwrite_binary_byte (emacs_rope &result, const Index &index, size_t slot,
                       const Leaf &leaf, size_t hit, unsigned char value)
{
  size_t n = std::min (leaf.size, stride);
  size_t begin;
  if (hit < n)
    begin = 0;
  else if (leaf.size - hit <= n)
    begin = leaf.size - n;
  else
    {
      begin = hit;
      n = 1;
    }
  size_t end = begin + n;
  auto bytes = std::make_shared_for_overwrite<unsigned char[]> (n);
  if (n > 1)
    std::memcpy (bytes.get (), leaf.data.get () + begin, n);
  bytes[hit - begin] = value;
  result.copied = n;
  result.binary_only = true;
  Leaf changed {std::move (bytes), {}, n, n, {}, uint32_t (n), 0, true};
  if (n == leaf.size)
    {
      result.index.rewrite (index, slot, leaf, std::move (changed));
      return;
    }
  result.index.retain (index, 0, slot);
  if (begin)
    append_binary_leaf (result, leaf.data, begin);
  result.append (changed);
  if (end < leaf.size)
    append_binary_leaf (result, {leaf.data, leaf.data.get () + end}, leaf.size - end);
  result.index.retain (index, slot + 1, index.size ());
}

emacs_rope *
emacs_rope_binary_edit (const emacs_rope *base, size_t first, size_t last,
                        const unsigned char *data, size_t size,
                        const emacs_rope *part, size_t offset, size_t *allocated)
try
  {
    *allocated = 0;
    if (!base || base->index.mixed () || first > last || last > base->index.bytes ()
        || size > SIZE_MAX - (base->index.bytes () - (last - first))
        || (part ? data || part->index.mixed () || offset > part->index.bytes ()
                   || size > part->index.bytes () - offset
                 : offset || (size && !data)))
      return nullptr;

    auto result = std::make_unique<emacs_rope> ();
    result->local = true;
    if (data && size == 1 && last == first + 1)
      {
        const auto &index = base->index;
        size_t slot = index.locate (first);
        auto entry = index[slot];
        const auto &leaf = entry.leaf;
        size_t hit = first - (entry.end - leaf.size);
        if (base->binary_only)
          {
            overwrite_binary_byte (*result, index, slot, leaf, hit, *data);
            *allocated = result->allocation ();
            return result.release ();
          }
        // An ASCII-to-ASCII overwrite preserves scalar boundaries.
        // Leave possible UTF-8 splits to the byte splice below.
        if (*data < 0x80 && leaf.data[hit] < 0x80)
          {
            bool preserve = (*data == '\n') == (leaf.data[hit] == '\n');
            if (!rewrite_scalar (*result, index, slot, leaf, hit, {data, 1}, preserve))
              return nullptr;
            *allocated = result->allocation ();
            return result.release ();
          }
      }
    size_t length = base->index.bytes ();
    const auto &run = base->binary_run;
    size_t cursor = run ? run->at + (length - run->before.bytes ()) : 0;
    if (run && !size && first >= run->at && last == cursor)
      {
        if (first == run->at)
          {
            result->index.share (run->before);
            result->binary_only = run->opaque;
            *allocated = sizeof *result;
            return result.release ();
          }
        result->binary_run = run;
      }
    bool insert = data && size && size <= stride && first == last;
    if (insert && first < length)
      {
        if (run && first == cursor)
          result->binary_run = run;
        else
          {
            result->binary_run = std::make_shared<const emacs_rope::BinaryRun> (*base, first);
            result->extra_bytes += sizeof (emacs_rope::BinaryRun);
          }
      }
    if (insert && first && (first == length || first == cursor))
      {
        const auto &index = base->index;
        bool eof = first == index.bytes ();
        size_t slot = eof ? index.size () - 1 : index.locate (first - 1);
        auto entry = index[slot];
        const Leaf &leaf = entry.leaf;
        std::shared_ptr<const unsigned char[]> owner;
        if (entry.end == first && claim_tail (*base, *result, leaf, size, owner, 1))
          {
            size_t n = leaf.size + size;
            std::memcpy (result->extension->data + leaf.size, data, size);
            result->copied += size;
            // Promotion seals the new block into the directory once.
            // Subsequent writes replace just the growing leaf's entry.
            if (!base->extension)
              result->index.retain (index, 0, slot);
            bool interior = base->extension && !eof;
            Leaf updated;
            if (base->binary_only
                || !result->index_leaf (owner, n, &leaf,
                                       base->extension && eof ? &index : nullptr,
                                       interior ? &updated : nullptr))
              {
                result->binary_only = true;
                updated = {std::move (owner), {}, n, n, {}, uint32_t (n), 0, true};
                if (!base->extension)
                  result->append (updated);
                else if (eof)
                  result->index.extend (index, leaf, std::move (updated), {});
              }
            if (interior)
              result->index.rewrite (index, slot, leaf, std::move (updated));
            else if (!base->extension && !eof)
              result->index.retain (index, slot + 1, index.size ());
            *allocated = result->allocation ();
            return result.release ();
          }
      }
    share_binary (*result, *base, 0, first);
    if (part)
      share_binary (*result, *part, offset, offset + size);
    else
      append_binary_bytes (*result, data, size);
    share_binary (*result, *base, last, base->index.bytes ());
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_batch_step (const emacs_rope *original, size_t prefix,
                       const emacs_rope *result, size_t suffix, size_t *allocated)
{
  if (emacs_rope_has_byte8 (original) || emacs_rope_has_byte8 (result))
    {
      *allocated = 0;
      return nullptr;
    }
  return emacs_rope_storage_batch_step (original, prefix, result, suffix, allocated);
}

emacs_rope *
emacs_rope_storage_batch_step (const emacs_rope *original, size_t prefix,
                               const emacs_rope *result, size_t suffix, size_t *allocated)
try
  {
    *allocated = 0;
    if (!original || !result
        || prefix > original->index.bytes ()
        || suffix > result->index.bytes ()
        || result->index.bytes () - suffix > SIZE_MAX - prefix)
      return nullptr;
    auto root = std::make_unique<emacs_rope> ();
    root->local = true;
    root->allow_byte8 = original->index.mixed () || result->index.mixed ();
    if (original->index.joined () || result->index.joined ())
      {
        // A retained intermediate can itself be a branch input.
        // Flatten references here to keep the routing depth bounded.
        auto boundary = [] (const emacs_rope *text, size_t byte, size_t &at) {
          size_t exact;
          return emacs_rope_character_at_byte (text, byte, &at)
            && emacs_rope_byte_offset (text, at, &exact) && byte == exact;
        };
        size_t a, b;
        if (!boundary (original, prefix, a) || !boundary (result, suffix, b)
            || !append_range (*root, *original, 0, a)
            || !append_range (*root, *result, b, result->index.characters ()))
          return nullptr;
      }
    else
      {
        const emacs_rope::Batch::Edges *saved = nullptr;
        const auto &batch = result->batch;
        if (batch && !batch->edges.empty () && batch->before.matches (original->index)
            && batch->after.matches (result->index))
          {
            const auto &edits = batch->edits;
            auto it = std::lower_bound (edits.begin (), edits.end (), std::pair {prefix, suffix},
              [] (const auto &e, auto key) { return std::pair {e.first_byte, e.offset} < key; });
            if (it != edits.end () && it->first_byte == prefix && it->offset == suffix)
              saved = &batch->edges[it - edits.begin ()];
          }
        auto clip = [&] (const Leaf &leaf, size_t at, size_t bytes, Leaf *edge) {
          if (saved)
            {
              const auto &cached = at ? saved->right : saved->left;
              if (cached.size)
                {
                  *edge = cached;
                  edge->data = {leaf.data, leaf.data.get () + at};
                  return true;
                }
            }
          return root->retain_edge (leaf, at, bytes, edge);
        };
        if (!root->index.join (original->index, prefix, result->index, suffix, clip))
          return nullptr;
      }
    *allocated = root->allocation ();
    return root.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

static emacs_rope *
map_runs (const emacs_rope *source, size_t start, size_t end,
          emacs_run_mapper map, void *context, size_t *allocated, bool storage)
try
  {
    *allocated = 0;
    if (!source || (!storage && source->index.mixed ()) || !map || start > end
        || end > source->index.characters ())
      return nullptr;
    const auto &index = source->index;
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = storage;
    size_t retained = 0;
    for (size_t slot = index.locate (start, true); start < end; ++slot)
      {
        auto entry = index[slot];
        const auto &leaf = entry.leaf;
        size_t origin = entry.character_end - leaf.characters;
        size_t stop = std::min (entry.character_end, end);
        size_t a = leaf.byte_at (start - origin);
        size_t b = leaf.byte_at (stop - origin);
        const unsigned char *next = stop < end ? index[slot + 1].leaf.data.get () : nullptr;
        emacs_utf8_chunk input {leaf.data.get () + a, b - a};
        auto output = map (context, input, next);
        if (output.data != input.data || output.size != input.size)
          {
            if ((!output.data && output.size)
                || !append_range (*result, *source, retained, start)
                || !result->fill ({{output.data, output.size}}, 0, output.size))
              return nullptr;
            retained = stop;
          }
        start = stop;
      }
    if (!retained)
      result->index.share (index);
    else if (!append_range (*result, *source, retained, index.characters ()))
      return nullptr;
    result->local = true;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_map (const emacs_rope *source, size_t start, size_t end,
                emacs_run_mapper map, void *context, size_t *allocated)
{
  return map_runs (source, start, end, map, context, allocated, false);
}

emacs_rope *
emacs_rope_storage_map (const emacs_rope *source, size_t start, size_t end,
                        emacs_run_mapper map, void *context, size_t *allocated)
{
  return map_runs (source, start, end, map, context, allocated, true);
}

// Leaves end at scalar boundaries.  A valid leading byte cannot occur
// inside a different scalar, so matching needs no character decoding.
static size_t
find_scalar (Bytes bytes, size_t start, size_t end, Bytes key)
{
  while (end - start >= key.size ())
    {
      auto p = static_cast<const unsigned char *> (
        std::memchr (bytes.data () + start, key.front (), end - start - key.size () + 1));
      if (!p)
        break;
      start = p - bytes.data ();
      if (key.size () == 1 || !std::memcmp (p, key.data (), key.size ()))
        return start;
      ++start;
    }
  return end;
}

size_t
emacs_rope_find_scalar (const emacs_rope *source, size_t start, size_t end,
                        const unsigned char *from, size_t width)
{
  return emacs_rope_find_scalar_run (source, start, end, from, width, nullptr);
}

template<bool binary>
static size_t
find_run (const emacs_rope *source, size_t start, size_t end,
          const unsigned char *from, size_t width, size_t *after)
{
  if (after)
    *after = end;
  size_t remaining = 1;
  if (!source || !from || !width || end > source->index.bytes ()
      || (!binary && !consume ({from, width}, remaining, nullptr, true)))
    return end;
  while (start < end)
    {
      size_t n;
      auto data = emacs_rope_span (source, start, &n);
      n = std::min (n, end - start);
      size_t hit = find_scalar ({data, n}, 0, n, {from, width});
      if (hit < n)
        {
          size_t first = start + hit;
          if (!after)
            return first;
          // A run can span any number of complete leaves.  Stop at a
          // clipped final scalar even if its leading bytes match.
          size_t i = hit + width;
          for (;;)
            {
              while (n - i >= width && !std::memcmp (data + i, from, width))
                i += width;
              start += i;
              if (i != n || start == end)
                break;
              data = emacs_rope_span (source, start, &n);
              n = std::min (n, end - start);
              i = 0;
            }
          *after = start;
          return first;
        }
      start += n;
    }
  return end;
}

size_t
emacs_rope_find_scalar_run (const emacs_rope *source, size_t start, size_t end,
                             const unsigned char *from, size_t width, size_t *after)
{
  return find_run<false> (source, start, end, from, width, after);
}

size_t
emacs_rope_find_byte_run (const emacs_rope *source, size_t start, size_t end,
                          unsigned char byte, size_t *after)
{
  return find_run<true> (source, start, end, &byte, 1, after);
}

template<bool binary = false>
static emacs_rope *
substitute (const emacs_rope *source, size_t start, size_t end,
            const unsigned char *from, const unsigned char *to,
            size_t width, size_t *first, size_t *after, size_t *allocated,
            bool storage)
try
  {
    *allocated = 0;
    size_t a = 1, b = 1;
    if (!source || (!storage && source->index.mixed ()) || start > end
        || end > source->index.bytes () || !width || !from || !to
        || (!binary && (!consume ({from, width}, a, nullptr, storage)
                        || !consume ({to, width}, b, nullptr, storage))))
      return nullptr;
    const auto &index = source->index;
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = storage;
    result->binary_only = source->binary_only;
    // Equal widths preserve scalar and UTF-16 offsets.  Reindex on
    // changes to either line breaks or the presence of byte escapes.
    bool preserve = (*from == '\n') == (*to == '\n')
                    && ((*from & 0xfe) == 0xc0) == ((*to & 0xfe) == 0xc0);
    *first = *after = end;
    size_t retained = 0;
    for (size_t slot = index.locate (start); slot < index.size (); ++slot)
      {
        auto entry = index[slot];
        const auto &leaf = entry.leaf;
        size_t base = entry.end - leaf.size;
        if (base >= end)
          break;
        size_t limit = std::min (entry.end, end) - base;
        auto next = [&] (size_t pos) {
          return find_scalar (leaf.bytes (), pos, limit, {from, width});
        };
        size_t hit = next (std::max (start, base) - base);
        if (hit == limit)
          continue;
        if (!binary && end - start == width)
          {
            if (!rewrite_scalar (*result, index, slot, leaf, hit, {to, width}, preserve))
              return nullptr;
            result->local = true;
            *first = start;
            *after = end;
            *allocated = result->allocation ();
            return result.release ();
          }
        if (retained < slot)
          result->index.retain (index, retained, slot);
        retained = slot + 1;
        auto data = std::make_shared_for_overwrite<unsigned char[]> (leaf.size);
        std::memcpy (data.get (), leaf.data.get (), leaf.size);
        *first = std::min (*first, base + hit);
        if constexpr (binary)
          {
            size_t stop = limit;
            while (leaf.data[stop - 1] != *from)
              --stop;
            *after = base + stop;
            std::replace (data.get () + hit, data.get () + stop, *from, *to);
            result->copied += leaf.size;
            if (preserve && *from < 128 && *to < 128)
              result->append ({std::move (data), leaf.prefixes, leaf.size,
                               leaf.characters, leaf.lines, leaf.units, leaf.escapes, leaf.opaque});
            else
              append_binary_leaf (*result, std::move (data), leaf.size);
            continue;
          }
        // Adjacent matches form a run.  Avoid a fresh memchr and
        // variable-sized memcpy for every scalar in dense conversions.
        auto replace = [&]<size_t N> () {
          do
            {
              do
                {
                  std::memcpy (data.get () + hit, to, N);
                  hit += N;
                }
              while (limit - hit >= N && !std::memcmp (leaf.data.get () + hit, from, N));
              *after = base + hit;
              hit = next (hit);
            }
          while (hit < limit);
        };
        switch (width)
          {
          case 1: replace.template operator()<1> (); break;
          case 2: replace.template operator()<2> (); break;
          case 3: replace.template operator()<3> (); break;
          case 4: replace.template operator()<4> (); break;
          default: return nullptr;
          }
        result->copied += leaf.size;
        if (preserve)
          result->append ({std::move (data), leaf.prefixes, leaf.size,
                           leaf.characters, leaf.lines, leaf.units, leaf.escapes, leaf.opaque});
        else if (!result->index_leaf (std::move (data), leaf.size))
          return nullptr;
      }
    if (!retained)
      result->index.share (index);
    else if (retained < index.size ())
      result->index.retain (index, retained, index.size ());
    result->local = true;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_binary_map (const emacs_rope *source, size_t start, size_t end,
                       const emacs_byte_step *table, bool contextual,
                       emacs_byte_changes *changes, size_t *allocated)
try
  {
    *allocated = 0;
    if (!source || !table || !changes || start > end || end > source->index.bytes ()
        || source->index.mixed ())
      return nullptr;
    *changes = {end, end, 0};
    const auto &index = source->index;
    auto result = std::make_unique<emacs_rope> ();
    result->binary_only = source->binary_only;
    unsigned char ascii[128];
    bool fast = !contextual && end - start >= 64;
    if (fast)
      for (unsigned ch = 0; ch < 128; ++ch)
        {
          ascii[ch] = table[ch].changed ? table[ch].byte : ch;
          // The mask measures byte differences.  The caller can also
          // report a casing change that projects back to the same byte.
          if ((ascii[ch] == ch && table[ch].changed)
              || (ch == '\n') != (ascii[ch] == '\n'))
            fast = false;
        }
    size_t retained = 0;
    bool inword = false;
    for (size_t slot = index.locate (start); start < end; ++slot)
      {
        auto entry = index[slot];
        const auto &leaf = entry.leaf;
        size_t base = entry.end - leaf.size;
        size_t stop = std::min (entry.end, end) - base;
        std::shared_ptr<unsigned char[]> data;
        bool preserve = true;
        auto writable = [&] (size_t first) {
          if (!data)
            {
              data = std::make_shared_for_overwrite<unsigned char[]> (leaf.size);
              std::memcpy (data.get (), leaf.data.get (), leaf.size);
              changes->first = std::min (changes->first, base + first);
            }
          return data.get ();
        };
        size_t retry = 0;
        for (size_t i = start - base; i < stop; )
          {
            if (fast && i >= retry && stop - i >= 64)
              {
                unsigned char block[64];
                uint64_t mask;
                if (emacs_ascii_map64 (leaf.data.get () + i, ascii, block, &mask))
                  {
                    if (mask)
                      {
                        std::memcpy (writable (i + std::countr_zero (mask)) + i, block, 64);
                        changes->after = base + i + 64 - std::countl_zero (mask);
                        changes->count += std::popcount (mask);
                      }
                    i += 64;
                    continue;
                  }
                retry = i + 64;
              }
            unsigned char ch = leaf.data[i];
            auto step = table[(contextual && inword ? 256 : 0) + ch];
            inword = step.inword;
            if (step.changed)
              {
                writable (i)[i] = step.byte;
                preserve &= ch < 128 && step.byte < 128
                  && (ch == '\n') == (step.byte == '\n');
                changes->after = base + i + 1;
                ++changes->count;
              }
            ++i;
          }
        if (data)
          {
            if (retained < slot)
              result->index.retain (index, retained, slot);
            retained = slot + 1;
            result->copied += leaf.size;
            if (preserve)
              result->append ({std::move (data), leaf.prefixes, leaf.size,
                               leaf.characters, leaf.lines, leaf.units, leaf.escapes, leaf.opaque});
            else
              append_binary_leaf (*result, std::move (data), leaf.size);
          }
        start = entry.end;
      }
    if (!retained)
      result->index.share (index);
    else if (retained < index.size ())
      result->index.retain (index, retained, index.size ());
    result->local = true;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_binary_substitute (const emacs_rope *source, size_t start, size_t end,
                              unsigned char from, unsigned char to,
                              size_t *first, size_t *after, size_t *allocated)
{
  return substitute<true> (source, start, end, &from, &to, 1, first, after,
                           allocated, false);
}

emacs_rope *
emacs_rope_substitute (const emacs_rope *source, size_t start, size_t end,
                       const unsigned char *from, const unsigned char *to,
                       size_t width, size_t *first, size_t *after, size_t *allocated)
{
  return substitute (source, start, end, from, to, width, first, after,
                     allocated, false);
}

emacs_rope *
emacs_rope_storage_substitute (const emacs_rope *source, size_t start, size_t end,
                               const unsigned char *from, const unsigned char *to,
                               size_t width, size_t *first, size_t *after, size_t *allocated)
{
  return substitute (source, start, end, from, to, width, first, after,
                     allocated, true);
}

emacs_rope *
emacs_rope_decode_crlf (const emacs_rope *source, size_t *allocated)
{
  *allocated = 0;
  return emacs_rope_has_byte8 (source) ? nullptr
    : emacs_rope_storage_decode_crlf (source, allocated);
}

emacs_rope *
emacs_rope_storage_decode_crlf (const emacs_rope *source, size_t *allocated)
try
  {
    *allocated = 0;
    if (!source)
      return nullptr;
    const auto &index = source->index;
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = index.mixed ();
    size_t retained = 0;
    for (size_t slot = 0; slot < index.size (); ++slot)
      {
        auto entry = index[slot];
        const auto &leaf = entry.leaf;
        const auto *p = leaf.data.get ();
        const size_t n = leaf.size;
        auto paired = [&] (size_t i) {
          return i + 1 < n ? p[i + 1] == '\n'
            : slot + 1 < index.size () && index[slot + 1].leaf.data[0] == '\n';
        };
        const auto *first = static_cast<const unsigned char *> (std::memchr (p, '\r', n));
        if (!first)
          continue;
        size_t hit = first - p;
        while (hit < n && !(p[hit] == '\r' && paired (hit)))
          ++hit;
        if (hit == n)
          continue;
        if (retained < slot)
          result->index.retain (index, retained, slot);
        retained = slot + 1;
        // A pair across leaves only trims the left leaf.  Never consume
        // the LF from the next leaf or look beyond the selected slice.
        if (hit == n - 1)
          {
            if (hit && !result->index_leaf (leaf.data, hit))
              return nullptr;
            continue;
          }
        auto data = std::make_shared_for_overwrite<unsigned char[]> (n - 1);
        std::memcpy (data.get (), p, hit);
        size_t used = hit;
        for (size_t i = hit + 1; i < n; ++i)
          if (p[i] != '\r' || !paired (i))
            data[used++] = p[i];
        result->copied += used;
        if (!result->index_leaf (std::move (data), used))
          return nullptr;
      }
    if (!retained)
      result->index.share (index);
    else if (retained < index.size ())
      result->index.retain (index, retained, index.size ());
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

static emacs_rope *
compose (const emacs_rope *source, const emacs_rope_piece *pieces,
         size_t count, size_t *allocated, bool storage)
try
  {
    *allocated = 0;
    if (!source || (!pieces && count))
      return nullptr;
    if (count == 1 && !pieces[0].literal && !pieces[0].start
        && pieces[0].end == source->index.characters ())
      return !storage && source->index.mixed () ? nullptr
        : share_version (*source, false, allocated);
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = storage;
    for (size_t i = 0; i < count; ++i)
      {
        auto [literal, start, end] = pieces[i];
        if (start > end)
          return nullptr;
        if (literal)
          {
            Bytes bytes {literal + start, end - start};
            if (!result->fill ({bytes}, 0, bytes.size ()))
              return nullptr;
          }
        else if (end > source->index.characters ()
                 || !append_range (*result, *source, start, end)
                 || (!storage && result->index.mixed ()))
          return nullptr;
      }
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_compose (const emacs_rope *source, const emacs_rope_piece *pieces,
                    size_t count, size_t *allocated)
{
  return compose (source, pieces, count, allocated, false);
}

emacs_rope *
emacs_rope_transpose (const emacs_rope *source, emacs_transposition t,
                      size_t *allocated)
{
  *allocated = 0;
  return emacs_rope_has_byte8 (source) ? nullptr
    : emacs_rope_storage_transpose (source, t, allocated);
}

emacs_rope *
emacs_rope_storage_transpose (const emacs_rope *source, emacs_transposition t,
                              size_t *allocated)
{
  *allocated = 0;
  if (!source || t.a > t.b || t.b > t.c || t.c > t.d
      || t.d > source->index.characters ())
    return nullptr;
  const emacs_rope_piece pieces[] = {
    {nullptr, 0, t.a}, {nullptr, t.c, t.d}, {nullptr, t.b, t.c},
    {nullptr, t.a, t.b}, {nullptr, t.d, source->index.characters ()}
  };
  return compose (source, pieces, std::size (pieces), allocated,
                  source->index.mixed ());
}

emacs_rope *
emacs_rope_slice (const emacs_rope *source, size_t start, size_t end,
                  size_t *allocated)
{
  const emacs_rope_piece piece {nullptr, start, end};
  return emacs_rope_compose (source, &piece, 1, allocated);
}

emacs_rope *
emacs_rope_storage_slice (const emacs_rope *source, size_t start, size_t end,
                          size_t *allocated)
{
  const emacs_rope_piece piece {nullptr, start, end};
  return compose (source, &piece, 1, allocated, true);
}

emacs_line_statistics
emacs_rope_line_statistics (const emacs_rope *rope)
{
  return rope ? rope->index.statistics () : emacs_line_statistics {};
}

size_t
emacs_rope_line_feeds (const emacs_rope *rope)
{
  return rope ? rope->index.line_feeds () : 0;
}

const unsigned char *
emacs_rope_scalar (const emacs_rope *root, size_t position,
                   const unsigned char **begin, const unsigned char **end)
{
  if (!root || !begin || !end || position >= root->index.characters ())
    return nullptr;
  auto entry = root->index.lookup (position, true);
  const Leaf &leaf = entry.leaf;
  *begin = leaf.data.get ();
  *end = *begin + leaf.size;
  return *begin + leaf.byte_at (position - (entry.character_end - leaf.characters));
}

bool
emacs_rope_byte_offset (const emacs_rope *rope, size_t character, size_t *byte)
{
  if (!rope || !byte || character > rope->index.characters ())
    return false;
  const auto &index = rope->index;
  if (character == index.characters ())
    *byte = index.bytes ();
  else
    {
      auto entry = index.lookup (character, true);
      size_t first = entry.character_end - entry.leaf.characters;
      *byte = entry.end - entry.leaf.size + entry.leaf.byte_at (character - first);
    }
  return true;
}

static bool
character_at_byte (const emacs_rope *rope, size_t byte, size_t *character,
                   size_t *ceiling)
{
  if (!rope || !character || byte > rope->index.bytes ())
    return false;
  if (ceiling)
    *ceiling = byte;
  const auto &index = rope->index;
  if (byte == index.bytes ())
    *character = index.characters ();
  else
    {
      auto entry = index.lookup (byte);
      const auto &leaf = entry.leaf;
      size_t offset = byte - (entry.end - leaf.size);
      size_t first = entry.character_end - leaf.characters;
      if (size_t width = leaf.uniform_width ())
        {
          // All scalars are the same width. Interior byte positions
          // round down for readers and up for marker promotion.
          size_t count = (offset + (ceiling ? width - 1 : 0)) / width;
          *character = first + count;
          if (ceiling)
            *ceiling = entry.end - leaf.size + count * width;
        }
      else
        {
          auto base = leaf.prefix (offset, &Prefix::byte);
          auto data = leaf.data.get ();
          /* A leaf always contains whole characters.  */
          if (ceiling)
            {
              while (offset < leaf.size && (data[offset] & 0xc0) == 0x80)
                ++offset;
              *ceiling = entry.end - leaf.size + offset;
            }
          else
            while ((data[offset] & 0xc0) == 0x80)
              --offset;
          size_t at = base.byte, starts = base.character;
          for (; offset - at >= 64; at += 64)
            starts += scalar_starts<64> (data + at);
          for (; offset - at >= 16; at += 16)
            starts += scalar_starts<16> (data + at);
          *character = first + starts
            + std::count_if (data + at, data + offset,
                             [] (unsigned char c) { return (c & 0xc0) != 0x80; });
        }
    }
  return true;
}

bool
emacs_rope_character_at_byte (const emacs_rope *rope, size_t byte, size_t *character)
{
  return character_at_byte (rope, byte, character, nullptr);
}

bool
emacs_rope_ceil_position (const emacs_rope *rope, size_t *byte, size_t *character)
{
  return byte && character_at_byte (rope, *byte, character, byte);
}

bool
emacs_rope_utf16_offset (const emacs_rope *rope, size_t character, size_t *offset)
{
  return rope && offset && rope->index.convert<false> (character, *offset);
}

bool
emacs_rope_utf16_character (const emacs_rope *rope, size_t offset, size_t *character)
{
  return rope && character && rope->index.convert<true> (offset, *character);
}

bool
emacs_rope_line_range (const emacs_rope *rope, size_t line, emacs_rope_range *range)
{
  if (!rope || !range || line > rope->index.line_feeds ())
    return false;
  const auto &index = rope->index;
  range->start = index.line_start (line);
  range->end = line == index.line_feeds ()
    ? emacs_rope_position {index.bytes (), index.characters ()}
    : index.line_start (line + 1);
  return true;
}

bool
emacs_rope_line_at (const emacs_rope *rope, size_t character, size_t *line)
{
  if (!rope || !line || character > rope->index.characters ())
    return false;
  *line = rope->index.line_at (character);
  return true;
}

static bool
find_newline (const emacs_rope *rope, size_t start, size_t limit,
              ptrdiff_t count, ptrdiff_t *found, emacs_rope_position *result,
              bool scalar)
{
  if (!rope || !result || !found || !count
      || (count > 0 ? start > limit : start < limit))
    return false;
  const auto &index = rope->index;
  if (std::max (start, limit) > (scalar ? index.characters () : index.bytes ()))
    return false;
  size_t first = index.line_at (start, scalar);
  size_t last = index.line_at (limit, scalar);
  // Unsigned subtraction handles PTRDIFF_MIN without negating it.
  size_t distance = count > 0 ? last - first : first - last;
  size_t wanted = count > 0 ? size_t (count) : 0 - size_t (count);
  if (wanted <= distance)
    {
      size_t line = count > 0 ? first + wanted : first - wanted + 1;
      *result = index.line_start (line);
      *found = count;
    }
  else
    {
      if (scalar)
        {
          result->character = limit;
          emacs_rope_byte_offset (rope, limit, &result->byte);
        }
      else
        result->byte = limit;
      *found = count > 0 ? ptrdiff_t (distance) : -ptrdiff_t (distance);
    }
  return true;
}

bool
emacs_rope_find_newline (const emacs_rope *rope, size_t start, size_t limit,
                         ptrdiff_t count, ptrdiff_t *found,
                         emacs_rope_position *result)
{
  return find_newline (rope, start, limit, count, found, result, true);
}

bool
emacs_rope_find_newline_bytes (const emacs_rope *rope, size_t start, size_t limit,
                               ptrdiff_t count, ptrdiff_t *found, size_t *byte)
{
  emacs_rope_position result;
  if (!byte || !find_newline (rope, start, limit, count, found, &result, false))
    return false;
  *byte = result.byte;
  return true;
}

size_t
emacs_rope_shared_pages (const emacs_rope *rope)
{
  return rope->index.shared_pages ();
}

bool
emacs_rope_local (const emacs_rope *rope)
{
  return rope->local;
}

const emacs_rope *
emacs_rope_retain (const emacs_rope *rope)
{
  // The caller already owns a live reference.  The handoff itself
  // (thread launch, queue or lock) synchronizes access to the contents.
  if (rope && rope->owners.fetch_add (1, std::memory_order_relaxed) == SIZE_MAX)
    std::abort ();
  return rope;
}

void
emacs_rope_release (const emacs_rope *rope)
{
  if (rope && rope->owners.fetch_sub (1, std::memory_order_acq_rel) == 1)
    delete rope;
}

size_t
emacs_rope_retire (const emacs_rope *rope)
{
  if (!rope || rope->owners.fetch_sub (1, std::memory_order_acq_rel) != 1)
    return 0;
  size_t retired = sizeof *rope + rope->index.exclusive_changes ();
  delete rope;
  return retired;
}

size_t
emacs_rope_copied (const emacs_rope *rope)
{
  return rope->copied;
}

bool
emacs_rope_copy (const emacs_rope *rope, size_t start, size_t end,
                 unsigned char *dest)
{
  return rope && rope->index.copy (start, end, dest);
}

bool
emacs_rope_materialize (const emacs_rope *rope, size_t start, size_t end,
                        unsigned char *dest)
{
  return rope && rope->index.copy<true> (start, end, dest);
}

const unsigned char *
emacs_rope_leaf (const emacs_rope *rope, size_t offset, size_t *start, size_t *end)
{
  if (!rope || !start || !end || offset >= rope->index.bytes ())
    return nullptr;
  auto entry = rope->index.lookup (offset);
  *start = entry.end - entry.leaf.size;
  *end = entry.end;
  return entry.leaf.data.get ();
}

const unsigned char *
emacs_rope_span (const emacs_rope *rope, size_t offset, size_t *available)
{
  size_t start, end;
  auto data = emacs_rope_leaf (rope, offset, &start, &end);
  *available = data ? end - offset : 0;
  return data ? data + (offset - start) : nullptr;
}

namespace {
using emacs_unicode::encode_utf16_run;
using emacs_unicode::encode_utf16_storage;

size_t
encode_utf8_run (Bytes input, unsigned char *out, size_t room,
                 emacs_utf8_eol eol, size_t &used)
{
  size_t n = 0;
  used = 0;
  while (used < input.size () && room - n >= 4)
    {
      auto start = input.data () + used;
      size_t take = std::min (input.size () - used, room - n);
      auto lf = eol == EMACS_UTF8_LF || eol == EMACS_UTF8_AUTO ? nullptr
        : static_cast<const unsigned char *> (std::memchr (start, '\n', take));
      if (lf)
        take = lf - start;
      else
        while (used + take < input.size () && (start[take] & 0xc0) == 0x80)
          --take;
      std::memcpy (out + n, start, take);
      used += take;
      n += take;
      if (!lf || (eol == EMACS_UTF8_CRLF && room - n < 2))
        break;
      out[n++] = '\r';
      if (eol == EMACS_UTF8_CRLF)
        out[n++] = '\n';
      ++used;
    }
  return n;
}

// Each stored escape becomes one external byte.  Only an actual LF in
// the input can expand.  Keep complete UTF-8 scalars in each block.
size_t
encode_mixed_utf8 (Bytes input, unsigned char *out, size_t room,
                   emacs_utf8_eol eol, size_t &used)
{
  size_t n = 0;
  used = 0;
  while (used < input.size () && room - n >= 4)
    {
      unsigned char c = input[used++];
      if ((c & 0xfe) == 0xc0)
        out[n++] = ((c & 1) << 6) | input[used++];
      else if (c == '\n' && (eol == EMACS_UTF8_CRLF || eol == EMACS_UTF8_CR))
        {
          out[n++] = '\r';
          if (eol == EMACS_UTF8_CRLF)
            out[n++] = '\n';
        }
      else
        {
          out[n++] = c;
          if (c >= 0xc2)
            {
              out[n++] = input[used++];
              if (c >= 0xe0)
                out[n++] = input[used++];
              if (c >= 0xf0)
                out[n++] = input[used++];
            }
        }
    }
  return n;
}

}

size_t
emacs_rope_encoded_size (const emacs_rope *rope, size_t start, size_t end,
                         emacs_unicode_output format)
{
  if (emacs_rope_has_byte8 (rope))
    return SIZE_MAX;
  return emacs_rope_storage_encoded_size (rope, start, end, format, 0);
}

static bool
valid_replacement (unsigned c)
{
  return c <= 0x10ffff && (c < 0xd800 || c > 0xdfff);
}

size_t
emacs_rope_storage_encoded_size (const emacs_rope *rope, size_t start, size_t end,
                                 emacs_unicode_output format, unsigned replacement)
{
  if (!rope || start > end || end > rope->index.characters ()
      || (format.utf16 && !valid_replacement (replacement)))
    return SIZE_MAX;
  auto offset = format.utf16 ? emacs_rope_utf16_offset : emacs_rope_byte_offset;
  size_t a, b;
  if (!offset (rope, start, &a) || !offset (rope, end, &b))
    return SIZE_MAX;
  size_t extra = format.eol == EMACS_UTF8_CRLF
    ? rope->index.line_at (end) - rope->index.line_at (start) : 0;
  // Each escape occupies two internal bytes and one UTF-16 unit.
  if (rope->index.mixed () && start < end && (!format.utf16 || replacement > 0xffff))
    {
      size_t escapes = rope->index.escapes_before (end) - rope->index.escapes_before (start);
      if (format.utf16)
        {
          if (escapes > SIZE_MAX - extra)
            return SIZE_MAX;
          extra += escapes;
        }
      else
        b -= escapes;
    }
  size_t width = format.utf16 ? 2 : 1;
  size_t prefix = format.signature ? (format.utf16 ? 2 : 3) : 0;
  size_t limit = (SIZE_MAX - prefix) / width;
  if (extra > limit || b - a > limit - extra)
    return SIZE_MAX;
  return prefix + width * (b - a + extra);
}

static size_t
encode_content (const emacs_rope *rope, size_t *offset, size_t end,
                emacs_unicode_output format, unsigned replacement,
                unsigned char *out, size_t room)
{
  if (!rope || !offset || !out || *offset > end
      || end > rope->index.bytes () || room < 4)
    return SIZE_MAX;
  auto boundary = [&] (size_t at) {
    size_t available;
    auto p = emacs_rope_span (rope, at, &available);
    return !p || (*p & 0xc0) != 0x80;
  };
  if (!boundary (*offset) || !boundary (end))
    return SIZE_MAX;
  size_t n = 0;
  while (*offset < end && room - n >= 4)
    {
      auto entry = rope->index.lookup (*offset);
      const auto &leaf = entry.leaf;
      Bytes input = leaf.bytes ().subspan (*offset - (entry.end - leaf.size),
                                           std::min (entry.end, end) - *offset);
      size_t used;
      if (leaf.escapes && format.utf16)
        {
          auto encode = format.little_endian ? encode_utf16_storage<true, true>
                                             : encode_utf16_storage<false, true>;
          n += encode (input, out + n, room - n, format.eol, used, replacement);
        }
      else
        {
          auto encode = format.utf16
            ? (format.little_endian ? encode_utf16_run<true> : encode_utf16_run<false>)
            : (leaf.escapes ? encode_mixed_utf8 : encode_utf8_run);
          n += encode (input, out + n, room - n, format.eol, used);
        }
      *offset += used;
    }
  return n;
}

size_t
emacs_rope_encode (const emacs_rope *rope, size_t *offset, size_t end,
                   emacs_unicode_output format, unsigned char *out, size_t room)
{
  if (emacs_rope_has_byte8 (rope))
    return SIZE_MAX;
  return encode_content (rope, offset, end, format, 0, out, room);
}

static void
write_signature (unsigned char *out, emacs_unicode_output format)
{
  if (format.utf16)
    {
      out[format.little_endian] = 0xfe;
      out[!format.little_endian] = 0xff;
    }
  else
    std::memcpy (out, "\xef\xbb\xbf", 3);
}

size_t
emacs_rope_encode_block (const emacs_rope *rope, size_t *offset, size_t end,
                         emacs_unicode_output *format, unsigned char *out, size_t room)
{
  if (emacs_rope_has_byte8 (rope))
    return SIZE_MAX;
  return emacs_rope_storage_encode_block (rope, offset, end, format, 0, out, room);
}

size_t
emacs_rope_storage_encode_block (const emacs_rope *rope, size_t *offset, size_t end,
                                 emacs_unicode_output *format, unsigned replacement,
                                 unsigned char *out, size_t room)
{
  if (!format || !out || room < (format->signature ? 7u : 4u)
      || (format->utf16 && !valid_replacement (replacement)))
    return SIZE_MAX;
  size_t prefix = format->signature ? (format->utf16 ? 2 : 3) : 0;
  size_t n = encode_content (rope, offset, end, *format, replacement,
                             out + prefix, room - prefix);
  if (!n || n == SIZE_MAX)
    return n;
  if (prefix)
    write_signature (out, *format);
  format->signature = false;
  return n + prefix;
}

bool
emacs_rope_encode_exact (const emacs_rope *rope, size_t start, size_t end,
                         emacs_unicode_output format, unsigned char *out, size_t size)
{
  return !emacs_rope_has_byte8 (rope)
    && emacs_rope_storage_encode_exact (rope, start, end, format, 0, out, size);
}

bool
emacs_rope_storage_encode_exact (const emacs_rope *rope, size_t start, size_t end,
                                 emacs_unicode_output format, unsigned replacement,
                                 unsigned char *out, size_t size)
{
  if (!rope || !out || start > end || end > rope->index.bytes ()
      || (format.utf16 && !valid_replacement (replacement)))
    return false;
  if (start == end)
    {
      size_t available;
      auto p = emacs_rope_span (rope, start, &available);
      if ((p && (*p & 0xc0) == 0x80)
          || size != (format.signature ? (format.utf16 ? 2u : 3u) : 0u))
        return false;
      if (format.signature)
        write_signature (out, format);
      return true;
    }
  size_t written = 0;
  while (start < end)
    {
      // A short result may have less room than a maximal scalar and BOM.
      unsigned char tail[7];
      size_t left = size - written;
      bool small = left < sizeof tail;
      size_t n = emacs_rope_storage_encode_block (
        rope, &start, end, &format, replacement, small ? tail : out + written,
        small ? sizeof tail : left);
      if (!n || n > left)
        return false;
      if (small)
        std::memcpy (out + written, tail, n);
      written += n;
    }
  return written == size && !format.signature;
}

emacs_rope *
emacs_rope_binary_encode (const emacs_rope *base, size_t at, const emacs_rope *source,
                          size_t start, size_t end, emacs_unicode_output format,
                          unsigned replacement, size_t bytes, size_t *allocated)
try
  {
    *allocated = 0;
    if (!base || base->index.mixed () || at > base->index.bytes ()
        || bytes > SIZE_MAX - base->index.bytes () || !source || source->binary_only
        || start >= end || end > source->index.bytes ())
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->local = true;
    share_binary (*result, *base, 0, at);
    if (!format.utf16 && !source->index.mixed ()
        && (format.eol == EMACS_UTF8_LF || format.eol == EMACS_UTF8_AUTO))
      {
        size_t n;
        auto first = emacs_rope_span (source, start, &n);
        auto last = emacs_rope_span (source, end, &n);
        size_t prefix = format.signature ? 3 : 0;
        if (bytes < prefix || bytes - prefix != end - start
            || (*first & 0xc0) == 0x80 || (last && (*last & 0xc0) == 0x80))
          return nullptr;
        if (prefix)
          {
            unsigned char signature[3];
            write_signature (signature, format);
            append_binary_bytes (*result, signature, prefix);
          }
        share_binary (*result, *source, start, end);
      }
    else
      {
        // The encoder finishes each scalar in the same leaf, including
        // a surrogate pair or a CRLF expansion at the output boundary.
        while (start < end)
          {
            size_t room = std::clamp (bytes, size_t (7), block);
            auto data = std::make_shared_for_overwrite<unsigned char[]> (room);
            size_t n = emacs_rope_storage_encode_block (
              source, &start, end, &format, replacement, data.get (), room);
            if (!n || n > room || n > bytes)
              return nullptr;
            append_binary_leaf (*result, std::move (data), n);
            result->copied += n;
            result->extra_bytes += room - n;
            bytes -= n;
          }
        if (bytes)
          return nullptr;
      }
    share_binary (*result, *base, at, base->index.bytes ());
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

static void
escape_block (unsigned char *out, Bytes bytes, size_t size)
{
  if (size == bytes.size ())
    {
      std::memcpy (out, bytes.data (), size);
      return;
    }
  // Same two-byte escape as BYTE8_STRING in character.h.
  if (size == 2 * bytes.size ())
    {
      for (size_t i = 0; i < bytes.size (); ++i)
        {
          out[2 * i] = 0xc0 | ((bytes[i] >> 6) & 1);
          out[2 * i + 1] = 0x80 | (bytes[i] & 0x3f);
        }
      return;
    }
  for (auto c : bytes)
    if (c < 0x80)
      *out++ = c;
    else
      {
        *out++ = 0xc0 | ((c >> 6) & 1);
        *out++ = 0x80 | (c & 0x3f);
      }
}

// SIZE includes one extra byte per high input byte.  Callers
// bound the external run to half a leaf before measuring it.
static bool
append_escaped_block (emacs_rope &result, Bytes input, size_t size,
                      emacs_utf8_eol eol = EMACS_UTF8_LF)
{
  auto data = std::make_shared_for_overwrite<unsigned char[]> (size);
  escape_block (data.get (), input, size);
  result.copied += size;
  if (size != 2 * input.size ())
    {
      size_t used = emacs_normalize_endings (data.get (), size, eol);
      return result.index_leaf (std::move (data), used);
    }

  // All bytes were escaped, so every character occupies two bytes
  // and no newline is possible.  No second scan is needed.
  static_assert (stride % 2 == 0);
  size_t count = (size - 1) / stride;
  std::shared_ptr<Prefix[]> prefixes;
  if (count)
    {
      prefixes.reset (new Prefix[count]);
      result.extra_bytes += count * sizeof (Prefix);
      for (size_t i = 0; i < count; ++i)
        {
          uint16_t at = (i + 1) * stride, pos = at / 2;
          prefixes[i] = {at, pos, 0, pos, pos};
        }
    }
  auto n = static_cast<uint16_t> (size);
  result.append ({std::move (data), std::move (prefixes), size, input.size (),
                   {0, n, n, n}, uint32_t (input.size ()), uint16_t (input.size ())});
  return true;
}

emacs_rope *
emacs_rope_storage_export_binary (const emacs_rope *rope,
                                  size_t size,
                                  unsigned char *raw, size_t raw_size,
                                  size_t *allocated)
try
{
  *allocated = 0;
  if (!rope || rope->binary_only || size != rope->index.binary_bytes ()
      || raw_size != (raw ? size / 8 + (size % 8 != 0) : 0))
    return nullptr;
  if (raw)
    std::memset (raw, 0, raw_size);
  auto result = std::make_unique<emacs_rope> ();
  result->local = true;
  result->binary_only = rope->index.mixed ();
  result->index.export_binary (rope->index, [&] (const Leaf &leaf, size_t written)
    {
      const auto *p = leaf.data.get ();
      size_t n = leaf.size - leaf.escapes;
      auto data = std::make_shared_for_overwrite<unsigned char[]> (n);
      auto *out = data.get ();
      auto offset = [&] { return written + size_t (out - data.get ()); };
      while (p < leaf.data.get () + leaf.size)
        {
          unsigned char c = *p++;
          if ((c & 0xfe) == 0xc0)
            {
              if (raw)
                {
                  size_t byte = offset ();
                  raw[byte / 8] |= 1u << (byte % 8);
                }
              *out++ = ((c & 1) << 6) | *p++;
            }
          else
            {
              *out++ = c;
              if (c >= 0x80)
                *out++ = *p++;
              if (c >= 0xe0)
                *out++ = *p++;
              if (c >= 0xf0)
                *out++ = *p++;
            }
        }
      append_binary_leaf (*result, std::move (data), n);
      result->copied += n;
    });
  *allocated = result->allocation ();
  return result.release ();
}
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

size_t
emacs_decode_position (const emacs_rope *root, size_t offset)
{
  return !root || root->binary_only || offset > root->index.binary_bytes ()
    ? SIZE_MAX : root->index.decoded_position (offset);
}

// Bits in the same byte outside the selected leaf belong to its neighbors.
static bool
forced_escape (const unsigned char *raw, size_t first, size_t end)
{
  if (!raw)
    return false;
  while (first < end && first % 8)
    {
      if (raw[first / 8] & (1u << (first % 8)))
        return true;
      ++first;
    }
  if (first == end)
    return false;
  return std::any_of (raw + first / 8, raw + end / 8, [] (unsigned char c) { return c; })
    || (end % 8 && (raw[end / 8] & ((1u << (end % 8)) - 1)));
}

// Preserve invalid octets individually.  In particular a malformed
// prefix must never swallow the start of the next valid scalar.
template<bool view>
static emacs_rope *
decode_binary (const emacs_rope *source, emacs_utf8_chunk input,
               const unsigned char *raw, size_t raw_size,
               size_t *allocated)
try
  {
    *allocated = 0;
    if (input.size && !input.data)
      return nullptr;
    size_t bytes = view ? source->index.bytes () : input.size;
    if (bytes > SIZE_MAX / 2
        || raw_size != (raw ? (bytes + 7) / 8 : 0))
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = result->local = true;
    for (size_t pos = 0; pos < bytes; )
      {
        size_t begin = pos, end = bytes;
        const unsigned char *leaf = nullptr;
        if constexpr (view)
          {
            auto entry = source->index.lookup (pos);
            const auto &part = entry.leaf;
            end = entry.end;
            size_t skip = pos - (end - part.size);
            leaf = part.data.get () + skip;
            if (!forced_escape (raw, pos, end))
              {
                if (!skip && !part.opaque && !part.escapes)
                  {
                    result->append (part);
                    pos = end;
                    continue;
                  }
                // Bytes following a malformed run may still be strict
                // UTF-8. Validate in place before borrowing the payload.
                size_t charge = result->extra_bytes;
                result->allow_byte8 = false;
                bool valid = result->index_leaf ({part.data, leaf}, end - pos);
                result->allow_byte8 = true;
                if (valid)
                  {
                    pos = end;
                    continue;
                  }
                result->extra_bytes = charge;
              }
          }
        // The final input byte can lead a four-byte scalar crossing
        // into the next leaf. Give that scalar room even in a tiny run.
        size_t room = std::min (block, 2 * (end - pos));
        if (end < bytes && room < block)
          room += 2;
        auto data = std::make_shared_for_overwrite<unsigned char[]> (room);
        size_t used = 0;
        while (pos < end)
          {
            const unsigned char *p;
            if constexpr (view)
              p = leaf + (pos - begin);
            else
              p = input.data + pos;
            unsigned char lead = *p;
            size_t n = lead < 0x80 ? 1 : lead < 0xc2 || lead > 0xf4 ? 0
              : lead < 0xe0 ? 2 : lead < 0xf0 ? 3 : 4;
            unsigned char bridge[4];
            if (n > 1)
              {
                if (n > bytes - pos)
                  n = 0;
                if (raw)
                  for (size_t i = pos; i < pos + n; ++i)
                    if (raw[i / 8] & (1u << (i % 8)))
                      n = 0;
                if (n)
                  {
                    if constexpr (view)
                      {
                        if (n > end - pos)
                          {
                            if (!emacs_rope_copy (source, pos, pos + n, bridge))
                              return nullptr;
                            p = bridge;
                          }
                      }
                    if (!emacs_utf8_valid (p, n))
                      n = 0;
                  }
              }
            size_t width = n ? n : 2;
            if (width > room - used)
              break;
            if (n)
              std::memcpy (data.get () + used, p, n);
            else
              escape_block (data.get () + used, {&lead, 1}, 2);
            used += width;
            pos += n ? n : 1;
          }
        result->copied += used;
        result->extra_bytes += room - used;
        if (!result->index_leaf (std::move (data), used))
          return nullptr;
      }
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_storage_decode_binary (emacs_utf8_chunk input,
                                   const unsigned char *raw, size_t raw_size,
                                   size_t *allocated)
{
  return decode_binary<false> (nullptr, input, raw, raw_size, allocated);
}

emacs_rope *
emacs_rope_storage_decode_view (const emacs_rope *source, const unsigned char *raw,
                               size_t raw_size, size_t *allocated)
{
  *allocated = 0;
  return source ? decode_binary<true> (source, {}, raw, raw_size, allocated) : nullptr;
}

emacs_rope *
emacs_rope_storage_from_raw (const unsigned char *data, size_t bytes,
                             emacs_utf8_eol eol, size_t *allocated)
try
  {
    *allocated = 0;
    if ((!data && bytes) || bytes > SIZE_MAX / 2 || eol == EMACS_UTF8_AUTO)
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = result->local = true;
    while (bytes)
      {
        size_t n = std::min (bytes, block / 2);
        // Keep the pair together but leave a final lone CR untouched.
        if (eol == EMACS_UTF8_CRLF && n < bytes && data[n - 1] == '\r'
            && data[n] == '\n')
          --n;
        size_t high = std::count_if (data, data + n,
                                     [] (unsigned char c) { return c >= 0x80; });
        if (!append_escaped_block (*result, {data, n}, n + high, eol))
          return nullptr;
        data += n;
        bytes -= n;
      }
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_storage_encode_fragment (const emacs_rope *source, size_t start, size_t end,
                                    emacs_unicode_output format, unsigned replacement,
                                    size_t *allocated)
try
  {
    *allocated = 0;
    if (!source || start >= end || end > source->index.bytes ())
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = result->local = true;
    // Each byte can expand to two internal bytes.  Keep the complete
    // encoded block within one leaf, even for an all-escaped result.
    unsigned char bytes[block / 2];
    while (start < end)
      {
        size_t n = emacs_rope_storage_encode_block (
          source, &start, end, &format, replacement, bytes, sizeof bytes);
        if (!n || n == SIZE_MAX)
          return nullptr;
        size_t high = std::count_if (bytes, bytes + n,
                                     [] (unsigned char c) { return c >= 0x80; });
        if (n + high > SIZE_MAX - result->index.bytes ()
            || !append_escaped_block (*result, {bytes, n}, n + high))
          return nullptr;
      }
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_storage_escape_range (const emacs_rope *base, size_t first, size_t last,
                                 const emacs_rope *source, size_t offset, size_t count,
                                 size_t bytes, size_t *allocated)
try
  {
    *allocated = 0;
    size_t existing = base ? base->index.characters () : 0;
    if (!source || first > last || last > existing || count > bytes
        || offset > source->index.bytes () || count > source->index.bytes () - offset
        || (base && (base->binary_only || bytes > SIZE_MAX - base->index.bytes ())))
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->local = result->allow_byte8 = true;
    if (first && !append_range (*result, *base, 0, first))
      return nullptr;
    while (count)
      {
        size_t a, b;
        const auto *data = emacs_rope_leaf (source, offset, &a, &b);
        size_t n = std::min ({count, b - offset, block / 2});
        Bytes part {data + (offset - a), n};
        size_t encoded = n + std::count_if (part.begin (), part.end (),
                                           [] (unsigned char c) { return c >= 128; });
        if (encoded > bytes || !append_escaped_block (*result, part, encoded))
          return nullptr;
        bytes -= encoded;
        offset += n;
        count -= n;
      }
    if (bytes || (last < existing && !append_range (*result, *base, last, existing)))
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_storage_copy (const emacs_rope *base, size_t first, size_t last,
                         emacs_utf8_chunk input,
                         bool binary, size_t chars, size_t bytes, size_t *allocated)
try
  {
    *allocated = 0;
    size_t existing = base ? base->index.characters () : 0;
    if (first > last || last > existing
        || (input.size && !input.data) || chars > bytes || bytes > PTRDIFF_MAX
        || (binary ? chars : bytes) != input.size
        || (base && bytes > SIZE_MAX - base->index.bytes ()))
      return nullptr;
    auto result = std::make_unique<emacs_rope> ();
    result->local = result->allow_byte8 = true;
    if (first && !append_range (*result, *base, 0, first))
      return nullptr;
    size_t prefix = result->index.bytes ();
    Bytes run {input.data, input.size};
    if (!binary || chars == bytes)
      {
        if (!result->fill ({run}, 0, bytes))
          return nullptr;
      }
    else
      while (!run.empty ())
        {
          Bytes part = run.first (std::min (run.size (), block / 2));
          size_t high = std::count_if (part.begin (), part.end (),
                                       [] (unsigned char c) { return c >= 0x80; });
          if (part.size () + high > bytes - (result->index.bytes () - prefix)
              || !append_escaped_block (*result, part, part.size () + high))
            return nullptr;
          run = run.subspan (part.size ());
        }
    if (result->index.bytes () - prefix != bytes
        || result->index.characters () - first != chars
        || (last < existing && !append_range (*result, *base, last, existing)))
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_encode_ascii (const emacs_rope *source, size_t start, size_t end,
                         emacs_utf8_eol eol, size_t *allocated)
try
  {
    size_t a, b;
    *allocated = 0;
    if (start > end || !emacs_rope_byte_offset (source, start, &a)
        || !emacs_rope_byte_offset (source, end, &b) || b - a != end - start)
      return nullptr;
    if (eol == EMACS_UTF8_LF || eol == EMACS_UTF8_AUTO
        || source->index.line_at (start) == source->index.line_at (end))
      return emacs_rope_slice (source, start, end, allocated);

    const auto &index = source->index;
    auto result = std::make_unique<emacs_rope> ();
    size_t retained = start;
    for (size_t slot = index.locate (start, true); start < end; ++slot)
      {
        auto entry = index[slot];
        const auto &leaf = entry.leaf;
        size_t stop = std::min (entry.character_end, end);
        if (leaf.lines.feeds)
          {
            size_t first = leaf.byte_at (start - (entry.character_end - leaf.characters));
            Bytes input {leaf.data.get () + first, stop - start};
            size_t feeds = input.size () == leaf.size ? leaf.lines.feeds
              : std::count (input.begin (), input.end (), '\n');
            if (feeds)
              {
                if (!append_range (*result, *source, retained, start))
                  return nullptr;
                size_t n = input.size () + (eol == EMACS_UTF8_CRLF ? feeds : 0);
                auto data = std::make_shared_for_overwrite<unsigned char[]> (n);
                size_t at = 0;
                for (unsigned char c : input)
                  {
                    if (c == '\n' && eol == EMACS_UTF8_CRLF)
                      data[at++] = '\r';
                    data[at++] = c == '\n' && eol == EMACS_UTF8_CR ? '\r' : c;
                  }
                // A full leaf of LFs can expand to two full ASCII leaves.
                size_t cut = n > block ? n / 2 : n;
                if (!result->index_leaf (data, cut)
                    || (cut < n && !result->index_leaf ({data, data.get () + cut}, n - cut)))
                  return nullptr;
                result->copied += n;
                retained = stop;
              }
          }
        start = stop;
      }
    if (!append_range (*result, *source, retained, end))
      return nullptr;
    *allocated = result->allocation ();
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

// A match against a published Unicode run proves both validity and
// character count without allocating a second index.  A pipe read may
// split a scalar at either end.  Leave those reads to the stream decoder.
bool
emacs_rope_match_bytes (const emacs_rope *base, size_t offset,
                        const unsigned char *data, size_t n,
                        size_t *origin, size_t *characters)
{
  if (!base || !data || !n || !origin || !characters
      || !matches_run (*base, offset, {data, n}))
    return false;
  size_t end;
  if (!emacs_rope_character_at_byte (base, offset, origin)
      || !emacs_rope_character_at_byte (base, offset + n, &end))
    return false;
  *characters = end - *origin;
  return true;
}

// A backward comparison starts just before each exclusive endpoint.
// The caller bounds LIMIT by the bytes available in both directions.
static size_t
matching_bytes (const emacs_rope &base, const emacs_rope &part,
                size_t xoff, size_t yoff, size_t limit, bool backward)
{
  size_t n = 0;
  while (n < limit)
    {
      size_t a = backward ? xoff - n - 1 : xoff + n;
      size_t b = backward ? yoff - n - 1 : yoff + n;
      size_t lo, hi, start, end;
      auto x = emacs_rope_leaf (&base, a, &lo, &hi);
      auto y = emacs_rope_leaf (&part, b, &start, &end);
      size_t step = std::min (limit - n, backward ? std::min (a - lo, b - start) + 1
                                                  : std::min (hi - a, end - b));
      x += a - lo;
      y += b - start;
      if (backward)
        {
          x -= step - 1;
          y -= step - 1;
        }
      if (x != y && std::memcmp (x, y, step))
        {
          for (size_t i = 0; i < step; ++i)
            {
              size_t pos = backward ? step - i - 1 : i;
              if (x[pos] != y[pos])
                return n + i;
            }
        }
      n += step;
    }
  return n;
}

bool
emacs_rope_binary_equal (const emacs_rope *a, const emacs_rope *b,
                         size_t first, size_t last)
{
  return a && b && first <= last && last <= a->index.bytes () && last <= b->index.bytes ()
    && matching_bytes (*a, *b, first, first, last - first, false) == last - first;
}

size_t
emacs_rope_common_edge (const emacs_rope *a, size_t first,
                        const emacs_rope *b, size_t second,
                        size_t count, bool backward)
{
  size_t ax, ay, bx, by;
  if (!count || !emacs_rope_byte_offset (a, first, &ax)
      || !emacs_rope_byte_offset (b, second, &bx)
      || count > a->index.characters () - first
      || count > b->index.characters () - second
      || !emacs_rope_byte_offset (a, first + count, &ay)
      || !emacs_rope_byte_offset (b, second + count, &by))
    return 0;
  size_t bytes = matching_bytes (*a, *b, backward ? ay : ax, backward ? by : bx,
                                 std::min (ay - ax, by - bx), backward);
  if (bytes == ay - ax && bytes == by - bx)
    return count;
  // A mismatch can split a scalar.  Count only complete characters
  // on the matched side, including for two-byte internal escapes.
  size_t cut = backward ? ay - bytes : ax + bytes;
  size_t pos, byte;
  if (!emacs_rope_character_at_byte (a, cut, &pos))
    std::abort ();
  if (!backward)
    return pos - first;
  if (!emacs_rope_byte_offset (a, pos, &byte))
    std::abort ();
  return first + count - pos - (byte != cut);
}

emacs_rope_match
emacs_rope_match_block (const emacs_rope *base, const emacs_rope *part,
                        size_t before, size_t after)
{
  emacs_rope_match result {};
  if (!base || !part || !part->index.bytes ())
    return result;
  size_t n = base->index.bytes (), m = part->index.bytes ();
  size_t left = before >= n ? 0
    : matching_bytes (*base, *part, before, 0, std::min (n - before, m), false);
  size_t right = after >= n ? 0
    : matching_bytes (*base, *part, n - after, m, std::min (n - after, m), true);
  size_t cut = part->index.bytes () - right;
  // Round an incomplete prefix down and an incomplete suffix up.
  size_t first, byte;
  if (!emacs_rope_character_at_byte (part, left, &result.prefix)
      || !emacs_rope_character_at_byte (part, cut, &first)
      || !emacs_rope_byte_offset (part, first, &byte))
    std::abort ();
  result.suffix = part->index.characters () - first - (byte != cut);
  if (!cut && !emacs_rope_character_at_byte (base, base->index.bytes () - after - right,
                                            &result.origin))
    std::abort ();
  return result;
}

namespace {
// One forward pass over the source.  Retain whole leaves between edits,
// and pack adjacent fragments together so dense edits do not produce
// one leaf per character.  The scratch buffer holds at most two blocks.
struct Editor
{
  const emacs_rope &source;
  emacs_rope &result;
  size_t slot = 0, character = 0, offset = 0;
  std::vector<unsigned char> pending;

  bool flush ()
  {
    if (!result.fill ({pending}, 0, pending.size ()))
      return false;
    pending.clear ();
    return true;
  }

  bool write (Bytes bytes)
  {
    if (bytes.empty ())
      return true;
    if (bytes.size () > block)
      return flush () && result.fill ({bytes}, 0, bytes.size ());
    pending.insert (pending.end (), bytes.begin (), bytes.end ());
    return pending.size () < block || flush ();
  }

  bool write_unibyte (Bytes input)
  {
    for (auto c : input)
      {
        if (c >= 0x80)
          {
            pending.push_back (0xc0 | ((c >> 6) & 1));
            c = 0x80 | (c & 0x3f);
          }
        pending.push_back (c);
        if (pending.size () >= block && !flush ())
          return false;
      }
    return true;
  }

  // Keep the sealed directory for repeated edits in one small leaf.
  // Validate all new bytes before exposing this version to readers.
  bool patch_leaf (const emacs_rope_edit_range &edit, emacs_rope_delta *output,
                   size_t at, Index::View entry, size_t begin, size_t stop, size_t n)
  {
    const auto &leaf = entry.leaf;
    auto data = std::make_shared_for_overwrite<unsigned char[]> (n);
    std::memcpy (data.get (), leaf.data.get (), begin);
    if (edit.bytes)
      std::memcpy (data.get () + begin, edit.text, edit.bytes);
    std::memcpy (data.get () + begin + edit.bytes,
                 leaf.data.get () + stop, leaf.size - stop);
    Leaf updated;
    if (!result.index_leaf (std::move (data), n, nullptr, nullptr, &updated))
      return false;
    if (output)
      {
        size_t start = entry.end - leaf.size;
        *output = {edit.start, edit.end, start + begin, start + stop,
                   edit.characters, edit.bytes, start + begin};
      }
    result.copied += n;
    result.index.rewrite (source.index, at, leaf, std::move (updated));
    return true;
  }

  // For a single cursor edit, keep large edges as slices of their
  // existing allocation.  Pack short adjacent runs with the replacement
  // so typing does not make one new leaf per key.
  bool single (const emacs_rope_edit_range &edit, emacs_rope_delta *output,
               size_t reserve, bool unibyte = false)
  {
    const auto &index = source.index;
    if (!unibyte && edit.start == index.characters () && index.size ()
        && edit.bytes && edit.bytes <= stride)
      {
        const auto &leaf = index[index.size () - 1].leaf;
        std::shared_ptr<const unsigned char[]> data;
        if (claim_tail (source, result, leaf, edit.bytes, data, stride / 4))
          {
            std::memcpy (result.extension->data + leaf.size, edit.text, edit.bytes);
            result.copied += edit.bytes;
            // Repack once on promotion so the directory cannot pin the
            // previous allocation (possibly a slice of a file mapping).
            if (!source.extension)
              result.index.retain (index, 0, index.size () - 1);
            if (output)
              *output = {edit.start, edit.end, index.bytes (), index.bytes (),
                         edit.characters, edit.bytes, index.bytes ()};
            return result.index_leaf (std::move (data), leaf.size + edit.bytes,
                                      &leaf, source.extension ? &index : nullptr);
          }
      }
    size_t first = index.locate (edit.start, true);
    size_t last = index.locate (edit.end, true);
    if (first && index[first - 1].character_end == edit.start
        && index[first - 1].leaf.size < stride)
      --first;
    if (!unibyte && edit.bytes <= stride && index.can_patch_interior (first))
      {
        auto entry = index[first];
        const auto &leaf = entry.leaf;
        if (leaf.size < stride && edit.end <= entry.character_end)
          {
            size_t origin = entry.character_end - leaf.characters;
            size_t begin = leaf.byte_at (edit.start - origin);
            size_t stop = leaf.byte_at (edit.end - origin);
            size_t n = begin + edit.bytes + (leaf.size - stop);
            if (n && n <= stride)
              return patch_leaf (edit, output, first, entry, begin, stop, n);
          }
      }
    result.index.reserve (reserve);
    result.index.retain (index, 0, first);
    if (first < index.size ())
      {
        auto entry = index[first];
        const auto &leaf = entry.leaf;
        size_t bytes = leaf.byte_at (edit.start - (entry.character_end - leaf.characters));
        if (bytes >= stride)
          {
            // Keep one scalar with a short insertion so deleting it
            // leaves a reusable cursor leaf even far from block edges.
            size_t prefix = bytes;
            if (!unibyte && edit.start == edit.end && edit.bytes < stride - 4
                && index.can_patch_interior (first))
              {
                --prefix;
                while ((leaf.data[prefix] & 0xc0) == 0x80)
                  --prefix;
              }
            if (!result.retain_edge (leaf, 0, prefix)
                || !write (leaf.bytes ().subspan (prefix, bytes - prefix)))
              return false;
          }
        else if (!write (leaf.bytes ().first (bytes)))
          return false;
      }
    if (output)
      {
        size_t at = result.index.bytes () + pending.size ();
        *output = {edit.start, edit.end, at, index.bytes (), edit.characters, edit.bytes, at};
      }
    Bytes input {edit.text, edit.bytes};
    if (!(unibyte ? write_unibyte (input) : write (input)))
      return false;
    if (last < index.size ())
      {
        auto entry = index[last];
        const auto &leaf = entry.leaf;
        size_t skip = leaf.byte_at (edit.end - (entry.character_end - leaf.characters));
        if (output)
          output->last_byte = entry.end - leaf.size + skip;
        if (leaf.size - skip < stride)
          {
            if (!write (leaf.bytes ().subspan (skip)))
              return false;
            ++last;
          }
        else if (skip)
          {
            if (!flush () || !result.retain_edge (leaf, skip, leaf.size - skip))
              return false;
            ++last;
          }
      }
    if (!flush ())
      return false;
    result.index.retain (index, last, index.size ());
    return true;
  }

  size_t source_byte () const
  {
    return (slot ? source.index[slot - 1].end : 0) + offset;
  }

  bool advance (size_t target, bool keep)
  {
    const auto &entries = source.index;
    if (!keep && character < target && entries[slot].character_end <= target)
      {
        // Skip even a large deletion without decoding its interior.
        slot = entries.locate (target, true);
        character = entries[slot - 1].character_end;
        offset = 0;
      }
    while (character < target)
      {
        const auto &entry = entries[slot];
        const auto &leaf = entry.leaf;
        if (entry.character_end <= target)
          {
            if (keep && !offset && leaf.size >= block / 4)
              {
                if (!flush ())
                  return false;
                size_t last = entries.locate (target, true);
                result.index.retain (entries, slot, last);
                slot = last;
                character = entries[slot - 1].character_end;
                continue;
              }
            else if (keep && !write (leaf.bytes ().subspan (offset)))
              return false;
            character = entry.character_end;
            ++slot;
            offset = 0;
          }
        else
          {
            // The source contains validated scalars.  Continue from the
            // previous endpoint when several edits occupy the same leaf.
            size_t begin = offset;
            size_t first = entry.character_end - leaf.characters;
            offset = leaf.byte_at (target - first, character - first, offset);
            if (keep && !write (leaf.bytes ().subspan (begin, offset - begin)))
              return false;
            character = target;
          }
      }
    return true;
  }
};
}

bool
emacs_rope_has_byte8 (const emacs_rope *rope)
{
  return rope && rope->index.mixed ();
}

bool
emacs_rope_unicode_range (const emacs_rope *rope, size_t start, size_t end)
{
  return rope && rope->index.unicode_range (start, end);
}

emacs_edit_status
emacs_plan_fragment (emacs_edit_plan *plan, size_t start, size_t end,
                     const emacs_rope *fragment, size_t limit)
{
  if (!fragment || fragment->index.mixed ())
    return EMACS_EDIT_ENCODING;
  return plan_edit_bounds (plan, start, end, fragment->index.characters (), limit);
}

static emacs_rope *build_transaction (
  const emacs_rope *, const emacs_rope_edit_range *, const emacs_rope *const *,
  size_t, emacs_rope_delta *, size_t, size_t, bool *, size_t *);

emacs_rope *
emacs_rope_transaction (const emacs_rope *source, const emacs_rope_edit_range *edits,
                        const emacs_rope *const *fragments, bool checkpoints,
                        size_t count, emacs_rope_delta *output, size_t final_limit,
                        size_t step_limit, bool *too_large, size_t *allocated)
try
  {
    std::unique_ptr<emacs_rope> result (build_transaction (
      source, edits, fragments, count, output, final_limit, step_limit, too_large,
      allocated));
    if (!checkpoints || !result || !output || count < 2 || source->index.joined ()
        || result->index.joined ())
      return result.release ();
    auto batch = std::make_shared<emacs_rope::Batch> (emacs_rope::Batch {
      Index::Saved (source->index), Index::Saved (result->index), {}, {}});
    batch->edits.reserve (count);
    for (const auto &e : std::span (output, count))
      if (e.start != e.end || e.characters)
        batch->edits.push_back (e);
    if (batch->edits.size () > 1)
      {
        // Bound checkpoint storage even for generated edit scripts.
        // The same cut separates adjacent states in both directions.
        if (batch->edits.size () <= 1024)
          {
            batch->edges.resize (batch->edits.size ());
            emacs_rope scratch;
            auto prepare = [&] (const Index &index, size_t pos, bool left, Leaf &edge) {
              size_t slot = index.locate (pos);
              if (slot == index.size ())
                return true;
              auto entry = index[slot];
              const auto &leaf = entry.leaf;
              size_t offset = pos - (entry.end - leaf.size);
              if (!offset || (leaf.uniform_width () && !leaf.lines.feeds))
                return true;
              if (!scratch.retain_edge (leaf, left ? 0 : offset,
                                        left ? offset : leaf.size - offset, &edge))
                return false;
              edge.data.reset ();
              return true;
            };
            for (size_t i = 1; i < batch->edits.size (); ++i)
              {
                const auto &e = batch->edits[i];
                auto &edges = batch->edges[i];
                if (!prepare (source->index, e.first_byte, true, edges.left)
                    || !prepare (result->index, e.offset, false, edges.right))
                  return nullptr;
              }
            *allocated += scratch.extra_bytes
              + batch->edges.capacity () * sizeof (emacs_rope::Batch::Edges);
          }
        *allocated += sizeof *batch + batch->edits.capacity () * sizeof *output;
        result->batch = std::move (batch);
      }
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_undo_slice (const emacs_rope *source, size_t first, size_t last,
                       const emacs_rope *result, size_t *allocated)
{
  auto part = emacs_rope_slice (source, first, last, allocated);
  const auto *version = result ? result : source;
  using Role = emacs_rope::Role;
  if (!part || !version->batch || version->role != Role::version || first == last)
    return part;
  // Bind an immutable fragment to one exact edit.  The Lisp undo list
  // may be reordered or rewritten, so length and position alone cannot
  // authorize publishing a different root.
  const auto &edits = version->batch->edits;
  size_t i = version->cursor;
  if (result)
    {
      if (!version->batch->before.matches (source->index))
        return part;
      auto it = std::lower_bound (edits.begin (), edits.end (), last,
                                  [] (const auto &e, size_t n) { return e.end < n; });
      if (it == edits.end () || it->start != first || it->end != last)
        return part;
      i = it - edits.begin ();
      part->role = Role::removed;
    }
  else if (i < edits.size () && first == edits[i].start
           && last - first == edits[i].characters)
    part->role = Role::inserted;
  else if (i && first == edits[i - 1].start && last == edits[i - 1].end)
    {
      --i;
      part->role = Role::removed;
    }
  else
    return part;
  part->batch = version->batch;
  part->cursor = i;
  return part;
}

// Undo walks left to right, redo right to left.  At each boundary
// the next edit starts at its original character position.  No
// intermediate index is built from a preceding intermediate.
static emacs_rope *
replay_batch (const emacs_rope &source, const emacs_rope_edit_range &edit,
              const emacs_rope *part, size_t *allocated)
{
  using Role = emacs_rope::Role;
  const auto &batch = source.batch;
  if (!batch || source.role != Role::version)
    return nullptr;
  const auto &edits = batch->edits;
  for (bool undo : {true, false})
    {
      if (undo ? source.cursor == edits.size () : !source.cursor)
        continue;
      size_t i = undo ? source.cursor : source.cursor - 1;
      const auto &e = edits[i];
      if (edit.start != e.start || edit.end != (undo ? e.start + e.characters : e.end)
          || edit.characters != (undo ? e.end - e.start : e.characters)
          || edit.bytes != (undo ? e.last_byte - e.first_byte : e.bytes))
        continue;
      if (part && (part->batch != batch || part->cursor != i
                   || part->role != (undo ? Role::removed : Role::inserted)))
        continue;
      emacs_rope before, after;
      if (!batch->before.restore (before.index) || !batch->after.restore (after.index))
        return nullptr;
      if (!part && edit.bytes
          && !matches_run (undo ? before : after, undo ? e.first_byte : e.offset,
                           {edit.text, edit.bytes}))
        continue;
      size_t cursor = undo ? i + 1 : i;
      after.batch = batch;
      auto next = cursor == 0 || cursor == edits.size ()
        ? share_version (cursor ? before : after, true, allocated)
        : emacs_rope_storage_batch_step (&before, edits[cursor].first_byte,
                                         &after, edits[cursor].offset, allocated);
      if (next)
        {
          next->batch = batch;
          next->cursor = cursor;
        }
      return next;
    }
  return nullptr;
}

emacs_rope *
emacs_rope_storage_edit (const emacs_rope *source, const emacs_rope_edit_range *edit,
                         bool unibyte, size_t *allocated)
{
  return emacs_rope_storage_edit_grouped (source, edit, unibyte, SIZE_MAX, allocated);
}

emacs_rope *
emacs_rope_storage_edit_grouped (const emacs_rope *source, const emacs_rope_edit_range *edit,
                                 bool unibyte, size_t group, size_t *allocated)
try
  {
    *allocated = 0;
    if (!source || !edit || (edit->bytes && !edit->text)
        || (unibyte && edit->bytes != edit->characters))
      return nullptr;
    size_t original = source->index.characters ();
    emacs_edit_plan plan {original, original};
    if (plan_edit_bounds (&plan, edit->start, edit->end, edit->characters, SIZE_MAX / 4)
        != EMACS_EDIT_OK || edit->bytes < edit->characters
        || edit->bytes > 4 * edit->characters)
      return nullptr;

    if (source->batch && !unibyte)
      if (auto next = replay_batch (*source, *edit, nullptr, allocated))
        return next;
    // Shared pages carry their own escape flags.  Only clipped edges
    // and inserted bytes need reindexing, even on a large deletion.
    auto result = std::make_unique<emacs_rope> ();
    result->allow_byte8 = true;
    result->local = true;
    const auto &run = source->typing;
    if (run && !edit->bytes && edit->start == run->at
        && plan.characters == run->before.chars
        && run->before.restore (result->index))
      {
        result->typing = run->prior.lock ();
        result->replay = std::make_shared<const emacs_rope::Replay> (
          Index::Saved (source->index), run, source->replay);
        *allocated = sizeof *result + sizeof (emacs_rope::Replay);
        return result.release ();
      }

    // An equal-sized branch may contain different bytes.  Compare the
    // proposed insertion against the saved version before publishing it.
    // External octets still go through the escaping builder below.
    const auto &forward = source->replay;
    if (forward && !unibyte && edit->start == edit->end
        && edit->start == forward->group->at
        && plan.characters == forward->after.chars
        && edit->bytes == forward->after.length - source->index.bytes ()
        && forward->after.restore (result->index))
      {
        size_t byte;
        if (emacs_rope_byte_offset (result.get (), edit->start, &byte)
            && matches_run (*result, byte, {edit->text, edit->bytes}))
          {
            result->typing = forward->group;
            result->replay = forward->next.lock ();
            *allocated = sizeof *result;
            return result.release ();
          }
        result->index = Index {};
      }
    Editor editor {*source, *result, 0, 0, 0, {}};
    size_t reserve = std::min (source->index.size (), plan.characters / (block / 4) + 1);
    if (!editor.single (*edit, nullptr, reserve, unibyte)
        || result->index.characters () != plan.characters)
      return nullptr;
    *allocated = result->allocation ();
    // A string-backed undo entry can restore the pre-deletion index
    // just like redo of a typing group.  The byte comparison above
    // also protects edits to the undo string and divergent branches.
    if (!edit->bytes && group == edit->start && edit->end > edit->start
        && plan.characters && !source->index.joined () && !result->index.joined ()
        && source->index.bytes () - result->index.bytes () < block)
      {
        auto inverse = std::make_shared<const emacs_rope::Typing> (
          group, Index::Saved (result->index), std::weak_ptr<const emacs_rope::Typing> {});
        result->replay = std::make_shared<const emacs_rope::Replay> (
          Index::Saved (source->index), std::move (inverse), source->replay);
        *allocated += sizeof (emacs_rope::Typing) + sizeof (emacs_rope::Replay);
      }
    if (edit->start == edit->end && edit->characters && original
        && !source->index.joined () && edit->bytes < block)
      {
        if (run && group == run->at && edit->start >= run->at
            && edit->start - run->at == original - run->before.chars)
          result->typing = run;
        else if (group == edit->start)
          {
            result->typing = std::make_shared<const emacs_rope::Typing> (
              edit->start, Index::Saved (source->index), run);
            *allocated += sizeof (emacs_rope::Typing);
          }
      }
    return result.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_edit (const emacs_rope *source, const emacs_rope_edit_range *edits,
                 size_t count, emacs_rope_delta *output, size_t *allocated)
{
  bool too_large;
  return emacs_rope_edit_bounded (source, edits, count, output, SIZE_MAX, SIZE_MAX,
                                  &too_large, allocated);
}

emacs_rope *
emacs_rope_edit_bounded (const emacs_rope *source, const emacs_rope_edit_range *edits,
                         size_t count, emacs_rope_delta *output, size_t final_limit,
                         size_t step_limit, bool *too_large, size_t *allocated)
{
  return build_transaction (source, edits, nullptr, count, output, final_limit,
                            step_limit, too_large, allocated);
}

static emacs_rope *
build_transaction (const emacs_rope *source, const emacs_rope_edit_range *edits,
                   const emacs_rope *const *fragments, size_t count,
                   emacs_rope_delta *output, size_t final_limit,
                   size_t step_limit, bool *too_large, size_t *allocated)
try
  {
    *allocated = 0;
    *too_large = false;
    if (!source || source->index.mixed () || (count && !edits))
      return nullptr;
    if (!count)
      {
        if (source->index.bytes () > final_limit)
          {
            *too_large = true;
            return nullptr;
          }
        return share_version (*source, true, allocated);
      }
    size_t bound = std::min (final_limit, step_limit);
    bool check_bytes = source->index.bytes () > bound;
    size_t room = check_bytes ? 0 : bound - source->index.bytes ();
    size_t original = source->index.characters ();
    emacs_edit_plan plan {original, original};
    // For one splice, index_leaf validates the inserted UTF-8 and
    // the final scalar total checks its declared length.  In a batch,
    // incorrect lengths could cancel or split a scalar between edits.
    for (size_t i = count; i > 0; --i)
      {
        const auto &e = edits[i - 1];
        if (e.bytes > room)
          check_bytes = true;
        else
          room -= e.bytes;
        if (fragments && fragments[i - 1])
          {
            const auto *part = fragments[i - 1];
            if (e.text || part->index.bytes () != e.bytes
                || part->index.characters () != e.characters
                || emacs_plan_fragment (&plan, e.start, e.end, part, SIZE_MAX / 4)
                     != EMACS_EDIT_OK)
              return nullptr;
          }
        else if (count == 1 && !check_bytes)
          {
            if (plan_edit_bounds (&plan, e.start, e.end, e.characters, SIZE_MAX / 4)
                != EMACS_EDIT_OK || (e.bytes && !e.text)
                || e.bytes < e.characters || e.bytes > 4 * e.characters)
              return nullptr;
          }
        else if (emacs_plan_edit (&plan, e.start, e.end, e.text, e.bytes,
                                  e.characters, SIZE_MAX / 4) != EMACS_EDIT_OK)
          return nullptr;
      }
    // Avoid extra index lookups unless even the upper bound (no
    // deletions) could exceed a limit.  Marker relocation and hooks
    // observe descending intermediate sizes in the live editor.
    if (check_bytes)
      {
        size_t size = source->index.bytes ();
        for (size_t i = count; i > 0; --i)
          {
            const auto &e = edits[i - 1];
            if (e.start != e.end)
              {
                size_t a, b;
                if (!emacs_rope_byte_offset (source, e.start, &a)
                    || !emacs_rope_byte_offset (source, e.end, &b))
                  return nullptr;
                size -= b - a;
              }
            if (size > step_limit || e.bytes > step_limit - size)
              {
                *too_large = true;
                return nullptr;
              }
            size += e.bytes;
          }
        if (size > final_limit)
          {
            *too_large = true;
            return nullptr;
          }
      }
    if (count == 1 && fragments && fragments[0])
      {
        const auto &e = edits[0];
        if (output)
          {
            size_t a, b;
            if (!emacs_rope_byte_offset (source, e.start, &a)
                || !emacs_rope_byte_offset (source, e.end, &b))
              return nullptr;
            *output = {e.start, e.end, a, b, e.characters, e.bytes, a};
          }
        return emacs_rope_replace_range (source, e.start, e.end, fragments[0],
                                         0, e.characters, allocated);
      }
    auto root = std::make_unique<emacs_rope> ();
    root->local = true;
    size_t reserve = std::min (source->index.size (), plan.characters / (block / 4) + 1);
    Editor editor {*source, *root, 0, 0, 0, {}};
    if (count == 1)
      {
        if (!editor.single (edits[0], output, reserve))
          return nullptr;
      }
    else
      {
        root->index.reserve (reserve);
        for (size_t i = 0; i < count; ++i)
          {
            const auto &e = edits[i];
            if (!editor.advance (e.start, true))
              return nullptr;
            size_t first = output ? editor.source_byte () : 0;
            if (!editor.advance (e.end, false))
              return nullptr;
            if (output)
              output[i] = {e.start, e.end, first, editor.source_byte (),
                           e.characters, e.bytes, root->index.bytes () + editor.pending.size ()};
            if (fragments && fragments[i])
              {
                if (!editor.flush ()
                    || !append_range (*root, *fragments[i], 0, e.characters))
                  return nullptr;
              }
            else if (!editor.write ({e.text, e.bytes}))
              return nullptr;
          }
        if (!editor.advance (original, true) || !editor.flush ())
          return nullptr;
      }
    if (root->index.characters () != plan.characters)
      return nullptr;
    *allocated = root->allocation ();
    return root.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_cut (const emacs_rope *source, size_t first, size_t last,
                emacs_rope **fragment, size_t *allocated)
{
  if (emacs_rope_has_byte8 (source))
    {
      *fragment = nullptr;
      *allocated = 0;
      return nullptr;
    }
  return emacs_rope_storage_cut (source, first, last, fragment, allocated);
}

emacs_rope *
emacs_rope_storage_cut (const emacs_rope *source, size_t first, size_t last,
                        emacs_rope **fragment, size_t *allocated)
try
  {
    *fragment = nullptr;
    *allocated = 0;
    if (!source || first >= last || last > source->index.characters ())
      return nullptr;
    if (source->batch)
      {
        emacs_rope_edit_range erase {first, last, nullptr, 0, 0};
        std::unique_ptr<emacs_rope> rest (replay_batch (*source, erase, nullptr, allocated));
        if (rest)
          {
            size_t bytes;
            *fragment = emacs_rope_undo_slice (source, first, last, nullptr, &bytes);
            if (!*fragment)
              {
                *allocated = bytes;
                return nullptr;
              }
            *allocated += bytes;
            return rest.release ();
          }
      }
    const auto &cut = source->cut;
    if (cut && first == cut->at && last - first == cut->removed.chars
        && cut->before.matches (source->index))
      {
        auto remaining = std::make_unique<emacs_rope> ();
        auto part = std::make_unique<emacs_rope> ();
        if (cut->after.restore (remaining->index) && cut->removed.restore (part->index))
          {
            remaining->local = true;
            part->cut = cut;
            *allocated = sizeof *remaining + sizeof *part;
            *fragment = part.release ();
            return remaining.release ();
          }
      }
    // Keep both cut boundaries as leaf boundaries, even for short
    // edges.  Replaying the fragment can then retain every checkpoint.
    auto remaining = std::make_unique<emacs_rope> ();
    remaining->local = true;
    auto part = std::make_unique<emacs_rope> ();
    remaining->allow_byte8 = part->allow_byte8 = source->index.mixed ();
    size_t removed = last - first;
    size_t kept = source->index.characters () - removed;
    auto reserve = [&] (size_t chars) {
      return std::min (source->index.size (), chars / (block / 4) + 1);
    };
    remaining->index.reserve (reserve (kept));
    part->index.reserve (reserve (removed));
    if (!append_range (*remaining, *source, 0, first)
        || !append_range (*remaining, *source, last, source->index.characters ())
        || !append_range (*part, *source, first, last))
      return nullptr;
    *allocated = remaining->allocation ();
    size_t bytes = part->allocation ();
    // For these three retained ranges, extra storage can only be
    // newly indexed edge checkpoints.  Preserve expensive splits on
    // undo instead of rescanning the same mixed text on the next cut.
    if (remaining->index.characters () && !part->extra_bytes && !remaining->extra_bytes)
      {
        part->cut = std::make_shared<const emacs_rope::Cut> (
          first, Index::Saved (source->index), Index::Saved (remaining->index),
          Index::Saved (part->index));
        bytes += sizeof (emacs_rope::Cut);
      }
    *allocated += bytes;
    *fragment = part.release ();
    return remaining.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_replace_range (const emacs_rope *base, size_t first, size_t last,
                          const emacs_rope *input, size_t start, size_t end,
                          size_t *allocated)
{
  if ((base && base->index.mixed ()) || (input && input->index.mixed ()))
    {
      *allocated = 0;
      return nullptr;
    }
  return emacs_rope_storage_replace_range (base, first, last, input, start, end, allocated);
}

emacs_rope *
emacs_rope_storage_replace_range (const emacs_rope *base, size_t first, size_t last,
                                  const emacs_rope *input, size_t start, size_t end,
                                  size_t *allocated)
try
  {
    *allocated = 0;
    if (!base || !input
        || first > last || last > base->index.characters ()
        || start > end || end > input->index.characters ())
      return nullptr;
    if (base->batch && !start && end == input->index.characters ())
      {
        emacs_rope_edit_range edit {first, last, nullptr, input->index.bytes (), end};
        if (auto next = replay_batch (*base, edit, input, allocated))
          return next;
      }
    if (!first && last == base->index.characters () && !start
        && end == input->index.characters ())
      return share_version (*input, true, allocated);
    const auto &cut = input->cut;
    if (cut && first == last && first == cut->at && !start
        && end == input->index.characters () && cut->removed.matches (input->index)
        && cut->after.matches (base->index))
      {
        auto restored = std::make_unique<emacs_rope> ();
        if (cut->before.restore (restored->index))
          {
            restored->cut = cut;
            restored->local = true;
            *allocated = sizeof *restored;
            return restored.release ();
          }
      }
    size_t a, b, c, d;
    if (!emacs_rope_byte_offset (base, first, &a)
        || !emacs_rope_byte_offset (base, last, &b)
        || !emacs_rope_byte_offset (input, start, &c)
        || !emacs_rope_byte_offset (input, end, &d)
        || d - c > SIZE_MAX - (base->index.bytes () - (b - a)))
      return nullptr;
    auto root = std::make_unique<emacs_rope> ();
    root->local = true;
    root->allow_byte8 = base->index.mixed () || input->index.mixed ();
    if (!append_range (*root, *base, 0, first)
        || !append_range (*root, *input, start, end)
        || !append_range (*root, *base, last, base->index.characters ()))
      return nullptr;
    *allocated = root->allocation ();
    if (first == last && !start && end == input->index.characters ())
      *allocated += root->remember_insertion (first, base->index, input->index);
    return root.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }

emacs_rope *
emacs_rope_insert (const emacs_rope *source, size_t offset,
                   const emacs_rope *const *parts, size_t count, size_t *allocated)
try
  {
    *allocated = 0;
    const emacs_rope empty;
    if (!source)
      source = &empty;
    size_t original = source->index.characters ();
    if (source->index.mixed () || offset > original || (count && !parts))
      return nullptr;
    size_t bytes = source->index.bytes ();
    for (size_t i = 0; i < count; ++i)
      {
        if (!parts[i] || parts[i]->index.mixed () || parts[i]->index.bytes () > SIZE_MAX - bytes)
          return nullptr;
        bytes += parts[i]->index.bytes ();
      }
    if (!original && count == 1)
      return share_version (*parts[0], false, allocated);
    if (bytes == source->index.bytes ())
      return share_version (*source, false, allocated);
    auto root = std::make_unique<emacs_rope> ();
    if (!append_range (*root, *source, 0, offset))
      return nullptr;
    for (size_t i = 0; i < count; ++i)
      root->index.retain (parts[i]->index, 0, parts[i]->index.size ());
    if (!append_range (*root, *source, offset, original)
        || root->index.bytes () != bytes)
      return nullptr;
    *allocated = root->allocation ();
    if (count == 1)
      *allocated += root->remember_insertion (offset, source->index, parts[0]->index);
    return root.release ();
  }
catch (...)
  {
    *allocated = SIZE_MAX;
    return nullptr;
  }
