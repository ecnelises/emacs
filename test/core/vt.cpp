// SPDX-License-Identifier: GPL-3.0-or-later
#include "vt.h"
#undef NDEBUG
#include <cassert>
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
      for (int y = 0; y < emacs_vt_state (v.get ()).rows; ++y)
	line (v, y);
    }
}
