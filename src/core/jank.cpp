// SPDX-License-Identifier: GPL-3.0-or-later
#include "jank.h"
#include <chrono>

namespace {
using namespace std::chrono;
uint64_t now ()
{
  return duration_cast<nanoseconds> (steady_clock::now ().time_since_epoch ()).count ();
}

// One writer and reader, both on the editor's main thread.  An open
// event is independent of ring wrap, including its direct child sum.
struct Recorder
{
  static constexpr int capacity = 4096, max_depth = 128;
  struct Frame { jank_event event; uint64_t children; };
  Frame stack[max_depth];
  jank_event ring[capacity];
  uint64_t serial, input, generation, completed, reset_time;
  int depth, size;
};
constinit Recorder editor {};

void append (jank_event e)
{
  auto &r = editor;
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
  return r.depth && r.stack[r.depth - 1].event.id == command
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
  append ({r.input, r.depth ? r.stack[r.depth - 1].event.id : 0,
           r.input, dispatch, 0, 0, 0, JANK_KEY});
  // Native queueing overlaps earlier commands and never changes self time.
  if (origin && origin >= r.reset_time && origin <= dispatch)
    append ({++r.serial, 0, r.input, origin, dispatch - origin, 0, 0,
             JANK_INPUT_QUEUE});
}

uint64_t
jank_open_at (jank_kind kind, uint64_t start)
{
  auto &r = editor;
  if (r.depth == r.max_depth)
    return 0;
  auto id = ++r.serial;
  auto parent = r.depth ? r.stack[r.depth - 1].event.id : 0;
  r.stack[r.depth++] = {{id, parent, r.input, start, 0, 0, 0, kind}, 0};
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
  if (!r.depth || r.stack[r.depth - 1].event.id != id)
    return; // Overflow or an unwind from before reset.
  auto &frame = r.stack[--r.depth];
  auto &e = frame.event;
  e.duration = end - e.start;
  e.exclusive = e.duration - frame.children;
  if (r.depth)
    r.stack[r.depth - 1].children += e.duration;
  append (e);
}

void
jank_clear ()
{
  editor.depth = editor.size = 0;
  editor.input = 0;
  editor.reset_time = now ();
  // Reserve a serial for the reset itself.  It is also the lower bound
  // for outstanding input IDs and represents "no input" in tickets.
  editor.generation = ++editor.serial;
}

// Event IDs follow open order.  A completion cursor also covers parents
// that close after a read, and survives resets so clients can detect loss.
uint64_t jank_cursor () { return editor.completed; }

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

void
jank_request_end (jank_request request, jank_kind kind)
{
  if (request.origin < editor.generation || request.origin > editor.serial
      || kind < JANK_REPLY || kind > JANK_DISCONNECT)
    return;
  auto end = now ();
  if (request.start <= end)
    append ({++editor.serial, 0,
             request.origin == editor.generation ? 0 : request.origin,
             request.start, end - request.start, 0, 0, kind});
}

jank_frame
jank_frame_start ()
{
  jank_frame frame {++editor.serial, editor.input, now (), editor.generation};
  append ({frame.id, 0, frame.input, frame.start, 0, 0, frame.id, JANK_OFFER});
  return frame;
}

void
jank_publish (jank_frame frame, jank_kind kind, uint64_t start, uint64_t end)
{
  if (frame.id && frame.generation == editor.generation && end >= start)
    append ({++editor.serial, 0, frame.input, start, end - start, end - start,
             frame.id, kind});
}

// Hook and command share one unwind entry.  On normal exits both
// have already closed using the legacy sampler's phase timestamps.
void
jank_unwind_command (intmax_t token)
{
  auto &r = editor;
  auto id = static_cast<uint64_t> (token);
  if (r.depth >= 2 && r.stack[r.depth - 2].event.id == id)
    jank_close (r.stack[r.depth - 1].event.id);
  if (r.depth && r.stack[r.depth - 1].event.id == id)
    jank_close (id);
}
