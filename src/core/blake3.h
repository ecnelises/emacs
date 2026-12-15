/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_BLAKE3_H
#define EMACS_CORE_BLAKE3_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Unkeyed BLAKE3-256, 64 lowercase hex digits plus a terminator.  */
void emacs_blake3_hex (const unsigned char *data, size_t size, char out[65]);
#ifdef __cplusplus
}
#endif
#endif
