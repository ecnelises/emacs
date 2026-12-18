/* Buffer insertion/deletion and gap motion for GNU Emacs. -*- coding: utf-8 -*-
   Copyright (C) 1985-1986, 1993-1995, 1997-2026 Free Software
   Foundation, Inc.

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

#include <intprops.h>
#ifdef __APPLE__
# include <unistd.h>
#endif

#include "lisp.h"
#include "composite.h"
#include "intervals.h"
#include "character.h"
#include "buffer.h"
#include "core/position.h"
#ifdef EMACS_CORE
# include "snapshot-history.h"
#else
# define begin_buffer_edit() NULL
#endif
#include "text-reader.h"
#include "window.h"
#include "region-cache.h"
#include "pdumper.h"

#ifdef HAVE_TREE_SITTER
#include "treesit.h"
#endif

#ifdef EMACS_CORE
static Lisp_Object live_buffer_edit (struct Lisp_Snapshot *, ptrdiff_t, ptrdiff_t,
                                     struct buffer *, ptrdiff_t, ptrdiff_t,
                                     ptrdiff_t, ptrdiff_t, ptrdiff_t);
static Lisp_Object buffer_range_edit (struct Lisp_Snapshot *, ptrdiff_t, ptrdiff_t,
                                     const struct emacs_rope *, ptrdiff_t,
                                     ptrdiff_t);
#endif
static void insert_from_text (Lisp_Object, ptrdiff_t, ptrdiff_t, ptrdiff_t,
			      ptrdiff_t, bool, bool);
static void insert_from_buffer_1 (struct buffer *, ptrdiff_t, ptrdiff_t, bool);
static void gap_left (ptrdiff_t, ptrdiff_t);
static void gap_right (ptrdiff_t, ptrdiff_t);

/* List of elements of the form (BEG-UNCHANGED END-UNCHANGED CHANGE-AMOUNT)
   describing changes which happened while combine_after_change_calls
   was non-nil.  We use this to decide how to call them
   once the deferral ends.

   In each element.
   BEG-UNCHANGED is the number of chars before the changed range.
   END-UNCHANGED is the number of chars after the changed range,
   and CHANGE-AMOUNT is the number of characters inserted by the change
   (negative for a deletion).  */
static Lisp_Object combine_after_change_list;

/* Buffer which combine_after_change_list is about.  */
static Lisp_Object combine_after_change_buffer;

static void signal_before_change (ptrdiff_t, ptrdiff_t, ptrdiff_t *);

/* Also used in marker.c to enable expensive marker checks.  */

#ifdef MARKER_DEBUG

static void
check_markers (void)
{
  struct emacs_marker *tail;
  bool multibyte = ! NILP (BVAR (current_buffer, enable_multibyte_characters));

  for (tail = BUF_MARKERS (current_buffer); tail; tail = tail->next)
    {
      if (marker_owner (tail)->buffer->text != current_buffer->text)
	emacs_abort ();
      if (emacs_marker_at (tail)->charpos > Z)
	emacs_abort ();
      if (emacs_marker_at (tail)->bytepos > Z_BYTE)
	emacs_abort ();
      if (multibyte && ! CHAR_HEAD_P (FETCH_BYTE (emacs_marker_at (tail)->bytepos)))
	emacs_abort ();
    }
}

#else /* not MARKER_DEBUG */

#define check_markers() do { } while (0)

#endif /* MARKER_DEBUG */

/* Move gap to byte position BYTEPOS, which is also char position CHARPOS.
   Note that this can quit!  */

void
move_gap_both (ptrdiff_t charpos, ptrdiff_t bytepos)
{
  eassert (charpos == BYTE_TO_CHAR (bytepos)
	   && bytepos == CHAR_TO_BYTE (charpos));
  if (bytepos < GPT_BYTE)
    gap_left (charpos, bytepos);
  else if (bytepos > GPT_BYTE)
    gap_right (charpos, bytepos);
}

/* Move the gap to a position less than the current GPT.
   BYTEPOS describes the new position as a byte position,
   and CHARPOS is the corresponding char position.  */

static void
gap_left (ptrdiff_t charpos, ptrdiff_t bytepos)
{
  unsigned char *to, *from;
  ptrdiff_t i;
  ptrdiff_t new_s1;

  i = GPT_BYTE;
  to = GAP_END_ADDR;
  from = GPT_ADDR;
  new_s1 = GPT_BYTE; /* May point in the middle of multibyte sequences.  */

  /* Now copy the characters.  To move the gap down,
     copy characters up.  */

  while (1)
    {
      /* I gets number of characters left to copy.  */
      i = new_s1 - bytepos;
      if (i == 0)
	break;
      /* If a quit is requested, stop copying now.
	 Change BYTEPOS to be where we have actually moved the gap to.
	 Note that this cannot happen when we are called to make the
	 gap larger or smaller, since make_gap_larger and
	 make_gap_smaller set inhibit-quit.  */
      if (QUITP)
	{
          /* FIXME: This can point in the middle of a multibyte character.  */
	  bytepos = new_s1;
	  charpos = BYTE_TO_CHAR (bytepos);
	  break;
	}
      /* Move at most 32000 chars before checking again for a quit.  */
      /* FIXME: This 32KB chunk size dates back to before 1991.
         Maybe we should bump it to reflect the >1000x increase
         in memory size and bandwidth since that time.
         Is it even worthwhile checking `quit` within this loop?
         Especially since make_gap_smaller/larger binds inhibit-quit anyway!  */
      if (i > 32000)
	i = 32000;
      new_s1 -= i;
      from -= i, to -= i;
      memmove (to, from, i);
    }

  /* Adjust buffer data structure, to put the gap at BYTEPOS.
     BYTEPOS is where the loop above stopped, which may be what
     was specified or may be where a quit was detected.  */
  GPT_BYTE = bytepos;
  GPT = charpos;
  eassert (charpos <= bytepos);
  if (GAP_SIZE > 0) *(GPT_ADDR) = 0; /* Put an anchor.  */
  maybe_quit ();
}

/* Move the gap to a position greater than the current GPT.
   BYTEPOS describes the new position as a byte position,
   and CHARPOS is the corresponding char position.  */

static void
gap_right (ptrdiff_t charpos, ptrdiff_t bytepos)
{
  register unsigned char *to, *from;
  register ptrdiff_t i;
  ptrdiff_t new_s1; /* May point in the middle of multibyte sequences.  */

  i = GPT_BYTE;
  from = GAP_END_ADDR;
  to = GPT_ADDR;
  new_s1 = GPT_BYTE;

  /* Now copy the characters.  To move the gap up,
     copy characters down.  */

  while (1)
    {
      /* I gets number of characters left to copy.  */
      i = bytepos - new_s1;
      if (i == 0)
	break;
      /* If a quit is requested, stop copying now.
	 Change BYTEPOS to be where we have actually moved the gap to.
	 Note that this cannot happen when we are called to make the
	 gap larger or smaller, since make_gap_larger and
	 make_gap_smaller set inhibit-quit.  */
      if (QUITP)
	{
          /* FIXME: This can point in the middle of a multibyte character.  */
	  bytepos = new_s1;
	  charpos = BYTE_TO_CHAR (bytepos);
	  break;
	}
      /* Move at most 32000 chars before checking again for a quit.  */
      if (i > 32000)
	i = 32000;
      new_s1 += i;
      memmove (to, from, i);
      from += i, to += i;
    }

  GPT = charpos;
  GPT_BYTE = bytepos;
  eassert (charpos <= bytepos);
  if (GAP_SIZE > 0) *(GPT_ADDR) = 0; /* Put an anchor.  */
  maybe_quit ();
}

/* If the selected window's old pointm is adjacent or covered by the
   region from FROM to TO, unsuspend auto hscroll in that window.  */

static void
adjust_suspend_auto_hscroll (ptrdiff_t from, ptrdiff_t to)
{
  if (WINDOWP (selected_window))
    {
      struct window *w = XWINDOW (selected_window);

      if (BUFFERP (w->contents)
	  && XBUFFER (w->contents) == current_buffer
	  && marker_location (XMARKER (w->old_pointm))->charpos >= from
	  && marker_location (XMARKER (w->old_pointm))->charpos <= to)
	w->suspend_auto_hscroll = 0;
    }
}


void
adjust_markers_for_delete (ptrdiff_t from, ptrdiff_t from_byte,
                           ptrdiff_t to, ptrdiff_t to_byte)
{
  adjust_suspend_auto_hscroll (from, to);
  emacs_markers_replace (BUF_MARKERS (current_buffer), &current_buffer->view,
                         from, from_byte, to, to_byte, 0, 0, false);
  adjust_overlays_for_delete (from, to - from);
}

static void
adjust_markers_for_insert (ptrdiff_t from, ptrdiff_t from_byte,
                           ptrdiff_t to, ptrdiff_t to_byte, bool before_markers)
{
  adjust_suspend_auto_hscroll (from, to);
  emacs_markers_replace (BUF_MARKERS (current_buffer), &current_buffer->view,
                         from, from_byte, from, from_byte,
                    to - from, to_byte - from_byte, before_markers);
  adjust_overlays_for_insert (from, to - from, before_markers);
}

/* Relocate the writing view without crossing interval boundaries or
   running motion hooks.  Sibling views follow the marker chain.  */
static void
edit_view (ptrdiff_t from, ptrdiff_t from_byte, ptrdiff_t to, ptrdiff_t to_byte,
           ptrdiff_t chars, ptrdiff_t bytes, enum emacs_position_bias bias)
{
  emacs_view_replace (&current_buffer->view,
                      (struct emacs_location) {from, from_byte},
                      (struct emacs_location) {to, to_byte},
                      (struct emacs_location) {chars, bytes}, bias);
  eassert (PT_BYTE >= PT && PT_BYTE - PT <= ZV_BYTE - ZV);
}

static void
adjust_markers_for_replace (ptrdiff_t from, ptrdiff_t from_byte,
                            ptrdiff_t old_chars, ptrdiff_t old_bytes,
                            ptrdiff_t new_chars, ptrdiff_t new_bytes)
{
  if (old_chars == 0)
    {
      adjust_markers_for_insert (from, from_byte, from + new_chars,
                                 from_byte + new_bytes, false);
      return;
    }
  adjust_suspend_auto_hscroll (from, from + old_chars);
  emacs_markers_replace (BUF_MARKERS (current_buffer), &current_buffer->view,
                         from, from_byte, from + old_chars, from_byte + old_bytes,
                    new_chars, new_bytes, false);
  check_markers ();

  adjust_overlays_for_insert (from + old_chars, new_chars, true);
  adjust_overlays_for_delete (from, old_chars);
}

/* Starting at POS (BYTEPOS), find the byte position corresponding to
   ENDPOS, which could be either before or after POS.  */
static ptrdiff_t
count_bytes (ptrdiff_t pos, ptrdiff_t bytepos, ptrdiff_t endpos)
{
  eassert (BEG_BYTE <= bytepos && bytepos <= Z_BYTE
	   && BEG <= endpos && endpos <= Z);

#ifdef EMACS_CORE
  const struct emacs_rope *root = buffer_storage_rope (current_buffer);
  if (root)
    {
      size_t offset;
      if (!emacs_rope_byte_offset (root, endpos - BEG, &offset))
        emacs_abort ();
      return BEG_BYTE + offset;
    }
#endif
  if (pos <= endpos)
    for ( ; pos < endpos; pos++)
      bytepos += next_char_len (bytepos);
  else
    for ( ; pos > endpos; pos--)
      bytepos -= prev_char_len (bytepos);

  return bytepos;
}

/* Adjust byte positions of markers when their character positions
   didn't change.  This is used in several places that replace text,
   but keep the character positions of the markers unchanged -- the
   byte positions could still change due to different numbers of bytes
   in the new text.

   FROM (FROM_BYTE) and TO (TO_BYTE) specify the region of text where
   changes have been done.  TO_Z, if non-zero, means all the markers
   whose positions are after TO should also be adjusted.  */
void
adjust_markers_bytepos (ptrdiff_t from, ptrdiff_t from_byte,
			ptrdiff_t to, ptrdiff_t to_byte, int to_z)
{
  ptrdiff_t beg = from, begbyte = from_byte;
  bool single = Z == Z_BYTE || (!to_z && to == to_byte);

  adjust_suspend_auto_hscroll (from, to);

  /* With LEAVE-MARKERS point also stays at its character position.
     A byte offset from before the swap can now split a scalar.  */
  if (!to_z && PT > from && PT < to)
    TEMP_SET_PT_BOTH (PT, single ? PT : count_bytes (from, from_byte, PT));

  for (struct emacs_marker *m = BUF_MARKERS (current_buffer); m; m = m->next)
    {
      struct emacs_location *pos = emacs_marker_at (m);
      if (emacs_marker_active (m, &current_buffer->view)
          || pos->charpos <= from || (!to_z && pos->charpos > to))
        continue;
      if (pos->charpos < beg && beg - pos->charpos > pos->charpos - from)
        {
          beg = from;
          begbyte = from_byte;
        }
      pos->bytepos = single ? pos->charpos : count_bytes (beg, begbyte, pos->charpos);
      beg = pos->charpos;
      begbyte = pos->bytepos;
    }

  /* Make sure cached charpos/bytepos is invalid.  */
  clear_charpos_cache (current_buffer);
}


void
buffer_overflow (void)
{
  error ("Maximum buffer size exceeded");
}

/* Keep proportional slack for repeated growth, but allow a final
   insertion close to the maximum even when the slack would not fit.  */
static ptrdiff_t
gap_growth (ptrdiff_t requested)
{
  ptrdiff_t room = BUF_BYTES_MAX - (Z_BYTE - BEG_BYTE) - GAP_SIZE;
  if (requested > room)
    buffer_overflow ();
  ptrdiff_t growth = min (room, max (requested, (Z - BEG) / 64));
  return growth + min (GAP_BYTES_DFL, room - growth);
}

/* Make the gap NBYTES_ADDED bytes longer.  */

static void
make_gap_larger (ptrdiff_t nbytes_added)
{
  Lisp_Object tem;
  ptrdiff_t real_gap_loc;
  ptrdiff_t real_gap_loc_byte;
  ptrdiff_t old_gap_size;
  nbytes_added = gap_growth (nbytes_added);
  enlarge_buffer_text (current_buffer, nbytes_added);

  /* Prevent quitting in gap_left.  We cannot allow a quit there,
     because that would leave the buffer text in an inconsistent
     state, with 2 gap holes instead of just one.  */
  tem = Vinhibit_quit;
  Vinhibit_quit = Qt;

  real_gap_loc = GPT;
  real_gap_loc_byte = GPT_BYTE;
  old_gap_size = GAP_SIZE;

  /* Call the newly allocated space a gap at the end of the whole space.  */
  GPT = Z + GAP_SIZE;
  GPT_BYTE = Z_BYTE + GAP_SIZE;
  GAP_SIZE = nbytes_added;

  /* Move the new gap down to be consecutive with the end of the old one.  */
  gap_left (real_gap_loc + old_gap_size, real_gap_loc_byte + old_gap_size);

  /* Now combine the two into one large gap.  */
  GAP_SIZE += old_gap_size;
  GPT = real_gap_loc;
  GPT_BYTE = real_gap_loc_byte;

  /* Put an anchor.  */
  *(Z_ADDR) = 0;

  Vinhibit_quit = tem;
}

#if defined USE_MMAP_FOR_BUFFERS || defined REL_ALLOC || defined DOUG_LEA_MALLOC

/* Make the gap NBYTES_REMOVED bytes shorter.  */

static void
make_gap_smaller (ptrdiff_t nbytes_removed)
{
  Lisp_Object tem;
  ptrdiff_t real_gap_loc;
  ptrdiff_t real_gap_loc_byte;
  ptrdiff_t real_Z;
  ptrdiff_t real_Z_byte;
  ptrdiff_t new_gap_size;

  /* Make sure the gap is at least GAP_BYTES_MIN bytes.  */
  if (GAP_SIZE - nbytes_removed < GAP_BYTES_MIN)
    nbytes_removed = GAP_SIZE - GAP_BYTES_MIN;

  /* Prevent quitting in gap_right.  We cannot allow a quit there,
     because that would leave the buffer text in an inconsistent
     state, with 2 gap holes instead of just one.  */
  tem = Vinhibit_quit;
  Vinhibit_quit = Qt;

  real_gap_loc = GPT;
  real_gap_loc_byte = GPT_BYTE;
  new_gap_size = GAP_SIZE - nbytes_removed;
  real_Z = Z;
  real_Z_byte = Z_BYTE;

  /* Pretend that the last unwanted part of the gap is the entire gap,
     and that the first desired part of the gap is part of the buffer
     text.  */
  memset (GPT_ADDR, 0, new_gap_size);
  GPT += new_gap_size;
  GPT_BYTE += new_gap_size;
  Z += new_gap_size;
  Z_BYTE += new_gap_size;
  GAP_SIZE = nbytes_removed;

  /* Move the unwanted pretend gap to the end of the buffer.  */
  gap_right (Z, Z_BYTE);

  enlarge_buffer_text (current_buffer, -nbytes_removed);

  /* Now restore the desired gap.  */
  GAP_SIZE = new_gap_size;
  GPT = real_gap_loc;
  GPT_BYTE = real_gap_loc_byte;
  Z = real_Z;
  Z_BYTE = real_Z_byte;

  /* Put an anchor.  */
  *(Z_ADDR) = 0;

  Vinhibit_quit = tem;
}

#endif /* USE_MMAP_FOR_BUFFERS || REL_ALLOC || DOUG_LEA_MALLOC */

void
make_gap (ptrdiff_t nbytes_added)
{
  if (nbytes_added >= 0)
    /* With set-buffer-multibyte on a large buffer, we can end up growing the
     * buffer *many* times.  Avoid an O(N^2) behavior by increasing by an
     * amount at least proportional to the size of the buffer.
     * On my test (a 223.9MB zip file on a Thinkpad T61):
     * With /5    =>  24s
     * With /32   =>  25s
     * With /64   =>  26s
     * With /128  =>  28s
     * With /1024 =>  51s
     * With /4096 => 131s
     * With /∞    => gave up after 858s
     * Of course, ideally we should never call set-buffer-multibyte on
     * a non-empty buffer (e.g. use buffer-swap-text instead).
     * We chose /64 because it already brings almost the best performance while
     * limiting the potential wasted memory to 1.5%.  */
    make_gap_larger (nbytes_added);
#if defined USE_MMAP_FOR_BUFFERS || defined REL_ALLOC || defined DOUG_LEA_MALLOC
  else
    make_gap_smaller (-nbytes_added);
#endif
}

/* Reserve the net insertion while the old text and its complete root
   still agree.  A gap anywhere in the deleted interval can absorb it.
   Neither temporary decoder storage nor raw allocator calls use this.  */
static void
prepare_edit_space (ptrdiff_t from, ptrdiff_t from_byte,
                    ptrdiff_t to, ptrdiff_t to_byte, ptrdiff_t bytes)
{
  ptrdiff_t extra = bytes - (to_byte - from_byte) - GAP_SIZE;
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  /* A full root makes the split purely logical.  Check for quit
     while the old version is still intact.  */
  if (current_buffer_rope ()
      || (Z == BEG && (!current_buffer->text->beg
                       || bytes >= BUFFER_VIEW_DEFER_THRESHOLD)))
    {
      if (extra <= 0 && from <= GPT && GPT <= to)
        {
          discard_buffer_view (current_buffer);
          return;
        }
      maybe_quit ();
      /* Reserve a small first binary write without allocating an
         intermediate layout for just the anchor.  */
      ptrdiff_t growth = extra <= 0 ? 0
        : Z == BEG && !GAP_SIZE && extra <= GAP_BYTES_MIN ? GAP_BYTES_MIN
        : gap_growth (extra);
#ifdef __APPLE__
      /* Keep both sides page-aligned when restoring a large Rope.  */
      if (growth && Z_BYTE - BEG_BYTE >= BUFFER_VIEW_DEFER_THRESHOLD)
        {
          ptrdiff_t page = getpagesize ();
          ptrdiff_t pad = (page - (GAP_SIZE + growth) % page) % page;
          if (pad <= BUF_BYTES_MAX - (Z_BYTE - BEG_BYTE) - GAP_SIZE - growth)
            growth += pad;
        }
#endif
      resize_buffer_view (current_buffer, growth, from, from_byte);
      return;
    }
#endif
  (void) BEG_ADDR;
  if (GPT < from)
    move_gap_both (from, from_byte);
  else if (GPT > to)
    move_gap_both (to, to_byte);
  if (extra > 0)
    make_gap (extra);
}

/* Reserve an insertion at point before writing any staged bytes.  */
void
prepare_insert_space (ptrdiff_t bytes)
{
  prepare_edit_space (PT, PT_BYTE, PT, PT_BYTE, bytes);
}

/* Add NBYTES to B's gap.  It's enough to temporarily
   fake current_buffer and avoid real switch to B.  */

void
make_gap_1 (struct buffer *b, ptrdiff_t nbytes)
{
  struct buffer *oldb = current_buffer;

  current_buffer = b;
  make_gap (nbytes);
  current_buffer = oldb;
}

/* Copy NBYTES bytes of text from FROM_ADDR to TO_ADDR.
   FROM_MULTIBYTE says whether the incoming text is multibyte.
   TO_MULTIBYTE says whether to store the text as multibyte.
   If FROM_MULTIBYTE != TO_MULTIBYTE, we convert.

   Return the number of bytes stored at TO_ADDR.  */

ptrdiff_t
copy_text (const unsigned char *from_addr, unsigned char *to_addr,
	   ptrdiff_t nbytes, bool from_multibyte, bool to_multibyte)
{
  if (from_multibyte == to_multibyte)
    {
      memcpy (to_addr, from_addr, nbytes);
      return nbytes;
    }
  else if (from_multibyte)
    {
      ptrdiff_t nchars = 0;
      ptrdiff_t bytes_left = nbytes;

      while (bytes_left > 0)
	{
	  int thislen, c = string_char_and_length (from_addr, &thislen);
	  if (! ASCII_CHAR_P (c))
	    c &= 0xFF;
	  *to_addr++ = c;
	  from_addr += thislen;
	  bytes_left -= thislen;
	  nchars++;
	}
      return nchars;
    }
  else
    {
      unsigned char *initial_to_addr = to_addr;

      /* Convert single-byte to multibyte.  */
      while (nbytes > 0)
	{
	  int c = *from_addr++;

	  if (!ASCII_CHAR_P (c))
	    {
	      c = BYTE8_TO_CHAR (c);
	      to_addr += CHAR_STRING (c, to_addr);
	      nbytes--;
	    }
	  else
	    /* Special case for speed.  */
	    *to_addr++ = c, nbytes--;
	}
      return to_addr - initial_to_addr;
    }
}

/* Insert a string of specified length before point.
   This function judges multibyteness based on
   enable_multibyte_characters in the current buffer;
   it never converts between single-byte and multibyte.

   DO NOT use this for the contents of a Lisp string or a Lisp buffer!
   prepare_to_modify_buffer could relocate the text.  */

void
insert (const char *string, ptrdiff_t nbytes)
{
  if (nbytes > 0)
    {
      ptrdiff_t len = chars_in_text ((unsigned char *) string, nbytes), opoint;
      insert_1_both (string, len, nbytes, 0, 1, 0);
      opoint = PT - len;
      signal_after_change (opoint, 0, len);
      update_compositions (opoint, PT, CHECK_BORDER);
    }
}

/* Likewise, but inherit text properties from neighboring characters.  */

void
insert_and_inherit (const char *string, ptrdiff_t nbytes)
{
  if (nbytes > 0)
    {
      ptrdiff_t len = chars_in_text ((unsigned char *) string, nbytes), opoint;
      insert_1_both (string, len, nbytes, 1, 1, 0);
      opoint = PT - len;
      signal_after_change (opoint, 0, len);
      update_compositions (opoint, PT, CHECK_BORDER);
    }
}

/* Insert the character C before point.  Do not inherit text properties.  */

void
insert_char (int c)
{
  unsigned char str[MAX_MULTIBYTE_LENGTH];
  int len;

  if (! NILP (BVAR (current_buffer, enable_multibyte_characters)))
    len = CHAR_STRING (c, str);
  else
    {
      len = 1;
      str[0] = c;
    }

  insert ((char *) str, len);
}

/* Insert the null-terminated string S before point.  */

void
insert_string (const char *s)
{
  insert (s, strlen (s));
}

/* Like `insert' except that all markers pointing at the place where
   the insertion happens are adjusted to point after it.
   Don't use this function to insert part of a Lisp string,
   since gc could happen and relocate it.  */

void
insert_before_markers (const char *string, ptrdiff_t nbytes)
{
  if (nbytes > 0)
    {
      ptrdiff_t len = chars_in_text ((unsigned char *) string, nbytes), opoint;
      insert_1_both (string, len, nbytes, 0, 1, 1);
      opoint = PT - len;
      signal_after_change (opoint, 0, len);
      update_compositions (opoint, PT, CHECK_BORDER);
    }
}

/* Likewise, but inherit text properties from neighboring characters.  */

void
insert_before_markers_and_inherit (const char *string,
				   ptrdiff_t nbytes)
{
  if (nbytes > 0)
    {
      ptrdiff_t len = chars_in_text ((unsigned char *) string, nbytes), opoint;
      insert_1_both (string, len, nbytes, 1, 1, 1);
      opoint = PT - len;
      signal_after_change (opoint, 0, len);
      update_compositions (opoint, PT, CHECK_BORDER);
    }
}

#ifdef BYTE_COMBINING_DEBUG

/* See if the bytes before POS/POS_BYTE combine with bytes
   at the start of STRING to form a single character.
   If so, return the number of bytes at the start of STRING
   which combine in this way.  Otherwise, return 0.  */

int
count_combining_before (const unsigned char *string, ptrdiff_t length,
			ptrdiff_t pos, ptrdiff_t pos_byte)
{
  int len, combining_bytes;
  const unsigned char *p;

  if (NILP (current_buffer->enable_multibyte_characters))
    return 0;

  /* At first, we can exclude the following cases:
	(1) STRING[0] can't be a following byte of multibyte sequence.
	(2) POS is the start of the current buffer.
	(3) A character before POS is not a multibyte character.  */
  if (length == 0 || CHAR_HEAD_P (*string)) /* case (1) */
    return 0;
  if (pos_byte == BEG_BYTE)	/* case (2) */
    return 0;
  len = 1;
  p = BYTE_POS_ADDR (pos_byte - 1);
  while (! CHAR_HEAD_P (*p)) p--, len++;
  if (! LEADING_CODE_P (*p)) /* case (3) */
    return 0;

  combining_bytes = BYTES_BY_CHAR_HEAD (*p) - len;
  if (combining_bytes <= 0)
    /* The character preceding POS is, complete and no room for
       combining bytes (combining_bytes == 0), or an independent 8-bit
       character (combining_bytes < 0).  */
    return 0;

  /* We have a combination situation.  Count the bytes at STRING that
     may combine.  */
  p = string + 1;
  while (!CHAR_HEAD_P (*p) && p < string + length)
    p++;

  return min (combining_bytes, p - string);
}

/* See if the bytes after POS/POS_BYTE combine with bytes
   at the end of STRING to form a single character.
   If so, return the number of bytes after POS/POS_BYTE
   which combine in this way.  Otherwise, return 0.  */

int
count_combining_after (const unsigned char *string,
		       ptrdiff_t length, ptrdiff_t pos, ptrdiff_t pos_byte)
{
  ptrdiff_t opos_byte = pos_byte;
  ptrdiff_t i;
  ptrdiff_t bytes;
  unsigned char *bufp;

  if (NILP (current_buffer->enable_multibyte_characters))
    return 0;

  /* At first, we can exclude the following cases:
	(1) The last byte of STRING is an ASCII.
	(2) POS is the last of the current buffer.
	(3) A character at POS can't be a following byte of multibyte
	    character.  */
  if (length > 0 && ASCII_CHAR_P (string[length - 1])) /* case (1) */
    return 0;
  if (pos_byte == Z_BYTE)	/* case (2) */
    return 0;
  bufp = BYTE_POS_ADDR (pos_byte);
  if (CHAR_HEAD_P (*bufp))	/* case (3) */
    return 0;

  i = length - 1;
  while (i >= 0 && ! CHAR_HEAD_P (string[i]))
    {
      i--;
    }
  if (i < 0)
    {
      /* All characters in STRING are not character head.  We must
	 check also preceding bytes at POS.  We are sure that the gap
	 is at POS.  */
      unsigned char *p = BEG_ADDR;
      i = pos_byte - 2;
      while (i >= 0 && ! CHAR_HEAD_P (p[i]))
	i--;
      if (i < 0 || !LEADING_CODE_P (p[i]))
	return 0;

      bytes = BYTES_BY_CHAR_HEAD (p[i]);
      return (bytes <= pos_byte - 1 - i + length
	      ? 0
	      : bytes - (pos_byte - 1 - i + length));
    }
  if (!LEADING_CODE_P (string[i]))
    return 0;

  bytes = BYTES_BY_CHAR_HEAD (string[i]) - (length - i);
  bufp++, pos_byte++;
  while (!CHAR_HEAD_P (*bufp)) bufp++, pos_byte++;

  return min (bytes, pos_byte - opos_byte);
}

#endif


/* Some internal edits omit prepare_to_modify_buffer.  Invalidate the
   shared UTF-16 prefix where the text tick changes, including those edits.  */
static void
note_text_change (ptrdiff_t first, ptrdiff_t byte, ptrdiff_t removed,
                  ptrdiff_t inserted, bool exact)
{
#ifdef EMACS_CORE
  record_snapshot_change (current_buffer->text->snapshot_history, byte,
                          removed, inserted, exact);
#endif
  CHARS_MODIFF = MODIFF;
  if (first < current_buffer->text->utf16_end)
    current_buffer->text->utf16_start = 0;
}

/* Undo recording can run fontification Lisp after modify_text has
   advanced the tick but before the bytes are changed.  Invalidate views
   captured there before exposing the new contents to another hook.  */
void
note_in_place_change (ptrdiff_t start)
{
  modiff_incr (&MODIFF, 1);
  note_prepared_change (start);
}

/* Choose the storage path only after the successor has been validated.  */
static bool
prepare_splice (Lisp_Object candidate, ptrdiff_t from, ptrdiff_t from_byte,
                ptrdiff_t to, ptrdiff_t to_byte, ptrdiff_t bytes)
{
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  if (!NILP (candidate))
    {
      maybe_quit ();
      return true;
    }
#endif
  prepare_edit_space (from, from_byte, to, to_byte, bytes);
  (void) BEG_ADDR;
  return false;
}

/* A logical gap has no address to anchor.  Materialization installs
   both sentinels before returning any pointer.  */
static inline void
anchor_edit_gap (void)
{
  if (GAP_SIZE && current_buffer->text->beg)
    current_buffer->text->beg[GPT_BYTE - BEG_BYTE] = 0;
}

/* Compatibility writers alone need a hole to stage replacement bytes.
   No callbacks are allowed between opening the range and publication.  */
static void
remove_raw_range (ptrdiff_t from, ptrdiff_t from_byte,
                  ptrdiff_t chars, ptrdiff_t bytes)
{
  GAP_SIZE += bytes;
  Z -= chars;
  Z_BYTE -= bytes;
  GPT = from;
  GPT_BYTE = from_byte;
  anchor_edit_gap ();
}

/* Publish after updating the view and modification tick.  A raw
   insertion has already staged the payload at the start of the gap.  */
static void
commit_splice (Lisp_Object candidate, bool direct,
               ptrdiff_t from, ptrdiff_t from_byte,
               ptrdiff_t chars, ptrdiff_t bytes)
{
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  if (direct)
    {
      /* An old root cannot reconstruct raw input.  Keep that layout
         through undo recording, then publish the complete successor.  */
      discard_buffer_view (current_buffer);
      publish_buffer_splice (candidate, from + chars, from_byte + bytes);
      return;
    }
#endif
  eassert (GPT == from && GPT_BYTE == from_byte && GAP_SIZE >= bytes);
  if (bytes)
    {
      GAP_SIZE -= bytes;
      GPT += chars;
      Z += chars;
      GPT_BYTE += bytes;
      Z_BYTE += bytes;
      anchor_edit_gap ();
    }
#ifdef EMACS_CORE
  if (!NILP (candidate))
    publish_buffer_edit (candidate);
#endif
}

#ifdef EMACS_CORE
/* Preserve the last full root as a baseline when an exact edit has
   to leave Unicode storage.  Ordinary Rope edits need no journal.  */
static void
remember_raw_baseline (void)
{
  if (current_buffer->text->snapshot_history)
    return;
  struct Lisp_Snapshot *old = buffer_text_snapshot (current_buffer);
  if (!old)
    return;
  struct snapshot_history *h = xzalloc (sizeof *h);
  h->version = h->exact_through = old->version;
  h->begin = BEG;
  h->origin = BEG_BYTE;
  h->base_bytes = old->bytes;
  current_buffer->text->snapshot_history = h;
}
#endif

#ifdef HAVE_DEFERRED_BUFFER_VIEW
/* Keep the private representation behind the storage boundary.  Leave
   non-Unicode Emacs characters other than byte escapes to raw writers.
   NEXT may be reused after a failed strict UTF-8 validation.  */
static Lisp_Object
storage_edit (struct Lisp_Snapshot *next, ptrdiff_t from, ptrdiff_t to,
              const unsigned char *data, ptrdiff_t bytes, ptrdiff_t chars,
              bool unibyte)
{
  if (!next || !initialized)
    return Qnil;
  struct emacs_rope_edit_range edit = {from - BEG, to - BEG, data, bytes, chars};
  size_t allocated;
  next->rope = emacs_rope_storage_edit (buffer_storage_rope (current_buffer),
                                        &edit, unibyte, &allocated);
  if (!next->rope)
    {
      if (allocated == SIZE_MAX)
        memory_full (bytes);
      return Qnil;
    }
  consing_until_gc -= (ptrdiff_t) allocated;
  Lisp_Object result;
  XSETPSEUDOVECTOR (result, next, PVEC_SNAPSHOT);
  if (emacs_rope_has_byte8 (next->rope))
    remember_raw_baseline ();
  return result;
}
#endif

/* Publish the prepared text before exposing its new intervals to hooks.
   Staged conversions already occupy the writable view.  */
static void
commit_insertion (Lisp_Object candidate, bool staged, ptrdiff_t nchars,
                  ptrdiff_t nbytes, bool before_markers)
{
#ifdef EMACS_CORE
  specpdl_ref roots = SPECPDL_INDEX ();
  if (!NILP (candidate))
    record_gc_roots (&candidate, 1);
  else
    remember_raw_baseline ();
#endif
  bool direct = !staged && prepare_splice (candidate, PT, PT_BYTE,
                                           PT, PT_BYTE, nbytes);
#ifdef EMACS_CORE
  if (!direct && !staged)
    {
      size_t start = PT_BYTE - BEG_BYTE;
      eassert (!NILP (candidate));
      if (!emacs_rope_materialize (XSNAPSHOT (candidate)->rope,
                                   start, start + nbytes, GPT_ADDR))
        emacs_abort ();
    }
#endif

#ifdef BYTE_COMBINING_DEBUG
  if (count_combining_before (GPT_ADDR, nbytes, PT, PT_BYTE)
      || count_combining_after (GPT_ADDR, nbytes, PT, PT_BYTE))
    emacs_abort ();
#endif

  BUF_COMPUTE_UNCHANGED (current_buffer, PT, PT);
  record_insert (PT, nchars);
  modiff_incr (&MODIFF, nchars);
  note_text_change (PT, PT_BYTE, 0, nbytes, true);

  struct emacs_location start = current_buffer->view.point;
  edit_view (PT, PT_BYTE, PT, PT_BYTE, nchars, nbytes, EMACS_POSITION_POINT);
  commit_splice (candidate, direct, start.charpos, start.bytepos, nchars, nbytes);
#ifdef EMACS_CORE
  if (!NILP (candidate))
    unbind_to (roots, Qnil);
#endif

  adjust_markers_for_insert (start.charpos, start.bytepos, PT, PT_BYTE,
                             before_markers);
  offset_intervals (current_buffer, start.charpos, nchars);
}

/* DATA is stable input, or NULL for bytes staged at the gap by a
   conversion or buffer copy.  The text is still unchanged on entry.  */
static void
finish_insertion (struct Lisp_Snapshot *next, const unsigned char *data,
                  ptrdiff_t nchars, ptrdiff_t nbytes, bool before_markers)
{
#ifdef EMACS_CORE
  Lisp_Object candidate = next
    ? build_buffer_edit (next, PT, PT, data ? data : GPT_ADDR, nbytes, nchars)
    : Qnil;
#else
  Lisp_Object candidate = Qnil;
#endif
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  if (NILP (candidate) && data)
    candidate = storage_edit (next, PT, PT, data, nbytes, nchars, false);
#endif
  if (NILP (candidate) && data)
    {
      prepare_insert_space (nbytes);
      memcpy (GPT_ADDR, data, nbytes);
    }
  commit_insertion (candidate, !data || NILP (candidate),
                    nchars, nbytes, before_markers);
}

/* Insert a sequence of NCHARS chars which occupy NBYTES bytes
   starting at STRING.  INHERIT non-zero means inherit the text
   properties from neighboring characters; zero means inserted text
   will have no text properties.  PREPARE non-zero means call
   prepare_to_modify_buffer, which checks that the region is not
   read-only, and calls before-change-function and any modification
   properties the text may have.  BEFORE_MARKERS non-zero means adjust
   all markers that point at the insertion place to point after it.  */

void
insert_1_both (const char *string,
	       ptrdiff_t nchars, ptrdiff_t nbytes,
	       bool inherit, bool prepare, bool before_markers)
{
  if (nchars == 0)
    return;

  if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
    nchars = nbytes;

#ifdef HAVE_TREE_SITTER
  struct ts_linecol start_linecol
    = treesit_linecol_maybe (PT, PT_BYTE,
			     BUF_TS_LINECOL_POINT (current_buffer));
#endif

  if (prepare)
    prepare_to_modify_buffer (PT, PT, NULL);

  if (nbytes > BUF_BYTES_MAX - (Z_BYTE - BEG_BYTE))
    buffer_overflow ();

  struct emacs_location start = current_buffer->view.point;
  finish_insertion (begin_storage_edit (), (const unsigned char *) string,
                    nchars, nbytes, before_markers);

  if (!inherit && buffer_intervals (current_buffer))
    set_text_properties (make_fixnum (start.charpos), make_fixnum (PT),
			 Qnil, Qnil, Qnil);

#ifdef HAVE_TREE_SITTER
  treesit_record_change (start.bytepos, start.bytepos, PT_BYTE,
                         start_linecol, start_linecol, PT);
#endif

  check_markers ();
}

/* Insert the part of the text of STRING, a Lisp object assumed to be
   of type string, consisting of the LENGTH characters (LENGTH_BYTE bytes)
   starting at position POS / POS_BYTE.  If the text of STRING has properties,
   copy them into the buffer.

   It does not work to use `insert' for this, because a GC could happen
   before we copy the stuff into the buffer, and relocate the string
   without insert noticing.  */

void
insert_from_string (Lisp_Object string, ptrdiff_t pos, ptrdiff_t pos_byte,
		    ptrdiff_t length, ptrdiff_t length_byte, bool inherit)
{
  if (SCHARS (string) == 0)
    return;

  insert_from_text (string, pos, pos_byte, length, length_byte,
		    inherit, false);
}

/* Like `insert_from_string' except that all markers pointing
   at the place where the insertion happens are adjusted to point after it.  */

void
insert_from_string_before_markers (Lisp_Object string,
				   ptrdiff_t pos, ptrdiff_t pos_byte,
				   ptrdiff_t length, ptrdiff_t length_byte,
				   bool inherit)
{
  if (SCHARS (string) == 0)
    return;

  insert_from_text (string, pos, pos_byte, length, length_byte,
		    inherit, true);
}

#ifdef EMACS_CORE
DEFUN ("internal--undo-insert", Finternal__undo_insert,
       Sinternal__undo_insert, 1, 1, 0,
       doc: /* Insert a detached undo fragment TEXT at point.  */)
  (Lisp_Object text)
{
  if ((!PSEUDOVECTORP (text, PVEC_SNAPSHOT)
       && !PSEUDOVECTORP (text, PVEC_UNDO_FRAGMENT))
      || !NILP (XTEXT_STORAGE (text)->source)
      || NILP (BVAR (current_buffer, enable_multibyte_characters)))
    error ("Expected a detached fragment and a multibyte target");
  insert_snapshot_text (text);
  return Qnil;
}

/* Detached file and undo fragments use ordinary insertion semantics,
   including modification hooks and relocation of point.  */
void
insert_snapshot_text (Lisp_Object text)
{
  struct Lisp_Snapshot *s = XTEXT_STORAGE (text);
  eassert (NILP (s->source));
  if (s->characters)
    insert_from_text (text, 0, 0, s->characters, s->bytes, false, false);
}
#endif

/* Subroutine of the insertion functions above.  */

static void
insert_from_text (Lisp_Object text, ptrdiff_t pos, ptrdiff_t pos_byte,
		  ptrdiff_t nchars, ptrdiff_t nbytes,
		  bool inherit, bool before_markers)
{
  ptrdiff_t opoint = PT;
  ptrdiff_t outgoing_nbytes = nbytes;
  INTERVAL intervals;

#ifdef HAVE_TREE_SITTER
  struct ts_linecol start_linecol
    = treesit_linecol_maybe (PT, PT_BYTE,
			     BUF_TS_LINECOL_POINT (current_buffer));
#endif

  /* Resolve the destination encoding after modification hooks.  */
  prepare_to_modify_buffer (PT, PT, NULL);
  if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
    {
      if (!STRINGP (text))
        error ("Buffer encoding changed during snapshot insertion");
      outgoing_nbytes = nchars;
    }
  else if (STRINGP (text) && !STRING_MULTIBYTE (text))
    outgoing_nbytes = count_size_as_multibyte (SDATA (text) + pos_byte, nbytes);

  if (outgoing_nbytes > BUF_BYTES_MAX - (Z_BYTE - BEG_BYTE))
    buffer_overflow ();
  struct emacs_location start = current_buffer->view.point;

  struct Lisp_Snapshot *next = begin_storage_edit ();
#ifdef EMACS_CORE
  if (!STRINGP (text))
    {
      const struct emacs_rope *source = XTEXT_STORAGE (text)->rope;
      Lisp_Object candidate = buffer_range_edit (next, PT, PT, source, BEG, nchars);
      if (NILP (candidate))
        {
          prepare_insert_space (nbytes);
          if (!emacs_rope_materialize (source, 0, nbytes, GPT_ADDR))
            emacs_abort ();
        }
      commit_insertion (candidate, NILP (candidate), nchars, nbytes, false);
      intervals = restore_undo_intervals (XTEXT_STORAGE (text)->undo_runs, pos, nchars);
    }
  else
#endif
    {
#ifdef HAVE_DEFERRED_BUFFER_VIEW
      Lisp_Object mixed = Qnil;
      if (outgoing_nbytes > nbytes)
        mixed = storage_edit (next, PT, PT, SDATA (text) + pos_byte, nbytes, nchars, true);
      if (!NILP (mixed))
        commit_insertion (mixed, false, nchars, outgoing_nbytes, before_markers);
      else
#endif
      if (outgoing_nbytes != nbytes)
        {
          prepare_insert_space (outgoing_nbytes);
          copy_text (SDATA (text) + pos_byte, GPT_ADDR, nbytes,
                     STRING_MULTIBYTE (text),
                     !NILP (BVAR (current_buffer, enable_multibyte_characters)));
          finish_insertion (next, NULL, nchars, outgoing_nbytes, before_markers);
        }
      else
        finish_insertion (next, SDATA (text) + pos_byte, nchars, nbytes, before_markers);
      intervals = string_intervals (text);
      if (nbytes < SBYTES (text))
        intervals = copy_intervals (intervals, pos, nchars);
    }

  /* Insert those intervals.  */
  graft_intervals_into_buffer (intervals, start.charpos, nchars,
			       current_buffer, inherit);

#ifdef HAVE_TREE_SITTER
  treesit_record_change (start.bytepos, start.bytepos, PT_BYTE,
                         start_linecol, start_linecol, PT);
#endif

  check_markers ();
  signal_after_change (opoint, 0, PT - opoint);
  update_compositions (opoint, PT, CHECK_BORDER);
}

/* Decoded text leaves point before the insertion.  A complete Rope
   uses the view coordinates.  Only staged input uses a gap coordinate.  */
enum decoded_storage { DECODED_ROPE, DECODED_HEAD, DECODED_TAIL };

static void
finish_decoded_run (struct emacs_location at, ptrdiff_t chars, ptrdiff_t bytes,
                    enum decoded_storage storage, Lisp_Object candidate)
{
  eassert (NILP (BVAR (current_buffer, enable_multibyte_characters))
           ? chars == bytes : chars <= bytes);
#ifdef HAVE_TREE_SITTER
  struct ts_linecol line = treesit_linecol_maybe (
    at.charpos, at.bytepos, BUF_TS_LINECOL_POINT (current_buffer));
#endif
  edit_view (at.charpos, at.bytepos, at.charpos, at.bytepos,
             chars, bytes, EMACS_POSITION_BEFORE);
  if (storage == DECODED_TAIL)
    {
      GAP_SIZE -= bytes;
      Z += chars;
      Z_BYTE += bytes;
      anchor_edit_gap ();
#ifdef EMACS_CORE
      if (!NILP (candidate))
        publish_buffer_edit (candidate);
#endif
    }
  else
    commit_splice (candidate, storage == DECODED_ROPE,
                   at.charpos, at.bytepos, chars, bytes);

#ifdef HAVE_TREE_SITTER
  treesit_record_change (at.bytepos, at.bytepos, at.bytepos + bytes,
                         line, line, at.charpos + chars);
#endif
}

/* Expose raw decoder input without undo, cache or marker updates.  */
void
insert_from_gap_1 (ptrdiff_t nchars, ptrdiff_t nbytes, bool text_at_gap_tail)
{
  finish_decoded_run ((struct emacs_location) {GPT, GPT_BYTE}, nchars, nbytes,
                      text_at_gap_tail ? DECODED_TAIL : DECODED_HEAD, Qnil);
}

static void
commit_decoded_run (ptrdiff_t nchars, ptrdiff_t nbytes, enum decoded_storage storage,
                    bool before_markers, Lisp_Object candidate, bool exact)
{
  struct emacs_location at = storage == DECODED_ROPE
    ? current_buffer->view.point : (struct emacs_location) {GPT, GPT_BYTE};
  ptrdiff_t ins_charpos = at.charpos, ins_bytepos = at.bytepos;

#ifdef EMACS_CORE
  specpdl_ref roots = SPECPDL_INDEX ();
  if (!NILP (candidate))
    record_gc_roots (&candidate, 1);
#endif
  invalidate_buffer_caches (current_buffer, ins_charpos, ins_charpos);
  BUF_COMPUTE_UNCHANGED (current_buffer, ins_charpos, ins_charpos);
  record_insert (ins_charpos, nchars);
  modiff_incr (&MODIFF, nchars);
  note_text_change (ins_charpos, ins_bytepos, 0, nbytes, exact);

  finish_decoded_run (at, nchars, nbytes, storage, candidate);
#ifdef EMACS_CORE
  if (!NILP (candidate))
    unbind_to (roots, Qnil);
#endif

  adjust_markers_for_insert (ins_charpos, ins_bytepos,
			     ins_charpos + nchars, ins_bytepos + nbytes,
			     before_markers);

  if (buffer_intervals (current_buffer))
    {
      offset_intervals (current_buffer, ins_charpos, nchars);
      graft_intervals_into_buffer (NULL, ins_charpos, nchars,
				   current_buffer, 0);
    }

  check_markers ();
}

/* Publish an independent decoded block without moving point.  */
void
insert_decoded_bytes (const unsigned char *data, ptrdiff_t chars,
                      ptrdiff_t bytes, bool before_markers)
{
  if (bytes > BUF_BYTES_MAX - Z_BYTE)
    buffer_overflow ();
  specpdl_ref roots = SPECPDL_INDEX ();
  Lisp_Object candidate = Qnil;
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  if (!NILP (BVAR (current_buffer, enable_multibyte_characters)))
    candidate = storage_edit (begin_storage_edit (), PT, PT,
                              data, bytes, chars, false);
  if (!NILP (candidate))
    record_gc_roots (&candidate, 1);
#endif
  bool direct = prepare_splice (candidate, PT, PT_BYTE, PT, PT_BYTE, bytes);
  if (!direct)
    memcpy (GPT_ADDR, data, bytes);
  commit_decoded_run (chars, bytes, direct ? DECODED_ROPE : DECODED_HEAD,
                      before_markers, candidate, true);
  unbind_to (roots, Qnil);
}

#ifdef EMACS_CORE
/* Only a unibyte destination needs a contiguous reservation.  The
   rooted input has already been measured before the change hooks.  */
void
insert_encoded_unibyte (Lisp_Object owner, size_t start, size_t end,
                        struct emacs_unicode_output format, unsigned replacement,
                        ptrdiff_t bytes, bool before_markers)
{
  eassert (NILP (BVAR (current_buffer, enable_multibyte_characters)));
  if (bytes > BUF_BYTES_MAX - Z_BYTE)
    buffer_overflow ();
  prepare_edit_space (PT, PT_BYTE, PT, PT_BYTE, bytes);
  if (!emacs_rope_storage_encode_exact (XSNAPSHOT (owner)->rope, start, end,
                                        format, replacement, GPT_ADDR, bytes))
    {
      anchor_edit_gap ();
      error ("Inconsistent encoded region size");
    }
  commit_decoded_run (bytes, bytes, DECODED_HEAD, before_markers, Qnil, true);
}

/* Raw byte escapes and unibyte output cannot be represented by a
   Unicode snapshot.  The private encoder buffer has the same encoding
   as the destination.  Its logical range survives layout changes.  */
void
insert_encoded_bytes (struct buffer *work, bool before_markers)
{
  ptrdiff_t bytes = BUF_Z_BYTE (work) - BEG_BYTE;
  ptrdiff_t chars = BUF_Z (work) - BEG;
  if (bytes > BUF_BYTES_MAX - Z_BYTE)
    buffer_overflow ();
  Lisp_Object candidate = Qnil;
  specpdl_ref roots = SPECPDL_INDEX ();
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  if (bytes && !NILP (BVAR (work, enable_multibyte_characters)))
    candidate = live_buffer_edit (begin_storage_edit (), PT, PT, work, BEG, chars,
                                  BEG_BYTE, BUF_Z_BYTE (work), bytes);
#endif
  if (!NILP (candidate))
    record_gc_roots (&candidate, 1);
  else if (bytes > chars)
    remember_raw_baseline ();
  bool direct = prepare_splice (candidate, PT, PT_BYTE, PT, PT_BYTE, bytes);
  if (!direct)
    buffer_copy_bytes (work, BEG_BYTE, BUF_Z_BYTE (work), GPT_ADDR);
  commit_decoded_run (chars, bytes, direct ? DECODED_ROPE : DECODED_HEAD,
                      before_markers, candidate, true);
  unbind_to (roots, Qnil);
}

/* Commit the text and any decoded charset or composition intervals.
   The caller has prepared the destination and owns the hooks.  */
void
insert_decoded_output (struct buffer *work, Lisp_Object output, bool before_markers)
{
  ptrdiff_t chars = BUF_Z (work) - BEG;
  if (!chars)
    return;
  if (NILP (output))
    insert_encoded_bytes (work, before_markers);
  else
    insert_decoded_snapshot (output, before_markers);
  if (buffer_intervals (work))
    graft_intervals_into_buffer (copy_intervals (buffer_intervals (work), BEG, chars),
                                 PT, chars, current_buffer, false);
}

/* Insert an already validated version at point without
   advancing point.  The caller owns preparation and change hooks.
   An empty destination can acquire its first root here, including
   after deletion of a region containing raw byte escapes.  */
Lisp_Object
insert_decoded_snapshot (Lisp_Object fragment, bool before_markers)
{
  specpdl_ref refs = SPECPDL_INDEX ();
  record_gc_roots (&fragment, 1);
  struct Lisp_Snapshot *part = XSNAPSHOT (fragment);
  eassert (!NILP (BVAR (current_buffer, enable_multibyte_characters)));
  ptrdiff_t bytes = part->bytes, chars = part->characters;
  if (bytes > BUF_BYTES_MAX - Z_BYTE)
    buffer_overflow ();
  const struct emacs_rope *input = snapshot_exact_rope (fragment);
  Lisp_Object candidate = Qnil;
  /* A detached encoded fragment may itself contain byte escapes.
     Keep those out of the strict insertion API even for empty targets.  */
  if (!emacs_rope_has_byte8 (input) && (Z == BEG || current_buffer_rope ()))
    {
      struct Lisp_Snapshot *next
        = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT);
      size_t allocated;
      next->rope = emacs_rope_insert (current_buffer_rope (), PT - BEG,
                                      &input, 1, &allocated);
      if (!next->rope)
        memory_full (bytes);
      consing_until_gc -= (ptrdiff_t) allocated;
      XSETPSEUDOVECTOR (candidate, next, PVEC_SNAPSHOT);
      record_gc_roots (&candidate, 1);
    }
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  else if (bytes)
    {
      candidate = buffer_range_edit (begin_storage_edit (), PT, PT, input, BEG, chars);
      if (!NILP (candidate))
        record_gc_roots (&candidate, 1);
    }
#endif
  if (bytes)
    {
      if (NILP (candidate) && emacs_rope_has_byte8 (input))
        remember_raw_baseline ();
      bool direct = prepare_splice (candidate, PT, PT_BYTE, PT, PT_BYTE, bytes);
      if (!direct && !emacs_rope_materialize (input, 0, bytes, GPT_ADDR))
        emacs_abort ();
      commit_decoded_run (chars, bytes, direct ? DECODED_ROPE : DECODED_HEAD,
                          before_markers, candidate, emacs_rope_has_byte8 (input));
    }
  else if (!NILP (candidate))
    publish_buffer_edit (candidate);
  /* A private mixed version belongs only to the buffer.  */
  if (!NILP (candidate) && emacs_rope_has_byte8 (XSNAPSHOT (candidate)->rope))
    candidate = Qnil;
  return unbind_to (refs, candidate);
}

/* The initial run is still private to the editor.  Freeze it before
   exposing it to the legacy readers and writers.  */
static Lisp_Object
freeze_gap_input (ptrdiff_t bytes, size_t characters)
{
  /* A coding probe can edit the temporary unibyte input, invalidating
     the empty root.  This complete run needs no previous version.  */
  eassert (Z == BEG);
  if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
    return Qnil;
  struct Lisp_Snapshot *next
    = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT);
  size_t allocated;
  const unsigned char *data = GAP_END_ADDR - bytes;
#ifdef HAVE_MAPPED_BUFFER_VIEW
  struct buffer_text *text = current_buffer->text;
  if (bytes >= BUFFER_VIEW_DEFER_THRESHOLD && text->mapped_bytes)
    {
      eassert (Z == BEG && GPT == BEG);
      next->rope = take_buffer_mapping (0, data - text->beg, bytes,
                                        characters, &allocated, false);
    }
  else
#endif
    {
      next->rope = emacs_rope_from_utf8 (data, bytes, &allocated);
      if (next->rope && characters != SIZE_MAX
          && emacs_rope_end (next->rope).character != characters)
        return Qnil;
    }
  if (!next->rope)
    {
      if (allocated == SIZE_MAX)
        memory_full (bytes);
      return Qnil;
    }
  consing_until_gc -= (ptrdiff_t) allocated;
  Lisp_Object candidate;
  XSETPSEUDOVECTOR (candidate, next, PVEC_SNAPSHOT);
  return candidate;
}

/* Leave the input untouched if it needs the general decoder.  */
ptrdiff_t
try_insert_utf8_from_gap (ptrdiff_t bytes, bool before_markers)
{
  if (Z != BEG)
    return -1;
  Lisp_Object candidate = freeze_gap_input (bytes, SIZE_MAX);
  if (NILP (candidate))
    return -1;
  ptrdiff_t chars = emacs_rope_end (XSNAPSHOT (candidate)->rope).character;
  commit_decoded_run (chars, bytes, DECODED_TAIL, before_markers, candidate, false);
  return chars;
}
#endif

/* Insert a sequence of NCHARS chars which occupy NBYTES bytes
   starting at GAP_END_ADDR - NBYTES (if text_at_gap_tail) and at
   GPT_ADDR (if not text_at_gap_tail).

  If BEFORE_MARKERS is true, insert before markers.  At the moment only
  read_and_insert_process_output in process.c sets this to true.  */

void
insert_from_gap (ptrdiff_t nchars, ptrdiff_t nbytes, bool text_at_gap_tail,
		 bool before_markers)
{
  if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
    nchars = nbytes;

  /* No need to call prepare_to_modify_buffer, since this is called
     from places that replace some region with a different text, so
     prepare_to_modify_buffer was already called by the deletion part
     of this dance.  */
#ifdef EMACS_CORE
  /* decode_coding_gap leaves a complete decoded run at the tail.
     Head writes can be intermediate decoder chunks.  Do not index
     those chunks individually.  */
  Lisp_Object candidate = Qnil;
  if (text_at_gap_tail && Z == BEG)
    candidate = freeze_gap_input (nbytes, nchars);
  else if (text_at_gap_tail)
    {
      struct Lisp_Snapshot *next = begin_buffer_edit ();
      if (next)
        candidate = build_buffer_edit (next, GPT, GPT, GAP_END_ADDR - nbytes,
                                       nbytes, nchars);
    }
#else
  Lisp_Object candidate = Qnil;
#endif
  commit_decoded_run (nchars, nbytes, text_at_gap_tail ? DECODED_TAIL : DECODED_HEAD,
                      before_markers, candidate, false);
}

/* Insert text from BUF, NCHARS characters starting at CHARPOS, into the
   current buffer.  If the text in BUF has properties, they are absorbed
   into the current buffer.

   It does not work to use `insert' for this, because a malloc could happen
   and relocate BUF's text before the copy happens.  */

void
insert_from_buffer (struct buffer *buf,
		    ptrdiff_t charpos, ptrdiff_t nchars, bool inherit)
{
  ptrdiff_t opoint = PT;

#ifdef HAVE_TREE_SITTER
  ptrdiff_t obyte = PT_BYTE;
  struct ts_linecol start_linecol
    = treesit_linecol_maybe (opoint, obyte,
			     BUF_TS_LINECOL_POINT (current_buffer));
#endif

  insert_from_buffer_1 (buf, charpos, nchars, inherit);
  signal_after_change (opoint, 0, PT - opoint);
  update_compositions (opoint, PT, CHECK_BORDER);

#ifdef HAVE_TREE_SITTER
  eassert (PT_BYTE >= BEG_BYTE);
  eassert (obyte >= BEG_BYTE);
  eassert (PT_BYTE >= obyte);

  treesit_record_change (obyte, obyte, PT_BYTE,
			 start_linecol, start_linecol, PT);
#endif
}

/* A conversion or an unindexed destination still needs only the requested
   source runs.  With no destination, size the conversion to multibyte.  */
static ptrdiff_t
buffer_range_bytes (struct buffer *buf, ptrdiff_t start, ptrdiff_t limit,
                    unsigned char *dest, bool target_multi)
{
  bool multi = !NILP (BVAR (buf, enable_multibyte_characters));
  struct text_reader reader = storage_reader_for (buf);
  ptrdiff_t written = 0;
  while (start < limit)
    {
      const unsigned char *data = text_reader_at (&reader, start);
      ptrdiff_t end = min (limit, reader.end);
      written += dest ? copy_text (data, dest + written, end - start,
                                   multi, target_multi)
        : count_size_as_multibyte (data, end - start);
      start = end;
    }
  return written;
}

#ifdef EMACS_CORE
/* Mixed roots must only be published by a direct splice.  */
static Lisp_Object
finish_buffer_copy (struct Lisp_Snapshot *next, size_t allocated)
{
  if (emacs_rope_has_byte8 (next->rope))
    {
#ifdef HAVE_DEFERRED_BUFFER_VIEW
      if (initialized)
        remember_raw_baseline ();
      else
#endif
        {
          emacs_rope_release (next->rope);
          next->rope = NULL;
          return Qnil;
        }
    }
  consing_until_gc -= (ptrdiff_t) allocated;
  Lisp_Object candidate;
  XSETPSEUDOVECTOR (candidate, next, PVEC_SNAPSHOT);
  return candidate;
}

/* Both inputs are immutable, even when copying within one buffer.
   Build the destination directly without an intermediate slice.  */
static Lisp_Object
buffer_range_edit (struct Lisp_Snapshot *next, ptrdiff_t from, ptrdiff_t to,
                   const struct emacs_rope *source, ptrdiff_t start,
                   ptrdiff_t chars)
{
  if (!next || !source)
    return Qnil;
  size_t allocated;
  next->rope = emacs_rope_storage_replace_range (
    buffer_storage_rope (current_buffer), from - BEG, to - BEG,
    source, start - BEG, start - BEG + chars, &allocated);
  if (!next->rope)
    {
      if (allocated == SIZE_MAX)
        memory_full (chars);
      error ("Invalid buffer replacement range");
    }
  return finish_buffer_copy (next, allocated);
}

/* A source without a current root can still contain a Unicode range.
   Borrow only that selection, after allocating NEXT and running all
   hooks.  Non-ASCII unibyte input requires byte escapes instead.  */
static Lisp_Object
live_buffer_edit (struct Lisp_Snapshot *next, ptrdiff_t from, ptrdiff_t to,
                  struct buffer *buf, ptrdiff_t start, ptrdiff_t chars,
                  ptrdiff_t first, ptrdiff_t last, ptrdiff_t outgoing)
{
  if (!next)
    return Qnil;
  struct text_reader reader = storage_reader_for (buf);
  if (reader.root)
    return buffer_range_edit (next, from, to, reader.root, start, chars);

  /* Borrow both runs only after hooks and allocation.  No pointer into
     the source survives this call, including when the buffers alias.  */
  struct emacs_utf8_chunk left = {0}, right = {0};
  if (first < last)
    {
      left.data = text_reader_at (&reader, first);
      left.size = min (reader.end, last) - first;
      if (last > reader.end)
        {
          ptrdiff_t split = reader.end;
          right.data = text_reader_at (&reader, split);
          right.size = last - split;
          eassert (last <= reader.end);
        }
    }
  size_t allocated;
  next->rope = emacs_rope_storage_copy (
    buffer_storage_rope (current_buffer), from - BEG, to - BEG, left, right,
    NILP (BVAR (buf, enable_multibyte_characters)), chars, outgoing, &allocated);
  if (!next->rope)
    {
      if (allocated == SIZE_MAX)
        memory_full (outgoing);
      return Qnil;
    }
  return finish_buffer_copy (next, allocated);
}
#endif

/* NOTE: If we ever make insert_from_buffer_1 public, make sure to
   move the call to treesit_record_change into it.  */

static void
insert_from_buffer_1 (struct buffer *buf,
		      ptrdiff_t from, ptrdiff_t nchars, bool inherit)
{
  if (nchars == 0)
    return;

  /* A hook can edit the source, including through an indirect view.
     Resolve the byte bounds and borrow its version only afterwards.  */
  prepare_to_modify_buffer (PT, PT, NULL);
  if (!BUFFER_LIVE_P (buf) || from < BEG || nchars > BUF_Z (buf) - from)
    error ("Source range no longer available");
  ptrdiff_t from_byte = buf_charpos_to_bytepos (buf, from);
  ptrdiff_t to_byte = buf_charpos_to_bytepos (buf, from + nchars);
  ptrdiff_t incoming_nbytes = to_byte - from_byte;
  ptrdiff_t outgoing_nbytes = incoming_nbytes;
  INTERVAL intervals;

  bool multi = !NILP (BVAR (buf, enable_multibyte_characters));
  bool target_multi = !NILP (BVAR (current_buffer, enable_multibyte_characters));
  if (!target_multi)
    outgoing_nbytes = nchars;
  else if (!multi)
    outgoing_nbytes = buffer_range_bytes (buf, from_byte, to_byte, NULL, true);

  if (outgoing_nbytes > BUF_BYTES_MAX - (Z_BYTE - BEG_BYTE))
    buffer_overflow ();
  struct emacs_location start = current_buffer->view.point;

  /* Insertion moves or splits the source intervals when either view
     shares this text.  Capture them at the same revision as the bytes.  */
  bool alias = buf->text == current_buffer->text;
  intervals = alias ? copy_intervals (buffer_intervals (buf), from, nchars) : NULL;
  struct Lisp_Snapshot *next = begin_storage_edit ();
#ifdef EMACS_CORE
  Lisp_Object candidate = live_buffer_edit (next, PT, PT, buf, from, nchars,
                                            from_byte, to_byte, outgoing_nbytes);
  if (!NILP (candidate))
    commit_insertion (candidate, false, nchars, outgoing_nbytes, false);
  else
#endif
    {
      prepare_insert_space (outgoing_nbytes);
      ptrdiff_t written = buffer_range_bytes (buf, from_byte, to_byte,
                                              GPT_ADDR, target_multi);
      eassert (written == outgoing_nbytes);
      finish_insertion (next, NULL, nchars, outgoing_nbytes, false);
    }

  if (!alias)
    {
      intervals = buffer_intervals (buf);
      if (nchars < BUF_Z (buf) - BUF_BEG (buf))
        intervals = copy_intervals (intervals, from, nchars);
    }

  /* Insert those intervals.  */
  graft_intervals_into_buffer (intervals, start.charpos, nchars,
                               current_buffer, inherit);
}

#ifdef EMACS_CORE
/* Source coordinates resolved after modification hooks.  A zero
   initializer describes deletion.  Used only during the splice.  */
struct recovery_input
{
  Lisp_Object text;
  struct buffer *buffer;
  ptrdiff_t start, chars, byte, bytes;
};

static Lisp_Object recover_replaced_range (ptrdiff_t, ptrdiff_t, ptrdiff_t,
                                           ptrdiff_t, struct recovery_input);
#endif

/* Replace the text from character positions FROM to TO with the
   replacement text NEW.  NEW could either be a string, a buffer, or
   a vector [BUFFER BEG END], where BUFFER is the buffer with the replacement
   text and BEG and END are buffer positions in BUFFER that give the
   replacement text beginning and end.  Snapshot transactions can also
   insert a detached UTF-8 fragment at FROM == TO after running their
   own preparation hooks.
   If PREPARE, call prepare_to_modify_buffer.
   If INHERIT, the newly inserted text should inherit text properties
   from the surrounding non-deleted text.
   If ADJUST_MATCH_DATA, then adjust the match data before calling
   signal_after_change.  */

/* Note that this does not yet handle markers quite right.
   Also it needs to record a single undo-entry that does a replacement
   rather than a separate delete and insert.
   That way, undo will also handle markers properly.  */

static void
replace_range_1 (ptrdiff_t from, ptrdiff_t to, Lisp_Object new,
                 bool run_mod_hooks, bool inherit, bool adjust_match_data,
                 const struct snapshot_span *span, bool conversion,
                 const struct decoded_block *blocks)
{
  ptrdiff_t inschars;
  ptrdiff_t insbeg;
  struct buffer *insbuf;
#ifdef EMACS_CORE
  bool fragment = PSEUDOVECTORP (new, PVEC_SNAPSHOT);
  bool replacement_fragment = fragment && !span
    && (conversion || (run_mod_hooks && adjust_match_data));
  if (fragment)
    {
      /* The caller roots NEW across hooks.  A hook can change the
         destination mode or disable undo before we get here.  */
      if (!NILP (XSNAPSHOT (new)->source)
          || NILP (BVAR (current_buffer, enable_multibyte_characters))
          || (!replacement_fragment
              && ((!span && from != to) || run_mod_hooks
                  || EQ (BVAR (current_buffer, undo_list), Qt))))
        error ("Invalid snapshot insertion target");
      insbuf = NULL;
      insbeg = 0;
      inschars = span ? (ptrdiff_t) span->edit->characters : XSNAPSHOT (new)->characters;
    }
  else
#endif
  if (blocks)
    {
      if (!NILP (BVAR (current_buffer, enable_multibyte_characters)))
        error ("Binary output requires a unibyte target");
      insbuf = NULL;
      insbeg = 0;
      inschars = 0;
      for (const struct decoded_block *b = blocks; b; b = b->next)
        inschars += b->used;
    }
  else if (STRINGP (new))
    {
      insbuf = NULL;
      insbeg = 0;
      inschars = SCHARS (new);
    }
  else if (BUFFERP (new))
    {
      insbuf = XBUFFER (new);
      insbeg = BUF_BEGV (insbuf);
      inschars = BUF_ZV (insbuf) - insbeg;
    }
  else
    {
      CHECK_VECTOR (new);
      /* Let `Faref' signal an error if it's too small.  */
      Lisp_Object insend = Faref (new, make_fixnum (2));
      CHECK_BUFFER (AREF (new, 0));
      CHECK_FIXNUM (AREF (new, 1));
      CHECK_FIXNUM (insend);
      insbuf = XBUFFER (AREF (new, 0));
      insbeg = XFIXNUM (AREF (new, 1));
      inschars = XFIXNUM (insend) - insbeg;
    }
  ptrdiff_t from_byte, to_byte;
  ptrdiff_t nbytes_del, nchars_del;
  Lisp_Object deletion;

  check_markers ();

  deletion = Qnil;

  if (run_mod_hooks)
    {
      ptrdiff_t range_length = to - from;
      prepare_to_modify_buffer (from, to, &from);
      to = from + range_length;
    }

  /* Make args be valid.  */
  if (from < BEGV)
    from = BEGV;
  if (to > ZV)
    to = ZV;

#ifdef EMACS_CORE
  if (span)
    {
      from_byte = span->origin + span->edit->first_byte;
      to_byte = span->origin + span->edit->last_byte;
    }
  else
#endif
    {
      from_byte = CHAR_TO_BYTE (from);
      to_byte = CHAR_TO_BYTE (to);
    }

  nchars_del = to - from;
  nbytes_del = to_byte - from_byte;

  if (nbytes_del <= 0 && inschars == 0)
    return;

#ifdef HAVE_TREE_SITTER
  struct ts_linecol start_linecol
    = treesit_linecol_maybe (from, from_byte,
			     BUF_TS_LINECOL_POINT (current_buffer));
  struct ts_linecol old_end_linecol
    = treesit_linecol_maybe (to, to_byte,
			     BUF_TS_LINECOL_POINT (current_buffer));
#endif


  ptrdiff_t insbeg_bytes = 0, insend_bytes = 0;
  modiff_count source_tick = 0;
  ptrdiff_t insbytes;
  bool new_is_multibyte;
#ifdef EMACS_CORE
  if (fragment)
    {
      new_is_multibyte = true;
      insbytes = span ? (ptrdiff_t) span->edit->bytes : XSNAPSHOT (new)->bytes;
      if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
        error ("Buffer encoding changed during replacement");
    }
  else
#endif
  if (blocks)
    {
      new_is_multibyte = false;
      insbytes = inschars;
    }
  else if (!insbuf)
    {
      new_is_multibyte = STRING_MULTIBYTE (new);
      insbytes = SBYTES (new);
    }
  else
    {
      if (!BUFFER_LIVE_P (insbuf) || insbeg < BEG || inschars < 0
          || inschars > BUF_Z (insbuf) - insbeg)
        error ("Source range no longer available");
      source_tick = BUF_CHARS_MODIFF (insbuf);
      new_is_multibyte = !NILP (BVAR (insbuf, enable_multibyte_characters));
      insbeg_bytes = buf_charpos_to_bytepos (insbuf, insbeg);
      insend_bytes = buf_charpos_to_bytepos (insbuf, insbeg + inschars);
      insbytes = insend_bytes - insbeg_bytes;
    }
  ptrdiff_t outgoing_insbytes = insbytes;
  bool target_multi = !NILP (BVAR (current_buffer, enable_multibyte_characters));
  if (!target_multi)
    outgoing_insbytes = inschars;
  else if (!new_is_multibyte)
    outgoing_insbytes = insbuf
      ? buffer_range_bytes (insbuf, insbeg_bytes, insend_bytes, NULL, true)
      : count_size_as_multibyte (SDATA (new), insbytes);

  if (outgoing_insbytes > BUF_BYTES_MAX - (Z_BYTE - nbytes_del))
    buffer_overflow ();

  if (! EQ (BVAR (current_buffer, undo_list), Qt))
    {
      /* A before-change hook can re-enable fontification.  Do not
         apply precomputed coordinates after a recursive text edit.  */
      modiff_count tick = CHARS_MODIFF;
      struct buffer *target = current_buffer;
      ptrdiff_t begin = BEGV, limit = ZV;
      deletion = make_undo_text (from, from_byte, to, to_byte, span);
      if (target != current_buffer || tick != CHARS_MODIFF
          || begin != BEGV || limit != ZV
          || (blocks && !NILP (BVAR (target, enable_multibyte_characters)))
          || (!STRINGP (new) && EQ (BVAR (current_buffer, undo_list), Qt)))
        error ("Buffer changed while recording snapshot undo");
    }

  if (insbuf && (!BUFFER_LIVE_P (insbuf)
                 || source_tick != BUF_CHARS_MODIFF (insbuf)))
    error ("Source changed while recording undo");
  Lisp_Object candidate = Qnil;
#ifdef EMACS_CORE
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  /* Keep a private destination when unrelated escapes remain.  */
  if (!span && fragment
      && !current_buffer_rope ()
      && buffer_storage_rope (current_buffer))
    candidate = buffer_range_edit (begin_storage_edit (), from, to,
                                   XSNAPSHOT (new)->rope, BEG, inschars);
  /* Descending edits expose intermediate text to Lisp.  Share each
     replacement from the frozen result, then install that result itself
     on the last edit.  The original proposal may have changed in a hook.  */
  else if (span && buffer_storage_rope (current_buffer))
    {
      if (span->final_step && !NILP (span->result))
        candidate = span->result;
      else if (!NILP (span->backing))
        {
          /* The prefix is untouched.  Both complete roots include
             the same inaccessible prefix before the proposal.  */
          struct Lisp_Snapshot *next = begin_storage_edit ();
          size_t allocated, shift = span->origin - BEG_BYTE;
          next->rope = emacs_rope_storage_batch_step (
            XSNAPSHOT (span->backing)->rope, shift + span->edit->first_byte,
            XSNAPSHOT (span->result)->rope, shift + span->edit->offset, &allocated);
          if (!next->rope)
            {
              if (allocated == SIZE_MAX)
                memory_full (insbytes);
              error ("Invalid intermediate snapshot boundary");
            }
          consing_until_gc -= (ptrdiff_t) allocated;
          XSETPSEUDOVECTOR (candidate, next, PVEC_SNAPSHOT);
        }
      else
        {
          /* Offsets in the proposal exclude inaccessible text.  Splice
             its Unicode range into the complete private version even
             if an escape on either side prevents public capture.  */
          struct Lisp_Snapshot *next = begin_storage_edit ();
          const struct emacs_rope *result = XSNAPSHOT (new)->rope;
          size_t start;
          if (!emacs_rope_character_at_byte (result, span->edit->offset, &start))
            emacs_abort ();
          candidate = buffer_range_edit (next, from, to, result,
                                         BEG + start, inschars);
        }
    }
  else
#endif
  if (insbuf && buffer_storage_rope (current_buffer))
    candidate = live_buffer_edit (begin_storage_edit (), from, to, insbuf, insbeg,
                                  inschars, insbeg_bytes, insend_bytes, outgoing_insbytes);
  else if (!span && target_multi && from < to && insbytes == outgoing_insbytes
      && !current_buffer_rope ())
    {
      struct recovery_input input = {new, insbuf, insbeg, inschars,
                                     insbeg_bytes, insbytes};
      candidate = recover_replaced_range (from, from_byte, to, to_byte, input);
    }
  else if (replacement_fragment)
    candidate = buffer_range_edit (begin_buffer_edit (), from, to,
                                   XSNAPSHOT (new)->rope, BEG, inschars);
  else if (STRINGP (new) && outgoing_insbytes == insbytes)
    {
      struct Lisp_Snapshot *next = begin_buffer_edit ();
      if (next)
        candidate = build_buffer_edit (next, from, to, SDATA (new), insbytes, inschars);
    }
#ifdef HAVE_DEFERRED_BUFFER_VIEW
  if (NILP (candidate) && STRINGP (new) && target_multi)
    {
      struct Lisp_Snapshot *next = begin_storage_edit ();
      candidate = storage_edit (next, from, to, SDATA (new), insbytes, inschars,
                                outgoing_insbytes > insbytes);
    }
#endif
  specpdl_ref roots = SPECPDL_INDEX ();
  if (!NILP (candidate))
    record_gc_roots (&candidate, 1);
  else
    remember_raw_baseline ();
#endif

  /* Aliased fallback input must survive deletion and reallocation.  */
  bool alias = insbuf && insbuf->text == current_buffer->text;
  INTERVAL saved = alias
    ? copy_intervals (buffer_intervals (insbuf), insbeg, inschars) : NULL;
  if (alias && NILP (candidate))
    {
      new = make_uninit_string (outgoing_insbytes);
      buffer_range_bytes (insbuf, insbeg_bytes, insend_bytes, SDATA (new),
                          target_multi);
      insbytes = outgoing_insbytes;
      new_is_multibyte = target_multi;
    }

  bool direct = prepare_splice (candidate, from, from_byte, to, to_byte,
                                outgoing_insbytes);

  /* Conversion keeps delete-then-insert marker bias and undo order
     even though readers see a single replacement.  Ordinary replacement
     undoes the deletion first to keep the boundaries separate.  */
  if (conversion && !NILP (deletion))
    {
      record_delete (from, deletion, true);
      if (inschars)
        record_insert (from, inschars);
    }
  else if (!NILP (deletion))
    {
      record_insert (from + nchars_del, inschars);
      record_delete (from, deletion, false);
    }

  BUF_COMPUTE_UNCHANGED (current_buffer, from, to);
  if (conversion)
    adjust_markers_for_delete (from, from_byte, to, to_byte);
  if (!direct)
    {
      remove_raw_range (from, from_byte, nchars_del, nbytes_del);
      eassert (GAP_SIZE >= outgoing_insbytes);

      /* A validated fragment is already in the destination encoding.
         Write all leaves before exposing any of them to the editor.  */
#ifdef EMACS_CORE
      if (fragment || !NILP (candidate))
        {
          Lisp_Object input = fragment ? new : candidate;
          size_t offset = fragment ? (span ? span->edit->offset : 0)
                                   : from_byte - BEG_BYTE;
          if (!emacs_rope_materialize (XSNAPSHOT (input)->rope, offset,
                                      offset + insbytes, GPT_ADDR))
            emacs_abort ();
        }
      else
#endif
      if (blocks)
        {
          unsigned char *out = GPT_ADDR;
          for (const struct decoded_block *b = blocks; b; b = b->next)
            {
              memcpy (out, b->bytes, b->used);
              out += b->used;
            }
          eassert (out == GPT_ADDR + outgoing_insbytes);
        }
      else if (insbuf && !alias)
        {
          ptrdiff_t written = buffer_range_bytes (insbuf, insbeg_bytes, insend_bytes,
                                                  GPT_ADDR, target_multi);
          eassert (written == outgoing_insbytes);
        }
      else
        copy_text (SDATA (new), GPT_ADDR, insbytes, new_is_multibyte, target_multi);

#ifdef BYTE_COMBINING_DEBUG
      /* We have copied text into the gap, but we have not marked
         it as part of the buffer.  So we can use the old FROM and FROM_BYTE
         here, for both the previous text and the following text.
         Meanwhile, GPT_ADDR does point to
         the text that has been stored by copy_text.  */
      if (count_combining_before (GPT_ADDR, outgoing_insbytes, from, from_byte)
          || count_combining_after (GPT_ADDR, outgoing_insbytes, from, from_byte))
        emacs_abort ();
#endif
    }

  edit_view (from, from_byte, to, to_byte, inschars, outgoing_insbytes,
             EMACS_POSITION_POINT);
  modiff_incr (&MODIFF, nchars_del + inschars);
  note_text_change (from, from_byte, nbytes_del, outgoing_insbytes, true);
  commit_splice (candidate, direct, from, from_byte, inschars, outgoing_insbytes);

  /* Adjust markers for the deletion and the insertion.  */
  if (conversion)
    {
      if (inschars)
        adjust_markers_for_insert (from, from_byte, from + inschars,
                                   from_byte + outgoing_insbytes, false);
    }
  else
    adjust_markers_for_replace (from, from_byte, nchars_del, nbytes_del,
			      inschars, outgoing_insbytes);

  offset_intervals (current_buffer, from, inschars - nchars_del);

  /* Get the intervals for the part of the string we are inserting--
     not including the combined-before bytes.  */
  INTERVAL intervals = (alias ? saved : insbuf
                        ? copy_intervals (buffer_intervals (insbuf), insbeg, inschars)
                        : STRINGP (new) ? string_intervals (new) : NULL);

  /* Insert those intervals.  */
  graft_intervals_into_buffer (intervals, from, inschars,
			       current_buffer, inherit);

#ifdef HAVE_TREE_SITTER
  eassert (to_byte >= from_byte);
  eassert (outgoing_insbytes >= 0);
  eassert (from_byte >= 0);

  treesit_record_change (from_byte, to_byte, from_byte + outgoing_insbytes,
			 start_linecol, old_end_linecol, from + inschars);
#endif

  check_markers ();

#ifdef EMACS_CORE
  if (!NILP (candidate))
    unbind_to (roots, Qnil);
#endif

  if (adjust_match_data)
    update_search_regs (from, to, from + inschars);

  if (run_mod_hooks)
    {
      signal_after_change (from, nchars_del, inschars);
      update_compositions (from, from + inschars, CHECK_BORDER);
    }
}

void
replace_range (ptrdiff_t from, ptrdiff_t to, Lisp_Object new,
               bool run_mod_hooks, bool inherit, bool adjust_match_data)
{
  replace_range_1 (from, to, new, run_mod_hooks, inherit, adjust_match_data,
                   NULL, false, NULL);
}

/* The decoder has validated the whole stream and owns both change hooks.
   Record undo before exposing any output, including on fontifier errors.  */
void
replace_decoded_blocks (ptrdiff_t from, ptrdiff_t to,
                        const struct decoded_block *blocks)
{
  eassert (blocks);
  replace_range_1 (from, to, Qnil, false, false, false, NULL, true, blocks);
}

#ifdef EMACS_CORE
void
replace_converted_range (ptrdiff_t from, ptrdiff_t to, Lisp_Object input)
{
  replace_range_1 (from, to, input, false, false, false, NULL, true, NULL);
}

void
replace_snapshot_span (ptrdiff_t from, ptrdiff_t to, Lisp_Object candidate,
                       const struct snapshot_span *span)
{
  replace_range_1 (from, to, candidate, false, false, false, span, false, NULL);
}
#endif

/* Install a width-changing scalar map.  CANDIDATE supplies the
   complete successor or INS supplies one legacy scalar replacement.
   Keep marker character positions and recompute their byte offsets.
   Record translation undo after space preparation.  The caller owns
   case conversion undo, change hooks and the Tree-sitter notification.  */
void
replace_mapped_range (ptrdiff_t from, ptrdiff_t from_byte,
                      ptrdiff_t to, ptrdiff_t to_byte,
                      const char *ins, ptrdiff_t inschars, ptrdiff_t insbytes,
                      Lisp_Object candidate, ptrdiff_t new_point,
                      enum mapped_undo undo)
{
  ptrdiff_t nbytes_del, nchars_del;

  check_markers ();

  nchars_del = to - from;
  nbytes_del = to_byte - from_byte;

  if (nbytes_del <= 0 && insbytes == 0)
    return;

  bool direct = prepare_splice (candidate, from, from_byte, to, to_byte, insbytes);

#ifdef EMACS_CORE
  if (undo == MAPPED_UNDO_CHECKED)
    record_checked_translation (from, to, candidate);
  else if (undo == MAPPED_UNDO_FRAGMENT && NILP (candidate))
    {
      if (!EQ (BVAR (current_buffer, undo_list), Qt))
        {
          Lisp_Object old = make_buffer_string_both (from, from_byte, to, to_byte,
                                                     false, NULL);
          if (buffer_intervals (current_buffer))
            copy_intervals_to_string (old, current_buffer, from, nchars_del);
          record_insert (to, inschars);
          record_delete (from, old, false);
        }
    }
  else if (undo == MAPPED_UNDO_FRAGMENT)
    record_translation_fragment (from, to);
  else if (undo == MAPPED_UNDO_RUNS)
    record_translation_changes (candidate, from_byte, to_byte);
#endif

  BUF_COMPUTE_UNCHANGED (current_buffer, from, to);
  if (!direct)
    {
      remove_raw_range (from, from_byte, nchars_del, nbytes_del);
#ifdef EMACS_CORE
      if (!NILP (candidate))
        {
          size_t offset = from_byte - BEG_BYTE;
          if (!emacs_rope_materialize (XSNAPSHOT (candidate)->rope, offset,
                                      offset + insbytes, GPT_ADDR))
            emacs_abort ();
        }
      else
#endif
        memcpy (GPT_ADDR, ins, insbytes);

#ifdef BYTE_COMBINING_DEBUG
      /* We have copied text into the gap, but we have not marked
         it as part of the buffer.  So we can use the old FROM and FROM_BYTE
         here, for both the previous text and the following text.
         Meanwhile, GPT_ADDR does point to
         the text that has been stored by copy_text.  */
      if (count_combining_before (GPT_ADDR, insbytes, from, from_byte)
          || count_combining_after (GPT_ADDR, insbytes, from, from_byte))
        emacs_abort ();
#endif
    }

  edit_view (from, from_byte, to, to_byte, inschars, insbytes,
             EMACS_POSITION_BEFORE);
  modiff_incr (&MODIFF, nchars_del + inschars);
  note_text_change (from, from_byte, nbytes_del, insbytes, false);
  commit_splice (candidate, direct, from, from_byte, inschars, insbytes);
#ifdef EMACS_CORE
  if (!NILP (candidate))
    {
      size_t offset;
      if (!emacs_rope_byte_offset (XSNAPSHOT (candidate)->rope,
                                   new_point - BEG, &offset))
        emacs_abort ();
      TEMP_SET_PT_BOTH (new_point, BEG_BYTE + offset);
    }
#endif
  adjust_markers_bytepos (from, from_byte, from + inschars,
                          from_byte + insbytes, true);
  if (NILP (candidate))
    offset_intervals (current_buffer, from, inschars - nchars_del);
  check_markers ();
}

#ifdef EMACS_CORE
/* Verify the selected slice before undoing across short unchanged gaps.
   An intervening edit may have discarded the destination index.  */
static bool
matches_undo_slice (Lisp_Object expected, ptrdiff_t start, ptrdiff_t from, ptrdiff_t to)
{
  if (!PSEUDOVECTORP (expected, PVEC_UNDO_FRAGMENT)
      || start > XTEXT_STORAGE (expected)->characters - (to - from))
    return false;
  const struct emacs_rope *want = XTEXT_STORAGE (expected)->rope;
  struct text_reader reader = storage_reader_for (current_buffer);
  if (reader.root)
    return emacs_rope_common_edge (want, start, reader.root, from - BEG,
                                   to - from, false) == to - from;
  ptrdiff_t byte = CHAR_TO_BYTE (from), limit = CHAR_TO_BYTE (to);
  size_t offset, end;
  if (!emacs_rope_byte_offset (want, start, &offset)
      || !emacs_rope_byte_offset (want, start + to - from, &end)
      || end - offset != limit - byte)
    return false;
  while (byte < limit)
    {
      size_t n;
      const unsigned char *p = emacs_rope_span (want, offset, &n);
      const unsigned char *q = text_reader_at (&reader, byte);
      n = min (n, min (limit, reader.end) - byte);
      if (!n || memcmp (p, q, n))
        return false;
      byte += n;
      offset += n;
    }
  return true;
}

DEFUN ("internal--undo-translation", Finternal__undo_translation,
       Sinternal__undo_translation, 4, 5, 0,
       doc: /* Restore [BEG, END) from OFFSET characters into undo FRAGMENT.
The translation preserves character positions even when byte widths change.
Optional EXPECTED must match the current range at the same OFFSET.  */)
  (Lisp_Object beg, Lisp_Object end, Lisp_Object fragment, Lisp_Object offset,
   Lisp_Object expected)
{
  CHECK_FIXNUM (beg);
  CHECK_FIXNUM (end);
  CHECK_FIXNAT (offset);
  ptrdiff_t from = XFIXNUM (beg), to = XFIXNUM (end), start = XFIXNAT (offset);
  if (!PSEUDOVECTORP (fragment, PVEC_UNDO_FRAGMENT)
      || NILP (BVAR (current_buffer, enable_multibyte_characters))
      || from < BEGV || to > ZV || from >= to
      || start > XTEXT_STORAGE (fragment)->characters - (to - from))
    error ("Invalid translation undo range");
  if (!NILP (expected) && !matches_undo_slice (expected, start, from, to))
    error ("Text changed inside substitution undo range");
  struct buffer *target = current_buffer;
  modiff_count tick = CHARS_MODIFF;
  prepare_to_modify_buffer (from, to, NULL);
  if (target != current_buffer || tick != CHARS_MODIFF || from < BEGV || to > ZV
      || NILP (BVAR (target, enable_multibyte_characters)))
    error ("Buffer changed during translation undo");

  const struct emacs_rope *source = XTEXT_STORAGE (fragment)->rope;
  ptrdiff_t n = to - from, first = CHAR_TO_BYTE (from), last = CHAR_TO_BYTE (to);
  size_t a, b;
  if (!emacs_rope_byte_offset (source, start, &a)
      || !emacs_rope_byte_offset (source, start + n, &b))
    error ("Invalid translation fragment");
  if (b - a > BUF_BYTES_MAX - (Z_BYTE - (last - first)))
    buffer_overflow ();
  Lisp_Object candidate = buffer_range_edit (begin_storage_edit (), from, to,
                                              source, BEG + start, n);
  specpdl_ref refs = SPECPDL_INDEX ();
  record_gc_roots (&candidate, 1);
  USE_SAFE_ALLOCA;
  unsigned char *bytes = NULL;
  if (NILP (candidate))
    {
      /* A later edit may have left the buffer without an index.  Copy
         only the requested fragment, retaining the same marker rules.  */
      bytes = SAFE_ALLOCA (b - a);
      if (!emacs_rope_materialize (source, a, b, bytes))
        emacs_abort ();
    }
#ifdef HAVE_TREE_SITTER
  struct ts_linecol begin = treesit_linecol_maybe (
    from, first, BUF_TS_LINECOL_POINT (target));
  struct ts_linecol stop = treesit_linecol_maybe (to, last, begin);
#endif
  ptrdiff_t point = PT;
  replace_mapped_range (from, first, to, last, (const char *) bytes, n, b - a,
                        candidate, point, (!NILP (expected) && !NILP (candidate)
                                           ? MAPPED_UNDO_CHECKED : MAPPED_UNDO_FRAGMENT));
  if (NILP (candidate))
    TEMP_SET_PT_BOTH (point, CHAR_TO_BYTE (point));
#ifdef HAVE_TREE_SITTER
  treesit_record_change (first, last, first + (b - a), begin, stop, to);
#endif
  SAFE_FREE ();
  unbind_to (refs, Qnil);
  signal_after_change (from, n, n);
  if (target == current_buffer && from >= BEGV && to <= ZV)
    update_compositions (from, to, CHECK_ALL);
  return Qnil;
}
#endif

/* Delete characters in current buffer
   from FROM up to (but not including) TO.
   If TO comes before FROM, we delete nothing.  */

void
del_range (ptrdiff_t from, ptrdiff_t to)
{
  del_range_1 (from, to, 1, 0);
}

struct safe_del_range_context
{
  /* From and to positions.  */
  ptrdiff_t from, to;
};

static Lisp_Object
safe_del_range_1 (void *ptr)
{
  struct safe_del_range_context *context;

  context = ptr;
  del_range (context->from, context->to);
  return Qnil;
}

static Lisp_Object
safe_del_range_2 (enum nonlocal_exit type, Lisp_Object value)
{
  return Qt;
}

/* Like del_range; however, catch all non-local exits.  Value is 0 if
   the buffer contents were really deleted.  Otherwise, it is 1.  */

int
safe_del_range (ptrdiff_t from, ptrdiff_t to)
{
  struct safe_del_range_context context;

  context.from = from;
  context.to = to;

  return !NILP (internal_catch_all (safe_del_range_1,
				    &context,
				    safe_del_range_2));
}

/* Like del_range; PREPARE says whether to call prepare_to_modify_buffer.
   RET_STRING says to return the deleted text. */

Lisp_Object
del_range_1 (ptrdiff_t from, ptrdiff_t to, bool prepare, bool ret_string)
{
  ptrdiff_t from_byte, to_byte;
  Lisp_Object deletion;

  /* Make args be valid */
  if (from < BEGV)
    from = BEGV;
  if (to > ZV)
    to = ZV;

  if (to <= from)
    return Qnil;

  if (prepare)
    {
      ptrdiff_t range_length = to - from;
      prepare_to_modify_buffer (from, to, &from);
      to = min (ZV, from + range_length);
    }

  from_byte = CHAR_TO_BYTE (from);
  to_byte = CHAR_TO_BYTE (to);

  deletion = del_range_2 (from, from_byte, to, to_byte, ret_string);
#ifdef EMACS_CORE
  specpdl_ref roots = SPECPDL_INDEX ();
  if (ret_string)
    record_gc_roots (&deletion, 1);
#endif
  signal_after_change (from, to - from, 0);
  update_compositions (from, from, CHECK_HEAD);
#ifdef EMACS_CORE
  if (ret_string)
    return unbind_to (roots, deletion);
#endif
  return deletion;
}

/* Like del_range_1 but args are byte positions, not char positions.  */

void
del_range_byte (ptrdiff_t from_byte, ptrdiff_t to_byte)
{
  ptrdiff_t from, to;

  /* Make args be valid.  */
  if (from_byte < BEGV_BYTE)
    from_byte = BEGV_BYTE;
  if (to_byte > ZV_BYTE)
    to_byte = ZV_BYTE;

  if (to_byte <= from_byte)
    return;

  from = BYTE_TO_CHAR (from_byte);
  to = BYTE_TO_CHAR (to_byte);

  /* A callback can replace an earlier character with a different
     width without moving either character position.  Resolve both
     byte positions against the version left by the callback.  */
  del_range_1 (from, to, true, false);
}

/* Like del_range_1, but positions are specified both as charpos
   and bytepos.  */

void
del_range_both (ptrdiff_t from, ptrdiff_t from_byte,
		ptrdiff_t to, ptrdiff_t to_byte, bool prepare)
{
  /* Make args be valid */
  if (from_byte < BEGV_BYTE)
    from_byte = BEGV_BYTE;
  if (to_byte > ZV_BYTE)
    to_byte = ZV_BYTE;

  if (to_byte <= from_byte)
    return;

  if (from < BEGV)
    from = BEGV;
  if (to > ZV)
    to = ZV;

  if (prepare)
    {
      del_range_1 (from, to, true, false);
      return;
    }

  del_range_2 (from, from_byte, to, to_byte, 0);
  signal_after_change (from, to - from, 0);
  update_compositions (from, from, CHECK_HEAD);
}

#ifdef EMACS_CORE
/* Keep the original prefix and suffix only when the exact journal
   proves that neither was touched.  The interior can contain arbitrary
   raw bytes.  A complete replacement needs no historical root.  */
static Lisp_Object
recover_replaced_range (ptrdiff_t from, ptrdiff_t from_byte,
                        ptrdiff_t to, ptrdiff_t to_byte,
                        struct recovery_input input)
{
  if (!initialized || NILP (BVAR (current_buffer, enable_multibyte_characters)))
    return Qnil;
  struct buffer *owner = current_buffer->base_buffer
    ? current_buffer->base_buffer : current_buffer;
  Lisp_Object root = BVAR (owner, snapshot_root);
  bool whole = from == BEG && to == Z;
  size_t first = from - BEG, last = 0;
  if (!whole)
    {
      struct snapshot_history *h = current_buffer->text->snapshot_history;
      if (!h || !h->version || h->exact_through != CHARS_MODIFF
          || h->begin != BEG || h->origin != BEG_BYTE || NILP (root))
        return Qnil;
      struct Lisp_Snapshot *old = XSNAPSHOT (root);
      struct emacs_rope_position prefix = {from_byte - BEG_BYTE, first};
      struct emacs_rope_position suffix = {Z_BYTE - to_byte, Z - to};
      if (old->version != h->version || old->bytes != h->base_bytes
          || !emacs_rope_changes_within (old->rope, h->changes, h->count,
                                         prefix, suffix, Z_BYTE - BEG_BYTE))
        return Qnil;
      last = old->characters - suffix.character;
    }

  struct Lisp_Snapshot *next
    = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT);
  const struct emacs_rope *base = whole ? NULL : XSNAPSHOT (root)->rope;
  const struct emacs_rope *source = NULL;
  size_t start = 0, allocated;
  if (input.buffer)
    {
      source = buffer_storage_rope (input.buffer);
      start = input.start - BEG;
    }
  else if (input.chars && PSEUDOVECTORP (input.text, PVEC_SNAPSHOT))
    source = XSNAPSHOT (input.text)->rope;

  if (source)
    next->rope = whole
      ? emacs_rope_slice (source, start, start + input.chars, &allocated)
      : emacs_rope_storage_replace_range (base, first, last, source, start,
                                          start + input.chars, &allocated);
  else if (input.buffer && input.chars)
    {
      /* An unindexed source can alias the destination.  Consume both
         physical runs before the old layout is released.  */
      struct text_reader reader = storage_reader_for (input.buffer);
      const unsigned char *left = text_reader_at (&reader, input.byte);
      ptrdiff_t n = min (reader.end - input.byte, input.bytes);
      const unsigned char *right = n == input.bytes ? NULL
        : text_reader_at (&reader, input.byte + n);
      if (whole)
        next->rope = emacs_rope_capture (NULL, input.chars, left, n, right,
                                         input.bytes - n, &allocated);
      else
        {
          struct emacs_rope_piece pieces[] = {
            {NULL, 0, first}, {left, 0, n}, {right, 0, input.bytes - n},
            {NULL, last, XSNAPSHOT (root)->characters}
          };
          next->rope = emacs_rope_compose (base, pieces, ARRAYELTS (pieces),
                                           &allocated);
        }
    }
  else
    {
      const unsigned char *data = input.chars ? SDATA (input.text) : NULL;
      struct emacs_rope_edit_range edit = {first, last, data, input.bytes, input.chars};
      if (whole)
        next->rope = emacs_rope_capture (NULL, input.chars, data, input.bytes,
                                         NULL, 0, &allocated);
      else if (first == last && !input.chars)
        next->rope = emacs_rope_edit (base, NULL, 0, NULL, &allocated);
      else
        next->rope = emacs_rope_edit (base, &edit, 1, NULL, &allocated);
    }
  if (!next->rope)
    {
      if (allocated == SIZE_MAX)
        memory_full (input.bytes);
      return Qnil;
    }
  eassert (emacs_rope_end (next->rope).byte
           == Z_BYTE - BEG_BYTE - (to_byte - from_byte) + input.bytes);
  eassert (emacs_rope_end (next->rope).character
           == Z - BEG - (to - from) + input.chars);
  return finish_buffer_copy (next, allocated);
}
#endif

/* Delete a range of text, specified both as character positions
   and byte positions.  FROM and TO are character positions,
   while FROM_BYTE and TO_BYTE are byte positions.
   If RET_STRING, the deleted area is returned as a string.  */

Lisp_Object
del_range_2 (ptrdiff_t from, ptrdiff_t from_byte,
	     ptrdiff_t to, ptrdiff_t to_byte, bool ret_string)
{
  ptrdiff_t nbytes_del, nchars_del;
  Lisp_Object deletion;

  check_markers ();

  nchars_del = to - from;
  nbytes_del = to_byte - from_byte;

#ifdef HAVE_TREE_SITTER
  struct ts_linecol start_linecol
    = treesit_linecol_maybe (from, from_byte,
			     BUF_TS_LINECOL_POINT (current_buffer));
  struct ts_linecol old_end_linecol
    = treesit_linecol_maybe (to, to_byte,
			     BUF_TS_LINECOL_POINT (current_buffer));
#endif

#ifdef BYTE_COMBINING_DEBUG
  if (count_combining_before (BUF_BYTE_ADDRESS (current_buffer, to_byte),
			      Z_BYTE - to_byte, from, from_byte))
    emacs_abort ();
#endif

  modiff_count tick = CHARS_MODIFF;
  struct buffer *target = current_buffer;
  Lisp_Object candidate = Qnil;
#ifdef EMACS_CORE
  specpdl_ref roots = SPECPDL_INDEX ();
  record_gc_roots (&candidate, 1);
#endif
  if (!EQ (BVAR (current_buffer, undo_list), Qt))
    deletion = make_delete_undo_text (from, from_byte, to, to_byte, &candidate);
  else if (ret_string)
    deletion = make_buffer_string_both (from, from_byte, to, to_byte, true, NULL);
  else
    deletion = Qnil;
  if (target != current_buffer || tick != CHARS_MODIFF || from < BEGV || to > ZV)
    error ("Buffer changed while recording deletion");

  Lisp_Object result = deletion;
#ifdef EMACS_CORE
  if (ret_string)
    {
      /* Return mutable text without exposing the undo payload.  Both
         representations have already run any access fontifier.  */
      record_gc_roots (&deletion, 1);
      if (!STRINGP (deletion))
        result = Finternal__undo_fragment (deletion, Qt);
      else if (!EQ (BVAR (current_buffer, undo_list), Qt))
        result = Fcopy_sequence (deletion);
      record_gc_roots (&result, 1);
    }
  if (NILP (candidate))
    {
      struct Lisp_Snapshot *next = begin_buffer_edit ();
      candidate = next
        ? build_buffer_edit (next, from, to, NULL, 0, 0)
        : recover_replaced_range (from, from_byte, to, to_byte,
                                  (struct recovery_input) {0});
#ifdef HAVE_DEFERRED_BUFFER_VIEW
      if (NILP (candidate))
        candidate = storage_edit (begin_storage_edit (), from, to, NULL, 0, 0, false);
#endif
    }
#endif
  bool direct = prepare_splice (candidate, from, from_byte, to, to_byte, 0);

  /* Record marker adjustments, and text deletion into undo
     history.  */
  record_delete (from, deletion, true);

  adjust_markers_for_delete (from, from_byte, to, to_byte);

  BUF_COMPUTE_UNCHANGED (current_buffer, from, to);
  modiff_incr (&MODIFF, nchars_del);
  note_text_change (from, from_byte, nbytes_del, 0, true);

  edit_view (from, from_byte, to, to_byte, 0, 0, EMACS_POSITION_BEFORE);

  offset_intervals (current_buffer, from, - nchars_del);

  if (!direct)
    remove_raw_range (from, from_byte, nchars_del, nbytes_del);
  commit_splice (candidate, direct, from, from_byte, 0, 0);

  check_markers ();

#ifdef HAVE_TREE_SITTER
  eassert (from_byte <= to_byte);
  eassert (from_byte >= 0);
  treesit_record_change (from_byte, to_byte, from_byte,
			 start_linecol, old_end_linecol, from);
#endif

#ifdef EMACS_CORE
  return unbind_to (roots, result);
#else
  return result;
#endif
}

/* Call this if you're about to change the text of current buffer
   from character positions START to END.  This checks the read-only
   properties of the region, calls the necessary modification hooks,
   and warns the next redisplay that it should pay attention to that
   area.  */

void
modify_text (ptrdiff_t start, ptrdiff_t end)
{
  prepare_to_modify_buffer (start, end, NULL);
  mark_text_modified (start, end);
  note_prepared_change (start);
}

/* Advance the text tick once a prepared in-place write is visible.  */
void
note_prepared_change (ptrdiff_t start)
{
  note_text_change (start, 0, 0, 0, false);
}

/* Account for a prepared change without invalidating the text yet.
   The caller must advance CHARS_MODIFF when the new bytes are live.  */
void
mark_text_modified (ptrdiff_t start, ptrdiff_t end)
{
  BUF_COMPUTE_UNCHANGED (current_buffer, start - 1, end);
  if (MODIFF <= SAVE_MODIFF)
    record_first_change ();
  modiff_incr (&MODIFF, end - start);
  bset_point_before_scroll (current_buffer, Qnil);
}

/* Signal that we are about to make a change that may result in new
   undo information.
 */
static void
run_undoable_change (void)
{
  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;

  call0 (Qundo_auto__undoable_change);
}

/* Check that it is okay to modify the buffer between START and END,
   which are char positions.

   Run the before-change-function, if any.  If intervals are in use,
   verify that the text to be modified is not read-only, and call
   any modification properties the text may have.

   If PRESERVE_PTR is nonzero, we relocate *PRESERVE_PTR
   by holding its value temporarily in a marker.

   This function runs Lisp, which means it can GC, which means it can
   compact buffers, including the current buffer being worked on here.
   So don't you dare calling this function while manipulating the gap,
   or during some other similar "critical section".  */

void
prepare_to_modify_buffer_1 (ptrdiff_t start, ptrdiff_t end,
			    ptrdiff_t *preserve_ptr)
{
  struct buffer *base_buffer;
  Lisp_Object temp;

  XSETFASTINT (temp, start);
  if (!NILP (BVAR (current_buffer, read_only)))
    Fbarf_if_buffer_read_only (temp);

  /* If we're about to modify a buffer the contents of which come from
     a dump file, copy the contents to private storage first so we
     don't take a COW fault on the buffer text and keep it around
     forever.  */
  if (pdumper_object_p (current_buffer->text->beg))
    enlarge_buffer_text (current_buffer, 0);
  eassert (!pdumper_object_p (current_buffer->text->beg));

  run_undoable_change();

  bset_redisplay (current_buffer);

  if (buffer_intervals (current_buffer))
    {
      if (preserve_ptr)
	{
	  Lisp_Object preserve_marker;
	  preserve_marker = Fcopy_marker (make_fixnum (*preserve_ptr), Qnil);
	  verify_interval_modification (current_buffer, start, end);
	  *preserve_ptr = marker_position (preserve_marker);
	  unchain_marker (XMARKER (preserve_marker));
	}
      else
	verify_interval_modification (current_buffer, start, end);
    }

  /* For indirect buffers, use the base buffer to check clashes.  */
  if (current_buffer->base_buffer != 0)
    base_buffer = current_buffer->base_buffer;
  else
    base_buffer = current_buffer;

  if (inhibit_modification_hooks)
    return;

  if (!NILP (BVAR (base_buffer, file_truename))
      /* Make binding buffer-file-name to nil effective.  */
      && !NILP (BVAR (base_buffer, filename))
      && SAVE_MODIFF >= MODIFF)
    Flock_file (BVAR (base_buffer, file_truename));

  /* If `select-active-regions' is non-nil, save the region text.  */
  /* FIXME: Move this to Elisp (via before-change-functions).  */
  if (!NILP (BVAR (current_buffer, mark_active))
      && XMARKER (BVAR (current_buffer, mark))->buffer
      && NILP (Vsaved_region_selection)
      && (EQ (Vselect_active_regions, Qonly)
	  ? EQ (CAR_SAFE (Vtransient_mark_mode), Qonly)
	  : (!NILP (Vselect_active_regions)
	     && !NILP (Vtransient_mark_mode))))
    Vsaved_region_selection
      = calln (Vregion_extract_function, Qnil);

  signal_before_change (start, end, preserve_ptr);
  Fset (Qdeactivate_mark, Qt);
}

/* Like above, but called when we know that the buffer text
   will be modified and region caches should be invalidated.  */

void
prepare_to_modify_buffer (ptrdiff_t start, ptrdiff_t end,
			  ptrdiff_t *preserve_ptr)
{
  prepare_to_modify_buffer_1 (start, end, preserve_ptr);
  invalidate_buffer_caches (current_buffer, start, end);
}

/* Invalidate the caches maintained by the buffer BUF, if any, for the
   region between buffer positions START and END.  */
void
invalidate_buffer_caches (struct buffer *buf, ptrdiff_t start, ptrdiff_t end)
{
  /* Indirect buffers usually have their caches set to NULL, but we
     need to consider the caches of their base buffer.  */
  if (buf->base_buffer)
    buf = buf->base_buffer;
  /* The bidi_paragraph_cache must be invalidated first, because doing
     so might need to use the newline_cache (via find_newline_no_quit,
     see below).  */
  if (buf->bidi_paragraph_cache)
    {
      if (start > BUF_BEG (buf))
	{
	  /* If we are deleting or replacing characters, we could
	     create a paragraph start, because all of the characters
	     from START to the beginning of START's line are
	     whitespace.  Therefore, we must extend the region to be
	     invalidated up to the newline before START.  Similarly,
	     if we are inserting characters immediately after a
	     newline, we could create a paragraph start if the
	     inserted characters start with a newline.  */
	  ptrdiff_t line_beg = start;
	  ptrdiff_t start_byte = buf_charpos_to_bytepos (buf, start);
	  int prev_char = BUF_FETCH_BYTE (buf, start_byte - 1);

	  if ((start == end) == (prev_char == '\n'))
	    {
	      struct buffer *old = current_buffer;

	      set_buffer_internal (buf);

	      line_beg = find_newline_no_quit (start, start_byte, -1,
					       &start_byte);
	      set_buffer_internal (old);
	    }
	  start = line_beg - (line_beg > BUF_BEG (buf));
	}
      invalidate_region_cache (buf,
			       buf->bidi_paragraph_cache,
			       start - BUF_BEG (buf), BUF_Z (buf) - end);
    }
  if (buf->newline_cache)
    invalidate_region_cache (buf,
                             buf->newline_cache,
                             start - BUF_BEG (buf), BUF_Z (buf) - end);
  if (buf->width_run_cache)
    invalidate_region_cache (buf,
                             buf->width_run_cache,
                             start - BUF_BEG (buf), BUF_Z (buf) - end);
}

/* These macros work with an argument named `preserve_ptr'
   and a local variable named `preserve_marker'.  */

#define PRESERVE_VALUE							\
  if (preserve_ptr && NILP (preserve_marker))				\
    preserve_marker = Fcopy_marker (make_fixnum (*preserve_ptr), Qnil)

#define RESTORE_VALUE						\
  if (! NILP (preserve_marker))					\
    {								\
      *preserve_ptr = marker_position (preserve_marker);	\
      unchain_marker (XMARKER (preserve_marker));		\
    }

#define PRESERVE_START_END			\
  if (NILP (start_marker))			\
    start_marker = Fcopy_marker (start, Qnil);	\
  if (NILP (end_marker))			\
    end_marker = Fcopy_marker (end, Qnil);

#define FETCH_START				\
  (! NILP (start_marker) ? Fmarker_position (start_marker) : start)

#define FETCH_END				\
  (! NILP (end_marker) ? Fmarker_position (end_marker) : end)

/* The buffer restoration runs first.  If the hook killed its target,
   leave the surviving buffer's hook bindings alone.  */
static void
reset_before_change_on_error (Lisp_Object target)
{
  if (EQ (target, Fcurrent_buffer ()))
    Vbefore_change_functions = Qnil;
}

static void
reset_after_change_on_error (Lisp_Object target)
{
  if (EQ (target, Fcurrent_buffer ()))
    Vafter_change_functions = Qnil;
}

/* Signal a change to the buffer immediately before it happens.
   START_INT and END_INT are the bounds of the text to be changed.

   If PRESERVE_PTR is nonzero, we relocate *PRESERVE_PTR
   by holding its value temporarily in a marker.  */

static void
signal_before_change (ptrdiff_t start_int, ptrdiff_t end_int,
		      ptrdiff_t *preserve_ptr)
{
  Lisp_Object start, end;
  Lisp_Object start_marker, end_marker;
  Lisp_Object preserve_marker;
  specpdl_ref count = SPECPDL_INDEX ();

  start = make_fixnum (start_int);
  end = make_fixnum (end_int);
  preserve_marker = Qnil;
  start_marker = Qnil;
  end_marker = Qnil;

  specbind (Qinhibit_modification_hooks, Qt);

  /* If buffer is unmodified, run a special hook for that case.  The
   check for Vfirst_change_hook is just a minor optimization.  */
  if (SAVE_MODIFF >= MODIFF
      && !NILP (Vfirst_change_hook))
    {
      PRESERVE_VALUE;
      PRESERVE_START_END;
      struct change_callback callback = begin_change_callback ();
      run_hook (Qfirst_change_hook);
      finish_change_callback (callback);
    }

  /* Now run the before-change-functions if any.  */
  if (!NILP (Vbefore_change_functions))
    {
      PRESERVE_VALUE;
      PRESERVE_START_END;

      /* Mark before-change-functions to be reset to nil in case of error.  */
      specpdl_ref reset = SPECPDL_INDEX ();
      record_unwind_protect (reset_before_change_on_error, Fcurrent_buffer ());

      /* Actually run the hook functions.  */
      struct change_callback callback = begin_change_callback ();
      CALLN (Frun_hook_with_args, Qbefore_change_functions,
	     FETCH_START, FETCH_END);
      finish_change_callback (callback);

      clear_unwind_protect (reset);
    }

  if (buffer_has_overlays ())
    {
      PRESERVE_VALUE;
      report_overlay_modification (FETCH_START, FETCH_END, 0,
				   FETCH_START, FETCH_END, Qnil);
    }

  if (! NILP (start_marker))
    detach_marker (start_marker);
  if (! NILP (end_marker))
    detach_marker (end_marker);
  RESTORE_VALUE;

  unbind_to (count, Qnil);
}

/* Keep individual publications when a callback could observe them.  */
bool
can_batch_text_changes (void)
{
  return NILP (Vbuffer_access_fontify_functions)
    && !buffer_intervals (current_buffer) && !buffer_has_overlays ()
    && (inhibit_modification_hooks
        || (NILP (Vafter_change_functions) && NILP (Vcombine_after_change_calls)
            && NILP (combine_after_change_list)));
}

/* Signal a change immediately after it happens.
   CHARPOS is the character position of the start of the changed text.
   LENDEL is the number of characters of the text before the change.
   (Not the whole buffer; just the part that was changed.)
   LENINS is the number of characters in that part of the text
   after the change.  */

void
signal_after_change (ptrdiff_t charpos, ptrdiff_t lendel, ptrdiff_t lenins)
{
  specpdl_ref count = SPECPDL_INDEX ();
  Lisp_Object tmp, save_insert_behind_hooks, save_insert_in_from_hooks;

  if (inhibit_modification_hooks)
    return;

  /* If we are deferring calls to the after-change functions
     and there are no before-change functions,
     just record the args that we were going to use.  */
  if (! NILP (Vcombine_after_change_calls)
      /* It's OK to defer after-changes even if syntax-ppss-flush-cache
       * is on before-change-functions, which is common enough to be worth
       * adding a special case for it.  */
      && (NILP (Vbefore_change_functions)
          || (CONSP (Vbefore_change_functions)
              && EQ (Qt, XCAR (Vbefore_change_functions))
              && NILP (Fdefault_value (Qbefore_change_functions))
              && CONSP (tmp = XCDR (Vbefore_change_functions))
              && NILP (XCDR (tmp))
              && EQ (XCAR (tmp), Qsyntax_ppss_flush_cache)))
      && !buffer_has_overlays ())
    {
      Lisp_Object elt;

      if (!NILP (combine_after_change_list)
	  && current_buffer != XBUFFER (combine_after_change_buffer))
	Fcombine_after_change_execute ();

      elt = list3i (charpos - BEG, Z - (charpos - lendel + lenins),
		    lenins - lendel);
      combine_after_change_list
	= Fcons (elt, combine_after_change_list);
      combine_after_change_buffer = Fcurrent_buffer ();

      return;
    }

  /* Save and restore the insert-*-hooks, because other hooks like
     after-change-functions, called below, could clobber them if they
     manipulate text properties.  */
  save_insert_behind_hooks = interval_insert_behind_hooks;
  save_insert_in_from_hooks = interval_insert_in_front_hooks;

  if (!NILP (combine_after_change_list))
    Fcombine_after_change_execute ();

  specbind (Qinhibit_modification_hooks, Qt);

  if (!NILP (Vafter_change_functions))
    {
      /* Mark after-change-functions to be reset to nil in case of error.  */
      specpdl_ref reset = SPECPDL_INDEX ();
      record_unwind_protect (reset_after_change_on_error, Fcurrent_buffer ());

      /* Actually run the hook functions.  */
      struct change_callback callback = begin_change_callback ();
      CALLN (Frun_hook_with_args, Qafter_change_functions,
	     make_fixnum (charpos), make_fixnum (charpos + lenins),
	     make_fixnum (lendel));
      finish_change_callback (callback);

      clear_unwind_protect (reset);
    }

  interval_insert_behind_hooks = save_insert_behind_hooks;
  interval_insert_in_front_hooks = save_insert_in_from_hooks;

  if (buffer_has_overlays ())
    report_overlay_modification (make_fixnum (charpos),
				 make_fixnum (charpos + lenins),
				 1,
				 make_fixnum (charpos),
				 make_fixnum (charpos + lenins),
				 make_fixnum (lendel));

  /* After an insertion, call the text properties
     insert-behind-hooks or insert-in-front-hooks.  */
  if (lendel == 0)
    report_interval_modification (make_fixnum (charpos),
				  make_fixnum (charpos + lenins));

  unbind_to (count, Qnil);
}

static void
Fcombine_after_change_execute_1 (Lisp_Object val)
{
  Vcombine_after_change_calls = val;
}

DEFUN ("combine-after-change-execute", Fcombine_after_change_execute,
       Scombine_after_change_execute, 0, 0, 0,
       doc: /* This function is for use internally in the function `combine-after-change-calls'.  */)
  (void)
{
  specpdl_ref count = SPECPDL_INDEX ();
  ptrdiff_t beg, end, change;
  ptrdiff_t begpos, endpos;
  Lisp_Object tail;

  if (NILP (combine_after_change_list))
    return Qnil;

  /* It is rare for combine_after_change_buffer to be invalid, but
     possible.  It can happen when combine-after-change-calls is
     non-nil, and insertion calls a file name handler (e.g. through
     lock_file) which scribbles into a temp file -- cyd  */
  if (!BUFFERP (combine_after_change_buffer)
      || !BUFFER_LIVE_P (XBUFFER (combine_after_change_buffer)))
    {
      combine_after_change_list = Qnil;
      return Qnil;
    }

  record_unwind_current_buffer ();

  Fset_buffer (combine_after_change_buffer);

  /* # chars unchanged at beginning of buffer.  */
  beg = Z - BEG;
  /* # chars unchanged at end of buffer.  */
  end = beg;
  /* Total amount of insertion (negative for deletion).  */
  change = 0;

  /* Scan the various individual changes,
     accumulating the range info in BEG, END and CHANGE.  */
  for (tail = combine_after_change_list; CONSP (tail);
       tail = XCDR (tail))
    {
      Lisp_Object elt;
      ptrdiff_t thisbeg, thisend, thischange;

      /* Extract the info from the next element.  */
      elt = XCAR (tail);
      if (! CONSP (elt))
	continue;
      thisbeg = XFIXNUM (XCAR (elt));

      elt = XCDR (elt);
      if (! CONSP (elt))
	continue;
      thisend = XFIXNUM (XCAR (elt));

      elt = XCDR (elt);
      if (! CONSP (elt))
	continue;
      thischange = XFIXNUM (XCAR (elt));

      /* Merge this range into the accumulated range.  */
      change += thischange;
      if (thisbeg < beg)
	beg = thisbeg;
      if (thisend < end)
	end = thisend;
    }

  /* Get the current start and end positions of the range
     that was changed.  */
  begpos = BEG + beg;
  endpos = Z - end;

  /* We are about to handle these, so discard them.  */
  combine_after_change_list = Qnil;

  /* Now run the after-change functions for real.
     Turn off the flag that defers them.  */
  record_unwind_protect (Fcombine_after_change_execute_1,
			 Vcombine_after_change_calls);
  signal_after_change (begpos, endpos - begpos - change, endpos - begpos);
  update_compositions (begpos, endpos, CHECK_ALL);

  return unbind_to (count, Qnil);
}

void
syms_of_insdel (void)
{
#ifdef EMACS_CORE
  defsubr (&Sinternal__undo_insert);
  defsubr (&Sinternal__undo_translation);
#endif
  staticpro (&combine_after_change_list);
  staticpro (&combine_after_change_buffer);
  combine_after_change_list = Qnil;
  combine_after_change_buffer = Qnil;

  DEFSYM (Qundo_auto__undoable_change, "undo-auto--undoable-change");
  DEFSYM (Qsyntax_ppss_flush_cache, "syntax-ppss-flush-cache");

  DEFVAR_LISP ("combine-after-change-calls", Vcombine_after_change_calls,
	       doc: /* Used internally by the function `combine-after-change-calls' macro.  */);
  Vcombine_after_change_calls = Qnil;

  DEFVAR_BOOL ("inhibit-modification-hooks", inhibit_modification_hooks,
	       doc: /* Non-nil means don't run any of the hooks that respond to buffer changes.
This affects `before-change-functions' and `after-change-functions',
as well as hooks attached to text properties and overlays.
Setting this variable non-nil also inhibits file locks and checks
whether files are locked by another Emacs session, as well as
handling of the active region per `select-active-regions'.

To delay change hooks during a series of changes, use
`combine-change-calls' or `combine-after-change-calls' instead of
binding this variable.

See also the info node `(elisp) Change Hooks'.  */);
  inhibit_modification_hooks = 0;
  DEFSYM (Qinhibit_modification_hooks, "inhibit-modification-hooks");

  defsubr (&Scombine_after_change_execute);
}
