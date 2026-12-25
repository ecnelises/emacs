// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "chez-win.h"
#include <d2d1.h>
#include <dwrite.h>
#include <wrl/client.h>
#include <array>
#include <cstdint>
#include <optional>
#include <vector>

namespace rev::win {
class EditorSurface
{
  using Layout = Microsoft::WRL::ComPtr<IDWriteTextLayout>;
  struct Row
  {
    size_t from, line_end;
    std::wstring text;
    std::vector<UINT32> units;
    Layout shape;

    size_t end () const { return from + units.size () - 1; }
    UINT32 at (size_t scalar) const;
    size_t scalar (UINT32 offset) const;
  };
  struct Run { Layout shape; UINT32 cursor, length; };

  Microsoft::WRL::ComPtr<ID2D1Factory> d2d;
  Microsoft::WRL::ComPtr<IDWriteFactory> fonts;
  Microsoft::WRL::ComPtr<ID2D1HwndRenderTarget> target;
  Microsoft::WRL::ComPtr<ID2D1SolidColorBrush> brush;
  Microsoft::WRL::ComPtr<IDWriteTextFormat> font, ui, heading;
  std::vector<Row> rows, staged;
  std::wstring name, path, mode, message, composition;
  std::wstring font_family;
  float font_size = 0;
  float row_height = 24, dpi = 96, offset_x = 0, space_width = 8;
  UINT32 ime_cursor = 0;
  size_t top = 0, total = 1, point = 0;
  int64_t mark = -1;
  bool modified = false, numbers = true;
  std::array<uint32_t, 6> colors {0x33383e, 0xf7f7f7, 0x245b8f, 0xdce8f3, 0x626b73, 0x707880};

  Layout layout (const std::wstring &s) const;
  bool create_target (HWND window);
  void fill (D2D1_RECT_F rect, D2D1_COLOR_F color);
  void label (std::wstring_view s, IDWriteTextFormat *format, D2D1_RECT_F rect,
              D2D1_COLOR_F color, bool right = false);
  float gutter () const;
  float text_left () const { return gutter () + 14; }
  D2D1_SIZE_F dimensions (HWND window) const;
  std::optional<size_t> caret_row () const;
  Run display_run (const Row &row, bool focused) const;
  float text_x (IDWriteTextLayout *shape, UINT32 offset, UINT32 length) const;
  void draw_selection (const Row &row, float y, float width);

public:
  bool initialize ();
  bool appearance (const wchar_t *family, int size, bool line_numbers, int theme, const uint8_t *rgb);
  void resized (HWND window);
  void dpi_changed (HWND window, UINT value);
  std::pair<unsigned, unsigned> viewport (HWND window) const;
  void begin_rows ();
  void add_row (size_t from, size_t end, std::string_view text);
  void publish_rows (size_t first, size_t count);
  void update (HWND window, size_t at, int64_t anchor, bool reveal, bool dirty,
               std::wstring title, std::wstring location, std::wstring details, std::wstring status);
  void set_composition (HWND window, std::wstring text, UINT32 cursor);
  void paint (HWND window);
  std::optional<size_t> hit (HWND window, POINT p) const;
  std::optional<RECT> caret (HWND window) const;
};
}
