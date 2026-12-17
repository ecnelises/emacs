// SPDX-License-Identifier: GPL-3.0-or-later
#include "jank.h"
#include <cstdlib>

static void check (bool ok) { if (!ok) std::abort (); }

int main ()
{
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
