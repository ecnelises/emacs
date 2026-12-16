/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_SNAPSHOT_HISTORY_H
#define EMACS_SNAPSHOT_HISTORY_H

#include "core/snapshot.h"

/* Borrow the current full text only until the next allocation or
   callback.  A stale root is still useful as a recapture baseline.  */
static inline struct Lisp_Snapshot *
buffer_text_snapshot (struct buffer *b)
{
  struct buffer *owner = b->base_buffer ? b->base_buffer : b;
  Lisp_Object root = BVAR (owner, snapshot_root);
  if (NILP (root) || NILP (BVAR (b, enable_multibyte_characters)))
    return NULL;
  struct Lisp_Snapshot *s = XSNAPSHOT (root);
  return (s->version == BUF_CHARS_MODIFF (b) && s->begin == BEG
          && s->characters == BUF_Z (b) - BEG && s->bytes == BUF_Z_BYTE (b) - BEG_BYTE)
    ? s : NULL;
}

static inline const struct emacs_rope *
buffer_text_rope (struct buffer *b)
{
  struct Lisp_Snapshot *s = buffer_text_snapshot (b);
  return s ? s->rope : NULL;
}

static inline const struct emacs_rope *
current_buffer_rope (void)
{
  return buffer_text_rope (current_buffer);
}

/* Allocate the GC owner before borrowing input bytes.  Only a complete
   current root can supply the unchanged prefix and suffix.  */
static inline struct Lisp_Snapshot *
begin_buffer_edit (void)
{
  return current_buffer_rope ()
    ? ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT)
    : NULL;
}

extern void initialize_empty_snapshot (struct buffer *);
extern Lisp_Object build_buffer_edit (struct Lisp_Snapshot *, ptrdiff_t,
                                      ptrdiff_t, const unsigned char *,
                                      ptrdiff_t, ptrdiff_t);
extern Lisp_Object compose_buffer_fragment (const struct emacs_rope_piece *,
                                            size_t);
extern Lisp_Object detached_snapshot (struct Lisp_Snapshot *, size_t);
extern void restore_rope_changes (const struct emacs_rope *,
                                  const struct emacs_rope *, size_t, size_t);
extern void insert_snapshot_text (Lisp_Object);
extern Lisp_Object insert_decoded_snapshot (Lisp_Object, bool);
extern void publish_buffer_edit (Lisp_Object);

/* Owned by buffer_text so indirect buffers see the same byte shifts.
   A history holds no text, Lisp objects or references to old roots.  */
struct snapshot_history
{
  modiff_count version, exact_through;
  ptrdiff_t begin, origin, base_bytes;
  size_t count;
  struct emacs_rope_change changes[64];
};

/* Record splices without allocating on the editing path.  EXACT means
   bytes outside the given range are unchanged by this transition.  */
static inline void
record_snapshot_change (struct snapshot_history *h, ptrdiff_t byte,
                        size_t removed, size_t inserted, bool exact)
{
  if (!h || !h->version)
    return;
  /* Any missing transition or in-place rewrite disables local capture
     until a new complete baseline is published.  Hints remain usable.  */
  if (!exact || h->exact_through != CHARS_MODIFF)
    h->exact_through = 0;
  else
    h->exact_through = MODIFF;
  /* Equal-length replacements still invalidate interior leaves.  */
  if (removed == inserted && (!exact || !removed))
    return;
  if (byte < h->origin)
    {
      h->version = 0;
      return;
    }

  size_t pos = byte - h->origin;
  struct emacs_rope_change *last = h->count ? &h->changes[h->count - 1] : NULL;
  /* Consecutive edits touching either end of the last output consume
     adjacent source ranges.  Merge them in either traversal order.  */
  if (last && (pos == last->start + last->inserted
               || pos + removed == last->start))
    {
      last->start = min (last->start, pos);
      last->removed += removed;
      last->inserted += inserted;
    }
  else if (h->count == ARRAYELTS (h->changes))
    h->version = 0;
  else
    h->changes[h->count++] = (struct emacs_rope_change) {
      pos, removed, inserted
    };
}

#endif
