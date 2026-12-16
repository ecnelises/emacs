/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_MARKERS_H
#define EMACS_CORE_MARKERS_H

#include "position.h"
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* One weak chain per document, including all indirect views.  Hosts
   embed the node in stable storage and unlink before reclaiming it.
   Both coordinates use the origin of the host's edit ranges.  */
struct emacs_marker
{
  struct emacs_marker *prev, *next;
  ptrdiff_t charpos, bytepos;
  enum emacs_position_bias bias;
  bool need_adjustment;
};

void emacs_marker_link (struct emacs_marker **head, struct emacs_marker *node);
void emacs_marker_unlink (struct emacs_marker **head, struct emacs_marker *node);
void emacs_markers_replace (struct emacs_marker *head,
                            ptrdiff_t from, ptrdiff_t from_byte,
                            ptrdiff_t to, ptrdiff_t to_byte,
                            ptrdiff_t chars, ptrdiff_t bytes, bool before_markers);
void emacs_markers_transpose (struct emacs_marker *head,
                              struct emacs_transposition chars,
                              struct emacs_transposition bytes);

/* A conversion deletes and reinserts text.  Preserve endpoints whose
   affinity would otherwise place them on the opposite boundary.  */
bool emacs_markers_prepare_conversion (struct emacs_marker *head,
                                       ptrdiff_t from, ptrdiff_t to);
void emacs_markers_finish_conversion (struct emacs_marker *head,
                                      ptrdiff_t from, ptrdiff_t from_byte,
                                      ptrdiff_t chars, ptrdiff_t bytes);

#ifdef __cplusplus
}
#endif
#endif
