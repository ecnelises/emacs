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

/* Redisplay iterators can be copied, shelved and resumed after Lisp
   runs.  Cache the last immutable run on its owner, never on an iterator.
   A probe at EOF returns a sentinel without reading past the last leaf.
   Consume the result before any allocation, callback or edit.  */
static inline const unsigned char *
display_text_at (ptrdiff_t byte)
{
  static const unsigned char eof;
  if (byte < BEG_BYTE || byte >= Z_BYTE)
    return &eof;
#ifdef EMACS_CORE
  struct Lisp_Snapshot *s = buffer_text_snapshot (current_buffer);
  if (s)
    {
      if (byte < s->display_start || byte >= s->display_end)
        {
          size_t first, last;
          s->display_data = emacs_rope_leaf (s->rope, byte - BEG_BYTE,
                                             &first, &last);
          if (!s->display_data)
            emacs_abort ();
          s->display_start = BEG_BYTE + first;
          s->display_end = BEG_BYTE + last;
        }
      return s->display_data + (byte - s->display_start);
    }
#endif
  return BUF_BYTE_ADDRESS (current_buffer, byte);
}

static inline unsigned char
display_byte (ptrdiff_t byte)
{
  return *display_text_at (byte);
}

static inline int
display_character (ptrdiff_t byte)
{
  const unsigned char *p = display_text_at (byte);
  return NILP (BVAR (current_buffer, enable_multibyte_characters))
    ? *p : STRING_CHAR (p);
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
      *owner = BVAR (b->base_buffer ? b->base_buffer : b, snapshot_root);
      record_gc_roots (owner, 1);
      return true;
    }
#endif
  return false;
}

/* A pinned leaf survives allocation.  A fallback span may have moved,
   so fetch it anew.  Never attach a new unpinned root mid-scan.  */
static inline const unsigned char *
text_reader_resume (struct text_reader *r, ptrdiff_t byte)
{
#ifdef EMACS_CORE
  if (!r->root)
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
