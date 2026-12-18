/* undo handling for GNU Emacs.
   Copyright (C) 1990, 1993-1994, 2000-2026 Free Software Foundation,
   Inc.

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

#include "lisp.h"
#include "buffer.h"
#include "keyboard.h"
#ifdef EMACS_CORE
# include "snapshot-history.h"
# include "character.h"
# include "intervals.h"
#endif

/* The first time a command records something for undo.
   it also allocates the undo-boundary object
   which will be added to the list at the end of the command.
   This ensures we can't run out of space while trying to make
   an undo-boundary.  */
static Lisp_Object pending_boundary;

/* Prepare the undo info for recording a change. */
static void
prepare_record (void)
{
  /* Allocate a cons cell to be the undo boundary after this command.  */
  if (NILP (pending_boundary))
    pending_boundary = Fcons (Qnil, Qnil);
}

/* Record point, if necessary, as it was at beginning of this command.
   BEG is the position of point that will naturally occur as a result
   of the undo record that will be added just after this command
   terminates.  */
static void
record_point (ptrdiff_t beg)
{
  /* Don't record position of pt when undo_inhibit_record_point holds.  */
  if (undo_inhibit_record_point)
    return;

  bool at_boundary;

  /* Check whether we are at a boundary now, in case we record the
  first change. FIXME: This check is currently dependent on being
  called before record_first_change, but could be made not to by
  ignoring timestamp undo entries */
  at_boundary = ! CONSP (BVAR (current_buffer, undo_list))
                || NILP (XCAR (BVAR (current_buffer, undo_list)));

  /* If this is the first change since save, then record this.*/
  if (MODIFF <= SAVE_MODIFF)
    record_first_change ();

  /* We may need to record point if we are immediately after a
     boundary, so that this will be restored correctly after undo. We
     do not need to do this if point is at the start of a change
     region since it will be restored there anyway, and we must not do
     this if the buffer has changed since the last command, since the
     value of point that we have will be for that buffer, not this.*/
  if (at_boundary
      && point_before_last_command_or_undo != beg
      && buffer_before_last_command_or_undo == current_buffer )
    bset_undo_list (current_buffer,
		    Fcons (make_fixnum (point_before_last_command_or_undo),
			   BVAR (current_buffer, undo_list)));
}

/* The storage builder uses this only as a hint.  Recheck the entry
   after recording point and any first-change boundary.  */
Lisp_Object
pending_insert_record (ptrdiff_t beg)
{
  Lisp_Object list = BVAR (current_buffer, undo_list);
  if (CONSP (list))
    {
      Lisp_Object elt = XCAR (list);
      if (CONSP (elt) && FIXNUMP (XCAR (elt)) && FIXNUMP (XCDR (elt))
          && XFIXNUM (XCDR (elt)) == beg)
        return elt;
    }
  return Qnil;
}

/* Record an insertion that just happened or is about to happen,
   for LENGTH characters at position BEG.
   (It is possible to record an insertion before or after the fact
   because we don't need to record the contents.)  */

void
record_insert (ptrdiff_t beg, ptrdiff_t length)
{
  Lisp_Object lbeg, lend;

  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;

  prepare_record ();

  record_point (beg);

  /* If this is following another insertion and consecutive with it
     in the buffer, combine the two.  */
  Lisp_Object elt = pending_insert_record (beg);
  if (!NILP (elt))
    {
      XSETCDR (elt, make_fixnum (beg + length));
      return;
    }

  XSETFASTINT (lbeg, beg);
  XSETINT (lend, beg + length);
  bset_undo_list (current_buffer,
		  Fcons (Fcons (lbeg, lend), BVAR (current_buffer, undo_list)));
}

/* Record the fact that markers in the region of FROM, TO are about to
   be adjusted.  This is done only when a marker points within text
   being deleted, because that's the only case where an automatic
   marker adjustment won't be inverted automatically by undoing the
   buffer modification.  */

static void
record_marker_adjustments (ptrdiff_t from, ptrdiff_t to)
{
  prepare_record ();

  for (struct emacs_marker *m = BUF_MARKERS (current_buffer); m; m = m->next)
    {
      if (emacs_marker_active (m, &current_buffer->view))
        continue;
      ptrdiff_t charpos = emacs_marker_at (m)->charpos;
      eassert (charpos <= Z);

      if (from <= charpos && charpos <= to)
        {
          /* insertion_type nil markers will end up at the beginning of
             the re-inserted text after undoing a deletion, and must be
             adjusted to move them to the correct place.

             insertion_type t markers will automatically move forward
             upon re-inserting the deleted text, so we have to arrange
             for them to move backward to the correct position.  */
	  ptrdiff_t adjustment = (m->bias ? to : from) - charpos;

          if (adjustment)
            {
	      Lisp_Object marker = make_lisp_ptr (marker_owner (m), Lisp_Vectorlike);
              bset_undo_list
                (current_buffer,
                 Fcons (Fcons (marker, make_fixnum (adjustment)),
                        BVAR (current_buffer, undo_list)));
            }
        }
    }
}

/* A detached slice keeps only the selected leaves alive.  Small
   strings are cheaper than a native index and do not pin a large
   backing allocation.  Freeze bytes before running fontification,
   then retain the properties of the original character range.  */
static Lisp_Object
undo_text (ptrdiff_t from, ptrdiff_t from_byte, ptrdiff_t to, ptrdiff_t to_byte,
           const struct snapshot_span *span, Lisp_Object *candidate)
{
#ifdef EMACS_CORE
  if (to_byte - from_byte >= EMACS_ROPE_BLOCK_BYTES
      && (span || buffer_storage_rope (current_buffer)))
    {
      const struct emacs_rope *source
        = span ? span->original : buffer_storage_rope (current_buffer);
      bool mixed = emacs_rope_has_byte8 (source);
      enum pvec_type tag = mixed ? PVEC_UNDO_FRAGMENT : PVEC_SNAPSHOT;
      struct Lisp_Snapshot *part
        = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, tag);
      size_t first = span ? span->edit->start : from - BEG;
      size_t last = span ? span->edit->end : to - BEG;
      size_t allocated;
      if (!span && from == BEG && to == Z)
        {
          retain_snapshot_root (part, source, false);
          allocated = 0;
        }
      else if (candidate && (from != BEG || to != Z))
        {
          struct Lisp_Snapshot *next
            = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_SNAPSHOT);
          struct emacs_rope *removed;
          next->rope = emacs_rope_storage_cut (source, first, last, &removed, &allocated);
          part->rope = removed;
          if (next->rope)
            XSETPSEUDOVECTOR (*candidate, next, PVEC_SNAPSHOT);
        }
      else if (mixed)
        part->rope = emacs_rope_storage_replace_range (
          source, 0, emacs_rope_end (source).character, source, first, last, &allocated);
      else
        part->rope = emacs_rope_undo_slice (
          source, first, last,
          span && !NILP (span->result) ? XSNAPSHOT (span->result)->rope : NULL,
          &allocated);
      if (part->rope)
        {
          Lisp_Object text = detached_snapshot (part, allocated);
          eassert (part->characters == to - from && part->bytes == to_byte - from_byte);
          if (!buffer_intervals (current_buffer)
              && NILP (Vbuffer_access_fontify_functions))
            return text;
          specpdl_ref roots = SPECPDL_INDEX ();
          record_gc_roots (&text, 1);
          Lisp_Object target = Fcurrent_buffer ();
          if (!NILP (Vbuffer_access_fontify_functions))
            {
              record_gc_roots (&target, 1);
              modiff_count tick = CHARS_MODIFF;
              update_buffer_properties (from, to);
              if (!EQ (target, Fcurrent_buffer ()) || tick != CHARS_MODIFF
                  || from < BEGV || to > ZV)
                error ("Buffer changed while recording undo properties");
            }
          XTEXT_STORAGE (text)->undo_runs
            = save_undo_intervals (buffer_intervals (current_buffer), from, to);
          return unbind_to (roots, text);
        }
      if (allocated == SIZE_MAX)
        memory_full (to_byte - from_byte);
    }
#endif
  return make_buffer_string_both (from, from_byte, to, to_byte, true, span);
}

Lisp_Object
make_undo_text (ptrdiff_t from, ptrdiff_t from_byte, ptrdiff_t to,
                ptrdiff_t to_byte, const struct snapshot_span *span)
{
  return undo_text (from, from_byte, to, to_byte, span, NULL);
}

/* CANDIDATE is a rooted slot supplied by del_range_2.  Build the two
   versions together before any fontifier can reenter the editor.  */
Lisp_Object
make_delete_undo_text (ptrdiff_t from, ptrdiff_t from_byte, ptrdiff_t to,
                       ptrdiff_t to_byte, Lisp_Object *candidate)
{
  return undo_text (from, from_byte, to, to_byte, NULL, candidate);
}

/* Record the deletion of TEXT at BEG.  The signed position and
   marker adjustments use character counts for both representations.  */
void
record_delete (ptrdiff_t beg, Lisp_Object text, bool record_markers)
{
  Lisp_Object sbeg;

  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;

  ptrdiff_t length = STRINGP (text) ? SCHARS (text) : XTEXT_STORAGE (text)->characters;
  prepare_record ();

  record_point (beg);

  if (PT == beg + length)
    {
      XSETINT (sbeg, -beg);
    }
  else
    {
      XSETFASTINT (sbeg, beg);
    }

  /* primitive-undo assumes marker adjustments are recorded
     immediately before the deletion is recorded.  See bug 16818
     discussion.  */
  if (record_markers)
    record_marker_adjustments (beg, beg + length);

  bset_undo_list
    (current_buffer,
     Fcons (Fcons (text, sbeg), BVAR (current_buffer, undo_list)));
}

/* Record one equal-width replacement.  The scalar scanner already
   knows both coordinates, including for raw non-Unicode text.  */

void
record_scalar_change (ptrdiff_t beg, ptrdiff_t byte, ptrdiff_t width)
{
  /* Do not flatten a discarded undo range.  Fontification may still
     have observable effects even when the buffer has undo disabled.  */
  if (EQ (BVAR (current_buffer, undo_list), Qt)
      && NILP (Vbuffer_access_fontify_functions))
    return;
  ptrdiff_t end = beg + 1;
  struct buffer *target = current_buffer;
  modiff_count version = CHARS_MODIFF;
  Lisp_Object text = make_undo_text (beg, byte, end, byte + width, NULL);
  if (target != current_buffer || version != CHARS_MODIFF
      || beg < BEGV || end > ZV)
    error ("Buffer changed while recording replacement");
  record_delete (beg, text, false);
  record_insert (beg, 1);
}

/* Undo by exchanging the post-edit ranges.  Use short apply because
   the first character (and hence a marker on it) moves with the text.  */
void
record_transposition (ptrdiff_t a, ptrdiff_t b, ptrdiff_t c, ptrdiff_t d,
                      bool fixed)
{
  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;
  prepare_record ();
  record_point (-1);
  Lisp_Object entry = CALLN (Flist, Qapply, Qtranspose_regions,
                             make_fixnum (a), make_fixnum (a + (d - c)),
                             make_fixnum (d - (b - a)), make_fixnum (d),
                             fixed ? Qt : Qnil);
  bset_undo_list (current_buffer, Fcons (entry, BVAR (current_buffer, undo_list)));
}

/* An equal-width substitution leaves markers and properties in place.
   Replay its inverse over exactly the matches, never across intervening
   text that already contained the replacement character.  */
void
record_substitution_run (ptrdiff_t beg, ptrdiff_t end, int from, int to)
{
  prepare_record ();
  record_point (-1);
  Lisp_Object start = make_fixnum (beg), stop = make_fixnum (end);
  Lisp_Object entry = CALLN (Flist, Qapply, make_fixnum (0), start, stop,
                             Qsubst_char_in_region, start, stop,
                             make_fixnum (to), make_fixnum (from));
  bset_undo_list (current_buffer, Fcons (entry, BVAR (current_buffer, undo_list)));
}

#ifdef EMACS_CORE
/* Keep a replacement indivisible during selective undo.  Replaying
   a single replacement also keeps its two marker boundaries distinct.  */
void
record_undo_replacement (ptrdiff_t from, ptrdiff_t length, Lisp_Object text)
{
  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;
  ptrdiff_t original = STRINGP (text) ? SCHARS (text) : XTEXT_STORAGE (text)->characters;
  prepare_record ();
  record_point (-1);
  Lisp_Object start = make_fixnum (from), stop = make_fixnum (from + length);
  Lisp_Object entry = CALLN (Flist, Qapply, make_fixnum (original - length),
                             start, stop, Qinternal__undo_replacement, start, stop, text);
  bset_undo_list (current_buffer, Fcons (entry, BVAR (current_buffer, undo_list)));
}

/* Preserve just the input text.  A scalar map does not change the
   interval tree, so replay leaves current properties in place too.  */
void
record_checked_translation (ptrdiff_t beg, ptrdiff_t end, Lisp_Object result)
{
  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;
  struct Lisp_Snapshot *part
    = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_UNDO_FRAGMENT);
  const struct emacs_rope *source = buffer_storage_rope (current_buffer);
  size_t allocated;
  /* Avoid pinning a whole source allocation for a few letters.  */
  enum { small = 64 };
  if (end - beg <= small)
    {
      unsigned char data[small * MAX_MULTIBYTE_LENGTH];
      ptrdiff_t first = CHAR_TO_BYTE (beg), last = CHAR_TO_BYTE (end);
      buffer_copy_bytes (current_buffer, first, last, data);
      part->rope = emacs_rope_storage_copy (
        source, 0, Z - BEG, (struct emacs_utf8_chunk) {data, last - first},
        (struct emacs_utf8_chunk) {NULL, 0}, false, end - beg, last - first,
        &allocated);
    }
  else
    part->rope = emacs_rope_storage_replace_range (
      source, 0, Z - BEG, source, beg - BEG, end - BEG, &allocated);
  if (!part->rope)
    memory_full (Z_BYTE - BEG_BYTE);
  Lisp_Object fragment = detached_snapshot (part, allocated);
  specpdl_ref refs = SPECPDL_INDEX ();
  record_gc_roots (&fragment, 1);
  Lisp_Object expected = Qnil;
  if (!NILP (result))
    {
      /* This inverse also covers intervening unchanged text.  Retain
         only the affected post-edit slice to detect unrecorded edits.  */
      struct Lisp_Snapshot *guard
        = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Snapshot, source, PVEC_UNDO_FRAGMENT);
      const struct emacs_rope *after = XSNAPSHOT (result)->rope;
      guard->rope = emacs_rope_storage_replace_range (
        after, 0, Z - BEG, after, beg - BEG, end - BEG, &allocated);
      if (!guard->rope)
        memory_full (Z_BYTE - BEG_BYTE);
      expected = detached_snapshot (guard, allocated);
      record_gc_roots (&expected, 1);
    }
  prepare_record ();
  record_point (-1);
  Lisp_Object start = make_fixnum (beg), stop = make_fixnum (end);
  Lisp_Object args[] = { Qapply, make_fixnum (0), start, stop,
                         Qinternal__undo_translation, start, stop,
                         fragment, make_fixnum (0), expected };
  Lisp_Object entry = Flist (ARRAYELTS (args) - NILP (expected), args);
  bset_undo_list (current_buffer, Fcons (entry, BVAR (current_buffer, undo_list)));
  unbind_to (refs, Qnil);
}

void
record_translation_fragment (ptrdiff_t beg, ptrdiff_t end)
{
  record_checked_translation (beg, end, Qnil);
}

/* A changed run can cross either input's leaf boundaries.  Remember
   short runs until the next unchanged character, then emit the same
   undo records as the incremental writer.  Long runs need only their
   character bounds.  No borrowed pointers survive between spans.  */
struct translation_undo_run
{
  ptrdiff_t start, byte, count;
  struct
  {
    unsigned char width;
    bool resized;
  } scalar[TRANSLATION_FRAGMENT_MIN - 1];
};

static void
flush_translation_undo (struct translation_undo_run *run)
{
  if (run->count >= TRANSLATION_FRAGMENT_MIN)
    record_translation_fragment (run->start, run->start + run->count);
  else
    {
      ptrdiff_t byte = run->byte;
      for (ptrdiff_t i = 0; i < run->count; ++i)
        {
          ptrdiff_t pos = run->start + i;
          int width = run->scalar[i].width;
          if (run->scalar[i].resized)
            {
              Lisp_Object text = make_undo_text (pos, byte, pos + 1,
                                                 byte + width, NULL);
              record_insert (pos + 1, 1);
              record_delete (pos, text, false);
            }
          else
            record_scalar_change (pos, byte, width);
          byte += width;
        }
    }
  run->count = 0;
}

/* Walk the two frozen versions in scalar lockstep.  A width change
   shifts subsequent byte offsets, even when the total size is unchanged.
   Keep replace_range's undo order for those edits and skip shared runs.
   Batch translation excludes fontification and property callbacks.  */
void
record_translation_changes (Lisp_Object candidate, ptrdiff_t from, ptrdiff_t to)
{
  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;
  const struct emacs_rope *source = buffer_storage_rope (current_buffer);
  const struct emacs_rope *result = XSNAPSHOT (candidate)->rope;
  struct translation_undo_run run = {0};
  size_t offset = from - BEG_BYTE, output = offset, end = to - BEG_BYTE;
  while (offset < end)
    {
      size_t a, b;
      const unsigned char *old = emacs_rope_span (source, offset, &a);
      const unsigned char *mapped = emacs_rope_span (result, output, &b);
      a = min (a, end - offset);
      if (!a || !b)
        emacs_abort ();
      if (old == mapped)
        {
          if (run.count)
            flush_translation_undo (&run);
          size_t n = min (a, b);
          offset += n;
          output += n;
          continue;
        }
      size_t pos, i = 0, j = 0;
      if (!emacs_rope_character_at_byte (source, offset, &pos))
        emacs_abort ();
      for (; i < a && j < b; ++pos)
        {
          int width = BYTES_BY_CHAR_HEAD (old[i]);
          int size = BYTES_BY_CHAR_HEAD (mapped[j]);
          if (width != size || memcmp (old + i, mapped + j, width))
            {
              if (!run.count)
                {
                  run.start = BEG + pos;
                  run.byte = BEG_BYTE + offset + i;
                }
              if (run.count < TRANSLATION_FRAGMENT_MIN - 1)
                {
                  run.scalar[run.count].width = width;
                  run.scalar[run.count].resized = width != size;
                }
              ++run.count;
            }
          else if (run.count)
            flush_translation_undo (&run);
          i += width;
          j += size;
        }
      offset += i;
      output += j;
    }
  if (run.count)
    flush_translation_undo (&run);
}
#endif

/* Record that an unmodified buffer is about to be changed.
   Record the file modification date so that when undoing this entry
   we can tell whether it is obsolete because the file was saved again.  */

void
record_first_change (void)
{
  struct buffer *base_buffer = current_buffer;

  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return;

  if (base_buffer->base_buffer)
    base_buffer = base_buffer->base_buffer;

  bset_undo_list (current_buffer,
		  Fcons (Fcons (Qt, buffer_visited_file_modtime (base_buffer)),
			 BVAR (current_buffer, undo_list)));
}

/* Record a change in property PROP (whose old value was VAL)
   for LENGTH characters starting at position BEG in BUFFER.  */

void
record_property_change (ptrdiff_t beg, ptrdiff_t length,
			Lisp_Object prop, Lisp_Object value,
			Lisp_Object buffer)
{
  Lisp_Object lbeg, lend, entry;
  struct buffer *buf = XBUFFER (buffer);

  if (EQ (BVAR (buf, undo_list), Qt))
    return;

  prepare_record();

  if (MODIFF <= SAVE_MODIFF)
    record_first_change ();

  XSETINT (lbeg, beg);
  XSETINT (lend, beg + length);
  entry = Fcons (Qnil, Fcons (prop, Fcons (value, Fcons (lbeg, lend))));
  bset_undo_list (current_buffer,
		  Fcons (entry, BVAR (current_buffer, undo_list)));
}

DEFUN ("undo-boundary", Fundo_boundary, Sundo_boundary, 0, 0, 0,
       doc: /* Mark a boundary between units of undo.
An undo command will stop at this point,
but another undo command will undo to the previous boundary.  */)
  (void)
{
  check_buffer_writer ();
  Lisp_Object tem;
  if (EQ (BVAR (current_buffer, undo_list), Qt))
    return Qnil;
  tem = Fcar (BVAR (current_buffer, undo_list));
  if (!NILP (tem))
    {
      /* One way or another, cons nil onto the front of the undo list.  */
      if (!NILP (pending_boundary))
	{
	  /* If we have preallocated the cons cell to use here,
	     use that one.  */
	  XSETCDR (pending_boundary, BVAR (current_buffer, undo_list));
	  bset_undo_list (current_buffer, pending_boundary);
	  pending_boundary = Qnil;
	}
      else
	bset_undo_list (current_buffer,
			Fcons (Qnil, BVAR (current_buffer, undo_list)));
    }

  Fset (Qundo_auto__last_boundary_cause, Qexplicit);
  point_before_last_command_or_undo = PT;
  buffer_before_last_command_or_undo = current_buffer;

  return Qnil;
}

/* Charge logical payload size even when the text shares storage.
   Otherwise a long sequence of deletions could bypass the undo limits.  */
static intmax_t
undo_entry_size (Lisp_Object elt)
{
  intmax_t size = sizeof (struct Lisp_Cons);
  if (CONSP (elt))
    {
      size += sizeof (struct Lisp_Cons);
      Lisp_Object text = XCAR (elt);
      if (STRINGP (text))
        size += sizeof (struct Lisp_String) - 1 + SCHARS (text);
#ifdef EMACS_CORE
      else if (EQ (text, Qapply))
        {
          /* Count the fixed substitution record.  Bound the walk for
             arbitrary user-supplied (possibly circular) argument lists.  */
          Lisp_Object args = XCDR (elt);
          for (int i = 0; i < 9 && CONSP (args); ++i, args = XCDR (args))
            {
              size += sizeof (struct Lisp_Cons);
              Lisp_Object arg = XCAR (args);
              if (PSEUDOVECTORP (arg, PVEC_UNDO_FRAGMENT)
                  || PSEUDOVECTORP (arg, PVEC_SNAPSHOT))
                {
                  size += sizeof (struct Lisp_Snapshot) + XTEXT_STORAGE (arg)->bytes;
                  Lisp_Object runs = XTEXT_STORAGE (arg)->undo_runs;
                  if (!NILP (runs))
                    size += sizeof (union vectorlike_header) + ASIZE (runs) * sizeof (Lisp_Object);
                }
              else if (STRINGP (arg))
                size += sizeof (struct Lisp_String) - 1 + SBYTES (arg);
            }
        }
      else if (PSEUDOVECTORP (text, PVEC_SNAPSHOT)
               || PSEUDOVECTORP (text, PVEC_UNDO_FRAGMENT))
        {
          Lisp_Object runs = XTEXT_STORAGE (text)->undo_runs;
          size += sizeof (struct Lisp_Snapshot) + XTEXT_STORAGE (text)->bytes;
          if (!NILP (runs))
            size += (sizeof (union vectorlike_header)
                     + ASIZE (runs) * sizeof (Lisp_Object));
        }
#endif
    }
  return size;
}

/* At garbage collection time, make an undo list shorter at the end,
   returning the truncated list.  How this is done depends on the
   variables undo-limit, undo-strong-limit and undo-outer-limit.
   In some cases this works by calling undo-outer-limit-function.  */

void
truncate_undo_list (struct buffer *b)
{
  Lisp_Object list;
  Lisp_Object prev, next, last_boundary;
  intmax_t size_so_far = 0;

  /* Make sure that calling undo-outer-limit-function
     won't cause another GC.  */
  specpdl_ref count = inhibit_garbage_collection ();

  /* Make the buffer current to get its local values of variables such
     as undo_limit.  Also so that Vundo_outer_limit_function can
     tell which buffer to operate on.  */
  record_unwind_current_buffer ();
  set_buffer_internal (b);

  list = BVAR (b, undo_list);

  prev = Qnil;
  next = list;
  last_boundary = Qnil;

  /* If the first element is an undo boundary, skip past it.  */
  if (CONSP (next) && NILP (XCAR (next)))
    {
      /* Add in the space occupied by this element and its chain link.  */
      size_so_far += sizeof (struct Lisp_Cons);

      /* Advance to next element.  */
      prev = next;
      next = XCDR (next);
    }

  /* Always preserve at least the most recent undo record
     unless it is really horribly big.

     Skip, skip, skip the undo, skip, skip, skip the undo,
     Skip, skip, skip the undo, skip to the undo bound'ry.  */

  while (CONSP (next) && ! NILP (XCAR (next)))
    {
      Lisp_Object elt;
      elt = XCAR (next);

      /* Add in the space occupied by this element and its chain link.  */
      size_so_far += undo_entry_size (elt);

      /* Advance to next element.  */
      prev = next;
      next = XCDR (next);
    }

  /* If by the first boundary we have already passed undo_outer_limit,
     we're heading for memory full, so offer to clear out the list.  */
  intmax_t undo_outer_limit;
  if ((INTEGERP (Vundo_outer_limit)
       && (integer_to_intmax (Vundo_outer_limit, &undo_outer_limit)
	   ? undo_outer_limit < size_so_far
	   : NILP (Fnatnump (Vundo_outer_limit))))
      && !NILP (Vundo_outer_limit_function))
    {
      Lisp_Object tem;

      /* Normally the function this calls is undo-outer-limit-truncate.  */
      tem = calln (Vundo_outer_limit_function, make_int (size_so_far));
      if (! NILP (tem))
	{
	  /* The function is responsible for making
	     any desired changes in buffer-undo-list.  */
	  unbind_to (count, Qnil);
	  return;
	}
    }

  if (CONSP (next))
    last_boundary = prev;

  /* Keep additional undo data, if it fits in the limits.  */
  while (CONSP (next))
    {
      Lisp_Object elt;
      elt = XCAR (next);

      /* When we get to a boundary, decide whether to truncate
	 either before or after it.  The lower threshold, undo_limit,
	 tells us to truncate after it.  If its size pushes past
	 the higher threshold undo_strong_limit, we truncate before it.  */
      if (NILP (elt))
	{
	  if (size_so_far > undo_strong_limit)
	    break;
	  last_boundary = prev;
	  if (size_so_far > undo_limit)
	    break;
	}

      /* Add in the space occupied by this element and its chain link.  */
      size_so_far += undo_entry_size (elt);

      /* Advance to next element.  */
      prev = next;
      next = XCDR (next);
    }

  /* If we scanned the whole list, it is short enough; don't change it.  */
  if (NILP (next))
    ;
  /* Truncate at the boundary where we decided to truncate.  */
  else if (!NILP (last_boundary))
    XSETCDR (last_boundary, Qnil);
  /* There's nothing we decided to keep, so clear it out.  */
  else
    bset_undo_list (b, Qnil);

  unbind_to (count, Qnil);
}


void
syms_of_undo (void)
{
  DEFSYM (Qinhibit_read_only, "inhibit-read-only");
  DEFSYM (Qundo_auto__last_boundary_cause, "undo-auto--last-boundary-cause");
  DEFSYM (Qexplicit, "explicit");

  /* Marker for function call undo list elements.  */
  DEFSYM (Qapply, "apply");
  DEFSYM (Qtranspose_regions, "transpose-regions");
  DEFSYM (Qsubst_char_in_region, "subst-char-in-region");
  DEFSYM (Qinternal__undo_replacement, "internal--undo-replacement");
  DEFSYM (Qinternal__undo_translation, "internal--undo-translation");

  pending_boundary = Qnil;
  staticpro (&pending_boundary);

  defsubr (&Sundo_boundary);

  DEFVAR_INT ("undo-limit", undo_limit,
	      doc: /* Keep no more undo information once it exceeds this size.
This limit is applied when garbage collection happens.
When a previous command increases the total undo list size past this
value, the earlier commands that came before it are forgotten.

The size is counted as the number of bytes occupied,
which includes both saved text and other data.  */);
  undo_limit = 160000;

  DEFVAR_INT ("undo-strong-limit", undo_strong_limit,
	      doc: /* Don't keep more than this much size of undo information.
This limit is applied when garbage collection happens.
When a previous command increases the total undo list size past this
value, that command and the earlier commands that came before it are forgotten.
However, the most recent buffer-modifying command's undo info
is never discarded for this reason.

The size is counted as the number of bytes occupied,
which includes both saved text and other data.  */);
  undo_strong_limit = 240000;

  DEFVAR_LISP ("undo-outer-limit", Vundo_outer_limit,
	      doc: /* Outer limit on size of undo information for one command.
At garbage collection time, if the current command has produced
more than this much undo information, it discards the info and displays
a warning.  This is a last-ditch limit to prevent memory overflow.

The size is counted as the number of bytes occupied, which includes
both saved text and other data.  A value of nil means no limit.  In
this case, accumulating one huge undo entry could make Emacs crash as
a result of memory overflow.

In fact, this calls the function which is the value of
`undo-outer-limit-function' with one argument, the size.
The text above describes the behavior of the function
that variable usually specifies.  */);
  Vundo_outer_limit = make_fixnum (24000000);

  DEFVAR_LISP ("undo-outer-limit-function", Vundo_outer_limit_function,
	       doc: /* Function to call when an undo list exceeds `undo-outer-limit'.
This function is called with one argument, the current undo list size
for the most recent command (since the last undo boundary).
If the function returns t, that means truncation has been fully handled.
If it returns nil, the other forms of truncation are done.

Garbage collection is inhibited around the call to this function,
so it must make sure not to do a lot of consing.  */);
  Vundo_outer_limit_function = Qnil;

  DEFVAR_BOOL ("undo-inhibit-record-point", undo_inhibit_record_point,
	       doc: /* Non-nil means do not record `point' in `buffer-undo-list'.  */);
  undo_inhibit_record_point = false;
}
