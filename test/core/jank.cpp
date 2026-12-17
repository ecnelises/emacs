// SPDX-License-Identifier: GPL-3.0-or-later
#include "jank.h"
#include <cstdlib>

static void check (bool ok) { if (!ok) std::abort (); }

static void frame_outcomes ()
{
  jank_frames frames {};
  auto offer = [&] {
    auto frame = jank_frame_start ();
    jank_track_frame (&frames, frame);
    return frame;
  };
  auto a = offer (), b = offer (), c = offer ();
  jank_finish_frame (&frames, b.id, JANK_PRESENT, b.start + 10, b.start + 7);
  check (jank_get (3).kind == JANK_DISPLAY && jank_get (3).duration == 7);
  check (jank_get (4).kind == JANK_PRESENT && jank_get (4).frame == b.id);
  jank_finish_frame (&frames, a.id, JANK_METAL_FAILED, a.start + 5, 0);
  jank_abandon_frames (&frames);
  jank_finish_frame (&frames, c.id, JANK_PRESENT, c.start + 10, c.start + 8);
  check (jank_size () == 7 && jank_get (5).kind == JANK_METAL_FAILED);
  check (jank_get (6).kind == JANK_METAL_ABANDONED && jank_get (6).frame == c.id);

  a = offer ();
  jank_clear ();
  b = offer ();
  jank_finish_frame (&frames, a.id, JANK_SKIPPED, a.start, 0);
  check (frames.count == 1 && jank_size () == 1);
  jank_finish_frame (&frames, b.id, JANK_PRESENT, b.start, b.start + 1);
  c = offer ();
  jank_finish_frame (&frames, c.id, JANK_PRESENT, c.start, 0);
  check (!frames.count && jank_size () == 4);

  jank_clear ();
  a = offer ();
  for (int i = 0; i < 8; ++i)
    offer ();
  check (frames.count == 8 && jank_get (9).frame == a.id
         && jank_get (9).kind == JANK_METAL_ABANDONED);
  jank_abandon_frames (&frames);
  check (!frames.count && jank_size () == 18);
  jank_clear ();
}

int main ()
{
  frame_outcomes ();
  jank_input ();
  auto key = jank_get (0);
  auto command = jank_open_at (JANK_COMMAND, 100);
  auto hook = jank_open_at (JANK_PRE, 110);
  jank_close_at (hook, 140);
  jank_close_at (command, 200);
  jank_unwind_command (command);
  check (jank_size () == 3 && jank_get (2).exclusive == 70);
  check (jank_get (1).parent == command && jank_get (2).input == key.id);
  auto frame = jank_frame_start ();
  check (jank_get (3).kind == JANK_OFFER && jank_get (3).id == frame.id);
  check (jank_get (3).frame == frame.id && jank_get (3).input == key.id);
  jank_publish (frame, JANK_SUBMIT, 200, 230);
  jank_publish (frame, JANK_SKIPPED, 200, 250);
  check (jank_get (4).kind == JANK_SUBMIT && jank_get (4).frame == frame.id);
  check (jank_get (5).kind == JANK_SKIPPED && jank_get (5).frame == frame.id);
  auto stale = jank_open (JANK_COMMAND);
  jank_clear ();
  jank_publish (frame, JANK_PRESENT, 200, 400);
  check (!jank_size ());
  command = jank_open (JANK_COMMAND);
  jank_open (JANK_POST);
  jank_unwind_command (stale);
  jank_unwind_command (command);
  check (jank_size () == 2 && jank_get (0).parent == command);
  jank_clear ();
  jank_input ();
  auto request = jank_request_start ();
  jank_input ();
  auto filter = jank_open (JANK_FILTER);
  jank_request_end (request, JANK_REPLY);
  jank_close (filter);
  check (jank_size () == 4 && jank_get (2).kind == JANK_REPLY);
  check (jank_get (2).input == jank_get (0).id && !jank_get (2).exclusive);
  check (!jank_get (2).parent && !jank_get (2).frame);
  check (jank_get (3).exclusive == jank_get (3).duration);
  jank_clear ();
  jank_request_end (request, JANK_TIMEOUT);
  check (!jank_size ());
  // Requests sent before any input keep zero as their public input,
  // including when a key arrives while they are still in flight.
  auto background = jank_request_start ();
  jank_input ();
  jank_request_end (background, JANK_REPLY);
  check (jank_size () == 2 && !jank_get (1).input);
  jank_clear ();
  jank_clear ();
  jank_request_end (background, JANK_CANCEL);
  check (!jank_size ());
  auto before_reset = jank_clock ();
  while (jank_clock () == before_reset) {}
  jank_clear ();
  jank_input_from (before_reset);
  jank_input_from (UINT64_MAX);
  check (jank_size () == 2);
  auto origin = jank_clock ();
  auto waiting = jank_open (JANK_WAIT);
  jank_input_from (origin);
  jank_close (waiting);
  auto dispatch = jank_get (2);
  auto queue = jank_get (3);
  check (dispatch.kind == JANK_KEY && dispatch.parent == waiting);
  check (queue.kind == JANK_INPUT_QUEUE && queue.input == dispatch.id);
  check (!queue.parent && !queue.exclusive && !queue.frame);
  check (queue.start == origin && queue.start + queue.duration == dispatch.start);
  check (jank_get (4).duration == jank_get (4).exclusive);
  check (jank_last_input () == dispatch.id);
  jank_clear ();
  uint64_t ids[128];
  for (auto &id : ids)
    check ((id = jank_open (JANK_WAIT)) != 0);
  check (!jank_open (JANK_WAIT));
  jank_close (0);
  for (int i = 127; i >= 0; --i)
    jank_close (ids[i]);
  check (jank_size () == 128);
  auto outer = jank_open (JANK_COMMAND);
  for (int i = 0; i < 5000; ++i)
    jank_close (jank_open (JANK_TIMER));
  jank_close (outer);
  check (jank_size () == 4096 && jank_get (0).id == outer + 906);
  check (jank_get (4095).id == outer && !jank_get (4095).parent);
}
