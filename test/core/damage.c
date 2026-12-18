/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "damage.h"
#include <stdlib.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) return __LINE__; } while (0)

static int
exercise (size_t width, size_t height)
{
  size_t stride = width * 4 + 17, size = stride * height;
  struct emacs_surface_layout layout = {width, height, stride};
  struct emacs_damage changes, stale = {0};
  unsigned char *a = calloc (size, 1), *b = calloc (size, 1);
  unsigned char *writer = malloc (size);
  CHECK (a && b && writer);
  memset (writer, 0xab, size);
  CHECK (emacs_surface_repair (layout, a, writer, NULL) == width * height * 4);
  CHECK (!emacs_surface_diff (layout, writer, a, UINT64_MAX, &changes));
  CHECK (!emacs_surface_repair (layout, a, writer, &changes));

  // Compare a lazy writer with an eagerly repaired image.  Keep the
  // cumulative clip mask, revisit earlier tiles and flush whole bands
  // before a simulated scroll read.  Padding must remain untouched.
  struct emacs_damage remaining = {0}, announced = {0}, part;
  uint64_t pending = emacs_damage_bands (height, 0, height);
  emacs_damage_clip (&remaining, width, pending, 0, width);
  memset (writer, 0xab, size);
  size_t stored = 0;
  uint32_t seed = 123;
  for (unsigned i = 0; i < 256; ++i)
    {
      seed = seed * 1664525u + 1013904223u;
      size_t x = seed % width;
      size_t y = (seed >> 12) % height;
      uint64_t band = emacs_damage_bands (height, y, y + 1);
      emacs_damage_clip (&announced, width, band, x, x + 1);
      uint64_t taken = emacs_damage_take (&remaining, &pending, band, &announced, &part);
      CHECK (!(taken & ~band));
      stored += emacs_surface_repair (layout, a, writer, &part);
      CHECK (!emacs_surface_diff_tiles (layout, b, writer, band, &announced, &changes));
      writer[y * stride + x * 4] = b[y * stride + x * 4] = 1 + i % 255;
      CHECK (!emacs_damage_take (&remaining, &pending, band, &announced, &part));
      CHECK (!emacs_surface_repair (layout, a, writer, &part));
      if (i % 17 == 0)
        {
          emacs_damage_take (&remaining, &pending, band, NULL, &part);
          stored += emacs_surface_repair (layout, a, writer, &part);
          CHECK (!(pending & band));
          CHECK (!emacs_surface_diff (layout, b, writer, band, &changes));
        }
    }
  emacs_damage_take (&remaining, &pending, UINT64_MAX, NULL, &part);
  stored += emacs_surface_repair (layout, a, writer, &part);
  CHECK (!pending && stored == width * height * 4);
  CHECK (!emacs_surface_diff (layout, b, writer, UINT64_MAX, &changes));
  for (size_t y = 0; y < height; ++y)
    for (size_t x = width * 4; x < stride; ++x)
      CHECK (writer[y * stride + x] == 0xab);
  memcpy (b, a, size);
  emacs_surface_repair (layout, a, writer, NULL);

  // Clip bounds are in pixels, with independent masks on each band.
  // The last row and column can both be partial tiles.
  for (size_t i = 0; i < 20; ++i)
    {
      struct emacs_damage clips = {0}, limited;
      uint64_t selected = 0;
      for (size_t j = 0; j < 5; ++j)
        {
          size_t x = j ? (i * 443 + j * 79) % width : width - 1;
          size_t y = j ? (i * 137 + j * 23) % height : height - 1;
          size_t stop = x + 1 + i * 3;
          uint64_t bands = emacs_damage_bands (height, y, y + 3);
          selected |= bands;
          emacs_damage_clip (&clips, width, bands, x, stop);
          for (size_t row = y; row < height && row < y + 3; ++row)
            for (size_t col = x; col < width && col < stop; ++col)
              b[row * stride + col * 4 + (i % 4)] ^= 1;
        }
      bool changed = emacs_surface_diff (layout, a, b, UINT64_MAX, &changes);
      CHECK (changed == emacs_surface_diff_tiles (layout, a, b, selected,
                                                  &clips, &limited));
      CHECK (!memcmp (&changes, &limited, sizeof changes));
      memcpy (b, a, size);
    }

  // A writer sits out several frames, including changes that cancel out.
  for (size_t i = 0; i < 17; ++i)
    {
      memcpy (b, a, size);
      size_t y = i ? (i * 137) % height : height - 1;
      size_t x = i ? (i * 251) % width : width - 1;
      b[y * stride + 4 * x + i % 4] ^= 0x5a;
      uint64_t bands = emacs_damage_bands (height, y, y + 1);
      CHECK (!emacs_surface_diff (layout, a, b, ~bands, &changes));
      CHECK (emacs_surface_diff (layout, a, b, bands, &changes));
      emacs_damage_merge (&stale, &changes);
      unsigned char *tmp = a;
      a = b;
      b = tmp;
    }
  size_t copied = emacs_surface_repair (layout, a, writer, &stale);
  CHECK (copied && copied <= width * height * 4);
  if (width >= 1024 && height >= 512)
    CHECK (copied < width * height * 4 / 10);
  for (size_t y = 0; y < height; ++y)
    {
      CHECK (!memcmp (a + y * stride, writer + y * stride, width * 4));
      CHECK (writer[y * stride + width * 4] == 0xab);
    }

  memset (b, 0xff, size);
  CHECK (emacs_surface_diff (layout, a, b, UINT64_MAX, &changes));
  CHECK (emacs_surface_repair (layout, b, writer, &changes) == width * height * 4);
  CHECK (!emacs_surface_diff (layout, b, writer, UINT64_MAX, &changes));
  free (a);
  free (b);
  free (writer);
  return 0;
}

static int
scroll_writer (unsigned width)
{
  enum { height = 85 };
  size_t stride = width * 4 + 7, bytes = height * stride;
  struct emacs_surface_layout layout = {width, height, stride};
  unsigned char *old = malloc (bytes), *now = malloc (bytes);
  unsigned char *ref = malloc (bytes), *work = malloc (bytes);
  unsigned char *original = malloc (bytes);
  CHECK (old && now && ref && work && original);
  for (unsigned trial = 0; trial < 100; ++trial)
    {
      unsigned step = 1 + trial % 19;
      unsigned x = trial % 5, count = width - x - trial % 7;
      unsigned from = trial & 1 ? step : 0, to = step - from;
      struct emacs_scroll_blit last = {x, from, to, count, height - step};
      for (unsigned y = 0; y < height; ++y)
        {
          memset (old + y * stride, trial % 3 ? y % step : y, stride);
          old[y * stride + 4 * ((trial * 79 + y * 5) % width)] = y;
        }
      memcpy (now, old, bytes);
      for (unsigned i = 0; i < last.height; ++i)
        memcpy (now + (to + i) * stride + 4 * x,
                old + (from + i) * stride + 4 * x, 4 * count);
      // Change a prior destination and then paint in the new writer.
      now[(to + trial % last.height) * stride + 4 * x] ^= 127;
      struct emacs_damage changes;
      emacs_surface_diff (layout, old, now, UINT64_MAX, &changes);
      struct emacs_scroll_blit match = emacs_match_scroll (layout, old, now, last);
      memcpy (original, old, bytes);
      // Keep an independent reference image from before the cursor.
      memcpy (old, now, bytes);
      unsigned cursor = trial * 31 % height;
      now[cursor * stride + 4 * (x + count - 1)] ^= 255;
      uint64_t writes = emacs_damage_bands (height, cursor, cursor + 1);
      for (unsigned reverse = 0; reverse < 2; ++reverse)
        {
          struct emacs_scroll_blit move = last;
          if (reverse)
            move.from = to, move.to = from;
          memcpy (work, now, bytes);
          memcpy (ref, now, bytes);
          for (unsigned i = 0; i < move.height; ++i)
            memcpy (ref + (move.to + i) * stride + 4 * x,
                    now + (move.from + i) * stride + 4 * x, 4 * count);
          struct emacs_damage dirty = {0};
          emacs_damage_clip (&dirty, width, writes, x + count - 1, x + count);
          struct emacs_damage pending = {0};
          emacs_damage_clip (&pending, width, ~writes, 0, width);
          for (unsigned y = 0; y < height; ++y)
            if (!(writes & emacs_damage_bands (height, y, y + 1)))
              memset (work + y * stride, 213, width * 4);
          CHECK (emacs_scroll_from_front (layout, work, old, &pending, writes,
                                          move, &dirty) != SIZE_MAX);
          CHECK (!memcmp (work, ref, bytes));
          memcpy (work, old, bytes);
          emacs_surface_repair (layout, ref, work, &dirty);
          CHECK (!memcmp (work, ref, bytes));
          memcpy (work, now, bytes);
          struct emacs_scroll_trace trace = {.move = move};
          CHECK (emacs_scroll_copy (layout, work, move, writes, &trace)
                 == 4 * count * move.height);
          CHECK (!memcmp (work, ref, bytes));
          CHECK (trace.move.height == move.height && trace.before == writes);
          struct emacs_damage clips = trace.copied, exact, limited;
          emacs_damage_clip (&clips, width, writes, x + count - 1, x + count);
          // A cursor after the copy can shorten the verified GPU move.
          work[move.to * stride + 4 * x] ^= 113;
          uint64_t touched = emacs_damage_bands (height, move.to, move.to + 1);
          struct emacs_scroll_plan direct = {1, {move}};
          struct emacs_scroll_plan check = direct;
          CHECK (emacs_surface_finish (layout, old, work, UINT64_MAX, NULL,
                                       NULL, 0, &exact, &check));
          CHECK (emacs_surface_finish (layout, old, work, UINT64_MAX, &clips,
                                       &trace, touched, &limited, &direct));
          CHECK (!memcmp (&exact, &limited, sizeof exact));
          CHECK (direct.count == check.count && direct.count == 1);
          CHECK (!memcmp (&direct.moves[0], &check.moves[0], sizeof move));
          memcpy (work, now, bytes);
          CHECK (emacs_scroll_surface (layout, work, move, match, &changes,
                                       UINT64_MAX, &trace) == SIZE_MAX);
          CHECK (!trace.move.height);
          CHECK (!memcmp (work, now, bytes));
          CHECK (emacs_scroll_surface (layout, work, move, match, &changes, writes, &trace)
                 <= 4 * count * move.height);
          CHECK (trace.move.height == move.height);
          CHECK (!memcmp (ref, work, bytes));

          // Reacquire exactly the surface used for the verified move.
          // One band has new ink, another clip has been repaired early.
          struct emacs_damage due = changes, ready = {0}, subset;
          uint64_t todo = UINT64_MAX;
          memcpy (work, original, bytes);
          emacs_damage_clip (&ready, width, UINT64_MAX, x, x + 1);
          emacs_damage_take (&due, &todo, UINT64_MAX, &ready, &subset);
          emacs_surface_repair (layout, old, work, &subset);
          emacs_damage_take (&due, &todo, writes, NULL, &subset);
          emacs_surface_repair (layout, old, work, &subset);
          work[cursor * stride + 4 * (x + count - 1)] ^= 255;
          size_t restored;
          CHECK (emacs_repair_and_scroll (layout, work, move, match, &changes,
                                          writes, &trace, old, &due, &restored, true)
                 <= 4 * count * move.height);
          CHECK (!memcmp (work, ref, bytes));
          CHECK (reverse || !trace.retained_tiles);
          struct emacs_damage scanned, all;
          struct emacs_scroll_plan proof = {1, {move}}, check_all = proof;
          struct emacs_damage touched_tiles = trace.copied;
          emacs_damage_clip (&touched_tiles, width, writes, x + count - 1, x + count);
          CHECK (emacs_surface_finish (layout, old, work, UINT64_MAX, &touched_tiles,
                                       &trace, 0, &scanned, &proof)
                 == emacs_surface_finish (layout, old, work, UINT64_MAX, NULL,
                                          NULL, 0, &all, &check_all));
          CHECK (!memcmp (&all, &scanned, sizeof all));
          CHECK (proof.count == check_all.count);
          CHECK (!memcmp (proof.moves, check_all.moves, proof.count * sizeof move));

          // Simulate an older writer with unrelated stale bands.  The
          // cursor band was repaired before the cursor was drawn.
          struct emacs_damage stale;
          memcpy (work, now, bytes);
          for (unsigned y = 0; y < height; ++y)
            if (!(writes & emacs_damage_bands (height, y, y + 1)))
              {
                if (trial & 2)
                  memset (work + y * stride, 0xa7, width * 4);
                else
                  work[y * stride + (trial * 83 + y * 5) % (width * 4)] ^= 97;
              }
          emacs_surface_diff (layout, now, work, UINT64_MAX, &stale);
          size_t repaired = SIZE_MAX;
          CHECK (emacs_repair_and_scroll (layout, work, move, match, &changes,
                                          writes, &trace, old, &stale, &repaired, false)
                 <= 4 * count * move.height);
          CHECK (repaired < 4 * width * height);
          CHECK (!memcmp (work, ref, bytes));
          // A pending repair overlapping drawing must fail atomically.
          struct emacs_damage invalid;
          memset (&invalid, 0xff, sizeof invalid);
          size_t unchanged = SIZE_MAX;
          CHECK (emacs_repair_and_scroll (layout, work, move, match, &changes,
                                          writes, NULL, old, &invalid, &unchanged, false)
                 == SIZE_MAX);
          CHECK (unchanged == SIZE_MAX && !memcmp (work, ref, bytes));

          // Include an unrelated proposal.  It cannot inherit the
          // tracked translation even when both moves span the same rows.
          struct emacs_scroll_blit other = move;
          other.width--;
          unsigned paint = (trial * 17 + 5) % height;
          work[paint * stride + 4 * x] ^= 129;
          uint64_t after = emacs_damage_bands (height, paint, paint + 1);
          uint64_t bands = writes | after
            | emacs_damage_bands (height, move.to, move.to + move.height);
          struct emacs_damage full, tracked;
          struct emacs_scroll_plan plan = {2, {other, move}};
          CHECK (emacs_surface_diff (layout, old, work, UINT64_MAX, &full));
          CHECK (emacs_surface_finish (layout, old, work, bands, NULL, &trace, after,
                                       &tracked, &plan));
          CHECK (!memcmp (&tracked, &full, sizeof full));
          struct emacs_scroll_blit a = emacs_match_scroll (layout, old, work, other);
          struct emacs_scroll_blit b = emacs_match_scroll (layout, old, work, move);
          CHECK (plan.count == 2);
          CHECK (!memcmp (&a, &plan.moves[0], sizeof a));
          CHECK (!memcmp (&b, &plan.moves[1], sizeof b));
        }
    }
  free (original);
  free (old);
  free (now);
  free (ref);
  free (work);
  return 0;
}

static int
dense_repair_scroll (void)
{
  enum { width = 1024, height = 512, step = 8, stride = width * 4 + 13 };
  struct emacs_surface_layout layout = {width, height, stride};
  struct emacs_damage stale;
  memset (&stale, 0xff, sizeof stale);
  unsigned char *latest = malloc (height * stride), *writer = malloc (height * stride);
  CHECK (latest && writer);
  for (unsigned y = 0; y < height; ++y)
    memset (latest + y * stride, y, stride);
  for (unsigned down = 0; down <= 1; ++down)
    {
      unsigned from = down ? 0 : step, to = step - from;
      struct emacs_scroll_blit move = {0, from, to, width, height - step};
      struct emacs_scroll_trace trace;
      memset (writer, 0x5c, height * stride);
      size_t repaired = 0;
      size_t copied = emacs_repair_and_scroll (layout, writer, move, move, &stale,
                                                0, &trace, latest, &stale, &repaired, false);
      CHECK (copied == (height - step) * width * 4);
      CHECK (repaired == step * width * 4);
      for (unsigned y = 0; y < height; ++y)
        {
          unsigned src = y >= to && y < to + move.height ? y - to + from : y;
          CHECK (!memcmp (writer + y * stride, latest + src * stride, width * 4));
          for (unsigned x = width * 4; x < stride; ++x)
            CHECK (writer[y * stride + x] == 0x5c);
        }
      // Every destination tile already equals its translated source.
      struct emacs_scroll_blit prior = {0, to, from, width, height - step};
      copied = emacs_repair_and_scroll (layout, writer, move, prior, &stale,
                                        0, &trace, latest, &stale, &repaired, true);
      CHECK (!copied && repaired == step * width * 4);
      CHECK (trace.retained_tiles == 63 * 64);
    }
  free (latest);
  free (writer);
  return 0;
}

static int
scroll_edge_tiles (void)
{
  enum { width = 1024, height = 512, stride = 4 * width, step = 8 };
  const struct emacs_surface_layout layout = {width, height, stride};
  const struct emacs_scroll_blit move = {0, 0, step, width, height - step};
  const struct emacs_scroll_blit proof = {0, 8, step + 8, width, height - step - 12};
  struct emacs_scroll_trace trace;
  struct emacs_damage changes = {0};
  unsigned char *front = calloc (height, stride), *writer = calloc (height, stride);
  CHECK (front && writer);

  // Missing rows on both sides and an intervening cursor band need
  // no stores when every pixel still agrees.
  uint64_t writes = UINT64_C (1) << 3;
  CHECK (!emacs_scroll_surface (layout, writer, move, proof, &changes, writes, &trace));
  CHECK (!memcmp (&trace.copied, &changes, sizeof changes));

  // The incoming first pixel already exists in an unrepaired tile.
  // It must participate in final damage even though no store is needed.
  front[0] = writer[0] = writer[step * stride] = 42;
  changes.rows[0] = 1;
  struct emacs_damage stale = {0};
  stale.rows[1] = 1;
  size_t repaired = SIZE_MAX;
  // A cursor in the last column moves down one band and disappears
  // from its old location.  Only two 16-pixel spans should be written.
  writer[25 * stride - 1] = 87;
  size_t moved = emacs_repair_and_scroll (layout, writer, move, proof, &changes,
                                          writes, &trace, front, &stale, &repaired, false);
  CHECK (moved == 2 * 16 * 4 && !repaired);
  CHECK (writer[step * stride] == 42 && !writer[25 * stride - 1]);
  CHECK (writer[33 * stride - 1] == 87);
  CHECK (trace.copied.rows[1] == 1);
  struct emacs_scroll_plan plan = {1, {move}};
  struct emacs_damage limited, full;
  CHECK (emacs_surface_finish (layout, front, writer, UINT64_MAX, &trace.copied,
                               &trace, 0, &limited, &plan));
  CHECK (emacs_surface_diff (layout, front, writer, UINT64_MAX, &full));
  CHECK (!memcmp (&limited, &full, sizeof full));
  CHECK (plan.count == 1 && plan.moves[0].from == 25);
  free (writer);
  free (front);
  return 0;
}

static int
unchanged_scroll (void)
{
  struct emacs_surface_layout layout = {1024, 512, 4096};
  struct emacs_scroll_blit move = {0, 0, 8, 1024, 504};
  struct emacs_scroll_plan plan = {1, {move}};
  struct emacs_scroll_trace trace;
  struct emacs_damage changes = {0}, result;
  unsigned char *old = calloc (layout.height, layout.stride);
  unsigned char *now = calloc (layout.height, layout.stride);
  CHECK (old && now);
  struct emacs_scroll_blit bad = move;
  bad.x = 1;
  trace.move = move;
  struct emacs_damage pending, dirty = {0};
  memset (&pending, 255, sizeof pending);
  CHECK (emacs_scroll_from_front (layout, now, old, &pending, 0, bad, &dirty) == SIZE_MAX);
  CHECK (emacs_scroll_from_front (layout, now, now, &pending, 0, move, &dirty) == SIZE_MAX);
  CHECK (!memcmp (&dirty, &changes, sizeof dirty));
  // An aligned translation plus its exposed strip writes every pixel once.
  CHECK (emacs_scroll_from_front (layout, now, old, &pending, 0, move, &dirty)
         == layout.height * layout.stride);
  CHECK (emacs_scroll_copy (layout, now, bad, 0, &trace) == SIZE_MAX);
  CHECK (!trace.move.height && !memcmp (now, old, layout.stride * layout.height));
  bad = move;
  bad.to = UINT32_MAX;
  CHECK (emacs_scroll_copy (layout, now, bad, 0, NULL) == SIZE_MAX);
  CHECK (emacs_scroll_copy (layout, NULL, move, 0, NULL) == SIZE_MAX);
  CHECK (emacs_scroll_surface (layout, now, move, move, &changes, 0, &trace) == 0);
  CHECK (!emacs_surface_finish (layout, old, now, UINT64_MAX, NULL, &trace, 0, &result, &plan));
  CHECK (!plan.count && !memcmp (&changes, &result, sizeof result));
  // Raw access after the move invalidates all destination proofs.
  now[layout.stride * 512 - 1] = 1;
  plan = (struct emacs_scroll_plan){1, {move}};
  CHECK (emacs_surface_finish (layout, old, now, UINT64_MAX, NULL, &trace, UINT64_MAX,
                               &result, &plan));
  CHECK (result.rows[63] == (UINT64_C (1) << 63));
  CHECK (plan.count == 1 && plan.moves[0].height == 503);
  free (old);
  free (now);
  return 0;
}

static int
dense_repeated_repair (void)
{
  enum { width = 1024, height = 512, step = 8, stride = width * 4 + 13 };
  struct emacs_surface_layout layout = {width, height, stride};
  unsigned char *latest = malloc (height * stride), *writer = malloc (height * stride);
  CHECK (latest && writer);
  for (unsigned y = 0; y < height; ++y)
    memset (latest + y * stride, y, stride);
  struct emacs_damage stale;
  memset (&stale, 0xff, sizeof stale);
  for (unsigned inset = 0; inset <= 1; ++inset)
    for (unsigned down = 0; down <= 1; ++down)
      {
        unsigned from = down ? 0 : step, to = step - from;
        struct emacs_scroll_blit move = {inset, from, to, width - 2 * inset, height - step};
        struct emacs_scroll_steps cache = {.move = move, .valid = 62};
        memset (cache.dirty, 0xff, sizeof cache.dirty);
        struct emacs_scroll_trace trace = {0};
        memset (writer, 0x5c, height * stride);
        size_t repaired = SIZE_MAX;
        struct emacs_scroll_steps invalid = cache;
        trace.move = move;
        CHECK (emacs_repair_and_repeat (layout, writer, move, 1, &invalid, 1, &trace,
                                        latest, &stale, &repaired) == SIZE_MAX);
        CHECK (repaired == SIZE_MAX && !invalid.valid && !trace.move.height);
        for (size_t i = 0; i < height * stride; ++i)
          CHECK (writer[i] == 0x5c);
        size_t copied = emacs_repair_and_repeat (layout, writer, move, 0, &cache, 0,
                                                 &trace, latest, &stale, &repaired);
        CHECK (copied == move.height * move.width * 4);
        // The incoming pair needs comparison.  An inset also protects
        // the outside column on each side of the 62 cached strips.
        CHECK (repaired == 2 * step * width * 4 + inset * 62 * step * 2 * 64);
        for (unsigned y = 0; y < height; ++y)
          {
            unsigned src = y >= to && y < to + move.height ? y - to + from : y;
            for (unsigned x = 0; x < stride; ++x)
              {
                unsigned row = x < inset * 4 || x >= (width - inset) * 4 ? y : src;
                CHECK (writer[y * stride + x] == (x < width * 4 ? row % 256 : 0x5c));
              }
          }
      }
  free (writer);
  free (latest);
  return 0;
}

static int
repeated_scroll (unsigned width, unsigned height, unsigned trials)
{
  const size_t stride = 4 * width + 5;
  struct emacs_surface_layout layout = {width, height, stride};
  struct emacs_scroll_steps cache = {0};
  size_t bytes = height * stride;
  unsigned char *work = calloc (1, bytes), *ref = calloc (1, bytes);
  unsigned char *prior = malloc (bytes);
  CHECK (work && ref && prior);
  struct emacs_scroll_trace trace = {0};
  struct emacs_scroll_plan plan = {0};
  struct emacs_damage clips = {0};
  uint64_t frame = 0;
  for (unsigned i = 0; i < trials; ++i)
    {
      // Vary the batch length relative to changes of direction and
      // geometry.  Preserve the step cache across writer boundaries.
      if (i % 5 == 0)
        {
          trace.move.height = 0;
          plan.count = 0;
          frame = 0;
          memset (&clips, 0, sizeof clips);
          memcpy (prior, work, bytes);
        }
      unsigned step = (height + 127) / 128 + (i / 16 * 17) % 36;
      unsigned x = i / 32 * 43 % 139;
      unsigned n = height - step - 2;
      struct emacs_scroll_blit move = {x, 1, 1 + step, width - 2 * x, n};
      if ((i / 8) % 2)
        move.from = 1 + step, move.to = 1;
      uint64_t writes = 0;
      for (unsigned j = 0; j < 4; ++j)
        {
          unsigned y = (i * 59 + j * 61) % height;
          size_t pos = y * stride + (i * 101 + j * 31) % (width * 4);
          work[pos] = ref[pos] ^= 255;
          uint64_t band = emacs_damage_bands (height, y, y + 1);
          writes |= band;
          size_t col = pos % stride / 4;
          emacs_damage_clip (&clips, width, band, col, col + 1);
        }
      if (!(i % 23))
        writes = UINT64_MAX;
      for (unsigned j = 0; j < n; ++j)
        {
          unsigned row = move.to > move.from ? n - 1 - j : j;
          memcpy (ref + (move.to + row) * stride + x * 4,
                  ref + (move.from + row) * stride + x * 4, move.width * 4);
        }
      frame |= writes;
      emacs_record_scroll (&plan, move);
      size_t written;
      if (i % 5 == 0)
        {
          // The cached writer has arbitrary stale pixels outside bands
          // already repaired for this frame's cursor and text writes.
          struct emacs_damage stale = {0};
          for (unsigned y = 0; y < height; ++y)
            if (!(frame & emacs_damage_bands (height, y, y + 1)))
              {
                unsigned char *line = work + y * stride;
                if (i % 3)
                  memset (line, 0xcd, width * 4);
                else
                  line[(i * 71 + y * 13) % (width * 4)] ^= 123;
              }
          emacs_surface_diff (layout, prior, work, ~frame, &stale);
          size_t repaired = SIZE_MAX;
          written = emacs_repair_and_repeat (layout, work, move, writes, &cache,
                                             frame, &trace, prior, &stale, &repaired);
          CHECK (repaired <= height * width * 4);
        }
      else
        written = emacs_scroll_repeated (layout, work, move, writes, &cache,
                                         frame, &trace);
      CHECK (trace.move.height);
      frame |= emacs_damage_bands (height, move.to, move.to + n);
      struct emacs_scroll_plan result = plan;
      struct emacs_damage full, tracked;
      bool changed = emacs_surface_diff (layout, prior, ref, UINT64_MAX, &full);
      emacs_damage_merge (&clips, &trace.copied);
      CHECK (changed == emacs_surface_finish (layout, prior, work, frame, &clips,
                                              &trace, 0, &tracked, &result));
      CHECK (!memcmp (&tracked, &full, sizeof full));
      unsigned matches = 0;
      for (unsigned j = 0; changed && j < plan.count; ++j)
        {
          struct emacs_scroll_blit match = emacs_match_scroll (layout, prior, ref,
                                                                plan.moves[j]);
          if (match.height)
            {
              CHECK (matches < result.count);
              CHECK (!memcmp (&match, &result.moves[matches++], sizeof match));
            }
        }
      CHECK (result.count == matches);
      CHECK (written < n * move.width * 4 && cache.valid == n / step - 1);
      CHECK (!memcmp (work, ref, bytes));
    }
  struct emacs_scroll_blit tiny = {0, 0, 1, width, height - 1};
  CHECK (emacs_scroll_repeated (layout, work, tiny, 0, &cache, frame, &trace) == SIZE_MAX);
  CHECK (!trace.move.height);
  free (prior);
  CHECK (!cache.valid && !memcmp (work, ref, bytes));
  free (work);
  free (ref);
  return 0;
}

static int
split_scroll (void)
{
  struct emacs_scroll_plan plan = {0};
  struct emacs_scroll_blit left = {0, 2, 0, 40, 18};
  struct emacs_scroll_blit right = {40, 0, 2, 40, 18};
  struct emacs_scroll_blit lower = {0, 22, 20, 40, 18};
  emacs_record_scroll (&plan, left);
  emacs_record_scroll (&plan, right);
  emacs_record_scroll (&plan, lower);
  emacs_record_scroll (&plan, left);
  CHECK (plan.count == 3);
  CHECK (plan.moves[0].from == 4 && plan.moves[0].to == 0
         && plan.moves[0].height == 16);
  CHECK (plan.moves[1].x == 40 && plan.moves[1].to == 2);
  CHECK (plan.moves[2].to == 20);
  emacs_record_scroll (&plan, (struct emacs_scroll_blit){40, 2, 0, 40, 18});
  CHECK (plan.count == 2 && plan.moves[1].to == 20);
  emacs_record_scroll (&plan, (struct emacs_scroll_blit){0});
  CHECK (plan.count == 2);

  plan.count = 0;
  for (unsigned x = 0; x < EMACS_MAX_SCROLLS; ++x)
    emacs_record_scroll (&plan, (struct emacs_scroll_blit){x, 1, 0, 1, x + 2});
  emacs_record_scroll (&plan, (struct emacs_scroll_blit){99, 0, 1, 1, 1});
  CHECK (plan.count == EMACS_MAX_SCROLLS && plan.moves[0].x == 0);
  emacs_record_scroll (&plan, (struct emacs_scroll_blit){99, 0, 1, 8, 20});
  CHECK (plan.count == EMACS_MAX_SCROLLS && plan.moves[0].x == 99);
  return 0;
}

static int
scroll (void)
{
  const struct emacs_surface_layout layout = {7, 16, 31};
  unsigned char a[16][31], b[16][31];
  for (unsigned y = 0; y < 16; ++y)
    memset (a[y], y, 31);
  for (unsigned from = 0; from < 8; ++from)
    for (unsigned to = 0; to < 8; ++to)
      for (unsigned mask = 0; mask < 256; ++mask)
        {
          struct emacs_scroll_blit move = {1, from, to, 5, 8};
          memset (b, 255, sizeof b);
          unsigned best = 0, count = 0;
          for (unsigned i = 0; i < 8; ++i)
            {
              memcpy (&b[to+i][4], &a[from+i][4], 20);
              if (mask & (1u << i))
                b[to+i][23] ^= 1, count = 0;
              else if (++count > best)
                best = count;
            }
          struct emacs_scroll_blit r = emacs_match_scroll (layout, a, b, move);
          CHECK (r.height == (from == to ? 0 : best));
          if (r.height)
            {
              CHECK (r.x == 1 && r.width == 5 && r.from >= from && r.to >= to);
              CHECK (r.from - from == r.to - to && r.from + r.height <= from + 8);
              for (unsigned i = 0; i < r.height; ++i)
                CHECK (!memcmp (&a[r.from+i][4], &b[r.to+i][4], 20));
            }
        }
  // Two moves can reach the same display callback.  Compare the
  // planned source with an independently scrolled reference image.
  for (unsigned i = 0; i <= 4; ++i)
    for (unsigned j = 0; j <= 4; ++j)
      for (unsigned k = 0; k <= 4; ++k)
        for (unsigned n = 0; n <= 4; ++n)
          {
            struct emacs_scroll_blit first = {0, i, j, 7, 12};
            struct emacs_scroll_blit second = {0, k, n, 7, 12};
            struct emacs_scroll_blit pair = emacs_compose_scroll (first, second);
            memcpy (b, a, sizeof a);
            memmove (b[j], b[i], 12 * sizeof *b);
            memmove (b[n], b[k], 12 * sizeof *b);
            unsigned overlap = 12 - (j > k ? j - k : k - j);
            CHECK (pair.height == (i + k == j + n ? 0 : overlap));
            CHECK (emacs_match_scroll (layout, a, b, pair).height == pair.height);
          }
  struct emacs_scroll_blit bad = {2, 0, 1, 6, 1};
  CHECK (!emacs_match_scroll (layout, a, b, bad).height);
  bad.width = 5;
  bad.to = UINT32_MAX;
  CHECK (!emacs_match_scroll (layout, a, b, bad).height);
  bad.to = 1;
  bad.height = UINT32_MAX;
  CHECK (!emacs_match_scroll (layout, a, b, bad).height);
  return 0;
}

// Split the clean span in two, then change both leading tiles and
// interiors on later rows.  Column 63 is partial and padding differs.
static int
strip_edges (void)
{
  enum { width = 1011, stride = 4 * width + 64 };
  struct emacs_surface_layout layout = {width, 8, stride};
  unsigned char a[8][stride] = {0}, b[8][stride] = {0};
  const unsigned columns[] = {27, 0, 28, 63, 10, 45, 26, 62};
  struct emacs_damage actual;
  uint64_t expected = 0;
  for (unsigned i = 0; i < 8; ++i)
    {
      b[i][stride - 1] = 1;
      b[i][columns[i] * 64] = 1;
      expected |= UINT64_C (1) << columns[i];
      CHECK (emacs_surface_diff (layout, a, b, 1, &actual));
      CHECK (actual.rows[0] == expected);
    }
  return 0;
}

static int
background_runs (void)
{
  enum { w = 1021, h = 513, stride = 4 * w + 7 };
  struct emacs_background_cache cache = {0};
  struct emacs_damage changes = {0};
  struct emacs_regions regions = {.width = w, .height = h};
  uint32_t colors[EMACS_BACKGROUND_RUNS];
  unsigned char *image = malloc (h * stride);
  CHECK (image);
  memset (image, 0xff, h * stride);
  for (unsigned y = 0; y < h; ++y)
    image[y * stride + 4 * w] = y;

  // Unaligned rows and the partial last column can form one fill.
  struct emacs_background_stats stats = emacs_background_plan (
    &cache, 1, NULL, image, stride, SIZE_MAX, &regions, colors);
  CHECK (stats.scanned == w * h && stats.pixels == w * h);
  CHECK (stats.count == 1 && regions.count == 1 && colors[0] == UINT32_MAX);
  regions.count = 0;
  stats = emacs_background_plan (&cache, 2, &changes, image, stride, 0, &regions, colors);
  CHECK (!stats.scanned && stats.count == 1 && stats.pixels == w * h);

  // A blit-only offer invalidates its damage even without a pixel read.
  regions.count = 0;
  image[0] = 0;
  changes.rows[0] = 1;
  stats = emacs_background_plan (&cache, 3, &changes, NULL, stride, 0, &regions, colors);
  CHECK (!stats.scanned && !stats.count && !regions.count);
  changes.rows[0] = 0;
  stats = emacs_background_plan (&cache, 4, &changes, image, stride, 0, &regions, colors);
  CHECK (stats.pixels == w * h - 16 * 9 && !stats.scanned);
  regions.count = 0;
  stats = emacs_background_plan (&cache, 6, &changes, image, stride, 0, &regions, colors);
  CHECK (!stats.pixels && !regions.count);
  stats = emacs_background_plan (&cache, 7, &changes, image, stride, 143, &regions, colors);
  CHECK (stats.scanned <= 143 && !stats.count);
  stats = emacs_background_plan (&cache, 8, &changes, image, stride, SIZE_MAX, &regions, colors);
  CHECK (stats.pixels == w * h - 16 * 9);
  regions.count = 0;
  stats = emacs_background_plan (&cache, 9, NULL, image, stride, 0, &regions, colors);
  CHECK (!stats.pixels);

  // Random damage, overdraw and missed offers.  Every claimed pixel
  // must agree with the current image, even after a negative cache hit.
  uint32_t seed = 71;
  for (unsigned i = 0, serial = 10; i < 160; ++i)
    {
      serial += i % 13 == 0 ? 2 : 1;
      memset (&changes, 0, sizeof changes);
      for (unsigned j = 0; j < 7; ++j)
        {
          seed = seed * 1664525u + 1013904223u;
          size_t x = seed % w, y = (seed >> 12) % h;
          image[y * stride + x * 4 + j % 4] ^= 0x80;
          emacs_damage_clip (&changes, w, emacs_damage_bands (h, y, y + 1), x, x + 1);
        }
      regions.count = 0;
      struct emacs_pixel_rect occupied = {seed % (w - 32), (seed >> 8) % (h - 15), 32, 15};
      CHECK (emacs_regions_add (&regions, occupied));
      size_t budget = i % 5 ? 65536 : 0;
      stats = emacs_background_plan (&cache, serial, &changes, image, stride,
                                     budget, &regions, colors);
      CHECK (stats.count <= EMACS_BACKGROUND_RUNS && stats.count + 1 == regions.count);
      CHECK (stats.scanned <= budget);
      size_t covered = 0;
      for (size_t j = 0; j < stats.count; ++j)
        {
          struct emacs_pixel_rect r = regions.drawn[1 + j];
          CHECK (colors[j] >> 24 == 255);
          CHECK (r.x >= occupied.x + occupied.width || r.x + r.width <= occupied.x
                 || r.y >= occupied.y + occupied.height || r.y + r.height <= occupied.y);
          for (size_t y = r.y; y < r.y + r.height; ++y)
            for (size_t x = r.x; x < r.x + r.width; ++x)
              CHECK (!memcmp (image + stride * y + 4 * x, &colors[j], 4));
          covered += r.width * r.height;
        }
      CHECK (covered == stats.pixels);
      struct emacs_pixel_rect copies[EMACS_MAX_COPIES];
      CHECK (emacs_regions_copies (&regions, copies) != SIZE_MAX);
    }
  // A new size cannot inherit coordinates from an older generation.
  regions = (struct emacs_regions){.width = 1, .height = 1};
  stats = emacs_background_plan (&cache, cache.serial + 1, &changes, image, 4, 0,
                                 &regions, colors);
  CHECK (!stats.count);
  memset (image, 0x7f, 4);
  stats = emacs_background_plan (&cache, cache.serial + 1, NULL, image, 4, 1, &regions, colors);
  CHECK (!stats.count && stats.scanned == 1);
  free (image);
  return 0;
}

int
main (void)
{
  CHECK (!background_runs ());
  struct emacs_damage clips = {0};
  emacs_damage_clip (&clips, 0, UINT64_MAX, 0, SIZE_MAX);
  emacs_damage_clip (&clips, 1024, 1, 32, 32);
  emacs_damage_clip (&clips, 1024, 3, 15, 17);
  emacs_damage_clip (&clips, 1024, 2, 1023, SIZE_MAX);
  CHECK (clips.rows[0] == 3 && clips.rows[1] == (UINT64_C (1) << 63) + 3);
  CHECK (!clips.rows[2]);
  emacs_damage_clip (&clips, 1024, 4, 0, 1024);
  CHECK (clips.rows[2] == UINT64_MAX);
  CHECK (!emacs_damage_bands (0, 0, 5));
  CHECK (!emacs_damage_bands (512, 512, 999));
  CHECK (emacs_damage_bands (512, 0, 512) == UINT64_MAX);
  CHECK (emacs_damage_bands (512, 7, 9) == 3);
  CHECK (emacs_damage_bands (512, 511, 900) == (UINT64_C (1) << 63));
  return strip_edges () || scroll_edge_tiles () || dense_repair_scroll () || dense_repeated_repair ()
    || unchanged_scroll ()
    || scroll_writer (17) || scroll_writer (1024) || scroll_writer (2047)
    || repeated_scroll (1024, 263, 320) || repeated_scroll (1194, 1016, 80)
    || split_scroll () || scroll () || exercise (1, 1) || exercise (17, 9)
    || exercise (1024, 512)
    || exercise (2047, 1081) || exercise (3840, 2160);
}
