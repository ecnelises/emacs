// SPDX-License-Identifier: GPL-3.0-or-later
#include "damage.h"

#include <algorithm>
#include <bit>
#include <cstring>

namespace {
size_t
band_height (size_t height)
{
  return std::max<size_t> (8, height / 64 + (height % 64 != 0));
}

size_t
tile_width (size_t width)
{
  return ((width - 1) / 1024 + 1) * 16;
}

struct grid
{
  size_t row_bytes, tile_bytes, tile_height, columns;
  uint64_t all;

  explicit grid (emacs_surface_layout layout)
    : row_bytes (layout.width * 4),
      tile_bytes (tile_width (layout.width) * 4),
      tile_height (band_height (layout.height)),
      columns ((row_bytes - 1) / tile_bytes + 1),
      all (columns == 64 ? UINT64_MAX : (uint64_t (1) << columns) - 1)
  {}
};

// One differing pixel marks the entire column of this strip.  Rows
// are always relative to the supplied base, including partial clips.
uint64_t
strip_changes (const unsigned char *src, const unsigned char *dst, size_t stride,
               size_t width, size_t height, size_t tile_bytes, uint64_t all)
{
  uint64_t dirty = 0;
  for (size_t y = 0; y < height && dirty != all; ++y)
    {
      const size_t offset = y * stride;
      uint64_t todo = all & ~dirty;
      // A difference anywhere in a column settles it for this strip.
      // Compare long clean runs together, skipping settled columns
      // even when ink on subsequent rows would fail a full-row test.
      if (!dirty)
        {
          if (!std::memcmp (src + offset, dst + offset, width))
            continue;
        }
      else if (std::popcount (todo & ~(todo << 1)) <= 2)
        {
          for (uint64_t runs = todo; runs;)
            {
              const unsigned first = std::countr_zero (runs);
              const unsigned end = first + std::countr_one (runs >> first);
              const uint64_t rest = end == 64 ? 0 : runs & (UINT64_MAX << end);
              const size_t left = first * tile_bytes;
              const size_t right = std::min (width, end * tile_bytes);
              if (end - first > 1
                  && !std::memcmp (src + offset + left, dst + offset + left, right - left))
                todo &= ~(runs ^ rest);
              runs = rest;
            }
        }
      for (; todo; todo &= todo - 1)
        {
          const size_t x = std::countr_zero (todo) * tile_bytes;
          if (std::memcmp (src + offset + x, dst + offset + x,
                           std::min (tile_bytes, width - x)))
            dirty |= todo & -todo;
        }
    }
  return dirty;
}
}

emacs_scroll_blit
emacs_compose_scroll (emacs_scroll_blit a, emacs_scroll_blit b)
{
  // Intersect the first destination with the second source.  Preserve
  // the original source coordinates even across a direction reversal.
  const uint64_t first = std::max (a.to, b.from);
  const uint64_t end = std::min (uint64_t (a.to) + a.height,
                                 uint64_t (b.from) + b.height);
  if (a.x == b.x && a.width == b.width && first < end)
    {
      const uint64_t from = a.from + (first - a.to);
      const uint64_t to = b.to + (first - b.from);
      if (std::max (from, to) + (end - first) <= UINT32_MAX)
        return {a.x, uint32_t (from), uint32_t (to), a.width,
                from == to ? 0 : uint32_t (end - first)};
    }
  return uint64_t (a.width) * a.height > uint64_t (b.width) * b.height ? a : b;
}

void
emacs_record_scroll (emacs_scroll_plan *plan, emacs_scroll_blit move)
{
  if (!move.width || !move.height || move.from == move.to)
    return;
  auto area = [] (emacs_scroll_blit m) { return uint64_t (m.width) * m.height; };
  unsigned smallest = 0;
  for (unsigned i = 0; i < plan->count; ++i)
    {
      const auto old = plan->moves[i];
      // Stacked windows can have identical horizontal bounds.  Compose
      // only when the second source reads the first destination.
      if (old.x == move.x && old.width == move.width
          && old.to < uint64_t (move.from) + move.height
          && move.from < uint64_t (old.to) + old.height)
        {
          auto combined = emacs_compose_scroll (old, move);
          plan->moves[i] = combined.height ? combined : plan->moves[--plan->count];
          return;
        }
      if (area (old) < area (plan->moves[smallest]))
        smallest = i;
    }
  if (plan->count < EMACS_MAX_SCROLLS)
    plan->moves[plan->count++] = move;
  else if (area (move) > area (plan->moves[smallest]))
    plan->moves[smallest] = move;
}

static bool
valid_scroll (emacs_surface_layout layout, emacs_scroll_blit move)
{
  const auto bottom = std::max (move.from, move.to);
  return layout.height <= UINT32_MAX && move.width && move.height
    && move.from != move.to && move.x < layout.width
    && move.width <= layout.width - move.x && bottom < layout.height
    && move.height <= layout.height - bottom;
}

size_t
emacs_scroll_copy (emacs_surface_layout layout, void *pixels,
                   emacs_scroll_blit move, uint64_t writes,
                   emacs_scroll_trace *trace)
{
  if (!pixels || !valid_scroll (layout, move))
    {
      if (trace)
        trace->move.height = 0;
      return SIZE_MAX;
    }
  auto base = static_cast<unsigned char *> (pixels) + size_t (move.x) * 4;
  const size_t bytes = size_t (move.width) * 4;
  // Rows are distinct.  Copy from the outgoing edge to preserve any
  // source rows that are also destinations of this translation.
  for (size_t i = 0; i < move.height; ++i)
    {
      const size_t row = move.to > move.from ? move.height - 1 - i : i;
      std::memcpy (base + (move.to + row) * layout.stride,
                   base + (move.from + row) * layout.stride, bytes);
    }
  if (trace)
    {
      *trace = {move, writes, 0, {}, 0};
      uint64_t bands = emacs_damage_bands (layout.height, move.to,
                                           size_t (move.to) + move.height);
      emacs_damage_clip (&trace->copied, layout.width, bands, move.x,
                         size_t (move.x) + move.width);
    }
  return bytes * move.height;
}

size_t
emacs_scroll_from_front (emacs_surface_layout layout, void *writer, const void *front,
                         const emacs_damage *stale, uint64_t writes,
                         emacs_scroll_blit move, emacs_damage *dirty)
{
  if (!writer || !front || writer == front || !stale || !dirty
      || !valid_scroll (layout, move) || layout.width > SIZE_MAX / 4
      || layout.stride < layout.width * 4 || layout.height > SIZE_MAX / layout.stride)
    return SIZE_MAX;

  const grid g (layout);
  const size_t left = size_t (move.x) * 4, bytes = size_t (move.width) * 4;
  const size_t right = left + bytes, bottom = size_t (move.to) + move.height;
  auto remaining = *stale;
  // Keep partial edge tiles so the pixels outside the move survive.
  const size_t first = left / g.tile_bytes + (left % g.tile_bytes != 0);
  const size_t end = right == g.row_bytes ? g.columns : right / g.tile_bytes;
  if (first < end)
    {
      const uint64_t covered = (UINT64_MAX << first) & (UINT64_MAX >> (64 - end));
      for (size_t y = 0, b = 0; y < layout.height; y += g.tile_height, ++b)
        if (y >= move.to && std::min (y + g.tile_height, layout.height) <= bottom)
          remaining.rows[b] &= ~covered;
    }
  size_t stored = emacs_surface_repair (layout, front, writer, &remaining);
  // The front is immutable.  Only earlier drawing (e.g. cursor erasure)
  // requires reading the writer, so still respect vertical overlap.
  for (size_t i = 0; i < move.height; ++i)
    {
      const size_t row = move.to > move.from ? move.height - 1 - i : i;
      const size_t src = move.from + row;
      const void *base = (writes >> (src / g.tile_height)) & 1 ? writer : front;
      std::memcpy (static_cast<unsigned char *> (writer)
                   + (move.to + row) * layout.stride + left,
                   static_cast<const unsigned char *> (base) + src * layout.stride + left,
                   bytes);
    }
  emacs_damage_clip (dirty, layout.width, emacs_damage_bands (layout.height, move.to, bottom),
                     move.x, size_t (move.x) + move.width);
  return stored + bytes * move.height;
}

size_t
emacs_scroll_surface (emacs_surface_layout layout, void *pixels, emacs_scroll_blit move,
                      emacs_scroll_blit verified, const emacs_damage *changes, uint64_t writes,
                      emacs_scroll_trace *trace)
{
  return emacs_repair_and_scroll (layout, pixels, move, verified, changes,
                                  writes, trace, nullptr, nullptr, nullptr, false);
}

size_t
emacs_repair_and_scroll (emacs_surface_layout layout, void *pixels, emacs_scroll_blit move,
                         emacs_scroll_blit verified, const emacs_damage *changes,
                         uint64_t writes, emacs_scroll_trace *trace, const void *latest,
                         const emacs_damage *stale, size_t *repaired, bool original)
{
  if (trace)
    trace->move.height = 0;
  if (!pixels || !changes || writes == UINT64_MAX
      || !valid_scroll (layout, move) || !valid_scroll (layout, verified)
      || move.x != verified.x || move.width != verified.width)
    return SIZE_MAX;
  const int64_t delta = int64_t (move.to) - move.from;
  const int64_t prior = int64_t (verified.to) - verified.from;
  const bool reverse = delta == -prior;
  if (!reverse && delta != prior)
    return SIZE_MAX;
  const size_t first = reverse ? verified.from : verified.to;
  const size_t end = first + verified.height;
  if (end <= move.to || first >= size_t (move.to) + move.height)
    return SIZE_MAX;

  const grid g (layout);
  auto base = static_cast<unsigned char *> (pixels);
  const size_t left = size_t (move.x) * 4, right = left + size_t (move.width) * 4;
  const uint64_t columns = (UINT64_MAX << (left / g.tile_bytes))
    & (UINT64_MAX >> (63 - (right - 1) / g.tile_bytes));
  auto stores = [&] (size_t dst, size_t a, size_t b) {
    if (dst >= first && dst < end && !((writes >> a | writes >> b) & 1))
      return columns & changes->rows[reverse ? b : a];
    return columns;
  };
  // For a reversal, latest[verified.to] equals original[verified.from].
  // A stale tile in that exact writer can already contain the result.
  emacs_damage retained;
  size_t retained_tiles = 0;
  const bool returning = reverse && original && stale;
  if (returning)
    retained = {};
  if (stale)
    {
      if (!latest || latest == pixels || !repaired)
        return SIZE_MAX;
      // Omit a repair only when every pixel of that stale tile will
      // be overwritten.  Partial edge tiles must keep their margins.
      auto remaining = *stale;
      uint64_t whole = columns;
      if (left % g.tile_bytes)
        whole &= whole - 1;
      if (right != g.row_bytes && right % g.tile_bytes)
        whole &= ~(uint64_t (1) << ((right - 1) / g.tile_bytes));
      const size_t bottom = size_t (move.to) + move.height;
      for (size_t y = 0, b = 0; y < layout.height; y += g.tile_height, ++b)
        {
          if (!remaining.rows[b])
            continue;
          if ((writes >> b) & 1)
            return SIZE_MAX;
          const size_t stop = std::min (y + g.tile_height, layout.height);
          if (y < move.to || stop > bottom)
            continue;
          // A translated band intersects at most two source bands.
          // Rows outside the proof always copy every column.
          const size_t lo = std::max (y, first), hi = std::min (stop, end);
          uint64_t skip = whole;
          if (lo < hi)
            {
              skip &= stores (lo, (lo - move.to + move.from) / g.tile_height, b);
              skip &= stores (hi - 1, (hi - 1 - move.to + move.from) / g.tile_height, b);
            }
          // Only whole tiles untouched since the prior scroll qualify.
          // A source draw anywhere in the translated band breaks equality.
          if (returning && y >= first && stop <= end)
            {
              size_t source = y - move.to + move.from;
              if (!(writes & emacs_damage_bands (layout.height, source, source + stop - y)))
                {
                  retained.rows[b] = skip & remaining.rows[b];
                  retained_tiles += std::popcount (retained.rows[b]);
                }
            }
          remaining.rows[b] &= ~skip;
        }
      *repaired = emacs_surface_repair (layout, latest, pixels, &remaining);
    }
  size_t written = 0;
  if (trace)
    *trace = {move, writes, 0, {}, retained_tiles};
  // Limit comparisons to a few bands even if most of the earlier
  // translation was invalidated by drawing.
  size_t compare_rows = 8 * g.tile_height;
  // The last verified scroll proved latest[to] == older[from].
  // If the old source tile did not change, latest[to] == latest[from].
  // The same equality works in reverse.  Any intervening drawing in
  // either band invalidates the proof.  Copy in overlap-safe row order.
  for (uint32_t i = 0; i < move.height; ++i)
    {
      size_t row = move.to > move.from ? move.height - 1 - i : i;
      size_t src = move.from + row, dst = move.to + row;
      size_t a = src / g.tile_height, b = dst / g.tile_height;
      uint64_t dirty = stores (dst, a, b);
      // An omitted tile can still be a source for a different row.
      // Only untouched bands may read from the preceding image.
      const auto input = stale && stale->rows[a]
        ? static_cast<const unsigned char *> (latest) : base;
      // Outside the verified span a cursor or a clipped edge can
      // invalidate an entire row.  Compare with the actual destination
      // after partial repair.  Stale tiles can already hold the desired
      // value but must still be compared with the front at publication.
      if (compare_rows && dirty == columns
          && (dst < first || dst >= end || ((writes >> a | writes >> b) & 1)))
        {
          --compare_rows;
          const size_t offset = left / g.tile_bytes;
          const size_t x = offset * g.tile_bytes;
          dirty = strip_changes (input + src * layout.stride + x,
                                 base + dst * layout.stride + x, layout.stride,
                                 right - x, 1, g.tile_bytes, columns >> offset) << offset;
          if (trace && stale)
            trace->copied.rows[b] |= stale->rows[b] & columns;
        }
      // Retained tiles still need damage tracking against the front.
      if (trace)
        trace->copied.rows[b] |= dirty;
      if (returning)
        dirty &= ~retained.rows[b];
      while (dirty)
        {
          unsigned start = std::countr_zero (dirty);
          unsigned stop = start + std::countr_one (dirty >> start);
          dirty = stop == 64 ? 0 : dirty & (UINT64_MAX << stop);
          size_t x = std::max (left, start * g.tile_bytes);
          size_t n = std::min (right, stop * g.tile_bytes) - x;
          std::memcpy (base + dst * layout.stride + x,
                       input + src * layout.stride + x, n);
          written += n;
        }
    }
  return written;
}

// Compose the proof only over the intersection of the old destination
// and the new source.  For each intervening write, also invalidate its
// translated bands.  The band grid need not align with the scroll step.
static void
extend_trace (emacs_scroll_trace &trace, emacs_scroll_blit move,
              uint64_t frame_writes, uint64_t writes, size_t height, const grid &g)
{
  const auto prior = trace.move;
  if (prior.height && prior.x == move.x && prior.width == move.width
      && prior.to < move.from + move.height && move.from < prior.to + prior.height)
    {
      const auto combined = emacs_compose_scroll (prior, move);
      if (combined.height)
        {
          uint64_t uncertain = 0;
          for (uint64_t todo = writes | trace.uncertain; todo; todo &= todo - 1)
            {
              size_t top = std::countr_zero (todo) * g.tile_height;
              size_t first = std::max<size_t> (top, move.from);
              size_t end = std::min<size_t> (top + g.tile_height, move.from + move.height);
              if (first < end)
                uncertain |= emacs_damage_bands (height, first - move.from + move.to,
                                                 end - move.from + move.to);
            }
          trace.move = combined;
          trace.before |= writes;
          trace.uncertain = uncertain;
          return;
        }
    }
  trace = {move, frame_writes, 0, {}, 0};
}

size_t
emacs_scroll_repeated (emacs_surface_layout layout, void *pixels, emacs_scroll_blit move,
                       uint64_t writes, emacs_scroll_steps *cache, uint64_t frame_writes,
                       emacs_scroll_trace *trace)
{
  return emacs_repair_and_repeat (layout, pixels, move, writes, cache,
                                  frame_writes, trace, nullptr, nullptr, nullptr);
}

size_t
emacs_repair_and_repeat (emacs_surface_layout layout, void *pixels, emacs_scroll_blit move,
                         uint64_t writes, emacs_scroll_steps *cache, uint64_t frame_writes,
                         emacs_scroll_trace *trace, const void *latest,
                         const emacs_damage *stale, size_t *repaired)
{
  const auto old = cache->move;
  const unsigned valid = cache->valid;
  cache->valid = 0;
  auto fail = [&] () -> size_t {
    if (trace)
      trace->move.height = 0;
    return SIZE_MAX;
  };
  if (!pixels || !valid_scroll (layout, move))
    return fail ();
  const bool down = move.to > move.from;
  const size_t step = down ? move.to - move.from : move.from - move.to;
  const size_t count = (move.height - 1) / step + 1;
  if (count < 2 || count > EMACS_SCROLL_STRIPS)
    return fail ();
  const bool same = old.x == move.x && old.width == move.width
    && old.from == move.from && old.to == move.to && old.height == move.height;
  const grid g (layout);
  const size_t left = size_t (move.x) * 4, width = size_t (move.width) * 4;
  auto base = static_cast<unsigned char *> (pixels) + left;
  const uint64_t all = UINT64_MAX >> (63 - (width - 1) / g.tile_bytes);
  struct strip
  {
    size_t row, height;
    bool reuse;
  };
  auto at = [&] (size_t i) {
    size_t height = std::min (step, move.height - i * step);
    size_t row = down ? move.height - i * step - height : i * step;
    size_t top = std::min (move.from, move.to) + row;
    bool reuse = same && i < valid
      && !(writes & emacs_damage_bands (layout.height, top, top + step + height));
    return strip {row, height, reuse};
  };

  uint64_t skipped = 0;
  if (stale)
    {
      if (!latest || latest == pixels || !repaired)
        return fail ();
      // Only cached pairs guarantee stores before we inspect the writer.
      // Intersect their coverage over every strip touching a surface band.
      emacs_damage omit = *stale;
      uint64_t compare = 0;
      for (size_t i = 0; i < count; ++i)
        {
          auto [row, height, reuse] = at (i);
          size_t dst = move.to + row;
          if (!reuse)
            {
              // A fresh comparison needs both sides fully repaired.
              size_t top = std::min (move.from, move.to) + row;
              compare |= emacs_damage_bands (layout.height, top, top + step + height);
              continue;
            }
          uint64_t mask = cache->dirty[i] << (left / g.tile_bytes);
          // Unaligned surface tiles need stores from both adjacent
          // strip columns.  Never skip an uncovered right margin.
          if (left % g.tile_bytes)
            mask &= mask << 1;
          size_t right = left + width;
          if (right < g.row_bytes && right % g.tile_bytes)
            mask &= ~(uint64_t (1) << (right / g.tile_bytes));
          for (size_t b = dst / g.tile_height; b <= (dst + height - 1) / g.tile_height; ++b)
            omit.rows[b] &= mask;
        }
      emacs_damage remaining = *stale;
      for (size_t b = 0, y = 0; y < layout.height; ++b, y += g.tile_height)
        {
          if (!remaining.rows[b])
            continue;
          if ((frame_writes >> b) & 1)
            return fail ();
          if (!omit.rows[b] || ((compare >> b) & 1) || y < move.to
              || std::min (layout.height, y + g.tile_height) > size_t (move.to) + move.height)
            continue;
          remaining.rows[b] &= ~omit.rows[b];
          skipped |= uint64_t (1) << b;
        }
      *repaired = emacs_surface_repair (layout, latest, pixels, &remaining);
    }
  if (trace)
    extend_trace (*trace, move, frame_writes, writes, layout.height, g);
  size_t written = 0;
  for (size_t i = 0; i < count; ++i)
    {
      auto [row, height, reuse] = at (i);
      auto src = base + (move.from + row) * layout.stride;
      auto dst = base + (move.to + row) * layout.stride;
      uint64_t dirty = reuse ? cache->dirty[i]
        : strip_changes (src, dst, layout.stride, width, height, g.tile_bytes, all);
      if (trace && dirty)
        {
          // Strip columns start at move.x, unlike surface tile columns.
          // An unaligned strip tile can touch two surface columns.
          uint64_t mask = dirty << (left / g.tile_bytes);
          if (left % g.tile_bytes)
            mask |= mask << 1;
          const size_t first = move.to + row;
          for (size_t band = first / g.tile_height;
               band <= (first + height - 1) / g.tile_height; ++band)
            trace->copied.rows[band] |= mask;
        }
      // Both sides of pair i move into pair i-1.  The incoming edge
      // and a partial pair have no complete successor proof.
      if (i && height == step)
        cache->dirty[cache->valid++] = dirty;
      while (dirty)
        {
          unsigned first = std::countr_zero (dirty);
          unsigned end = first + std::countr_one (dirty >> first);
          dirty = end == 64 ? 0 : dirty & (UINT64_MAX << end);
          size_t x = first * g.tile_bytes;
          size_t n = std::min (width, end * g.tile_bytes) - x;
          // An unrepaired destination may also be a source.  Each
          // skipped band is untouched by drawing in this writer.
          size_t y = 0;
          while (y < height)
            {
              const unsigned char *input = src;
              size_t stop = height;
              if (skipped)
                {
                  size_t origin = move.from + row, band = (origin + y) / g.tile_height;
                  stop = std::min (height, (band + 1) * g.tile_height - origin);
                  if ((skipped >> band) & 1)
                    input = static_cast<const unsigned char *> (latest)
                      + left + origin * layout.stride;
                }
              for (; y < stop; ++y)
                std::memcpy (dst + y * layout.stride + x, input + y * layout.stride + x, n);
            }
          written += n * height;
        }
    }
  cache->move = move;
  return written;
}

static emacs_scroll_blit
match_scroll (emacs_surface_layout layout, const void *previous,
              const void *current, emacs_scroll_blit move,
              const emacs_scroll_trace *trace, uint64_t after)
{
  if (!previous || !current || !valid_scroll (layout, move))
    return {};
  auto src = static_cast<const unsigned char *> (previous)
    + move.from * layout.stride + size_t (move.x) * 4;
  auto dst = static_cast<const unsigned char *> (current)
    + move.to * layout.stride + size_t (move.x) * 4;
  if (trace && (move.from != trace->move.from || move.to != trace->move.to
                || move.height != trace->move.height || move.x != trace->move.x
                || move.width != trace->move.width))
    trace = nullptr;
  if (trace)
    after |= trace->uncertain;
  const size_t step = band_height (layout.height);
  uint32_t begin = 0, best = 0, length = 0;
  for (uint32_t row = 0; row < move.height; ++row)
    {
      const size_t offset = row * layout.stride;
      // The move assigned every destination pixel its source value,
      // including pixels proved equal.  Recheck only when the source
      // changed before the move or the destination changed afterward.
      const bool known = trace && !((trace->before >> ((move.from + row) / step)
                                    | after >> ((move.to + row) / step)) & 1);
      if (!known && std::memcmp (src + offset, dst + offset, size_t (move.width) * 4))
        {
          begin = row + 1;
          if (move.height - begin <= length)
            break;
        }
      else if (row - begin + 1 > length)
        {
          best = begin;
          length = row - begin + 1;
        }
    }
  return {move.x, move.from + best, move.to + best, move.width, length};
}

emacs_scroll_blit
emacs_match_scroll (emacs_surface_layout layout, const void *previous,
                    const void *current, emacs_scroll_blit move)
{
  return match_scroll (layout, previous, current, move, nullptr, 0);
}

uint64_t
emacs_damage_bands (size_t height, size_t top, size_t bottom)
{
  bottom = std::min (height, bottom);
  if (top >= bottom)
    return 0;
  size_t step = band_height (height);
  size_t last = (bottom - 1) / step;
  return (UINT64_MAX << (top / step)) & (UINT64_MAX >> (63 - last));
}

void
emacs_damage_clip (emacs_damage *clips, size_t width, uint64_t bands,
                   size_t left, size_t right)
{
  right = std::min (width, right);
  if (left >= right)
    return;
  const size_t step = tile_width (width);
  const uint64_t mask = (UINT64_MAX << (left / step))
                        & (UINT64_MAX >> (63 - (right - 1) / step));
  for (; bands; bands &= bands - 1)
    clips->rows[std::countr_zero (bands)] |= mask;
}

// A tile is reusable only if every backing pixel, including alpha,
// matches the first.  Ignore row padding and accept unaligned surfaces.
static uint32_t
uniform_color (const unsigned char *p, size_t stride, size_t w, size_t h)
{
  uint32_t color;
  std::memcpy (&color, p, 4);
  if ((color >> 24) != 255 || std::memcmp (p, p + 4, (w - 1) * 4))
    return 0;
  for (size_t y = 1; y < h; ++y)
    if (std::memcmp (p, p + y * stride, w * 4))
      return 0;
  return color;
}

emacs_background_stats
emacs_background_plan (emacs_background_cache *cache, uint64_t serial,
                       const emacs_damage *changes, const void *pixels,
                       size_t stride, size_t budget, emacs_regions *regions,
                       uint32_t colors[EMACS_BACKGROUND_RUNS])
{
  emacs_background_stats stats {};
  const size_t width = regions->width, height = regions->height;
  // A dropped offer breaks the chain of exact differences.  Forget
  // even negative results since previously mixed tiles may now be solid.
  const bool consecutive = changes && cache->serial && serial == cache->serial + 1
    && width == cache->width && height == cache->height;
  cache->width = width;
  cache->height = height;
  cache->serial = serial;
  if (!consecutive)
    cache->known = {};
  else
    for (size_t row = 0; row < 64; ++row)
      cache->known.rows[row] &= ~changes->rows[row];

  // An intervening frame with no render pass still invalidates changed
  // tiles.  Its untouched neighbors need no new read on the next pass.
  if (!pixels || !colors || !width || !height || stride / 4 < width
      || stride > SIZE_MAX / height || regions->count >= EMACS_MAX_REGIONS)
    return stats;

  emacs_damage excluded {};
  for (size_t i = 0; i < regions->count; ++i)
    {
      auto r = regions->drawn[i];
      uint64_t bands = emacs_damage_bands (height, r.y, size_t (r.y) + r.height);
      emacs_damage_clip (&excluded, width, bands, r.x, size_t (r.x) + r.width);
    }

  struct run { emacs_pixel_rect rect; uint32_t color; };
  run candidates[64];
  size_t count = 0;
  const auto *src = static_cast<const unsigned char *> (pixels);
  const grid g ({width, height, stride});
  size_t step = g.tile_bytes / 4;
  for (size_t y = 0, row = 0; y < height; y += g.tile_height, ++row)
    {
      size_t h = std::min (g.tile_height, height - y);
      auto &known = cache->known.rows[row];
      uint64_t dirty = consecutive ? changes->rows[row] : 0;
      // Delay inspecting a newly changed tile until it survives a
      // frame.  Continuous typing and scrolling should not rescan it.
      uint64_t available = g.all & ~(excluded.rows[row] | dirty);
      for (uint64_t todo = available & ~known; todo; todo &= todo - 1)
        {
          size_t col = std::countr_zero (todo), x = col * step;
          size_t w = std::min (step, width - x);
          if (w * h > budget)
            break;
          stats.scanned += w * h;
          budget -= w * h;
          cache->bgra[row][col] = uniform_color (src + y * stride + x * 4, stride, w, h);
          known |= uint64_t (1) << col;
        }

      // One long run per band bounds the cost of fragmented text.
      size_t left = 0, length = 0, start = 0, next = 0;
      uint32_t color = 0, prev = 0;
      for (uint64_t todo = available & known; todo; todo &= todo - 1)
        {
          size_t col = std::countr_zero (todo);
          uint32_t c = cache->bgra[row][col];
          if (c != prev || col != next)
            start = col;
          prev = c;
          next = col + 1;
          size_t span = std::min (width, (col + 1) * step) - start * step;
          if (c && span > length)
            left = start * step, length = span, color = c;
        }
      if (!length)
        continue;
      if (count)
        {
          auto &last = candidates[count - 1];
          auto &r = last.rect;
          if (last.color == color && r.x == left && r.width == length && r.y + r.height == y)
            {
              r.height += h;
              continue;
            }
        }
      candidates[count++] = {{uint32_t (left), uint32_t (y), uint32_t (length),
                              uint32_t (h)}, color};
    }

  auto area = [] (const run &r) { return size_t (r.rect.width) * r.rect.height; };
  std::sort (candidates, candidates + count,
             [&] (const run &a, const run &b) { return area (a) > area (b); });
  for (size_t i = 0; i < count && i < EMACS_BACKGROUND_RUNS; ++i)
    {
      const run &item = candidates[i];
      if (!emacs_regions_add (regions, item.rect))
        break;
      colors[stats.count++] = item.color;
      stats.pixels += area (item);
    }
  return stats;
}

uint64_t
emacs_damage_take (emacs_damage *remaining, uint64_t *pending, uint64_t bands,
                   const emacs_damage *clips, emacs_damage *subset)
{
  *subset = {};
  uint64_t copies = 0;
  for (uint64_t todo = bands & *pending; todo; todo &= todo - 1)
    {
      const unsigned i = std::countr_zero (todo);
      const uint64_t bit = UINT64_C (1) << i;
      auto &row = remaining->rows[i];
      const uint64_t take = clips ? row & clips->rows[i] : row;
      if (take)
        {
          copies |= bit;
          subset->rows[i] = take;
          row &= ~take;
        }
      if (!row)
        *pending &= ~bit;
    }
  return copies;
}

static bool
surface_diff (emacs_surface_layout layout, const void *previous,
              const void *current, uint64_t bands, emacs_damage *out,
              const emacs_scroll_trace *trace, uint64_t after,
              const emacs_damage *clips)
{
  const grid g (layout);
  auto old = static_cast<const unsigned char *> (previous);
  auto now = static_cast<const unsigned char *> (current);
  *out = {};
  bool changed = false;
  for (; bands; bands &= bands - 1)
    {
      const unsigned band = std::countr_zero (bands);
      auto &mask = out->rows[band];
      const size_t first = band * g.tile_height;
      if (first >= layout.height)
        continue;
      const size_t offset = first * layout.stride;
      const size_t height = std::min (g.tile_height, layout.height - first);
      // In a band untouched by other drawing, only tiles actually
      // written by the scroll can differ from the repaired image.
      uint64_t scan = trace && !(((trace->before | after) >> band) & 1)
        ? trace->copied.rows[band] & g.all : g.all;
      if (clips)
        scan &= clips->rows[band];
      while (scan)
        {
          const unsigned left = std::countr_zero (scan);
          const unsigned end = left + std::countr_one (scan >> left);
          scan = end == 64 ? 0 : scan & (UINT64_MAX << end);
          const size_t x = left * g.tile_bytes;
          const size_t bytes = std::min (g.row_bytes, end * g.tile_bytes) - x;
          const uint64_t span = UINT64_MAX >> (64 - (end - left));
          mask |= strip_changes (old + offset + x, now + offset + x,
                                 layout.stride, bytes, height, g.tile_bytes, span) << left;
        }
      changed |= mask != 0;
    }
  return changed;
}

bool
emacs_surface_diff_tiles (emacs_surface_layout layout, const void *previous,
                          const void *current, uint64_t bands,
                          const emacs_damage *clips, emacs_damage *out)
{
  return surface_diff (layout, previous, current, bands, out, nullptr, 0, clips);
}

bool
emacs_surface_diff (emacs_surface_layout layout, const void *previous,
                    const void *current, uint64_t bands, emacs_damage *out)
{
  return surface_diff (layout, previous, current, bands, out, nullptr, 0, nullptr);
}

bool
emacs_surface_finish (emacs_surface_layout layout, const void *previous,
                      const void *current, uint64_t bands,
                      const emacs_damage *clips,
                      const emacs_scroll_trace *trace, uint64_t after,
                      emacs_damage *out, emacs_scroll_plan *plan)
{
  if (trace && !valid_scroll (layout, trace->move))
    trace = nullptr;
  const unsigned count = plan->count;
  plan->count = 0;
  if (!surface_diff (layout, previous, current, bands, out, trace, after, clips))
    return false;
  for (unsigned i = 0; i < count; ++i)
    {
      auto match = match_scroll (layout, previous, current, plan->moves[i], trace, after);
      if (match.height)
        plan->moves[plan->count++] = match;
    }
  return true;
}

void
emacs_damage_merge (emacs_damage *stale, const emacs_damage *changes)
{
  for (size_t i = 0; i < 64; ++i)
    stale->rows[i] |= changes->rows[i];
}

size_t
emacs_surface_repair (emacs_surface_layout layout, const void *latest,
                      void *writer, const emacs_damage *stale)
{
  const grid g (layout);
  auto src = static_cast<const unsigned char *> (latest);
  auto dst = static_cast<unsigned char *> (writer);
  size_t bytes = 0;
  for (size_t y = 0; y < layout.height; y += g.tile_height)
    {
      uint64_t mask = stale ? stale->rows[y / g.tile_height] & g.all : g.all;
      const size_t height = std::min (g.tile_height, layout.height - y);
      while (mask)
        {
          // Adjacent dirty tiles make one span per scan line.
          const unsigned first = std::countr_zero (mask);
          const unsigned end = first + std::countr_one (mask >> first);
          mask = end == 64 ? 0 : mask & (UINT64_MAX << end);
          const size_t x = first * g.tile_bytes;
          const size_t count = std::min (g.row_bytes, end * g.tile_bytes) - x;
          for (size_t row = y; row < y + height; ++row)
            {
              const size_t offset = row * layout.stride + x;
              std::memcpy (dst + offset, src + offset, count);
            }
          bytes += count * height;
        }
    }
  return bytes;
}
