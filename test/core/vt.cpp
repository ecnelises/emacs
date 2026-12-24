// SPDX-License-Identifier: GPL-3.0-or-later
#include "vt.h"
#undef NDEBUG
#include <cassert>
#include <climits>
#include <clocale>
#include <memory>
#include <random>
#include <string>

using Screen = std::unique_ptr<emacs_vt, decltype (&emacs_vt_free)>;
static Screen
screen (int w, int h)
{
  return Screen (emacs_vt_new (w, h), emacs_vt_free);
}
static void
feed (const Screen &v, std::string_view s)
{
  emacs_vt_feed (v.get (),
		 reinterpret_cast<const unsigned char *> (s.data ()),
		 s.size ());
}
static std::u32string
line (const Screen &v, int y)
{
  auto *row = emacs_vt_row (v.get (), y, false);
  auto s = emacs_vt_state (v.get ());
  std::u32string result;
  assert (s.x >= 0 && s.x < s.cols && s.y >= 0 && s.y < s.rows);
  for (int i = 0; i < s.cols; ++i)
    {
      auto &c = row[i];
      assert (c.width <= 2 && c.count <= 10);
      if (c.width == 2)
	assert (i + 1 < s.cols && row[i + 1].width == 0);
      if (!c.width)
	{
	  assert (i && row[i - 1].width == 2);
	  continue;
	}
      if (!c.count)
	result += U' ';
      for (int k = 0; k < c.count; ++k)
	result += c.text[k];
    }
  return result;
}
int
main ()
{
  std::setlocale (LC_CTYPE, "");
  assert (!screen (0, 1) && !screen (513, 10));
  {
    auto t = screen (5, 2);
    feed (t, "abcd\033[31m中e\u0301\033[0m\r\nxy");
    auto *v = t.get ();
    assert (emacs_vt_state (v).history == 1);
    uint32_t out[16] {};
    auto copy = [&] (int a, int b) {
      auto size = emacs_vt_copy (v, a, b, nullptr, 0);
      assert (size <= 16 && size == emacs_vt_copy (v, a, b, out, 16));
      return std::u32string (out, out + size);
    };
    assert (copy (1, 15) == U"bcd中e\u0301\nxy");
    assert (copy (6, 7) == U"中" && copy (5, 6) == U"中");
    assert (copy (7, 9) == U"e\u0301" && copy (-1, 4).empty ());
    assert (emacs_vt_scroll_view (v, 1) == 1 && copy (0, 8) == U"abcd中e\u0301");
    feed (t, "\033[?1049hZ");
    assert (copy (0, 5) == U"Z" && copy (0, 15).empty ());
  }
  std::string input
    = "1\r\n2\r\n3\r\n4\033[2;3r\033[3H\n\033[2;1H"
      "\033[31;1m中é👋🏽\033[0m\033]52;c;ignored\033\\"
      "\033[?1049hALT\033[6n\033[?1049l\033[?1;2004h\033[?25l"
      "\033[5n\033[6n\033[c";
  for (size_t i = 0; i <= input.size (); ++i)
    {
      auto v = screen (8, 3);
      const char *data;
      feed (v, std::string_view (input).substr (0, i));
      auto size = emacs_vt_take_replies (v.get (), &data);
      std::string replies (data, size);
      feed (v, std::string_view (input).substr (i));
      size = emacs_vt_take_replies (v.get (), &data);
      replies.append (data, size);
      assert (replies == "\033[1;4R\033[0n\033[2;6R\033[?1;0c");
      auto s = emacs_vt_state (v.get ());
      assert (!s.alternate && s.application && s.paste && !s.visible);
      assert (s.x == 5 && s.y == 1 && s.history == 1);
      assert (line (v, -1) == U"1       "
	      && line (v, 0) == U"2       ");
      assert (line (v, 1) == U"中é👋🏽   "
	      && line (v, 2) == U"        ");
      assert (emacs_vt_row (v.get (), 1, false)[2].style == 65538);
      emacs_vt_ack (v.get ());
      feed (v, "\033[2;2Hx");
      assert (!emacs_vt_row (v.get (), 0, true));
      assert (line (v, 1) == U" xé👋🏽   ");
      assert (emacs_vt_resize (v.get (), 4, 3));
      assert (line (v, 1) == U" xé ");
      assert (!emacs_vt_resize (v.get (), 0, 0));
    }
  {
    auto t = screen (4, 4);
    feed (t, "A\r\nB\r\nC\r\nD");
    emacs_vt_ack (t.get ());
    feed (t, "\033[2S\033[T");
    assert (emacs_vt_state (t.get ()).scroll == 1);
    assert (line (t, -2)[0] == U'A' && line (t, -1)[0] == U'B');
    assert (line (t, 1)[0] == U'C' && line (t, 2)[0] == U'D');
    for (int y = 0; y < 4; ++y)
      assert (bool (emacs_vt_row (t.get (), y, true)) == (y == 0 || y == 3));
    emacs_vt_ack (t.get ());
    assert (!emacs_vt_state (t.get ()).scroll);
    feed (t, "\033[?1002;1006h\033[?1000l");
    auto s = emacs_vt_state (t.get ());
    assert (s.mouse == 1002 && s.sgr_mouse);
    for (int y = 0; y < 4; ++y)
      assert (!emacs_vt_row (t.get (), y, true));
    feed (t, "\033[?1002l\033[?1000h");
    assert (emacs_vt_state (t.get ()).mouse == 1000);
    feed (t, "\033c");
    s = emacs_vt_state (t.get ());
    assert (!s.mouse && !s.sgr_mouse && !s.scroll);
  }
  auto v = screen (10, 3);
  feed (v, "\033[?1049h1234567890X");
  assert (line (v, 1)[0] == U'X');
  feed (v, "\033[?1049l\033]52;" + std::string (100000, 'x')
	     + "\a\360\200\200\200A");
  assert (line (v, 0) == U"�A        ");
  for (int i = 0; i < 600; ++i)
    feed (v, "\r\n");
  assert (emacs_vt_state (v.get ()).history == 512);
  auto discarded = emacs_vt_state (v.get ()).discarded;
  feed (v, "\r\n\033[K");
  assert (discarded > 0 && emacs_vt_state (v.get ()).discarded == discarded + 1);
  {
    auto t = screen (7, 3);
    auto *vt = t.get ();
    feed (t, "ONE\r\nTWO\r\nTHREE\r\nFOUR\r\nFIVE");
    assert (emacs_vt_scroll_view (vt, 1) == 1);
    auto state = emacs_vt_state (vt);
    assert (state.history == 2 && !state.visible && !state.scroll);
    assert (line (t, -state.offset).starts_with (U"TWO"));
    // Output continues behind a stationary viewport.
    feed (t, "\r\nSIX\r\nSEVEN");
    state = emacs_vt_state (vt);
    assert (state.offset == 3 && state.history == 4);
    assert (line (t, -state.offset).starts_with (U"TWO"));
    feed (t, "\033[?1049hALT\r\nA\r\nB\r\nC\033[3J");
    state = emacs_vt_state (vt);
    assert (state.alternate && state.visible && !state.offset && !state.history);
    assert (emacs_vt_scroll_view (vt, 1) == -1 && !emacs_vt_row (vt, -1, false));
    feed (t, "\033[?1049l");
    assert (emacs_vt_state (vt).offset == 3);
    assert (emacs_vt_resize (vt, 4, 2));
    state = emacs_vt_state (vt);
    assert (line (t, -state.offset).starts_with (U"TWO"));
    assert (emacs_vt_scroll_view (vt, INT_MAX) == state.history);
    assert (emacs_vt_scroll_view (vt, INT_MIN) == 0 && emacs_vt_state (vt).visible);
    assert (emacs_vt_scroll_view (vt, 2) == 2);
    assert (emacs_vt_scroll_view (vt, -1) == 1);
    assert (emacs_vt_scroll_view (vt, 0) == 0);
    assert (emacs_vt_scroll_view (vt, 1) == 1);
    feed (t, "\033[3J");
    state = emacs_vt_state (vt);
    assert (!state.offset && !state.history && state.visible);
    assert (!emacs_vt_row (vt, -1, false));
    feed (t, "\r\nA\r\nB");
    assert (emacs_vt_scroll_view (vt, 1) == 1);
    for (int i = 0; i < 600; ++i)
      feed (t, "\r\nC");
    assert (emacs_vt_state (vt).offset == 512);
    assert (line (t, -512).starts_with (U"C"));
    feed (t, "\033c");
    assert (!emacs_vt_state (vt).offset);
  }
  {
    auto t = screen (512, 4);
    feed (t, std::string (1800, 'a') + "BC");
    assert (emacs_vt_resize (t.get (), 2, 2));
    assert (emacs_vt_state (t.get ()).history == 512);
    assert (line (t, -512) == U"aa" && line (t, 1) == U"BC");
    assert (emacs_vt_resize (t.get (), 512, 4));
    assert (line (t, 2).starts_with (U"aaBC"));
    feed (t, "D");
    assert (line (t, 2).starts_with (U"aaBCD"));
    for (int i = 0; i < 500; ++i) feed (t, "\033[6n");
    const char *data;
    size_t n = emacs_vt_take_replies (t.get (), &data);
    assert (n > 0 && n < 1024 && data[n-1] == 'R');
    assert (!emacs_vt_take_replies (t.get (), &data));
  }
  std::mt19937 rng (137);
  std::string_view ops[]
    = { "中",		"a",	     "\n",	    "\r",
	"\033[2P",	"\033[3@",   "\033[1K",	    "\033[2J",
	"\033[999999T", "\033[2;3r", "\033[?1049h", "\033[?1049l",
	"\033[2C",	"\033[7D",   "\033[3L",	    "\033M",
	"\0337",	"\0338",     "\033[?7l",    "\033[?7h" };
  for (int i = 0; i < 20000; ++i)
    {
      if (i % 200 == 0)
	assert (emacs_vt_resize (v.get (), 2 + rng () % 30,
				 1 + rng () % 10));
      feed (v, ops[rng () % std::size (ops)]);
      if (i % 11 == 0)
	emacs_vt_scroll_view (v.get (), int (rng () % 31) - 15);
      auto s = emacs_vt_state (v.get ());
      assert (0 <= s.offset && s.offset <= s.history);
      for (int y = 0; y < s.rows; ++y)
	{
	  line (v, y);
	  if (s.offset)
	    line (v, y - s.offset);
	}
    }
}
