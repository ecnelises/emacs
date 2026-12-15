/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_TTYKEY_H
#define EMACS_CORE_TTYKEY_H

#include <stdbool.h>
#include <stddef.h>

/* Kitty keyboard disambiguation (flag 1).  A zero length needs more
   bytes.  RAW consumes one byte through the usual terminal path.
   FUNCTION codes use the Unix editor's X keysym numbering.  */
enum { EMACS_TTY_PREFIX_MAX = 16 };
enum emacs_tty_key_kind
{
  EMACS_TTY_RAW, EMACS_TTY_CHAR, EMACS_TTY_FUNCTION,
  EMACS_TTY_PASTE_BEGIN, EMACS_TTY_PASTE_END
};
enum emacs_tty_modifier
{
  EMACS_TTY_SHIFT = 1, EMACS_TTY_ALT = 2, EMACS_TTY_CTRL = 4,
  EMACS_TTY_SUPER = 8, EMACS_TTY_HYPER = 16, EMACS_TTY_META = 32
};
struct emacs_tty_key
{
  enum emacs_tty_key_kind kind;
  unsigned length, code, modifiers;
};

#ifdef __cplusplus
extern "C" {
#endif
struct emacs_tty_key emacs_decode_tty_key (const unsigned char *data,
                                           size_t size, bool pasting);
#ifdef __cplusplus
}
#endif
#endif
