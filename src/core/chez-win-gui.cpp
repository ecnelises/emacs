// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win-draw.h"
#include "chez-desktop.h"
#include "chez-win-picker.h"
#include <windowsx.h>
#include <imm.h>
#include <shobjidl.h>
#include <shlobj.h>
#include <shellapi.h>
#include <algorithm>
#include <climits>
#include <cstring>
#include <cwchar>
#include <memory>

namespace {
using namespace rev::win;
using namespace rev::desktop;
using Microsoft::WRL::ComPtr;

constexpr wchar_t window_class[] = L"RevEmacs.Editor";
enum Menu { file_new = 100, file_open, file_save, file_save_as, file_close, file_quit,
            edit_undo, edit_redo, edit_cut, edit_copy, edit_paste, edit_select_all, edit_commands,
            edit_kill, edit_save_region, edit_yank, edit_ring,
            edit_find, view_workbench, view_terminal, view_repl, view_larger, view_smaller, view_reset, view_theme,
            view_below, view_right, view_other, view_delete, view_only, view_balance,
            first_buffer = 1000, last_buffer = 9999 };

struct ImeContext
{
  HWND window;
  HIMC value;
  explicit ImeContext (HWND owner) : window (owner), value (ImmGetContext (owner)) {}
  ~ImeContext () { if (value) ImmReleaseContext (window, value); }
};

struct Window : Input
{
  HWND hwnd = nullptr;
  HMENU buffers = nullptr;
  bool buffers_changed = true;
  Canvas canvas;
  std::wstring caption;
  wchar_t high = 0;
  bool has_com = false, dragging = false, composing = false;
  DPI_AWARENESS_CONTEXT old_dpi = nullptr;

  ~Window ()
  {
    if (hwnd) DestroyWindow (hwnd);
    if (has_com) CoUninitialize ();
    if (old_dpi) SetThreadDpiAwarenessContext (old_dpi);
  }

  bool open ();
  void menu (UINT command);
  LRESULT message (UINT msg, WPARAM wp, LPARAM lp);

  // The tab strip already owns the current buffer list. Avoid making
  // USER32 rebuild hundreds of menu items on a tab switch or first edit.
  void prepare_buffers ()
  {
    if (!buffers_changed) return;
    for (int i = GetMenuItemCount (buffers) - 1; i >= 0; --i)
      if (!DeleteMenu (buffers, i, MF_BYPOSITION)) return;
    const auto &tabs = canvas.tabs;
    for (size_t i = 0; i < tabs.entries.size (); ++i)
      {
        const auto &tab = tabs.entries[i];
        if (tab.slot > last_buffer - first_buffer) continue;
        std::wstring label;
        for (auto c : wide (tab.name))
          {
            if (c == L'&') label += L'&';
            label += c;
          }
        if (tab.dirty) label += L"   ●";
        UINT flags = MF_STRING | (int (i) == tabs.current ? MF_CHECKED : MF_UNCHECKED);
        if (!AppendMenuW (buffers, flags, first_buffer + tab.slot, label.c_str ())) return;
      }
    buffers_changed = false;
  }

  void place_ime ()
  {
    if (GetFocus () != hwnd || !canvas.focused) return;
    auto rc = canvas.focused->caret ();
    if (!rc) return;
    SetCaretPos (rc->left, rc->top);
    ImeContext context (hwnd);
    if (context.value)
      {
        COMPOSITIONFORM form {};
        form.dwStyle = CFS_POINT;
        form.ptCurrentPos = {rc->left, rc->top};
        ImmSetCompositionWindow (context.value, &form);
        if (composing)
          {
            CANDIDATEFORM candidate {};
            candidate.dwStyle = CFS_EXCLUDE;
            candidate.ptCurrentPos = {rc->left, rc->bottom};
            candidate.rcArea = *rc;
            ImmSetCandidateWindow (context.value, &candidate);
          }
      }
  }

  // All tabs and panes share one input context. Drop the old preedit
  // before moving point. An IME may send END synchronously on cancel.
  void end_composition (bool cancel)
  {
    high = 0;
    if (!std::exchange (composing, false)) return;
    if (canvas.focused) canvas.focused->set_composition (hwnd, {}, 0);
    if (cancel)
      {
        ImeContext context (hwnd);
        if (context.value) ImmNotifyIME (context.value, NI_COMPOSITIONSTR, CPS_CANCEL, 0);
      }
  }

  void composition (HIMC context, LPARAM flags)
  {
    if (!canvas.focused) return;
    auto &surface = *canvas.focused;
    auto get = [context] (DWORD index) {
      LONG bytes = ImmGetCompositionStringW (context, index, nullptr, 0);
      if (bytes <= 0 || bytes % sizeof (wchar_t)) return std::wstring {};
      std::wstring result (bytes / sizeof (wchar_t), L'\0');
      LONG copied = ImmGetCompositionStringW (context, index, result.data (), bytes);
      if (copied != bytes) return std::wstring {};
      return result;
    };
    if (flags & GCS_RESULTSTR)
      {
        auto result = get (GCS_RESULTSTR);
        if (!result.empty ()) events.push_back ({insert, utf8 (result), 0, 1});
        surface.set_composition (hwnd, {}, 0);
      }
    if (composing && (flags & (GCS_COMPSTR | GCS_CURSORPOS)))
      {
        auto cursor = ImmGetCompositionStringW (context, GCS_CURSORPOS, nullptr, 0);
        surface.set_composition (hwnd, get (GCS_COMPSTR), UINT32 (std::max (0L, cursor)));
        place_ime ();
      }
  }

  void character (wchar_t typed, unsigned repeat, bool committed = false)
  {
    if (typed >= 0xd800 && typed <= 0xdbff) { high = typed; return; }
    wchar_t chars[] = {std::exchange (high, 0), typed};
    if (typed < 32 || typed == 127) return;
    if (typed >= 0xdc00 && typed <= 0xdfff)
      {
        if (chars[0]) events.push_back ({insert, utf8 ({chars, 2}), 0, committed, repeat});
      }
    else events.push_back ({insert, utf8 ({chars + 1, 1}), 0, committed, repeat});
  }

  void mouse (LPARAM lp, int flags, bool drag = false)
  {
    canvas.mouse (canvas.logical (GET_X_LPARAM (lp)), canvas.logical (GET_Y_LPARAM (lp)), flags, drag, *this);
  }
};

std::unique_ptr<Window> editor;

LRESULT CALLBACK
window_proc (HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
  auto *w = reinterpret_cast<Window *> (GetWindowLongPtrW (hwnd, GWLP_USERDATA));
  if (msg == WM_NCCREATE)
    {
      w = static_cast<Window *> (reinterpret_cast<CREATESTRUCTW *> (lp)->lpCreateParams);
      w->hwnd = hwnd;
      SetWindowLongPtrW (hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR> (w));
    }
  if (!w) return DefWindowProcW (hwnd, msg, wp, lp);
  try { return w->message (msg, wp, lp); }
  catch (...) { return DefWindowProcW (hwnd, msg, wp, lp); }
}

bool
Window::open ()
{
  old_dpi = SetThreadDpiAwarenessContext (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  auto result = CoInitializeEx (nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  has_com = SUCCEEDED (result);
  if (!canvas.initialize ()) return false;
  HINSTANCE instance = GetModuleHandleW (nullptr);
  WNDCLASSW cls {};
  cls.style = CS_DBLCLKS;
  cls.hInstance = instance;
  cls.hCursor = LoadCursorW (nullptr, IDC_IBEAM);
  cls.hIcon = LoadIconW (instance, MAKEINTRESOURCEW (ID_GUI_ICON));
  cls.lpfnWndProc = window_proc;
  cls.lpszClassName = window_class;
  if (!RegisterClassW (&cls) && GetLastError () != ERROR_CLASS_ALREADY_EXISTS) return false;
  HMENU bar = CreateMenu (), file = CreatePopupMenu (), edit = CreatePopupMenu ();
  HMENU view = CreatePopupMenu ();
  buffers = CreatePopupMenu ();
  AppendMenuW (bar, MF_POPUP, reinterpret_cast<UINT_PTR> (file), L"&File");
  AppendMenuW (bar, MF_POPUP, reinterpret_cast<UINT_PTR> (edit), L"&Edit");
  AppendMenuW (bar, MF_POPUP, reinterpret_cast<UINT_PTR> (buffers), L"&Buffers");
  AppendMenuW (bar, MF_POPUP, reinterpret_cast<UINT_PTR> (view), L"&View");
  AppendMenuW (file, MF_STRING, file_new, L"&New buffer\tCtrl+Shift+N");
  AppendMenuW (file, MF_STRING, file_open, L"&Open…\tCtrl+O");
  AppendMenuW (file, MF_STRING, file_save, L"&Save\tCtrl+S");
  AppendMenuW (file, MF_STRING, file_save_as, L"Save &As…\tCtrl+Shift+S");
  AppendMenuW (file, MF_STRING, file_close, L"&Close buffer\tCtrl+W");
  AppendMenuW (file, MF_SEPARATOR, 0, nullptr);
  AppendMenuW (file, MF_STRING, file_quit, L"E&xit\tAlt+F4");
  AppendMenuW (edit, MF_STRING, edit_undo, L"&Undo\tCtrl+Z");
  AppendMenuW (edit, MF_STRING, edit_redo, L"&Redo\tCtrl+Shift+Z");
  AppendMenuW (edit, MF_SEPARATOR, 0, nullptr);
  AppendMenuW (edit, MF_STRING, edit_cut, L"Cu&t\tShift+Delete");
  AppendMenuW (edit, MF_STRING, edit_copy, L"&Copy\tCtrl+Insert");
  AppendMenuW (edit, MF_STRING, edit_paste, L"&Paste\tCtrl+V");
  AppendMenuW (edit, MF_STRING, edit_select_all, L"Select &All\tCtrl+Shift+A");
  AppendMenuW (edit, MF_SEPARATOR, 0, nullptr);
  AppendMenuW (edit, MF_STRING, edit_kill, L"&Kill region\tCtrl+W");
  AppendMenuW (edit, MF_STRING, edit_save_region, L"Save to kill ring\tAlt+W");
  AppendMenuW (edit, MF_STRING, edit_yank, L"&Yank\tCtrl+Y");
  AppendMenuW (edit, MF_STRING, edit_ring, L"Browse kill ring…\tAlt+Y");
  AppendMenuW (edit, MF_SEPARATOR, 0, nullptr);
  AppendMenuW (edit, MF_STRING, edit_find, L"&Find…\tCtrl+Shift+F");
  AppendMenuW (edit, MF_STRING, edit_commands, L"&Commands…\tAlt+X");
  AppendMenuW (view, MF_STRING, view_workbench, L"&Workbench\tC-c W");
  AppendMenuW (view, MF_STRING, view_terminal, L"Project &terminal\tC-c t");
  AppendMenuW (view, MF_STRING, view_repl, L"Scheme RE&PL\tC-c z z");
  AppendMenuW (view, MF_SEPARATOR, 0, nullptr);
  AppendMenuW (view, MF_STRING, view_below, L"Split &below\tC-x 2");
  AppendMenuW (view, MF_STRING, view_right, L"Split ri&ght\tC-x 3");
  AppendMenuW (view, MF_STRING, view_other, L"&Next pane\tC-x o");
  AppendMenuW (view, MF_STRING, view_delete, L"&Close pane\tC-x 0");
  AppendMenuW (view, MF_STRING, view_only, L"&Keep only this pane\tC-x 1");
  AppendMenuW (view, MF_STRING, view_balance, L"Ba&lance panes\tC-c w b");
  AppendMenuW (view, MF_SEPARATOR, 0, nullptr);
  AppendMenuW (view, MF_STRING, view_larger, L"Zoom &in\tCtrl++");
  AppendMenuW (view, MF_STRING, view_smaller, L"Zoom &out\tCtrl+-");
  AppendMenuW (view, MF_STRING, view_reset, L"&Reset zoom\tCtrl+0");
  AppendMenuW (view, MF_SEPARATOR, 0, nullptr);
  AppendMenuW (view, MF_STRING, view_theme, L"Toggle light or &dark");
  auto scale = GetDpiForSystem ();
  auto window = CreateWindowExW (0, window_class, L"Rev Emacs", WS_OVERLAPPEDWINDOW | WS_VSCROLL,
                                CW_USEDEFAULT, CW_USEDEFAULT, MulDiv (1000, scale, 96),
                                MulDiv (720, scale, 96), nullptr, bar, instance, this);
  if (!window)
    {
      DestroyMenu (bar);
      return false;
    }
  canvas.dpi_changed (hwnd, GetDpiForWindow (hwnd));
  DragAcceptFiles (hwnd, TRUE);
  ShowWindow (hwnd, SW_SHOWNORMAL);
  return true;
}

void
Window::menu (UINT command)
{
  switch (command)
    {
    case file_new: action ("new"); break;
    case file_open: action ("open"); break;
    case file_save: action ("save"); break;
    case file_save_as: action ("save-as"); break;
    case file_close: action ("close-buffer"); break;
    case file_quit: events.push_back ({quit}); break;
    case edit_undo: action ("undo"); break;
    case edit_redo: action ("redo"); break;
    case edit_cut: action ("cut"); break;
    case edit_copy: action ("copy"); break;
    case edit_paste: action ("paste"); break;
    case edit_kill: action ("kill-region"); break;
    case edit_save_region: action ("kill-ring-save"); break;
    case edit_yank: action ("yank"); break;
    case edit_ring: action ("kill-ring"); break;
    case edit_select_all: action ("select-all"); break;
    case edit_commands: action ("commands"); break;
    case edit_find: action ("find"); break;
    case view_workbench: action ("workbench"); break;
    case view_terminal: action ("terminal"); break;
    case view_repl: action ("repl"); break;
    case view_below: action ("C-x 2"); break;
    case view_right: action ("C-x 3"); break;
    case view_other: action ("C-x o"); break;
    case view_delete: action ("C-x 0"); break;
    case view_only: action ("C-x 1"); break;
    case view_balance: action ("C-c w b"); break;
    case view_larger: action ("s-="); break;
    case view_smaller: action ("s--"); break;
    case view_reset: action ("s-0"); break;
    case view_theme: action ("s-L"); break;
    default:
      if (command >= first_buffer && command <= last_buffer)
        events.push_back ({buffer, {}, int64_t (command - first_buffer)});
    }
}

const char *
special_key (WPARAM key)
{
  switch (key)
    {
    case VK_LEFT: return "left";
    case VK_RIGHT: return "right";
    case VK_UP: return "up";
    case VK_DOWN: return "down";
    case VK_PRIOR: return "page-up";
    case VK_NEXT: return "page-down";
    case VK_HOME: return "home";
    case VK_END: return "end";
    case VK_BACK: return "backspace";
    case VK_DELETE: return "delete";
    case VK_RETURN: return "return";
    case VK_TAB: return "tab";
    case VK_ESCAPE: return "escape";
    default: return nullptr;
    }
}

// Translate just the punctuation key under the active layout. Ignore
// Control and Alt here so a control character cannot hide the key, and
// leave pending dead keys alone. Right Alt belongs to AltGr input.
bool
control_shortcut (Window &w, const MSG &msg)
{
  auto key = msg.wParam;
  if (w.composing || key == VK_PROCESSKEY || GetKeyState (VK_CONTROL) >= 0
      || GetKeyState (VK_RMENU) < 0)
    return false;
  bool alt = GetKeyState (VK_MENU) < 0;
  bool shift = GetKeyState (VK_SHIFT) < 0;
  if ((key >= VK_OEM_1 && key <= VK_OEM_102) || key == VK_DIVIDE)
    {
      BYTE keyboard[256] {};
      if (shift) keyboard[VK_SHIFT] = 0x80;
      wchar_t chars[4];
      auto count = ToUnicodeEx (UINT (key), (msg.lParam >> 16) & 0xff, keyboard, chars,
                                int (std::size (chars)), 4, GetKeyboardLayout (0));
      if (count == 1 && (alt ? w.meta_character (chars[0], true, shift)
                            : w.control_punctuation (chars[0])))
        return true;
    }
  if (alt) return false;
  if (key == VK_OEM_PLUS || key == VK_ADD) w.action ("s-=");
  else if (key == VK_OEM_MINUS || key == VK_SUBTRACT) w.action ("s--");
  else if (key == '0' || key == VK_NUMPAD0) w.action ("s-0");
  else return false;
  return true;
}

LRESULT
Window::message (UINT msg, WPARAM wp, LPARAM lp)
{
  auto repeat = std::max<unsigned> (LOWORD (lp), 1);
  switch (msg)
    {
    case WM_CLOSE:
      end_composition (true);
      events.push_back ({quit});
      return 0;
    case WM_DROPFILES:
      {
        end_composition (true);
        auto drop = reinterpret_cast<HDROP> (wp);
        struct Finish { HDROP h; ~Finish () { DragFinish (h); } } finish {drop};
        auto count = DragQueryFileW (drop, 0xffffffff, nullptr, 0);
        for (UINT i = 0; i < count; ++i)
          {
            auto n = DragQueryFileW (drop, i, nullptr, 0);
            std::wstring file (n + 1, L'\0');
            if (n && DragQueryFileW (drop, i, file.data (), n + 1) == n)
              events.push_back ({open_path, utf8 ({file.data (), n})});
          }
        return 0;
      }
    case WM_NCDESTROY:
      {
        auto old = std::exchange (hwnd, nullptr);
        SetWindowLongPtrW (old, GWLP_USERDATA, 0);
        return DefWindowProcW (old, msg, wp, lp);
      }
    case WM_GETMINMAXINFO:
      {
        auto *info = reinterpret_cast<MINMAXINFO *> (lp);
        info->ptMinTrackSize = {MulDiv (430, GetDpiForWindow (hwnd), 96),
                                MulDiv (265, GetDpiForWindow (hwnd), 96)};
        return 0;
      }
    case WM_DPICHANGED:
      {
        const auto &rect = *reinterpret_cast<RECT *> (lp);
        canvas.dpi_changed (hwnd, HIWORD (wp));
        SetWindowPos (hwnd, nullptr, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top,
                      SWP_NOACTIVATE | SWP_NOZORDER);
        events.push_back ({refresh});
        return 0;
      }
    case WM_SIZE:
      canvas.resized (hwnd);
      if (wp != SIZE_MINIMIZED) events.push_back ({refresh});
      return 0;
    case WM_ERASEBKGND: return 1;
    case WM_PAINT:
      {
        PAINTSTRUCT paint;
        BeginPaint (hwnd, &paint);
        try { canvas.paint (hwnd); }
        catch (...) { EndPaint (hwnd, &paint); return 0; }
        EndPaint (hwnd, &paint);
        return 0;
      }
    case WM_SETFOCUS:
      CreateCaret (hwnd, nullptr, 1, 20);
      place_ime ();
      InvalidateRect (hwnd, nullptr, FALSE);
      return 0;
    case WM_KILLFOCUS:
      end_composition (true);
      DestroyCaret ();
      InvalidateRect (hwnd, nullptr, FALSE);
      return 0;
    case WM_INITMENUPOPUP:
      if (reinterpret_cast<HMENU> (wp) != buffers || HIWORD (lp)) break;
      prepare_buffers ();
      return 0;
    case WM_COMMAND:
      if (LOWORD (wp) < view_larger || LOWORD (wp) > view_theme) end_composition (true);
      menu (LOWORD (wp));
      return 0;
    case WM_SETCURSOR:
      if (LOWORD (lp) == HTCLIENT)
        {
          POINT p;
          if (GetCursorPos (&p) && ScreenToClient (hwnd, &p))
            {
              auto x = canvas.logical (p.x), y = canvas.logical (p.y);
              auto divider = canvas.divider_at (x, y);
              bool link = !composing && canvas.welcome.hit (x, y) >= 0;
              if (divider.id || link || y < header_height)
                {
                  auto shape = divider.id ? (divider.vertical ? IDC_SIZEWE : IDC_SIZENS)
                                          : (link ? IDC_HAND : IDC_ARROW);
                  SetCursor (LoadCursorW (nullptr, shape));
                  return TRUE;
                }
            }
        }
      break;
    case WM_LBUTTONDOWN:
      SetFocus (hwnd);
      end_composition (true);
      if (canvas.tabs.click (int (canvas.logical (GET_X_LPARAM (lp))), int (canvas.logical (GET_Y_LPARAM (lp))),
                             int (canvas.dimensions (hwnd).width), *this)) return 0;
      if (canvas.welcome.click (canvas.logical (GET_X_LPARAM (lp)),
                               canvas.logical (GET_Y_LPARAM (lp)), *this)) return 0;
      dragging = true;
      SetCapture (hwnd);
      if (canvas.start_drag (canvas.logical (GET_X_LPARAM (lp)), canvas.logical (GET_Y_LPARAM (lp)), *this))
        return 0;
      mouse (lp, (wp & MK_SHIFT) != 0);
      return 0;
    case WM_LBUTTONDBLCLK:
      end_composition (true);
      if (canvas.divider_at (canvas.logical (GET_X_LPARAM (lp)), canvas.logical (GET_Y_LPARAM (lp))).id)
        return 0;
      mouse (lp, 2);
      return 0;
    case WM_MOUSEMOVE:
      if (dragging && (wp & MK_LBUTTON)) mouse (lp, 1, true);
      else if (canvas.welcome.visible)
        {
          int hover = canvas.welcome.hit (canvas.logical (GET_X_LPARAM (lp)), canvas.logical (GET_Y_LPARAM (lp)));
          if (hover != std::exchange (canvas.welcome.hover, hover))
            {
              TRACKMOUSEEVENT track {sizeof track, TME_LEAVE, hwnd, 0};
              TrackMouseEvent (&track);
              InvalidateRect (hwnd, nullptr, FALSE);
            }
        }
      return 0;
    case WM_MOUSELEAVE:
      if (std::exchange (canvas.welcome.hover, -1) >= 0) InvalidateRect (hwnd, nullptr, FALSE);
      return 0;
    case WM_LBUTTONUP:
      if (dragging)
        {
          canvas.resize_drag (canvas.logical (GET_X_LPARAM (lp)), canvas.logical (GET_Y_LPARAM (lp)), *this);
          canvas.divider = {};
          dragging = false;
          if (GetCapture () == hwnd) ReleaseCapture ();
        }
      return 0;
    case WM_CAPTURECHANGED:
      canvas.divider = {};
      dragging = false;
      return 0;
    case WM_MOUSEHWHEEL:
    case WM_MOUSEWHEEL:
      {
        POINT p {GET_X_LPARAM (lp), GET_Y_LPARAM (lp)};
        ScreenToClient (hwnd, &p);
        auto *surface = canvas.at (canvas.logical (p.x), canvas.logical (p.y));
        if (!surface) surface = canvas.focused;
        if (!surface) return 0;
        int delta = GET_WHEEL_DELTA_WPARAM (wp);
        if (msg == WM_MOUSEWHEEL && (GET_KEYSTATE_WPARAM (wp) & MK_CONTROL))
          {
            zoom_by (delta, WHEEL_DELTA);
            return 0;
          }
        if (msg == WM_MOUSEHWHEEL || (GET_KEYSTATE_WPARAM (wp) & MK_SHIFT))
          {
            UINT columns = 3;
            SystemParametersInfoW (SPI_GETWHEELSCROLLCHARS, 0, &columns, 0);
            if (!columns) return 0;
            if (columns == WHEEL_PAGESCROLL) columns = surface->viewport () & 0xffff;
            if (msg == WM_MOUSEWHEEL) delta = -delta;
            surface->pan (float (delta) * float (columns) / WHEEL_DELTA);
            place_ime ();
            InvalidateRect (hwnd, nullptr, FALSE);
            return 0;
          }
        UINT lines = 3;
        SystemParametersInfoW (SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
        if (lines == WHEEL_PAGESCROLL) lines = surface->viewport () >> 16;
        auto steps = surface->wheel.take (-double (delta) * lines, WHEEL_DELTA);
        if (steps) events.push_back ({scroll, {}, steps, surface->box.id});
        return 0;
      }
    case WM_VSCROLL:
      {
        SCROLLINFO info {sizeof info, SIF_POS | SIF_TRACKPOS | SIF_PAGE | SIF_RANGE};
        if (!GetScrollInfo (hwnd, SB_VERT, &info)) return 0;
        int64_t delta;
        switch (LOWORD (wp))
          {
          case SB_LINEUP: delta = -1; break;
          case SB_LINEDOWN: delta = 1; break;
          case SB_PAGEUP: delta = -int64_t (info.nPage); break;
          case SB_PAGEDOWN: delta = info.nPage; break;
          case SB_THUMBPOSITION:
          case SB_THUMBTRACK: delta = int64_t (info.nTrackPos) - info.nPos; break;
          case SB_TOP: delta = -int64_t (info.nPos); break;
          case SB_BOTTOM: delta = int64_t (info.nMax) - info.nPos; break;
          default: return 0;
          }
        events.push_back ({scroll, {}, delta});
        return 0;
      }
    case WM_SYSKEYDOWN:
      // F10 normally enters the menu. A debugger, terminal or explicit
      // Scheme binding can take it, without claiming Alt+F4.
      if (!composing && wp == VK_F10 && GetKeyState (VK_MENU) >= 0
          && function_key (10, GetKeyState (VK_CONTROL) < 0, GetKeyState (VK_SHIFT) < 0, repeat))
        return 0;
      if (!composing && wp >= VK_LEFT && wp <= VK_DOWN)
        {
          meta (special_key (wp), false, GetKeyState (VK_SHIFT) < 0);
          return 0;
        }
      break;
    case WM_SYSCHAR:
      {
        // Use translated characters for M-:, M-< and punctuation on
        // non-US keyboards. Alt+Space still opens the system menu.
        if (composing) break;
        bool shift = GetKeyState (VK_SHIFT) < 0;
        if (wp == VK_RETURN) meta ("RET", false, shift);
        else if (wp == VK_BACK) meta ("DEL", false, false);
        else if (!meta_character (uint32_t (wp), false, shift)) break;
        return 0;
      }
    case WM_KEYDOWN:
      {
        bool ctrl = GetKeyState (VK_CONTROL) < 0, shift = GetKeyState (VK_SHIFT) < 0;
        bool altgr = ctrl && GetKeyState (VK_RMENU) < 0;
        if (composing || wp == VK_PROCESSKEY || altgr) break;
        if (ctrl && GetKeyState (VK_MENU) < 0)
          {
            if (wp >= 'A' && wp <= 'Z') meta_character (uint32_t (wp), true, shift);
            else if (wp >= VK_LEFT && wp <= VK_DOWN) meta (special_key (wp), true, shift);
            else if (wp == VK_SPACE) meta ("SPC", true, false);
            else break;
            return 0;
          }
        if (wp == VK_INSERT && (ctrl || shift)) { action (ctrl ? "copy" : "paste"); return 0; }
        if (wp == VK_DELETE && shift) { action ("cut"); return 0; }
        if (wp == VK_SPACE && ctrl) { action ("mark"); return 0; }
        if (wp >= VK_F1 && wp <= VK_F12 && function_key (unsigned (wp - VK_F1 + 1), ctrl, shift, repeat))
          return 0;
        if (auto token = special_key (wp))
          { action (token, int (shift) | (int (ctrl) << 1), repeat); return 0; }
        if (ctrl && wp >= 'A' && wp <= 'Z')
          {
            char chord[] = {'C', '-', char (shift ? wp : wp + ('a' - 'A')), '\0'};
            action (chord);
            return 0;
          }
        break;
      }
    case WM_IME_SETCONTEXT:
      return DefWindowProcW (hwnd, msg, wp, lp & ~ISC_SHOWUICOMPOSITIONWINDOW);
    case WM_IME_STARTCOMPOSITION:
      high = 0;
      composing = true;
      place_ime ();
      return 0;
    case WM_IME_COMPOSITION:
      {
        if (!lp) { end_composition (false); return 0; }
        ImeContext context (hwnd);
        if (!context.value) break;
        composition (context.value, lp);
        return 0;
      }
    case WM_IME_ENDCOMPOSITION:
      end_composition (false);
      return 0;
    case WM_IME_CHAR:
    case WM_CHAR:
      character (wchar_t (wp), repeat, msg == WM_IME_CHAR);
      return 0;
    case WM_UNICHAR:
      if (wp == UNICODE_NOCHAR) return TRUE;
      high = 0;
      if (wp >= 0x10000 && wp <= 0x10ffff)
        {
          character (wchar_t (0xd800 + ((wp - 0x10000) >> 10)), repeat);
          character (wchar_t (0xdc00 + ((wp - 0x10000) & 0x3ff)), repeat);
        }
      else if (wp < 0xd800 || (wp > 0xdfff && wp < 0x10000)) character (wchar_t (wp), repeat);
      return 0;
    }
  return DefWindowProcW (hwnd, msg, wp, lp);
}

std::wstring
input_text (HWND input)
{
  int n = GetWindowTextLengthW (input);
  std::wstring result (n + 1, L'\0');
  int size = GetWindowTextW (input, result.data (), n + 1);
  result.resize (size);
  return result;
}

struct Dialog
{
  std::wstring title, result;
};

INT_PTR CALLBACK
dialog_proc (HWND dialog, UINT msg, WPARAM wp, LPARAM lp)
try
{
  if (msg == WM_INITDIALOG)
    {
      SetWindowLongPtrW (dialog, DWLP_USER, lp);
      SetWindowTextW (dialog, reinterpret_cast<Dialog *> (lp)->title.c_str ());
      return TRUE;
    }
  if (msg != WM_COMMAND || (LOWORD (wp) != IDOK && LOWORD (wp) != IDCANCEL)) return FALSE;
  if (LOWORD (wp) == IDOK)
    reinterpret_cast<Dialog *> (GetWindowLongPtrW (dialog, DWLP_USER))->result
      = input_text (GetDlgItem (dialog, ID_GUI_INPUT));
  EndDialog (dialog, LOWORD (wp));
  return TRUE;
}
catch (...) { EndDialog (dialog, IDCANCEL); return TRUE; }

Picker picker;

INT_PTR CALLBACK
picker_proc (HWND dialog, UINT msg, WPARAM wp, LPARAM lp)
try
{
  if (msg == WM_INITDIALOG)
    {
      picker.hwnd = dialog;
      picker.list = GetDlgItem (dialog, ID_GUI_RESULTS);
      ListView_SetUnicodeFormat (picker.list, TRUE);
      ListView_SetExtendedListViewStyle (picker.list, LVS_EX_FULLROWSELECT | LVS_EX_DOUBLEBUFFER);
      LVCOLUMNW column {LVCF_WIDTH};
      ListView_InsertColumn (picker.list, 0, &column);
      picker.layout ();
      return TRUE;
    }
  if (msg == WM_GETMINMAXINFO)
    {
      auto &size = reinterpret_cast<MINMAXINFO *> (lp)->ptMinTrackSize;
      RECT r {0, 0, 245, 140};
      MapDialogRect (dialog, &r);
      size = {r.right, r.bottom};
      return TRUE;
    }
  if (msg == WM_SIZE && wp != SIZE_MINIMIZED && picker.list)
    {
      picker.layout ();
      return TRUE;
    }
  if (msg == WM_NOTIFY && reinterpret_cast<NMHDR *> (lp)->idFrom == ID_GUI_RESULTS)
    {
      auto code = reinterpret_cast<NMHDR *> (lp)->code;
      if (code == LVN_GETDISPINFOW)
        {
          picker.supply (reinterpret_cast<NMLVDISPINFOW *> (lp)->item);
          return TRUE;
        }
      if (code == LVN_ITEMCHANGED && picker.preview && !picker.updating)
        {
          const auto &change = *reinterpret_cast<NMLISTVIEW *> (lp);
          if (!(change.uChanged & LVIF_STATE) || !(change.uNewState & LVIS_SELECTED)
              || (change.uOldState & LVIS_SELECTED)) return FALSE;
          picker.action = highlight_pick;
        }
      else
        {
          if (code != NM_DBLCLK || reinterpret_cast<NMITEMACTIVATE *> (lp)->iItem < 0) return FALSE;
          picker.action = accept_pick;
        }
    }
  else if (msg == WM_CLOSE || (msg == WM_COMMAND && LOWORD (wp) == IDCANCEL)) picker.action = cancel_pick;
  else if (msg != WM_COMMAND) return FALSE;
  else if (LOWORD (wp) == ID_GUI_INPUT && HIWORD (wp) == EN_CHANGE) picker.action = edit_pick;
  else if (LOWORD (wp) == IDOK) picker.action = accept_pick;
  else return FALSE;
  // A synchronous WM_SETTEXT can arrive while the message pump is waiting.
  PostMessageW (dialog, WM_NULL, 0, 0);
  return TRUE;
}
catch (...)
{
  picker.action = cancel_pick;
  PostMessageW (dialog, WM_NULL, 0, 0);
  return TRUE;
}

void
show_picker ()
{
  if (!IsWindowVisible (picker.hwnd))
    {
      ShowWindow (picker.hwnd, SW_SHOW);
      SetFocus (GetDlgItem (picker.hwnd, ID_GUI_INPUT));
    }
}

void
picker_message (MSG &msg)
{
  if (!picker.shortcut (msg) && !IsDialogMessageW (picker.hwnd, &msg))
    {
      TranslateMessage (&msg);
      DispatchMessageW (&msg);
    }
}

class Clipboard
{
  bool opened;
public:
  explicit Clipboard (HWND owner) : opened (OpenClipboard (owner)) {}
  ~Clipboard () { if (opened) CloseClipboard (); }
  explicit operator bool () const { return opened; }
};
}

extern "C" {
intptr_t
cf_desktop_pick_scan (const char *title) noexcept
try
{
  if (!*title)
    {
      show_picker ();
      // Leave Return pending until Scheme installs the first set of
      // matches. Bound the work even during a stream of window events.
      for (int i = 0; i < 32; ++i)
        {
          if (picker.action == cancel_pick || picker.action == accept_pick
              || picker.action == literal_pick) break;
          MSG msg;
          if (!PeekMessageW (&msg, nullptr, 0, 0, PM_REMOVE)) break;
          if (msg.message == WM_QUIT)
            {
              PostQuitMessage (int (msg.wParam));
              return -1;
            }
          picker_message (msg);
        }
      return picker.action == cancel_pick ? -1 : 0;
    }
  if (picker.action == cancel_pick) return -1;
  SetWindowTextW (picker.hwnd, wide (title).c_str ());
  editor->payload = utf8 (input_text (GetDlgItem (picker.hwnd, ID_GUI_INPUT)));
  return intptr_t (editor->payload.size ());
}
catch (...) { return -1; }

int
cf_desktop_open () noexcept
try
{
  auto window = std::make_unique<Window> ();
  if (!window->open ()) return 0;
  editor = std::move (window);
  return 1;
}
catch (...) { return 0; }

void cf_desktop_close () { editor.reset (); }

// Both the terminal and GUI use the user's registered URL handler.
// No command line is assembled. Scheme validates the host and asks
// before calling this entry point. Never open a file or shell verb.
int
cf_windows_browse_url (const char *url) noexcept
try
{
  auto address = wide (url);
  if (address.size () > 8192 || address.find_first_of (L" \t\r\n\"\\<>") != std::wstring::npos
      || (_wcsnicmp (address.c_str (), L"https://", 8) && _wcsnicmp (address.c_str (), L"http://", 7)
          && _wcsnicmp (address.c_str (), L"mailto:", 7)))
    return 0;
  auto result = CoInitializeEx (nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
  SHELLEXECUTEINFOW info {};
  info.cbSize = sizeof info;
  info.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
  info.hwnd = editor ? editor->hwnd : nullptr;
  info.lpVerb = L"open";
  info.lpFile = address.c_str ();
  info.nShow = SW_SHOWNORMAL;
  bool opened = ShellExecuteExW (&info) != FALSE;
  if (SUCCEEDED (result)) CoUninitialize ();
  return opened;
}
catch (...) { return 0; }

int
cf_desktop_next (uint8_t *fields, unsigned timeout) noexcept
try
{
  while (editor->events.empty ())
    {
      MSG message;
      if (!PeekMessageW (&message, nullptr, 0, 0, PM_REMOVE))
        {
          if (MsgWaitForMultipleObjectsEx (0, nullptr, timeout, QS_ALLINPUT, MWMO_INPUTAVAILABLE) != WAIT_OBJECT_0)
            return idle;
          continue;
        }
      if (message.message == WM_QUIT) return quit;
      // Consume shortcuts before TranslateMessage can enqueue text.
      if (message.hwnd == editor->hwnd && message.message == WM_KEYDOWN
          && control_shortcut (*editor, message))
        continue;
      TranslateMessage (&message);
      DispatchMessageW (&message);
    }
  return editor->take (fields);
}
catch (...) { return quit; }

int
cf_desktop_payload (uint8_t *out, size_t count)
{
  return editor->copy (out, count);
}

unsigned cf_desktop_dimensions ()
{
  auto size = editor->canvas.dimensions (editor->hwnd);
  return dimensions (int (size.width), int (size.height));
}

int cf_desktop_arrange (unsigned focus, const uint8_t *rects, size_t count) noexcept
try { return editor->canvas.arrange (focus, rects, count, editor->canvas); }
catch (...) { return 0; }

void cf_desktop_pane (unsigned id) { editor->canvas.current = editor->canvas.find (id); }
unsigned cf_desktop_viewport (unsigned id)
{
  auto *surface = editor->canvas.find (id);
  return surface ? surface->viewport () : (24u << 16) | 80;
}

const char *
cf_desktop_font_families () noexcept
try { editor->payload = editor->canvas.font_families (); return editor->payload.c_str (); }
catch (...) { return ""; }

int
cf_desktop_pane_style (const char *font, int size, int weight, int numbers, int digits,
                       int cursor, int theme, const uint8_t *colors) noexcept
try { return editor->canvas.current->appearance (wide (font).c_str (), size, weight, numbers, digits, cursor, theme, colors); }
catch (...) { return 0; }

void cf_desktop_begin_rows () { editor->canvas.current->begin_rows (); }

int
cf_desktop_row (size_t line, size_t from, size_t end, const uint8_t *s, size_t size,
                const uint8_t *faces, size_t count, int flags) noexcept
try { editor->canvas.current->add_row (line, from, end, bytes (s, size), faces, count, flags); return 1; }
catch (...) { return 0; }

void
cf_desktop_rows (size_t top, size_t total)
{
  auto &canvas = editor->canvas;
  canvas.current->publish_rows ();
  if (canvas.current != canvas.focused) return;
  SCROLLINFO info {sizeof info, SIF_RANGE | SIF_PAGE | SIF_POS};
  info.nMax = int (std::min (total ? total - 1 : 0, size_t (INT_MAX - 1)));
  info.nPos = int (std::min (top, size_t (info.nMax)));
  info.nPage = canvas.focused->viewport () >> 16;
  SetScrollInfo (editor->hwnd, SB_VERT, &info, TRUE);
}

int
cf_desktop_present (size_t p, int64_t m, size_t line, int reveal, int dirty, int empty,
                    const char *name, const char *path,
                    const char *mode, const char *message) noexcept
try
{
  auto &canvas = editor->canvas;
  auto title = wide (name);
  canvas.current->update (editor->hwnd, p, m, line, reveal, dirty, title, wide (path), wide (mode), wide (message));
  if (canvas.current != canvas.focused) return 1;
  canvas.welcome.place (empty, canvas.focused->box);
  auto caption = title + (dirty ? L" * — Rev Emacs" : L" — Rev Emacs");
  if (caption != editor->caption)
    {
      editor->caption = std::move (caption);
      SetWindowTextW (editor->hwnd, editor->caption.c_str ());
    }
  editor->place_ime ();
  return 1;
}
catch (...) { return 0; }

int cf_desktop_composing () { return editor->composing; }
void cf_desktop_capture_f10 (int capture) { editor->capture_f10 = capture != 0; }

void cf_desktop_buffers_begin ()
{
  editor->canvas.tabs.clear ();
  editor->buffers_changed = true;
}

void
cf_desktop_buffer (unsigned slot, const char *name, int selected, int dirty) noexcept
try { editor->canvas.tabs.add (slot, name, selected, dirty); }
catch (...) {}

intptr_t
cf_desktop_file (int kind, const char *directory, const char *name) noexcept
try
{
  bool save = kind == 1;
  ComPtr<IFileDialog> dialog;
  auto cls = save ? CLSID_FileSaveDialog : CLSID_FileOpenDialog;
  if (FAILED (CoCreateInstance (cls, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS (dialog.GetAddressOf ())))) return -2;
  DWORD options = 0;
  dialog->GetOptions (&options);
  if (FAILED (dialog->SetOptions (options | FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR
                                  | (kind == 2 ? FOS_PICKFOLDERS : save ? FOS_PATHMUSTEXIST : FOS_FILEMUSTEXIST))))
    return -2;
  if (*directory)
    {
      ComPtr<IShellItem> folder;
      if (SUCCEEDED (SHCreateItemFromParsingName (wide (directory).c_str (), nullptr,
                                                  IID_PPV_ARGS (folder.GetAddressOf ()))))
        dialog->SetFolder (folder.Get ());
    }
  if (save && *name) dialog->SetFileName (wide (name).c_str ());
  auto shown = dialog->Show (editor->hwnd);
  if (shown == HRESULT_FROM_WIN32 (ERROR_CANCELLED)) return -1;
  ComPtr<IShellItem> item;
  PWSTR path;
  if (FAILED (shown) || FAILED (dialog->GetResult (item.GetAddressOf ()))
      || FAILED (item->GetDisplayName (SIGDN_FILESYSPATH, &path)))
    return -2;
  std::unique_ptr<wchar_t, decltype (&CoTaskMemFree)> owned (path, CoTaskMemFree);
  editor->payload = utf8 (path);
  return intptr_t (editor->payload.size ());
}
catch (...) { return -2; }

int
cf_desktop_confirm (const char *question) noexcept
try { return MessageBoxW (editor->hwnd, wide (question).c_str (), L"Rev Emacs",
                           MB_OKCANCEL | MB_DEFBUTTON2 | MB_ICONQUESTION) == IDOK; }
catch (...) { return 0; }

int
cf_desktop_save_changes (const char *question) noexcept
try
{
  auto answer = MessageBoxW (editor->hwnd, wide (question).c_str (), L"Rev Emacs",
                             MB_YESNOCANCEL | MB_ICONQUESTION);
  return answer == IDYES ? 1 : answer == IDNO ? 0 : -1;
}
catch (...) { return -1; }

intptr_t
cf_desktop_prompt (const char *title, int multiline) noexcept
try
{
  Dialog data {wide (title)};
  int resource = multiline ? ID_GUI_MULTILINE_PROMPT : ID_GUI_PROMPT;
  if (DialogBoxParamW (GetModuleHandleW (nullptr), MAKEINTRESOURCEW (resource),
                      editor->hwnd, dialog_proc, reinterpret_cast<LPARAM> (&data)) != IDOK)
    return -1;
  editor->payload = utf8 (data.result);
  return intptr_t (editor->payload.size ());
}
catch (...) { return -1; }

int
cf_desktop_pick_begin (const char *title) noexcept
try
{
  auto name = wide (title);
  INITCOMMONCONTROLSEX controls {sizeof controls, ICC_LISTVIEW_CLASSES};
  if (!InitCommonControlsEx (&controls)) return 0;
  auto dialog = CreateDialogW (GetModuleHandleW (nullptr), MAKEINTRESOURCEW (ID_GUI_PICKER),
                               editor->hwnd, picker_proc);
  if (!dialog) return 0;
  SetWindowTextW (dialog, name.c_str ());
  EnableWindow (editor->hwnd, FALSE);
  return 1;
}
catch (...) { return 0; }

void
cf_desktop_pick_end ()
{
  picker.read = nullptr;
  EnableWindow (editor->hwnd, TRUE);
  if (picker.hwnd) DestroyWindow (picker.hwnd);
  picker = {};
  SetActiveWindow (editor->hwnd);
  SetFocus (editor->hwnd);
}

int
cf_desktop_pick_model (rev::desktop::PickerReader reader, size_t count, size_t total) noexcept
try { return picker.rows (reader, count, total); }
catch (...) { return 0; }

int
cf_desktop_pick (const char *query, int selected, bool preview, uint8_t *fields) noexcept
try
{
  auto input = GetDlgItem (picker.hwnd, ID_GUI_INPUT);
  auto text = wide (query);
  if (input_text (input) != text)
    {
      SetWindowTextW (input, text.c_str ());
      SendMessageW (input, EM_SETSEL, text.size (), text.size ());
    }
  picker.preview = preview;
  picker.updating = true;
  picker.select (selected);
  picker.updating = false;
  if (picker.action != accept_pick && picker.action != literal_pick)
    picker.action.reset ();
  show_picker ();
  while (!picker.action)
    {
      MSG msg;
      if (GetMessageW (&msg, nullptr, 0, 0) <= 0) return cancel_pick;
      picker_message (msg);
    }
  int row = picker.selection ();
  auto action = *picker.action;
  picker.action.reset ();
  return editor->picker_reply (fields, action, row, utf8 (input_text (input)));
}
catch (...) { return cancel_pick; }

int
cf_desktop_copy (const uint8_t *text, size_t size) noexcept
try
{
  auto source = wide (bytes (text, size));
  if (source.find (L'\0') != source.npos) return 0;
  std::wstring normalized;
  wchar_t last = 0;
  for (auto c : source)
    {
      if (c == L'\n' && last != L'\r') normalized += L'\r';
      normalized += c;
      last = c;
    }
  auto count = (normalized.size () + 1) * sizeof (wchar_t);
  HGLOBAL memory = GlobalAlloc (GMEM_MOVEABLE, count);
  if (!memory) return 0;
  auto data = GlobalLock (memory);
  if (data)
    {
      std::memcpy (data, normalized.c_str (), count);
      GlobalUnlock (memory);
      Clipboard clipboard (editor->hwnd);
      if (clipboard && EmptyClipboard () && SetClipboardData (CF_UNICODETEXT, memory)) return 1;
    }
  GlobalFree (memory);
  return 0;
}
catch (...) { return 0; }

intptr_t
cf_desktop_paste (int crlf) noexcept
try
{
  Clipboard clipboard (editor->hwnd);
  if (!clipboard) return -1;
  auto memory = GetClipboardData (CF_UNICODETEXT);
  if (!memory) return -1;
  auto *text = static_cast<const wchar_t *> (GlobalLock (memory));
  if (!text) return -1;
  size_t capacity = GlobalSize (memory) / sizeof (wchar_t);
  struct Unlock { HGLOBAL value; ~Unlock () { GlobalUnlock (value); } } unlock {memory};
  auto end = std::wmemchr (text, 0, capacity);
  if (!end) return -1;
  return editor->paste (utf8 ({text, size_t (end - text)}), crlf);
}
catch (...) { return -1; }
}
