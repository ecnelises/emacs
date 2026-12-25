// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win-process.h"
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <iterator>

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
  bool start (const wchar_t *editor, const wchar_t *path)
  {
    PROCESS_INFORMATION result {};
    STARTUPINFOW startup {};
    startup.cb = sizeof startup;
    startup.dwFlags = STARTF_USESHOWWINDOW;
    startup.wShowWindow = SW_SHOWNOACTIVATE;
    auto line = quote_argument (editor) + L" --gui -Q " + quote_argument (path);
    if (!CreateProcessW (editor, line.data (), nullptr, nullptr, FALSE, CREATE_NO_WINDOW,
                         nullptr, nullptr, &startup, &result)) return false;
    process.reset (result.hProcess);
    CloseHandle (result.hThread);
    pid = result.dwProcessId;
    return true;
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
  std::ifstream in (file, std::ios::binary);
  return {std::istreambuf_iterator<char> (in), {}};
}

int
failed (const char *message)
{
  std::fprintf (stderr, "%s\n", message);
  return 1;
}
}

int
wmain (int argc, wchar_t **argv)
{
  if (argc != 3) return 2;
  Child child;
  std::filesystem::path file (argv[2]);
  HWND editor = nullptr;
  if (!child.start (argv[1], argv[2])
      || !child.wait ([&] { editor = child.find (L"RevEmacs.Editor", file.filename ().c_str ()); return editor; }))
    return failed ("The Windows GUI did not open the Unicode file");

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
  if (!command (editor, 1, L"&Commands")
      || !child.wait ([&] { dialog = child.find (L"#32770", L"M-x"); return dialog; }))
    return failed ("The command picker did not open");
  HWND input = FindWindowExW (dialog, nullptr, L"Edit", nullptr);
  DWORD_PTR result;
  if (!input || !SendMessageTimeoutW (input, WM_SETTEXT, 0, reinterpret_cast<LPARAM> (L"end-of-buffer"),
                                      SMTO_ABORTIFHUNG, 2000, &result) || !result)
    return failed ("The command picker did not accept a query");
  PostMessageW (dialog, WM_COMMAND, IDOK, 0);
  if (!child.wait ([&] { return !IsWindow (dialog); }))
    return failed ("The command picker did not close");
  PostMessageW (editor, WM_CHAR, L'Z', 0);
  if (!command (editor, 0, L"&Save\t")
      || !child.wait ([&] { return contents (file) == "中文!😀initial\r\nZ"; }))
    return failed ("The selected Scheme command did not move to the end of the document");

  if (!command (editor, 0, L"&New buffer")
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", L"*scratch*"); }))
    return failed ("The Windows GUI did not create a second buffer");
  if (!command (editor, 2, file.filename ().c_str ())
      || !child.wait ([&] { return child.find (L"RevEmacs.Editor", file.filename ().c_str ()); }))
    return failed ("The Windows GUI did not switch back to the file buffer");

  PostMessageW (editor, WM_CLOSE, 0, 0);
  DWORD code;
  if (WaitForSingleObject (child.process.value, 6000) != WAIT_OBJECT_0
      || !GetExitCodeProcess (child.process.value, &code) || code)
    return failed ("The Windows GUI did not close cleanly");
  return 0;
}
