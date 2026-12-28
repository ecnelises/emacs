// SPDX-License-Identifier: GPL-3.0-or-later
// Native window adapters for scheme/desktop-gui.scm. Buffer positions are
// Unicode scalar offsets. Only payload sizes and UTF-8 strings use bytes.
#pragma once

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <deque>
#include <iterator>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace rev::desktop {
enum EventKind { idle, insert, key, point, scroll, refresh, quit, buffer, open_path, focus_pane,
                 grab_divider, move_divider };
enum PickerAction { cancel_pick, edit_pick, accept_pick, complete_pick, literal_pick,
                    previous_pick, next_pick };

// Labels are supplied by the live Scheme picker on the UI thread.
// Copy at most 260 UTF-8 encoded scalars. No pointer into the Scheme
// heap may escape an invocation or outlive the dialog.
using PickerReader = size_t (*) (size_t, uintptr_t, size_t);

struct PickerLabel
{
  char text[4 * 260 + 1];
  PickerLabel (PickerReader reader, size_t row)
  {
    size_t n = reader ? reader (row, reinterpret_cast<uintptr_t> (text), sizeof text - 1) : 0;
    text[n < sizeof text ? n : 0] = 0;
  }
};

inline std::string
match_count (size_t count, size_t total)
{
  auto caption = std::to_string (std::min (count, total));
  if (total > count) caption += " of " + std::to_string (total);
  return caption + (total == 1 ? " match" : " matches");
}

struct Event
{
  EventKind kind;
  std::string text {};
  int64_t value = 0;
  int64_t flags = 0;
  unsigned repeat = 1;
};

// Accumulate fractional lines per pane. Keep native units until the
// division so small integer wheel deltas still add up to a full turn.
struct Wheel
{
  double pending = 0;

  int64_t take (double delta, int units = 1)
  {
    pending += delta;
    auto steps = int64_t (pending / units);
    pending -= double (steps) * units;
    return steps;
  }
};

struct Input
{
  std::deque<Event> events;
  std::string payload;
  Wheel zoom;
  bool capture_f10 = false;

  void action (const char *name, int flags = 0, unsigned repeat = 1)
  {
    events.push_back ({key, name, 0, flags, repeat});
  }
  bool function_key (unsigned number, bool ctrl, bool shift, unsigned repeat = 1)
  {
    if (number == 10 && !ctrl && !shift && !capture_f10) return false;
    std::string chord = ctrl ? "C-" : "";
    if (shift) chord += "S-";
    chord += 'F';
    chord += std::to_string (number);
    events.push_back ({key, std::move (chord), 0, 0, repeat});
    return true;
  }
  void zoom_by (double delta, int units = 1)
  {
    auto steps = zoom.take (delta, units);
    if (steps) action (steps > 0 ? "s-=" : "s--", 0, unsigned (steps > 0 ? steps : -steps));
  }
  void meta (std::string_view name, bool ctrl, bool shift)
  {
    std::string chord = ctrl ? "C-M-" : "M-";
    if (shift) chord += "S-";
    chord += name;
    events.push_back ({key, std::move (chord)});
  }

  bool control_punctuation (uint32_t code)
  {
    switch (code)
      {
      case '/': case '_': case '.': case ';':
        {
          char chord[] = {'C', '-', char (code), '\0'};
          action (chord);
          return true;
        }
      default: return false;
      }
  }

  bool meta_character (uint32_t code, bool ctrl, bool shift)
  {
    if (code < 33 || code > 126) return false;
    if (ctrl && code == '/') code = '_';
    if ('A' <= code && code <= 'Z') code += 'a' - 'A';
    bool letter = 'a' <= code && code <= 'z';
    if (!ctrl && shift && letter) code -= 'a' - 'A';
    if (!ctrl && code == 'x') action ("commands");
    else
      {
        char ch = char (code);
        meta ({&ch, 1}, ctrl, ctrl && shift && letter);
      }
    return true;
  }

  void mouse_position (size_t offset, int flags)
  {
    Event event {point, {}, int64_t (offset), flags};
    if (flags == 1 && !events.empty () && events.back ().kind == point && events.back ().flags == 1)
      events.back () = std::move (event);
    else events.push_back (std::move (event));
  }

  int take (uint8_t *fields)
  {
    // Deliver one keystroke at a time so selection, electric pairs and
    // keymaps see exactly the same input as separate native messages.
    auto &e = events.front ();
    auto kind = e.kind;
    if (e.repeat > 1) payload = e.text;
    else payload = std::move (e.text);
    int64_t words[] = {int64_t (payload.size ()), e.value, e.flags};
    std::memcpy (fields, words, sizeof words);
    if (e.repeat > 1) --e.repeat;
    else events.pop_front ();
    return kind;
  }

  int copy (uint8_t *out, size_t count) const
  {
    if (count != payload.size ()) return 0;
    if (count) std::memcpy (out, payload.data (), count);
    return 1;
  }

  intptr_t paste (std::string_view text, bool crlf)
  {
    // UTF-8 has no multibyte continuation equal to CR or LF. Preserve
    // bare CR characters while adapting LF and CRLF to the target line.
    payload.clear ();
    payload.reserve (text.size ());
    for (size_t i = 0; i < text.size (); ++i)
      {
        if (text[i] == '\r' && i + 1 < text.size () && text[i + 1] == '\n') continue;
        if (text[i] == '\n' && crlf) payload += '\r';
        payload += text[i];
      }
    return intptr_t (payload.size ());
  }

  int picker_reply (uint8_t *fields, int action, int index, std::string text)
  {
    payload = std::move (text);
    int64_t words[] = {int64_t (payload.size ()), index};
    std::memcpy (fields, words, sizeof words);
    return action;
  }
};

inline constexpr int header_height = 52;

// Hit testing and painting share this layout in logical pixels. Keep the
// selected buffer in view and give it the only close button in the strip.
struct Tabs
{
  struct Tab { unsigned slot; std::string name; bool dirty; };
  struct Item
  {
    const Tab &tab;
    int left, right;
    bool active;
    int direction; // -1 and +1 are links to the previous and next hidden tabs.
  };
  static constexpr int height = 30, close_width = 26;
  std::vector<Tab> entries;
  int current = 0;

  void clear () { entries.clear (); current = 0; }
  void add (unsigned slot, const char *name, bool selected, bool dirty)
  {
    if (selected) current = int (entries.size ());
    entries.push_back ({slot, name, dirty});
  }

  template<class F>
  bool each (int width, F visit) const
  {
    int size = int (entries.size ());
    if (size < 2 || width < 100) return false;
    int margin = size > width / 140 ? 26 : 0;
    int available = width - 2 * margin;
    int count = std::clamp (available / 140, 1, size);
    int first = std::clamp (current - count / 2, 0, size - count);
    int step = std::min (210, available / count);
    if (first) visit (Item {entries[first - 1], 0, margin, false, -1});
    for (int i = first, x = margin; i < first + count; ++i, x += step)
      visit (Item {entries[i], x, x + step, i == current, 0});
    if (first + count < size)
      visit (Item {entries[first + count], width - margin, width, false, 1});
    return true;
  }

  bool click (int x, int y, int width, Input &input) const
  {
    if (y < 0 || y >= height) return false;
    return each (width, [&] (const Item &it) {
      if (x < it.left || x >= it.right) return;
      bool close = it.active && x >= it.right - close_width;
      input.events.push_back ({buffer, {}, it.tab.slot, close});
    });
  }
};

struct Bounds
{
  unsigned id = 0;
  int x = 0, y = header_height, width = 1, height = 1;
  bool contains (double px, double py) const
  {
    return x <= px && px < x + width && y <= py && py < y + height;
  }
};

// A hint on the empty startup scratch buffer. These are the same
// actions as the menu. No text or selection enters the document.
struct Welcome
{
  struct Link { const char *title, *shortcut, *action; };
  static constexpr Link links[] = {
    {"Open a file", "Ctrl+O", "open"},
    {"Run a command", "Alt+X", "commands"},
    {"Workbench", "C-c W", "workbench"},
    {"Project terminal", "C-c t", "terminal"},
    {"Scheme REPL", "C-c z z", "repl"}
  };
  static constexpr int width = 360, heading = 80, step = 38;
  static constexpr int height = heading + step * int (std::size (links));
  int x = 0, y = 0, hover = -1;
  bool visible = false;

  void place (bool empty, const Bounds &box)
  {
    visible = empty && box.width >= width + 36 && box.height >= height + 96;
    x = (box.width - width) / 2;
    y = (box.height - height - 24) / 2;
    if (!visible) hover = -1;
  }

  int hit (double px, double py) const
  {
    py -= header_height + y;
    if (!visible || px < x || px >= x + width || py < heading || py >= height) return -1;
    return (int (py) - heading) / step;
  }

  bool click (double px, double py, Input &input) const
  {
    int i = hit (px, py);
    if (i < 0) return false;
    input.action (links[i].action);
    return true;
  }
};

// (cf panes) owns the split tree and the document markers. Cache only
// the surfaces in this window. A layout change reuses surviving layouts,
// including when the same file is displayed at different positions.
template<class Surface>
struct Panes
{
  struct Divider
  {
    unsigned id = 0;
    bool vertical = false;
    int start = 0, last = 0;
  } divider;
  std::map<unsigned, std::unique_ptr<Surface>> visible;
  Surface *focused = nullptr, *current = nullptr;
  Tabs tabs;
  Welcome welcome;

  Surface *find (unsigned id) const
  {
    auto it = visible.find (id);
    return it == visible.end () ? nullptr : it->second.get ();
  }

  template<class... Args>
  bool arrange (unsigned focus, const uint8_t *rects, size_t count, Args &...args)
  {
    if (!rects || !count || count > 128) return false;
    std::array<Bounds, 128> boxes;
    std::map<unsigned, std::unique_ptr<Surface>> next;
    for (size_t i = 0; i < count; ++i)
      {
        uint32_t r[5];
        std::memcpy (r, rects + i * sizeof r, sizeof r);
        if (!r[0] || next.contains (r[0]) || !r[3] || !r[4]
            || uint64_t (r[1]) + r[3] > 65535 || uint64_t (r[2]) + r[4] > 65535)
          return false;
        boxes[i] = {r[0], int (r[1]), header_height + int (r[2]), int (r[3]), int (r[4])};
        if (find (r[0])) next.emplace (r[0], nullptr);
        else next.emplace (r[0], std::make_unique<Surface> (args...));
      }
    if (!next.contains (focus)) return false;
    for (size_t i = 0; i < count; ++i)
      {
        auto &box = boxes[i];
        auto &s = next.at (box.id);
        if (!s) s = std::move (visible.at (box.id));
        s->box = box;
      }
    visible.swap (next);
    current = focused = find (focus);
    return true;
  }

  Surface *at (double x, double y) const
  {
    for (auto &[id, s] : visible) if (s->box.contains (x, y)) return s.get ();
    return nullptr;
  }

  // Refer to the pane on the right or below, even when its neighbour
  // is itself a split. Scheme knows which branch owns the divider.
  Divider divider_at (double x, double y) const
  {
    if (visible.size () < 2 || y < header_height) return {};
    for (auto &[id, s] : visible)
      {
        auto &b = s->box;
        if (b.x && b.x - 4 <= x && x < b.x + 4 && b.y <= y && y < b.y + b.height)
          return {id, true, int (x)};
        if (b.y > header_height && b.y - 4 <= y && y < b.y + 4 && b.x <= x && x < b.x + b.width)
          return {id, false, int (y)};
      }
    return {};
  }

  bool start_drag (double x, double y, Input &input)
  {
    divider = divider_at (x, y);
    if (!divider.id) return false;
    input.events.push_back ({grab_divider, {}, divider.id, divider.vertical});
    return true;
  }

  void resize_drag (double x, double y, Input &input)
  {
    if (!divider.id) return;
    int delta = int (divider.vertical ? x : y) - divider.start;
    if (std::exchange (divider.last, delta) == delta) return;
    auto &events = input.events;
    if (!events.empty () && events.back ().kind == move_divider)
      events.back ().value = delta;
    else events.push_back ({move_divider, {}, delta});
  }

  void mouse (double x, double y, int flags, bool drag, Input &input)
  {
    if (drag && divider.id) return resize_drag (x, y, input);
    auto *surface = at (x, y);
    if (!surface || (drag && surface != focused)) return;
    if (surface != focused) input.events.push_back ({focus_pane, {}, surface->box.id});
    if (auto pos = surface->hit (x - surface->box.x, y - surface->box.y))
      input.mouse_position (*pos, flags);
  }
};

inline unsigned
dimensions (int width, int height)
{
  return unsigned (std::clamp (height - header_height, 1, 65535)) << 16
    | unsigned (std::clamp (width, 1, 65535));
}

inline std::string_view
bytes (const uint8_t *s, size_t size)
{
  return {size ? reinterpret_cast<const char *> (s) : "", size};
}

enum class Marker { space, nonbreaking, tab, newline };

inline std::optional<Marker>
marker_at (std::string_view text, size_t i, unsigned marks)
{
  if (i < text.size ())
    {
      if ((marks & 2) && text[i] == '\t') return Marker::tab;
      if ((marks & 1) && text[i] == ' ') return Marker::space;
      if ((marks & 1) && text[i] == '\xc2' && i + 1 < text.size () && text[i + 1] == '\xa0')
        return Marker::nonbreaking;
    }
  return {};
}

// Keep UTF-8 input, glyph indices and hit testing intact. Visit only
// actual space and tab characters, counting a scalar once even when it
// takes several UTF-8 bytes or spans two UTF-16 units in DirectWrite.
template<class F>
void each_marker (std::string_view text, size_t scalars, unsigned marks, F emit)
{
  if (marks & 3)
    {
      size_t at = 0;
      for (size_t i = 0; i < text.size (); ++i)
        {
          auto c = static_cast<unsigned char> (text[i]);
          if ((c & 0xc0) == 0x80) continue;
          if (at >= scalars) return;
          if (auto mark = marker_at (text, i, marks)) emit (at, *mark);
          ++at;
        }
    }
  if (marks & 4) emit (scalars, Marker::newline);
}

// Draw inside the original glyph advance. A return mark occupies one
// extra cell of paint at the end of the layout, outside the document.
template<class Line, class Dot>
void draw_marker (Marker mark, float x, float y, float width, float cell, Line line, Dot dot)
{
  if (width < 2) return;
  if (mark == Marker::space || mark == Marker::nonbreaking)
    {
      dot (x + width / 2, y, mark == Marker::nonbreaking);
      return;
    }
  auto left = x + 1, right = x + std::min (width - 1, cell * 1.5f);
  float head = std::min (3.0f, (right - left) / 2);
  if (mark == Marker::newline)
    {
      line (right, y - head * 1.5f, right, y);
      std::swap (left, right);
      head = -head;
    }
  line (left, y, right, y);
  line (right - head, y - head, right, y);
  line (right - head, y + head, right, y);
}

// Only cache the last viewport. The same line may shift in the buffer
// after typing above it. Its shaping depends on the text and relative
// face ranges, not on absolute positions or selection.
struct RowSource
{
  size_t line, from, line_end;
  bool folded;
  unsigned marks = 0;
  unsigned indent = 0; // Virtual spaces, excluded from source offsets.
  unsigned diagnostic = 0; // 1 warning, 2 error. No effect on glyph layout.
  unsigned bar_step = 0; // Leading source indentation in display columns.
  std::string utf8, faces;
  size_t previous = std::string::npos;
  bool reused () const { return previous != std::string::npos; }
};

// Use the same eight-cell stops as the native layouts. Virtual Org
// padding moves the origin but cannot create a bar by itself.
template<class Emit>
void each_indent_bar (const RowSource &row, float origin, float cell,
                      float left, float right, Emit emit)
{
  if (!row.bar_step) return;
  unsigned column = row.indent, next = column + row.bar_step;
  for (char c : row.utf8)
    {
      if (c == ' ') ++column;
      else if (c == '\t') column += 8 - column % 8;
      else break;
      while (column >= next)
        {
          float x = origin + (float (next - row.bar_step) + .5f) * cell;
          if (x >= right) return;
          if (x >= left) emit (x);
          next += row.bar_step;
        }
    }
}

template<class Row>
class RowBatch
{
  std::vector<Row> next;
  size_t cursor = 0;
  bool valid = false;

public:
  void invalidate () { valid = false; }
  void begin () { next.clear (); cursor = 0; }

  Row &prepare (const std::vector<Row> &rows, size_t line, size_t from, size_t end, unsigned flags,
                std::string_view text, const uint8_t *faces, size_t count)
  {
    auto &row = next.emplace_back ();
    row.line = line;
    row.from = from;
    row.line_end = end;
    row.folded = flags & 1;
    row.marks = (flags >> 1) & 7;
    row.indent = (flags >> 4) & 0x3fff;
    row.diagnostic = (flags >> 18) & 3;
    row.bar_step = (flags >> 20) & 31;
    auto ranges = bytes (faces, count * 3 * sizeof (uint32_t));
    if (valid)
      {
        // Both frames arrive in line order, including across folded gaps.
        while (cursor < rows.size () && rows[cursor].line < line) ++cursor;
        if (cursor < rows.size () && rows[cursor].line == line
            && rows[cursor].indent == row.indent
            && rows[cursor].utf8 == text && rows[cursor].faces == ranges)
          {
            row.previous = cursor++;
            return row;
          }
      }
    row.utf8 = text;
    row.faces = ranges;
    return row;
  }

  void publish (std::vector<Row> &rows)
  {
    // Keep the last frame intact until every new layout has succeeded.
    for (auto &row : next)
      if (row.reused ())
        {
          auto &old = rows[row.previous];
          old.from = row.from;
          old.line_end = row.line_end;
          old.folded = row.folded;
          old.marks = row.marks;
          old.diagnostic = row.diagnostic;
          old.bar_step = row.bar_step;
          row = std::move (old);
        }
    rows.swap (next);
    next.clear ();
    valid = true;
  }
};

// The native-order palette and face bits are defined by (cf palette)
// and (cf decorations), and are also consumed by the Cocoa renderer.
struct Palette
{
  std::array<uint32_t, 19> rgb {};

  void set (int theme, const uint8_t *data)
  {
    if (theme && data) std::memcpy (rgb.data (), data, sizeof rgb);
    else rgb = {0x33383e, 0xf7f7f7, 0x245b8f, 0xdce8f3, 0x626b73, 0x707880,
                0xb53330, 0x187548, 0xa64b00, 0x245b8f, 0x175baf};
    if (!rgb[11])
      {
        constexpr uint32_t day[] = {0x175baf, 0x006d69, 0x7041aa, 0x935310,
                                    0xa12a71, 0x337230, 0x4843ae, 0xb53330};
        constexpr uint32_t night[] = {0x83bdff, 0x55d6c7, 0xc2a1ff, 0xf3bc68,
                                      0xf297ce, 0x91d080, 0x9aaaff, 0xff887f};
        std::copy_n (theme == 2 ? night : day, 8, rgb.begin () + 11);
      }
  }
  uint32_t operator[] (size_t index) const { return rgb[index]; }
  unsigned index (uint32_t face) const
  {
    constexpr unsigned syntax[] = {0, 10, 7, 4, 8, 9, 6, 0};
    auto level = face >> 8;
    return level && level <= 8 ? 10 + level : syntax[face & 7];
  }
};

template<class F>
void each_span (const uint8_t *data, size_t count, size_t limit, F apply)
{
  for (size_t i = 0; i < count; ++i)
    {
      uint32_t range[3];
      std::memcpy (range, data + i * sizeof range, sizeof range);
      if (range[0] < range[1] && range[1] <= limit) apply (range[0], range[1], range[2]);
    }
}

// Recompute the reserved ruler on every font or DPI change. A terminal
// has no labels of its own and uses the source pane's digit count.
template<class Unit>
Unit gutter_width (int digits, Unit cell)
{
  return digits > 0 ? std::max (Unit (48), Unit (20) + cell * digits) : Unit (0);
}

inline size_t line_label (int style, size_t line, size_t current)
{
  return style == 2 && line != current ? std::max (line, current) - std::min (line, current) : line + 1;
}
}
