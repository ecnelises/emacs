// SPDX-License-Identifier: GPL-3.0-or-later
#include "blake3.h"
#include "ttyemoji.h"
#include "vt.h"
#include <cstring>

extern "C" {
void
cf_draft_digest (const unsigned char *data, size_t size, char *out)
{
  emacs_blake3_hex (data, size, out);
}

unsigned
cf_tty_cluster (const unsigned char *bytes, unsigned count)
{
  unsigned text[EMACS_TTY_EMOJI_MAX];
  if (!count || count > EMACS_TTY_EMOJI_MAX) return 0;
  std::memcpy (text, bytes, count * sizeof (unsigned));
  return emacs_tty_emoji_length (text, count);
}

int cf_tty_width (unsigned ch) { return emacs_vt_scalar_width (ch); }
}
