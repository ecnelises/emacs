// SPDX-License-Identifier: GPL-3.0-or-later
#include "jank.h"
#include <algorithm>
#include <bit>
#include <chrono>
#include <iterator>

namespace {
using namespace std::chrono;
uint64_t now ()
{
  return duration_cast<nanoseconds> (steady_clock::now ().time_since_epoch ()).count ();
}

// Keep five significant bits of each duration. Values below 32 ns
// are exact. Each later power of two contributes 16 bins, so a bin
// spans less than 1/16 of its lower endpoint even for UINT64_MAX.
struct Distribution
{
  jank_session_row row;
  uint64_t bins[32 + 59 * 16];

  void record (const jank_event &e)
  {
    auto d = e.duration;
    unsigned shift = std::bit_width (d | 31) - 5;
    ++bins[shift * 16 + (d >> shift)];
    ++row.count;
    if (!e.frame)
      row.main_ns += e.exclusive;
    if (d > row.peak || row.count == 1)
      {
        row.peak = d;
        row.peak_id = e.id;
        row.peak_input = e.input;
      }
    if (d >= 8000000)
      {
        ++row.ge8;
        row.ge8330us += d >= 8330000;
        row.ge16670us += d >= 16670000;
        row.ge16 += d >= 16000000;
        row.ge33 += d >= 33000000;
        row.ge100 += d >= 100000000;
      }
  }

  jank_session_row summary () const
  {
    auto result = row;
    if (!row.count)
      return result;
    size_t bin = 0;
    uint64_t seen = 0;
    auto percentile = [&] (unsigned p) {
      auto rank = row.count / 100 * p + (row.count % 100 * p + 99) / 100;
      while (seen < rank)
        seen += bins[bin++];
      auto i = bin - 1;
      unsigned shift = i < 32 ? 0 : i / 16 - 1;
      uint64_t low = uint64_t (i - shift * 16) << shift;
      return std::min (row.peak, low | ((uint64_t {1} << shift) - 1));
    };
    result.p50 = percentile (50);
    result.p95 = percentile (95);
    result.p99 = percentile (99);
    return result;
  }
};

// Offers can complete in any order, including after another input.
// Keep the earliest display mutable until we retire its entire group.
struct Input
{
  uint64_t id, dispatch, origin, display, frame, pending;
  unsigned outcomes;
  enum { coalesced = 1, skipped = 2, other = 4 };
};

struct InputTotals
{
  Distribution dispatch, native;
  uint64_t pending, expired, coalesced, skipped, other;

  void add (const Input &key, bool retiring)
  {
    if (retiring && key.pending)
      ++expired; // A later callback could still change the first display.
    else if (key.frame)
      {
        auto record = [&] (Distribution &dist, uint64_t start) {
          dist.record ({key.frame, 0, key.id, start, key.display - start,
                        0, key.frame, JANK_DISPLAY});
        };
        record (dispatch, key.dispatch);
        if (key.origin)
          record (native, key.origin);
      }
    else if (key.pending)
      ++pending;
    else if (key.outcomes == Input::coalesced)
      ++coalesced;
    else if (key.outcomes == Input::skipped)
      ++skipped;
    else
      ++other;
  }
};

struct InputHistory
{
  InputTotals retired;
  Input recent[256];
  uint64_t offered, dispatch, origin;

  void offer (jank_frame &frame)
  {
    if (!frame.input)
      return;
    unsigned slot = (offered ? offered - 1 : 0) % std::size (recent);
    if (!offered || recent[slot].id != frame.input)
      {
        slot = offered % std::size (recent);
        if (offered >= std::size (recent))
          retired.add (recent[slot], true);
        ++offered;
        recent[slot] = {frame.input, dispatch, origin, 0, 0, 0, 0};
      }
    frame.input_slot = slot;
    ++recent[slot].pending;
  }

  void finish (jank_frame frame, jank_kind kind, uint64_t end)
  {
    if (!frame.input || frame.input_slot >= std::size (recent))
      return;
    Input &key = recent[frame.input_slot];
    if (key.id != frame.input || !key.pending)
      return;
    if (kind == JANK_DISPLAY)
      {
        if (end >= key.dispatch && (!key.frame || end < key.display))
          {
            key.display = end;
            key.frame = frame.id;
          }
      }
    else
      {
        --key.pending;
        key.outcomes |= kind == JANK_COALESCED ? Input::coalesced
          : kind == JANK_SKIPPED ? Input::skipped : Input::other;
      }
  }
};

// One writer and reader, both on the editor's main thread.  An open
// event is independent of ring wrap, including its direct child sum.
struct Recorder
{
  static constexpr int capacity = 4096, max_depth = 128;
  // Parent identity follows from stack order. Complete the record only
  // on close so an open scope needs no ring slot or output-only fields.
  struct Frame
  {
    uint64_t id, input, start, children;
    jank_kind kind;
  };
  Distribution session[JANK_COUNT];
  InputHistory inputs;
  uint64_t depth_drops;
  Frame stack[max_depth];
  jank_event ring[capacity];
  uint64_t serial, input, generation, completed, reset_time;
  int depth, size;
};
constinit Recorder editor {};

void append (jank_event e)
{
  auto &r = editor;
  if (static_cast<unsigned> (e.kind) < JANK_COUNT)
    r.session[e.kind].record (e);
  r.ring[r.completed++ % r.capacity] = e;
  if (r.size < r.capacity)
    ++r.size;
}
}

uint64_t
jank_open (jank_kind kind)
{
  return jank_open_at (kind, now ());
}

uint64_t jank_last_input () { return editor.input; }

// A reset in the body invalidates the surrounding command.
uint64_t
jank_post (uint64_t command, uint64_t start)
{
  auto &r = editor;
  return r.depth && r.stack[r.depth - 1].id == command
    ? jank_open_at (JANK_POST, start) : 0;
}

void
jank_input ()
{
  jank_input_from (0);
}

void
jank_input_from (uint64_t origin)
{
  auto &r = editor;
  auto dispatch = now ();
  r.input = ++r.serial;
  r.inputs.dispatch = dispatch;
  r.inputs.origin = origin >= r.reset_time && origin <= dispatch ? origin : 0;
  append ({r.input, r.depth ? r.stack[r.depth - 1].id : 0,
           r.input, dispatch, 0, 0, 0, JANK_KEY});
  // Native queueing overlaps earlier commands and never changes self time.
  if (r.inputs.origin)
    append ({++r.serial, 0, r.input, origin, dispatch - origin, 0, 0,
             JANK_INPUT_QUEUE});
}

uint64_t
jank_open_at (jank_kind kind, uint64_t start)
{
  auto &r = editor;
  if (r.depth == r.max_depth)
    {
      ++r.depth_drops;
      return 0;
    }
  auto id = ++r.serial;
  r.stack[r.depth++] = {id, r.input, start, 0, kind};
  return id;
}

void
jank_close (uint64_t id)
{
  jank_close_at (id, now ());
}

void
jank_close_at (uint64_t id, uint64_t end)
{
  auto &r = editor;
  if (!r.depth || r.stack[r.depth - 1].id != id)
    return; // Overflow or an unwind from before reset.
  auto &frame = r.stack[--r.depth];
  auto duration = end - frame.start;
  auto *parent = r.depth ? &r.stack[r.depth - 1] : nullptr;
  if (parent)
    parent->children += duration;
  append ({id, parent ? parent->id : 0, frame.input, frame.start,
           duration, duration - frame.children, 0, frame.kind});
}

void
jank_clear ()
{
  editor.depth = editor.size = 0;
  editor.depth_drops = 0;
  for (auto &dist : editor.session)
    if (dist.row.count)
      dist = {};
  editor.input = 0;
  if (editor.inputs.offered)
    {
      editor.inputs.offered = 0;
      editor.inputs.retired = {};
    }
  editor.reset_time = now ();
  // Reserve a serial for the reset itself.  It is also the lower bound
  // for outstanding input IDs and represents "no input" in tickets.
  editor.generation = ++editor.serial;
}

jank_input_stats
jank_input_session ()
{
  const auto &history = editor.inputs;
  auto totals = history.retired;
  for (size_t i = 0; i < std::size (history.recent) && i < history.offered; ++i)
    totals.add (history.recent[i], false);
  return {history.offered, totals.pending, totals.expired, totals.coalesced,
          totals.skipped, totals.other, totals.dispatch.summary (), totals.native.summary ()};
}

// Event IDs follow open order.  A completion cursor also covers parents
// that close after a read, and survives resets so clients can detect loss.
uint64_t jank_cursor () { return editor.completed; }
uint64_t jank_depth_drops () { return editor.depth_drops; }

jank_session_row
jank_session_get (jank_kind kind)
{
  if (static_cast<unsigned> (kind) >= JANK_COUNT)
    return {};
  return editor.session[kind].summary ();
}

int jank_size () { return editor.size; }

jank_event
jank_get (int index)
{
  auto &r = editor;
  if (index < 0 || index >= r.size)
    return {};
  return r.ring[(r.completed - r.size + index) % r.capacity];
}

uint64_t jank_clock () { return now (); }

jank_request
jank_request_start ()
{
  return {editor.input ? editor.input : editor.generation, now ()};
}

static void
detached (jank_request request, jank_kind kind, uint64_t start, uint64_t end)
{
  if (request.origin >= editor.generation && request.origin <= editor.serial
      && request.start && request.start <= start && start <= end)
    append ({++editor.serial, 0,
             request.origin == editor.generation ? 0 : request.origin,
             start, end - start, 0, 0, kind});
}

void
jank_request_end (jank_request request, jank_kind kind)
{
  if ((kind >= JANK_REPLY && kind <= JANK_DISCONNECT)
      || (kind >= JANK_TS_USED && kind <= JANK_TS_ABANDONED))
    {
      // A reply has arrived when dispatch begins. Conversion, logging
      // and callbacks belong to dispatch, not the remote round trip.
      if ((kind == JANK_REPLY || kind == JANK_ERROR) && editor.depth)
        {
          const auto &frame = editor.stack[editor.depth - 1];
          if (frame.kind == JANK_DISPATCH && frame.start >= request.start)
            return detached (request, kind, request.start, frame.start);
        }
      detached (request, kind, request.start, now ());
    }
}

void
jank_parse_worker (jank_request request, uint64_t start, uint64_t end)
{
  detached (request, JANK_TS_WORKER, start, end);
}

jank_frame
jank_frame_start ()
{
  jank_frame frame {++editor.serial, editor.input, now (), editor.generation, 0, 0};
  editor.inputs.offer (frame);
  append ({frame.id, 0, frame.input, frame.start, 0, 0, frame.id, JANK_OFFER});
  return frame;
}

void
jank_publish (jank_frame frame, jank_kind kind, uint64_t start, uint64_t end)
{
  if (frame.id && frame.generation == editor.generation && end >= start)
    {
      if (kind == JANK_DISPLAY || kind == JANK_PRESENT || kind == JANK_SKIPPED
          || kind == JANK_COALESCED || kind == JANK_METAL_FAILED
          || kind == JANK_METAL_ABANDONED)
        editor.inputs.finish (frame, kind, end);
      append ({++editor.serial, 0, frame.input, start, end - start, end - start,
               frame.id, kind});
    }
}

// A drawable callback can race renderer failure or teardown.  Only the
// first terminal outcome on main can consume a tracked offer.  Do not
// publish a late display timestamp for an already abandoned frame.
void
jank_finish_frame (jank_frames *frames, uint64_t id, jank_kind kind,
                   uint64_t end, uint64_t display)
{
  if (!id || (kind != JANK_PRESENT && kind != JANK_SKIPPED && kind != JANK_COALESCED
              && kind != JANK_METAL_FAILED && kind != JANK_METAL_ABANDONED))
    return;
  for (unsigned i = 0; i < frames->count; ++i)
    if (frames->active[i].id == id)
      {
        auto frame = frames->active[i];
        if (end < frame.start)
          return;
        --frames->count;
        for (; i < frames->count; ++i)
          frames->active[i] = frames->active[i + 1];
        if (kind == JANK_PRESENT && display && display >= frame.start && display <= end)
          {
            jank_publish (frame, JANK_DISPLAY, frame.start, display);
            if (frame.draw_start)
              jank_publish (frame, JANK_DRAW_DISPLAY, frame.draw_start, display);
            jank_publish (frame, JANK_CALLBACK_DELAY, display, end);
          }
        jank_publish (frame, kind, frame.start, end);
        return;
      }
}

void
jank_track_frame (jank_frames *frames, jank_frame frame)
{
  if (!frame.id || frame.generation != editor.generation)
    return;
  if (frames->count && frames->active[0].generation != frame.generation)
    frames->count = 0;
  if (frames->count == std::size (frames->active))
    {
      auto oldest = frames->active[0];
      jank_finish_frame (frames, oldest.id, JANK_METAL_ABANDONED, now (), 0);
      if (frames->count == std::size (frames->active))
        return;
    }
  // A layer can stay open across reset or while recording is disabled.
  if (frame.draw_start > editor.reset_time && frame.draw_start <= frame.start)
    jank_publish (frame, JANK_DRAW_OFFER, frame.draw_start, frame.start);
  else
    frame.draw_start = 0;
  frames->active[frames->count++] = frame;
}

void
jank_abandon_frames (jank_frames *frames)
{
  if (!frames->count)
    return;
  auto end = now ();
  while (frames->count)
    {
      auto frame = frames->active[--frames->count];
      jank_publish (frame, JANK_METAL_ABANDONED, frame.start, end);
    }
}

// Hook and command share one unwind entry.  On normal exits both
// have already closed using the legacy sampler's phase timestamps.
void
jank_unwind_command (intmax_t token)
{
  auto &r = editor;
  auto id = static_cast<uint64_t> (token);
  if (r.depth >= 2 && r.stack[r.depth - 2].id == id)
    jank_close (r.stack[r.depth - 1].id);
  if (r.depth && r.stack[r.depth - 1].id == id)
    jank_close (id);
}
