// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-gtk-draw.h"
#include <algorithm>
#include <cmath>

namespace rev::gtk {
namespace {
constexpr int header = desktop::header_height, footer = 28, padding = 5;

void
color (cairo_t *cr, uint32_t rgb, double alpha = 1)
{
  cairo_set_source_rgba (cr, (rgb >> 16) / 255., ((rgb >> 8) & 255) / 255., (rgb & 255) / 255., alpha);
}

void
fill (cairo_t *cr, double x, double y, double w, double h, uint32_t rgb, double alpha = 1)
{
  color (cr, rgb, alpha);
  cairo_rectangle (cr, x, y, w, h);
  cairo_fill (cr);
}

int
cursor_x (PangoLayout *layout, int index)
{
  PangoRectangle pos;
  pango_layout_get_cursor_pos (layout, index, &pos, nullptr);
  return PANGO_PIXELS (pos.x);
}
}

int
Surface::Row::at (size_t pos) const
{
  return offsets[std::clamp (pos, from, end ()) - from];
}

Surface::Surface (GtkWidget *widget) : area (widget), font (pango_font_description_new ())
{
  appearance ("Monospace", 16, 400, 1, 1, 0, 0, nullptr);
}

void
Surface::appearance (const char *family, int size, int weight, int lines, int width_digits, int cursor,
                     int theme, const uint8_t *rgb)
{
  staged.invalidate ();
  digits = width_digits;
  numbers = lines;
  cursor_type = cursor;
  colors.set (theme, rgb);
  // Pango accepts an ordered list. An absent profile font should fall
  // back to a fixed-pitch face, even on a fresh desktop.
  pango_font_description_set_family (font, (std::string (family) + ",Monospace").c_str ());
  pango_font_description_set_weight (font, PangoWeight (weight));
  pango_font_description_set_absolute_size (font, size * PANGO_SCALE);
  int w, h;
  // Keep subpixel advances until the whole tab stop is measured.
  auto sample = layout ("        ");
  pango_layout_get_size (sample.get (), &w, &h);
  baseline = PANGO_PIXELS (pango_layout_get_baseline (sample.get ()));
  tab_stop = std::max (8 * PANGO_SCALE, w);
  cell = PANGO_PIXELS (tab_stop / 8);
  row_height = std::max (size, PANGO_PIXELS_CEIL (h)) + 5;
  offset = 0;
}

int
Surface::gutter () const
{
  return desktop::gutter_width (digits, cell);
}

unsigned
Surface::viewport () const
{
  int lines = std::clamp ((height () - footer - padding) / row_height, 1, 360);
  int cols = std::clamp ((width () - left ()) / cell, 1, 65535);
  return unsigned (lines << 16 | cols);
}

Surface::Layout
Surface::layout (std::string_view text) const
{
  Layout result (gtk_widget_create_pango_layout (area, nullptr));
  pango_layout_set_single_paragraph_mode (result.get (), true);
  pango_layout_set_font_description (result.get (), font);
  auto *tabs = pango_tab_array_new_with_positions (1, false, PANGO_TAB_LEFT, tab_stop);
  pango_layout_set_tabs (result.get (), tabs);
  pango_tab_array_free (tabs);
  pango_layout_set_text (result.get (), text.data (), int (text.size ()));
  return result;
}

void
Surface::add_row (size_t line, size_t from, size_t end, std::string_view text,
                  const uint8_t *faces, size_t count, unsigned flags)
{
  auto &row = staged.prepare (rows, line, from, end, flags, text, faces, count);
  if (row.reused ()) return;
  std::string shown (row.indent, ' ');
  shown.reserve (text.size ());
  for (auto p = text.data (), limit = p + text.size (); p < limit; p = g_utf8_next_char (p))
    {
      row.offsets.push_back (int (shown.size ()));
      auto ch = g_utf8_get_char (p);
      if ((ch < 32 && ch != '\t') || ch == 127)
        {
          char visible[6];
          int n = g_unichar_to_utf8 (ch == 127 ? 0x2421 : 0x2400 + ch, visible);
          shown.append (visible, n);
        }
      else shown.append (p, g_utf8_next_char (p) - p);
    }
  row.offsets.push_back (int (shown.size ()));
  row.layout = layout (shown);
  if (count)
    {
      auto *attrs = pango_attr_list_new ();
      desktop::each_span (faces, count, row.offsets.size () - 1, [&] (auto a, auto b, auto face) {
        auto add = [&] (PangoAttribute *attr) {
          attr->start_index = row.offsets[a];
          attr->end_index = row.offsets[b];
          pango_attr_list_insert (attrs, attr);
        };
        auto index = colors.index (face);
        auto rgb = colors[index];
        auto tint = (face & 16) ? pango_attr_background_new : pango_attr_foreground_new;
        if (index || (face & 16))
          add (tint ((rgb >> 16) * 257, ((rgb >> 8) & 255) * 257, (rgb & 255) * 257));
        if (face & 16) add (pango_attr_background_alpha_new (17695));
        if (face & 8) add (pango_attr_underline_new (PANGO_UNDERLINE_SINGLE));
        if (face & 32) add (pango_attr_weight_new (PANGO_WEIGHT_BOLD));
        if (face & 64) add (pango_attr_style_new (PANGO_STYLE_ITALIC));
        if (face & 128) add (pango_attr_strikethrough_new (true));
      });
      pango_layout_set_attributes (row.layout.get (), attrs);
      pango_attr_list_unref (attrs);
    }
  pango_layout_get_pixel_size (row.layout.get (), &row.width, nullptr);
}

void
Surface::publish ()
{
  staged.publish (rows);
  pan (0);
}

void
Surface::pan (double steps)
{
  int extent = 0;
  for (auto &row : rows) extent = std::max (extent, row.width);
  auto limit = std::max (0, extent - (width () - left () - 24));
  int next = std::clamp (offset + int (std::round (steps * 5 * cell)), 0, limit);
  if (offset != next)
    {
      offset = next;
      gtk_widget_queue_draw (area);
    }
}

std::optional<size_t>
Surface::current () const
{
  for (size_t i = 0; i < rows.size (); ++i)
    if (caret >= rows[i].from && caret <= rows[i].end ()) return i;
  return std::nullopt;
}

Surface::Run
Surface::display (const Row &row, bool active) const
{
  int pos = row.at (caret);
  if (!active || !composing ()) return {row.layout.get (), pos, {}};
  int other = mark >= 0 && size_t (mark) >= row.from && size_t (mark) <= row.end ()
    ? row.at (size_t (mark)) : pos;
  int start = std::min (pos, other);
  std::string text = pango_layout_get_text (row.layout.get ());
  text.replace (start, std::abs (pos - other), preedit);
  auto preview = layout (text);
  auto *attrs = pango_attr_list_new ();
  auto *line = pango_attr_underline_new (PANGO_UNDERLINE_SINGLE);
  line->start_index = start;
  line->end_index = start + preedit.size ();
  pango_attr_list_insert (attrs, line);
  pango_layout_set_attributes (preview.get (), attrs);
  pango_attr_list_unref (attrs);
  return {preview.get (), start + ime_cursor, std::move (preview)};
}

void
Surface::reveal ()
{
  if (auto i = current ())
    {
      auto run = display (rows[*i], true);
      int x = cursor_x (run.layout, run.cursor);
      int room = std::max (1, width () - left () - 24);
      if (x < offset) offset = std::max (0, x - cell * 4);
      if (x > offset + room) offset = x - room + cell;
    }
}

void
Surface::update (size_t pos, int64_t anchor, size_t line, bool follow, bool dirty, const char *title,
                 const char *location, const char *details, const char *status)
{
  caret = pos;
  current_line = line;
  mark = anchor;
  modified = dirty;
  name = title;
  path = location;
  mode = details;
  message = status;
  if (follow) reveal ();
  gtk_widget_queue_draw (area);
}

void
Surface::compose (const char *text, int cursor)
{
  preedit = text;
  int index = std::clamp (cursor, 0, int (g_utf8_strlen (text, -1)));
  ime_cursor = int (g_utf8_offset_to_pointer (text, index) - text);
  reveal ();
  gtk_widget_queue_draw (area);
}

std::optional<GdkRectangle>
Surface::cursor_rect () const
{
  auto i = current ();
  if (!i) return {};
  auto run = display (rows[*i], true);
  int x = left () + cursor_x (run.layout, run.cursor) - offset;
  return GdkRectangle {box.x + std::clamp (x, 0, width ()), box.y + padding + int (*i) * row_height, 2, row_height};
}

std::optional<size_t>
Surface::hit (double x, double y) const
{
  if (y < padding || rows.empty () || y >= height () - footer) return {};
  auto &row = rows[std::min (size_t ((y - padding) / row_height), rows.size () - 1)];
  int index, trailing;
  pango_layout_xy_to_index (row.layout.get (), int ((x - left () + offset) * PANGO_SCALE),
                            0, &index, &trailing);
  if (index < row.offsets.front ()) return row.from;
  auto it = std::lower_bound (row.offsets.begin (), row.offsets.end (), index);
  return std::min (row.end (), row.from + size_t (it - row.offsets.begin ()) + trailing);
}

void
Surface::selection (cairo_t *cr, const Row &row, int y) const
{
  if (mark < 0 || size_t (mark) == caret) return;
  auto a = std::min (caret, size_t (mark)), b = std::max (caret, size_t (mark));
  if (b <= row.from || a > row.end ()) return;
  int start = row.at (a), end = row.at (b), origin = left () - offset;
  if (end > start)
    {
      int *ranges, n;
      pango_layout_line_get_x_ranges (pango_layout_get_line_readonly (row.layout.get (), 0),
                                      start, end, &ranges, &n);
      for (int i = 0; i < 2 * n; i += 2)
        fill (cr, origin + PANGO_PIXELS (ranges[i]), y,
              PANGO_PIXELS (ranges[i + 1] - ranges[i]), row_height, colors[3]);
      g_free (ranges);
    }
  if (b > row.end () && row.line_end == row.end ())
    fill (cr, origin + cursor_x (row.layout.get (), end), y, cell, row_height, colors[3]);
}

void
Surface::draw_marks (cairo_t *cr, const Row &row, int y) const
{
  cairo_set_line_width (cr, 1);
  auto line = [&] (float x, float y, float u, float v) {
    cairo_move_to (cr, x, y);
    cairo_line_to (cr, u, v);
    cairo_stroke (cr);
  };
  auto dot = [&] (float x, float y, bool hollow) {
    cairo_arc (cr, x, y, hollow ? 1.8 : 1.1, 0, 2 * G_PI);
    if (hollow) cairo_stroke (cr);
    else cairo_fill (cr);
  };
  auto *layout = row.layout.get ();
  float origin = left () - offset, middle = y + row_height / 2.f;
  if (row.marks & 3)
    {
      // Walk the shaped line once, even with thousands of spaces.
      std::string_view text (pango_layout_get_text (layout), row.offsets.back ());
      auto *it = pango_layout_get_iter (layout);
      do
        {
          if (pango_layout_iter_get_index (it) < row.offsets.front ()) continue;
          auto kind = desktop::marker_at (text, pango_layout_iter_get_index (it), row.marks);
          if (!kind) continue;
          PangoRectangle pos;
          pango_layout_iter_get_char_extents (it, &pos);
          float x = origin + pos.x / float (PANGO_SCALE), advance = pos.width / float (PANGO_SCALE);
          if (x + advance > left () && x < width ())
            desktop::draw_marker (*kind, x, middle, advance, cell, line, dot);
        }
      while (pango_layout_iter_next_char (it));
      pango_layout_iter_free (it);
    }
  if (row.marks & 4)
    desktop::draw_marker (desktop::Marker::newline, origin + cursor_x (layout, row.offsets.back ()),
                          middle, cell, cell, line, dot);
}

void
Surface::paint (cairo_t *cr, const desktop::Panes<Surface> &panes) const
{
  auto *tabs = panes.focused == this ? &panes.tabs : nullptr;
  bool split = panes.visible.size () > 1;
  auto ink = colors[0], paper = colors[1], accent = colors[2];
  auto active = current ();
  auto muted = ((ink & 0xfcfcfc) >> 2) * 3 + ((paper & 0xfcfcfc) >> 2);
  Layout label (gtk_widget_create_pango_layout (area, nullptr));
  auto draw = [&] (const std::string &s, int x, int y, int width, uint32_t rgb,
                   bool right = false, int size = 12) {
    if (s.empty () || width <= 0) return;
    auto *desc = pango_font_description_from_string (size >= 15 ? "Sans Semi-Bold" : "Sans");
    pango_font_description_set_absolute_size (desc, size * PANGO_SCALE);
    pango_layout_set_font_description (label.get (), desc);
    pango_font_description_free (desc);
    pango_layout_set_single_paragraph_mode (label.get (), true);
    pango_layout_set_ellipsize (label.get (), PANGO_ELLIPSIZE_MIDDLE);
    pango_layout_set_width (label.get (), width * PANGO_SCALE);
    pango_layout_set_alignment (label.get (), right ? PANGO_ALIGN_RIGHT : PANGO_ALIGN_LEFT);
    pango_layout_set_text (label.get (), s.c_str (), -1);
    color (cr, rgb);
    cairo_move_to (cr, x, y);
    pango_cairo_show_layout (cr, label.get ());
  };
  if (tabs)
    {
      int w = gtk_widget_get_allocated_width (area);
      fill (cr, 0, 0, w, header, paper);
      fill (cr, 0, 0, w, header, ink, .045);
      fill (cr, 0, header - 1, w, 1, ink, .14);
      auto dot = [&] (int x, int y) {
        color (cr, accent);
        cairo_arc (cr, x, y, 3, 0, 2 * G_PI);
        cairo_fill (cr);
      };
      bool strip = tabs->each (w, [&] (const desktop::Tabs::Item &it) {
        int a = it.left, b = it.right;
        constexpr int h = desktop::Tabs::height;
        if (it.direction)
          {
            draw (it.direction < 0 ? "‹" : "›", a + 9, 4, 17, accent, false, 15);
            return;
          }
        if (it.active)
          {
            fill (cr, a, 0, b - a, h, paper);
            fill (cr, a, 0, b - a, 2, accent);
            draw ("×", b - 19, 5, 19, muted, false, 15);
          }
        fill (cr, b - 1, 0, 1, h, ink, .14);
        if (it.tab.dirty) dot (a + 13, 15);
        int x = a + (it.tab.dirty ? 22 : 10);
        draw (it.tab.name, x, 5, b - x - (it.active ? desktop::Tabs::close_width : 8),
              it.active ? ink : muted, false, 15);
      });
      if (!strip)
        {
          if (modified) dot (17, path.empty () ? 25 : 18);
          draw (name, modified ? 28 : 16, path.empty () ? 16 : 7, w - 42, ink, false, 15);
        }
      draw (path, 16, 31, w - 32, muted);
    }

  int w = width (), bottom = std::max (0, height () - footer);
  if (box.x) fill (cr, box.x - 1, box.y, 1, height (), muted, .5);
  cairo_save (cr);
  cairo_translate (cr, box.x, box.y);
  cairo_rectangle (cr, 0, 0, w, height ());
  cairo_clip (cr);
  color (cr, paper);
  cairo_paint (cr);
  fill (cr, 0, bottom, w, footer, ink, .045);
  fill (cr, 0, bottom, w, 1, ink, .14);
  if (tabs && split) fill (cr, 0, bottom, w, 2, accent);
  draw (mode, 14, bottom + 6, (message.empty () ? w : w / 2) - 28, ink);
  draw (message, w / 2, bottom + 6, w / 2 - 14, accent, true);
  if (numbers) fill (cr, 0, 0, gutter (), bottom, ink, .045);
  for (size_t i = 0; i < rows.size (); ++i)
    {
      int y = padding + int (i) * row_height;
      if (y >= bottom) break;
      auto &row = rows[i];
      bool here = tabs && active && i == *active;
      if (row.current_entry)
        fill (cr, 0, y, w, std::min (bottom - y, row_height), colors[3], .72);
      else if (here)
        fill (cr, gutter (), y, w - gutter (), std::min (bottom - y, row_height), ink, .045);
      if (numbers && numbers != 3)
        {
          auto color = row.diagnostic ? colors[row.diagnostic == 2 ? 6 : 8] : here ? accent : colors[4];
          if (row.diagnostic && y + 4 < bottom)
            fill (cr, 2, y + 2, 3, std::min (bottom - y, row_height) - 4, color);
          draw (std::to_string (desktop::line_label (numbers, row.line, current_line)),
                0, y + (row_height - 15) / 2, gutter () - 9, color, true);
        }
      bool more = row.width + left () - offset > w || row.end () < row.line_end;
      int hint = y + (row_height - 15) / 2;
      if (offset && row.width) draw ("‹", left () - 11, hint, 11, accent);
      if (more) draw ("›", w - 11, hint, 11, accent);
      cairo_save (cr);
      cairo_rectangle (cr, left (), y, w - left () - (more ? 14 : 0), std::min (row_height, bottom - y));
      cairo_clip (cr);
      if (row.bar_step && (!here || !composing ()))
        desktop::each_indent_bar (row, left () - offset, tab_stop / (8.f * PANGO_SCALE),
                                  left (), w, [&] (float x) {
          fill (cr, std::floor (x), y, 1, row_height, ink, .22);
        });
      if (!here || !composing ()) selection (cr, row, y);
      auto run = display (row, here);
      color (cr, ink);
      // Align the baseline to the primary face. CJK fallback and preedit
      // must not shift the surrounding text vertically.
      cairo_move_to (cr, left () - offset, y + 2 + baseline - PANGO_PIXELS (pango_layout_get_baseline (run.layout)));
      pango_cairo_show_layout (cr, run.layout);
      if (row.marks && (!here || !composing ()))
        {
          color (cr, ink, .5);
          draw_marks (cr, row, y);
        }
      if (row.folded)
        draw ("…", left () - offset + cursor_x (row.layout.get (), row.offsets.back ()) + 4,
              y + (row_height - 15) / 2, 24, accent);
      if (here && gtk_widget_has_focus (area))
        {
          int x = left () - offset + cursor_x (run.layout, run.cursor);
          if (cursor_type == 1) fill (cr, x, y + 2, cell, row_height - 4, accent, .38);
          else if (cursor_type == 2) fill (cr, x, y + row_height - 3, cell, 2, accent);
          else fill (cr, x, y + 2, 1.5, row_height - 4, accent);
        }
      cairo_restore (cr);
    }
  if (auto &start = panes.welcome; tabs && start.visible && !composing ())
    {
      int x = start.x, y = start.y, width = start.width;
      auto *icon = gtk_icon_theme_load_surface (gtk_icon_theme_get_default (), "revemacs", 64,
                                               gtk_widget_get_scale_factor (area), gtk_widget_get_window (area),
                                               GTK_ICON_LOOKUP_FORCE_SIZE, nullptr);
      int offset = icon ? 80 : 10;
      if (icon)
        {
          cairo_set_source_surface (cr, icon, x, y);
          cairo_paint (cr);
          cairo_surface_destroy (icon);
        }
      draw ("Rev Emacs", x + offset, y + 3, width - offset, ink, false, 24);
      draw ("Start typing or choose an action.", x + offset, y + 39, width - offset, muted, false, 13);
      y += start.heading;
      int i = 0;
      for (auto &link : start.links)
        {
          bool over = start.hover == i++;
          if (over) fill (cr, x, y, width, start.step, accent, .1);
          fill (cr, x, y, width, 1, ink, .12);
          draw (link.title, x + 12, y + 10, width - 110, over ? accent : ink, false, 14);
          draw (link.shortcut, x + width - 100, y + 11, 88, accent, true, 13);
          y += start.step;
        }
      fill (cr, x, y, width, 1, ink, .12);
    }
  cairo_restore (cr);
}
}
