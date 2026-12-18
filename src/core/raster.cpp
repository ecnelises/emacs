// SPDX-License-Identifier: GPL-3.0-or-later
#include "raster.h"

#include <array>
#include <cmath>
#include <cstring>
#include <functional>
#include <memory>
#include <new>
#include <string_view>

namespace {
constexpr size_t budget = 8 * 1024 * 1024;
constexpr size_t capacity = 64;
using bytes = std::unique_ptr<unsigned char[]>;

struct sample
{
  const void *resource;
  uint64_t ink;
  double scale;
  size_t hash, length, row, rows, input_stride, first, end;
  bytes geometry, before, after;

  size_t cost () const
  {
    return (input_stride ? rows : 1) * row + (end - first) * row;
  }

  const unsigned char *input (size_t y) const
  {
    return before.get () + y * input_stride;
  }

  bool matches (const emacs_raster_run &r, size_t key) const
  {
    if (hash != key || resource != r.resource || ink != r.ink || scale != r.scale
        || length != r.geometry_bytes || rows != r.rows || row != r.row_bytes
        || std::memcmp (geometry.get (), r.geometry, length))
      return false;
    auto src = static_cast<const unsigned char *> (r.pixels);
    for (size_t y = 0; y < rows; ++y)
      if (std::memcmp (src + y * r.stride, input (y), row))
        return false;
    return true;
  }

  bool capture (const emacs_raster_run &r, size_t key)
  {
    resource = r.resource;
    ink = r.ink;
    scale = r.scale;
    hash = key;
    length = r.geometry_bytes;
    row = r.row_bytes;
    rows = r.rows;
    geometry.reset (new (std::nothrow) unsigned char[length]);
    if (!geometry)
      return false;
    std::memcpy (geometry.get (), r.geometry, length);

    // Repeated backgrounds need only one reference row.  A later hit
    // must still match every input byte, even outside visible ink.
    auto src = static_cast<const unsigned char *> (r.pixels);
    input_stride = 0;
    for (size_t y = 1; y < rows; ++y)
      if (std::memcmp (src, src + y * r.stride, row))
        {
          input_stride = row;
          break;
        }
    size_t count = input_stride ? rows : 1;
    before.reset (new (std::nothrow) unsigned char[row * count]);
    if (!before)
      return false;
    for (size_t y = 0; y < count; ++y)
      std::memcpy (before.get () + y * row, src + y * r.stride, row);
    return true;
  }

  bool finish (const emacs_raster_run &r)
  {
    auto src = static_cast<const unsigned char *> (r.pixels);
    auto same = [&] (size_t y) {
      return !std::memcmp (input (y), src + y * r.stride, row);
    };
    first = 0;
    end = rows;
    while (first < end && same (first))
      ++first;
    if (first == end)
      return false;
    while (same (end - 1))
      --end;
    after.reset (new (std::nothrow) unsigned char[(end - first) * row]);
    if (!after)
      return false;
    for (size_t y = first; y < end; ++y)
      std::memcpy (after.get () + (y - first) * row, src + y * r.stride, row);
    return true;
  }

  bool replay (const emacs_raster_run &r, bool verify) const
  {
    auto dst = static_cast<unsigned char *> (r.pixels);
    if (verify)
      for (size_t y = 0; y < rows; ++y)
        {
          auto expected = y >= first && y < end
            ? after.get () + (y - first) * row : input (y);
          if (std::memcmp (dst + y * r.stride, expected, row))
            return false;
        }
    for (size_t y = first; y < end; ++y)
      std::memcpy (dst + y * r.stride, after.get () + (y - first) * row, row);
    return true;
  }
};
}

struct emacs_raster_cache
{
  void (*retain) (const void *);
  void (*release) (const void *);
  std::array<std::unique_ptr<sample>, capacity> entries {};
  size_t count = 0, used = 0;

  void evict ()
  {
    auto &old = entries[--count];
    used -= old->cost ();
    if (release)
      release (old->resource);
    old.reset ();
  }

  void clear ()
  {
    while (count)
      evict ();
  }

  ~emacs_raster_cache () { clear (); }
};

emacs_raster_cache *
emacs_raster_create (void (*retain) (const void *), void (*release) (const void *))
{
  if (!!retain != !!release)
    return nullptr;
  return new (std::nothrow) emacs_raster_cache {retain, release};
}

void
emacs_raster_destroy (emacs_raster_cache *cache)
{
  delete cache;
}

size_t
emacs_raster_pixel_bytes (const emacs_raster_cache *cache)
{
  return cache ? cache->used : 0;
}

emacs_raster_result
emacs_raster_paint (emacs_raster_cache *cache, const emacs_raster_run *run,
                    bool verify, void (*draw) (void *), void *context)
{
  if (!cache || !run || !draw || !run->resource || !run->pixels || !run->geometry
      || !std::isfinite (run->scale) || run->scale <= 0
      || !run->geometry_bytes || run->geometry_bytes > 4096
      || !run->rows || run->rows > 256 || !run->row_bytes || run->row_bytes % 4
      || run->row_bytes > budget / 16 / run->rows
      || run->stride < run->row_bytes || run->stride > SIZE_MAX / run->rows)
    return EMACS_RASTER_BYPASS;
  const auto &r = *run;
  // The hash only rejects misses.  Geometry and pixels are authoritative.
  const size_t key = std::hash<std::string_view> {} (
    {static_cast<const char *> (r.geometry), r.geometry_bytes});
  auto &entries = cache->entries;
  for (size_t i = 0; i < cache->count; ++i)
    if (entries[i]->matches (r, key))
      {
        if (verify)
          draw (context);
        if (!entries[i]->replay (r, verify))
          {
            cache->clear ();
            return EMACS_RASTER_MISMATCH;
          }
        for (; i; --i)
          entries[i].swap (entries[i - 1]);
        return EMACS_RASTER_REPLAY;
      }
  std::unique_ptr<sample> fresh (new (std::nothrow) sample);
  if (!fresh || !fresh->capture (r, key))
    return EMACS_RASTER_BYPASS;
  draw (context);
  if (!fresh->finish (r))
    return EMACS_RASTER_DRAWN;
  if (cache->retain)
    cache->retain (r.resource);
  while (cache->count == capacity || cache->used + fresh->cost () > budget)
    cache->evict ();
  cache->used += fresh->cost ();
  for (size_t i = cache->count++; i; --i)
    entries[i] = std::move (entries[i - 1]);
  entries[0] = std::move (fresh);
  return EMACS_RASTER_DRAWN;
}
