/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_SNAPSHOT_HISTORY_H
#define EMACS_SNAPSHOT_HISTORY_H

#include "core/snapshot.h"
#include "core/markers.h"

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
buffer_binary_rope (struct buffer *b)
{
  struct buffer *owner = b->base_buffer ? b->base_buffer : b;
  Lisp_Object root = BVAR (owner, snapshot_binary);
  return NILP (root) ? NULL : XSNAPSHOT (root)->rope;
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

/* Allocate the GC owner before borrowing Lisp string data.  */
static inline struct Lisp_Snapshot *
begin_storage_edit (void)
{
  return buffer_storage_rope (current_buffer)
    ? ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT)
    : NULL;
}

/* Splices and byte-aware rewrites accept a binary version.  Keep it away from
   scalar-based consumers such as case conversion and translation.  */
static inline struct Lisp_Snapshot *
begin_splice_edit (void)
{
  if (!NILP (BVAR (current_buffer, enable_multibyte_characters)))
    return begin_storage_edit ();
  return buffer_binary_rope (current_buffer)
    ? ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT)
    : NULL;
}

/* Keep the exact immutable version without retaining its Lisp owner,
   cursor, revision, restrictions or property runs.  Only a fresh
   snapshot can adopt this reference.  */
static inline void
retain_snapshot_root (struct Lisp_Snapshot *s, const struct emacs_rope *root,
                      bool restored)
{
  eassert (!s->rope && root);
  s->rope = emacs_rope_retain (root);
  s->ownership = restored ? SNAPSHOT_RESTORED : SNAPSHOT_SHARED;
}

/* Private roots require publication without a writable layout.  */
static inline bool
private_edit_allowed (void)
{
  return initialized;
}

static inline struct Lisp_Snapshot *
begin_in_place_edit (bool inserting_escape)
{
  if (private_edit_allowed ())
    return begin_storage_edit ();
  return inserting_escape ? NULL : begin_buffer_edit ();
}

extern void detach_dumped_text (void);
extern void reserve_unindexed_splice (struct buffer_splice);
extern void stage_splice_bytes (struct buffer_splice, const void *);
extern void stage_splice_text (struct buffer_splice, const unsigned char *,
                               ptrdiff_t, bool);
extern void stage_splice_rope (struct buffer_splice, const struct emacs_rope *,
                               size_t);
extern void stage_splice_blocks (struct buffer_splice, const struct decoded_block *);
extern void stage_splice_buffer (struct buffer_splice, struct buffer *,
                                 ptrdiff_t, ptrdiff_t);
extern void stage_coding_sample (struct buffer_splice, const unsigned char *);
extern void stage_encoded_splice (struct buffer_splice, const struct emacs_rope *,
                                  size_t, size_t, struct emacs_unicode_output,
                                  unsigned);
extern ptrdiff_t multibyte_range_size (struct buffer *, ptrdiff_t, ptrdiff_t);
extern void publish_unindexed_splice (struct buffer_splice);

extern Lisp_Object install_buffer_snapshot (Lisp_Object, ptrdiff_t);
extern struct emacs_rope *capture_unindexed_buffer (const struct emacs_rope *,
                                                     size_t, bool, size_t *);
extern void prepare_unindexed_transposition (struct emacs_transposition);
extern void transpose_unindexed_bytes (struct emacs_transposition);
extern void fill_unindexed_bytes (ptrdiff_t, ptrdiff_t, const unsigned char *, int);
extern Lisp_Object make_empty_buffer_root (void);
extern void initialize_empty_snapshot (struct buffer *);
extern Lisp_Object build_buffer_edit (struct Lisp_Snapshot *, ptrdiff_t,
                                      ptrdiff_t, const unsigned char *,
                                      ptrdiff_t, ptrdiff_t, bool);
extern Lisp_Object compose_buffer_fragment (const struct emacs_rope_piece *,
                                            size_t);
extern Lisp_Object detached_snapshot (struct Lisp_Snapshot *, size_t);
extern void insert_snapshot_text (Lisp_Object);
extern void insert_encoded_unibyte (Lisp_Object, size_t, size_t,
                                     struct emacs_unicode_output, unsigned,
                                     ptrdiff_t, bool);
extern Lisp_Object insert_decoded_snapshot (Lisp_Object, bool);
extern void publish_buffer_splice (Lisp_Object);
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
