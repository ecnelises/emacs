// SPDX-License-Identifier: GPL-3.0-or-later
#include "ttykey.h"

namespace {
constexpr emacs_tty_key raw {EMACS_TTY_RAW, 1, 0, 0};
constexpr emacs_tty_key pending {EMACS_TTY_RAW, 0, 0, 0};

constexpr unsigned
function_key (unsigned n, unsigned final)
{
  if (final == 'u')
    {
      switch (n)
        {
        case 9: return 0xff09;
        case 13: return 0xff0d;
        case 27: return 0xff1b;
        case 127: return 0xff08;
        case 57360: return 0xff7f;
        case 57361: return 0xff61;
        case 57362: return 0xff13;
        case 57363: return 0xff67;
        }
      if (n >= 57376 && n <= 57398)
        return 0xffca + n - 57376; // F13 through F35.
      if (n >= 57399 && n <= 57408)
        return 0xffb0 + n - 57399;
      constexpr unsigned keypad[] = {
        0xffae, 0xffaf, 0xffaa, 0xffad, 0xffab, 0xff8d, 0xffbd, 0xffac,
        0xff96, 0xff98, 0xff97, 0xff99, 0xff9a, 0xff9b, 0xff95, 0xff9c,
        0xff9e, 0xff9f
      };
      if (n >= 57409 && n <= 57426)
        return keypad[n - 57409];
    }
  else if (final == '~')
    {
      constexpr unsigned keys[] = {
        0, 0, 0xff63, 0xffff, 0, 0xff55, 0xff56, 0xff50, 0xff57, 0, 0,
        0xffbe, 0xffbf, 0xffc0, 0xffc1, 0xffc2, 0, 0xffc3, 0xffc4,
        0xffc5, 0xffc6, 0xffc7, 0, 0xffc8, 0xffc9
      };
      if (n < sizeof keys / sizeof *keys)
        return keys[n];
      if (n == 57427)
        return 0xff9d;
    }
  else if (n == 1)
    switch (final)
      {
      case 'A': return 0xff52;
      case 'B': return 0xff54;
      case 'C': return 0xff53;
      case 'D': return 0xff51;
      case 'E': return 0xff9d;
      case 'F': return 0xff57;
      case 'H': return 0xff50;
      case 'P': return 0xffbe;
      case 'Q': return 0xffbf;
      case 'S': return 0xffc1;
      }
  return 0;
}
}

// Called from the input handler.  No allocation, locale, mutable global
// state or Lisp access.  Only retain a bounded, still plausible prefix.
emacs_tty_key
emacs_decode_tty_key (const unsigned char *data, size_t size, bool pasting)
{
  if (!size)
    return pending;
  if (data[0] != 27)
    {
      if (!pasting && (data[0] == 9 || data[0] == 13 || data[0] == 127))
        return {EMACS_TTY_FUNCTION, 1, function_key (data[0], 'u'), 0};
      return raw;
    }
  if (pasting)
    {
      constexpr char end[] = "\033[201~";
      for (unsigned i = 1; i < sizeof end - 1; ++i)
        {
          if (i == size)
            return pending;
          if (data[i] != end[i])
            return raw;
        }
      return {EMACS_TTY_PASTE_END, 6, 0, 0};
    }
  if (size == 1)
    return pending;
  if (data[1] != '[')
    return raw;

  unsigned number = 0, mods = 0, digits = 0;
  bool second = false;
  for (unsigned i = 2; i < size && i < EMACS_TTY_PREFIX_MAX; ++i)
    {
      unsigned ch = data[i];
      if (ch >= '0' && ch <= '9')
        {
          if (++digits > (second ? 3u : 7u))
            return raw;
          unsigned &field = second ? mods : number;
          field = field * 10 + ch - '0';
          continue;
        }
      if (!digits)
        return raw;
      if (!second && ch == ';')
        {
          second = true;
          digits = 0;
          continue;
        }
      if (second && (!mods || mods > 256))
        return raw;
      if (!second && ch == '~' && number == 200 && i == 5)
        return {EMACS_TTY_PASTE_BEGIN, 6, 0, 0};
      // Leave unmodified legacy sequences to input-decode-map.
      if (!second && ch != 'u')
        return raw;
      unsigned flags = second ? (mods - 1) & 63 : 0;
      if (unsigned key = function_key (number, ch))
        return {EMACS_TTY_FUNCTION, i + 1, key, flags};
      if (ch == 'u' && number >= 32 && number <= 0x10ffff
          && !(number >= 0x7f && number <= 0x9f)
          && !(number >= 0xd800 && number <= 0xf8ff))
        return {EMACS_TTY_CHAR, i + 1, number, flags};
      return raw;
    }
  return size < EMACS_TTY_PREFIX_MAX ? pending : raw;
}
