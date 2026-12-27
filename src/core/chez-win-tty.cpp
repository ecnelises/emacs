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
bool active, mouse, native_keys;
bool dragging;
int wheel;
std::string pending;
size_t offset;
unsigned repetitions;
wchar_t high_surrogate;

// VT hosts usually deliver escape sequences as ordinary characters.
// A console host can instead supply the virtual key alone. Send both
// through the same Scheme decoder, including the xterm modifier field.
std::string
console_key (const KEY_EVENT_RECORD &key)
{
  auto mods = key.dwControlKeyState;
  bool shift = mods & SHIFT_PRESSED;
  bool ctrl = mods & (LEFT_CTRL_PRESSED | RIGHT_CTRL_PRESSED);
  bool alt = mods & (LEFT_ALT_PRESSED | RIGHT_ALT_PRESSED);
  int modifier = 1 + shift + 2 * alt + 4 * ctrl;
  auto sequence = [modifier] (const char *field, char final) {
    std::string s = "\033[";
    if (modifier != 1 || final == '~') s += field;
    if (modifier != 1) s += ";" + std::to_string (modifier);
    return s + final;
  };
  wchar_t ch = key.uChar.UnicodeChar;
  if (ch >= 0xd800 && ch <= 0xdbff)
    { high_surrogate = ch; return {}; }
  if (ch >= 0xdc00 && ch <= 0xdfff)
    {
      wchar_t pair[] = {std::exchange (high_surrogate, 0), ch};
      return pair[0] ? rev::win::utf8 ({pair, 2}) : std::string {};
    }
  // VT input can report a NUL as Ctrl+Shift+2 even for Ctrl+Space.
  // AltGr, on the other hand, may be a printable Ctrl+Alt key.
  if (ctrl && (mods & RIGHT_ALT_PRESSED) && ch) return rev::win::utf8 ({&ch, 1});
  switch (key.wVirtualKeyCode)
    {
    case VK_SPACE: case '2':
      if (ctrl && !ch) return alt ? std::string ("\033\0", 2) : std::string (1, '\0');
      break;
    case VK_BACK:
      if (ch == L'\b' || ch == 127 || !ch)
        {
          if (ctrl) return sequence ("127", 'u');
          return alt ? "\033\177" : "\177";
        }
      break;
    case VK_RETURN:
      if ((ctrl || alt) && (!ch || ch == L'\r' || ch == L'\n')) return sequence ("13", 'u');
      break;
    case VK_TAB:
      if (shift && (!ch || ch == L'\t')) return "\033[Z";
      break;
    }
  if (native_keys && ctrl && !(mods & RIGHT_ALT_PRESSED))
    {
      if (key.wVirtualKeyCode == VK_OEM_2) ch = 31;
      else if (key.wVirtualKeyCode == VK_OEM_5) ch = 28;
      else if (key.wVirtualKeyCode == VK_OEM_1 && !alt) return sequence ("59", 'u');
      else if (key.wVirtualKeyCode == VK_OEM_PERIOD && !alt) return sequence ("46", 'u');
      else if (!ch && 'A' <= key.wVirtualKeyCode && key.wVirtualKeyCode <= 'Z')
        ch = wchar_t (key.wVirtualKeyCode - 'A' + 1);
    }
  if (ch)
    {
      auto text = rev::win::utf8 ({&ch, 1});
      if (native_keys && alt) text.insert (0, 1, '\033');
      return text;
    }
  switch (key.wVirtualKeyCode)
    {
    case VK_UP: return sequence ("1", 'A');
    case VK_DOWN: return sequence ("1", 'B');
    case VK_RIGHT: return sequence ("1", 'C');
    case VK_LEFT: return sequence ("1", 'D');
    case VK_HOME: return sequence ("1", 'H');
    case VK_END: return sequence ("1", 'F');
    case VK_DELETE: return sequence ("3", '~');
    case VK_PRIOR: return sequence ("5", '~');
    case VK_NEXT: return sequence ("6", '~');
    case VK_F1: case VK_F2: case VK_F3: case VK_F4: case VK_F5: case VK_F6:
    case VK_F7: case VK_F8: case VK_F9: case VK_F10: case VK_F11: case VK_F12:
      {
        constexpr const char *numbers[] = {"11", "12", "13", "14", "15", "17",
                                           "18", "19", "20", "21", "23", "24"};
        return sequence (numbers[key.wVirtualKeyCode - VK_F1], '~');
      }
    case VK_RETURN: return "\r";
    case VK_TAB: return "\t";
    case VK_ESCAPE: return "\033";
    default: return {};
    }
}

// Report one-based viewport coordinates, just like an SGR terminal.
std::string
console_mouse (const MOUSE_EVENT_RECORD &event, unsigned &repeat)
{
  int button;
  bool release = false;
  auto left = event.dwButtonState & FROM_LEFT_1ST_BUTTON_PRESSED;
  switch (event.dwEventFlags)
    {
    case MOUSE_WHEELED:
      {
        wheel += SHORT (HIWORD (event.dwButtonState));
        int turns = wheel / WHEEL_DELTA;
        wheel %= WHEEL_DELTA;
        if (!turns) return {};
        button = turns > 0 ? 64 : 65;
        repeat = unsigned (std::abs (turns));
        break;
      }
    case MOUSE_MOVED:
      if (!left || !dragging) return {};
      button = 32;
      break;
    case DOUBLE_CLICK: case 0:
      if (left) { button = 0; dragging = true; }
      else if (dragging) { button = 0; dragging = false; release = true; }
      else if (event.dwButtonState & FROM_LEFT_2ND_BUTTON_PRESSED) button = 1;
      else return {};
      break;
    default: return {};
    }
  CONSOLE_SCREEN_BUFFER_INFO info;
  if (!GetConsoleScreenBufferInfo (output, &info)) return {};
  int x = event.dwMousePosition.X - info.srWindow.Left + 1;
  int y = event.dwMousePosition.Y - info.srWindow.Top + 1;
  if (x < 1 || y < 1) return {};
  if (event.dwControlKeyState & SHIFT_PRESSED) button |= 4;
  return "\033[<" + std::to_string (button) + ";" + std::to_string (x) + ";"
    + std::to_string (y) + (release ? "m" : "M");
}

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
  if (native_keys)
    {
      dragging = false;
      wheel = 0;
      mouse = enable;
      return 1;
    }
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
  offset = repetitions = 0;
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
  // Conhost's VT conversion loses wRepeatCount. Only opt out on a
  // classic console. ConPTY needs VT input for terminal escape sequences.
  wchar_t name[64] {};
  native_keys = GetClassNameW (GetConsoleWindow (), name, 64)
    && std::wstring_view (name) == L"ConsoleWindowClass";
  DWORD raw = saved_input & ~(ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT
                             | ENABLE_QUICK_EDIT_MODE | ENABLE_VIRTUAL_TERMINAL_INPUT);
  raw |= ENABLE_EXTENDED_FLAGS | (native_keys ? ENABLE_MOUSE_INPUT : ENABLE_VIRTUAL_TERMINAL_INPUT);
  if (!SetConsoleMode (input, raw))
    return console_error ("Cannot set console input mode", GetLastError ());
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
// Keep a single encoded event, even for long runs of repeated keys.
int
cf_tty_read (unsigned char *out, int capacity, int timeout) noexcept
try
{
  if (!active || capacity < 1) return -1;
  auto start = GetTickCount64 ();
  while (!repetitions)
    {
      auto elapsed = GetTickCount64 () - start;
      DWORD remaining = timeout < 0 ? INFINITE : elapsed >= DWORD (timeout) ? 0 : DWORD (timeout - elapsed);
      auto ready = WaitForSingleObject (input, remaining);
      if (ready == WAIT_TIMEOUT) return 0;
      if (ready != WAIT_OBJECT_0) return -1;
      INPUT_RECORD event;
      DWORD count;
      if (!ReadConsoleInputW (input, &event, 1, &count)) return -1;
      if (!count) return 0;
      unsigned repeat = 1;
      if (event.EventType == KEY_EVENT)
        {
          const auto &key = event.Event.KeyEvent;
          // ConPTY can deliver a non-BMP scalar as two Alt+numpad
          // sequences. Only the Alt releases carry the UTF-16 units.
          bool alt_code = key.wVirtualKeyCode == VK_MENU && key.uChar.UnicodeChar;
          pending = (key.bKeyDown || alt_code) ? console_key (key) : std::string {};
          repeat = std::max (WORD (1), key.wRepeatCount);
        }
      else if (native_keys && mouse && event.EventType == MOUSE_EVENT)
        pending = console_mouse (event.Event.MouseEvent, repeat);
      else pending.clear ();
      if (!pending.empty ())
        {
          high_surrogate = 0;
          repetitions = repeat;
          break;
        }
      if (timeout >= 0 && GetTickCount64 () - start >= DWORD (timeout)) return 0;
    }
  size_t n = 0;
  while (repetitions && n < size_t (capacity))
    {
      auto bytes = std::min (pending.size () - offset, size_t (capacity) - n);
      std::memcpy (out + n, pending.data () + offset, bytes);
      n += bytes;
      offset += bytes;
      if (offset == pending.size ())
        { offset = 0; --repetitions; }
    }
  return int (n);
}
catch (...) { return -1; }
}
