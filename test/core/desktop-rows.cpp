// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-desktop.h"
#include <cstdlib>

namespace {
struct Row : rev::desktop::RowSource
{
  // Model a non-copyable native text layout.
  std::unique_ptr<int> layout;
};

void
check (bool value)
{
  if (!value) std::abort ();
}
}

int
main ()
{
  rev::desktop::Palette palette;
  palette.set (0, nullptr);
  check (palette.index (0x820) == 18 && palette.index (0x900) == 19);
  check (palette.index (0xa00) == 20 && palette.index (0xb00) == 21);
  check (palette.index (0xc80) == 22 && palette.index (0xd00) == 0);
  using rev::desktop::match_count;
  using rev::desktop::PickerLabel;
  check (match_count (0, 0) == "0 matches" && match_count (1, 1) == "1 match");
  check (match_count (24, 100000) == "24 of 100000 matches");
  auto read = [] (size_t row, uintptr_t dest, size_t available) {
    if (!row) return available + 1;
    std::memset (reinterpret_cast<void *> (dest), 'x', available);
    return available;
  };
  check (!PickerLabel (read, 0).text[0] && !PickerLabel (nullptr, 1).text[0]);
  check (std::strlen (PickerLabel (read, 1).text) == 4 * 260);
  using rev::desktop::Marker;
  using rev::desktop::gutter_width;
  check (gutter_width (0, 12) == 0 && gutter_width (2, 8) == 48);
  check (gutter_width (6, 8) == 68 && gutter_width (6, 12) == 92);
  check (gutter_width (6, 9.25f) == 75.5f);
  std::vector<std::pair<size_t, Marker>> marks;
  auto visit = [&] (size_t k, Marker kind) { marks.emplace_back (k, kind); };
  rev::desktop::each_marker ("中 😀\tq\u00a0", 6, 7, visit);
  check (marks == decltype (marks) {{1, Marker::space}, {3, Marker::tab},
                                    {5, Marker::nonbreaking}, {6, Marker::newline}});
  marks.clear ();
  rev::desktop::each_marker ("a\t b", 4, 2, visit);
  check (marks == decltype (marks) {{1, Marker::tab}});
  marks.clear ();
  rev::desktop::each_marker ("", 0, 4, visit);
  check (marks == decltype (marks) {{0, Marker::newline}});
  rev::desktop::RowSource guide {};
  guide.utf8 = "  \t    变量  \t";
  guide.bar_step = 4;
  std::vector<float> bars;
  auto bar = [&] (float x) { bars.push_back (x); };
  rev::desktop::each_indent_bar (guide, 10, 9.5f, 10, 180, bar);
  check (bars == std::vector<float> {14.75f, 52.75f, 90.75f});
  bars.clear ();
  // Moving horizontally changes only the visible coordinates.
  rev::desktop::each_indent_bar (guide, -30, 10, 10, 55, bar);
  check (bars == std::vector<float> {15});
  bars.clear ();
  guide.indent = 3;
  guide.utf8 = "  abc";
  rev::desktop::each_indent_bar (guide, 10, 10, 10, 200, bar);
  check (bars.empty ());
  guide.indent = 0;
  guide.utf8 = "\t";
  guide.bar_step = 3;
  rev::desktop::each_indent_bar (guide, 0, 10, 0, 200, bar);
  check (bars == std::vector<float> {5, 35});
  int lines = 0, dots = 0;
  auto line = [&] (float x, float y, float u, float v) {
    check (x >= 0 && x <= 10 && u >= 0 && u <= 10 && y >= 0 && v >= 0);
    ++lines;
  };
  auto dot = [&] (float x, float y, bool hollow) {
    check (x == 5 && y == 8 && hollow == (dots == 1));
    ++dots;
  };
  for (auto mark : {Marker::tab, Marker::newline, Marker::space, Marker::nonbreaking})
    rev::desktop::draw_marker (mark, 0, 8, 10, 10, line, dot);
  check (lines == 7 && dots == 2);
  rev::desktop::Input input;
  check (input.meta_character ('\\', true, false));
  check (input.meta_character ('/', true, false));
  check (input.meta_character ('w', false, false));
  check (input.control_punctuation (';'));
  check (input.control_punctuation ('.'));
  check (!input.control_punctuation ('x'));
  input.action ("left", 0, 2);
  rev::desktop::Wheel first, second;
  check (first.take (60 * 3, 120) == 1);
  input.zoom_by (60, 120);
  check (second.take (-60 * 3, 120) == -1);
  check (first.take (60 * 3, 120) == 2);
  check (second.take (-60 * 3, 120) == -2);
  input.zoom_by (180, 120);
  input.zoom_by (-0.75);
  input.zoom_by (-0.25);
  for (int i = 0; i < 119; ++i) check (first.take (1, 120) == 0);
  check (first.take (1, 120) == 1);
  for (auto chord : {"C-M-\\", "C-M-_", "M-w", "C-;", "C-.", "left", "left", "s-=", "s-=", "s--"})
    {
      uint8_t fields[24];
      check (!input.events.empty () && input.take (fields) == rev::desktop::key);
      check (input.payload == chord);
    }
  check (input.events.empty ());

  check (input.function_key (3, false, false));
  check (input.function_key (11, false, true));
  check (input.function_key (12, true, true));
  check (!input.function_key (10, false, false));
  input.capture_f10 = true;
  check (input.function_key (10, false, false, 2));
  for (auto chord : {"F3", "S-F11", "C-S-F12", "F10", "F10"})
    {
      uint8_t fields[24];
      check (input.take (fields) == rev::desktop::key && input.payload == chord);
    }
  check (input.events.empty ());

  rev::desktop::RowBatch<Row> batch;
  std::vector<Row> visible;
  int layouts = 0;
  auto add = [&] (size_t line, size_t from, std::string_view text, int face, unsigned flags = 0) {
    uint32_t span[] = {0, 1, uint32_t (face)};
    auto &row = batch.prepare (visible, line, from, from + 10, flags, text,
                               reinterpret_cast<const uint8_t *> (span), 1);
    if (!row.reused ()) row.layout = std::make_unique<int> (++layouts);
  };
  batch.begin ();
  add (0, 0, "a", 7);
  add (1, 11, "汉字", 2);
  add (7, 77, "style", 1);
  add (8, 88, "old", 3);
  batch.publish (visible);
  check (layouts == 4);

  // Simulate an interrupted redraw. Reading the old frame is still safe.
  batch.begin ();
  add (1, 12, "汉字", 2);
  check (*visible[1].layout == 2 && visible[1].from == 11);
  batch.begin ();
  add (1, 13, "汉字", 2, (16 << 20) | (2 << 18) | 7);
  add (7, 79, "style", 5);
  add (8, 90, "new", 3);
  add (9, 101, "new", 3);
  batch.publish (visible);
  check (layouts == 7 && visible.size () == 4);
  check (*visible[0].layout == 2 && visible[0].from == 13 && visible[0].line_end == 23 && visible[0].folded);
  check (visible[0].marks == 3 && visible[0].diagnostic == 2 && visible[0].indent == 0);
  check (visible[0].bar_step == 16);
  check (*visible[1].layout == 5 && *visible[2].layout == 6 && *visible[3].layout == 7);

  batch.begin ();
  add (0, 0, "before", 1);
  add (1, 10, "汉字", 2);
  batch.publish (visible);
  check (layouts == 8 && *visible[1].layout == 2 && !visible[1].folded && !visible[1].marks);
  check (!visible[1].diagnostic && !visible[1].bar_step);
  // A font or palette change must invalidate even an exact match.
  batch.invalidate ();
  batch.begin ();
  add (1, 10, "汉字", 2);
  batch.publish (visible);
  check (layouts == 9 && *visible[0].layout == 9);
  batch.begin ();
  add (1, 10, "汉字", 2, (1 << 18) | (4 << 4) | 6);
  batch.publish (visible);
  check (layouts == 10 && visible[0].indent == 4 && visible[0].marks == 3);
  check (visible[0].diagnostic == 1);
  batch.begin ();
  batch.publish (visible);
  check (visible.empty ());
}
