// SPDX-License-Identifier: GPL-3.0-or-later
#include "vt.h"
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "ttyemoji.h"

namespace
{
struct Range
{
  unsigned first, last;
};
#include "vt-widths.inc"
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
  // Number of columns joined to the following row.  A wide glyph
  // may leave the last column unused before wrapping.
  int wrap = 0;
  int extent () const
  {
    int n = cells.size ();
    while (n && cells[n - 1].width && !cells[n - 1].count
	   && !cells[n - 1].style)
      --n;
    return n;
  }
  explicit Row (int cols) : cells (cols, blank) {}
  void clear ()
  {
    wrap = 0;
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
  int origin = 0, shift = 0;
  int slot (int y) const
  {
    int i = y + origin;
    return i < int (lines.size ()) ? i : i - int (lines.size ());
  }
  Row &at (int y) { return lines[slot (y)]; }
  const Row &at (int y) const { return lines[slot (y)]; }
  Grid (int w, int h) : bottom (h - 1), lines (h, Row (w)) {}
  void reset ()
  {
    origin = shift = 0;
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
  int head = 0, used = 0, offset = 0;
  uint64_t discarded = 0;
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
  int mouse = 0;
  bool sgr_mouse = false;
  bool graphics[2] = {}, shifted = false;
  int designate = -1;
  // Only fixed protocol responses and numeric coordinates go back
  // to the PTY.  A flood cannot grow the response queue.
  char replies[1024];
  size_t reply_size = 0;
  void reply (const char *format, int y, int x)
  {
    size_t left = sizeof replies - reply_size;
    int n = std::snprintf (replies + reply_size, left, format, y, x);
    if (n > 0 && size_t (n) < left)
      reply_size += n;
  }
  unsigned scalar = 0, minimum = 0;
  int pending = 0;

  emacs_vt (int cols, int rows)
      : w (cols), h (rows), primary (w, h), alternate (w, h),
	history (std::min (512, 65536 / w), Row (w))
  {
  }
  Grid &grid () { return alt ? alternate : primary; }
  const Row &row (int y, bool primary_only = false) const
  {
    if (y < 0)
      return history[(head + history.size () + y) % history.size ()];
    return (alt && !primary_only ? alternate : primary).at (y);
  }
  void scroll (int top, int bottom, int n)
  {
    auto &g = grid ();
    int count = std::min (std::abs (n), bottom - top + 1);
    if (!top && bottom == h - 1)
      {
	// Dirty bits travel with their rows.  Only the newly exposed
	// rows need repainting, even if the direction reverses.
	for (int k = 0; k < count; ++k)
	  {
	    if (n > 0 && !alt)
	      {
		std::swap (g.at (0), history[head]);
		head = (head + 1) % history.size ();
		if (used == int (history.size ()))
		  ++discarded;
		else
		  ++used;
		// Pin the first visible line until the ring evicts it.
		if (offset)
		  offset = std::min (used, offset + 1);
	      }
	    g.origin = g.slot (n > 0 ? 1 : h - 1);
	    g.at (n > 0 ? h - 1 : 0).clear ();
	  }
	g.shift += n > 0 ? count : -count;
	// No original row remains after a full screen of net motion.
	if (std::abs (g.shift) >= h)
	  g.shift = 0;
	return;
      }
    // Partial regions do not move the viewport or enter scrollback.
    if (n > 0)
      for (int i = top; i <= bottom - count; ++i)
	std::swap (g.at (i), g.at (i + count));
    if (n < 0)
      for (int i = bottom; i >= top + count; --i)
	std::swap (g.at (i), g.at (i - count));
    for (int i = 0; i < count; ++i)
      g.at (n > 0 ? bottom - i : top + i).clear ();
    for (int i = top; i <= bottom; ++i)
      g.at (i).dirty = true;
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
    auto &r = grid ().at (y);
    if (start && !r.cells[start].width)
      --start;
    if (end < w && !r.cells[end].width)
      ++end;
    if (end >= r.wrap)
      r.wrap = 0;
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
    int width = emacs_vt_scalar_width (ch);
    auto &r = g.at (c.y);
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
	    r.wrap = c.wrap ? w : c.x;
	    c.x = 0;
	    index (1);
	  }
	else if (c.x + width > w)
	  return;
      }
    erase (c.y, c.x, c.x + width);
    auto &cells = g.at (c.y).cells;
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
    if (final == 'n' && !last)
      {
	if (args[0] == 6)
	  reply (priv ? "\033[?%d;%dR" : "\033[%d;%dR", c.y + 1,
		 c.x + 1);
	else if (!priv && args[0] == 5)
	  reply ("\033[0n", 0, 0);
	return;
      }
    if (!priv && !last && !args[0] && final == 'c')
      {
	reply ("\033[?1;0c", 0, 0);
	return;
      }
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
	    case 1000:
	    case 1002:
	      if (on || mouse == args[i])
		mouse = on ? args[i] : 0;
	      break;
	    case 1006:
	      sgr_mouse = on;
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
	      grid ().shift = 0;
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
    auto &row = g.at (c.y);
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
	  row.wrap = 0;
	  row.repair ();
	  break;
	}
      case 'X':
	erase (c.y, c.x, c.x + count);
	break;
      case 'J':
      case 'K':
	if (final == 'J' && args[0] == 3 && !alt)
	  {
	    discarded += used;
	    head = used = offset = 0;
	  }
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
	  case 14:
	    shifted = true;
	    break;
	  case 15:
	    shifted = false;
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
	    designate = b == ')';
	    state = charset;
	    break;
	  case 'Z':
	    reply ("\033[?1;0c", 0, 0);
	    break;
	  case '#':
	  case '%':
	    designate = -1;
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
	    graphics[0] = graphics[1] = shifted = false;
	    mouse = 0;
	    alt = paste = application = sgr_mouse = false;
	    visible = autowrap = true;
	    discarded += used + h;
	    head = used = offset = 0;
	    break;
	  }
	return;
      }
    if (state == charset)
      {
	if (designate >= 0)
	  graphics[designate] = b == '0';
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
      {
	static constexpr char32_t drawing[]
	  = U"◆▒␉␌␍␊°±␤␋┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·";
	static_assert (std::size (drawing) == 32);
	put (graphics[shifted] && b >= 96 ? drawing[b - 96] : b);
      }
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
	    copy (dst.lines[i], src.at (i + offset));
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
      resize_grid (a, v->alternate);
      // Repack primary rows and scrollback together.  Write directly
      // into the replacement grid and ring, bounding memory even when
      // a very wide grid is reduced to two columns.
      const int capacity = int (hist.size ()) + h;
      auto output = [&] (int i) -> Row &
	{
	  i %= capacity;
	  return i < h ? p.lines[i] : hist[i - h];
	};
      int line = 0, col = 0, anchor = 0;
      auto advance = [&] (bool soft)
	{
	  output (line).wrap = soft ? col : 0;
	  output (++line).clear ();
	  col = 0;
	};
      const auto &old = v->primary;
      p.cursor = old.cursor;
      p.saved = old.saved;
      p.saved.x = std::min (w - 1, p.saved.x);
      auto mark = [&] (Cursor &c, int x)
	{
	  c.y = line;
	  c.x = std::min (x, w - 1);
	  c.wrap = x == w && v->autowrap;
	};
      int last = v->h - 1;
      while (last > old.cursor.y && !old.at (last).extent ()
	     && !old.at (last - 1).wrap)
	--last;
      for (int y = -v->used; y <= last; ++y)
	{
	  const Row &src = v->row (y, true);
	  int end = src.wrap ? src.wrap : src.extent ();
	  if (y == -v->offset)
	    anchor = line;
	  if (y == old.cursor.y)
	    end
	      = std::max (end, old.cursor.x + int (old.cursor.wrap));
	  for (int x = 0; x < end;)
	    {
	      const Cell &cell = src.cells[x];
	      int width = std::max (1, int (cell.width));
	      if (col + width > w)
		{
		  if ((y > old.cursor.y
		       || (y == old.cursor.y && x > old.cursor.x))
		      && line >= p.cursor.y + h - 1)
		    break;
		  advance (true);
		}
	      if (!x && y == -v->offset)
		anchor = line;
	      auto place = [&] (Cursor &dst, const Cursor &from)
		{
		  if (from.y == y && from.x >= x
		      && from.x < x + width)
		    mark (dst, col + from.x - x + int (from.wrap));
		};
	      place (p.cursor, old.cursor);
	      place (p.saved, old.saved);
	      std::copy_n (src.cells.begin () + x, width,
			   output (line).cells.begin () + col);
	      col += width;
	      x += width;
	    }
	  if (y == old.cursor.y && old.cursor.x >= end)
	    mark (p.cursor, col);
	  if (y == old.saved.y && old.saved.x >= end)
	    mark (p.saved, std::min (w - 1, col + old.saved.x - end));
	  if (y == last
	      || (y >= old.cursor.y && line >= p.cursor.y + h - 1))
	    break;
	  if (!src.wrap)
	    advance (false);
	}
      // Rotate the ring into history followed by visible rows.  The
      // cursor takes precedence over offscreen content below it.
      int top = std::clamp (line + 1 - h, 0, p.cursor.y);
      int kept = std::min (top, int (hist.size ()));
      std::vector<Row> ordered;
      ordered.reserve (kept + h);
      for (int i = top - kept; i < top + h; ++i)
	{
	  if (i > line)
	    output (i).clear ();
	  ordered.push_back (std::move (output (i)));
	}
      for (int i = 0; i < kept; ++i)
	hist[i] = std::move (ordered[i]);
      for (int i = 0; i < h; ++i)
	p.lines[i] = std::move (ordered[kept + i]);
      // Restore blank slots moved out of the unused part of the ring.
      for (auto &r : hist)
	if (r.cells.empty ())
	  r = Row (w);
      p.cursor.y -= top;
      p.saved.y = std::clamp (p.saved.y - top, 0, h - 1);
      v->primary = std::move (p);
      v->alternate = std::move (a);
      v->history = std::move (hist);
      v->head = kept % v->history.size ();
      v->used = kept;
      if (v->offset)
	v->offset = std::clamp (top - anchor, 0, kept);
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
  int offset = v->alt ? 0 : v->offset;
  return { v->w,
	   v->h,
	   c.x,
	   c.y,
	   v->alt ? 0 : v->used,
	   v->alt,
	   v->application,
	   v->paste,
	   v->visible && !offset,
	   offset ? 0 : (v->alt ? v->alternate : v->primary).shift,
	   v->mouse,
	   v->sgr_mouse,
	   offset,
	   v->discarded };
}
int
emacs_vt_scroll_view (emacs_vt *v, int lines)
{
  if (v->alt)
    return -1;
  // Clip the delta before adding so even INT_MIN/INT_MAX are valid.
  v->offset = lines ? v->offset + std::clamp (lines, -v->offset,
					      v->used - v->offset) : 0;
  return v->offset;
}
const emacs_vt_cell *
emacs_vt_row (const emacs_vt *v, int y, bool dirty)
{
  if (y < -(v->alt ? 0 : v->used) || y >= v->h)
    return nullptr;
  auto &row = v->row (y);
  return dirty && !row.dirty ? nullptr : row.cells.data ();
}
int
emacs_vt_wrap (const emacs_vt *v, int y)
{
  if (y < -(v->alt ? 0 : v->used) || y >= v->h)
    return 0;
  return v->row (y).wrap;
}
size_t
emacs_vt_copy (const emacs_vt *v, int first, int end, uint32_t *out, size_t capacity)
{
  int history = v->alt ? 0 : v->used;
  if (first < 0 || first >= end || end > (history + v->h) * v->w)
    return 0;
  size_t count = 0;
  auto put = [&] (unsigned c) {
    if (out && count < capacity)
      out[count] = c;
    ++count;
  };
  for (int line = first / v->w; line <= (end - 1) / v->w; ++line)
    {
      const auto &row = v->row (line - history);
      int a = std::max (0, first - line * v->w);
      int b = std::min (end - line * v->w, row.wrap ? row.wrap : v->w);
      if (a && !row.cells[a].width)
        --a;
      // Trim empty grid padding, retaining spaces emitted by the child.
      while (b > a && row.cells[b - 1].width && !row.cells[b - 1].count)
        --b;
      for (int x = a; x < b; ++x)
        {
          const auto &c = row.cells[x];
          if (!c.width) continue;
          if (!c.count) put (' ');
          for (int k = 0; k < c.count; ++k)
            put (c.text[k]);
        }
      if (!row.wrap && (line + 1) * v->w < end)
        put ('\n');
    }
  return count;
}
void
emacs_vt_ack (emacs_vt *v)
{
  v->grid ().shift = 0;
  for (auto &r : v->grid ().lines)
    r.dirty = false;
}

size_t
emacs_vt_take_replies (emacs_vt *v, const char **bytes)
{
  *bytes = v->replies;
  size_t n = v->reply_size;
  v->reply_size = 0;
  return n;
}

int
emacs_vt_scalar_width (unsigned ch)
{
  return ch < 0x300 ? 1 : zero.contains (ch) ? 0 : wide.contains (ch) ? 2 : 1;
}
