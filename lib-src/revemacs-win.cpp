// SPDX-License-Identifier: GPL-3.0-or-later
// Explorer entry point. The adjacent editor still provides console and
// batch modes when invoked directly from a shell.
#include "chez-win-process.h"
#include <filesystem>

int WINAPI
wWinMain (HINSTANCE, HINSTANCE, PWSTR args, int)
try
{
  std::wstring path (32768, L'\0');
  DWORD n = GetModuleFileNameW (nullptr, path.data (), DWORD (path.size ()));
  if (!n || n == path.size ()) throw std::runtime_error ("Cannot locate the Rev Emacs launcher.");
  path.resize (n);
  auto exe = std::filesystem::path (path).replace_filename (L"revemacs.exe");
  auto command = rev::win::quote_argument (exe.native ()) + L" --gui ";
  command += args;
  std::wstring directory;
  if (!*args)
    if (DWORD size = GetEnvironmentVariableW (L"USERPROFILE", nullptr, 0))
      {
        directory.resize (size);
        DWORD read = GetEnvironmentVariableW (L"USERPROFILE", directory.data (), size);
        if (read < size) directory.resize (read);
        else directory.clear ();
      }
  STARTUPINFOW startup {};
  startup.cb = sizeof startup;
  PROCESS_INFORMATION process {};
  if (!CreateProcessW (exe.c_str (), command.data (), nullptr, nullptr, FALSE,
                       CREATE_NO_WINDOW, nullptr, directory.empty () ? nullptr : directory.c_str (),
                       &startup, &process))
    throw std::runtime_error ("Cannot start Rev Emacs. Keep revemacs.exe beside this launcher.");
  CloseHandle (process.hThread);
  CloseHandle (process.hProcess);
  return 0;
}
catch (const std::exception &e)
{
  MessageBoxW (nullptr, rev::win::wide (e.what ()).c_str (), L"Rev Emacs", MB_OK | MB_ICONERROR);
  return 1;
}
