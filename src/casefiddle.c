/* -*- coding: utf-8 -*- */
/* GNU Emacs case conversion functions.

Copyright (C) 1985, 1994, 1997-1999, 2001-2026 Free Software Foundation,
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
#include <stdlib.h>

#include "lisp.h"
#include "character.h"
#include "buffer.h"
#include "commands.h"
#include "syntax.h"
#include "composite.h"
#include "core/snapshot.h"
#include "keymap.h"
#ifdef EMACS_CORE
# include "snapshot-history.h"
# include "text-reader.h"
# include "intervals.h"
#endif

#ifdef HAVE_TREE_SITTER
#include "treesit.h"
#endif

enum case_action {CASE_UP, CASE_DOWN, CASE_CAPITALIZE, CASE_CAPITALIZE_UP};

/* State for casing individual characters.  */
struct casing_context
{
  /* A char-table with title-case character mappings or nil.  Non-nil implies
     flag is CASE_CAPITALIZE or CASE_CAPITALIZE_UP.  */
  Lisp_Object titlecase_char_table;

  /* The unconditional special-casing Unicode property char tables for upper
     casing, lower casing and title casing respectively.  */
  Lisp_Object specialcase_char_tables[3];

  /* User-requested action.  */
  enum case_action flag;

  /* If true, the function operates on a buffer as opposed to a string
     or character.  When run on a buffer, syntax_prefix_flag_p is
     taken into account when determining whether the context is within
     a word.  */
  bool inbuffer;

  /* Whether the context is within a word.  */
  bool inword;

  /* What the last operation was.  */
  bool downcase_last;
};

/* Initialize CTX structure for casing characters.  */
static void
prepare_casing_context (struct casing_context *ctx,
			enum case_action flag, bool inbuffer)
{
  ctx->flag = flag;
  ctx->inbuffer = inbuffer;
  ctx->inword = false;
  ctx->titlecase_char_table
    = (flag < CASE_CAPITALIZE ? Qnil
       : uniprop_table (Qtitlecase));
  ctx->specialcase_char_tables[CASE_UP]
    = (flag == CASE_DOWN ? Qnil
       : uniprop_table (Qspecial_uppercase));
  ctx->specialcase_char_tables[CASE_DOWN]
    = (flag == CASE_UP ? Qnil
       : uniprop_table (Qspecial_lowercase));
  ctx->specialcase_char_tables[CASE_CAPITALIZE]
    = (flag < CASE_CAPITALIZE ? Qnil
       : uniprop_table (Qspecial_titlecase));

  /* If the case table is flagged as modified, rescan it.  */
  if (NILP (XCHAR_TABLE (BVAR (current_buffer, downcase_table))->extras[1]))
    Fset_case_table (BVAR (current_buffer, downcase_table));

  if (inbuffer && flag >= CASE_CAPITALIZE)
    SETUP_BUFFER_SYNTAX_TABLE ();	/* For syntax_prefix_flag_p.  */
}

static bool
case_ch_is_word (enum syntaxcode syntax)
{
  return syntax == Sword || (case_symbols_as_words && syntax == Ssymbol);
}

struct casing_str_buf
{
  unsigned char data[max (6, MAX_MULTIBYTE_LENGTH)];
  unsigned char len_chars;
  unsigned char len_bytes;
};

/* Based on CTX, case character CH.  If BUF is NULL, return cased character.
   Otherwise, if BUF is non-NULL, save result in it and return whether the
   character has been changed.

   Since meaning of return value depends on arguments, it’s more convenient to
   use case_single_character or case_character instead.  */
static int
case_character_impl (struct casing_str_buf *buf,
		     struct casing_context *ctx, int ch)
{
  enum case_action flag;
  Lisp_Object prop;
  int cased;

  /* Update inword state */
  bool was_inword = ctx->inword;
  ctx->inword = case_ch_is_word (SYNTAX (ch)) &&
    (!ctx->inbuffer || was_inword || !syntax_prefix_flag_p (ch));

  /* Normalize flag so its one of CASE_UP, CASE_DOWN or CASE_CAPITALIZE.  */
  if (ctx->flag == CASE_CAPITALIZE)
    flag = ctx->flag - was_inword;
  else if (ctx->flag != CASE_CAPITALIZE_UP)
    flag = ctx->flag;
  else if (!was_inword)
    flag = CASE_CAPITALIZE;
  else
    {
      cased = ch;
      goto done;
    }

  /* Look through the special casing entries.  */
  if (buf && !NILP (ctx->specialcase_char_tables[flag]))
    {
      prop = CHAR_TABLE_REF (ctx->specialcase_char_tables[flag], ch);
      if (STRINGP (prop))
        {
          struct Lisp_String *str = XSTRING (prop);
          if (STRING_BYTES (str) <= sizeof buf->data)
	    {
	      buf->len_chars = str->u.s.size;
	      buf->len_bytes = STRING_BYTES (str);
	      memcpy (buf->data, str->u.s.data, buf->len_bytes);
	      return 1;
	    }
        }
    }

  /* Handle simple, one-to-one case.  */
  if (flag == CASE_DOWN)
    {
      cased = downcase (ch);
      ctx->downcase_last = true;
    }
  else
    {
      bool cased_is_set = false;
      ctx->downcase_last = false;
      if (!NILP (ctx->titlecase_char_table))
	{
	  prop = CHAR_TABLE_REF (ctx->titlecase_char_table, ch);
	  if (CHARACTERP (prop))
	    {
	      cased = XFIXNAT (prop);
	      cased_is_set = true;
	    }
	}
      if (!cased_is_set)
	cased = upcase (ch);
    }

  /* And we’re done.  */
 done:
  if (!buf)
    return cased;
  buf->len_chars = 1;
  buf->len_bytes = CHAR_STRING (cased, buf->data);
  return cased != ch;
}

/* In Greek, lower case sigma has two forms: one when used in the middle and one
   when used at the end of a word.  Below is to help handle those cases when
   casing.

   The rule does not conflict with any other casing rules so while it is
   a conditional one, it is independent of language.  */

enum { GREEK_CAPITAL_LETTER_SIGMA = 0x03A3 }; /* Σ */
enum { GREEK_SMALL_LETTER_FINAL_SIGMA = 0x03C2 }; /* ς */

/* Based on CTX, case character CH accordingly.  Update CTX as necessary.
   Return cased character.

   Special casing rules (such as upcase(ﬁ) = FI) are not handled.  For
   characters whose casing results in multiple code points, the character is
   returned unchanged.  */
static inline int
case_single_character (struct casing_context *ctx, int ch)
{
  return case_character_impl (NULL, ctx, ch);
}

/* Save in BUF result of casing character CH.  Return whether casing changed the
   character.

   If not-NULL, NEXT points to the next character in the cased string.  If NULL,
   it is assumed current character is the last one being cased.  This is used to
   apply some rules which depend on proceeding state.

   This is like case_single_character but also handles one-to-many casing
   rules.  */
static bool
case_character (struct casing_str_buf *buf, struct casing_context *ctx,
		int ch, const unsigned char *next)
{
  bool was_inword = ctx->inword;
  bool changed = case_character_impl (buf, ctx, ch);

  /* If we have just down-cased a capital sigma and the next character no longer
     has a word syntax (i.e. current character is end of word), use final
     sigma.  */
  if (was_inword && ch == GREEK_CAPITAL_LETTER_SIGMA && changed
      && (!next || !case_ch_is_word (SYNTAX (STRING_CHAR (next)))))
    {
      buf->len_bytes = CHAR_STRING (GREEK_SMALL_LETTER_FINAL_SIGMA, buf->data);
      buf->len_chars = 1;
    }

  return changed;
}

/* If C is not ASCII, make it unibyte. */
static inline int
make_char_unibyte (int c)
{
  return ASCII_CHAR_P (c) ? c : CHAR_TO_BYTE8 (c);
}

static Lisp_Object
do_casify_natnum (struct casing_context *ctx, Lisp_Object obj)
{
  int flagbits = (CHAR_ALT | CHAR_SUPER | CHAR_HYPER
		  | CHAR_SHIFT | CHAR_CTL | CHAR_META);
  int ch = XFIXNAT (obj);

  /* If the character has higher bits set above the flags, return it unchanged.
     It is not a real character.  */
  if (! (0 <= ch && ch <= flagbits))
    return obj;

  int flags = ch & flagbits;
  ch = ch & ~flagbits;

  /* FIXME: Even if enable-multibyte-characters is nil, we may manipulate
     multibyte chars.  This means we have a bug for latin-1 chars since when we
     receive an int 128-255 we can't tell whether it's an eight-bit byte or
     a latin-1 char.  */
  bool multibyte = (ch >= 256
		    || !NILP (BVAR (current_buffer,
				    enable_multibyte_characters)));
  if (! multibyte)
    ch = make_char_multibyte (ch);
  int cased = case_single_character (ctx, ch);
  if (cased == ch)
    return obj;

  if (! multibyte)
    cased = make_char_unibyte (cased);
  return make_fixed_natnum (cased | flags);
}

static Lisp_Object
do_casify_multibyte_string (struct casing_context *ctx, Lisp_Object obj)
{
  /* Verify that ‘data’ is the first member of struct casing_str_buf
     so that when casting char * to struct casing_str_buf *, the
     representation of the character is at the beginning of the
     buffer.  This is why we don’t need a separate struct
     casing_str_buf object, and can write directly to the destination.  */
  static_assert (offsetof (struct casing_str_buf, data) == 0);

  ptrdiff_t size = SCHARS (obj), n;
  USE_SAFE_ALLOCA;
  if (ckd_mul (&n, size, MAX_MULTIBYTE_LENGTH)
      || ckd_add (&n, n, sizeof (struct casing_str_buf)))
    n = PTRDIFF_MAX;
  unsigned char *dst = SAFE_ALLOCA (n);
  unsigned char *dst_end = dst + n;
  unsigned char *o = dst;

  const unsigned char *src = SDATA (obj);

  for (n = 0; size; --size)
    {
      if (dst_end - o < sizeof (struct casing_str_buf))
	string_overflow ();
      int ch = string_char_advance (&src);
      case_character ((struct casing_str_buf *) o, ctx, ch,
		      size > 1 ? src : NULL);
      n += ((struct casing_str_buf *) o)->len_chars;
      o += ((struct casing_str_buf *) o)->len_bytes;
    }
  eassert (o <= dst_end);
  obj = make_multibyte_string ((char *) dst, n, o - dst);
  SAFE_FREE ();
  return obj;
}

static int
ascii_casify_character (bool downcase, int c)
{
  Lisp_Object cased = CHAR_TABLE_REF (downcase?
				      uniprop_table (Qlowercase) :
				      uniprop_table (Quppercase),
				      c);
  return FIXNATP (cased) ? XFIXNAT (cased) : c;
}

static Lisp_Object
do_casify_unibyte_string (struct casing_context *ctx, Lisp_Object obj)
{
  ptrdiff_t i, size = SCHARS (obj);
  int ch, cased;

  obj = Fcopy_sequence (obj);
  for (i = 0; i < size; i++)
    {
      ch = make_char_multibyte (SREF (obj, i));
      cased = case_single_character (ctx, ch);
      if (ch == cased)
	continue;
      /* If down/upcasing changed an ASCII character into a non-ASCII
	 character (this can happen in some locales, like the Turkish
	 "I"), downcase using the ASCII char table.  */
      if (ASCII_CHAR_P (ch) && !SINGLE_BYTE_CHAR_P (cased))
	cased = ascii_casify_character (ctx->downcase_last, ch);
      SSET (obj, i, make_char_unibyte (cased));
    }
  return obj;
}

static Lisp_Object
casify_object (enum case_action flag, Lisp_Object obj)
{
  struct casing_context ctx;
  prepare_casing_context (&ctx, flag, false);

  if (FIXNATP (obj))
    return do_casify_natnum (&ctx, obj);
  else if (!STRINGP (obj))
    wrong_type_argument (Qchar_or_string_p, obj);
  else if (!SCHARS (obj))
    return obj;
  else if (STRING_MULTIBYTE (obj))
    return do_casify_multibyte_string (&ctx, obj);
  else
    return do_casify_unibyte_string (&ctx, obj);
}

DEFUN ("upcase", Fupcase, Supcase, 1, 1, 0,
       doc: /* Convert argument to upper case and return that.
The argument may be a character or string.  The result has the same
type.  (See `downcase' for further details about the type.)

The argument object is not altered--the value is a copy.  If argument
is a character, characters which map to multiple code points when
cased, e.g. ﬁ, are returned unchanged.

See also `capitalize', `downcase' and `upcase-initials'.  */)
  (Lisp_Object obj)
{
  return casify_object (CASE_UP, obj);
}

DEFUN ("downcase", Fdowncase, Sdowncase, 1, 1, 0,
       doc: /* Convert argument to lower case and return that.
The argument may be a character or string.  The result has the same type,
including the multibyteness of the string.

This means that if this function is called with a unibyte string
argument, and downcasing it would turn it into a multibyte string
(according to the current locale), the downcasing is done using ASCII
\"C\" rules instead.  To accurately downcase according to the current
locale, the string must be converted into multibyte first.

The argument object is not altered--the value is a copy.  */)
  (Lisp_Object obj)
{
  return casify_object (CASE_DOWN, obj);
}

DEFUN ("capitalize", Fcapitalize, Scapitalize, 1, 1, 0,
       doc: /* Convert argument to capitalized form and return that.
This means that each word's first character is converted to either
title case or upper case, and the rest to lower case.

The argument may be a character or string.  The result has the same
type.  (See `downcase' for further details about the type.)

The argument object is not altered--the value is a copy.  If argument
is a character, characters which map to multiple code points when
cased, e.g. ﬁ, are returned unchanged.  */)
  (Lisp_Object obj)
{
  return casify_object (CASE_CAPITALIZE, obj);
}

/* Like Fcapitalize but change only the initials.  */

DEFUN ("upcase-initials", Fupcase_initials, Supcase_initials, 1, 1, 0,
       doc: /* Convert the initial of each word in the argument to upper case.
This means that each word's first character is converted to either
title case or upper case, and the rest are left unchanged.

The argument may be a character or string.  The result has the same
type.  (See `downcase' for further details about the type.)

The argument object is not altered--the value is a copy.  If argument
is a character, characters which map to multiple code points when
cased, e.g. ﬁ, are returned unchanged.  */)
  (Lisp_Object obj)
{
  return casify_object (CASE_CAPITALIZE_UP, obj);
}

/* Based on CTX, case region in a unibyte buffer from *STARTP to *ENDP.

   Save first and last positions that has changed in *STARTP and *ENDP
   respectively.  If no characters were changed, save -1 to *STARTP and leave
   *ENDP unspecified.

   Always return 0.  This is so that interface of this function is the same as
   do_casify_multibyte_region.  */
static ptrdiff_t
do_casify_unibyte_region (struct casing_context *ctx,
			  ptrdiff_t *startp, ptrdiff_t *endp)
{
  ptrdiff_t first = -1, last = -1;  /* Position of first and last changes.  */
  ptrdiff_t end = *endp;

  /* The only state carried between single-byte conversions is whether
     the preceding character was in a word.  Derive both transitions
     from this buffer's tables once per large selection.  */
  struct emacs_byte_step table[512];
#ifdef EMACS_CORE
  struct Lisp_Snapshot *next = begin_splice_edit ();
#endif
  bool use_table = end - *startp >= 2048;
#ifdef EMACS_CORE
  use_table |= next != NULL;
#endif
  bool contextual = ctx->flag >= CASE_CAPITALIZE;
  if (use_table)
    for (int state = 0; state <= contextual; ++state)
      for (int byte = 0; byte < 256; ++byte)
        {
          struct casing_context copy = *ctx;
          copy.inword = state;
          int ch = make_char_multibyte (byte);
          int cased = case_single_character (&copy, ch);
          table[state * 256 + byte] = (struct emacs_byte_step) {
            make_char_unibyte (cased), contextual && copy.inword, cased != ch
          };
        }

#ifdef EMACS_CORE
  if (next)
    {
      struct emacs_byte_changes changes;
      size_t allocated;
      next->rope = emacs_rope_binary_map (buffer_binary_rope (current_buffer),
                                          *startp - BEG, end - BEG, table,
                                          contextual, &changes, &allocated);
      if (!next->rope)
        {
          if (allocated == SIZE_MAX)
            memory_full (end - *startp);
          emacs_abort ();
        }
      Lisp_Object candidate = detached_snapshot (next, allocated);
      note_prepared_change (*startp);
      publish_buffer_splice (candidate);
      *startp = changes.count ? BEG + (ptrdiff_t) changes.first : -1;
      *endp = BEG + changes.after;
      return 0;
    }
#endif
  prepare_unindexed_write ();
  note_prepared_change (*startp);
  unsigned char block[1024];
  for (ptrdiff_t pos = *startp; pos < end; )
    {
      ptrdiff_t n = min (end - pos, (ptrdiff_t) sizeof block);
      buffer_copy_bytes (current_buffer, pos, pos + n, block);
      ptrdiff_t begin = n, stop = 0;
      for (ptrdiff_t i = 0; i < n; ++i)
        {
          if (use_table)
            {
              struct emacs_byte_step step = table[ctx->inword * 256 + block[i]];
              ctx->inword = step.inword;
              if (!step.changed)
                continue;
              block[i] = step.byte;
            }
          else
            {
              int ch = make_char_multibyte (block[i]);
              int cased = case_single_character (ctx, ch);
              if (ch == cased)
                continue;
              block[i] = make_char_unibyte (cased);
            }
          begin = min (begin, i);
          stop = i + 1;
        }
      if (stop)
        {
          overwrite_unindexed_bytes (pos + begin, block + begin, stop - begin);
          if (first < 0)
            first = pos + begin;
          last = pos + stop;
        }
      pos += n;
    }

  if (first >= 0)
    note_in_place_change (first);
  *startp = first;
  *endp = last;
  return 0;
}

/* Fontifiers may observe the initial selection or invalidate it.  */
static void
record_case_input (ptrdiff_t start, ptrdiff_t end)
{
  struct buffer *target = current_buffer;
  modiff_count version = CHARS_MODIFF;
  Lisp_Object text = make_undo_text (start, CHAR_TO_BYTE (start), end,
                                     CHAR_TO_BYTE (end), NULL);
  if (target != current_buffer || version != CHARS_MODIFF
      || start < BEGV || end > ZV)
    error ("Case conversion target changed during undo recording");
  record_delete (start, text, false);
}

#ifdef EMACS_CORE
/* Avoid one allocation per word on large prose selections.  Retain
   exact runs on sparse input, then split only at large gaps.  */
enum { CASE_EXACT_RUNS = 64, CASE_UNDO_GAP = 4096 };
struct case_span { ptrdiff_t start, end, extra; };
struct case_growth { ptrdiff_t pos, delta; };

struct case_run
{
  struct casing_context ctx;
  unsigned char *scratch;
  ptrdiff_t pos, point, first, last, extra;
  struct case_span *spans;
  ptrdiff_t count, expansions;
  struct case_growth *growth;
  bool resized, use_ascii;
  unsigned char ascii[128];
  bool ascii_word[128];
};

/* Derive the fast alphabet from this buffer on every large conversion.
   A prefix character may carry an earlier word state through to sigma.
   Leave those characters and all non-ASCII results to case_character.  */
static void
prepare_ascii_case (struct case_run *run)
{
  struct casing_context ctx = run->ctx;
  for (int c = 0; c < 128; ++c)
    {
      struct casing_str_buf buf;
      ctx.inword = false;
      case_character (&buf, &ctx, c, NULL);
      run->ascii_word[c] = ctx.inword;
      run->ascii[c] = (buf.len_chars == 1 && buf.len_bytes == 1
                       && !syntax_prefix_flag_p (c)) ? buf.data[0] : 128;
    }
  run->use_ascii = true;
}

/* FIRST and STOP are in output coordinates.  Undo stores the original
   range, so subtract the growth preceding this run.  */
static inline void
note_case_run (struct case_run *run, ptrdiff_t first, ptrdiff_t stop,
               ptrdiff_t growth)
{
  if (run->spans)
    {
      ptrdiff_t gap = first - run->last;
      if (!run->count || gap >= CASE_UNDO_GAP
          || (gap && run->count < CASE_EXACT_RUNS))
        run->spans[run->count++] = (struct case_span) {
          .start = first - run->extra
        };
      struct case_span *span = &run->spans[run->count - 1];
      span->end = stop - run->extra - growth;
      span->extra += growth;
      run->extra += growth;
    }
  if (growth)
    {
      if (run->expansions < CASE_EXACT_RUNS)
        run->growth[run->expansions] = (struct case_growth) {first, growth};
      ++run->expansions;
    }
  if (run->first < 0)
    run->first = first;
  run->last = stop;
}

static void
note_ascii_changes (struct case_run *run, uint64_t changes)
{
  ptrdiff_t stop = run->pos + 64 - stdc_leading_zeros (changes);
  while (changes)
    {
      int start = stdc_trailing_zeros (changes);
      /* Once the exact budget runs out, all gaps inside one block
         are shorter than the threshold for starting another span.  */
      if (!run->spans || run->count >= CASE_EXACT_RUNS)
        {
          note_case_run (run, run->pos + start, stop, 0);
          break;
        }
      int end = start + stdc_trailing_zeros (~(changes >> start));
      note_case_run (run, run->pos + start, run->pos + end, 0);
      if (end == 64)
        break;
      changes &= UINT64_MAX << end;
    }
}

/* No allocation or Lisp callbacks here.  Carry word state across runs
   and use the next leaf for the final-sigma lookahead.  */
static struct emacs_utf8_chunk
map_case_run (void *data, struct emacs_utf8_chunk input,
              const unsigned char *next)
{
  struct case_run *run = data;
  const unsigned char *src = input.data, *pending = src;
  const unsigned char *limit = src + input.size;
  unsigned char *out = run->scratch;
  const unsigned char *retry = run->use_ascii ? src : limit;
  while (src < limit)
    {
      if (src >= retry && limit - src >= 64)
        {
          uint64_t changes;
          if (emacs_ascii_map64 (src, run->ascii, out + (src - pending), &changes))
            {
              if (changes)
                {
                  note_ascii_changes (run, changes);
                  if (pending < src)
                    memcpy (out, pending, src - pending);
                  out += src - pending + 64;
                  pending = src + 64;
                }
              run->ctx.inword = run->ascii_word[src[63]];
              run->pos += 64;
              src += 64;
              continue;
            }
          /* A rejected block may contain multibyte scalars.  Retry
             only at a character boundary beyond the attempted block.  */
          retry = src + 64;
        }
      const unsigned char *before = src;
      struct casing_str_buf buf;
      if (run->use_ascii && *src < 128 && run->ascii[*src] < 128)
        {
          /* Mixed blocks still benefit from the buffer's ASCII table.  */
          unsigned char ch = *src++;
          run->ctx.inword = run->ascii_word[ch];
          if (run->ascii[ch] == ch)
            {
              ++run->pos;
              continue;
            }
          buf.data[0] = run->ascii[ch];
          buf.len_chars = buf.len_bytes = 1;
        }
      else
        {
          int ch = string_char_advance (&src);
          if (!case_character (&buf, &run->ctx, ch, src < limit ? src : next))
            {
              ++run->pos;
              continue;
            }
        }
      /* A nonstandard case table may request a deletion.  The legacy
         writer handles the individual adjustments for that case.  */
      if (!buf.len_chars)
        return (struct emacs_utf8_chunk) {NULL, 1};
      note_case_run (run, run->pos, run->pos + buf.len_chars, buf.len_chars - 1);
      if (run->point > run->pos)
        run->point += (ptrdiff_t) buf.len_chars - 1;
      run->resized |= buf.len_chars != 1 || buf.len_bytes != src - before;
      run->pos += buf.len_chars;
      if (pending < before)
        {
          memcpy (out, pending, before - pending);
          out += before - pending;
        }
      memcpy (out, buf.data, buf.len_bytes);
      out += buf.len_bytes;
      pending = src;
    }
  if (pending == input.data)
    return input;
  memcpy (out, pending, limit - pending);
  return (struct emacs_utf8_chunk) {run->scratch, out - run->scratch + (limit - pending)};
}

static int
compare_case_markers (const void *a, const void *b)
{
  ptrdiff_t x = emacs_marker_at ((*(struct emacs_marker *const *) a))->charpos;
  ptrdiff_t y = emacs_marker_at ((*(struct emacs_marker *const *) b))->charpos;
  return (x > y) - (x < y);
}

/* Map all original boundaries through expansions.  The active view
   already moved during publication.  Sparse expansions have a bounded
   log of output positions.  Only dense changes revisit pinned input.  */
static void
expand_case_metadata (struct casing_context *ctx, struct text_reader *input,
                      ptrdiff_t pos, ptrdiff_t byte, ptrdiff_t end,
                      ptrdiff_t total, const struct case_run *run)
{
  USE_SAFE_ALLOCA;
  struct emacs_marker **marks = NULL;
  ptrdiff_t count = 0, index = 0;
  ptrdiff_t capacity = 0;
  for (struct emacs_marker *m = BUF_MARKERS (current_buffer); m; m = m->next)
    if (!emacs_marker_active (m, &current_buffer->view)
        && emacs_marker_at (m)->charpos > pos)
      ++capacity;
  if (capacity)
    {
      SAFE_NALLOCA (marks, 1, capacity);
      for (struct emacs_marker *m = BUF_MARKERS (current_buffer); m; m = m->next)
        if (!emacs_marker_active (m, &current_buffer->view)
            && emacs_marker_at (m)->charpos > pos)
          marks[count++] = m;
      qsort (marks, count, sizeof *marks, compare_case_markers);
    }
  const struct emacs_rope *root = buffer_storage_rope (current_buffer);
  ptrdiff_t added = 0, expansion = 0;
  bool properties = buffer_intervals (current_buffer) != NULL;
  bool overlays = buffer_has_overlays () || current_buffer->indirections;
  while (index < count || ((properties || overlays) && added < total))
    {
      /* Jump to the next expansion in source coordinates before
         relocating the markers which precede it.  */
      if (run->expansions <= CASE_EXACT_RUNS && expansion < run->expansions)
        pos = run->growth[expansion].pos - added;
      if (index < count && (emacs_marker_at (marks[index])->charpos <= pos || added == total
                            || (!properties && !overlays && emacs_marker_at (marks[index])->charpos >= end)))
        {
          struct emacs_marker *m = marks[index++];
          emacs_marker_at (m)->charpos += emacs_marker_at (m)->charpos >= end ? total : added;
          size_t offset;
          if (!emacs_rope_byte_offset (root, emacs_marker_at (m)->charpos - BEG, &offset))
            emacs_abort ();
          emacs_marker_at (m)->bytepos = BEG_BYTE + offset;
          continue;
        }
      eassert (pos < end);
      ptrdiff_t delta;
      if (run->expansions <= CASE_EXACT_RUNS)
        {
          eassert (expansion < run->expansions);
          delta = run->growth[expansion++].delta;
          ++pos;
        }
      else
        {
          struct casing_str_buf buf;
          int ch = text_reader_next (input, &pos, &byte);
          const unsigned char *next = pos < end ? text_reader_at (input, byte) : NULL;
          if (!case_character (&buf, ctx, ch, next) || buf.len_chars <= 1)
            continue;
          delta = buf.len_chars - 1;
        }
      if (properties)
        offset_intervals (current_buffer, pos - 1 + added, delta);
      if (overlays)
        adjust_overlays_for_insert (pos + added, delta, true);
      added += delta;
    }
  SAFE_FREE ();
}

static bool
casify_rope (struct casing_context *ctx, ptrdiff_t *start, ptrdiff_t *end,
             ptrdiff_t *added, bool whole_undo)
{
  struct Lisp_Snapshot *next = begin_in_place_edit (false);
  if (!next)
    return false;
  USE_SAFE_ALLOCA;
  size_t capacity = min (*end - *start, EMACS_ROPE_BLOCK_BYTES);
  struct case_growth growth[CASE_EXACT_RUNS];
  struct case_run run = {
    .growth = growth,
    .ctx = *ctx, .pos = *start, .point = PT, .first = -1,
    .scratch = SAFE_ALLOCA (capacity * sizeof ((struct casing_str_buf *) 0)->data)
  };
  if (ctx->flag < CASE_CAPITALIZE && capacity >= 2048)
    prepare_ascii_case (&run);
  /* The mapper cannot allocate or call Lisp.  Every span beyond the
     initial set requires a distinct gap of at least CASE_UNDO_GAP.  */
  if (!whole_undo && !EQ (BVAR (current_buffer, undo_list), Qt))
    SAFE_NALLOCA (run.spans, 1, CASE_EXACT_RUNS + (*end - *start) / CASE_UNDO_GAP);
  const struct emacs_rope *source = buffer_storage_rope (current_buffer);
  size_t allocated;
  next->rope = (private_edit_allowed () ? emacs_rope_storage_map : emacs_rope_map)
    (source, *start - BEG, *end - BEG, map_case_run, &run, &allocated);
  if (!next->rope)
    {
      SAFE_FREE ();
      if (allocated == SIZE_MAX)
        memory_full (Z_BYTE - BEG_BYTE);
      return false;
    }
  *added = run.pos - *end;
  specpdl_ref refs = SPECPDL_INDEX ();
  Lisp_Object owner = Qnil, candidate = detached_snapshot (next, allocated);
  record_gc_roots (&candidate, 1);
  if (run.spans)
    {
      /* Use original coordinates.  Undo the leftmost expansion first
         so each later span is back at its original position by then.
         Preserve the usual record order for one-to-one mappings.  */
      for (ptrdiff_t i = 0; i < run.count; ++i)
        {
          struct case_span span = run.spans[*added ? run.count - 1 - i : i];
          if (span.extra)
            {
              Lisp_Object text = make_undo_text (span.start, CHAR_TO_BYTE (span.start),
                                                 span.end, CHAR_TO_BYTE (span.end), NULL);
              record_undo_replacement (span.start, span.end - span.start + span.extra,
                                       text);
            }
          else
            record_translation_fragment (span.start, span.end);
        }
    }
  if (run.resized)
    {
      struct text_reader input = storage_reader_for (current_buffer);
      bool metadata = *added && (buffer_intervals (current_buffer)
                                 || BUF_MARKERS (current_buffer)
                                 || buffer_has_overlays () || current_buffer->indirections);
      if (metadata && run.expansions > CASE_EXACT_RUNS)
        text_reader_pin (&input, &owner);
      ptrdiff_t begin = CHAR_TO_BYTE (*start);
      ptrdiff_t stop = run.last - *added;
      ptrdiff_t from = CHAR_TO_BYTE (run.first), to = CHAR_TO_BYTE (stop);
      ptrdiff_t bytes = next->bytes - ((Z_BYTE - BEG_BYTE) - (to - from));
      replace_mapped_range (run.first, from, stop, to, NULL, run.last - run.first,
                            bytes, candidate, run.point, MAPPED_UNDO_CALLER);
      if (metadata)
        expand_case_metadata (ctx, &input, *start, begin, *end, *added, &run);
    }
  else
    {
      note_prepared_change (*start);
      publish_buffer_splice (candidate);
    }
  unbind_to (refs, Qnil);
  SAFE_FREE ();
  *start = run.first;
  *end = run.last;
  return true;
}
#endif

/* Based on CTX, case region in a multibyte buffer from *STARTP to *ENDP.

   Return number of added characters (may be negative if more characters were
   deleted then inserted), save first and last positions that has changed in
   *STARTP and *ENDP respectively.  If no characters were changed, return 0,
   save -1 to *STARTP and leave *ENDP unspecified.  */
static ptrdiff_t
do_casify_multibyte_region (struct casing_context *ctx,
			    ptrdiff_t *startp, ptrdiff_t *endp)
{
  ptrdiff_t first = -1, last = -1;  /* Position of first and last changes.  */
  ptrdiff_t pos = *startp, pos_byte = CHAR_TO_BYTE (pos), size = *endp - pos;
  ptrdiff_t opoint = PT, added = 0;

  for (; size; --size)
    {
      int len;
      int ch = string_char_and_length (buffer_read_at (current_buffer, pos_byte),
                                      &len);
      const unsigned char *next = size > 1
        ? buffer_read_at (current_buffer, pos_byte + len) : NULL;
      struct casing_str_buf buf;
      if (!case_character (&buf, ctx, ch, next))
	{
	  pos_byte += len;
	  ++pos;
	  continue;
	}

      last = pos + buf.len_chars;
      if (first < 0)
	first = pos;

      if (buf.len_chars == 1 && buf.len_bytes == len)
	overwrite_unindexed_bytes (pos_byte, buf.data, len);
      else
	{
	  /* Replace one character with the other(s), keeping text
	     properties the same.  */
          replace_mapped_range (pos, pos_byte, pos + 1, pos_byte + len,
                                (const char *) buf.data, buf.len_chars,
                                buf.len_bytes, Qnil, 0, MAPPED_UNDO_CALLER);
	  added += (ptrdiff_t) buf.len_chars - 1;
	  if (opoint > pos)
	    opoint += (ptrdiff_t) buf.len_chars - 1;
	}

      pos_byte += buf.len_bytes;
      pos += buf.len_chars;
    }

  if (PT != opoint)
    TEMP_SET_PT_BOTH (opoint, CHAR_TO_BYTE (opoint));

  *startp = first;
  *endp = last;
  return added;
}

/* flag is CASE_UP, CASE_DOWN or CASE_CAPITALIZE or CASE_CAPITALIZE_UP.  b and
   e specify range of buffer to operate on.  Return character position of the
   end of the region after changes.  */
static ptrdiff_t
casify_region (enum case_action flag, Lisp_Object b, Lisp_Object e)
{
  ptrdiff_t added;
  struct casing_context ctx;

  validate_region (&b, &e);
  ptrdiff_t start = XFIXNAT (b);
  ptrdiff_t end = XFIXNAT (e);
  if (start == end)
    /* Not modifying because nothing marked.  */
    return end;
  struct buffer *target = current_buffer;
  prepare_to_modify_buffer (start, end, NULL);
  if (target != current_buffer || start < BEGV || end > ZV)
    error ("Case conversion target changed during preparation");
  mark_text_modified (start, end);
  modiff_count version = CHARS_MODIFF;
  prepare_casing_context (&ctx, flag, true);
  /* Loading a Unicode property table can run Lisp.  */
  if (target != current_buffer || version != CHARS_MODIFF
      || start < BEGV || end > ZV)
    error ("Case conversion target changed during table lookup");

#ifdef HAVE_TREE_SITTER
  ptrdiff_t start_byte = CHAR_TO_BYTE (start);
  ptrdiff_t old_end_byte = CHAR_TO_BYTE (end);
  struct ts_linecol start_linecol
    = treesit_linecol_maybe (start, start_byte,
			     BUF_TS_LINECOL_POINT (current_buffer));
  struct ts_linecol old_end_linecol
    = treesit_linecol_maybe (end, old_end_byte,
			      BUF_TS_LINECOL_POINT (current_buffer));
#endif

  ptrdiff_t orig_start = start, orig_end = end;
  bool whole_undo = !NILP (Vbuffer_access_fontify_functions);
  if (whole_undo)
    record_case_input (start, end);
#ifdef EMACS_CORE
  if (!casify_rope (&ctx, &start, &end, &added, whole_undo))
#endif
    {
      if (!whole_undo && !EQ (BVAR (current_buffer, undo_list), Qt))
        {
          record_case_input (start, end);
          whole_undo = true;
        }
      if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
        added = do_casify_unibyte_region (&ctx, &start, &end);
      else
        {
          prepare_unindexed_write ();
          note_prepared_change (start);
          added = do_casify_multibyte_region (&ctx, &start, &end);
          if (start >= 0)
            note_in_place_change (start);
        }
    }
  if (whole_undo)
    record_insert (orig_start, orig_end - orig_start + added);
#ifdef HAVE_TREE_SITTER
  ptrdiff_t new_end = orig_end + added;
  ptrdiff_t new_end_byte = CHAR_TO_BYTE (new_end);

  treesit_record_change (start_byte, old_end_byte, new_end_byte,
			 start_linecol, old_end_linecol, new_end);
#endif

  if (start >= 0)
    {
      signal_after_change (start, end - start - added, end - start);
      update_compositions (start, end, CHECK_ALL);
    }
  return orig_end + added;
}

/* Casify a possibly noncontiguous region according to FLAG.  BEG and
   END specify the bounds, except that if REGION_NONCONTIGUOUS_P is
   non-nil, the region's bounds are specified by (funcall
   region-extract-function 'bounds) instead.  */

static Lisp_Object
casify_pnc_region (enum case_action flag, Lisp_Object beg, Lisp_Object end,
		   Lisp_Object region_noncontiguous_p)
{
  if (!NILP (region_noncontiguous_p))
    {
      Lisp_Object bounds = calln (Vregion_extract_function, Qbounds);
      FOR_EACH_TAIL (bounds)
	{
	  CHECK_CONS (XCAR (bounds));
	  casify_region (flag, XCAR (XCAR (bounds)), XCDR (XCAR (bounds)));
	}
      CHECK_LIST_END (bounds, bounds);
    }
  else
    casify_region (flag, beg, end);

  return Qnil;
}

DEFUN ("upcase-region", Fupcase_region, Supcase_region, 2, 3,
       "(list (region-beginning) (region-end) (region-noncontiguous-p))",
       doc: /* Convert the region to upper case.  In programs, wants two arguments.
These arguments specify the starting and ending character numbers of
the region to operate on.  When used as a command, the text between
point and the mark is operated on.
See also `capitalize-region'.  */)
  (Lisp_Object beg, Lisp_Object end, Lisp_Object region_noncontiguous_p)
{
  return casify_pnc_region (CASE_UP, beg, end, region_noncontiguous_p);
}

DEFUN ("downcase-region", Fdowncase_region, Sdowncase_region, 2, 3,
       "(list (region-beginning) (region-end) (region-noncontiguous-p))",
       doc: /* Convert the region to lower case.  In programs, wants two arguments.
These arguments specify the starting and ending character numbers of
the region to operate on.  When used as a command, the text between
point and the mark is operated on.  */)
  (Lisp_Object beg, Lisp_Object end, Lisp_Object region_noncontiguous_p)
{
  return casify_pnc_region (CASE_DOWN, beg, end, region_noncontiguous_p);
}

DEFUN ("capitalize-region", Fcapitalize_region, Scapitalize_region, 2, 3,
       "(list (region-beginning) (region-end) (region-noncontiguous-p))",
       doc: /* Convert the region to capitalized form.
This means that each word's first character is converted to either
title case or upper case, and the rest to lower case.
In programs, give two arguments, the starting and ending
character positions to operate on.  */)
  (Lisp_Object beg, Lisp_Object end, Lisp_Object region_noncontiguous_p)
{
  return casify_pnc_region (CASE_CAPITALIZE, beg, end, region_noncontiguous_p);
}

/* Like Fcapitalize_region but change only the initials.  */

DEFUN ("upcase-initials-region", Fupcase_initials_region,
       Supcase_initials_region, 2, 3,
       "(list (region-beginning) (region-end) (region-noncontiguous-p))",
       doc: /* Upcase the initial of each word in the region.
This means that each word's first character is converted to either
title case or upper case, and the rest are left unchanged.
In programs, give two arguments, the starting and ending
character positions to operate on.  */)
     (Lisp_Object beg, Lisp_Object end, Lisp_Object region_noncontiguous_p)
{
  return casify_pnc_region (CASE_CAPITALIZE_UP, beg, end,
			    region_noncontiguous_p);
}

static Lisp_Object
casify_word (enum case_action flag, Lisp_Object arg)
{
  CHECK_FIXNUM (arg);
  ptrdiff_t farend = scan_words (PT, XFIXNUM (arg));
  if (!farend)
    farend = XFIXNUM (arg) <= 0 ? BEGV : ZV;
  SET_PT (casify_region (flag, make_fixnum (PT), make_fixnum (farend)));
  return Qnil;
}

DEFUN ("upcase-word", Fupcase_word, Supcase_word, 1, 1, "p",
       doc: /* Convert to upper case from point to end of word, moving over.

If point is in the middle of a word, the part of that word before point
is ignored when moving forward.

With negative argument, convert previous words but do not move.
See also `capitalize-word'.  */)
  (Lisp_Object arg)
{
  return casify_word (CASE_UP, arg);
}

DEFUN ("downcase-word", Fdowncase_word, Sdowncase_word, 1, 1, "p",
       doc: /* Convert to lower case from point to end of word, moving over.

If point is in the middle of a word, the part of that word before point
is ignored when moving forward.

With negative argument, convert previous words but do not move.  */)
  (Lisp_Object arg)
{
  return casify_word (CASE_DOWN, arg);
}

DEFUN ("capitalize-word", Fcapitalize_word, Scapitalize_word, 1, 1, "p",
       doc: /* Capitalize from point to the end of word, moving over.
With numerical argument ARG, capitalize the next ARG-1 words as well.
This gives the word(s) a first character in upper case
and the rest lower case.

If point is in the middle of a word, the part of that word before point
is ignored when moving forward.

With negative argument, capitalize previous words but do not move.  */)
  (Lisp_Object arg)
{
  return casify_word (CASE_CAPITALIZE, arg);
}

void
syms_of_casefiddle (void)
{
  DEFSYM (Qbounds, "bounds");
  DEFSYM (Qidentity, "identity");
  DEFSYM (Qtitlecase, "titlecase");
  DEFSYM (Qlowercase, "lowercase");
  DEFSYM (Quppercase, "uppercase");
  DEFSYM (Qspecial_uppercase, "special-uppercase");
  DEFSYM (Qspecial_lowercase, "special-lowercase");
  DEFSYM (Qspecial_titlecase, "special-titlecase");

  DEFVAR_LISP ("region-extract-function", Vregion_extract_function,
	       doc: /* Function to get the region's content.
Called with one argument METHOD which can be:
- nil: return the content as a string (list of strings for
  non-contiguous regions).
- `delete-only': delete the region; the return value is undefined.
- `bounds': return the boundaries of the region as a list of one
  or more cons cells of the form (START . END).
- anything else: delete the region and return its content
  as a string (or list of strings for non-contiguous regions),
  after filtering it with `filter-buffer-substring', which
  is called, for each contiguous sub-region, with METHOD as its
  3rd argument.  */);
  Vregion_extract_function = Qnil; /* simple.el sets this.  */

  DEFVAR_BOOL ("case-symbols-as-words", case_symbols_as_words,
    doc: /* If non-nil, case functions treat symbol syntax as part of words.

Functions such as `upcase-initials' and `replace-match' check or modify
the case pattern of sequences of characters.  Normally, these operate on
sequences of characters whose syntax is word constituent.  If this
variable is non-nil, then they operate on sequences of characters whose
syntax is either word constituent or symbol constituent.

This is useful for programming languages and styles where only the first
letter of a symbol's name is ever capitalized.*/);
  case_symbols_as_words = 0;
  DEFSYM (Qcase_symbols_as_words, "case-symbols-as-words");
  Fmake_variable_buffer_local (Qcase_symbols_as_words);

  defsubr (&Supcase);
  defsubr (&Sdowncase);
  defsubr (&Scapitalize);
  defsubr (&Supcase_initials);
  defsubr (&Supcase_region);
  defsubr (&Sdowncase_region);
  defsubr (&Scapitalize_region);
  defsubr (&Supcase_initials_region);
  defsubr (&Supcase_word);
  defsubr (&Sdowncase_word);
  defsubr (&Scapitalize_word);
}
