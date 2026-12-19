// SPDX-License-Identifier: GPL-3.0-or-later
#include "vt.h"
#include <algorithm>
#include <array>
#include <cstdlib>
#include <vector>
#include "ttyemoji.h"

namespace
{
struct Range
{
  unsigned first, last;
};
#include "vtwidths.inc"
static_assert (std::size (widths0) > 250
	       && std::size (widths2) > 100);
// Lisp ranges may overlap or repeat.  Merge them once at compile
// time.
template <size_t N> struct WidthSet
{
  std::array<Range, N> ranges;
  size_t size = 0;
  consteval WidthSet (const Range (&input)[N])
      : ranges (std::to_array (input))
  {
    std::ranges::sort (ranges, {}, &Range::first);
    for (auto r : ranges)
      if (size && r.first <= ranges[size - 1].last + 1)
	ranges[size - 1].last
	  = std::max (ranges[size - 1].last, r.last);
      else
	ranges[size++] = r;
  }
  bool contains (unsigned ch) const
  {
    auto end = ranges.begin () + size;
    auto it = std::lower_bound (ranges.begin (), end, ch,
				[] (Range r, unsigned c)
				  { return r.last < c; });
    return it != end && it->first <= ch;
  }
};
constexpr WidthSet zero (widths0);
constexpr WidthSet wide (widths2);
using Cell = emacs_vt_cell;
constexpr Cell blank{ {}, 0, 0, 1 };
struct Row
{
  std::vector<Cell> cells;
  bool dirty = true;
  explicit Row (int cols) : cells (cols, blank) {}
  void clear ()
  {
    std::fill (cells.begin (), cells.end (), blank);
    dirty = true;
  }
  void repair ()
  {
    for (size_t i = 0; i < cells.size (); ++i)
      if ((cells[i].width == 2
	   && (i + 1 == cells.size () || cells[i + 1].width))
	  || (!cells[i].width && (!i || cells[i - 1].width != 2)))
	cells[i] = blank;
    dirty = true;
  }
};
struct Cursor
{
  int x = 0, y = 0;
  unsigned style = 0;
  bool wrap = false;
};
struct Grid
{
  Cursor cursor, saved;
  int top = 0, bottom;
  std::vector<Row> lines;
  Grid (int w, int h) : bottom (h - 1), lines (h, Row (w)) {}
  void reset ()
  {
    cursor = saved = {};
    top = 0;
    bottom = int (lines.size ()) - 1;
    for (auto &r : lines)
      r.clear ();
  }
};
bool
valid (int w, int h)
{
  return w >= 2 && w <= 512 && h >= 1 && h <= 256;
}
}

struct emacs_vt
{
  int w, h;
  Grid primary, alternate;
  std::vector<Row> history;
  int head = 0, used = 0;
  bool alt = false, application = false, paste = false,
       visible = true, autowrap = true;
  enum
  {
    ground,
    escape,
    charset,
    csi,
    discard,
    control,
    control_escape
  } state = ground;
  std::array<int, 16> args{};
  int last = 0;
  bool priv = false;
  unsigned scalar = 0, minimum = 0;
  int pending = 0;

  emacs_vt (int cols, int rows)
      : w (cols), h (rows), primary (w, h), alternate (w, h),
	history (std::min (512, 65536 / w), Row (w))
  {
  }
  Grid &grid () { return alt ? alternate : primary; }
  void scroll (int top, int bottom, int n)
  {
    auto &rows = grid ().lines;
    int count = std::min (std::abs (n), bottom - top + 1);
    for (int k = 0; k < count; ++k)
      {
	if (n > 0)
	  {
	    if (!alt && top == 0 && bottom == h - 1)
	      {
		std::swap (rows[top], history[head]);
		head = (head + 1) % history.size ();
		used = std::min (used + 1, int (history.size ()));
	      }
	    std::rotate (rows.begin () + top, rows.begin () + top + 1,
			 rows.begin () + bottom + 1);
	    rows[bottom].clear ();
	  }
	else
	  {
	    std::rotate (rows.begin () + top, rows.begin () + bottom,
			 rows.begin () + bottom + 1);
	    rows[top].clear ();
	  }
      }
    for (int i = top; i <= bottom; ++i)
      rows[i].dirty = true;
  }
  void index (int delta)
  {
    auto &g = grid ();
    auto &c = g.cursor;
    c.wrap = false;
    if (c.y == (delta > 0 ? g.bottom : g.top))
      scroll (g.top, g.bottom, delta);
    else
      c.y = std::clamp (c.y + delta, 0, h - 1);
  }
  void erase (int y, int start, int end)
  {
    auto &r = grid ().lines[y];
    if (start && !r.cells[start].width)
      --start;
    if (end < w && !r.cells[end].width)
      ++end;
    Cell space = blank;
    space.style = grid ().cursor.style & 0xff00;
    std::fill (r.cells.begin () + start, r.cells.begin () + end,
	       space);
    r.dirty = true;
  }
  void put (unsigned ch)
  {
    auto &g = grid ();
    auto &c = g.cursor;
    int width = ch < 0x300	     ? 1
		: zero.contains (ch) ? 0
		: wide.contains (ch) ? 2
				     : 1;
    auto &r = g.lines[c.y];
    int x = c.wrap ? c.x : c.x - 1;
    if (x > 0 && !r.cells[x].width)
      --x;
    if (x >= 0 && r.cells[x].count)
      {
	auto &prev = r.cells[x];
	bool emoji = false;
	if (ch >= 0x2000 && prev.count < std::size (prev.text)
	    && emacs_tty_emoji_base (prev.text[0]))
	  {
	    prev.text[prev.count] = ch;
	    emoji = emacs_tty_emoji_length (prev.text, prev.count + 1)
		    == unsigned (prev.count + 1);
	  }
	if (width == 0 || emoji
	    || (prev.text[prev.count - 1] == 0x200d && ch >= 0x2000))
	  {
	    if (emoji && prev.width == 1 && x + 1 < w)
	      {
		erase (c.y, x + 1, x + 2);
		prev.width = 2;
		r.cells[x + 1].width = 0;
		c.x = std::min (w - 1, x + 2);
		c.wrap = x + 2 == w && autowrap;
	      }
	    if (prev.count < std::size (prev.text))
	      prev.text[prev.count++] = ch;
	    r.dirty = true;
	    return;
	  }
      }
    if (width == 0)
      return;
    if (c.wrap || c.x + width > w)
      {
	if (autowrap)
	  {
	    c.x = 0;
	    index (1);
	  }
	else if (c.x + width > w)
	  return;
      }
    erase (c.y, c.x, c.x + width);
    auto &cells = g.lines[c.y].cells;
    cells[c.x] = Cell{
      { ch }, c.style, 1, static_cast<unsigned char> (width)
    };
    if (width == 2)
      cells[c.x + 1].width = 0;
    c.x += width;
    c.wrap = c.x == w && autowrap;
    c.x = std::min (c.x, w - 1);
  }
  void sgr (unsigned &style)
  {
    for (int i = 0; i <= last; ++i)
      {
	int a = args[i];
	if (!a)
	  style = 0;
	else if (a == 1 || a == 22)
	  style = (style & ~65536u) | (a == 1 ? 65536 : 0);
	else if (a == 4 || a == 24)
	  style = (style & ~131072u) | (a == 4 ? 131072 : 0);
	else if (a == 7 || a == 27)
	  style = (style & ~262144u) | (a == 7 ? 262144 : 0);
	else if ((a == 38 || a == 48) && i < last)
	  i += args[i + 1] == 2 ? 4 : 2;
	else if ((a >= 30 && a <= 49) || (a >= 90 && a <= 107))
	  {
	    int shift = (a / 10 % 2) ? 0 : 8;
	    unsigned color
	      = a % 10 < 8 ? a % 10 + 1 + (a >= 90 ? 8 : 0) : 0;
	    style = (style & ~(255u << shift)) | (color << shift);
	  }
      }
  }
  void dispatch (int final)
  {
    auto &g = grid ();
    auto &c = g.cursor;
    int n = std::max (1, args[0]);
    if (priv)
      {
	if (final != 'h' && final != 'l')
	  return;
	bool on = final == 'h';
	for (int i = 0; i <= last; ++i)
	  switch (args[i])
	    {
	    case 1:
	      application = on;
	      break;
	    case 7:
	      autowrap = on;
	      grid ().cursor.wrap = false;
	      break;
	    case 25:
	      visible = on;
	      break;
	    case 2004:
	      paste = on;
	      break;
	    case 47:
	    case 1047:
	    case 1049:
	      if (alt == on)
		break;
	      alt = on;
	      if (on)
		alternate.reset ();
	      for (auto &r : grid ().lines)
		r.dirty = true;
	      break;
	    }
	return;
      }
    if (final == 'm')
      {
	sgr (c.style);
	return;
      }
    auto &row = g.lines[c.y];
    int count = std::min (w - c.x, n);
    switch (final)
      {
      case 'A':
	c.y -= n;
	break;
      case 'B':
	c.y += n;
	break;
      case 'C':
	c.x += n;
	break;
      case 'D':
	c.x -= n;
	break;
      case 'G':
	c.x = n - 1;
	break;
      case 'd':
	c.y = n - 1;
	break;
      case 'H':
      case 'f':
	c.y = n - 1;
	c.x = std::max (1, args[1]) - 1;
	break;
      case 's':
	g.saved = c;
	return;
      case 'u':
	c = g.saved;
	return;
      case 'r':
	if (n < (args[1] ? args[1] : h) && args[1] <= h)
	  {
	    g.top = n - 1;
	    g.bottom = (args[1] ? args[1] : h) - 1;
	    c.x = c.y = 0;
	  }
	break;
      case 'S':
      case 'T':
	scroll (g.top, g.bottom, final == 'S' ? n : -n);
	break;
      case 'L':
      case 'M':
	if (c.y >= g.top && c.y <= g.bottom)
	  scroll (c.y, g.bottom, final == 'M' ? n : -n);
	break;
      case '@':
      case 'P':
	{
	  auto start = row.cells.begin () + c.x,
	       end = row.cells.end ();
	  if (final == '@')
	    {
	      std::move_backward (start, end - count, end);
	      std::fill_n (start, count, blank);
	    }
	  else
	    {
	      std::move (start + count, end, start);
	      std::fill_n (end - count, count, blank);
	    }
	  row.repair ();
	  break;
	}
      case 'X':
	erase (c.y, c.x, c.x + count);
	break;
      case 'J':
      case 'K':
	if (args[0] > 2)
	  return;
	erase (c.y, args[0] == 0 ? c.x : 0,
	       args[0] == 1 ? c.x + 1 : w);
	if (final == 'J')
	  for (int y = 0; y < h; ++y)
	    if (y < c.y ? args[0] != 0 : y > c.y && args[0] != 1)
	      erase (y, 0, w);
	break;
      default:
	return;
      }
    c.x = std::clamp (c.x, 0, w - 1);
    c.y = std::clamp (c.y, 0, h - 1);
    c.wrap = false;
  }
  void byte (unsigned b)
  {
    if (pending)
      {
	if ((b & 192) == 128)
	  {
	    scalar = (scalar << 6) | (b & 63);
	    if (!--pending)
	      put (scalar < minimum || scalar > 0x10ffff
		       || (scalar >= 0xd800 && scalar <= 0xdfff)
		     ? 0xfffd
		     : scalar);
	    return;
	  }
	pending = 0;
	put (0xfffd);
      }
    if (b == 24 || b == 26)
      {
	state = ground;
	return;
      }
    // Never retain or interpret OSC, DCS, APC, PM or SOS payloads.
    if (state == control || state == control_escape)
      {
	if (b == 7 || (state == control_escape && b == '\\'))
	  state = ground;
	else
	  state = b == 27 ? control_escape : control;
	return;
      }
    if (b == 27)
      {
	state = escape;
	return;
      }
    auto &g = grid ();
    auto &c = g.cursor;
    if (b < 32 || b == 127)
      {
	switch (b)
	  {
	  case 8:
	    c.x = std::max (0, c.x - 1);
	    c.wrap = false;
	    break;
	  case 9:
	    c.x = std::min (w - 1, (c.x / 8 + 1) * 8);
	    c.wrap = false;
	    break;
	  case 10:
	  case 11:
	  case 12:
	    index (1);
	    break;
	  case 13:
	    c.x = 0;
	    c.wrap = false;
	    break;
	  }
	return;
      }
    if (state == escape)
      {
	state = ground;
	switch (b)
	  {
	  case '[':
	    args.fill (0);
	    last = 0;
	    priv = false;
	    state = csi;
	    break;
	  case ']':
	  case 'P':
	  case '_':
	  case '^':
	  case 'X':
	    state = control;
	    break;
	  case '(':
	  case ')':
	  case '#':
	  case '%':
	    state = charset;
	    break;
	  case '7':
	    g.saved = c;
	    break;
	  case '8':
	    c = g.saved;
	    break;
	  case 'D':
	    index (1);
	    break;
	  case 'E':
	    c.x = 0;
	    index (1);
	    break;
	  case 'M':
	    index (-1);
	    break;
	  case 'c':
	    primary.reset ();
	    alternate.reset ();
	    alt = paste = application = false;
	    visible = autowrap = true;
	    head = used = 0;
	    break;
	  }
	return;
      }
    if (state == charset)
      {
	state = ground;
	return;
      }
    if (state == csi || state == discard)
      {
	if (b >= 64 && b <= 126)
	  {
	    if (state == csi)
	      dispatch (b);
	    state = ground;
	  }
	else if (state == discard)
	  return;
	else if (b == '?')
	  priv = true;
	else if (b >= '0' && b <= '9')
	  args[last]
	    = std::min (9999, args[last] * 10 + int (b) - 48);
	else if (b == ';' && last < 15)
	  ++last;
	else
	  state = discard;
	return;
      }
    if (b < 128)
      put (b);
    else if (b < 194 || b > 244)
      put (0xfffd);
    else
      {
	pending = b < 224 ? 1 : b < 240 ? 2 : 3;
	minimum = pending == 1 ? 128 : pending == 2 ? 2048 : 65536;
	scalar = b & (63 >> pending);
      }
  }
};

emacs_vt *
emacs_vt_new (int w, int h)
{
  if (!valid (w, h))
    return nullptr;
  try
    {
      return new emacs_vt (w, h);
    }
  catch (...)
    {
      return nullptr;
    }
}
void
emacs_vt_free (void *v)
{
  delete static_cast<emacs_vt *> (v);
}

bool
emacs_vt_resize (emacs_vt *v, int w, int h)
{
  if (!valid (w, h))
    return false;
  if (w == v->w && h == v->h)
    return true;
  try
    {
      Grid p (w, h), a (w, h);
      std::vector<Row> hist (std::min (512, 65536 / w), Row (w));
      auto copy = [&] (Row &dst, const Row &src)
	{
	  std::copy_n (src.cells.begin (), std::min (w, v->w),
		       dst.cells.begin ());
	  dst.repair ();
	};
      auto resize_grid = [&] (Grid &dst, const Grid &src)
	{
	  int offset = std::max (0, src.cursor.y - h + 1);
	  for (int i = 0; i < std::min (h, v->h - offset); ++i)
	    copy (dst.lines[i], src.lines[i + offset]);
	  auto fit = [&] (Cursor c)
	    {
	      c.x = std::min (w - 1, c.x);
	      c.y = std::clamp (c.y - offset, 0, h - 1);
	      c.wrap = false;
	      return c;
	    };
	  dst.cursor = fit (src.cursor);
	  dst.saved = fit (src.saved);
	};
      resize_grid (p, v->primary);
      resize_grid (a, v->alternate);
      int kept = std::min (v->used, int (hist.size ()));
      for (int i = 0; i < kept; ++i)
	copy (hist[i],
	      v->history[(v->head + v->history.size () - kept + i)
			 % v->history.size ()]);
      v->primary = std::move (p);
      v->alternate = std::move (a);
      v->history = std::move (hist);
      v->head = kept % v->history.size ();
      v->used = kept;
      v->w = w;
      v->h = h;
      return true;
    }
  catch (...)
    {
      return false;
    }
}
void
emacs_vt_feed (emacs_vt *v, const unsigned char *p, size_t n)
{
  for (size_t i = 0; i < n; ++i)
    v->byte (p[i]);
}
emacs_vt_info
emacs_vt_state (const emacs_vt *v)
{
  auto &c = (v->alt ? v->alternate : v->primary).cursor;
  return {
    v->w,   v->h,	    c.x,      c.y,	 v->alt ? 0 : v->used,
    v->alt, v->application, v->paste, v->visible
  };
}
const emacs_vt_cell *
emacs_vt_row (const emacs_vt *v, int y, bool dirty)
{
  if (y < 0)
    {
      if (v->alt || y < -v->used)
	return nullptr;
      return v
	->history[(v->head + v->history.size () + y)
		  % v->history.size ()]
	.cells.data ();
    }
  if (y >= v->h)
    return nullptr;
  auto &row = (v->alt ? v->alternate : v->primary).lines[y];
  return dirty && !row.dirty ? nullptr : row.cells.data ();
}
void
emacs_vt_ack (emacs_vt *v)
{
  for (auto &r : v->grid ().lines)
    r.dirty = false;
}
