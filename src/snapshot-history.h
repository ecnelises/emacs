/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_SNAPSHOT_HISTORY_H
#define EMACS_SNAPSHOT_HISTORY_H

#include "core/snapshot.h"

/* Minimum number of adjacent translated characters worth retaining
   as one detached range instead of individual replacement records.  */
enum { TRANSLATION_FRAGMENT_MIN = 128 };

extern void record_checked_translation (ptrdiff_t, ptrdiff_t, Lisp_Object);

/* Editor thread only.  May allocate a range index for restricted input.  */
extern const struct emacs_rope *snapshot_exact_rope (Lisp_Object);

static inline const struct emacs_rope *
buffer_text_rope (struct buffer *b)
{
  struct Lisp_Snapshot *s = buffer_text_snapshot (b);
  return s ? s->rope : NULL;
}

/* Also accepts Emacs byte escapes.  Never pass to UTF-8 consumers.  */
static inline const struct emacs_rope *
buffer_storage_rope (struct buffer *b)
{
  struct Lisp_Snapshot *s = buffer_storage_snapshot (b);
  return s ? s->rope : NULL;
}

static inline const struct emacs_rope *
current_buffer_rope (void)
{
  return buffer_text_rope (current_buffer);
}

#ifdef HAVE_MAPPED_BUFFER_VIEW
/* Transfer the complete private layout only after both runs validate.
   Callers must publish the returned root before requesting raw bytes.  */
static inline struct emacs_rope *
take_buffer_mapping (size_t left, size_t gap, size_t right,
                     size_t characters, size_t *allocated)
{
  struct buffer_text *text = current_buffer->text;
  eassert (text->mapped_bytes && !text->inhibit_shrinking);
  struct emacs_rope *root = emacs_rope_take_mapping (text->beg, text->mapped_bytes,
                                                     left, gap, right, characters,
                                                     allocated);
  if (root)
    {
      text->beg = NULL;
      text->mapped_bytes = 0;
    }
  return root;
}
#endif

/* Allocate the GC owner before borrowing input bytes.  Only a complete
   current root can supply the unchanged prefix and suffix.  */
static inline struct Lisp_Snapshot *
begin_buffer_edit (void)
{
  return current_buffer_rope ()
    ? ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT)
    : NULL;
}

/* Allocate the GC owner before borrowing Lisp string data.  */
static inline struct Lisp_Snapshot *
begin_storage_edit (void)
{
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  return buffer_storage_rope (current_buffer)
    ? ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT)
    : NULL;
#else
  return begin_buffer_edit ();
#endif
}

/* A pinned layout can only publish strict successors.  */
static inline bool
private_edit_allowed (void)
{
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  return initialized && !current_buffer->text->inhibit_shrinking;
#else
  return false;
#endif
}

static inline struct Lisp_Snapshot *
begin_in_place_edit (bool inserting_escape)
{
  if (private_edit_allowed ())
    return begin_storage_edit ();
  return inserting_escape ? NULL : begin_buffer_edit ();
}

extern void publish_in_place_edit (Lisp_Object);
extern void initialize_empty_snapshot (struct buffer *);
extern Lisp_Object build_buffer_edit (struct Lisp_Snapshot *, ptrdiff_t,
                                      ptrdiff_t, const unsigned char *,
                                      ptrdiff_t, ptrdiff_t);
extern Lisp_Object compose_buffer_fragment (const struct emacs_rope_piece *,
                                            size_t);
extern Lisp_Object detached_snapshot (struct Lisp_Snapshot *, size_t);
/* A complete successor replaces every unpinned writable layout.  */
static inline bool
buffer_edit_needs_copy (void)
{
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  return current_buffer->text->inhibit_shrinking && current_buffer->text->beg;
#else
  return true;
#endif
}

extern void write_pinned_range (const struct emacs_rope *, ptrdiff_t, ptrdiff_t);
extern void insert_snapshot_text (Lisp_Object);
extern void replace_converted_range (ptrdiff_t, ptrdiff_t, Lisp_Object);
extern void insert_decoded_output (struct buffer *, Lisp_Object, bool);
extern void insert_encoded_unibyte (Lisp_Object, size_t, size_t,
                                     struct emacs_unicode_output, unsigned,
                                     ptrdiff_t, bool);
extern void insert_encoded_bytes (struct buffer *, bool);
extern Lisp_Object insert_decoded_snapshot (Lisp_Object, bool);
extern void publish_buffer_edit (Lisp_Object);
#ifdef HAVE_DEFERRED_BUFFER_VIEW
extern void publish_buffer_splice (Lisp_Object, ptrdiff_t, ptrdiff_t);
#endif
extern void publish_buffer_root (struct buffer *, Lisp_Object);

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
