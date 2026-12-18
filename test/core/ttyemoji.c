/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "ttyemoji.h"
#include <stddef.h>

#define CHECK(x) do { if (!(x)) return __LINE__; } while (0)

int
main (void)
{
  const unsigned keycap[] = { '1', 0xfe0f, 0x20e3, 'x' };
  const unsigned rainbow[] = { 0x1f3f3, 0xfe0f, 0x200d, 0x1f308 };
  const unsigned pair[] = { 0x1f469, 0x1f3fd, 0x200d, 0x1f91d, 0x200d,
                            0x1f469, 0x1f3fb };
  const unsigned malformed[] = { 0x110000, 0xfe0f };
  const unsigned text[] = { 0x2764, 0xfe0e };
  CHECK (!emacs_tty_emoji_length (NULL, 0));
  CHECK (!emacs_tty_emoji_limit ('a'));
  CHECK (emacs_tty_emoji_limit ('1') == 3);
  CHECK (!emacs_tty_emoji_length (keycap, 1));
  CHECK (emacs_tty_emoji_length (keycap, 2) == 2);
  CHECK (emacs_tty_emoji_length (keycap, 4) == 3);
  CHECK (emacs_tty_emoji_length (rainbow, 3) == 2);
  CHECK (emacs_tty_emoji_length (rainbow, 4) == 4);
  CHECK (emacs_tty_emoji_length (pair, 7) == 7);
  CHECK (!emacs_tty_emoji_length (malformed, 2));
  CHECK (!emacs_tty_emoji_length (text, 2));
  return 0;
}
