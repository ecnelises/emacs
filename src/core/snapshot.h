/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_SNAPSHOT_H
#define EMACS_CORE_SNAPSHOT_H

#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C"
#endif
/* Copy two character-aligned spans into caller-owned storage.  Reject
   non-scalar UTF-8 or an inconsistent size without publishing a snapshot.
   The output must not overlap either input.  No pointers escape.  */
bool emacs_snapshot_copy (unsigned char *output, size_t capacity,
                          size_t characters,
                          const unsigned char *left, size_t left_size,
                          const unsigned char *right, size_t right_size);

#endif
