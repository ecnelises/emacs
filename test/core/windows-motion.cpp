// SPDX-License-Identifier: GPL-3.0-or-later
// Compare retained rows with a fresh paint on the actual Direct2D target.
#include "chez-win-draw.h"
#include <d2d1_1.h>
#include <cstdio>

namespace rev::win {
struct CanvasProbe
{
  static std::vector<uint8_t> pixels (Canvas &canvas)
  {
    auto rt = canvas.target.Get ();
    if (!rt) throw std::runtime_error ("Missing render target");
    Microsoft::WRL::ComPtr<ID2D1DeviceContext> dc;
    Microsoft::WRL::ComPtr<ID2D1Bitmap1> bitmap;
    auto size = rt->GetPixelSize ();
    auto props = D2D1::BitmapProperties1 (D2D1_BITMAP_OPTIONS_CPU_READ | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                                         rt->GetPixelFormat ());
    if (FAILED (rt->QueryInterface (IID_PPV_ARGS (dc.GetAddressOf ())))
        || FAILED (dc->CreateBitmap (size, nullptr, 0, props, bitmap.GetAddressOf ())))
      throw std::runtime_error ("Cannot create readback bitmap");
    rt->BeginDraw ();
    auto result = bitmap->CopyFromRenderTarget (nullptr, rt, nullptr);
    D2D1_MAPPED_RECT mapped {};
    if (FAILED (rt->EndDraw ()) || FAILED (result) || FAILED (bitmap->Map (D2D1_MAP_OPTIONS_READ, &mapped)))
      throw std::runtime_error ("Cannot read retained frame");
    std::vector<uint8_t> bytes;
    bytes.reserve (size.width * size.height * 4);
    for (unsigned i = 0; i < size.height; ++i)
      {
        auto row = mapped.bits + i * mapped.pitch;
        bytes.insert (bytes.end (), row, row + size.width * 4);
      }
    bitmap->Unmap ();
    return bytes;
  }
};
}

int
main ()
try
{
  using namespace rev::win;
  SetThreadDpiAwarenessContext (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  auto window = CreateWindowExW (0, L"STATIC", L"Motion", WS_POPUP, 0, 0, 640, 320,
                                 nullptr, nullptr, GetModuleHandleW (nullptr), nullptr);
  if (!window) return 1;
  SetFocus (window);
  Canvas canvas;
  unsigned bounds[] = {1, 0, 0, 640, 320 - rev::desktop::header_height};
  if (!canvas.initialize () || !canvas.arrange (1, reinterpret_cast<uint8_t *> (bounds), 1, canvas))
    return 1;
  auto &pane = *canvas.focused;
  if (!pane.appearance (L"Consolas", 16, 400, 1, 4, 0, 0, nullptr)) return 1;
  auto rows = [&] {
    pane.begin_rows ();
    for (unsigned i = 0; i < 8; ++i)
      pane.add_row (3492 + i, 100 * i, 100 * i + 14, "abc😀 测试 012345", nullptr, 0, 0);
    pane.publish_rows ();
  };
  auto paint = [&] (unsigned point, int mark = -1) {
    pane.update (window, point, mark, 3492 + point / 100, true, false, L"file.org", L"test",
                 point % 100 ? L"End" : L"Home", L"");
    canvas.paint (window);
    return CanvasProbe::pixels (canvas);
  };
  for (unsigned dpi : {96, 120, 144, 168, 192})
    {
      std::printf ("Checking Home and End at %u dpi\n", dpi);
      SetWindowPos (window, nullptr, 0, 0, 640 * dpi / 96, 320 * dpi / 96, SWP_NOZORDER);
      canvas.dpi_changed (window, dpi);
      rows ();
      auto home = paint (0);
      auto end = paint (14);
      rows (); // Force a complete paint with the same glyph layouts.
      if (home == end || paint (14) != end || paint (0) != home)
        throw std::runtime_error ("Line motion differs from a full repaint");
      if (paint (14, 0) == end || paint (0) != home)
        throw std::runtime_error ("Selection did not appear or clear");
      paint (100);
      auto second = paint (114);
      rows ();
      if (paint (114) != second) throw std::runtime_error ("Second row retained stale pixels");
    }
  DestroyWindow (window);
  return 0;
}
catch (const std::exception &e)
{
  std::fprintf (stderr, "%s\n", e.what ());
  return 1;
}
