/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_DAMAGE_H
#define EMACS_CORE_DAMAGE_H

#include "regions.h"
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* All surfaces of one generation have identical dimensions and stride.
   Dimensions are positive, with width * 4 <= stride and height * stride
   representable in size_t.  Pixel data is BGRA.  Padding at the ends of
   rows is never copied.  */
struct emacs_surface_layout
{
  size_t width, height, stride;
};

/* A vertical translation in backing pixels between distinct surfaces.
   Zero height means that no part of the proposed copy is reusable.  */
struct emacs_scroll_blit
{
  uint32_t x, from, to, width, height;
};

/* One bounded set per writer, all reading the same previous surface.  */
enum { EMACS_MAX_SCROLLS = 8 };
struct emacs_scroll_plan
{
  unsigned count;
  struct emacs_scroll_blit moves[EMACS_MAX_SCROLLS];
};

/* Bounded grid of at most 64 by 64 tiles in backing coordinates.  */
struct emacs_damage
{
  uint64_t rows[64];
};

/* Zero initialize for each repaired writer.  BEFORE covers bands
   drawn before or between tracked steps.  COPIED covers scroll stores
   and retained destinations that can differ from the latest surface.
   UNCERTAIN follows intervening drawing to its final destination.
   A zero-height move disables reuse.  */
struct emacs_scroll_trace
{
  struct emacs_scroll_blit move;
  uint64_t before, uncertain;
  struct emacs_damage copied;
  size_t retained_tiles;
};

/* Adjacent strips of one scroll step, ordered from the outgoing edge.
   Zero initialize for each surface generation.  No pixel ownership.  */
enum { EMACS_SCROLL_STRIPS = 128 };
struct emacs_scroll_steps
{
  struct emacs_scroll_blit move;
  unsigned valid;
  uint64_t dirty[EMACS_SCROLL_STRIPS];
};

/* Zero initialize per render queue.  A known zero color means mixed
   or translucent pixels.  Never retains surface or scene pointers.  */
struct emacs_background_cache
{
  uint64_t serial;
  uint32_t width, height;
  struct emacs_damage known;
  uint32_t bgra[64][64];
};
enum { EMACS_BACKGROUND_RUNS = 16 };
struct emacs_background_stats { size_t count, pixels, scanned; };

#ifdef __cplusplus
extern "C" {
#endif

/* Append disjoint opaque runs with matching COLORS.  CHANGES covers
   every tile modified since SERIAL - 1 or is NULL for unknown damage.
   BUDGET limits newly inspected pixels.  Keep serials nonzero.
   Pass NULL pixels to invalidate without drawing or scanning.  */
struct emacs_background_stats emacs_background_plan (
  struct emacs_background_cache *, uint64_t serial, const struct emacs_damage *changes,
  const void *pixels, size_t stride, size_t budget, struct emacs_regions *,
  uint32_t colors[EMACS_BACKGROUND_RUNS]);

/* Fold consecutive moves within one pending writer.  A result is a
   candidate only and must still be checked against final pixels.  */
struct emacs_scroll_blit emacs_compose_scroll (struct emacs_scroll_blit,
                                               struct emacs_scroll_blit);
void emacs_record_scroll (struct emacs_scroll_plan *, struct emacs_scroll_blit);

/* Copy a vertical translation within a fully repaired writer.  No
   history is required.  Record all destination stores and which source
   bands were touched before the move.  Return SIZE_MAX without writing
   for invalid geometry.  */
size_t emacs_scroll_copy (struct emacs_surface_layout, void *pixels,
                          struct emacs_scroll_blit move, uint64_t writes,
                          struct emacs_scroll_trace *trace);

/* Finish a pending repair and copy a vertical scroll in one pass.
   Bands in WRITES have already been repaired and may contain new ink.
   STALE describes the remaining repairs.  Return total bytes stored
   or SIZE_MAX without changing the writer or DIRTY on invalid input.  */
size_t emacs_scroll_from_front (struct emacs_surface_layout, void *writer,
                                const void *front, const struct emacs_damage *stale,
                                uint64_t writes, struct emacs_scroll_blit,
                                struct emacs_damage *dirty);

/* Scroll a repaired writer using a verified translation from the last
   frame and its change mask.  WRITES covers all bands already touched
   in this writer.  Return bytes copied, or SIZE_MAX without modification
   when the caller should use ordinary row moves.  Optional TRACE is
   invalidated on failure and belongs only to this writer.  */
size_t emacs_scroll_surface (struct emacs_surface_layout, void *pixels,
                             struct emacs_scroll_blit move,
                             struct emacs_scroll_blit verified,
                             const struct emacs_damage *changes, uint64_t writes,
                             struct emacs_scroll_trace *trace);

/* As above, with a partially repaired writer.  STALE contains only
   tiles in bands untouched by drawing.  LATEST is a distinct, immutable
   source for those bands.  On success the writer is complete and
   *REPAIRED counts the stores outside the scroll copy.  On failure
   neither image nor *REPAIRED changes.  Set ORIGINAL only if every
   remaining stale tile still contains the exact input of VERIFIED.  */
size_t emacs_repair_and_scroll (struct emacs_surface_layout, void *writer,
                                struct emacs_scroll_blit move,
                                struct emacs_scroll_blit verified,
                                const struct emacs_damage *changes, uint64_t writes,
                                struct emacs_scroll_trace *trace, const void *latest,
                                const struct emacs_damage *stale, size_t *repaired,
                                bool original);

/* WRITES covers drawing since the preceding step, across frame boundaries.
   Set valid to zero after any untracked scroll.  SIZE_MAX leaves pixels
   unchanged and requests a normal copy.  FRAME_WRITES covers all
   preceding stores since repair, including earlier scrolls.  */
size_t emacs_scroll_repeated (struct emacs_surface_layout, void *pixels,
                              struct emacs_scroll_blit move, uint64_t writes,
                              struct emacs_scroll_steps *, uint64_t frame_writes,
                              struct emacs_scroll_trace *trace);

/* First repeated step on a partially repaired writer.  STALE must
   exclude FRAME_WRITES.  LATEST is a separate, immutable surface.
   SIZE_MAX leaves pixels and *REPAIRED unchanged.  */
size_t emacs_repair_and_repeat (struct emacs_surface_layout, void *writer,
                                struct emacs_scroll_blit, uint64_t writes,
                                struct emacs_scroll_steps *, uint64_t frame_writes,
                                struct emacs_scroll_trace *, const void *latest,
                                const struct emacs_damage *stale, size_t *repaired);

/* Find the longest consecutive run of exact matches in a proposed
   scroll after all cursor, selection and text painting has finished.  */
struct emacs_scroll_blit emacs_match_scroll (struct emacs_surface_layout,
                                              const void *previous,
                                              const void *current,
                                              struct emacs_scroll_blit);

/* Restrict the scan to bands intersecting [top, bottom).  Combine
   clips with OR.  Untracked writers must pass UINT64_MAX.  */
uint64_t emacs_damage_bands (size_t height, size_t top, size_t bottom);

/* Accumulate the tiles intersecting [left, right) in each selected
   band.  Start a new writer with a zeroed mask.  */
void emacs_damage_clip (struct emacs_damage *clips, size_t width,
                        uint64_t bands, size_t left, size_t right);

/* Transfer pending tiles covered by CLIPS in BANDS to a fresh subset.
   Null CLIPS requests complete bands.  Clear exhausted bits in PENDING
   and return the bands containing actual copies.  */
uint64_t emacs_damage_take (struct emacs_damage *remaining, uint64_t *pending,
                            uint64_t bands, const struct emacs_damage *clips,
                            struct emacs_damage *subset);

/* Compare only the marked tiles in BANDS.  The caller must cover all
   possible stores since repair.  OUT must be distinct from CLIPS.  */
bool emacs_surface_diff_tiles (struct emacs_surface_layout layout,
                               const void *previous, const void *current,
                               uint64_t bands, const struct emacs_damage *clips,
                               struct emacs_damage *out);

/* Record differences between two complete surfaces.  Returns false
   for identical pixels within the selected bands.  Both images contain
   height * stride bytes.  */
bool emacs_surface_diff (struct emacs_surface_layout layout,
                         const void *previous, const void *current,
                         uint64_t bands, struct emacs_damage *out);
/* Compare final pixels and replace PLAN with verified moves.  Supply
   TRACE only for the last successful tracked scroll on this writer
   and AFTER for all drawing since then.  Null requests ordinary scans.
   BANDS covers all changes since repair, including scroll destinations.
   Optional CLIPS must include every drawing clip and stores from ALL
   scrolls in this writer, even if a later move replaced TRACE.  */
bool emacs_surface_finish (struct emacs_surface_layout, const void *previous,
                           const void *current, uint64_t bands,
                           const struct emacs_damage *clips,
                           const struct emacs_scroll_trace *trace, uint64_t after,
                           struct emacs_damage *out, struct emacs_scroll_plan *plan);
void emacs_damage_merge (struct emacs_damage *stale,
                         const struct emacs_damage *changes);
/* Copy stale tiles from the latest image into a distinct writer.
   A null mask requests a full copy.  Return the byte count.  */
size_t emacs_surface_repair (struct emacs_surface_layout layout,
                             const void *latest, void *writer,
                             const struct emacs_damage *stale);

#ifdef __cplusplus
}
#endif
#endif
