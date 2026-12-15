// SPDX-License-Identifier: GPL-3.0-or-later
#include "utf16.h"

size_t
emacs_utf16_extra (const unsigned char *data, size_t length)
{
  // Only U+10000..U+10FFFF require a second unit.  Emacs also uses
  // four- and five-byte forms above Unicode, and C0/C1 for raw bytes.
  size_t pairs = 0;
  for (size_t i = 1; i < length; ++i)
    {
      unsigned lead = data[i - 1];
      pairs += (lead >= 0xf0 && lead < 0xf4)
               || (lead == 0xf4 && data[i] < 0x90);
    }
  return pairs;
}
