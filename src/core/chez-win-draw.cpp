// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win-draw.h"
#include "chez-win-gui-resource.h"
#include <wincodec.h>
#include <algorithm>
#include <cmath>
#include <cstring>

namespace rev::win {
namespace {
constexpr float header = desktop::header_height, footer = 27, top_padding = 5;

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
  if (offset <= units.front ()) return from;
  return from + size_t (std::upper_bound (units.begin (), units.end (), offset) - units.begin () - 1);
}

bool
Canvas::initialize ()
{
  if (FAILED (D2D1CreateFactory (D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d.GetAddressOf ()))
      || FAILED (DWriteCreateFactory (DWRITE_FACTORY_TYPE_SHARED, __uuidof (IDWriteFactory),
                                      reinterpret_cast<IUnknown **> (fonts.GetAddressOf ()))))
    return false;
  auto create = [this] (auto &format, float size, DWRITE_FONT_WEIGHT weight) {
    if (FAILED (fonts->CreateTextFormat (L"Segoe UI", nullptr, weight, DWRITE_FONT_STYLE_NORMAL,
                                         DWRITE_FONT_STRETCH_NORMAL, size, L"", format.GetAddressOf ())))
      return false;
    Microsoft::WRL::ComPtr<IDWriteInlineObject> ellipsis;
    DWRITE_TRIMMING trim {DWRITE_TRIMMING_GRANULARITY_CHARACTER, L'\\', 1};
    if (SUCCEEDED (fonts->CreateEllipsisTrimmingSign (format.Get (), ellipsis.GetAddressOf ())))
      format->SetTrimming (&trim, ellipsis.Get ());
    return true;
  };
  return create (ui, 12, DWRITE_FONT_WEIGHT_NORMAL)
    && create (heading, 15, DWRITE_FONT_WEIGHT_SEMI_BOLD)
    && create (title, 24, DWRITE_FONT_WEIGHT_SEMI_BOLD)
    && create (action, 14, DWRITE_FONT_WEIGHT_NORMAL);
}

void
Canvas::load_logo ()
{
  Microsoft::WRL::ComPtr<IWICImagingFactory> factory;
  if (FAILED (CoCreateInstance (CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS (factory.GetAddressOf ())))) return;
  auto icon = static_cast<HICON> (LoadImageW (GetModuleHandleW (nullptr), MAKEINTRESOURCEW (ID_GUI_ICON),
                                             IMAGE_ICON, 128, 128, 0));
  if (!icon) return;
  Microsoft::WRL::ComPtr<IWICBitmap> image;
  HRESULT result = factory->CreateBitmapFromHICON (icon, image.GetAddressOf ());
  DestroyIcon (icon);
  if (FAILED (result)) return;
  Microsoft::WRL::ComPtr<IWICBitmapSource> pixels;
  if (SUCCEEDED (WICConvertBitmapSource (GUID_WICPixelFormat32bppPBGRA, image.Get (), pixels.GetAddressOf ())))
    target->CreateBitmapFromWicBitmap (pixels.Get (), logo.GetAddressOf ());
}

std::string
Canvas::font_families () const
{
  Microsoft::WRL::ComPtr<IDWriteFontCollection> installed;
  if (FAILED (fonts->GetSystemFontCollection (installed.GetAddressOf (), TRUE))) return {};
  std::string result;
  wchar_t locale[LOCALE_NAME_MAX_LENGTH] {};
  GetUserDefaultLocaleName (locale, LOCALE_NAME_MAX_LENGTH);
  for (UINT32 i = 0; i < installed->GetFontFamilyCount (); ++i)
    {
      Microsoft::WRL::ComPtr<IDWriteFontFamily> family;
      Microsoft::WRL::ComPtr<IDWriteLocalizedStrings> names;
      if (FAILED (installed->GetFontFamily (i, family.GetAddressOf ()))
          || FAILED (family->GetFamilyNames (names.GetAddressOf ())) || !names->GetCount ()) continue;
      UINT32 index = 0, length;
      BOOL found = FALSE;
      if (FAILED (names->FindLocaleName (locale, &index, &found)) || !found)
        if (FAILED (names->FindLocaleName (L"en-us", &index, &found)) || !found) index = 0;
      if (FAILED (names->GetStringLength (index, &length)) || !length || length > 256) continue;
      std::wstring name (length + 1, L'\0');
      if (FAILED (names->GetString (index, name.data (), length + 1))) continue;
      name.resize (length);
      result += utf8 (name);
      result += '\n';
    }
  return result;
}

bool
EditorSurface::appearance (const wchar_t *family, int size, int weight, int line_numbers, int width_digits, int cursor,
                           int theme, const uint8_t *rgb)
{
  staged.invalidate ();
  painted.reset ();
  digits = width_digits;
  numbers = line_numbers;
  cursor_type = cursor;
  colors.set (theme, rgb);
  for (size_t i = 0; i < inks.size (); ++i)
    if (inks[i]) inks[i]->SetColor (D2D1::ColorF (colors[i]));
  if (font && font_size == size && font_family == family && font->GetFontWeight () == weight) return true;
  Microsoft::WRL::ComPtr<IDWriteFontCollection> installed;
  BOOL exists = FALSE;
  UINT32 index;
  if (SUCCEEDED (canvas.fonts->GetSystemFontCollection (installed.GetAddressOf ())))
    installed->FindFamilyName (family, &index, &exists);
  Microsoft::WRL::ComPtr<IDWriteTextFormat> next;
  if (FAILED (canvas.fonts->CreateTextFormat (exists ? family : L"Consolas", nullptr, DWRITE_FONT_WEIGHT (weight),
                                      DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, float (size),
                                      L"", next.GetAddressOf ())))
    return false;
  next->SetWordWrapping (DWRITE_WORD_WRAPPING_NO_WRAP);
  font = std::move (next);
  font_family = family;
  font_size = float (size);
  DWRITE_TEXT_METRICS metrics {};
  // Use the width of the actual spaces inserted by untabify. A font
  // can give digits and spaces different advances.
  auto sample = layout (L"        ");
  if (sample && SUCCEEDED (sample->GetMetrics (&metrics)))
    {
      space_width = std::max (1.0f, metrics.widthIncludingTrailingWhitespace / 8);
      row_height = std::ceil (metrics.height + 5);
    }
  font->SetIncrementalTabStop (space_width * 8);
  offset_x = 0;
  return true;
}

EditorSurface::Layout
EditorSurface::layout (const std::wstring &s) const
{
  Layout shape;
  canvas.fonts->CreateTextLayout (s.data (), UINT32 (s.size ()), font.Get (),
                           1000000, row_height, shape.GetAddressOf ());
  return shape;
}

D2D1_SIZE_F
Canvas::dimensions (HWND window) const
{
  RECT rect {};
  GetClientRect (window, &rect);
  return {logical (rect.right), logical (rect.bottom)};
}

unsigned
EditorSurface::viewport () const
{
  int lines = std::clamp (int ((box.height - footer - top_padding) / row_height), 1, 360);
  int columns = std::clamp (int ((box.width - text_left ()) / space_width), 1, 65535);
  return unsigned (lines << 16 | columns);
}

bool
Canvas::create_target (HWND window)
{
  if (target) return true;
  RECT rect {};
  GetClientRect (window, &rect);
  if (!rect.right || !rect.bottom) return false;
  auto props = D2D1::RenderTargetProperties ();
  props.dpiX = props.dpiY = dpi;
  if (FAILED (d2d->CreateHwndRenderTarget (props,
                                          D2D1::HwndRenderTargetProperties (window, {UINT32 (rect.right), UINT32 (rect.bottom)},
                                                                            D2D1_PRESENT_OPTIONS_RETAIN_CONTENTS),
                                          target.GetAddressOf ())))
    return false;
  if (SUCCEEDED (target->CreateSolidColorBrush (D2D1::ColorF (0), brush.GetAddressOf ())))
    {
      // Layout effects hold device-dependent brushes. A recreated target
      // must replace the old effects before drawing any cached rows.
      logo.Reset ();
      for (auto &[id, pane] : visible)
        {
          pane->painted.reset ();
          for (auto &ink : pane->inks) ink.Reset ();
          for (auto &row : pane->rows) row.decorated = false;
        }
      return true;
    }
  target.Reset ();
  return false;
}

void
Canvas::resized (HWND window)
{
  for (auto &[id, pane] : visible) pane->painted.reset ();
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
Canvas::dpi_changed (HWND window, UINT value)
{
  dpi = float (value ? value : 96);
  if (target) target->SetDpi (dpi, dpi);
  resized (window);
}

void EditorSurface::begin_rows () { staged.begin (); }

void
EditorSurface::add_row (size_t line, size_t from, size_t end, std::string_view text,
                        const uint8_t *faces, size_t count, unsigned flags)
{
  auto &row = staged.prepare (rows, line, from, end, flags, text, faces, count);
  if (row.reused ()) return;
  row.text.assign (row.indent, L' ');
  row.text.append (wide (text));
  for (UINT32 i = row.indent; i < row.text.size (); ++i)
    {
      auto &c = row.text[i];
      if (c >= 0xdc00 && c <= 0xdfff) continue;
      row.units.push_back (i);
      if (c < 32 && c != L'\t') c += 0x2400;
      if (c == 127) c = 0x2421;
    }
  row.units.push_back (UINT32 (row.text.size ()));
  row.shape = layout (row.text);
  if (!row.shape) throw std::runtime_error ("Cannot create text layout");
  desktop::each_span (faces, count, row.units.size () - 1, [&] (auto a, auto b, auto face) {
    DWRITE_TEXT_RANGE range {row.units[a], row.units[b] - row.units[a]};
    if (face & 8) row.shape->SetUnderline (TRUE, range);
    if (face & 32) row.shape->SetFontWeight (DWRITE_FONT_WEIGHT_BOLD, range);
    if (face & 64) row.shape->SetFontStyle (DWRITE_FONT_STYLE_ITALIC, range);
    if (face & 128) row.shape->SetStrikethrough (TRUE, range);
    auto index = colors.index (face);
    if (index || (face & 16)) row.spans.push_back ({range, index, bool (face & 16)});
  });
  DWRITE_TEXT_METRICS metrics {};
  if (SUCCEEDED (row.shape->GetMetrics (&metrics))) row.width = metrics.widthIncludingTrailingWhitespace;
}

void
EditorSurface::decorate (Row &row)
{
  if (row.decorated) return;
  for (auto &span : row.spans)
    if (!span.background)
      {
        auto &ink = inks[span.color];
        if (!ink && FAILED (canvas.target->CreateSolidColorBrush (D2D1::ColorF (colors[span.color]), ink.GetAddressOf ())))
          return;
        row.shape->SetDrawingEffect (ink.Get (), span.range);
      }
  row.decorated = true;
}

void
EditorSurface::publish_rows ()
{
  painted.reset ();
  staged.publish (rows);
  pan (0);
}

void
EditorSurface::pan (float columns)
{
  float extent = 0;
  for (auto &row : rows) extent = std::max (extent, row.width);
  auto limit = std::max (0.0f, extent - (box.width - text_left () - 24));
  offset_x = std::clamp (offset_x + columns * space_width, 0.0f, limit);
}

float
EditorSurface::gutter () const
{
  return desktop::gutter_width (digits, space_width);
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
EditorSurface::update (HWND window, size_t at, int64_t anchor, size_t line, bool reveal, bool dirty,
                       std::wstring title, std::wstring location, std::wstring details, std::wstring status)
{
  point = at;
  current_line = line;
  mark = anchor;
  modified = dirty;
  name = std::move (title);
  path = std::move (location);
  mode = std::move (details);
  message = std::move (status);
  if (reveal) reveal_caret ();
  InvalidateRect (window, nullptr, FALSE);
}

void
EditorSurface::reveal_caret ()
{
  if (auto index = caret_row ())
    {
      auto run = display_run (rows[*index], true);
      auto x = text_x (run.shape.Get (), run.cursor, run.length);
      float width = std::max (1.0f, box.width - text_left () - 24);
      if (x < offset_x) offset_x = std::max (0.0f, x - space_width * 4);
      if (x > offset_x + width) offset_x = x - width + space_width;
    }
}

void
EditorSurface::set_composition (HWND window, std::wstring text, UINT32 cursor)
{
  composition = std::move (text);
  ime_cursor = std::min (cursor, UINT32 (composition.size ()));
  reveal_caret ();
  InvalidateRect (window, nullptr, FALSE);
}

std::optional<size_t>
EditorSurface::hit (double px, double py) const
{
  float y = float (py) - top_padding;
  if (y < 0 || rows.empty () || py >= box.height - footer)
    return std::nullopt;
  auto i = std::min (size_t (y / row_height), rows.size () - 1);
  const auto &row = rows[i];
  if (!row.shape || row.text.empty ()) return row.from;
  BOOL trailing, inside;
  DWRITE_HIT_TEST_METRICS metric;
  float x = float (px) - text_left () + offset_x;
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
EditorSurface::caret () const
{
  auto index = caret_row ();
  if (!index) return std::nullopt;
  auto run = display_run (rows[*index], true);
  auto x = text_left () + text_x (run.shape.Get (), run.cursor, run.length) - offset_x;
  x = box.x + std::clamp (x, 0.0f, float (box.width));
  auto y = box.y + top_padding + *index * row_height;
  float scale = canvas.dpi / 96;
  return RECT {LONG (x * scale), LONG (y * scale), LONG (x * scale + 2), LONG ((y + row_height) * scale)};
}

void
EditorSurface::fill (D2D1_RECT_F rect, D2D1_COLOR_F color)
{
  canvas.brush->SetColor (color);
  canvas.target->FillRectangle (rect, canvas.brush.Get ());
}

void
EditorSurface::label (std::wstring_view s, IDWriteTextFormat *format, D2D1_RECT_F rect,
                      D2D1_COLOR_F color, bool right)
{
  if (s.empty () || rect.right <= rect.left) return;
  canvas.brush->SetColor (color);
  format->SetWordWrapping (DWRITE_WORD_WRAPPING_NO_WRAP);
  format->SetTextAlignment (right ? DWRITE_TEXT_ALIGNMENT_TRAILING : DWRITE_TEXT_ALIGNMENT_LEADING);
  canvas.target->DrawText (s.data (), UINT32 (s.size ()), format, rect, canvas.brush.Get (), D2D1_DRAW_TEXT_OPTIONS_CLIP);
}

void
EditorSurface::draw_range (const Row &row, UINT32 start, UINT32 end, float y, D2D1_COLOR_F color)
{
  float origin = text_left () - offset_x;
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
}

void
EditorSurface::draw_selection (const Row &row, float y, float width)
{
  if (mark < 0 || size_t (mark) == point) return;
  size_t a = std::min (point, size_t (mark)), b = std::max (point, size_t (mark));
  if (b <= row.from || a > row.end ()) return;
  UINT32 start = row.at (a), end = row.at (b);
  auto color = D2D1::ColorF (colors[3]);
  draw_range (row, start, end, y, color);
  if (b > row.end () && row.end () == row.line_end)
    {
      float x = text_left () - offset_x + text_x (row.shape.Get (), end, UINT32 (row.text.size ()));
      if (x < width) fill ({x, y, std::min (x + space_width, width), y + row_height}, color);
    }
}

void
EditorSurface::paint_header (float width)
{
  auto ink = D2D1::ColorF (colors[0]), paper = D2D1::ColorF (colors[1]);
  auto accent = D2D1::ColorF (colors[2]);
  auto muted = blend (ink, paper, 0.25f);
  auto edge = blend (paper, ink, 0.14f);
  auto chrome = blend (paper, ink, 0.045f);
  fill ({0, 0, width, header}, chrome);
  fill ({0, header - 1, width, header}, edge);
  auto dot = [&] (float x, float y) {
    canvas.brush->SetColor (accent);
    canvas.target->FillEllipse (D2D1::Ellipse ({x, y}, 3, 3), canvas.brush.Get ());
  };
  bool strip = canvas.tabs.each (int (width), [&] (const desktop::Tabs::Item &it) {
    float a = float (it.left), b = float (it.right);
    constexpr float h = desktop::Tabs::height;
    if (it.direction)
      {
        label (it.direction < 0 ? L"‹" : L"›", canvas.heading.Get (), {a + 9, 4, b, h}, accent);
        return;
      }
    if (it.active)
      {
        fill ({a, 0, b, h}, paper);
        fill ({a, 0, b, 2}, accent);
        label (L"×", canvas.heading.Get (), {b - 19, 4, b, h}, muted);
      }
    fill ({b - 1, 0, b, h}, edge);
    if (it.tab.dirty) dot (a + 13, 15);
    label (wide (it.tab.name), canvas.heading.Get (),
           {a + (it.tab.dirty ? 22 : 10), 5, b - (it.active ? desktop::Tabs::close_width : 8), h},
           it.active ? ink : muted);
  });
  if (!strip)
    {
      if (modified) dot (17, path.empty () ? 25.0f : 18.0f);
      float title_x = modified ? 28 : 16;
      label (name, canvas.heading.Get (), {title_x, path.empty () ? 16.0f : 7.0f, width - 12, header}, ink);
    }
  label (path, canvas.ui.Get (), {16, 31, width - 12, header}, muted);
}

void
EditorSurface::paint_welcome ()
{
  const auto &start = canvas.welcome;
  auto ink = D2D1::ColorF (colors[0]), paper = D2D1::ColorF (colors[1]);
  auto accent = D2D1::ColorF (colors[2]);
  auto muted = blend (ink, paper, .25f);
  auto edge = blend (paper, ink, .12f);
  float x = float (start.x), y = float (start.y), right = x + start.width;
  if (!canvas.logo) canvas.load_logo ();
  if (canvas.logo)
    canvas.target->DrawBitmap (canvas.logo.Get (), {x, y, x + 64, y + 64});
  float text = x + (canvas.logo ? 80 : 10);
  label (L"Rev Emacs", canvas.title.Get (), {text, y + 2, right, y + 38}, ink);
  label (L"Start typing or choose an action.", canvas.action.Get (), {text, y + 37, right, y + 64}, muted);
  y += start.heading;
  int i = 0;
  for (auto &link : start.links)
    {
      bool over = start.hover == i++;
      if (over) fill ({x, y, right, y + start.step}, blend (paper, accent, .1f));
      fill ({x, y, right, y + 1}, edge);
      label (wide (link.title), canvas.action.Get (), {x + 12, y + 9, right - 100, y + start.step}, over ? accent : ink);
      label (wide (link.shortcut), canvas.ui.Get (), {right - 100, y + 11, right - 12, y + start.step}, accent, true);
      y += start.step;
    }
  fill ({x, y, right, y + 1}, edge);
}

void
EditorSurface::draw_marks (const Row &row, float y)
{
  auto brush = canvas.brush.Get ();
  auto line = [&] (float x, float y, float u, float v) {
    canvas.target->DrawLine ({x, y}, {u, v}, brush);
  };
  auto dot = [&] (float x, float y, bool hollow) {
    float r = hollow ? 1.8f : 1.1f;
    D2D1_ELLIPSE circle {{x, y}, r, r};
    if (hollow) canvas.target->DrawEllipse (circle, brush);
    else canvas.target->FillEllipse (circle, brush);
  };
  auto shape = row.shape.Get ();
  float origin = text_left () - offset_x;
  desktop::each_marker (row.utf8, row.units.size () - 1, row.marks, [&] (size_t i, desktop::Marker kind) {
    float x, width = space_width;
    if (kind == desktop::Marker::newline)
      x = text_x (shape, row.units.back (), row.units.back ());
    else
      {
        float dx, dy;
        DWRITE_HIT_TEST_METRICS hit {};
        if (FAILED (shape->HitTestTextPosition (row.units[i], FALSE, &dx, &dy, &hit))) return;
        x = hit.left;
        width = hit.width;
      }
    x += origin;
    if (x + width > text_left () && x < box.width)
      desktop::draw_marker (kind, x, y + row_height / 2, width, space_width, line, dot);
  });
}

void
EditorSurface::paint_pane (HWND window, bool selected, bool caret_only)
{
  D2D1_SIZE_F dims {float (box.width), float (box.height)};
  auto ink = D2D1::ColorF (colors[0]), paper = D2D1::ColorF (colors[1]);
  auto accent = D2D1::ColorF (colors[2]);
  auto muted = blend (ink, paper, 0.25f);
  auto edge = blend (paper, ink, 0.14f);
  auto chrome = blend (paper, ink, 0.045f);
  auto active = caret_row ();
  float bottom = std::max (0.0f, dims.height - footer);
  // The top rule and its intersection with the gutter stay unchanged.
  if (caret_only)
    canvas.target->PushAxisAlignedClip ({0, bottom + 3, dims.width, dims.height}, D2D1_ANTIALIAS_MODE_ALIASED);
  fill ({0, 0, dims.width, dims.height}, paper);
  fill ({0, bottom, dims.width, dims.height}, chrome);
  fill ({0, bottom, dims.width, bottom + 1}, edge);
  if (selected && canvas.visible.size () > 1)
    fill ({0, bottom, dims.width, bottom + 2}, accent);
  label (mode, canvas.ui.Get (), {14, bottom + 6, message.empty () ? dims.width - 14 : dims.width * 0.50f, dims.height}, ink);
  label (message, canvas.ui.Get (), {dims.width * 0.50f + 4, bottom + 6, dims.width - 14, dims.height}, accent, true);

  float left = text_left (), origin = left - offset_x;
  if (caret_only)
    {
      canvas.target->PopAxisAlignedClip ();
      // Use the text clip for the original fills too. The gutter is
      // unchanged and its antialiased edges may span adjacent rows.
      float y = top_padding + float (*active) * row_height;
      canvas.target->PushAxisAlignedClip ({left, y, dims.width, std::min (bottom, y + row_height)},
                                           D2D1_ANTIALIAS_MODE_ALIASED);
      fill ({0, 0, dims.width, dims.height}, paper);
    }
  if (numbers && !caret_only) fill ({0, 0, gutter (), bottom}, chrome);
  for (size_t i = 0; i < rows.size (); ++i)
    {
      if (caret_only && i != *active) continue;
      float y = top_padding + float (i) * row_height;
      if (y >= bottom) break;
      auto &row = rows[i];
      decorate (row);
      bool focused = selected && active && *active == i;
      if (row.current_entry)
        fill ({0, y, dims.width, std::min (bottom, y + row_height)},
              blend (paper, D2D1::ColorF (colors[3]), 0.72f));
      else if (focused)
        fill ({numbers ? gutter () : 0, y, dims.width, std::min (bottom, y + row_height)},
              blend (paper, ink, 0.045f));
      if (numbers && numbers != 3 && !caret_only)
        {
          auto color = row.diagnostic ? D2D1::ColorF (colors[row.diagnostic == 2 ? 6 : 8])
                                      : focused ? accent : muted;
          if (row.diagnostic && y + 4 < bottom)
            fill ({2, y + 2, 5, std::min (bottom, y + row_height) - 2}, color);
          label (std::to_wstring (desktop::line_label (numbers, row.line, current_line)), canvas.ui.Get (),
                 {0, y + 4, gutter () - 9, std::min (bottom, y + row_height)}, color, true);
        }
      bool more = origin + row.width > dims.width || row.end () < row.line_end;
      float edge_y = std::min (bottom, y + row_height);
      if (offset_x > 0 && row.width > 0)
        label (L"‹", canvas.ui.Get (), {left - 11, y + 4, left, edge_y}, accent);
      if (more)
        label (L"›", canvas.ui.Get (), {dims.width - 11, y + 4, dims.width, edge_y}, accent);
      canvas.target->PushAxisAlignedClip ({left, y, dims.width - (more ? 14 : 0), edge_y},
                                         D2D1_ANTIALIAS_MODE_ALIASED);
      for (auto &span : row.spans)
        if (span.background)
          draw_range (row, span.range.startPosition, span.range.startPosition + span.range.length,
                      y, D2D1::ColorF (colors[span.color], .27f));
      if (row.bar_step && (!focused || composition.empty ()))
        desktop::each_indent_bar (row, origin, space_width, left, dims.width, [&] (float x) {
          x = std::floor (x);
          fill ({x, y, x + 1, edge_y}, blend (paper, ink, .22f));
        });
      if (!focused || composition.empty ()) draw_selection (row, y, dims.width);
      auto run = display_run (row, focused);
      canvas.brush->SetColor (ink);
      if (run.shape)
        canvas.target->DrawTextLayout ({origin, y + 2}, run.shape.Get (), canvas.brush.Get (),
                                D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
      if (row.marks && (!focused || composition.empty ()))
        {
          canvas.brush->SetColor (blend (paper, ink, .5f));
          draw_marks (row, y);
        }
      if (row.folded)
        {
          float x = origin + text_x (run.shape.Get (), run.length, run.length) + 4;
          label (L"…", canvas.ui.Get (), {x, y + 4, x + 24, y + row_height}, accent);
        }
      if (focused && GetFocus () == window)
        {
          float x = origin + text_x (run.shape.Get (), run.cursor, run.length);
          if (cursor_type == 1)
            fill ({x, y + 2, x + space_width, y + row_height - 2}, D2D1::ColorF (colors[2], .38f));
          else if (cursor_type == 2)
            fill ({x, y + row_height - 3, x + space_width, y + row_height - 1}, accent);
          else fill ({x, y + 2, x + 1.5f, y + row_height - 2}, accent);
        }
      canvas.target->PopAxisAlignedClip ();
    }
  if (caret_only) canvas.target->PopAxisAlignedClip ();
  if (selected && canvas.welcome.visible && composition.empty ()) paint_welcome ();
}

void
Canvas::paint (HWND window)
{
  if (!focused || !create_target (window)) return;
  // Moving within a line changes its caret and the status text. Keep
  // the other rows, especially expensive color glyphs, on the target.
  // Compare against the last successful paint, not the last key event.
  std::optional<EditorSurface::CaretFrame> next;
  if (visible.size () == 1 && !welcome.visible && focused->mark < 0 && focused->composition.empty ())
    if (auto row = focused->caret_row ())
      {
        auto &b = focused->box;
        next = {*row, focused->current_line, focused->offset_x, b.x, b.y, b.width, b.height};
      }
  bool caret_only = next && next == focused->painted;
  for (auto &[id, pane] : visible) pane->painted.reset ();
  auto &colors = focused->colors;
  target->BeginDraw ();
  if (!caret_only)
    target->Clear (blend (D2D1::ColorF (colors[1]), D2D1::ColorF (colors[0]), .25f));
  focused->paint_header (target->GetSize ().width);
  for (auto &[id, surface] : visible)
    {
      const auto &box = surface->box;
      target->SetTransform (D2D1::Matrix3x2F::Translation (float (box.x), float (box.y)));
      target->PushAxisAlignedClip ({0, 0, float (box.width), float (box.height)}, D2D1_ANTIALIAS_MODE_ALIASED);
      surface->paint_pane (window, surface.get () == focused, caret_only);
      target->PopAxisAlignedClip ();
    }
  target->SetTransform (D2D1::Matrix3x2F::Identity ());
  auto result = target->EndDraw ();
  if (result == S_OK) focused->painted = next;
  if (result == D2DERR_RECREATE_TARGET)
    {
      brush.Reset ();
      target.Reset ();
      InvalidateRect (window, nullptr, FALSE);
    }
}
}
