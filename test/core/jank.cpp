// SPDX-License-Identifier: GPL-3.0-or-later
#include "jank.h"
#include <algorithm>
#include <array>
#include <cstdlib>

static void check (bool ok) { if (!ok) std::abort (); }

static void frame_budgets ()
{
  jank_frames frames {};
  auto stale = jank_clock ();
  jank_clear ();
  auto frame = jank_frame_start ();
  frame.draw_start = stale;
  jank_track_frame (&frames, frame);
  jank_finish_frame (&frames, frame.id, JANK_PRESENT, frame.start, frame.start);
  check (!jank_session_get (JANK_DRAW_OFFER).count);
  check (!jank_session_get (JANK_DRAW_DISPLAY).count);
  jank_clear ();
  for (int i = 0; i < 1250; ++i)
    for (auto ns : {8329999, 8330000, 16669999, 16670000})
      {
        frame = jank_frame_start ();
        frame.draw_start = frame.start + 1;
        frame.start += 101;
        jank_track_frame (&frames, frame);
        auto display = frame.draw_start + ns;
        jank_finish_frame (&frames, frame.id, JANK_PRESENT, display + 70, display);
        jank_finish_frame (&frames, frame.id, JANK_PRESENT, display + 80, display);
      }
  auto draws = jank_session_get (JANK_DRAW_DISPLAY);
  check (draws.count == 5000 && !draws.main_ns && draws.ge8330us == 3750
         && draws.ge16670us == 1250 && draws.peak == 16670000);
  check (jank_session_get (JANK_DRAW_OFFER).peak == 100);
  check (jank_session_get (JANK_DISPLAY).peak == 16669900);
  check (jank_session_get (JANK_CALLBACK_DELAY).peak == 70);
  jank_clear ();
}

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
  check (jank_get (4).kind == JANK_CALLBACK_DELAY && jank_get (4).duration == 3);
  check (jank_get (5).kind == JANK_PRESENT && jank_get (5).frame == b.id);
  jank_finish_frame (&frames, a.id, JANK_METAL_FAILED, a.start + 5, 0);
  jank_abandon_frames (&frames);
  jank_finish_frame (&frames, c.id, JANK_PRESENT, c.start + 10, c.start + 8);
  check (jank_size () == 8 && jank_get (6).kind == JANK_METAL_FAILED);
  check (jank_get (7).kind == JANK_METAL_ABANDONED && jank_get (7).frame == c.id);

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

static void input_session ()
{
  jank_clear ();
  jank_frames frames {};
  auto offer = [&] {
    auto frame = jank_frame_start ();
    jank_track_frame (&frames, frame);
    return frame;
  };
  auto finish = [&] (jank_frame f, jank_kind outcome, uint64_t delay) {
    jank_finish_frame (&frames, f.id, outcome, f.start + delay + 100,
                       delay ? f.start + delay : 0);
  };
  finish (offer (), JANK_PRESENT, 10);
  check (!jank_input_session ().offered);
  auto origin = jank_clock ();
  jank_input_from (origin);
  auto key = jank_get (jank_size () - 2);
  auto first = offer (), second = offer ();
  jank_input ();
  finish (second, JANK_PRESENT, 100000000);
  auto stats = jank_input_session ();
  check (stats.dispatch.count == 1 && stats.dispatch.ge100 == 1);
  finish (first, JANK_PRESENT, 8000000);
  stats = jank_input_session ();
  check (stats.dispatch.count == 1 && stats.dispatch.peak_id == first.id
         && stats.dispatch.peak_input == key.id
         && stats.dispatch.peak == first.start + 8000000 - key.start
         && stats.native.peak == first.start + 8000000 - origin);
  finish (offer (), JANK_COALESCED, 0);
  finish (offer (), JANK_COALESCED, 0);
  jank_input ();
  finish (offer (), JANK_SKIPPED, 0);
  jank_input ();
  finish (offer (), JANK_PRESENT, 0);
  jank_input ();
  finish (offer (), JANK_COALESCED, 0);
  finish (offer (), JANK_SKIPPED, 0);
  jank_input ();
  auto late = offer ();
  stats = jank_input_session ();
  check (stats.offered == 6 && stats.coalesced == 1 && stats.skipped == 1
         && stats.other == 2 && stats.pending == 1 && !stats.expired);
  // Retire incomplete groups, reuse every slot and wrap the detail ring.
  for (int i = 0; i < 5000; ++i)
    {
      jank_input ();
      finish (offer (), JANK_PRESENT, 16670000);
    }
  finish (late, JANK_PRESENT, 200000000);
  auto cursor = jank_cursor ();
  stats = jank_input_session ();
  check (stats.offered == 5006 && stats.dispatch.count == 5001
         && stats.dispatch.ge16670us >= 5000 && stats.native.count == 1
         && stats.native.peak_id == first.id && stats.expired == 1
         && stats.coalesced == 1 && stats.skipped == 1 && stats.other == 2
         && !stats.pending && jank_input_session ().dispatch.count == 5001
         && jank_cursor () == cursor);
  auto stale = offer ();
  jank_clear ();
  jank_input ();
  finish (stale, JANK_PRESENT, 40000000);
  finish (offer (), JANK_METAL_FAILED, 0);
  stats = jank_input_session ();
  check (stats.offered == 1 && stats.other == 1 && !stats.expired
         && !stats.dispatch.count && !stats.native.count);
  jank_clear ();
}

static void session_totals ()
{
  jank_clear ();
  auto span = [] (uint64_t d) {
    auto token = jank_open_at (JANK_BENCHMARK, 0);
    jank_close_at (token, d);
    return token;
  };
  auto empty = jank_session_get (JANK_BENCHMARK);
  check (!empty.count && !empty.p99 && !empty.peak_id);
  auto zero = span (0);
  check (jank_session_get (JANK_BENCHMARK).peak_id == zero);
  for (uint64_t start : {8000000, 16000000, 33000000, 100000000})
    {
      span (start - 1);
      span (start);
    }
  auto r = jank_session_get (JANK_BENCHMARK);
  check (r.count == 9 && r.ge8 == 7 && r.ge16 == 5 && r.ge33 == 3 && r.ge100 == 1);
  check (r.p50 >= 16000000 && r.p50 < 17000000 && r.p95 == 100000000);
  check (r.main_ns == 2 * (8000000 + 16000000 + 33000000 + 100000000) - 4);

  // Compare nearest ranks with sorted durations across all bit widths,
  // including the exact bins and the final bin ending at UINT64_MAX.
  for (unsigned bit = 0; bit < 64; ++bit)
    {
      jank_clear ();
      std::array<uint64_t, 103> samples;
      uint64_t base = uint64_t {1} << bit;
      for (size_t i = 0; i < samples.size (); ++i)
        {
          samples[i] = base + (base / 103) * ((i * 17) % 103);
          span (samples[i]);
        }
      std::sort (samples.begin (), samples.end ());
      auto stats = jank_session_get (JANK_BENCHMARK);
      auto bound = [&] (unsigned p, uint64_t upper) {
        uint64_t exact = samples[(samples.size () * p - 1) / 100];
        check (upper >= exact && upper - exact <= (exact - 1) / 16);
        check (upper <= stats.peak);
      };
      bound (50, stats.p50);
      bound (95, stats.p95);
      bound (99, stats.p99);
    }
  jank_clear ();
  span (UINT64_MAX);
  check (jank_session_get (JANK_BENCHMARK).p50 == UINT64_MAX);
  jank_clear ();
  jank_input ();
  auto key = jank_last_input ();
  auto peak = span (123456789);
  jank_input ();
  for (int i = 0; i < 10000; ++i)
    span (1);
  r = jank_session_get (JANK_BENCHMARK);
  check (r.count == 10001 && r.ge100 == 1 && r.p99 == 1);
  check (r.peak_input == key && r.peak_id == peak && jank_get (0).id > peak);
  auto frame = jank_frame_start ();
  jank_publish (frame, JANK_GPU, 10, 100);
  auto gpu = jank_session_get (JANK_GPU);
  check (gpu.peak == 90 && !gpu.main_ns);
  jank_clear ();
  check (!jank_session_get (JANK_BENCHMARK).count && !jank_session_get (JANK_GPU).count);
}

static void
dispatch_boundaries ()
{
  jank_clear ();
  auto request = jank_request_start ();
  auto outer = jank_open_at (JANK_DISPATCH, request.start + 5);
  auto inner = jank_open_at (JANK_DISPATCH, request.start + 10);
  jank_request_end (request, JANK_ERROR);
  jank_close_at (inner, request.start + 20);
  jank_close_at (outer, request.start + 30);
  auto reply = jank_get (0);
  check (reply.kind == JANK_ERROR && reply.duration == 10 && !reply.parent);
  check (jank_get (1).parent == outer && jank_get (1).exclusive == 10);
  check (jank_get (2).exclusive == 15);

  // An earlier enclosing dispatch cannot end a later request.
  jank_clear ();
  outer = jank_open_at (JANK_DISPATCH, 1);
  request = jank_request_start ();
  jank_request_end (request, JANK_REPLY);
  jank_close (outer);
  check (jank_size () == 2 && jank_get (0).kind == JANK_REPLY);
  check (jank_get (0).start == request.start);
  jank_clear ();
}

int main ()
{
  dispatch_boundaries ();
  input_session ();
  session_totals ();
  frame_budgets ();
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
  // A worker reports the input at submission, even when it is joined
  // after a different key.  Detached times never reduce parent self time.
  jank_input ();
  auto parse = jank_request_start ();
  auto parse_input = jank_last_input ();
  auto parse_parent = jank_open (JANK_REDISPLAY);
  jank_input ();
  jank_parse_worker (parse, parse.start + 17, parse.start + 1017);
  jank_request_end (parse, JANK_TS_USED);
  jank_close (parse_parent);
  check (jank_size () == 5);
  auto work = jank_get (2);
  check (work.kind == JANK_TS_WORKER && work.duration == 1000);
  check (work.input == parse_input && !work.parent && !work.exclusive && !work.frame);
  check (jank_get (3).kind == JANK_TS_USED && jank_get (3).input == parse_input);
  check (jank_get (4).exclusive == jank_get (4).duration);
  check (!jank_session_get (JANK_TS_WORKER).main_ns);
  jank_parse_worker (parse, parse.start - 1, parse.start);
  jank_parse_worker (parse, parse.start + 1, parse.start);
  jank_request_end (parse, JANK_TS_SYNC);
  check (jank_size () == 5);
  jank_clear ();
  jank_request_end (parse, JANK_TS_LATE);
  jank_parse_worker (parse, parse.start, parse.start + 19);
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
  check (jank_depth_drops () == 1);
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
  check (jank_session_get (JANK_COMMAND).main_ns == jank_get (4095).exclusive);
  check (jank_session_get (JANK_TIMER).count == 5000);
  jank_clear ();
  check (!jank_depth_drops ());
}
