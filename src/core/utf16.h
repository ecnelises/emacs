/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_UTF16_H
#define EMACS_CORE_UTF16_H
#include <stddef.h>

#ifdef __cplusplus
extern "C"
#endif
/* Count extra UTF-16 units in a complete span of Emacs multibyte
   characters.  Non-Unicode characters map to one replacement unit.  */
size_t emacs_utf16_extra (const unsigned char *data, size_t length);
#endif
