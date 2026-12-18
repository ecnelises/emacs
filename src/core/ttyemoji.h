/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_TTYEMOJI_H
#define EMACS_CORE_TTYEMOJI_H

enum { EMACS_TTY_EMOJI_MAX = 10 };

/* Cheap rejection before consulting the frame or decoding a suffix.
   Checked against every generated sequence at compile time.  */
#ifdef __cplusplus
constexpr
#else
static inline
#endif
int
emacs_tty_emoji_base (unsigned c)
{
  return (c < 0x100 && (c == '#' || c == '*' || (c >= '0' && c <= '9')
                       || c == 0xa9 || c == 0xae))
    || (c >= 0x2000 && c < 0x3300) || (c >= 0x1f000 && c < 0x1fb00);
}

#ifdef __cplusplus
extern "C" {
#endif
unsigned emacs_tty_emoji_limit (unsigned base);

/* Length in scalars of the longest supported multi-scalar emoji prefix.
   A zero result leaves the ordinary character width rules in charge.  */
unsigned emacs_tty_emoji_length (const unsigned *text, unsigned count);
#ifdef __cplusplus
}
#endif
#endif
