/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_TEXT_READER_H
#define EMACS_TEXT_READER_H

/* Borrow one scalar-aligned run at a time.  Positions are one-based
   buffer byte positions.  Discard the reader before edits or callbacks
   that can relocate the buffer or replace its root.  */
struct text_reader
{
  struct buffer *buffer;
#ifdef EMACS_CORE
  const struct emacs_rope *root;
#endif
  ptrdiff_t start, end;
  const unsigned char *data;
};

static inline struct text_reader
text_reader_for (struct buffer *b)
{
  return (struct text_reader) {
    .buffer = b,
#ifdef EMACS_CORE
    .root = buffer_text_rope (b),
#endif
  };
}

/* For consumers of internal Emacs characters only.  Encoders and
   Unicode services must keep using the strict text_reader_for.  */
static inline struct text_reader
storage_reader_for (struct buffer *b)
{
#ifdef EMACS_CORE
  return (struct text_reader) { .buffer = b, .root = buffer_storage_rope (b) };
#else
  return text_reader_for (b);
#endif
}

static inline const unsigned char *
text_reader_at (struct text_reader *r, ptrdiff_t byte)
{
  if (byte < r->start || byte >= r->end)
    {
#ifdef EMACS_CORE
      if (r->root)
        {
          size_t first, last;
          r->data = emacs_rope_leaf (r->root, byte - BEG_BYTE, &first, &last);
          if (!r->data)
            emacs_abort ();
          r->start = BEG_BYTE + first;
          r->end = BEG_BYTE + last;
        }
      else
#endif
        {
          struct buffer *b = r->buffer;
          ptrdiff_t gap = BUF_GPT_BYTE (b);
          r->start = byte < gap ? BEG_BYTE : gap;
          r->end = byte < gap ? gap : BUF_Z_BYTE (b);
          r->data = BUF_BYTE_ADDRESS (b, r->start);
        }
    }
  return r->data + (byte - r->start);
}

/* Keep a published version alive across display and syntax callbacks.
   OWNER must remain on the caller's stack until it unwinds the binding.  */
static inline bool
text_reader_pin (struct text_reader *r, Lisp_Object *owner)
{
#ifdef EMACS_CORE
  if (r->root)
    {
      struct buffer *b = r->buffer;
      struct buffer *base = b->base_buffer ? b->base_buffer : b;
      *owner = emacs_rope_has_byte8 (r->root)
        ? BVAR (base, snapshot_mixed) : BVAR (base, snapshot_root);
      eassert (!NILP (*owner) && XSNAPSHOT (*owner)->rope == r->root);
      record_gc_roots (owner, 1);
      return true;
    }
#endif
  return false;
}

/* A pinned leaf survives allocation.  For a live buffer reacquire
   the current run, including when a callback published its first root.
   Borrow the owner's cached leaf only until the next callback.  Never
   attach an unpinned root to the reader.  */
static inline const unsigned char *
text_reader_resume (struct text_reader *r, ptrdiff_t byte)
{
#ifdef EMACS_CORE
  if (r->root)
    return text_reader_at (r, byte);
  struct Lisp_Snapshot *s = buffer_text_snapshot (r->buffer);
  if (s)
    {
      if (byte < s->leaf_start || byte >= s->leaf_end)
        buffer_cache_leaf (s, byte);
      r->start = s->leaf_start;
      r->end = s->leaf_end;
      r->data = s->leaf_data;
      return r->data + (byte - r->start);
    }
#endif
  r->start = r->end = 0;
  return text_reader_at (r, byte);
}

/* Return the preceding character head and update the byte cursor.  */
static inline const unsigned char *
text_reader_previous (struct text_reader *r, ptrdiff_t *byte)
{
  const unsigned char *p = text_reader_at (r, --*byte);
  if (!NILP (BVAR (r->buffer, enable_multibyte_characters)))
    while (!CHAR_HEAD_P (*p))
      --p, --*byte;
  return p;
}

static inline int
text_reader_next (struct text_reader *r, ptrdiff_t *pos, ptrdiff_t *byte)
{
  const unsigned char *p = text_reader_at (r, *byte);
  ++*pos;
  if (NILP (BVAR (r->buffer, enable_multibyte_characters)))
    {
      ++*byte;
      return *p;
    }
  int bytes;
  int c = string_char_and_length (p, &bytes);
  *byte += bytes;
  return c;
}

#endif
