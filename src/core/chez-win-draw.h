// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "chez-win.h"
#include "chez-desktop.h"
#include <d2d1.h>
#include <dwrite.h>
#include <wrl/client.h>
#include <array>
#include <cstdint>
#include <optional>
#include <vector>

namespace rev::win {
class EditorSurface;

// One Direct2D device per native window. Each pane has its own font,
// glyph layouts, selections and horizontal scroll position.
class Canvas : public desktop::Panes<EditorSurface>
{
  friend class EditorSurface;
  friend struct CanvasProbe;
  Microsoft::WRL::ComPtr<ID2D1Factory> d2d;
  Microsoft::WRL::ComPtr<IDWriteFactory> fonts;
  Microsoft::WRL::ComPtr<ID2D1HwndRenderTarget> target;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> ui, heading, title, action;
  Microsoft::WRL::ComPtr<ID2D1Bitmap> logo;
  float dpi = 96;
  bool create_target (HWND window);
  void load_logo ();

public:
  bool initialize ();
  std::string font_families () const;
  float logical (LONG value) const { return float (value) * 96 / dpi; }
  D2D1_SIZE_F dimensions (HWND window) const;
  void resized (HWND window);
  void dpi_changed (HWND window, UINT value);
  void paint (HWND window);
};

class EditorSurface
{
  friend class Canvas;
  using Layout = Microsoft::WRL::ComPtr<IDWriteTextLayout>;
  struct Span { DWRITE_TEXT_RANGE range; unsigned color; bool background; };
  struct Row : desktop::RowSource
  {
    std::wstring text;
    std::vector<UINT32> units;
    std::vector<Span> spans;
    Layout shape;
    bool decorated = false;
    float width = 0;

    size_t end () const { return from + units.size () - 1; }
    UINT32 at (size_t scalar) const;
    size_t scalar (UINT32 offset) const;
  };
  struct Run { Layout shape; UINT32 cursor, length; };
  // Valid only for the current batch of rows on this render target.
  struct CaretFrame
  {
    size_t row, line;
    float scroll;
    int x, y, width, height;
    bool operator== (const CaretFrame &) const = default;
  };
  std::optional<CaretFrame> painted;

  Canvas &canvas;
  std::array<Microsoft::WRL::ComPtr<ID2D1SolidColorBrush>, desktop::Palette::count> inks;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> font;
  std::vector<Row> rows;
  desktop::RowBatch<Row> staged;
  std::wstring name, path, mode, message, composition;
  std::wstring font_family;
  float font_size = 0;
  float row_height = 24, offset_x = 0, space_width = 8;
  UINT32 ime_cursor = 0;
  size_t point = 0, current_line = 0;
  int64_t mark = -1;
  int numbers = 0, digits = 0, cursor_type = 0;
  bool modified = false;
  desktop::Palette colors;

  Layout layout (const std::wstring &s) const;
  void paint_header (float width);
  void paint_welcome ();
  void paint_pane (HWND window, bool selected, bool caret_only);
  void decorate (Row &row);
  void fill (D2D1_RECT_F rect, D2D1_COLOR_F color);
  void label (std::wstring_view s, IDWriteTextFormat *format, D2D1_RECT_F rect,
              D2D1_COLOR_F color, bool right = false);
  float gutter () const;
  float text_left () const { return gutter () + 14; }
  std::optional<size_t> caret_row () const;
  Run display_run (const Row &row, bool focused) const;
  float text_x (IDWriteTextLayout *shape, UINT32 offset, UINT32 length) const;
  void reveal_caret ();
  void draw_range (const Row &row, UINT32 start, UINT32 end, float y, D2D1_COLOR_F color);
  void draw_selection (const Row &row, float y, float width);
  void draw_marks (const Row &row, float y);

public:
  desktop::Bounds box;
  desktop::Wheel wheel;
  explicit EditorSurface (Canvas &owner) : canvas (owner) {}
  bool appearance (const wchar_t *family, int size, int weight, int line_numbers, int width_digits, int cursor,
                   int theme, const uint8_t *rgb);
  unsigned viewport () const;
  void begin_rows ();
  void add_row (size_t line, size_t from, size_t end, std::string_view text,
                const uint8_t *faces, size_t count, unsigned flags);
  void publish_rows ();
  void pan (float columns);
  void update (HWND window, size_t at, int64_t anchor, size_t line, bool reveal, bool dirty,
               std::wstring title, std::wstring location, std::wstring details, std::wstring status);
  void set_composition (HWND window, std::wstring text, UINT32 cursor);
  std::optional<size_t> hit (double x, double y) const;
  std::optional<RECT> caret () const;
};
}
