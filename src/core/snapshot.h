/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_SNAPSHOT_H
#define EMACS_CORE_SNAPSHOT_H

#include <stddef.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif
/* Copy two character-aligned spans into caller-owned storage.  Reject
   non-scalar UTF-8 or an inconsistent size without publishing a snapshot.
   The output must not overlap either input.  No pointers escape.  */
bool emacs_snapshot_copy (unsigned char *output, size_t capacity,
                          size_t characters,
                          const unsigned char *left, size_t left_size,
                          const unsigned char *right, size_t right_size);

/* Validate edits in the order they will be executed, from right to
   left.  Initialize both fields to the accessible character count.
   The suffix already planned can never shift an earlier edit.  */
struct emacs_edit_plan
{
  size_t boundary;
  size_t characters;
};

enum emacs_edit_status
{
  EMACS_EDIT_OK,
  EMACS_EDIT_RANGE,
  EMACS_EDIT_OVERFLOW,
  EMACS_EDIT_ENCODING
};

/* On failure leave PLAN unchanged.  No memory is retained.  */
enum emacs_edit_status emacs_plan_edit (struct emacs_edit_plan *plan,
                                       size_t start, size_t end,
                                       const unsigned char *text,
                                       size_t bytes, size_t characters,
                                       size_t limit);

#ifdef __cplusplus
}
#endif
#endif
