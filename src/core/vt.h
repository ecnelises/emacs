/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_VT_H
#define EMACS_CORE_VT_H
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

/* width 0 denotes the continuation of a wide cell.  A blank has no
   scalars.  Styles encode foreground/background in two bytes (index
   plus one, zero means default), then bold, underline and inverse.  */
struct emacs_vt_cell
{
  unsigned text[10], style;
  unsigned char count, width;
};
struct emacs_vt_info
{
  int cols, rows, x, y, history;
  bool alternate, application, paste, visible;
  /* Signed whole-screen shift since ack.  Apply before dirty rows.  */
  int scroll, mouse;
  bool sgr_mouse;
  /* Rows behind the live screen. Draw display row Y from Y - offset. */
  int offset;
  /* Rows no longer addressable, for anchoring selections during output. */
  uint64_t discarded;
};
struct emacs_vt;
int emacs_vt_scalar_width (unsigned);
struct emacs_vt *emacs_vt_new (int, int);
void emacs_vt_free (void *);
bool emacs_vt_resize (struct emacs_vt *, int, int);
void emacs_vt_feed (struct emacs_vt *, const unsigned char *, size_t);
size_t emacs_vt_take_replies (struct emacs_vt *, const char **);
struct emacs_vt_info emacs_vt_state (const struct emacs_vt *);
/* Positive moves into history, negative towards live, zero follows live.
   Return the resulting offset or -1 for an isolated alternate screen. */
int emacs_vt_scroll_view (struct emacs_vt *, int);
/* Borrow until next mutation.  Negative indexes select history.  */
const struct emacs_vt_cell *emacs_vt_row (const struct emacs_vt *, int, bool);
int emacs_vt_wrap (const struct emacs_vt *, int);
/* Copy a half-open cell range counted from the oldest history row.
   Return the required number of Unicode scalars, even with no output. */
size_t emacs_vt_copy (const struct emacs_vt *, int, int, uint32_t *, size_t);
void emacs_vt_ack (struct emacs_vt *);
#ifdef __cplusplus
}
#endif
#endif
