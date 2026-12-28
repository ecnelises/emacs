// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win-process.h"
#include "chez-win-gui-resource.h"
#include <commctrl.h>
#include <cstdio>
#include <filesystem>
#include <fstream>

namespace {
using namespace rev::win;

struct WindowSearch
{
  DWORD pid;
  const wchar_t *kind;
  const wchar_t *caption;
  HWND result = nullptr;
};

BOOL CALLBACK
find_window (HWND window, LPARAM lp)
{
  auto &search = *reinterpret_cast<WindowSearch *> (lp);
  DWORD owner;
  GetWindowThreadProcessId (window, &owner);
  if (owner != search.pid) return TRUE;
  wchar_t kind[64], caption[512];
  if (!GetClassNameW (window, kind, 64) || std::wstring_view (kind) != search.kind) return TRUE;
  // EnumWindows can see a dialog while its controls are still being
  // created. Wait for initialization to finish before sending input.
  if (std::wstring_view (kind) == L"#32770" && !IsWindowVisible (window)) return TRUE;
  if (search.caption && (!GetWindowTextW (window, caption, 512)
                         || std::wstring_view (caption).find (search.caption) == std::wstring_view::npos))
    return TRUE;
  search.result = window;
  return FALSE;
}

struct Child
{
  Handle process;
  DWORD pid = 0;
  ~Child ()
  {
    if (process && WaitForSingleObject (process.value, 0) == WAIT_TIMEOUT)
      TerminateProcess (process.value, 1);
  }
  bool launch (const wchar_t *editor, const std::wstring &args, DWORD flags, WORD show)
  {
    PROCESS_INFORMATION result {};
    STARTUPINFOW startup {};
    startup.cb = sizeof startup;
    startup.dwFlags = STARTF_USESHOWWINDOW;
    startup.wShowWindow = show;
    auto line = quote_argument (editor) + args;
    if (!CreateProcessW (editor, line.data (), nullptr, nullptr, FALSE, flags,
                         nullptr, nullptr, &startup, &result)) return false;
    process.reset (result.hProcess);
    CloseHandle (result.hThread);
    pid = result.dwProcessId;
    return true;
  }
  bool start (const wchar_t *editor, const wchar_t *path, bool explicit_gui = false)
  {
    return launch (editor, (explicit_gui ? L" --gui -Q -- " : L" -Q -- ") + quote_argument (path),
                   CREATE_NO_WINDOW, SW_SHOWNOACTIVATE);
  }
  template<class Test> bool wait (Test test, DWORD timeout = 6000) const
  {
    auto start = GetTickCount64 ();
    do
      {
        if (test ()) return true;
        if (WaitForSingleObject (process.value, 0) != WAIT_TIMEOUT) return false;
        Sleep (15);
      }
    while (GetTickCount64 () - start < timeout);
    return false;
  }
  HWND find (const wchar_t *kind, const wchar_t *caption = nullptr) const
  {
    WindowSearch search {pid, kind, caption};
    EnumWindows (find_window, reinterpret_cast<LPARAM> (&search));
    return search.result;
  }
};

UINT
menu_item (HWND window, int menu, const wchar_t *label)
{
  auto handle = GetSubMenu (GetMenu (window), menu);
  // Activate the popup as the menu loop would before reading its entries.
  DWORD_PTR ignored;
  if (!SendMessageTimeoutW (window, WM_INITMENUPOPUP, reinterpret_cast<WPARAM> (handle),
                            MAKELPARAM (menu, 0), SMTO_ABORTIFHUNG, 2000, &ignored)) return 0;
  for (int i = 0, count = GetMenuItemCount (handle); i < count; ++i)
    {
      wchar_t text[128];
      if (GetMenuStringW (handle, i, text, 128, MF_BYPOSITION)
          && std::wstring_view (text).starts_with (label))
        return GetMenuItemID (handle, i);
    }
  return 0;
}

bool
command (HWND window, int menu, const wchar_t *label)
{
  auto item = menu_item (window, menu, label);
  return item && PostMessageW (window, WM_COMMAND, item, 0);
}

std::string
contents (const std::filesystem::path &file)
{
  // We poll while the editor saves. An ifstream can briefly deny the
  // delete sharing required by ReplaceFileW and break the very save
  // this check is waiting for.
  constexpr DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
  Handle in (CreateFileW (file.c_str (), GENERIC_READ, share, nullptr, OPEN_EXISTING, 0, nullptr));
  if (!in) return {};
  std::string bytes;
  char block[4096];
  DWORD got;
  while (ReadFile (in.value, block, sizeof block, &got, nullptr))
    {
      if (!got) return bytes;
      bytes.append (block, got);
    }
  return {};
}

// A copy of this probe is first on the fixture's PATH as git.exe.
// Hold the listing until the test submits a query in the live dialog.
int
slow_listing (const std::filesystem::path &root)
{
  std::ofstream (root / "started") << GetCurrentProcessId ();
  for (int n = 0; n < 600; ++n)
    {
      if (std::filesystem::exists (root / "release"))
        {
          constexpr char names[] = "a.txt\0项目-picked.cpp";
          return std::fwrite (names, 1, sizeof names, stdout) == sizeof names ? 0 : 1;
        }
      Sleep (15);
    }
  return 1;
}

int
failed (const char *message)
{
  std::fprintf (stderr, "%s\n", message);
  return 1;
}

// A shortcut with -nw must create a usable terminal even though the
// desktop supplied none. Read the actual screen, not a redirected pipe.
bool
desktop_terminal (const wchar_t *editor, const wchar_t *file)
{
  Child child;
  if (!child.launch (editor, L" -nw -Q -- " + quote_argument (file), 0, SW_HIDE)
      || !child.wait ([&] { return AttachConsole (child.pid); }))
    return false;
  constexpr DWORD share = FILE_SHARE_READ | FILE_SHARE_WRITE;
  COORD second {};
  if (!child.wait ([&] {
        Handle screen (CreateFileW (L"CONOUT$", GENERIC_READ, share, nullptr, OPEN_EXISTING, 0, nullptr));
        CONSOLE_SCREEN_BUFFER_INFO info;
        wchar_t row[128];
        DWORD count;
        if (!screen || !GetConsoleScreenBufferInfo (screen.value, &info)
            || !ReadConsoleOutputCharacterW (screen.value, row, 128, {0, info.srWindow.Top}, &count)
            || std::wstring_view (row, count).find (L"initial") == std::wstring_view::npos)
          return false;
        second = {0, SHORT (info.srWindow.Top + 1)};
        if (!ReadConsoleOutputCharacterW (screen.value, row, 128, second, &count)) return false;
        auto pos = std::wstring_view (row, count).find (L"last");
        if (pos == std::wstring_view::npos) return false;
        second.X = SHORT (pos + 1);
        return true;
      }))
    return false;
  Handle input (CreateFileW (L"CONIN$", GENERIC_WRITE, share, nullptr, OPEN_EXISTING, 0, nullptr));
  constexpr DWORD ctrl = LEFT_CTRL_PRESSED;
  struct Key { WORD code; wchar_t ch = 0; WORD repeat = 1; DWORD mods = 0; };
  // A console host can send virtual cursor keys with no UnicodeChar.
  // Combined repeat counts apply to the entire scalar or key sequence.
  constexpr Key movement[] = {
    {'A', L'a', 2}, {0, 0xd83d, 2}, {0, 0xde00, 2}, {VK_LEFT, 0, 2},
    {VK_SPACE, 0, 1, ctrl}, {VK_RIGHT}, {'1', L'!'},
    {VK_RIGHT, 0, 1, ctrl}, {'X', L'X'}, {VK_HOME}, {VK_DELETE, 0, 2}
  };
  constexpr Key edit[] = {
    {VK_F3}, {'3', L'#'}, {VK_F4},
    {'X', L'\030', 1, ctrl}, {'S', L'\023', 1, ctrl},
    {'X', L'\030', 1, ctrl}, {'C', L'\003', 1, ctrl}
  };
  DWORD count, code;
  // Drag across the middle two letters of "last" on the second row.
  INPUT_RECORD drag[3] {};
  for (int i = 0; i < 3; ++i)
    {
      drag[i].EventType = MOUSE_EVENT;
      auto &event = drag[i].Event.MouseEvent;
      event.dwMousePosition = second;
      if (i) event.dwMousePosition.X += 2;
      if (i != 2) event.dwButtonState = FROM_LEFT_1ST_BUTTON_PRESSED;
      if (i == 1) event.dwEventFlags = MOUSE_MOVED;
    }
  auto send = [&] (INPUT_RECORD *data, DWORD size) {
    return WriteConsoleInputW (input.value, data, size, &count) && count == size;
  };
  auto send_keys = [&]<size_t N> (const Key (&sequence)[N]) {
    INPUT_RECORD keys[N] {};
    for (size_t i = 0; i < N; ++i)
      {
        keys[i].EventType = KEY_EVENT;
        auto &key = keys[i].Event.KeyEvent;
        key.bKeyDown = TRUE;
        key.wRepeatCount = sequence[i].repeat;
        key.dwControlKeyState = sequence[i].mods;
        key.wVirtualKeyCode = sequence[i].code;
        key.uChar.UnicodeChar = sequence[i].ch;
      }
    return send (keys, DWORD (N));
  };
  return input && send_keys (movement) && send (drag, 3) && send_keys (edit)
    && WaitForSingleObject (child.process.value, 6000) == WAIT_OBJECT_0
    && GetExitCodeProcess (child.process.value, &code) && code == 0;
}
}

int
wmain (int argc, wchar_t **argv)
{
  if (std::filesystem::path (argv[0]).stem () == L"git")
    {
      for (int i = 1; i + 1 < argc; ++i)
        if (std::wstring_view (argv[i]) == L"-C") return slow_listing (argv[i + 1]);
      return 2;
    }
  if (argc == 5 && std::wstring_view (argv[3]) == L"--picker")
    {
      Child child;
      if (!child.launch (argv[1], L" --script " + quote_argument (argv[2]) + L" "
                         + quote_argument (argv[4]) + L" --check", CREATE_NO_WINDOW, SW_SHOWNOACTIVATE))
        return failed ("Could not start the picker test");
      auto pick = [&] (const wchar_t *title, UINT key) {
        HWND dialog = nullptr;
        if (!child.wait ([&] { return (dialog = child.find (L"#32770", title)) != nullptr; })) return false;
        return (!key || PostMessageW (GetDlgItem (dialog, ID_GUI_INPUT), WM_KEYDOWN, key, 1))
          && PostMessageW (dialog, WM_COMMAND, key ? IDOK : IDCANCEL, 0);
      };
      DWORD code;
      if (!pick (L"Picker tail", VK_UP) || !pick (L"Picker replace", VK_DOWN)
          || !pick (L"Picker shorten", VK_DOWN) || !pick (L"Picker empty", 0)
          || !pick (L"Picker reopen", VK_UP)
          || WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
          || !GetExitCodeProcess (child.process.value, &code) || code != 0)
        return failed ("Could not navigate the virtual list across model changes");
      return 0;
    }
  if (argc != 4) return 2;
  SetThreadDpiAwarenessContext (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  Child child;
  std::filesystem::path file (argv[2]);
  HWND editor = nullptr;
  if (!child.start (argv[1], argv[2])
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", file.filename ().c_str ()); return editor; }))
    return failed ("The Windows GUI did not open the Unicode file");
  if (!GetClassLongPtrW (editor, GCLP_HICON))
    return failed ("The editor did not load its application icon");
  auto click = [&] (int x, int y = 15) {
    auto dpi = GetDpiForWindow (editor);
    LPARAM pos = MAKELPARAM (MulDiv (x, dpi, 96), MulDiv (y, dpi, 96));
    return PostMessageW (editor, WM_LBUTTONDOWN, MK_LBUTTON, pos)
      && PostMessageW (editor, WM_LBUTTONUP, 0, pos);
  };
  if (std::wstring_view (argv[3]) == L"--window")
    {
      auto submenu = GetSubMenu (GetMenu (editor), 2);
      auto checked = [&] (int row) {
        return (GetMenuState (submenu, row, MF_BYPOSITION) & MF_CHECKED) != 0;
      };
      if (!submenu || GetMenuItemCount (submenu) != 0)
        return failed ("An unopened buffer menu was already built");
      const wchar_t *label = L"窗口 && 编辑 😀.txt";
      if (!menu_item (editor, 2, label) || GetMenuItemCount (submenu) != 1 || !checked (0))
        return failed ("Opening Buffers did not show the selected Unicode file");
      if (!PostMessageW (editor, WM_CHAR, L'A', 1)
          || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L".txt *"); })
          || !command (editor, 0, L"&New buffer")
          || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); })
          || GetMenuItemCount (submenu) != 1)
        return failed ("Background tab changes eagerly rebuilt the Buffers popup");
      if (!command (editor, 2, L"窗口 && 编辑 😀.txt   ●")
          || GetMenuItemCount (submenu) != 2 || checked (0) || !checked (1)
          || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L".txt *"); })
          || !command (editor, 0, L"&Save\t")
          || !child.wait ([&] { return contents (file) == "Ainitial\r\n"; }))
        return failed ("Reopening Buffers lost the modified state, selection or slot");

      // All tabs and panes share one HWND. Move away without an
      // END message. The next Home must reach the new view.
      auto switch_during_preedit = [&] (int x, int y) {
        return PostMessageW (editor, WM_IME_STARTCOMPOSITION, 0, 0) && click (x, y)
          && child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); });
      };
      auto scratch = [&] {
        return command (editor, 2, L"*scratch*")
          && child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); });
      };
      auto save = [&] (const char *expected) {
        return command (editor, 0, L"&Save\t")
          && child.wait ([&] { return contents (file) == expected; });
      };
      if (!scratch () || !switch_during_preedit (60, 15)
          || !PostMessageW (editor, WM_KEYDOWN, VK_HOME, 1)
          || !PostMessageW (editor, WM_CHAR, L'!', 1) || !save ("!Ainitial\r\n"))
        return failed ("A preedit in the old tab swallowed navigation in the new one");
      if (!command (editor, 3, L"Split ri&ght") || !command (editor, 3, L"&Next pane")
          || !scratch () || !switch_during_preedit (200, 68)
          || !PostMessageW (editor, WM_KEYDOWN, VK_HOME, 1)
          || !PostMessageW (editor, WM_IME_CHAR, L'文', 1) || !save ("文!Ainitial\r\n"))
        return failed ("A preedit in the other pane survived the click");
      if (!command (editor, 3, L"&Keep only this pane")
          || !PostMessageW (editor, WM_IME_STARTCOMPOSITION, 0, 0)
          || !PostMessageW (editor, WM_KILLFOCUS, 0, 0)
          || !PostMessageW (editor, WM_SETFOCUS, 0, 0)
          || !PostMessageW (editor, WM_KEYDOWN, VK_HOME, 1)
          || !PostMessageW (editor, WM_CHAR, L'?', 1) || !save ("?文!Ainitial\r\n"))
        return failed ("Focus loss left the IME blocking navigation");
      if (!PostMessageW (editor, WM_SYSCHAR, L'3', 1)) return failed ("No numeric argument");
      for (wchar_t c : std::wstring_view (L"😀")) PostMessageW (editor, WM_IME_CHAR, c, 1);
      if (!save ("?😀文!Ainitial\r\n") || !command (editor, 1, L"&Undo")
          || !save ("?文!Ainitial\r\n"))
        return failed ("An IME commit was repeated by an editor argument or merged with typing");
      if (!command (editor, 0, L"&Close buffer")
          || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); })
          || !menu_item (editor, 2, L"*scratch*") || GetMenuItemCount (submenu) != 1 || !checked (0))
        return failed ("Buffers retained a closed file or used the wrong selection");
      DWORD code;
      if (!PostMessageW (editor, WM_CLOSE, 0, 0)
          || WaitForSingleObject (child.process.value, 5000) != WAIT_OBJECT_0
          || !GetExitCodeProcess (child.process.value, &code) || code)
        return failed ("The Windows menu test left a dirty buffer");
      return 0;
    }

  for (wchar_t c : std::wstring_view (L"中文😀"))
    PostMessageW (editor, WM_CHAR, c, 0);
  PostMessageW (editor, WM_KEYDOWN, VK_LEFT, 0);
  PostMessageW (editor, WM_CHAR, L'!', 0);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\n"; }))
    return failed ("Unicode insertion, caret movement or CRLF save failed");

  if (!command (editor, 1, L"&Undo") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文😀initial\r\n"; }))
    return failed ("GUI undo did not restore the previous edit");
  if (!command (editor, 1, L"&Redo") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\n"; }))
    return failed ("GUI redo did not restore the edit");

  HWND dialog = nullptr;
  DWORD_PTR result;
  auto answer = [&] (int id) {
    HWND button = nullptr;
    return child.wait ([&] {
      dialog = child.find (L"#32770", L"Rev Emacs");
      button = dialog ? GetDlgItem (dialog, id) : nullptr;
      return button && IsWindowVisible (button) && IsWindowEnabled (button);
    }) && PostMessageW (button, BM_CLICK, 0, 0);
  };
  auto execute = [&] (const wchar_t *name, bool probe = false) {
    auto issue = [] (const char *why) { std::fprintf (stderr, "Picker: %s\n", why); return false; };
    HWND input = nullptr;
    if (!command (editor, 1, L"&Commands")
        || !child.wait ([&] {
             dialog = child.find (L"#32770", L"M-x");
             input = dialog ? FindWindowExW (dialog, nullptr, L"Edit", nullptr) : nullptr;
             return input && IsWindowVisible (input) && IsWindowEnabled (input);
           }))
      return issue ("dialog did not open");
    auto list = GetDlgItem (dialog, ID_GUI_RESULTS);
    if (!list || !SendMessageTimeoutW (list, LVM_GETITEMCOUNT, 0, 0, SMTO_ABORTIFHUNG, 2000, &result)
        || LRESULT (result) <= 0)
      return issue ("no initial choices");
    if (probe)
      {
        if (!(GetWindowLongPtrW (list, GWL_STYLE) & LVS_OWNERDATA)) return issue ("expected a virtual list");
        RECT before, frame;
        GetWindowRect (list, &before);
        GetWindowRect (dialog, &frame);
        if (!SetWindowPos (dialog, nullptr, 0, 0, frame.right - frame.left + 80,
                           frame.bottom - frame.top + 60, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)
            || !child.wait ([&] {
                 RECT after;
                 return GetWindowRect (list, &after) && after.right - after.left > before.right - before.left
                        && after.bottom - after.top > before.bottom - before.top;
               })) return issue ("list did not grow with dialog");
        if (!PostMessageW (input, WM_KEYDOWN, VK_DOWN, 1)
            || !child.wait ([&] {
                 return SendMessageTimeoutW (list, LVM_GETNEXTITEM, WPARAM (-1), LVNI_SELECTED,
                                             SMTO_ABORTIFHUNG, 2000, &result) && result == 1;
               })) return issue ("Down did not select the next row");
        if (!SendMessageTimeoutW (input, WM_SETTEXT, 0, reinterpret_cast<LPARAM> (L"无结果😀xyzzy"),
                                  SMTO_ABORTIFHUNG, 2000, &result)
            || !child.wait ([&] {
                 wchar_t count[64];
                 return SendMessageTimeoutW (list, LVM_GETITEMCOUNT, 0, 0, SMTO_ABORTIFHUNG, 2000, &result)
                        // M-x keeps the "No matching command" explanation.
                        && result == 1 && SendMessageTimeoutW (GetDlgItem (dialog, ID_GUI_COUNT), WM_GETTEXT,
                           64, reinterpret_cast<LPARAM> (count), SMTO_ABORTIFHUNG, 2000, &result)
                        && std::wstring_view (count) == L"0 matches";
               })) return issue ("unmatched query did not clear the results");
      }
    return SendMessageTimeoutW (input, WM_SETTEXT, 0, reinterpret_cast<LPARAM> (name),
                                SMTO_ABORTIFHUNG, 2000, &result) && result
           && PostMessageW (dialog, WM_COMMAND, IDOK, 0)
           && child.wait ([&] { return !IsWindow (dialog); });
  };
  if (std::wstring_view (argv[3]) == L"--project")
    {
      auto root = file.parent_path ();
      auto scan = [&] {
        return execute (L"project-find-file") && child.wait ([&] {
          dialog = child.find (L"#32770", L"Reading project files");
          return dialog && !contents (root / "started").empty ();
        });
      };
      if (!scan () || !PostMessageW (dialog, WM_COMMAND, IDCANCEL, 0)
          || !child.wait ([&] { return !IsWindow (dialog) && IsWindowEnabled (editor); }, 2000))
        return failed ("Cannot cancel a pending Git listing");
      auto first = contents (root / "started");
      if (!scan () || !child.wait ([&] {
            auto second = contents (root / "started");
            return !second.empty () && first != second;
          }))
        return failed ("Cannot restart a cancelled project picker");
      auto input = GetDlgItem (dialog, ID_GUI_INPUT);
      if (!SendMessageTimeoutW (input, WM_SETTEXT, 0, reinterpret_cast<LPARAM> (L"项目"),
                                SMTO_ABORTIFHUNG, 2000, &result) || !result
          || !PostMessageW (dialog, WM_COMMAND, IDOK, 0))
        return failed ("Cannot submit a query before Git exits");
      std::ofstream (root / "release") << "go";
      if (!child.wait ([&] { return child.find (L"RevEmacs.Editor", L"项目-picked.cpp"); }))
        return failed ("The pending Unicode query did not select the matching file");
      DWORD code;
      if (!PostMessageW (editor, WM_CLOSE, 0, 0)
          || WaitForSingleObject (child.process.value, 5000) != WAIT_OBJECT_0
          || !GetExitCodeProcess (child.process.value, &code) || code)
        return failed ("The picker left the editor in a modified state");
      return 0;
    }
  if (!execute (L"buffer end-of", true))
    return failed ("The command picker did not accept a query");
  PostMessageW (editor, WM_CHAR, L'Z', 0);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ"; }))
    return failed ("The selected Scheme command did not move to the end of the document");
  // A prefix count repeats the literal text in one transaction. It
  // must not generate closing delimiters or run the event three times.
  if (!PostMessageW (editor, WM_SYSCHAR, L'3', 1)
      || !PostMessageW (editor, WM_CHAR, L'(', 1)
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ((("; })
      || !command (editor, 1, L"&Undo") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ"; }))
    return failed ("Meta-3 did not repeat a literal character in a single edit");

  // Windows can combine repeated keystrokes in one message. A UTF-16
  // surrogate pair is one character even when both halves are repeated.
  PostMessageW (editor, WM_CHAR, L'a', 3);
  for (wchar_t c : std::wstring_view (L"😀")) PostMessageW (editor, WM_CHAR, c, 2);
  PostMessageW (editor, WM_UNICHAR, 0x1f341, 2);
  PostMessageW (editor, WM_KEYDOWN, VK_LEFT, 4);
  PostMessageW (editor, WM_CHAR, L'*', 2);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZaaa**😀😀🍁🍁"; }))
    return failed ("Repeated Unicode input or movement lost keystrokes");
  PostMessageW (editor, WM_KEYDOWN, VK_END, 1);
  PostMessageW (editor, WM_KEYDOWN, VK_BACK, 9);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ"; }))
    return failed ("Repeated backspace did not remove whole characters");

  PostMessageW (editor, WM_SYSCHAR, L'b', 0);
  PostMessageW (editor, WM_CHAR, L'?', 0);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\n?Z"; })
      || !command (editor, 1, L"&Undo"))
    return failed ("Meta-b did not move back one word");
  PostMessageW (editor, WM_SYSCHAR, L'<', 0);
  PostMessageW (editor, WM_SYSCHAR, L'>', 0);
  PostMessageW (editor, WM_SYSCHAR, L'b', 0);
  PostMessageW (editor, WM_SYSCHAR, L'f', 0);
  PostMessageW (editor, WM_CHAR, L'!', 0);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ!"; }))
    return failed ("Meta-f did not move forward to the end of the word");
  if (!command (editor, 1, L"&Undo") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ"; }))
    return failed ("Undo or save failed after Meta-f");
  PostMessageW (editor, WM_SYSCHAR, L':', 0);
  if (!child.wait ([&] { dialog = child.find (L"#32770", L"Eval Scheme"); return dialog; })
      || !PostMessageW (dialog, WM_COMMAND, IDCANCEL, 0) || !child.wait ([&] { return !IsWindow (dialog); }))
    return failed ("Meta-colon did not open the Scheme prompt");

  if (!command (editor, 0, L"&New buffer")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); }))
    return failed ("The Windows GUI did not create a second buffer");
  auto drag_border = [&] (bool vertical) {
    RECT box {};
    if (!GetClientRect (editor, &box)) return false;
    int dpi = GetDpiForWindow (editor);
    int x = vertical ? box.right / 2 : MulDiv (100, dpi, 96);
    int y = vertical ? MulDiv (128, dpi, 96) : (box.bottom + MulDiv (52, dpi, 96)) / 2;
    if (!PostMessageW (editor, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM (x, y))) return false;
    for (int i = 0; i < 4; ++i)
      {
        (vertical ? x : y) -= MulDiv (40, dpi, 96);
        if (!PostMessageW (editor, WM_MOUSEMOVE, MK_LBUTTON, MAKELPARAM (x, y))) return false;
      }
    return PostMessageW (editor, WM_LBUTTONUP, 0, MAKELPARAM (x, y)) != FALSE;
  };
  if (!click (60) || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); }))
    return failed ("Clicking the file tab did not switch documents");
  if (!click (260) || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); }))
    return failed ("Clicking the scratch tab did not switch documents");
  if (!command (editor, 2, file.filename ().c_str ())
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); }))
    return failed ("The Windows GUI did not switch back to the file buffer");
  PostMessageW (editor, WM_CHAR, L'?', 0);
  if (!click (197) || !answer (IDCANCEL)
      || !child.wait ([&] { return !IsWindow (dialog); })
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ?"; }))
    return failed ("Cancelling a tab close lost the pending edit");
  if (!command (editor, 1, L"&Undo") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ"; })
      || !command (editor, 3, L"Split ri&ght")
      || !command (editor, 3, L"&Next pane")
      || !click (260) || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); })
      || !click (100, 68)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); })
      || !drag_border (true) || !click (400, 100)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); })
      || !command (editor, 3, L"Ba&lance panes") || !click (400, 100)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); })
      || !click (610, 68) || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); })
      || !command (editor, 3, L"&Close pane")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); }))
    return failed ("Changing, resizing or balancing the side-by-side panes failed");
  if (!command (editor, 3, L"Split &below") || !command (editor, 3, L"&Next pane")
      || !command (editor, 2, L"*scratch*")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); })
      || !click (100, 68)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); })
      || !drag_border (false) || !click (100, 275)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); })
      || !command (editor, 3, L"&Keep only this pane")
      || !click (407) || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); }))
    return failed ("Closing a clean tab did not return to the file");

  if (!command (editor, 3, L"Zoom &in") || !command (editor, 3, L"&Reset zoom")
      || !execute (L"set-frame-font"))
    return failed ("The Windows view menu did not open");
  if (!child.wait ([&] {
        dialog = child.find (L"#32770", L"Font family");
        auto list = dialog ? GetDlgItem (dialog, ID_GUI_RESULTS) : nullptr;
        return list && SendMessageTimeoutW (list, LVM_GETITEMCOUNT, 0, 0, SMTO_ABORTIFHUNG, 2000, &result)
               && result > 5;
      }))
    return failed ("The font picker did not load installed font families");
  PostMessageW (dialog, WM_COMMAND, IDOK, 0);
  if (!child.wait ([&] { return !IsWindow (dialog); }))
    return failed ("Font selection did not close the dialog");

  auto enter = [&] (std::wstring_view line) {
    for (auto c : line) PostMessageW (editor, WM_CHAR, c, 0);
    PostMessageW (editor, WM_KEYDOWN, VK_RETURN, 0);
  };
  if (!command (editor, 3, L"Project &terminal")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*term:"); }))
    return failed ("The project terminal did not open in a buffer");
  enter (LR"(echo ready>"%TEST_OUTPUT_DIR%\shell-ready")");
  auto output = file.parent_path ();
  if (!child.wait ([&] { return contents (output / L"shell-ready") == "ready\r\n"; }))
    return failed ("Terminal keyboard input did not reach the child shell");
  if (!command (editor, 3, L"Scheme RE&PL")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*REPL:"); }))
    return failed ("Scheme did not open alongside the existing terminal");
  enter (LR"((with-output-to-file (path-build (getenv "TEST_OUTPUT_DIR") "repl-ready") (lambda () (display (+ 20 22)))))");
  if (!child.wait ([&] { return contents (output / L"repl-ready") == "42"; }))
    return failed ("The embedded executable did not run the Scheme REPL");
  if (!command (editor, 0, L"&Close buffer")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*term:"); })
      || !command (editor, 0, L"&Close buffer")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); }))
    return failed ("Closing the terminal buffers did not restore the document");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  DWORD code;
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("The Windows GUI did not close cleanly");
  if (!child.start (argv[1], argv[2], true)
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", file.filename ().c_str ()); return editor; }))
    return failed ("Explicit --gui did not open the same editor");
  // Reopening remembers the last cursor position on the second line.
  PostMessageW (editor, WM_KEYDOWN, VK_UP, 0);
  PostMessageW (editor, WM_KEYDOWN, VK_HOME, 0);
  PostMessageW (editor, WM_CHAR, L'!', 0);
  if (!PostMessageW (editor, WM_CLOSE, 0, 0) || !answer (IDCANCEL)
      || !child.wait ([&] { return !IsWindow (dialog) && IsWindowEnabled (editor); }))
    return failed ("Cannot cancel the save prompt on close");
  if (contents (file) != "中文!😀initial\r\nZ" || !IsWindow (editor))
    return failed ("Cancelling close did not keep the unsaved document open");
  if (!PostMessageW (editor, WM_CLOSE, 0, 0) || !answer (IDYES)
      || WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code
      || contents (file) != "!中文!😀initial\r\nZ")
    return failed ("Save on close lost edits");
  auto tasks = output / L"任务.md";
  std::ofstream (tasks, std::ios::binary) << "- [ ] 中文\r\n- [ ] two";
  if (!child.start (argv[1], tasks.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"任务.md"); return editor; })
      || !execute (L"mark-whole-buffer") || !execute (L"markdown-toggle-gfm-checkbox")
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (tasks) == "- [x] 中文\r\n- [x] two"; }))
    return failed ("Cannot change Markdown tasks through the command picker");
  if (!execute (L"end-of-buffer") || !PostMessageW (editor, WM_KEYDOWN, VK_RETURN, 1)
      || !PostMessageW (editor, WM_CHAR, L'A', 1) || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (tasks) == "- [x] 中文\r\n- [x] two\r\n- [ ] A"; }))
    return failed ("Markdown Return lost the task prefix or the line ending");
  if (!execute (L"mark-whole-buffer") || !PostMessageW (editor, WM_SYSCHAR, L';', 1)
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (tasks) == "<!-- - [x] 中文\r\n- [x] two\r\n- [ ] A -->"; })
      || !execute (L"mark-whole-buffer") || !execute (L"uncomment-region")
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (tasks) == "- [x] 中文\r\n- [x] two\r\n- [ ] A"; }))
    return failed ("Markdown comments did not round trip through Meta-semicolon");
  // Exercise the Scheme ring through the menu without touching the
  // user's Windows clipboard or injecting synthetic system-wide keys.
  if (!execute (L"mark-whole-buffer") || !command (editor, 1, L"&Kill region")
      || !PostMessageW (editor, WM_CHAR, L'!', 1) || !command (editor, 1, L"&Yank")
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (tasks) == "!- [x] 中文\r\n- [x] two\r\n- [ ] A"; }))
    return failed ("The kill ring lost a region, its Unicode text or its line endings");
  auto guide = output / L"参考 文档.md";
  std::ofstream (guide, std::ios::binary) << "# Guide\r\n## Quick start\r\nbody\r\n";
  for (wchar_t c : std::wstring_view (L" [go](参考%20文档.md#quick-start)"))
    PostMessageW (editor, WM_CHAR, c, 1);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (tasks).ends_with (" [go](参考%20文档.md#quick-start)"); })
      || !execute (L"markdown-follow-thing-at-point")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", guide.filename ().c_str ()); })
      || !PostMessageW (editor, WM_CHAR, L'!', 1) || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (guide) == "# Guide\r\n!## Quick start\r\nbody\r\n"; })
      || !PostMessageW (editor, WM_SYSCHAR, L',', 1)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", tasks.filename ().c_str ()); }))
    return failed ("Markdown could not visit a local heading and return to the original file");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the Markdown file");
  auto block = output / L"代码.md";
  std::string original = "~~~ocaml\r\nlet a = 1\r\n~~~\r\n";
  std::ofstream (block, std::ios::binary) << original;
  if (!child.start (argv[1], block.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"代码.md"); return editor; })
      || !execute (L"markdown-edit-code-block")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"Markdown Src ocaml"); })
      || !PostMessageW (editor, WM_CHAR, L'X', 1) || !command (editor, 0, L"&Save\t")
      || !PostMessageW (editor, WM_CHAR, L'Y', 1) || !execute (L"markdown-edit-code-block-abort")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"代码.md"); })
      || contents (block) != original || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (block) == "~~~ocaml\r\nXlet a = 1\r\n~~~\r\n"; }))
    return failed ("Save did not apply just the requested source edits to Markdown");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close a Markdown source edit");
  auto table = output / L"表格.md";
  std::ofstream (table, std::ios::binary) << "名字|值\r\n---|---:\r\n中文|1";
  if (!child.start (argv[1], table.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"表格.md"); return editor; })
      || !PostMessageW (editor, WM_KEYDOWN, VK_TAB, 1)
      || !PostMessageW (editor, WM_KEYDOWN, VK_RETURN, 1)
      || !PostMessageW (editor, WM_CHAR, L'2', 1)
      || !execute (L"markdown-table-align") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] {
           return contents (table) == "| 名字 |   值 |\r\n| ---- | ---: |\r\n| 中文 |   21 |";
         }))
    return failed ("Markdown table navigation lost a cell, display width or CRLF");
  if (!execute (L"end-of-buffer") || !PostMessageW (editor, WM_KEYDOWN, VK_F3, 1)
      || !PostMessageW (editor, WM_CHAR, L'λ', 1)
      || !PostMessageW (editor, WM_KEYDOWN, VK_F4, 2) || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (table).ends_with ("21 |λλλ"); }))
    return failed ("F3 and repeated F4 did not record and replay a keyboard macro");
  auto reply = [&] (const wchar_t *title, const wchar_t *text) {
    HWND input = nullptr;
    return child.wait ([&] {
      dialog = child.find (L"#32770", title);
      input = dialog ? FindWindowExW (dialog, nullptr, L"Edit", nullptr) : nullptr;
      return input && IsWindowVisible (input) && IsWindowEnabled (input);
    }) && SendMessageTimeoutW (input, WM_SETTEXT, 0, reinterpret_cast<LPARAM> (text),
                               SMTO_ABORTIFHUNG, 2000, &result) && result
      && PostMessageW (dialog, WM_COMMAND, IDOK, 0)
      && child.wait ([&] { return !IsWindow (dialog); });
  };
  if (!execute (L"insert-kbd-macro") || !reply (L"Macro name", L"add-lambda")
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] {
           return contents (table).find ("(define-keyboard-macro! \"add-lambda\"") != std::string::npos;
         })
      || !command (editor, 1, L"&Undo") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (table).ends_with ("21 |λλλ"); }))
    return failed ("Could not export and undo a recorded keyboard macro");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the Markdown table");
  auto notes = output / L"笔记.org";
  std::ofstream (notes, std::ios::binary) << "* Keep\r\n";
  if (!child.start (argv[1], notes.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"笔记.org"); return editor; })
      || !execute (L"org-capture") || !reply (L"Org capture", L"t")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"CAPTURE-"); })
      || !PostMessageW (editor, WM_CHAR, L'中', 1) || !execute (L"beginning-of-buffer")
      || !PostMessageW (editor, WM_KEYDOWN, VK_END, 1) || !PostMessageW (editor, WM_CHAR, L'!', 1)
      || !execute (L"org-capture-finalize")
      || !child.wait ([&] { return contents (notes) == "* Keep\r\n* TODO 中!\r\n"
                                   && !child.find (L"RevEmacs.Editor", L"CAPTURE-"); }))
    return failed ("The Org capture draft lost focus, narrowing or CRLF on finish");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close after Org capture");
  auto prose = output / L"段落.md";
  std::string lead = "> - [ ] 中文 " + std::string (56, 'x');
  std::ofstream (prose, std::ios::binary) << lead << " end\r\n> - [x] next";
  if (!child.start (argv[1], prose.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"段落.md"); return editor; })
      || !execute (L"markdown-fill-paragraph") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (prose) == lead + "\r\n>       end\r\n> - [x] next"; }))
    return failed ("Markdown fill lost the quote, task indentation or display width");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the Markdown paragraph");
  auto manual = output / L"手册.scrbl";
  std::string section = "@section{界面}\r\ntext\r\n@subsection{Child}\r\nbody\r\n";
  std::ofstream (manual, std::ios::binary) << section << "@section{Next}\r\n";
  if (!child.start (argv[1], manual.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"手册.scrbl"); return editor; })
      || !PostMessageW (editor, WM_KEYDOWN, VK_TAB, 1)
      || !PostMessageW (editor, WM_KEYDOWN, VK_DOWN, 1)
      || !PostMessageW (editor, WM_CHAR, L'!', 1) || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (manual) == section + "!@section{Next}\r\n"; }))
    return failed ("Down did not skip the folded Scribble section");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the Scribble manual");
  auto source = output / L"交互.scm";
  std::string program = "(define n 967)\r\n"
                        "(with-output-to-file \"inferior-ready\" (lambda () (display (+ n 33))))\r\n";
  std::ofstream (source, std::ios::binary) << program;
  if (!child.start (argv[1], source.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"交互.scm"); return editor; })
      || !execute (L"eldoc-doc-buffer")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*eldoc*"); })
      || !PostMessageW (editor, WM_CHAR, L'q', 1)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"交互.scm"); })
      || !execute (L"scheme-send-definition") || !answer (IDOK)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scheme:"); })
      || !execute (L"term-switch-to-source")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"交互.scm"); })
      || !execute (L"end-of-buffer") || !execute (L"scheme-send-last-sexp") || !answer (IDOK)
      || !child.wait ([&] { return contents (output / L"inferior-ready") == "1000"; })
      || !command (editor, 0, L"&Close buffer")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"交互.scm"); })
      || contents (source) != program)
    return failed ("Sending Scheme forms did not preserve the ConPTY session and source");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the Scheme source");
  auto completion = output / L"补全.rkt";
  std::string prefix = "#lang racket\r\n(define (duplicate x) x)\r\ndupl";
  std::ofstream (completion, std::ios::binary) << prefix;
  if (!child.start (argv[1], completion.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"补全.rkt"); return editor; })
      || !execute (L"end-of-buffer") || !PostMessageW (editor, WM_CHAR, L'i', 1)
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"补全.rkt *"); }))
    return failed ("Cannot type a completion prefix");
  // Allow the regular desktop idle timeout to offer the local name.
  if (WaitForSingleObject (child.process.value, 450) != WAIT_TIMEOUT
      || !PostMessageW (editor, WM_KEYDOWN, VK_TAB, 1)
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (completion) == prefix + "icate"; })
      || !command (editor, 1, L"&Undo") || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (completion) == prefix + "i"; }))
    return failed ("Tab did not complete the Racket name in one undo step");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the Racket completion buffer");
  auto wide_file = output / L"wide.txt";
  std::string long_line (350, 'x');
  long_line += "\r\na b\r\n\r\n";
  std::ofstream (wide_file, std::ios::binary) << '\t' << long_line;
  if (!child.start (argv[1], wide_file.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"wide.txt"); return editor; }))
    return failed ("Cannot open a wide line");
  // The same mouse position must select the same character before
  // and after replacing the initial tab by its eight space equivalent.
  auto type_at_column = [&] {
    return click (250, 69) && PostMessageW (editor, WM_CHAR, L'!', 1)
      && command (editor, 0, L"&Save\t")
      && child.wait ([&] { return contents (wide_file).find ('!') != std::string::npos; });
  };
  if (!execute (L"whitespace-newline-mode") || !execute (L"whitespace-mode")
      || !execute (L"indent-bars-mode") || !type_at_column ())
    return failed ("Cannot click past a marked tab");
  auto initial_column = contents (wide_file).find ('!');
  if (!initial_column || !command (editor, 1, L"&Undo") || !execute (L"untabify")
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (wide_file) == "        " + long_line; })
      || !type_at_column () || contents (wide_file).find ('!') != initial_column + 7
      || !command (editor, 1, L"&Undo") || !command (editor, 0, L"&Save\t"))
    return failed ("DirectWrite tab positions disagree with untabify");
  long_line.insert (0, 8, ' ');
  if (!child.wait ([&] { return contents (wide_file) == long_line; }))
    return failed ("Could not undo a click past a tab");
  UINT columns = 3;
  SystemParametersInfoW (SPI_GETWHEELSCROLLCHARS, 0, &columns, 0);
  auto turns = columns ? 1 + 64 / columns : 16;
  PostMessageW (editor, WM_MOUSEHWHEEL, MAKEWPARAM (0, turns * WHEEL_DELTA), 0);
  if (!click (126, 69) || !PostMessageW (editor, WM_CHAR, L'!', 0)
      || !command (editor, 0, L"&Save\t")
      || !child.wait ([&] {
        auto text = contents (wide_file);
        auto at = text.find ('!');
        return at != text.npos && (columns ? at >= 60 : at < 60) && text.erase (at, 1) == long_line;
      }))
    return failed ("Horizontal wheel motion and mouse hit testing disagree");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the wide file");
  // Half a turn of zoom must not consume the remaining scroll delta.
  auto tall = output / L"tall.txt";
  std::ofstream (tall, std::ios::binary) << std::string (1000, '\n');
  SCROLLINFO bar {sizeof bar, SIF_POS | SIF_PAGE | SIF_RANGE};
  auto position = [&] { return GetScrollInfo (editor, SB_VERT, &bar) && bar.nMax >= 999 && bar.nPage; };
  if (!child.start (argv[1], tall.c_str ())
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"tall.txt"); return editor && position (); }))
    return failed ("Cannot open a long file with a vertical scrollbar");
  UINT lines = 3;
  SystemParametersInfoW (SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
  if (lines == WHEEL_PAGESCROLL) lines = bar.nPage;
  if (lines && lines <= UINT (bar.nMax) - bar.nPage)
    {
      PostMessageW (editor, WM_MOUSEWHEEL, MAKEWPARAM (0, -WHEEL_DELTA / 2), 0);
      PostMessageW (editor, WM_MOUSEWHEEL, MAKEWPARAM (MK_CONTROL, -WHEEL_DELTA / 2), 0);
      PostMessageW (editor, WM_MOUSEWHEEL, MAKEWPARAM (0, -WHEEL_DELTA / 2), 0);
      if (!child.wait ([&] { return position () && bar.nPos == int (lines); }))
        return failed ("Partial wheel deltas were lost during zoom");
      PostMessageW (editor, WM_MOUSEWHEEL, MAKEWPARAM (0, WHEEL_DELTA), 0);
      if (!child.wait ([&] { return position () && bar.nPos == 0; }))
        return failed ("Mouse wheel did not return to the top");
    }
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the long file");
  // Model Explorer, which has no parent console to pass to the editor.
  // Windows 11 24H2 added the policy alongside AllocConsoleWithOptions.
  if (GetConsoleCP () && !FreeConsole ()) return failed ("Could not detach the test host");
  bool policy = GetProcAddress (GetModuleHandleW (L"kernel32.dll"), "AllocConsoleWithOptions") != nullptr;
  if (policy && (!child.launch (argv[1], L" --script " + quote_argument (argv[3]), 0, SW_HIDE)
                 || WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
                 || !GetExitCodeProcess (child.process.value, &code) || code))
    return failed ("Launching from the desktop allocated a console before the editor started");
  if (!child.launch (argv[1], L"", 0, policy ? SW_SHOWNOACTIVATE : SW_HIDE)
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", L"*scratch*"); return editor; }))
    return failed ("Launching without arguments did not open scratch");
  // On older Windows hide the console during the test, then show the
  // editor. Current Windows must show the GUI on its own.
  if (!policy && !IsWindowVisible (editor)) ShowWindowAsync (editor, SW_SHOWNOACTIVATE);
  if (!child.wait ([&] { return IsWindowVisible (editor); }))
    return failed ("The empty scratch window did not become visible");
  RECT rect {};
  GetClientRect (editor, &rect);
  int dpi = GetDpiForWindow (editor);
  int x = MulDiv (rect.right, 48, dpi);
  int y = MulDiv (rect.bottom, 48, dpi) + 16;
  if (x >= 200 && y >= 225)
    {
      if (!click (x, y) || !child.wait ([&] { dialog = child.find (L"#32770", L"M-x"); return dialog; })
          || !PostMessageW (dialog, WM_COMMAND, IDCANCEL, 0) || !child.wait ([&] { return !IsWindow (dialog); }))
        return failed ("Cannot launch commands from the empty scratch buffer");
    }
  PostMessageW (editor, WM_CHAR, L'a', 0);
  if (!child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch* *"); })
      || !command (editor, 1, L"&Undo")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch* —"); }))
    return failed ("The welcome actions interfered with scratch editing");
  PostMessageW (editor, WM_CLOSE, 0, 0);
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("Failed to close the empty scratch buffer");
  auto console = output / L"native-input.txt";
  std::ofstream (console, std::ios::binary) << "initial\r\nlast";
  if (!desktop_terminal (argv[1], console.c_str ()))
    return failed ("A shortcut with -nw did not display the file or accept C-x C-c");
  if (contents (console) != "!😀initialX\r\nl##t")
    return failed ("Native console editing lost repeated keys, Unicode or selection");
  return 0;
}
