/* Interface to zlib.
   Copyright (C) 2013-2026 Free Software Foundation, Inc.

This file is part of GNU Emacs.

GNU Emacs is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or (at
your option) any later version.

GNU Emacs is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.  */

#include <config.h>

#ifdef HAVE_ZLIB

#include <zlib.h>

#include "lisp.h"
#include "buffer.h"
#include "composite.h"
#ifdef EMACS_CORE
# include "snapshot-history.h"
#endif
#include "text-reader.h"
#include "md5.h"

#ifdef WINDOWSNT
# include <windows.h>
# include "w32common.h"
# include "w32.h"

DEF_DLL_FN (int, inflateInit2_,
	    (z_streamp strm, int windowBits, const char *version,
	     int stream_size));
DEF_DLL_FN (int, inflate, (z_streamp strm, int flush));
DEF_DLL_FN (int, inflateEnd, (z_streamp strm));

static bool zlib_initialized;

static bool
init_zlib_functions (void)
{
  HMODULE library = w32_delayed_load (Qzlib);

  if (!library)
    return false;

  LOAD_DLL_FN (library, inflateInit2_);
  LOAD_DLL_FN (library, inflate);
  LOAD_DLL_FN (library, inflateEnd);
  return true;
}

# undef inflate
# undef inflateEnd
# undef inflateInit2_

# define inflate fn_inflate
# define inflateEnd fn_inflateEnd
# define inflateInit2_ fn_inflateInit2_

#endif	/* WINDOWSNT */


#ifdef HAVE_NATIVE_COMP

# define MD5_BLOCKSIZE 32768 /* From md5.c  */

static char acc_buff[2 * MD5_BLOCKSIZE];
static size_t acc_size;

static void
accumulate_and_process_md5 (void *data, size_t len, struct md5_ctx *ctxt)
{
  eassert (len <= MD5_BLOCKSIZE);
  /* We may optimize this saving some of these memcpy/move using
     directly the outer buffers but so far don't bother.  */
  memcpy (acc_buff + acc_size, data, len);
  acc_size += len;
  if (acc_size >= MD5_BLOCKSIZE)
    {
      acc_size -= MD5_BLOCKSIZE;
      md5_process_block (acc_buff, MD5_BLOCKSIZE, ctxt);
      memmove (acc_buff, acc_buff + MD5_BLOCKSIZE, acc_size);
    }
}

static void
final_process_md5 (struct md5_ctx *ctxt)
{
  if (acc_size)
    {
      md5_process_bytes (acc_buff, acc_size, ctxt);
      acc_size = 0;
    }
}

int
md5_gz_stream (FILE *source, void *resblock)
{
  z_stream stream;
  unsigned char in[MD5_BLOCKSIZE];
  unsigned char out[MD5_BLOCKSIZE];

# ifdef WINDOWSNT
  if (!zlib_initialized)
    zlib_initialized = init_zlib_functions ();
  if (!zlib_initialized)
    {
      message1 ("zlib library not found");
      return -1;
    }
# endif

  eassert (!acc_size);

  struct md5_ctx ctx;
  md5_init_ctx (&ctx);

  /* allocate inflate state */
  stream.zalloc = Z_NULL;
  stream.zfree = Z_NULL;
  stream.opaque = Z_NULL;
  stream.avail_in = 0;
  stream.next_in = Z_NULL;
  int res = inflateInit2 (&stream, MAX_WBITS + 32);
  if (res != Z_OK)
    return -1;

  do {
    stream.avail_in = fread (in, 1, MD5_BLOCKSIZE, source);
    if (ferror (source)) {
      inflateEnd (&stream);
      return -1;
    }
    if (stream.avail_in == 0)
      break;
    stream.next_in = in;

    do {
      stream.avail_out = MD5_BLOCKSIZE;
      stream.next_out = out;
      res = inflate (&stream, Z_NO_FLUSH);

      if (res != Z_OK && res != Z_STREAM_END)
	return -1;

      accumulate_and_process_md5 (out, MD5_BLOCKSIZE - stream.avail_out, &ctx);
    } while (stream.avail_in && !stream.avail_out);

  } while (res != Z_STREAM_END);

  final_process_md5 (&ctx);
  inflateEnd (&stream);

  if (res != Z_STREAM_END)
    return -1;

  md5_finish_ctx (&ctx, resblock);

  return 0;
}
# undef MD5_BLOCKSIZE
#endif



struct inflate_output
{
  z_stream stream;
  struct decoded_block *first;
};

static void
unwind_decompress (void *arg)
{
  struct inflate_output *output = arg;
  if (output->stream.state)
    inflateEnd (&output->stream);
  while (output->first)
    {
      struct decoded_block *block = output->first;
      output->first = block->next;
      xfree (block);
    }
}

DEFUN ("zlib-available-p", Fzlib_available_p, Szlib_available_p, 0, 0, 0,
       doc: /* Return t if zlib decompression is available in this instance of Emacs.  */)
     (void)
{
#ifdef WINDOWSNT
  Lisp_Object found = Fassq (Qzlib, Vlibrary_cache);
  if (CONSP (found))
    return XCDR (found);
  else
    {
      Lisp_Object status;
      zlib_initialized = init_zlib_functions ();
      status = zlib_initialized ? Qt : Qnil;
      Vlibrary_cache = Fcons (Fcons (Qzlib, status), Vlibrary_cache);
      return status;
    }
#else
  return Qt;
#endif
}

DEFUN ("zlib-decompress-region", Fzlib_decompress_region,
       Szlib_decompress_region,
       2, 3, 0,
       doc: /* Decompress a gzip- or zlib-compressed region.
Replace the text in the region by the decompressed data.

If optional parameter ALLOW-PARTIAL is nil or omitted, then on
failure, return nil and leave the data in place.  Otherwise, return
the number of bytes that were not decompressed and replace the region
text by whatever data was successfully decompressed (similar to gzip).
If decompression is completely successful return t.

Rejected input without ALLOW-PARTIAL leaves undo history and the
modified flag unchanged and does not run change hooks.
This function can be called only in unibyte buffers.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object allow_partial)
{
  ptrdiff_t istart, iend, pos_byte;
  specpdl_ref count = SPECPDL_INDEX ();

  validate_region (&start, &end);

  if (! NILP (BVAR (current_buffer, enable_multibyte_characters)))
    error ("This function can be called only in unibyte buffers");

#ifdef WINDOWSNT
  if (!zlib_initialized)
    zlib_initialized = init_zlib_functions ();
  if (!zlib_initialized)
    {
      message1 ("zlib library not found");
      return Qnil;
    }
#endif

  /* This is a unibyte buffer, so character positions and bytes are
     the same.  */
  istart = XFIXNUM (start);
  iend = XFIXNUM (end);

  struct buffer *target = current_buffer;
  modiff_count version = CHARS_MODIFF;
  struct inflate_output output = {0};
  record_unwind_protect_ptr (unwind_decompress, &output);
  z_stream *stream = &output.stream;
  /* Accept both gzip and zlib streams.  */
  if (inflateInit2 (stream, MAX_WBITS + 32) != Z_OK)
    return unbind_to (count, Qnil);

  enum { block_size = 64 * 1024 };
  struct decoded_block *tail = NULL;
  ptrdiff_t produced = 0;
  int status;
  pos_byte = istart;
  do
    {
      if (!tail || tail->used == block_size)
        {
          struct decoded_block *block = xmalloc (sizeof *block + block_size);
          block->bytes = (unsigned char *) (block + 1);
          block->next = NULL;
          block->used = 0;
          if (tail)
            tail->next = block;
          else
            output.first = block;
          tail = block;
        }

      /* Never keep borrowed input across a quit or a layout change.  */
      struct text_reader reader = storage_reader_for (target);
      const unsigned char *input = pos_byte < iend
        ? text_reader_at (&reader, pos_byte) : NULL;
      uInt available = input ? min (min (iend, reader.end) - pos_byte,
                                    block_size) : 0;
      stream->next_in = (Bytef *) input;
      stream->avail_in = available;
      stream->next_out = tail->bytes + tail->used;
      stream->avail_out = block_size - tail->used;
      status = inflate (stream, Z_NO_FLUSH);
      stream->next_in = Z_NULL;
      pos_byte += available - stream->avail_in;
      ptrdiff_t used = block_size - stream->avail_out;
      if (used - tail->used > BUF_BYTES_MAX - (Z_BYTE - (iend - istart)) - produced)
        buffer_overflow ();
      produced += used - tail->used;
      tail->used = used;
      maybe_quit ();
      if (target != current_buffer || version != CHARS_MODIFF
          || !NILP (BVAR (target, enable_multibyte_characters))
          || istart < BEGV || iend > ZV)
        error ("Decompression target changed during decoding");
    }
  while (status == Z_OK);

  if (status != Z_STREAM_END && NILP (allow_partial))
    return unbind_to (count, Qnil);
  Lisp_Object ret = status == Z_STREAM_END ? Qt : make_int (iend - pos_byte);

  /* A rejected stream has no visible edits, hooks or undo entries.  */
  prepare_to_modify_buffer (istart, iend, NULL);
  if (target != current_buffer || version != CHARS_MODIFF
      || !NILP (BVAR (target, enable_multibyte_characters))
      || istart < BEGV || iend > ZV)
    error ("Decompression target changed during preparation");
  ptrdiff_t old_point = PT;
  replace_decoded_blocks (istart, iend, output.first);
  unbind_to (count, Qnil);
  TEMP_SET_PT_BOTH (min (old_point, ZV), min (old_point, ZV));
  signal_after_change (istart, iend - istart, produced);
  update_compositions (istart, istart, CHECK_HEAD);

  return ret;
}


/***********************************************************************
			    Initialization
 ***********************************************************************/
void
syms_of_decompress (void)
{
  defsubr (&Szlib_decompress_region);
  defsubr (&Szlib_available_p);
}

#endif /* HAVE_ZLIB */
