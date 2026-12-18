/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_BUFFER_LAYOUT_H
#define EMACS_BUFFER_LAYOUT_H

/* Private compatibility writers.  A writable address can allocate and
   populate an entire layout.  Never keep one across GC, publication
   or callbacks.  Readers use buffer_read_at, buffer_copy_bytes or a
   text_reader instead.  */
enum { GAP_BYTES_DFL = 2000, GAP_BYTES_MIN = 20 };
extern void grow_buffer_gap (struct buffer *, ptrdiff_t);
extern void move_buffer_split (struct buffer *, ptrdiff_t, ptrdiff_t);
extern void discard_buffer_view (struct buffer *);
extern void resize_buffer_view (struct buffer *, ptrdiff_t, ptrdiff_t, ptrdiff_t);
extern void materialize_buffer_view (struct buffer *);

#define BUF_GPT(b) ((b)->text->gpt)
#define BUF_GPT_BYTE(b) ((b)->text->gpt_byte)
#define BUF_GAP_SIZE(b) ((b)->text->gap_size)
#define GPT BUF_GPT (current_buffer)
#define GPT_BYTE BUF_GPT_BYTE (current_buffer)
#define GAP_SIZE BUF_GAP_SIZE (current_buffer)

static inline unsigned char *
buffer_view_address (struct buffer *b)
{
  if (!b->text->beg && BUFFER_LIVE_P (b))
    materialize_buffer_view (b);
  return b->text->beg;
}

static inline unsigned char *
BUF_GPT_ADDR (struct buffer *b)
{
  return buffer_view_address (b) + (BUF_GPT_BYTE (b) - BEG_BYTE);
}

static inline unsigned char *
BUF_GAP_END_ADDR (struct buffer *b)
{
  return BUF_GPT_ADDR (b) + BUF_GAP_SIZE (b);
}

static inline unsigned char *
buffer_writable_at (struct buffer *b, ptrdiff_t byte)
{
  return buffer_view_address (b) + (byte - BEG_BYTE)
    + (byte < BUF_GPT_BYTE (b) ? 0 : BUF_GAP_SIZE (b));
}

#define BYTE_POS_ADDR(byte) buffer_writable_at (current_buffer, (byte))

#define BEG_ADDR buffer_view_address (current_buffer)
#define GPT_ADDR BUF_GPT_ADDR (current_buffer)
#define GAP_END_ADDR BUF_GAP_END_ADDR (current_buffer)

#endif
