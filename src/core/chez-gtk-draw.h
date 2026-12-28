// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "chez-desktop.h"
#include <gtk/gtk.h>
#include <memory>
#include <optional>
#include <vector>

namespace rev::gtk {
// Shape only the visible rows. Native layout indices are UTF-8 byte
// offsets, while Scheme, selection and hit testing use scalar offsets.
class Surface
{
  struct Release { void operator() (PangoLayout *p) const { g_object_unref (p); } };
  using Layout = std::unique_ptr<PangoLayout, Release>;
  struct Row : desktop::RowSource
  {
    std::vector<int> offsets;
    Layout layout;
    int width = 0;
    size_t end () const { return from + offsets.size () - 1; }
    int at (size_t pos) const;
  };
  struct Run
  {
    PangoLayout *layout;
    int cursor;
    Layout composed;
  };

  GtkWidget *area;
  PangoFontDescription *font;
  std::vector<Row> rows;
  desktop::RowBatch<Row> staged;
  std::string name, path, mode, message, preedit;
  size_t total = 1, caret = 0, current_line = 0;
  int64_t mark = -1;
  int ime_cursor = 0, row_height = 24, baseline = 16, cell = 10, offset = 0;
  int tab_stop = 80 * PANGO_SCALE;
  int numbers = 0, cursor_type = 0;
  int reserved_gutter = 0;
  bool modified = false;
  desktop::Palette colors;

  int width () const { return box.width; }
  int height () const { return box.height; }
  int gutter () const;
  int left () const { return 14 + gutter (); }
  Layout layout (std::string_view text) const;
  Run display (const Row &row, bool active) const;
  std::optional<size_t> current () const;
  void reveal ();
  void selection (cairo_t *cr, const Row &row, int y) const;
  void draw_marks (cairo_t *cr, const Row &row, int y) const;

public:
  desktop::Bounds box;
  desktop::Wheel wheel;
  explicit Surface (GtkWidget *widget);
  ~Surface () { pango_font_description_free (font); }
  Surface (const Surface &) = delete;
  Surface &operator= (const Surface &) = delete;
  unsigned viewport () const;
  void appearance (const char *family, int size, int weight, int lines, int cursor,
                   int theme, const uint8_t *rgb);
  void begin_rows () { staged.begin (); }
  void add_row (size_t line, size_t from, size_t end, std::string_view text,
                const uint8_t *faces, size_t count, unsigned flags);
  void publish (size_t count);
  void update (size_t pos, int64_t anchor, size_t line, bool follow, bool dirty, const char *title,
               const char *location, const char *details, const char *status);
  void compose (const char *text, int cursor);
  void pan (double steps);
  bool composing () const { return !preedit.empty (); }
  std::optional<GdkRectangle> cursor_rect () const;
  std::optional<size_t> hit (double x, double y) const;
  void paint (cairo_t *cr, const desktop::Panes<Surface> &panes) const;
};
}
