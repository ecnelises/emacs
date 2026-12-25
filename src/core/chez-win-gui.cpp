// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win-draw.h"
#include "chez-win-gui-resource.h"
#include <windowsx.h>
#include <imm.h>
#include <shobjidl.h>
#include <shlobj.h>
#include <algorithm>
#include <climits>
#include <cstring>
#include <cwchar>
#include <deque>
#include <memory>

namespace {
using namespace rev::win;
using Microsoft::WRL::ComPtr;

constexpr wchar_t window_class[] = L"RevEmacs.Editor";
enum EventKind { idle, insert, key, point, scroll, refresh, quit, buffer };
enum Menu { file_new = 100, file_open, file_save, file_save_as, file_close, file_quit,
            edit_undo, edit_redo, edit_cut, edit_copy, edit_paste, edit_select_all, edit_commands,
            first_buffer = 1000, last_buffer = 9999 };
struct Event
{
  EventKind kind;
  std::string text {};
  int64_t value = 0;
  int64_t flags = 0;
};

struct ImeContext
{
  HWND window;
  HIMC value;
  explicit ImeContext (HWND owner) : window (owner), value (ImmGetContext (owner)) {}
  ~ImeContext () { if (value) ImmReleaseContext (window, value); }
};

struct Window
{
  HWND hwnd = nullptr;
  HMENU buffers = nullptr;
  EditorSurface surface;
  std::deque<Event> events;
  std::string payload;
  std::wstring caption;
  wchar_t high = 0;
  bool has_com = false, dragging = false, composing = false;
  int wheel = 0;
  DPI_AWARENESS_CONTEXT old_dpi = nullptr;

  ~Window ()
  {
    if (hwnd) DestroyWindow (hwnd);
    if (has_com) CoUninitialize ();
    if (old_dpi) SetThreadDpiAwarenessContext (old_dpi);
  }

  void action (const char *name, int flags = 0) { events.push_back ({key, name, 0, flags}); }
  bool open ();
  void menu (UINT command);
  LRESULT message (UINT msg, WPARAM wp, LPARAM lp);

  void place_ime ()
  {
    if (GetFocus () != hwnd) return;
    auto rc = surface.caret (hwnd);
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

  void composition (HIMC context, LPARAM flags)
  {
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
    if (flags & (GCS_COMPSTR | GCS_CURSORPOS))
      {
        auto cursor = ImmGetCompositionStringW (context, GCS_CURSORPOS, nullptr, 0);
        surface.set_composition (hwnd, get (GCS_COMPSTR), UINT32 (std::max (0L, cursor)));
        place_ime ();
      }
    else if (!flags) surface.set_composition (hwnd, {}, 0);
  }

  void character (wchar_t typed)
  {
    if (typed >= 0xd800 && typed <= 0xdbff) { high = typed; return; }
    wchar_t chars[] = {std::exchange (high, 0), typed};
    if (typed < 32 || typed == 127) return;
    if (typed >= 0xdc00 && typed <= 0xdfff)
      {
        if (chars[0]) events.push_back ({insert, utf8 ({chars, 2})});
      }
    else events.push_back ({insert, utf8 ({chars + 1, 1})});
  }

  void mouse (LPARAM lp, int flags)
  {
    if (auto at = surface.hit (hwnd, {GET_X_LPARAM (lp), GET_Y_LPARAM (lp)}))
      {
        Event event {point, {}, int64_t (*at), flags};
        if (flags == 1 && !events.empty () && events.back ().kind == point && events.back ().flags == 1)
          events.back () = std::move (event);
        else events.push_back (std::move (event));
      }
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
  if (!surface.initialize ()) return false;
  HINSTANCE instance = GetModuleHandleW (nullptr);
  WNDCLASSW cls {};
  cls.style = CS_DBLCLKS;
  cls.hInstance = instance;
  cls.hCursor = LoadCursorW (nullptr, IDC_IBEAM);
  cls.hIcon = LoadIconW (nullptr, IDI_APPLICATION);
  cls.lpfnWndProc = window_proc;
  cls.lpszClassName = window_class;
  if (!RegisterClassW (&cls) && GetLastError () != ERROR_CLASS_ALREADY_EXISTS) return false;
  HMENU bar = CreateMenu (), file = CreatePopupMenu (), edit = CreatePopupMenu ();
  buffers = CreatePopupMenu ();
  AppendMenuW (bar, MF_POPUP, reinterpret_cast<UINT_PTR> (file), L"&File");
  AppendMenuW (bar, MF_POPUP, reinterpret_cast<UINT_PTR> (edit), L"&Edit");
  AppendMenuW (bar, MF_POPUP, reinterpret_cast<UINT_PTR> (buffers), L"&Buffers");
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
  AppendMenuW (edit, MF_STRING, edit_commands, L"&Commands…\tAlt+X");
  auto scale = GetDpiForSystem ();
  auto window = CreateWindowExW (0, window_class, L"Rev Emacs", WS_OVERLAPPEDWINDOW | WS_VSCROLL,
                                CW_USEDEFAULT, CW_USEDEFAULT, MulDiv (1000, scale, 96),
                                MulDiv (720, scale, 96), nullptr, bar, instance, this);
  if (!window)
    {
      DestroyMenu (bar);
      return false;
    }
  surface.dpi_changed (hwnd, GetDpiForWindow (hwnd));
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
    case edit_select_all: action ("select-all"); break;
    case edit_commands: action ("commands"); break;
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

LRESULT
Window::message (UINT msg, WPARAM wp, LPARAM lp)
{
  switch (msg)
    {
    case WM_CLOSE:
      events.push_back ({quit});
      return 0;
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
        surface.dpi_changed (hwnd, HIWORD (wp));
        SetWindowPos (hwnd, nullptr, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top,
                      SWP_NOACTIVATE | SWP_NOZORDER);
        events.push_back ({refresh});
        return 0;
      }
    case WM_SIZE:
      surface.resized (hwnd);
      if (wp != SIZE_MINIMIZED) events.push_back ({refresh});
      return 0;
    case WM_ERASEBKGND: return 1;
    case WM_PAINT:
      {
        PAINTSTRUCT paint;
        BeginPaint (hwnd, &paint);
        try { surface.paint (hwnd); }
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
      high = 0;
      DestroyCaret ();
      InvalidateRect (hwnd, nullptr, FALSE);
      return 0;
    case WM_COMMAND:
      menu (LOWORD (wp));
      return 0;
    case WM_LBUTTONDOWN:
      SetFocus (hwnd);
      dragging = true;
      SetCapture (hwnd);
      mouse (lp, (wp & MK_SHIFT) != 0);
      return 0;
    case WM_LBUTTONDBLCLK:
      mouse (lp, 2);
      return 0;
    case WM_MOUSEMOVE:
      if (dragging && (wp & MK_LBUTTON)) mouse (lp, true);
      return 0;
    case WM_LBUTTONUP:
      if (dragging) ReleaseCapture ();
      return 0;
    case WM_CAPTURECHANGED:
      dragging = false;
      return 0;
    case WM_MOUSEWHEEL:
      {
        wheel += GET_WHEEL_DELTA_WPARAM (wp);
        int turns = wheel / WHEEL_DELTA;
        wheel %= WHEEL_DELTA;
        UINT lines = 3;
        SystemParametersInfoW (SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
        if (turns)
          {
            auto steps = lines == WHEEL_PAGESCROLL ? surface.viewport (hwnd).first : lines;
            events.push_back ({scroll, {}, -int64_t (turns) * steps});
          }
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
      if (!composing && wp == 'X') { action ("commands"); return 0; }
      if (!composing && wp == 'W') { action ("copy"); return 0; }
      break;
    case WM_SYSCHAR:
      if (wp == 'x' || wp == 'X' || wp == 'w' || wp == 'W') return 0;
      break;
    case WM_KEYDOWN:
      {
        bool ctrl = GetKeyState (VK_CONTROL) < 0, shift = GetKeyState (VK_SHIFT) < 0;
        bool altgr = ctrl && GetKeyState (VK_RMENU) < 0;
        if (composing || wp == VK_PROCESSKEY || altgr) break;
        if (wp == VK_INSERT && (ctrl || shift)) { action (ctrl ? "copy" : "paste"); return 0; }
        if (wp == VK_DELETE && shift) { action ("cut"); return 0; }
        if (wp == VK_SPACE && ctrl) { action ("mark"); return 0; }
        if (auto token = special_key (wp))
          { action (token, int (shift) | (int (ctrl) << 1)); return 0; }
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
      composing = true;
      place_ime ();
      return 0;
    case WM_IME_COMPOSITION:
      {
        ImeContext context (hwnd);
        if (!context.value) break;
        composition (context.value, lp);
        return 0;
      }
    case WM_IME_ENDCOMPOSITION:
      composing = false;
      surface.set_composition (hwnd, {}, 0);
      return 0;
    case WM_IME_CHAR:
    case WM_CHAR:
      character (wchar_t (wp));
      return 0;
    case WM_UNICHAR:
      if (wp == UNICODE_NOCHAR) return TRUE;
      if (wp >= 0x10000 && wp <= 0x10ffff)
        {
          character (wchar_t (0xd800 + ((wp - 0x10000) >> 10)));
          character (wchar_t (0xdc00 + ((wp - 0x10000) & 0x3ff)));
        }
      else if (wp < 0x10000) character (wchar_t (wp));
      return 0;
    }
  return DefWindowProcW (hwnd, msg, wp, lp);
}

std::string_view
bytes (const uint8_t *s, size_t size)
{
  return {size ? reinterpret_cast<const char *> (s) : "", size};
}

struct Dialog
{
  std::wstring title, result;
  std::vector<std::wstring> choices;
  int picked = -1;
};

std::wstring
input_text (HWND input)
{
  int n = GetWindowTextLengthW (input);
  std::wstring result (n + 1, L'\0');
  int size = GetWindowTextW (input, result.data (), n + 1);
  result.resize (size);
  return result;
}

void
filter_choices (HWND dialog, const Dialog &data)
{
  auto text = input_text (GetDlgItem (dialog, ID_GUI_INPUT));
  auto list = GetDlgItem (dialog, ID_GUI_RESULTS);
  SendMessageW (list, WM_SETREDRAW, FALSE, 0);
  SendMessageW (list, LB_RESETCONTENT, 0, 0);
  for (size_t i = 0; i < data.choices.size (); ++i)
    {
      const auto &label = data.choices[i];
      if (!text.empty () && FindNLSStringEx (LOCALE_NAME_INVARIANT, FIND_FROMSTART | NORM_IGNORECASE,
          label.c_str (), int (label.size ()), text.c_str (), int (text.size ()), nullptr, nullptr, nullptr, 0) < 0)
        continue;
      auto row = SendMessageW (list, LB_ADDSTRING, 0, reinterpret_cast<LPARAM> (label.c_str ()));
      if (row >= 0) SendMessageW (list, LB_SETITEMDATA, row, LPARAM (i));
    }
  SendMessageW (list, LB_SETCURSEL, 0, 0);
  SendMessageW (list, WM_SETREDRAW, TRUE, 0);
  InvalidateRect (list, nullptr, TRUE);
}

INT_PTR CALLBACK
dialog_proc (HWND dialog, UINT msg, WPARAM wp, LPARAM lp)
try
{
  auto *data = reinterpret_cast<Dialog *> (GetWindowLongPtrW (dialog, DWLP_USER));
  if (msg == WM_INITDIALOG)
    {
      data = reinterpret_cast<Dialog *> (lp);
      SetWindowLongPtrW (dialog, DWLP_USER, lp);
      SetWindowTextW (dialog, data->title.c_str ());
      SendDlgItemMessageW (dialog, ID_GUI_INPUT, EM_SETLIMITTEXT, 8192, 0);
      if (!data->choices.empty ()) filter_choices (dialog, *data);
      return TRUE;
    }
  if (msg != WM_COMMAND || !data) return FALSE;
  if (LOWORD (wp) == IDCANCEL)
    { EndDialog (dialog, IDCANCEL); return TRUE; }
  if (LOWORD (wp) == ID_GUI_INPUT && HIWORD (wp) == EN_CHANGE && !data->choices.empty ())
    { filter_choices (dialog, *data); return TRUE; }
  if (LOWORD (wp) == IDOK || (LOWORD (wp) == ID_GUI_RESULTS && HIWORD (wp) == LBN_DBLCLK))
    {
      if (data->choices.empty ()) data->result = input_text (GetDlgItem (dialog, ID_GUI_INPUT));
      else
        {
          auto list = GetDlgItem (dialog, ID_GUI_RESULTS);
          auto row = SendMessageW (list, LB_GETCURSEL, 0, 0);
          if (row < 0) return TRUE;
          data->picked = int (SendMessageW (list, LB_GETITEMDATA, row, 0));
        }
      EndDialog (dialog, IDOK);
      return TRUE;
    }
  return FALSE;
}
catch (...) { EndDialog (dialog, IDCANCEL); return TRUE; }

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
int
cf_win_gui_open () noexcept
try
{
  auto window = std::make_unique<Window> ();
  if (!window->open ()) return 0;
  editor = std::move (window);
  return 1;
}
catch (...) { return 0; }

void cf_win_gui_close () { editor.reset (); }

int
cf_win_gui_next (uint8_t *fields) noexcept
try
{
  while (editor->events.empty ())
    {
      MSG message;
      if (!PeekMessageW (&message, nullptr, 0, 0, PM_REMOVE))
        {
          if (MsgWaitForMultipleObjectsEx (0, nullptr, 100, QS_ALLINPUT, MWMO_INPUTAVAILABLE) != WAIT_OBJECT_0)
            return idle;
          continue;
        }
      if (message.message == WM_QUIT) return quit;
      TranslateMessage (&message);
      DispatchMessageW (&message);
    }
  auto e = std::move (editor->events.front ());
  editor->events.pop_front ();
  editor->payload = std::move (e.text);
  int64_t words[] = {int64_t (editor->payload.size ()), e.value, e.flags};
  std::memcpy (fields, words, sizeof words);
  return e.kind;
}
catch (...) { return quit; }

int
cf_win_gui_payload (uint8_t *out, size_t count)
{
  if (count != editor->payload.size ()) return 0;
  std::memcpy (out, editor->payload.data (), count);
  return 1;
}

unsigned
cf_win_gui_viewport ()
{
  auto [rows, columns] = editor->surface.viewport (editor->hwnd);
  return (rows << 16) | std::min (columns, 65535U);
}

int
cf_win_gui_appearance (const char *font, int size, int numbers, int theme, const uint8_t *colors) noexcept
try { return editor->surface.appearance (wide (font).c_str (), size, numbers, theme, colors); }
catch (...) { return 0; }

void cf_win_gui_begin_rows () { editor->surface.begin_rows (); }

int
cf_win_gui_row (size_t from, size_t end, const uint8_t *s, size_t size) noexcept
try { editor->surface.add_row (from, end, bytes (s, size)); return 1; }
catch (...) { return 0; }

void
cf_win_gui_rows (size_t top, size_t total)
{
  editor->surface.publish_rows (top, total);
  SCROLLINFO info {sizeof info, SIF_RANGE | SIF_PAGE | SIF_POS};
  info.nMax = int (std::min (total ? total - 1 : 0, size_t (INT_MAX - 1)));
  info.nPos = int (std::min (top, size_t (info.nMax)));
  info.nPage = editor->surface.viewport (editor->hwnd).first;
  SetScrollInfo (editor->hwnd, SB_VERT, &info, TRUE);
}

int
cf_win_gui_present (size_t p, int64_t m, int reveal, int dirty, const char *name, const char *path,
                    const char *mode, const char *message) noexcept
try
{
  auto title = wide (name);
  auto caption = title + (dirty ? L" * — Rev Emacs" : L" — Rev Emacs");
  if (caption != editor->caption)
    {
      editor->caption = std::move (caption);
      SetWindowTextW (editor->hwnd, editor->caption.c_str ());
    }
  editor->surface.update (editor->hwnd, p, m, reveal, dirty, std::move (title),
                          wide (path), wide (mode), wide (message));
  editor->place_ime ();
  return 1;
}
catch (...) { return 0; }

int cf_win_gui_composing () { return editor->composing; }

void cf_win_gui_buffers_begin ()
{
  while (GetMenuItemCount (editor->buffers) > 0) DeleteMenu (editor->buffers, 0, MF_BYPOSITION);
}

void
cf_win_gui_buffer (unsigned slot, const char *name, int selected) noexcept
try
{
  if (slot > last_buffer - first_buffer) return;
  std::wstring label;
  for (auto c : wide (name))
    {
      if (c == L'&') label += L'&';
      label += c;
    }
  AppendMenuW (editor->buffers, MF_STRING | (selected ? MF_CHECKED : MF_UNCHECKED), first_buffer + slot, label.c_str ());
}
catch (...) {}

intptr_t
cf_win_gui_file (int save, const char *directory, const char *name) noexcept
try
{
  ComPtr<IFileDialog> dialog;
  auto cls = save ? CLSID_FileSaveDialog : CLSID_FileOpenDialog;
  if (FAILED (CoCreateInstance (cls, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS (dialog.GetAddressOf ())))) return -2;
  DWORD options = 0;
  dialog->GetOptions (&options);
  if (FAILED (dialog->SetOptions (options | FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR
                                  | (save ? FOS_PATHMUSTEXIST : FOS_FILEMUSTEXIST))))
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
cf_win_gui_confirm (const char *question) noexcept
try { return MessageBoxW (editor->hwnd, wide (question).c_str (), L"Rev Emacs",
                           MB_OKCANCEL | MB_DEFBUTTON2 | MB_ICONQUESTION) == IDOK; }
catch (...) { return 0; }

intptr_t
cf_win_gui_prompt (const char *title) noexcept
try
{
  Dialog data {wide (title)};
  if (DialogBoxParamW (GetModuleHandleW (nullptr), MAKEINTRESOURCEW (ID_GUI_PROMPT),
                      editor->hwnd, dialog_proc, reinterpret_cast<LPARAM> (&data)) != IDOK)
    return -1;
  editor->payload = utf8 (data.result);
  return intptr_t (editor->payload.size ());
}
catch (...) { return -1; }

int
cf_win_gui_pick (const char *title, const uint8_t *labels, size_t size) noexcept
try
{
  Dialog data {wide (title)};
  auto rest = bytes (labels, size);
  while (!rest.empty ())
    {
      auto end = rest.find ('\0');
      if (end == rest.npos) return -1;
      data.choices.push_back (wide (rest.substr (0, end)));
      rest.remove_prefix (end + 1);
    }
  if (data.choices.empty ()) return -1;
  if (DialogBoxParamW (GetModuleHandleW (nullptr), MAKEINTRESOURCEW (ID_GUI_PICKER),
                      editor->hwnd, dialog_proc, reinterpret_cast<LPARAM> (&data)) != IDOK)
    return -1;
  return data.picked;
}
catch (...) { return -1; }

int
cf_win_gui_copy (const uint8_t *text, size_t size) noexcept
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
cf_win_gui_paste () noexcept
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
  editor->payload = utf8 ({text, size_t (end - text)});
  return intptr_t (editor->payload.size ());
}
catch (...) { return -1; }
}
