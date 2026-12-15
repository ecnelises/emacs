/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "ttykey.h"
#include <stdio.h>
#include <string.h>

#define CHECK(x) do { if (!(x)) return __LINE__; } while (0)

static struct emacs_tty_key
decode (const char *s, size_t size, bool paste)
{
  return emacs_decode_tty_key ((const unsigned char *) s, size, paste);
}

int
main (void)
{
  static const struct
  {
    const char *input;
    bool paste;
    enum emacs_tty_key_kind kind;
    unsigned code, modifiers;
  } cases[] = {
    {"\t", false, EMACS_TTY_FUNCTION, 0xff09, 0},
    {"\r", false, EMACS_TTY_FUNCTION, 0xff0d, 0},
    {"\177", false, EMACS_TTY_FUNCTION, 0xff08, 0},
    {"\033[27u", false, EMACS_TTY_FUNCTION, 0xff1b, 0},
    {"\033[105;5u", false, EMACS_TTY_CHAR, 'i', EMACS_TTY_CTRL},
    {"\033[59;5u", false, EMACS_TTY_CHAR, ';', EMACS_TTY_CTRL},
    {"\033[97;9u", false, EMACS_TTY_CHAR, 'a', EMACS_TTY_SUPER},
    {"\033[1;10D", false, EMACS_TTY_FUNCTION, 0xff51, EMACS_TTY_SUPER | EMACS_TTY_SHIFT},
    {"\033[24;5~", false, EMACS_TTY_FUNCTION, 0xffc9, EMACS_TTY_CTRL},
    {"\033[57398u", false, EMACS_TTY_FUNCTION, 0xffe0, 0},
    {"\033[57426u", false, EMACS_TTY_FUNCTION, 0xff9f, 0},
    {"\033[30028;17u", false, EMACS_TTY_CHAR, 30028, EMACS_TTY_HYPER},
    {"\033[1114111;256u", false, EMACS_TTY_CHAR, 0x10ffff, 63},
    {"\033[200~", false, EMACS_TTY_PASTE_BEGIN, 0, 0},
    {"\033[201~", true, EMACS_TTY_PASTE_END, 0, 0}
  };
  for (size_t i = 0; i < sizeof cases / sizeof *cases; ++i)
    {
      const char *s = cases[i].input;
      size_t len = strlen (s);
      for (size_t n = 0; n < len; ++n)
        CHECK (!decode (s, n, cases[i].paste).length);
      struct emacs_tty_key key = decode (s, len, cases[i].paste);
      CHECK (key.length == len && key.kind == cases[i].kind);
      CHECK (key.code == cases[i].code && key.modifiers == cases[i].modifiers);
    }
  const char *raw[] = {"\033[A", "\033[?1u", "\033[<0;5;1M", "\033[2004h",
                       "\033[27;5;59~", "\033[97;0u", "\033[97;257u",
                       "\033[55296u", "\033[1114112u", "\033[63743u",
                       "\033[99999999999999999999", "\033[97;2:3u", "a"};
  for (size_t i = 0; i < sizeof raw / sizeof *raw; ++i)
    {
      struct emacs_tty_key key = decode (raw[i], strlen (raw[i]), false);
      CHECK (key.kind == EMACS_TTY_RAW && key.length == 1);
    }
  for (unsigned m = 1; m <= 256; ++m)
    {
      char s[32];
      int len = snprintf (s, sizeof s, "\033[97;%uu!", m);
      struct emacs_tty_key key = decode (s, len, false);
      CHECK (key.kind == EMACS_TTY_CHAR && key.length == (unsigned) len - 1);
      CHECK (key.modifiers == ((m - 1) & 63));
      CHECK (decode (s, len, true).kind == EMACS_TTY_RAW);
    }
  return 0;
}
