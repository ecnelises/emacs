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

#endif
