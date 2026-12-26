// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win-process.h"
#include <cstdio>

namespace {
using namespace rev::win;

struct Terminal
{
  HPCON console = nullptr;
  Handle input, output;
  Process child;
  std::string transcript;

  ~Terminal ()
  {
    child.stop ();
    input.reset ();
    output.reset ();
    if (console) ClosePseudoConsole (console);
  }

  bool start (const wchar_t *editor, const wchar_t *file)
  {
    Handle reader, writer;
    if (!input_pipe (reader, input) || !output_pipe (output, writer)
        || FAILED (CreatePseudoConsole ({100, 30}, reader.value, writer.value, 0, &console)))
      return false;
    reader.reset ();
    writer.reset ();
    Attributes attrs;
    STARTUPINFOEXW startup {};
    startup.lpAttributeList = attrs.list;
    auto line = quote_argument (editor) + L" -nw -Q " + quote_argument (file);
    return attrs.set (PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, console, sizeof console)
      && child.start (editor, std::move (line), nullptr, startup, false, 0);
  }

  bool wait (std::string_view text, DWORD timeout)
  {
    auto start = GetTickCount64 ();
    do
      {
        char bytes[8192];
        int n = read_available (output.value, bytes, sizeof bytes);
        if (n > 0) transcript.append (bytes, n);
        if (!text.empty () && transcript.find (text) != transcript.npos) return true;
        if (child.exited ()) return text.empty ();
        Sleep (10);
      }
    while (GetTickCount64 () - start < timeout);
    return false;
  }

  bool send (std::string_view text) { return write_all (input.value, text.data (), text.size ()); }
};
}

int
wmain (int argc, wchar_t **argv)
{
  if (argc != 3) return 2;
  Terminal terminal;
  if (!terminal.start (argv[1], argv[2]) || !terminal.wait ("initial", 12000))
    {
      std::fputs ("Rev Emacs did not open its terminal buffer\n", stderr);
      return 1;
    }
  // Exercise ConPTY's NUL encoding for Ctrl+Space, Ctrl+Home and
  // Ctrl+Right. Typing after a marked word must replace it.
  constexpr char edit[] = "hello中文\033[D!\033[1;5H\0\033[1;5CHi😀\030\023";
  if (!terminal.send ({edit, sizeof edit - 1}) || !terminal.wait ("Saved", 10000))
    {
      std::fputs ("Rev Emacs did not save the terminal edit\n", stderr);
      return 1;
    }
  DWORD code;
  if (!terminal.send ("\030\003") || !terminal.wait ("", 10000)
      || !GetExitCodeProcess (terminal.child.process.value, &code) || code)
    {
      std::fputs ("Rev Emacs did not exit its terminal session cleanly\n", stderr);
      return 1;
    }
  return 0;
}
