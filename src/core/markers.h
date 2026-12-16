/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_MARKERS_H
#define EMACS_CORE_MARKERS_H

#include "position.h"
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

struct emacs_location
{
  ptrdiff_t charpos, bytepos;
};

/* Coordinates are paired so clipping never splits a scalar.  */
struct emacs_view
{
  struct emacs_location point, begin, end;
};

enum emacs_anchor
{
  EMACS_LOCAL, EMACS_VIEW_POINT, EMACS_VIEW_BEGIN, EMACS_VIEW_END
};

bool emacs_view_restrict (struct emacs_view *view, struct emacs_location begin,
                          struct emacs_location end);

/* Apply an edit inside the writing view.  Its lower bound stays put,
   including at an insertion into an empty restriction.  */
void emacs_view_replace (struct emacs_view *writer, struct emacs_location from,
                         struct emacs_location to, struct emacs_location inserted,
                         enum emacs_position_bias point_bias);

/* One weak chain per document, including all indirect views.  Hosts
   embed the node in stable storage and unlink before reclaiming it.
   Both coordinates use the origin of the host's edit ranges.  */
struct emacs_marker
{
  struct emacs_marker *prev, *next;
  union
  {
    struct emacs_location local;
    struct emacs_view *view;
  };
  enum emacs_position_bias bias;
  unsigned char anchor;
  bool need_adjustment;
};

/* View anchors participate in ordinary undo and weak-chain traversal,
   but have no private copy of the position.  */
static inline struct emacs_location *
emacs_marker_at (struct emacs_marker *m)
{
  switch (m->anchor)
    {
    case EMACS_VIEW_POINT: return &m->view->point;
    case EMACS_VIEW_BEGIN: return &m->view->begin;
    case EMACS_VIEW_END: return &m->view->end;
    default: return &m->local;
    }
}

static inline bool
emacs_marker_active (const struct emacs_marker *m, const struct emacs_view *active)
{
  return m->anchor != EMACS_LOCAL && m->view == active;
}

void emacs_view_bind (struct emacs_view *view, struct emacs_marker *point,
                      struct emacs_marker *begin, struct emacs_marker *end);
void emacs_marker_link (struct emacs_marker **head, struct emacs_marker *node);
void emacs_marker_unlink (struct emacs_marker **head, struct emacs_marker *node);
void emacs_markers_replace (struct emacs_marker *head, const struct emacs_view *active,
                            ptrdiff_t from, ptrdiff_t from_byte,
                            ptrdiff_t to, ptrdiff_t to_byte,
                            ptrdiff_t chars, ptrdiff_t bytes, bool before_markers);
void emacs_markers_transpose (struct emacs_marker *head, const struct emacs_view *active,
                              struct emacs_transposition chars,
                              struct emacs_transposition bytes);

/* A conversion deletes and reinserts text.  Preserve endpoints whose
   affinity would otherwise place them on the opposite boundary.  */
bool emacs_markers_prepare_conversion (struct emacs_marker *head, const struct emacs_view *active,
                                       ptrdiff_t from, ptrdiff_t to);
void emacs_markers_finish_conversion (struct emacs_marker *head, const struct emacs_view *active,
                                      ptrdiff_t from, ptrdiff_t from_byte,
                                      ptrdiff_t chars, ptrdiff_t bytes);

#ifdef __cplusplus
}
#endif
#endif
