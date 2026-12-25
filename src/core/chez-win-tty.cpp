// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace {
HANDLE input, output;
DWORD saved_input, saved_output;
UINT saved_codepage;
bool active, mouse;
std::string pending;
wchar_t high_surrogate;

bool
emit (std::string_view bytes)
{
  return rev::win::write_all (output, bytes.data (), bytes.size ());
}

int
console_error (const char *action, DWORD error)
{
  std::fprintf (stderr, "revemacs: %s (Windows error %lu)\n", action, error);
  return 0;
}
}

extern "C" {
int
cf_tty_mouse (int enable)
{
  if (!active) return 0;
  if (mouse == bool (enable)) return 1;
  if (enable) mouse = true;
  if (!emit (enable ? "\033[?1006h\033[?1002h" : "\033[?1002l\033[?1006l")) return 0;
  mouse = enable;
  return 1;
}

void
cf_tty_end ()
{
  if (!active) return;
  cf_tty_mouse (0);
  emit ("\033[0m\033[?25h\033[?2004l\033[?1049l");
  SetConsoleMode (input, saved_input);
  SetConsoleMode (output, saved_output);
  SetConsoleOutputCP (saved_codepage);
  mouse = active = false;
  pending.clear ();
  high_surrogate = 0;
}

int
cf_tty_begin ()
{
  if (active) return 0;
  input = GetStdHandle (STD_INPUT_HANDLE);
  output = GetStdHandle (STD_OUTPUT_HANDLE);
  saved_codepage = GetConsoleOutputCP ();
  static const int registered = std::atexit (cf_tty_end);
  if (registered) return 0;
  if (!saved_codepage || !GetConsoleMode (input, &saved_input) || !GetConsoleMode (output, &saved_output))
    return console_error ("Cannot read console modes", GetLastError ());
  DWORD raw = saved_input & ~(ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT
                             | ENABLE_QUICK_EDIT_MODE);
  raw |= ENABLE_VIRTUAL_TERMINAL_INPUT | ENABLE_EXTENDED_FLAGS;
  if (!SetConsoleMode (input, raw))
    return console_error ("Cannot enable virtual terminal input", GetLastError ());
  if (!SetConsoleMode (output, saved_output | ENABLE_PROCESSED_OUTPUT
                      | ENABLE_VIRTUAL_TERMINAL_PROCESSING | DISABLE_NEWLINE_AUTO_RETURN)
      || !SetConsoleOutputCP (CP_UTF8))
    {
      DWORD error = GetLastError ();
      SetConsoleMode (input, saved_input);
      SetConsoleMode (output, saved_output);
      return console_error ("Cannot enable UTF-8 virtual terminal output", error);
    }
  active = true;
  if (!emit ("\033[?1049h\033[?2004h")) cf_tty_end ();
  return active;
}

int cf_tty_erase () { return 127; }

unsigned
cf_tty_size ()
{
  CONSOLE_SCREEN_BUFFER_INFO info {};
  if (!GetConsoleScreenBufferInfo (GetStdHandle (STD_OUTPUT_HANDLE), &info))
    return (24u << 16) | 80;
  auto &view = info.srWindow;
  return (unsigned (view.Bottom - view.Top + 1) << 16) | unsigned (view.Right - view.Left + 1);
}

// Read the console in UTF-16 even when its byte input code page is not UTF-8.
// Windows provides the VT escape sequences for arrows and modified keys.
int
cf_tty_read (unsigned char *out, int capacity, int timeout) noexcept
try
{
  if (!active || capacity < 1) return -1;
  auto start = GetTickCount64 ();
  while (pending.empty ())
    {
      auto elapsed = GetTickCount64 () - start;
      DWORD remaining = timeout < 0 ? INFINITE : elapsed >= DWORD (timeout) ? 0 : DWORD (timeout - elapsed);
      auto ready = WaitForSingleObject (input, remaining);
      if (ready == WAIT_TIMEOUT) return 0;
      if (ready != WAIT_OBJECT_0) return -1;
      INPUT_RECORD event;
      DWORD count;
      if (!PeekConsoleInputW (input, &event, 1, &count)) return -1;
      if (!count) return 0;
      if (event.EventType == KEY_EVENT && event.Event.KeyEvent.bKeyDown)
        {
          const auto &key = event.Event.KeyEvent;
          auto mods = key.dwControlKeyState;
          bool control_space = key.wVirtualKeyCode == VK_SPACE && !key.uChar.UnicodeChar
            && (mods & (LEFT_CTRL_PRESSED | RIGHT_CTRL_PRESSED))
            && !(mods & (LEFT_ALT_PRESSED | RIGHT_ALT_PRESSED));
          bool backspace = key.wVirtualKeyCode == VK_BACK && key.uChar.UnicodeChar == L'\b';
          if (control_space || backspace)
            {
              if (!ReadConsoleInputW (input, &event, 1, &count)) return -1;
              pending.assign (std::max (WORD (1), key.wRepeatCount), control_space ? '\0' : '\x7f');
              break;
            }
        }
      if (event.EventType != KEY_EVENT || !event.Event.KeyEvent.bKeyDown
          || !event.Event.KeyEvent.uChar.UnicodeChar)
        {
          if (!ReadConsoleInputW (input, &event, 1, &count)) return -1;
          if (timeout >= 0 && GetTickCount64 () - start >= DWORD (timeout)) return 0;
          continue;
        }
      wchar_t text[2];
      if (!ReadConsoleW (input, text + 1, 1, &count, nullptr)) return -1;
      if (!count) return 0;
      wchar_t ch = text[1];
      if (ch >= 0xd800 && ch <= 0xdbff)
        { high_surrogate = ch; continue; }
      text[0] = std::exchange (high_surrogate, 0);
      bool pair = text[0] && ch >= 0xdc00 && ch <= 0xdfff;
      if (!pair && ch >= 0xdc00 && ch <= 0xdfff) continue;
      pending = rev::win::utf8 (std::wstring_view (pair ? text : text + 1, pair ? 2 : 1));
    }
  int n = int (std::min (pending.size (), size_t (capacity)));
  std::memcpy (out, pending.data (), n);
  pending.erase (0, n);
  return n;
}
catch (...) { return -1; }
}
