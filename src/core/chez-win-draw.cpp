// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win-draw.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace rev::win {
namespace {
constexpr float header = 52, footer = 27, top_padding = 5;

D2D1_COLOR_F
blend (D2D1_COLOR_F a, D2D1_COLOR_F b, float opacity)
{
  return {a.r + (b.r - a.r) * opacity, a.g + (b.g - a.g) * opacity,
          a.b + (b.b - a.b) * opacity, 1};
}
}

UINT32
EditorSurface::Row::at (size_t scalar) const
{
  return units[std::clamp (scalar, from, end ()) - from];
}

size_t
EditorSurface::Row::scalar (UINT32 offset) const
{
  return from + size_t (std::upper_bound (units.begin (), units.end (), offset) - units.begin () - 1);
}

bool
EditorSurface::initialize ()
{
  if (FAILED (D2D1CreateFactory (D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d.GetAddressOf ()))
      || FAILED (DWriteCreateFactory (DWRITE_FACTORY_TYPE_SHARED, __uuidof (IDWriteFactory),
                                      reinterpret_cast<IUnknown **> (fonts.GetAddressOf ()))))
    return false;
  auto create = [this] (auto &format, float size, DWRITE_FONT_WEIGHT weight) {
    return SUCCEEDED (fonts->CreateTextFormat (L"Segoe UI", nullptr, weight, DWRITE_FONT_STYLE_NORMAL,
                                               DWRITE_FONT_STRETCH_NORMAL, size, L"", format.GetAddressOf ()));
  };
  return create (ui, 12, DWRITE_FONT_WEIGHT_NORMAL)
    && create (heading, 15, DWRITE_FONT_WEIGHT_SEMI_BOLD)
    && appearance (L"Consolas", 16, true, 0, nullptr);
}

bool
EditorSurface::appearance (const wchar_t *family, int size, bool line_numbers, int theme, const uint8_t *rgb)
{
  numbers = line_numbers;
  if (theme && rgb)
    std::memcpy (colors.data (), rgb, sizeof colors);
  else
    colors = {0x33383e, 0xf7f7f7, 0x245b8f, 0xdce8f3, 0x626b73, 0x707880};
  if (font && font_size == size && font_family == family) return true;
  Microsoft::WRL::ComPtr<IDWriteFontCollection> installed;
  BOOL exists = FALSE;
  UINT32 index;
  if (SUCCEEDED (fonts->GetSystemFontCollection (installed.GetAddressOf ())))
    installed->FindFamilyName (family, &index, &exists);
  Microsoft::WRL::ComPtr<IDWriteTextFormat> next;
  if (FAILED (fonts->CreateTextFormat (exists ? family : L"Consolas", nullptr, DWRITE_FONT_WEIGHT_NORMAL,
                                      DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, float (size),
                                      L"", next.GetAddressOf ())))
    return false;
  next->SetWordWrapping (DWRITE_WORD_WRAPPING_NO_WRAP);
  font = std::move (next);
  font_family = family;
  font_size = float (size);
  DWRITE_TEXT_METRICS metrics {};
  auto sample = layout (L"0000");
  if (sample && SUCCEEDED (sample->GetMetrics (&metrics)))
    {
      space_width = std::max (1.0f, metrics.width / 4);
      row_height = std::ceil (metrics.height + 5);
    }
  font->SetIncrementalTabStop (space_width * 4);
  offset_x = 0;
  for (auto &row : rows) row.shape = layout (row.text);
  return true;
}

EditorSurface::Layout
EditorSurface::layout (const std::wstring &s) const
{
  Layout shape;
  fonts->CreateTextLayout (s.data (), UINT32 (s.size ()), font.Get (),
                           1000000, row_height, shape.GetAddressOf ());
  return shape;
}

D2D1_SIZE_F
EditorSurface::dimensions (HWND window) const
{
  RECT rect {};
  GetClientRect (window, &rect);
  return {float (rect.right) * 96 / dpi, float (rect.bottom) * 96 / dpi};
}

std::pair<unsigned, unsigned>
EditorSurface::viewport (HWND window) const
{
  auto dims = dimensions (window);
  return {unsigned (std::clamp (int ((dims.height - header - footer - top_padding) / row_height), 1, 360)),
          unsigned (std::max (1.0f, (dims.width - text_left ()) / space_width))};
}

bool
EditorSurface::create_target (HWND window)
{
  if (target) return true;
  RECT rect {};
  GetClientRect (window, &rect);
  if (!rect.right || !rect.bottom) return false;
  auto props = D2D1::RenderTargetProperties ();
  props.dpiX = props.dpiY = dpi;
  if (FAILED (d2d->CreateHwndRenderTarget (props,
                                          D2D1::HwndRenderTargetProperties (window, {UINT32 (rect.right), UINT32 (rect.bottom)}),
                                          target.GetAddressOf ())))
    return false;
  if (SUCCEEDED (target->CreateSolidColorBrush (D2D1::ColorF (0), brush.GetAddressOf ())))
    return true;
  target.Reset ();
  return false;
}

void
EditorSurface::resized (HWND window)
{
  if (target)
    {
      RECT rect {};
      GetClientRect (window, &rect);
      if (rect.right && rect.bottom && FAILED (target->Resize ({UINT32 (rect.right), UINT32 (rect.bottom)})))
        {
          brush.Reset ();
          target.Reset ();
        }
    }
  InvalidateRect (window, nullptr, FALSE);
}

void
EditorSurface::dpi_changed (HWND window, UINT value)
{
  dpi = float (value ? value : 96);
  if (target) target->SetDpi (dpi, dpi);
  resized (window);
}

void EditorSurface::begin_rows () { staged.clear (); }

void
EditorSurface::add_row (size_t from, size_t end, std::string_view text)
{
  Row row {from, end, wide (text)};
  for (UINT32 i = 0; i < row.text.size (); ++i)
    {
      auto &c = row.text[i];
      if (c >= 0xdc00 && c <= 0xdfff) continue;
      row.units.push_back (i);
      if (c < 32 && c != L'\t') c += 0x2400;
      if (c == 127) c = 0x2421;
    }
  row.units.push_back (UINT32 (row.text.size ()));
  row.shape = layout (row.text);
  staged.push_back (std::move (row));
}

void
EditorSurface::publish_rows (size_t first, size_t count)
{
  top = first;
  total = count;
  rows.swap (staged);
  staged.clear ();
}

float
EditorSurface::gutter () const
{
  return numbers ? std::max (48.0f, 20 + space_width * std::to_wstring (total).size ()) : 0;
}

std::optional<size_t>
EditorSurface::caret_row () const
{
  for (size_t i = 0; i < rows.size (); ++i)
    if (point >= rows[i].from && point <= rows[i].end ())
      return i;
  return std::nullopt;
}

float
EditorSurface::text_x (IDWriteTextLayout *shape, UINT32 offset, UINT32 length) const
{
  FLOAT x = 0, y;
  DWRITE_HIT_TEST_METRICS hit {};
  if (shape && length)
    shape->HitTestTextPosition (std::min (offset, length - 1), offset >= length, &x, &y, &hit);
  return x;
}

void
EditorSurface::update (HWND window, size_t at, int64_t anchor, bool reveal, bool dirty,
                       std::wstring title, std::wstring location, std::wstring details, std::wstring status)
{
  point = at;
  mark = anchor;
  modified = dirty;
  name = std::move (title);
  path = std::move (location);
  mode = std::move (details);
  message = std::move (status);
  if (reveal)
    if (auto index = caret_row ())
      {
        const auto &row = rows[*index];
        auto x = text_x (row.shape.Get (), row.at (point), UINT32 (row.text.size ()));
        float width = std::max (1.0f, dimensions (window).width - text_left () - 24);
        if (x < offset_x) offset_x = std::max (0.0f, x - space_width * 4);
        if (x > offset_x + width) offset_x = x - width + space_width;
      }
  InvalidateRect (window, nullptr, FALSE);
}

void
EditorSurface::set_composition (HWND window, std::wstring text, UINT32 cursor)
{
  composition = std::move (text);
  ime_cursor = std::min (cursor, UINT32 (composition.size ()));
  InvalidateRect (window, nullptr, FALSE);
}

std::optional<size_t>
EditorSurface::hit (HWND window, POINT p) const
{
  float y = float (p.y) * 96 / dpi - header - top_padding;
  if (y < 0 || rows.empty () || float (p.y) * 96 / dpi >= dimensions (window).height - footer)
    return std::nullopt;
  auto i = std::min (size_t (y / row_height), rows.size () - 1);
  const auto &row = rows[i];
  if (!row.shape || row.text.empty ()) return row.from;
  BOOL trailing, inside;
  DWRITE_HIT_TEST_METRICS metric;
  float x = float (p.x) * 96 / dpi - text_left () + offset_x;
  if (FAILED (row.shape->HitTestPoint (x, row_height / 2, &trailing, &inside, &metric)))
    return row.from;
  return row.scalar (metric.textPosition + (trailing ? metric.length : 0));
}

EditorSurface::Run
EditorSurface::display_run (const Row &row, bool focused) const
{
  UINT32 at = row.at (point);
  Run plain {row.shape, at, UINT32 (row.text.size ())};
  if (!focused || composition.empty ()) return plain;

  // The IME's tentative text stays in this layout. Only the committed
  // result goes back to the Scheme buffer.
  UINT32 start = at, end = at;
  if (mark >= 0 && size_t (mark) >= row.from && size_t (mark) <= row.end ())
    {
      start = std::min (at, row.at (size_t (mark)));
      end = std::max (at, row.at (size_t (mark)));
    }
  auto composed = row.text;
  composed.replace (start, end - start, composition);
  auto preview = layout (composed);
  if (!preview) return plain;
  preview->SetUnderline (TRUE, {start, UINT32 (composition.size ())});
  return {std::move (preview), start + ime_cursor, UINT32 (composed.size ())};
}

std::optional<RECT>
EditorSurface::caret (HWND window) const
{
  auto index = caret_row ();
  if (!index) return std::nullopt;
  auto run = display_run (rows[*index], true);
  auto x = text_left () + text_x (run.shape.Get (), run.cursor, run.length) - offset_x;
  auto dims = dimensions (window);
  x = std::clamp (x, 0.0f, dims.width);
  auto y = header + top_padding + *index * row_height;
  float scale = dpi / 96;
  return RECT {LONG (x * scale), LONG (y * scale), LONG (x * scale + 2), LONG ((y + row_height) * scale)};
}

void
EditorSurface::fill (D2D1_RECT_F rect, D2D1_COLOR_F color)
{
  brush->SetColor (color);
  target->FillRectangle (rect, brush.Get ());
}

void
EditorSurface::label (std::wstring_view s, IDWriteTextFormat *format, D2D1_RECT_F rect,
                      D2D1_COLOR_F color, bool right)
{
  if (s.empty ()) return;
  brush->SetColor (color);
  format->SetWordWrapping (DWRITE_WORD_WRAPPING_NO_WRAP);
  format->SetTextAlignment (right ? DWRITE_TEXT_ALIGNMENT_TRAILING : DWRITE_TEXT_ALIGNMENT_LEADING);
  target->DrawText (s.data (), UINT32 (s.size ()), format, rect, brush.Get (), D2D1_DRAW_TEXT_OPTIONS_CLIP);
}

void
EditorSurface::draw_selection (const Row &row, float y, float width)
{
  if (mark < 0 || size_t (mark) == point) return;
  size_t a = std::min (point, size_t (mark)), b = std::max (point, size_t (mark));
  if (b <= row.from || a > row.end ()) return;
  UINT32 start = row.at (a), end = row.at (b);
  float origin = text_left () - offset_x;
  auto color = D2D1::ColorF (colors[3]);
  if (row.shape && end > start)
    {
      std::array<DWRITE_HIT_TEST_METRICS, 8> hits;
      UINT32 count = 0;
      auto result = row.shape->HitTestTextRange (start, end - start, origin, y,
                                                 hits.data (), UINT32 (hits.size ()), &count);
      auto paint = [&] (const auto &hit) {
        fill ({hit.left, y, hit.left + hit.width, y + row_height}, color);
      };
      if (SUCCEEDED (result))
        for (UINT32 i = 0; i < count; ++i) paint (hits[i]);
      else if (count > hits.size ())
        {
          std::vector<DWRITE_HIT_TEST_METRICS> more (count);
          if (SUCCEEDED (row.shape->HitTestTextRange (start, end - start, origin, y,
                                                      more.data (), count, &count)))
            for (UINT32 i = 0; i < count; ++i) paint (more[i]);
        }
    }
  if (b > row.end () && row.end () == row.line_end)
    {
      float x = origin + text_x (row.shape.Get (), end, UINT32 (row.text.size ()));
      if (x < width) fill ({x, y, std::min (x + space_width, width), y + row_height}, color);
    }
}

void
EditorSurface::paint (HWND window)
{
  if (!create_target (window)) return;
  auto dims = target->GetSize ();
  auto ink = D2D1::ColorF (colors[0]), paper = D2D1::ColorF (colors[1]);
  auto accent = D2D1::ColorF (colors[2]);
  auto muted = blend (ink, paper, 0.25f);
  auto edge = blend (paper, ink, 0.14f);
  auto chrome = blend (paper, ink, 0.045f);
  auto active = caret_row ();
  float bottom = std::max (header, dims.height - footer);
  target->BeginDraw ();
  target->Clear (paper);
  fill ({0, 0, dims.width, header}, chrome);
  fill ({0, header - 1, dims.width, header}, edge);
  fill ({0, bottom, dims.width, dims.height}, chrome);
  fill ({0, bottom, dims.width, bottom + 1}, edge);
  if (modified)
    {
      brush->SetColor (accent);
      target->FillEllipse (D2D1::Ellipse ({17, path.empty () ? 25.0f : 18.0f}, 3, 3), brush.Get ());
    }
  float title_x = modified ? 28 : 16;
  label (name, heading.Get (), {title_x, path.empty () ? 16.0f : 7.0f, dims.width - 12, header}, ink);
  label (path, ui.Get (), {16, 31, dims.width - 12, header}, muted);
  label (mode, ui.Get (), {14, bottom + 6, message.empty () ? dims.width - 14 : dims.width * 0.50f, dims.height}, ink);
  label (message, ui.Get (), {dims.width * 0.50f + 4, bottom + 6, dims.width - 14, dims.height}, accent, true);

  float left = text_left (), origin = left - offset_x;
  if (numbers) fill ({0, header, gutter (), bottom}, chrome);
  for (size_t i = 0; i < rows.size (); ++i)
    {
      float y = header + top_padding + float (i) * row_height;
      if (y >= bottom) break;
      const auto &row = rows[i];
      bool focused = active && *active == i;
      if (focused)
        fill ({numbers ? gutter () : 0, y, dims.width, std::min (bottom, y + row_height)},
              blend (paper, ink, 0.045f));
      if (numbers)
        label (std::to_wstring (top + i + 1), ui.Get (),
               {0, y + 4, gutter () - 9, std::min (bottom, y + row_height)},
               focused ? accent : muted, true);
      target->PushAxisAlignedClip ({left, y, dims.width, std::min (bottom, y + row_height)}, D2D1_ANTIALIAS_MODE_ALIASED);
      draw_selection (row, y, dims.width);
      auto run = display_run (row, focused);
      brush->SetColor (ink);
      if (run.shape)
        target->DrawTextLayout ({origin, y + 2}, run.shape.Get (), brush.Get (),
                                D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
      if (focused && GetFocus () == window)
        {
          float x = origin + text_x (run.shape.Get (), run.cursor, run.length);
          fill ({x, y + 2, x + 1.5f, y + row_height - 2}, accent);
        }
      target->PopAxisAlignedClip ();
    }
  if (target->EndDraw () == D2DERR_RECREATE_TARGET)
    {
      brush.Reset ();
      target.Reset ();
      InvalidateRect (window, nullptr, FALSE);
    }
}
}
