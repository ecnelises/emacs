/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_SNAPSHOT_HISTORY_H
#define EMACS_SNAPSHOT_HISTORY_H

#include "core/snapshot.h"

/* Owned by buffer_text so indirect buffers see the same byte shifts.
   A history holds no text, Lisp objects or references to old roots.  */
struct snapshot_history
{
  modiff_count version;
  ptrdiff_t origin;
  size_t count;
  struct emacs_rope_change changes[64];
};

/* Record byte shifts without allocating on the editing path.  Coalesce
   contiguous typing, forward deletes and backspaces.  A missing hint
   can only reduce sharing because capture checks the actual bytes.  */
static inline void
record_snapshot_change (struct snapshot_history *h, ptrdiff_t byte,
                        size_t removed, size_t inserted)
{
  if (!h || !h->version || removed == inserted)
    return;
  if (byte < h->origin)
    {
      h->version = 0;
      return;
    }

  size_t pos = byte - h->origin;
  struct emacs_rope_change *last = h->count ? &h->changes[h->count - 1] : NULL;
  if (last && !removed && pos == last->start + last->inserted)
    last->inserted += inserted;
  else if (last && !inserted && !last->inserted
           && (pos == last->start || pos + removed == last->start))
    {
      last->start = pos;
      last->removed += removed;
    }
  else if (h->count == ARRAYELTS (h->changes))
    h->version = 0;
  else
    h->changes[h->count++] = (struct emacs_rope_change) {
      pos, removed, inserted
    };
}

#endif
