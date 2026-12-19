/* Main editor thread latency recorder.  SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_JANK_H
#define EMACS_CORE_JANK_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* No strings or references supplied by callers may enter the ring.  */
enum jank_kind
{
  JANK_KEY, JANK_INPUT_QUEUE, JANK_COMMAND, JANK_PRE, JANK_POST, JANK_REDISPLAY, JANK_LAYOUT,
  JANK_MARK, JANK_SWEEP, JANK_TIMER, JANK_FILTER, JANK_SENTINEL, JANK_WAIT,
  JANK_READ, JANK_WRITE, JANK_ENCODE, JANK_DECODE, JANK_MATERIALIZE,
  JANK_COCOA, JANK_SHAPE, JANK_GLYPH, JANK_SUBMIT, JANK_PRESENT, JANK_ALLOCATE,
  JANK_RENDER_QUEUE, JANK_DRAWABLE, JANK_RENDER_ENCODE, JANK_GPU, JANK_DISPLAY,
  JANK_COALESCED, JANK_OFFER, JANK_SKIPPED, JANK_METAL_FAILED, JANK_METAL_ABANDONED,
  JANK_REPLY, JANK_ERROR, JANK_TIMEOUT, JANK_CANCEL, JANK_DISCONNECT,
  JANK_DRAIN, JANK_UPDATE, JANK_FOCUS, JANK_SCROLL, JANK_DAMAGE, JANK_REUSE,
  JANK_FRAME_FLUSH, JANK_COCOA_PREPARE, JANK_COCOA_REPAIR,
  JANK_COCOA_REPAIR_SCROLL, JANK_METAL_HANDOFF,
  JANK_DRAW_OFFER, JANK_DRAW_DISPLAY, JANK_CALLBACK_DELAY,
  JANK_TS_SUBMIT, JANK_TS_SYNC, JANK_TS_DISPOSE,
  JANK_TS_WORKER, JANK_TS_USED, JANK_TS_LATE, JANK_TS_STALE, JANK_TS_FAILED,
  JANK_TS_ABANDONED,
  JANK_GC_PAUSE, JANK_MARK_STATIC, JANK_MARK_THREADS, JANK_MARK_UNDO, JANK_MARK_WEAK,
  JANK_SWEEP_CONSES, JANK_SWEEP_FLOATS, JANK_SWEEP_VECTORS,
  JANK_GC_SLICE, JANK_DISPATCH, JANK_LSP, JANK_EGLOT, JANK_MAGIT,
  JANK_RPC, JANK_BENCHMARK, JANK_COUNT
};
/* Identify the request that rebuilt a whole raw buffer view.  */
enum jank_view_reason
{
  JANK_VIEW_SWAP, JANK_VIEW_PARTIAL, JANK_VIEW_EXPLICIT, JANK_VIEW_INDEX,
  JANK_VIEW_SWITCH, JANK_VIEW_WRITE, JANK_VIEW_RESERVE,
  JANK_VIEW_COUNT
};
struct jank_event
{
  uint64_t id, parent, input, start, duration, exclusive, frame;
  enum jank_kind kind;
};

#ifdef EMACS_CORE
extern intmax_t jank_begin (enum jank_kind);
extern void jank_view_copy (enum jank_view_reason, uint64_t);
extern void jank_end (intmax_t);
extern void jank_scope (enum jank_kind);
#else
#ifndef __cplusplus
#define jank_scope(kind) ((void) 0)
#define jank_begin(kind) 0
#define jank_end(token) ((void) (token))
#endif
#endif
/* Detached elapsed time never participates in the synchronous stack.  */
struct jank_request { uint64_t origin, start; };
struct jank_request jank_request_start (void);
void jank_request_end (struct jank_request, enum jank_kind);
/* Publish a finished parse on the editor thread, using worker times.  */
void jank_parse_worker (struct jank_request, uint64_t start, uint64_t end);
/* Capture on main, carry by value through the renderer.  Only the
   clock is accessible to workers.  Publish back on main.  */
struct jank_frame
{
  uint64_t id, input, start, generation, draw_start;
  unsigned input_slot;
};
struct jank_frame jank_capture_frame (void);
struct jank_frame jank_frame_start (void);
uint64_t jank_clock (void);
void jank_publish (struct jank_frame, enum jank_kind, uint64_t, uint64_t);
/* One zero-initialized set per presenter, accessed on main only.
   Include pending work and delayed display feedback after GPU completion.
   Offer IDs survive asynchronous callbacks, never retain editor objects.  */
struct jank_frames
{
  struct jank_frame active[8];
  unsigned count;
};
void jank_track_frame (struct jank_frames *, struct jank_frame);
void jank_finish_frame (struct jank_frames *, uint64_t id, enum jank_kind,
                        uint64_t end, uint64_t display);
void jank_abandon_frames (struct jank_frames *);
uint64_t jank_open (enum jank_kind);
uint64_t jank_open_at (enum jank_kind, uint64_t);
void jank_close_at (uint64_t, uint64_t);
uint64_t jank_last_input (void);
void jank_input (void);
/* ORIGIN is in recorder nanoseconds.  Zero means no native timestamp.  */
void jank_input_from (uint64_t origin);
uint64_t jank_post (uint64_t, uint64_t);
void jank_unwind_command (intmax_t);
void jank_close (uint64_t);
void jank_clear (void);
/* Numeric totals since clear. Percentiles are upper bounds, capped
   at the observed peak. MAIN excludes detached frame measurements.  */
struct jank_session_row
{
  uint64_t count, main_ns, peak, peak_id, peak_input;
  uint64_t ge8, ge16, ge33, ge100, p50, p95, p99, ge8330us, ge16670us;
};
struct jank_session_row jank_session_get (enum jank_kind);
/* One sample per input with a timed display.  PEAK_ID identifies the
   first displayed frame.  The rows do not add events to the ring.  */
struct jank_input_stats
{
  uint64_t offered, pending, expired, coalesced, skipped, other;
  struct jank_session_row dispatch, native;
};
struct jank_input_stats jank_input_session (void);
uint64_t jank_depth_drops (void);
uint64_t jank_cursor (void);
int jank_size (void);
struct jank_event jank_get (int);
#ifdef __cplusplus
}
#endif
#endif
