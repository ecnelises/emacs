/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "snapshot.h"

#include <string.h>
#include <stdint.h>
#include <stdlib.h>
#if defined __APPLE__ || defined __linux__
# include <sys/mman.h>
# include <unistd.h>
#endif
#ifdef __APPLE__
# include <mach/mach.h>
# include <mach/mach_vm.h>
#endif

#define CHECK(expr) do { if (!(expr)) return __LINE__; } while (0)

static size_t
read_chunk (void *context, unsigned char *out, size_t capacity)
{
  struct emacs_utf8_chunk *chunk = context;
  if (!chunk)
    return SIZE_MAX;
  size_t n = chunk->size < capacity ? chunk->size : capacity;
  memcpy (out, chunk->data, n);
  chunk->data += n;
  chunk->size -= n;
  return n;
}

static bool
matches (const struct emacs_rope *rope, const unsigned char *text, size_t length)
{
  size_t n, feeds = 0, chars = 0, run = 0, longest = 0;
  for (size_t i = 0; i < length; ++i)
    {
      if (text[i] == '\n')
        ++feeds, run = 0;
      else if (++run > longest)
        longest = run;
      chars += (text[i] & 0xc0) != 0x80;
    }
  struct emacs_line_statistics stats = emacs_rope_line_statistics (rope);
  if (stats.lines != feeds + (run != 0) || stats.longest != longest
      || stats.content_bytes != length - feeds)
    return false;
  struct emacs_rope_position end = emacs_rope_end (rope);
  if (end.byte != length || end.character != chars
      || emacs_rope_line_feeds (rope) != feeds)
    return false;
  for (size_t i = 0; i < length; )
    {
      const unsigned char *span = emacs_rope_span (rope, i, &n);
      if (!span || !n || n > length - i || memcmp (text + i, span, n))
        return false;
      i += n;
    }
  return !emacs_rope_span (rope, length, &n) && !n;
}

struct tracked_input
{
  struct emacs_utf8_chunk chunk;
  uintptr_t first;
};

static size_t
read_tracked (void *context, unsigned char *out, size_t capacity)
{
  struct tracked_input *input = context;
  if (!input->first)
    input->first = (uintptr_t) out;
  return read_chunk (&input->chunk, out, capacity);
}

static int
deletion_history (void)
{
  const unsigned char text[] = "a界\n🙂b";
  size_t n;
  struct emacs_rope *base = emacs_rope_from_utf8 (text, sizeof text - 1, &n);
  struct emacs_rope_edit_range cut = {1, 4, NULL, 0, 0};
  struct emacs_rope *rest = emacs_rope_storage_edit_grouped (base, &cut, false, 1, &n);
  CHECK (rest && matches (rest, (const unsigned char *) "ab", 2));
  struct emacs_rope_edit_range put = {1, 1, text + 1, 8, 3};
  struct emacs_rope *undo = emacs_rope_storage_edit (rest, &put, false, &n);
  CHECK (undo && emacs_rope_shared_pages (undo) == 1);
  CHECK (matches (undo, text, sizeof text - 1));
  struct emacs_rope *redo = emacs_rope_storage_edit (undo, &cut, false, &n);
  CHECK (redo && emacs_rope_shared_pages (redo) == 1);
  CHECK (matches (redo, (const unsigned char *) "ab", 2));
  emacs_rope_release (redo);
  emacs_rope_release (undo);
  put.text = (const unsigned char *) "界\n🙃";
  undo = emacs_rope_storage_edit (rest, &put, false, &n);
  CHECK (undo && matches (undo, (const unsigned char *) "a界\n🙃b", sizeof text - 1));
  emacs_rope_release (undo);
  emacs_rope_release (base);
  put.text = text + 1;
  undo = emacs_rope_storage_edit (rest, &put, false, &n);
  CHECK (undo && matches (undo, text, sizeof text - 1));
  emacs_rope_release (undo);
  emacs_rope_release (rest);
  return 0;
}

static int
typing_undo (void)
{
  const unsigned char text[] = "a界\n𠀀b";
  size_t n;
  struct emacs_rope *base = emacs_rope_from_utf8 (text, sizeof text - 1, &n);
  const unsigned char raw[] = {255};
  struct emacs_rope_edit_range first = {2, 2, raw, 1, 1};
  struct emacs_rope *a = emacs_rope_storage_edit_grouped (base, &first, true, 2, &n);
  CHECK (a && emacs_rope_has_byte8 (a));
  struct emacs_rope_edit_range second = {3, 3, (const unsigned char *) "🙂", 4, 1};
  struct emacs_rope *b = emacs_rope_storage_edit_grouped (a, &second, false, 2, &n);
  CHECK (b);
  // Same coordinates but a new undo group must restore the mixed base.
  struct emacs_rope *split = emacs_rope_storage_edit_grouped (a, &second, false, 3, &n);
  struct emacs_rope_edit_range last = {3, 4, NULL, 0, 0};
  struct emacs_rope *prior = emacs_rope_storage_edit (split, &last, false, &n);
  CHECK (prior && emacs_rope_shared_pages (prior) == 1 && emacs_rope_has_byte8 (prior));
  struct emacs_rope_edit_range initial = {2, 3, NULL, 0, 0};
  struct emacs_rope *original = emacs_rope_storage_edit (prior, &initial, false, &n);
  CHECK (original && emacs_rope_shared_pages (original) == 1);
  CHECK (matches (original, text, sizeof text - 1));
  // Replay the editor's encoded string, including an escaped octet.
  const unsigned char encoded[] = {0xc1, 0xbf};
  struct emacs_rope_edit_range replay = {2, 2, encoded, 2, 1};
  struct emacs_rope *one = emacs_rope_storage_edit (original, &replay, false, &n);
  CHECK (one && emacs_rope_shared_pages (one) == 1 && emacs_rope_has_byte8 (one));
  struct emacs_rope *two = emacs_rope_storage_edit (one, &second, false, &n);
  CHECK (two && emacs_rope_shared_pages (two) == 1);
  const unsigned char full[] = "a界\301\277🙂\n𠀀b";
  CHECK (matches (two, full, sizeof full - 1));
  struct emacs_rope *again = emacs_rope_storage_edit (two, &last, false, &n);
  CHECK (again && emacs_rope_shared_pages (again) == 1);
  // The byte count, character count, offset and first three bytes match.
  struct emacs_rope_edit_range sibling = {3, 3, (const unsigned char *) "🙃", 4, 1};
  struct emacs_rope *forked = emacs_rope_storage_edit_grouped (one, &sibling, false, 3, &n);
  CHECK (forked && matches (forked, (const unsigned char *) "a界\301\277🙃\n𠀀b",
                           sizeof full - 1));
  emacs_rope_release (forked);
  emacs_rope_release (again);
  emacs_rope_release (two);
  emacs_rope_release (one);
  emacs_rope_release (prior);
  emacs_rope_release (split);
  emacs_rope_release (a);
  // Both the forward target and intermediate record may now be gone.
  one = emacs_rope_storage_edit (original, &replay, false, &n);
  two = emacs_rope_storage_edit (one, &second, false, &n);
  CHECK (two && matches (two, full, sizeof full - 1));
  emacs_rope_release (two);
  emacs_rope_release (one);
  emacs_rope_release (original);
  struct emacs_rope_edit_range erase = {2, 4, NULL, 0, 0};
  struct emacs_rope *undo = emacs_rope_storage_edit (b, &erase, false, &n);
  CHECK (undo && emacs_rope_shared_pages (undo) == 1);
  CHECK (!emacs_rope_has_byte8 (undo) && matches (undo, text, sizeof text - 1));
  // A sibling replacement outside the typed span invalidates the proof.
  struct emacs_rope_edit_range change = {0, 1, (const unsigned char *) "z", 1, 1};
  struct emacs_rope *branch = emacs_rope_storage_edit (b, &change, false, &n);
  struct emacs_rope *other = emacs_rope_storage_edit (branch, &erase, false, &n);
  CHECK (other && matches (other, (const unsigned char *) "z界\n𠀀b", sizeof text - 1));
  emacs_rope_release (other);
  emacs_rope_release (branch);
  emacs_rope_release (undo);
  emacs_rope_release (base);
  // The weak record must not require the original pages to stay alive.
  undo = emacs_rope_storage_edit (b, &erase, false, &n);
  CHECK (undo && matches (undo, text, sizeof text - 1));
  emacs_rope_release (undo);
  emacs_rope_release (b);
  return 0;
}

static int
mixed_stream (void)
{
  size_t allocated;
  struct emacs_rope *base = emacs_rope_from_utf8 ((const unsigned char *) "A𠀀\n", 6,
                                                  &allocated);
  CHECK (base);
  unsigned char raw[] = {128, 255};
  struct emacs_rope_edit_range edit = {1, 1, raw, 2, 2};
  struct emacs_rope *root = emacs_rope_storage_edit (base, &edit, true, &allocated);
  CHECK (root && emacs_rope_has_byte8 (root));
  CHECK (!emacs_rope_unicode_range (NULL, 0, 0));
  CHECK (!emacs_rope_unicode_range (base, 0, SIZE_MAX));
  CHECK (emacs_rope_unicode_range (base, 0, 3));
  for (size_t a = 0; a <= 6; ++a)
    for (size_t b = 0; b <= 6; ++b)
      CHECK (emacs_rope_unicode_range (root, a, b)
             == (a <= b && b <= 5 && (a == b || b <= 1 || a >= 3)));
  emacs_rope_release (base);
  const unsigned char utf8[] = {0xef, 0xbb, 0xbf, 'A', 128, 255, 0xf0, 0xa0, 0x80, 0x80, 13, 10};
  const unsigned char utf16[] = {0xfe, 0xff, 0, 'A', 0xd8, 0x3d, 0xde, 0,
                                 0xd8, 0x3d, 0xde, 0, 0xd8, 0x40, 0xdc, 0, 0, 13, 0, 10};
  for (int wide = 0; wide <= 1; ++wide)
    for (size_t room = 7; room <= 24; ++room)
      {
        struct emacs_unicode_output format = {
          .eol = EMACS_UTF8_CRLF, .utf16 = wide, .signature = true
        };
        size_t size = wide ? sizeof utf16 : sizeof utf8;
        const unsigned char *expected = wide ? utf16 : utf8;
        CHECK (emacs_rope_storage_encoded_size (root, 0, 5, format, 0x1f600) == size);
        CHECK (emacs_rope_storage_encoded_size (root, 1, 3, format, '?')
               == (wide ? 6 : 5));
        CHECK (emacs_rope_storage_encoded_size (root, 3, 4, format, '?')
               == (wide ? 6 : 7));
        unsigned char exact[48];
        memset (exact, 0xaa, sizeof exact);
        CHECK (!emacs_rope_storage_encode_exact (root, 0, 10, format, 0x1f600,
                                                exact, size - 1));
        CHECK (exact[size - 1] == 0xaa);
        CHECK (emacs_rope_storage_encode_exact (root, 0, 10, format, 0x1f600,
                                               exact, size));
        CHECK (!memcmp (exact, expected, size) && exact[size] == 0xaa);
        CHECK (!emacs_rope_encode_exact (root, 0, 10, format, exact, size));
        struct emacs_rope *part = emacs_rope_storage_encode_fragment (
          root, 0, 10, format, 0x1f600, &allocated);
        CHECK (part && emacs_rope_has_byte8 (part));
        CHECK (emacs_rope_end (part).character == size);
        CHECK (emacs_rope_copy (part, 0, emacs_rope_end (part).byte, exact));
        size_t pos = 0;
        for (size_t k = 0; k < size; ++k)
          {
            unsigned char c = expected[k];
            if (c >= 128)
              {
                CHECK (exact[pos++] == (c >= 192 ? 193 : 192));
                c = 128 + c % 64;
              }
            CHECK (exact[pos++] == c);
          }
        CHECK (pos == emacs_rope_end (part).byte);
        emacs_rope_release (part);
        size_t at = 0, n = 0;
        unsigned char out[48];
        memset (out, 0xaa, sizeof out);
        CHECK (emacs_rope_encode_block (root, &at, 10, &format, out, room) == SIZE_MAX);
        CHECK (emacs_rope_storage_encode_block (root, &at, 2, &format, 0x1f600, out, room)
               == SIZE_MAX);
        CHECK (emacs_rope_storage_encode_block (root, &at, 10, &format, 0x1f600, out, 6)
               == SIZE_MAX);
        if (wide)
          CHECK (emacs_rope_storage_encode_block (root, &at, 10, &format, 0xd800, out, room)
                 == SIZE_MAX);
        CHECK (!at && format.signature && out[0] == 0xaa);
        while (at < 10)
          {
            size_t prev = at;
            size_t written = emacs_rope_storage_encode_block (
              root, &at, 10, &format, 0x1f600, out + n, room);
            CHECK (written && written <= room && at > prev && !format.signature);
            n += written;
            CHECK (n <= sizeof utf16 && out[n] == 0xaa);
          }
        CHECK (n == (wide ? sizeof utf16 : sizeof utf8));
        CHECK (!memcmp (out, wide ? utf16 : utf8, n));
      }
  emacs_rope_release (root);
  return 0;
}

static int
mixed_storage (void)
{
  size_t n;
  struct emacs_rope *base = emacs_rope_from_utf8 ((const unsigned char *) "a", 1, &n);
  CHECK (base);
  const unsigned char malformed[][4] = {
    {0xc0, 'a'}, {0xc1, 0}, {0xed, 0xa0, 0x80}, {0xf4, 0x90, 0x80, 0x80}
  };
  for (int i = 0; i < 4; ++i)
    {
      struct emacs_rope_edit_range e = {0, 0, malformed[i], i < 2 ? 2 : i + 1, 1};
      CHECK (!emacs_rope_storage_edit (base, &e, false, &n));
      CHECK (!emacs_rope_storage_edit (base, &e, true, &n));
    }
  size_t size = 40 * EMACS_ROPE_BLOCK_BYTES;
  unsigned char *input = malloc (size);
  CHECK (input);
  memset (input, 'z', size);
  input[17 * EMACS_ROPE_BLOCK_BYTES] = 255;
  struct emacs_rope_edit_range edit = {1, 1, input, size, size};
  struct emacs_rope *mixed = emacs_rope_storage_edit (base, &edit, true, &n);
  free (input);
  CHECK (mixed && emacs_rope_has_byte8 (mixed));
  CHECK (!emacs_rope_slice (mixed, 1, size, &n));
  CHECK (!emacs_rope_slice (mixed, 0, size + 1, &n));
  CHECK (!emacs_rope_edit (mixed, &edit, 0, NULL, &n));
  CHECK (emacs_rope_encoded_size (mixed, 0, size, (struct emacs_unicode_output) {0})
         == SIZE_MAX);
  size_t at = 17 * EMACS_ROPE_BLOCK_BYTES + 1;
  CHECK (!emacs_rope_unicode_range (mixed, 0, size + 1));
  CHECK (emacs_rope_unicode_range (mixed, 0, at));
  CHECK (emacs_rope_unicode_range (mixed, at + 1, size + 1));
  CHECK (!emacs_rope_unicode_range (mixed, at, at + 1));
  /* Internal escapes can exactly match malformed input.  Neither a
     retained full leaf nor a clipped edge may certify those bytes.  */
  unsigned char *disk = malloc (size + 2);
  CHECK (disk && emacs_rope_copy (mixed, 0, size + 2, disk));
  /* Join before, across and beyond the only escape.  The distant
     offset forces the prefix count to cross a directory page.  */
  CHECK (!emacs_rope_batch_step (mixed, at, mixed, at + 2, &n) && !n);
  CHECK (!emacs_rope_storage_batch_step (mixed, at + 1, mixed, at, &n) && !n);
  CHECK (!emacs_rope_storage_batch_step (mixed, at, mixed, at + 1, &n) && !n);
  const size_t cuts[] = {0, at - 1, at, at + 2, at + 3, size - 1, size + 2};
  for (size_t i = 0; i < sizeof cuts / sizeof *cuts; ++i)
    for (size_t j = 0; j < sizeof cuts / sizeof *cuts; ++j)
      {
        size_t a = cuts[i], b = cuts[j];
        struct emacs_rope *step = emacs_rope_storage_batch_step (mixed, a, mixed, b, &n);
        CHECK (step && !emacs_rope_copied (step));
        CHECK (emacs_rope_has_byte8 (step) == (a > at || b <= at));
        CHECK (emacs_rope_end (step).byte == a + (size + 2 - b));
        CHECK (emacs_rope_end (step).character
               == a + (size + 2 - b) - (a > at) - (b <= at));
        size_t seam = a - (a > at), end = emacs_rope_end (step).character;
        struct emacs_unicode_output utf8 = {0};
        CHECK (emacs_rope_storage_encoded_size (step, 0, seam, utf8, 0) == seam);
        CHECK (emacs_rope_storage_encoded_size (step, seam, end, utf8, 0) == end - seam);
        CHECK (emacs_rope_storage_encoded_size (step, 0, end, utf8, 0) == end);
        CHECK (emacs_rope_unicode_range (step, 0, seam) == (a <= at));
        CHECK (emacs_rope_unicode_range (step, seam, end) == (b > at));
        CHECK (emacs_rope_unicode_range (step, 0, end) == (a <= at && b > at));
        CHECK (emacs_rope_unicode_range (step, seam, seam));
        /* A second join flattens the previous seam, retaining just
           its prefix, even if that discards the only remaining escape.  */
        struct emacs_rope *again = emacs_rope_storage_batch_step (
          step, a, mixed, size + 2, &n);
        emacs_rope_release (step);
        CHECK (again && emacs_rope_has_byte8 (again) == (a > at));
        CHECK (matches (again, disk, a));
        emacs_rope_release (again);
      }
  struct emacs_transposition exchange = {0, 1, at, at + 1};
  CHECK (!emacs_rope_transpose (mixed, exchange, &n));
  struct emacs_rope *swapped = emacs_rope_storage_transpose (mixed, exchange, &n);
  CHECK (swapped && emacs_rope_has_byte8 (swapped));
  CHECK (emacs_rope_shared_pages (swapped) && !emacs_rope_copied (swapped));
  CHECK (emacs_rope_find_scalar (swapped, 0, size + 2, disk + at, 2) == 0);
  struct emacs_rope *back = emacs_rope_storage_transpose (swapped, exchange, &n);
  CHECK (back && matches (back, disk, size + 2));
  emacs_rope_release (swapped);
  emacs_rope_release (back);

  size_t first, after;
  const unsigned char accent[] = "é";
  CHECK (!emacs_rope_substitute (mixed, at, at + 2, disk + at, accent, 2,
                                 &first, &after, &n));
  struct emacs_rope *plain = emacs_rope_storage_substitute (
    mixed, at, at + 2, disk + at, accent, 2, &first, &after, &n);
  CHECK (plain && !emacs_rope_has_byte8 (plain) && first == at && after == at + 2);
  CHECK (emacs_rope_common_edge (mixed, 0, plain, 0, size + 1, false) == at);
  CHECK (emacs_rope_common_edge (mixed, 0, plain, 0, size + 1, true) == size - at);
  CHECK (emacs_rope_shared_pages (plain) && emacs_rope_copied (plain) <= 256);
  CHECK (!emacs_rope_substitute (plain, at, at + 2, accent, disk + at, 2,
                                 &first, &after, &n));
  back = emacs_rope_storage_substitute (
    plain, at, at + 2, accent, disk + at, 2, &first, &after, &n);
  CHECK (back && emacs_rope_has_byte8 (back) && matches (back, disk, size + 2));
  CHECK (emacs_rope_copied (back) <= 256);
  emacs_rope_release (plain);
  emacs_rope_release (back);
  struct emacs_utf8_format format = {EMACS_UTF8_LF, false};
  enum emacs_utf8_eol retry = EMACS_UTF8_AUTO;
  struct emacs_utf8_chunk chunk = {disk, size + 2};
  CHECK (!emacs_rope_reload (read_chunk, &chunk, chunk.size, &format, &n,
                             mixed, 0, &retry));
  CHECK (!n && !retry);
  chunk = (struct emacs_utf8_chunk) {disk + at, 2};
  CHECK (!emacs_rope_reload (read_chunk, &chunk, chunk.size, &format, &n,
                             mixed, at, &retry));
  CHECK (!n && !retry);
  memcpy (disk + at, "é", 2);
  chunk = (struct emacs_utf8_chunk) {disk, size + 2};
  struct emacs_rope *reloaded = emacs_rope_reload (
    read_chunk, &chunk, chunk.size, &format, &n, mixed, 0, &retry);
  CHECK (reloaded && !emacs_rope_has_byte8 (reloaded));
  CHECK (matches (reloaded, disk, size + 2));
  CHECK (emacs_rope_copied (reloaded) == EMACS_ROPE_BLOCK_BYTES);
  CHECK (emacs_rope_shared_pages (reloaded) > 0);
  emacs_rope_release (reloaded);
  free (disk);
  struct emacs_rope_edit_range del = {at, at + 1, NULL, 0, 0};
  struct emacs_rope *clean = emacs_rope_storage_edit (mixed, &del, false, &n);
  CHECK (clean && !emacs_rope_has_byte8 (clean));
  CHECK (emacs_rope_end (clean).byte == size);
  CHECK (emacs_rope_shared_pages (clean) > 0);
  CHECK (emacs_rope_has_byte8 (mixed));

  size = EMACS_ROPE_BLOCK_BYTES + 2;
  input = malloc (size);
  CHECK (input);
  for (size_t i = 0; i < size; i += 2)
    memcpy (input + i, "é", 2);
  struct emacs_rope *source = emacs_rope_from_utf8 (input, size, &n);
  free (input);
  CHECK (source);
  struct emacs_rope *dense = emacs_rope_storage_encode_fragment (
    source, 0, size, (struct emacs_unicode_output) {0}, 0, &n);
  CHECK (dense && emacs_rope_has_byte8 (dense));
  CHECK (emacs_rope_line_statistics (dense).longest == 2 * size);
  for (size_t i = 0; i < size; i += 127)
    {
      size_t pos, character;
      CHECK (emacs_rope_byte_offset (dense, i, &pos) && pos == 2 * i);
      CHECK (emacs_rope_character_at_byte (dense, pos, &character) && character == i);
      CHECK (emacs_rope_character_at_byte (dense, pos + 1, &character) && character == i);
    }
  /* Shift two-byte escapes through every lane of the seek groups.
     Include a short final group and both sides of a KiB checkpoint.  */
  for (size_t pad = 0; pad < 64; ++pad)
    {
      unsigned char bytes[650];
      memset (bytes, 'x', pad);
      memset (bytes + pad, 255, sizeof bytes - pad);
      struct emacs_utf8_chunk raw = {bytes, sizeof bytes};
      struct emacs_rope *r = emacs_rope_storage_copy (
        NULL, 0, 0, raw, true,
        sizeof bytes, 2 * sizeof bytes - pad, &n);
      CHECK (r);
      for (size_t i = 0; i <= sizeof bytes; ++i)
        {
          size_t byte, pos, at = i <= pad ? i : 2 * i - pad;
          CHECK (emacs_rope_byte_offset (r, i, &byte) && byte == at);
          CHECK (emacs_rope_character_at_byte (r, at, &pos) && pos == i);
          if (i >= pad && i < sizeof bytes)
            CHECK (emacs_rope_character_at_byte (r, at + 1, &pos) && pos == i);
        }
      emacs_rope_release (r);
    }
  unsigned char binary[] = {128, 255, 0, 191, 192};
  unsigned char escaped[] = {'a', 192, 128, 193, 191, 0, 192, 191, 193, 128};
  for (size_t offset = 0; offset <= sizeof binary; ++offset)
    {
      unsigned char padded[2 * sizeof binary];
      memcpy (padded + offset, binary, sizeof binary);
      struct emacs_utf8_chunk input = {padded + offset, sizeof binary};
      struct emacs_rope *copy = emacs_rope_storage_copy (
        base, 1, 1, input, true, 5, 9, &n);
      CHECK (copy && emacs_rope_has_byte8 (copy));
      CHECK (matches (copy, escaped, sizeof escaped));
      emacs_rope_release (copy);
      copy = emacs_rope_storage_copy (NULL, 0, 0, input, true, 5, 9, &n);
      CHECK (copy && emacs_rope_has_byte8 (copy));
      CHECK (matches (copy, escaped + 1, sizeof escaped - 1));
      emacs_rope_release (copy);
      CHECK (!emacs_rope_storage_copy (NULL, 0, 1, input, true, 5, 9, &n));
      CHECK (!emacs_rope_storage_copy (base, 1, 1, input, true, 5, 8, &n));
      CHECK (!emacs_rope_storage_copy (base, 1, 1, input, false, 5, 5, &n));
    }
  emacs_rope_release (dense);
  emacs_rope_release (source);
  emacs_rope_release (base);
  emacs_rope_release (mixed);
  emacs_rope_release (clean);
  return 0;
}

static int
encode_ascii (void)
{
  size_t block = EMACS_ROPE_BLOCK_BYTES, allocated, n;
  unsigned char *text = malloc (4 * block);
  CHECK (text);
  memset (text, 'x', 3 * block);
  memset (text + block, '\n', block);
  struct emacs_rope *source = emacs_rope_from_utf8 (text, 3 * block, &allocated);
  CHECK (source);
  struct emacs_rope *out = emacs_rope_encode_ascii (source, 1, 3 * block - 1,
                                                    EMACS_UTF8_CRLF, &allocated);
  CHECK (out && emacs_rope_copied (out) == 2 * block);
  CHECK (emacs_rope_span (out, 0, &n) == emacs_rope_span (source, 1, &n));
  CHECK (emacs_rope_span (out, 3 * block - 1, &n)
         == emacs_rope_span (source, 2 * block, &n));
  CHECK (matches (source, text, 3 * block));
  emacs_rope_release (source);
  for (size_t i = 0; i < block; ++i)
    memcpy (text + block + 2 * i, "\r\n", 2);
  memset (text + 3 * block, 'x', block);
  CHECK (matches (out, text + 1, 4 * block - 2));
  CHECK (emacs_rope_line_feeds (out) == block);
  emacs_rope_release (out);
  free (text);

  const unsigned char mixed[] = "前\nA\nB\n後";
  source = emacs_rope_from_utf8 (mixed, sizeof mixed - 1, &allocated);
  CHECK (source);
  struct emacs_unicode_output wide = { .utf16 = true, .eol = EMACS_UTF8_CRLF };
  out = emacs_rope_storage_encode_fragment (source, 0, 5, wide, 0, &allocated);
  CHECK (out && matches (out, (const unsigned char *) "\x52\x4d\0\r\0\n\0A", 8));
  emacs_rope_release (out);
  out = emacs_rope_storage_encode_fragment (source, 0, sizeof mixed - 1,
                                            wide, 0, &allocated);
  CHECK (out && emacs_rope_has_byte8 (out));
  emacs_rope_release (out);
  CHECK (!emacs_rope_encode_ascii (source, 0, 5, EMACS_UTF8_LF, &allocated));
  CHECK (!emacs_rope_encode_ascii (source, 3, 2, EMACS_UTF8_LF, &allocated));
  out = emacs_rope_encode_ascii (source, 2, 5, EMACS_UTF8_CR, &allocated);
  CHECK (out && matches (out, (const unsigned char *) "A\rB", 3));
  CHECK (!emacs_rope_line_feeds (out));
  emacs_rope_release (out);
  emacs_rope_release (source);
  return 0;
}

static int
encode_blocks (void)
{
  const unsigned char text[] = "a\0é中𠀀\n\n\r😀";
  const unsigned char dos[] = "a\0é中𠀀\r\n\r\n\r😀";
  const unsigned char mac[] = "a\0é中𠀀\r\r\r😀";
  const unsigned char be[] = {
    0, 'a', 0, 0, 0, 0xe9, 0x4e, 0x2d, 0xd8, 0x40, 0xdc, 0,
    0, 13, 0, 10, 0, 13, 0, 10, 0, 13, 0xd8, 0x3d, 0xde, 0
  };
  size_t allocated, end = sizeof text - 1;
  struct emacs_rope *r = emacs_rope_capture (NULL, 9, text, end, &allocated);
  CHECK (r);
  struct emacs_unicode_output format = { .eol = EMACS_UTF8_CRLF };
  unsigned char bytes[64];
  size_t at = 0;
  CHECK (emacs_rope_encoded_size (NULL, 0, 0, format) == SIZE_MAX);
  CHECK (emacs_rope_encoded_size (r, 4, 3, format) == SIZE_MAX);
  CHECK (emacs_rope_encoded_size (r, 0, 10, format) == SIZE_MAX);
  CHECK (emacs_rope_encoded_size (r, 4, 6, format) == 6);
  CHECK (emacs_rope_encoded_size (r, 6, 8, format) == 3);
  CHECK (emacs_rope_encode (r, &at, end, format, bytes, 3) == SIZE_MAX);
  CHECK (emacs_rope_encode (r, &at, end - 1, format, bytes, 8) == SIZE_MAX);
  CHECK (at == 0);
  at = 3;
  CHECK (emacs_rope_encode (r, &at, end, format, bytes, 8) == SIZE_MAX);
  CHECK (at == 3);
  CHECK (!emacs_rope_storage_encode_fragment (r, 3, end, format, 0, &allocated));
  CHECK (!emacs_rope_storage_encode_fragment (r, 0, end - 1, format, 0, &allocated));
  CHECK (!emacs_rope_storage_encode_fragment (r, 0, 0, format, 0, &allocated));
  CHECK (!emacs_rope_storage_encode_fragment (r, 0, end + 1, format, 0, &allocated));
  for (size_t room = 4; room <= 32; ++room)
    for (int mode = 0; mode < 5; ++mode)
      {
        format.utf16 = mode >= 3;
        format.little_endian = mode == 4;
        format.eol = mode == 0 ? EMACS_UTF8_LF : mode == 1 ? EMACS_UTF8_CR
          : EMACS_UTF8_CRLF;
        size_t n = 0;
        at = 0;
        while (at < end)
          {
            size_t before = at;
            memset (bytes + n, 0xaa, room + 1);
            size_t written = emacs_rope_encode (r, &at, end, format, bytes + n, room);
            CHECK (written && written <= room && at > before && at <= end);
            CHECK (bytes[n + written] == 0xaa);
            n += written;
            CHECK (n <= sizeof be);
          }
        CHECK (emacs_rope_encoded_size (r, 0, 9, format) == n);
        format.signature = true;
        size_t prefix = format.utf16 ? 2 : 3;
        CHECK (emacs_rope_encoded_size (r, 0, 9, format) == prefix + n);
        CHECK (emacs_rope_encoded_size (r, 9, 9, format) == prefix);
        CHECK (emacs_rope_encoded_size (r, 4, 5, format) == prefix + 4);
        unsigned char exact[64];
        memset (exact, 0xaa, sizeof exact);
        CHECK (!emacs_rope_encode_exact (r, 0, end, format, exact, prefix + n - 1));
        CHECK (exact[prefix + n - 1] == 0xaa);
        CHECK (emacs_rope_encode_exact (r, 0, end, format, exact, prefix + n));
        CHECK (!memcmp (exact + prefix, bytes, n) && exact[prefix + n] == 0xaa);
        struct emacs_rope *mixed = emacs_rope_storage_encode_fragment (
          r, 0, end, format, 0, &allocated);
        CHECK (mixed && emacs_rope_has_byte8 (mixed));
        CHECK (emacs_rope_end (mixed).character == prefix + n);
        size_t storage = emacs_rope_end (mixed).byte;
        unsigned char escaped[128];
        CHECK (storage > n && storage < sizeof escaped);
        memset (escaped, 0xaa, sizeof escaped);
        CHECK (emacs_rope_copy (mixed, 0, storage, escaped));
        size_t pos = 0;
        for (size_t i = 0; i < prefix + n; ++i)
          {
            unsigned char c = exact[i];
            if (c >= 128)
              {
                CHECK (escaped[pos++] == (c >= 192 ? 193 : 192));
                c = 128 + c % 64;
              }
            CHECK (escaped[pos++] == c);
          }
        CHECK (pos == storage && escaped[pos] == 0xaa);
        emacs_rope_release (mixed);
        CHECK (!emacs_rope_encode_exact (r, 3, 3, format, exact, prefix));
        CHECK (emacs_rope_encode_exact (r, end, end, format, exact, prefix));
        CHECK (!memcmp (exact, !format.utf16 ? "\xef\xbb\xbf"
                        : format.little_endian ? "\xff\xfe" : "\xfe\xff", prefix));
        format.signature = false;
        if (format.utf16)
          {
            CHECK (n == sizeof be);
            for (size_t i = 0; i < n; ++i)
              CHECK (bytes[i] == be[i ^ format.little_endian]);
          }
        else
          {
            CHECK (n == (mode == 2 ? sizeof dos - 1 : end));
            CHECK (!memcmp (bytes, mode == 0 ? text : mode == 1 ? mac : dos, n));
          }
      }
  emacs_rope_release (r);
  return 0;
}

static int
reader_utf16_bmp (void)
{
  /* Generate a scalar reference independently of the Rope encoder.  */
  unsigned char *raw = malloc (2 * 65536), *expected = malloc (3 * 65536);
  CHECK (raw && expected);
  for (int little = 0; little <= 1; ++little)
    {
      size_t units = 0, bytes = 0, allocated;
      for (unsigned c = 0; c < 65536; ++c)
        {
          if (c >= 0xd800 && c <= 0xdfff)
            continue;
          raw[2 * units + little] = c >> 8;
          raw[2 * units + !little] = c & 255;
          ++units;
          if (c < 128)
            expected[bytes++] = c;
          else
            {
              if (c < 2048)
                expected[bytes++] = 0xc0 | (c >> 6);
              else
                {
                  expected[bytes++] = 0xe0 | (c >> 12);
                  expected[bytes++] = 0x80 | ((c >> 6) & 63);
                }
              expected[bytes++] = 0x80 | (c & 63);
            }
        }
      struct emacs_utf8_chunk chunk = {raw, 2 * units};
      struct emacs_rope *r = emacs_rope_from_utf16_reader (
        read_chunk, &chunk, chunk.size, little, NULL, &allocated);
      CHECK (r && !chunk.size && matches (r, expected, bytes));
      emacs_rope_release (r);

      /* No lane of an otherwise three-byte group may emit a surrogate.
         The first group follows the initial scalar refill.  */
      for (size_t i = 0; i < 64; ++i)
        {
          raw[2 * i + little] = 0x4e;
          raw[2 * i + !little] = 0;
        }
      for (size_t lane = 0; lane < 16; ++lane)
        for (int high = 0xd8; high <= 0xdf; ++high)
          {
            size_t at = 2 * (16 + lane) + little;
            raw[at] = high;
            chunk = (struct emacs_utf8_chunk) {raw, 128};
            CHECK (!emacs_rope_from_utf16_reader (
              read_chunk, &chunk, chunk.size, little, NULL, &allocated));
            CHECK (!allocated);
            raw[at] = 0x4e;
          }
    }
  free (raw);
  free (expected);
  return 0;
}

static int
reader_utf16 (void)
{
  size_t allocated;
  /* Split a surrogate pair at the 4096-byte input refill and at
     each possible interior byte of a four-byte output scalar.  */
  for (int little = 0; little <= 1; ++little)
    for (size_t split = 0; split <= 3; ++split)
      {
        size_t n = split ? EMACS_ROPE_BLOCK_BYTES - split : 2047;
        unsigned char *raw = malloc (2 * n + 8);
        unsigned char *expected = malloc (n + 5);
        CHECK (raw && expected);
        memset (expected, 'x', n);
        memcpy (expected + n, "𠀀\n", 5);
        unsigned tail[] = {0xd840, 0xdc00, '\r', '\n'};
        for (size_t i = 0; i < n + 4; ++i)
          {
            unsigned unit = i < n ? 'x' : tail[i - n];
            raw[2 * i + little] = unit >> 8;
            raw[2 * i + !little] = unit & 255;
          }
        struct emacs_utf8_format format = {EMACS_UTF8_AUTO, false};
        struct emacs_utf8_chunk chunk = {raw, 2 * n + 8};
        struct emacs_rope *r = emacs_rope_from_utf16_reader (
          read_chunk, &chunk, chunk.size, little, &format, &allocated);
        CHECK (r && !chunk.size && matches (r, expected, n + 5));
        CHECK (format.eol == EMACS_UTF8_CRLF);
        emacs_rope_release (r);

        /* Reject a dangling high surrogate, an odd end and a short
           delivery, even after complete leaves have been produced.  */
        for (int cut = 0; cut < 3; ++cut)
          {
            chunk = (struct emacs_utf8_chunk) {raw, 2 * n + 2};
            format.eol = EMACS_UTF8_AUTO;
            CHECK (!emacs_rope_from_utf16_reader (
              read_chunk, &chunk, chunk.size + cut, little, &format, &allocated));
            CHECK (allocated == 0 && format.eol == EMACS_UTF8_AUTO);
          }
        free (expected);
        free (raw);
      }
  const unsigned char bom[] = {0xfe, 0xff, 0xfe, 0xff, 0, 0, 0, 0x80};
  struct emacs_utf8_chunk chunk = {bom, sizeof bom};
  struct emacs_utf8_format format = {EMACS_UTF8_LF, true};
  struct emacs_rope *r = emacs_rope_from_utf16_reader (
    read_chunk, &chunk, sizeof bom, false, &format, &allocated);
  CHECK (r && matches (r, (const unsigned char *) "\xef\xbb\xbf\0\xc2\x80", 6));
  emacs_rope_release (r);
  const unsigned char invalid[] = {0xd8, 0, 0, 'x', 0xdc, 0};
  for (size_t offset = 0; offset <= 4; offset += 4)
    {
      chunk = (struct emacs_utf8_chunk) {invalid + offset, sizeof invalid - offset};
      CHECK (!emacs_rope_from_utf16_reader (
        read_chunk, &chunk, chunk.size, false, NULL, &allocated));
    }
  return 0;
}

/* Return the same error sentinel as a pending quit in the file reader.  */
static size_t
read_until_cancel (void *context, unsigned char *out, size_t capacity)
{
  struct emacs_utf8_chunk *chunk = context;
  return chunk->size ? read_chunk (chunk, out, capacity) : SIZE_MAX;
}

static int
reader_utf16_suffix (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES, size = 10 * block;
  const size_t change = block + 79, shift = 125, head = 4;
  unsigned char *text = malloc (size), *old = malloc (head + size + shift + 3);
  CHECK (text && old);
  for (size_t i = 0; i < size; ++i)
    text[i] = 'a' + i % 23;
  memcpy (text, "漢😀\n", 8);
  /* The stripped signature and CRLF consume four extra UTF-8 bytes
     in the first two blocks.  The third begins with a surrogate pair.  */
  memcpy (text + 2 * block - 4, "😀後", 7);
  memcpy (text + size - 7, "尾𠀀", 7);
  memcpy (old, "𠀀", head);
  memcpy (old + head, text, change);
  memset (old + head + change, '!', shift);
  memcpy (old + head + change + shift, text + change, size - change);
  memcpy (old + head + size + shift, "外", 3);

  size_t allocated, n;
  struct emacs_rope *base = emacs_rope_from_utf8 (old, head + size + shift + 3, &allocated);
  struct emacs_rope *expected = emacs_rope_from_utf8 (text, size, &allocated);
  CHECK (base && expected);
  for (int little = 0; little <= 1; ++little)
    {
      struct emacs_unicode_output output = {EMACS_UTF8_CRLF, true, little, true};
      size_t length = emacs_rope_encoded_size (expected, 0,
                                               emacs_rope_end (expected).character, output);
      CHECK (length != SIZE_MAX);
      unsigned char *disk = malloc (length);
      CHECK (disk && emacs_rope_encode_exact (expected, 0, size, output, disk, length));
      for (size_t error = 0; error <= 2; ++error)
        {
          /* Odd estimates and positions inside surrogate pairs cannot
             authorize a match.  The read limit is independent.  */
          struct emacs_utf8_chunk chunk = {disk, length};
          struct emacs_utf8_format format = {EMACS_UTF8_AUTO, true};
          enum emacs_utf8_eol retry = EMACS_UTF8_AUTO;
          struct emacs_rope *r = emacs_rope_reload_utf16_range (
            read_chunk, &chunk, SIZE_MAX, little, &format, &allocated, base,
            head, head + size + shift, length - error, &retry);
          CHECK (r && !retry && !chunk.size && format.eol == EMACS_UTF8_CRLF);
          CHECK (matches (r, text, size));
          if (!error)
            {
              CHECK (emacs_rope_copied (r) <= block);
              CHECK (emacs_rope_span (base, head + size + shift - 1, &n)
                     == emacs_rope_span (r, size - 1, &n));
            }
          emacs_rope_release (r);
        }
      free (disk);
    }
  emacs_rope_release (expected);
  emacs_rope_release (base);
  free (old);
  free (text);
  return 0;
}

static int
reader_utf16_stream (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES, size = 6 * block;
  unsigned char *disk = calloc (size, 2);
  unsigned char *text = malloc (size);
  CHECK (disk && text);
  for (size_t i = 0; i < size; ++i)
    text[i] = disk[2 * i] = 'a' + i % 24;
  size_t allocated;
  struct emacs_rope *base = emacs_rope_from_utf8 (text, size, &allocated);
  CHECK (base);

  /* Estimates cannot truncate growing files or require a full final
     block.  A range ending inside a unit must reject the whole draft.  */
  for (size_t n = size - 2; n <= size; ++n)
    {
      struct emacs_utf8_chunk chunk = {disk, 2 * size};
      struct emacs_rope *r = emacs_rope_from_utf16_stream (
        read_chunk, &chunk, 2 * n, 1, true, NULL, &allocated);
      CHECK (r && chunk.size == 2 * (size - n) && matches (r, text, n));
      emacs_rope_release (r);
      chunk = (struct emacs_utf8_chunk) {disk, 2 * n};
      r = emacs_rope_from_utf16_stream (
        read_chunk, &chunk, SIZE_MAX, 3 * size, true, NULL, &allocated);
      CHECK (r && !chunk.size && matches (r, text, n));
      emacs_rope_release (r);
      chunk = (struct emacs_utf8_chunk) {disk, 2 * size};
      CHECK (!emacs_rope_from_utf16_stream (
        read_chunk, &chunk, 2 * n - 1, 0, true, NULL, &allocated));
      CHECK (!allocated);
    }
  CHECK (!emacs_rope_from_utf16_stream (
    read_chunk, NULL, SIZE_MAX, 0, true, NULL, &allocated));
  CHECK (!allocated);

  struct emacs_utf8_chunk interrupted = {disk, 4 * block};
  CHECK (!emacs_rope_from_utf16_stream (
    read_until_cancel, &interrupted, SIZE_MAX, size, true, NULL, &allocated));
  CHECK (!interrupted.size && !allocated);

  /* The CR in the first block predicts Mac endings.  A later bare
     LF forces a rewind.  The second pass can retain the middle runs.  */
  text[0] = disk[0] = '\r';
  text[size - 1] = disk[2 * size - 2] = '\n';
  struct emacs_utf8_format format = {EMACS_UTF8_AUTO, false};
  enum emacs_utf8_eol retry = EMACS_UTF8_AUTO;
  struct emacs_utf8_chunk chunk = {disk, 2 * size};
  CHECK (!emacs_rope_reload_utf16 (read_chunk, &chunk, SIZE_MAX, true,
                                  &format, &allocated, base, 0, &retry));
  CHECK (!allocated && retry == EMACS_UTF8_LF && format.eol == EMACS_UTF8_AUTO);
  chunk = (struct emacs_utf8_chunk) {disk, 2 * size};
  struct emacs_rope *r = emacs_rope_reload_utf16 (
    read_chunk, &chunk, SIZE_MAX, true, &format, &allocated, base, 0, &retry);
  CHECK (r && !retry && format.eol == EMACS_UTF8_LF);
  CHECK (emacs_rope_copied (r) == 2 * block);
  emacs_rope_release (base);
  CHECK (matches (r, text, size));
  emacs_rope_release (r);
  free (disk);
  free (text);
  return 0;
}

static int
reader_estimate (void)
{
  static const unsigned char raw[] = "\xef\xbb\xbf" "ab𠀀\r\n漢\r\n";
  static const unsigned char decoded[] = "ab𠀀\n漢\n";
  const size_t n = sizeof raw - 1;
  size_t full, allocated;
  struct emacs_utf8_chunk chunk = {raw, n};
  struct emacs_utf8_format format = {EMACS_UTF8_AUTO, true};
  struct emacs_rope *r = emacs_rope_from_reader (read_chunk, &chunk, SIZE_MAX,
                                                 &format, &full);
  CHECK (r && matches (r, decoded, sizeof decoded - 1));
  emacs_rope_release (r);
  /* Include boundaries within the four-byte scalar and CRLF, a stale
     overestimate, and an exact END that truncates a scalar.  */
  for (size_t estimate = 0; estimate <= n + 1; ++estimate)
    {
      chunk = (struct emacs_utf8_chunk) {raw, n};
      format.eol = EMACS_UTF8_AUTO;
      r = emacs_rope_from_sized_reader (read_chunk, &chunk, SIZE_MAX,
                                        estimate, &format, &allocated);
      CHECK (r && !chunk.size && format.eol == EMACS_UTF8_CRLF);
      CHECK (matches (r, decoded, sizeof decoded - 1));
      if (estimate == n)
        CHECK (allocated + EMACS_ROPE_BLOCK_BYTES / 2 < full);
      emacs_rope_release (r);

      chunk = (struct emacs_utf8_chunk) {raw, n};
      CHECK (!emacs_rope_from_sized_reader (read_chunk, &chunk, 8, estimate,
                                            NULL, &allocated));
      CHECK (chunk.size == n - 8);
    }
  return 0;
}

static int
reader_endings (void)
{
  /* Split a pair across the first boundary.  A late bare LF must still
     preserve every earlier CR, including the one held for lookahead.  */
  const size_t block = EMACS_ROPE_BLOCK_BYTES;
  unsigned char *input = malloc (2 * block + 8);
  CHECK (input);
  memset (input, 'a', 2 * block);
  memcpy (input, "\xef\xbb\xbf", 3);
  memcpy (input + 3, "漢\r\n", 5);
  memcpy (input + block - 1, "\r\n", 2);
  memcpy (input + 2 * block, "𠀀\r\r\n", 7);
  size_t size = 2 * block + 7, allocated, n;
  for (int late = 0; late <= 1; ++late)
    {
      input[size] = '\n';
      struct tracked_input source = { {input, size + late}, 0 };
      struct emacs_utf8_format format = {EMACS_UTF8_AUTO, true};
      struct emacs_rope *rope = emacs_rope_from_reader (read_tracked, &source,
                                                       size + 1, &format, &allocated);
      CHECK (rope && !source.chunk.size && allocated >= size);
      CHECK ((uintptr_t) emacs_rope_span (rope, 0, &n) == source.first);
      CHECK (format.eol == (late ? EMACS_UTF8_LF : EMACS_UTF8_CRLF));
      if (late)
        CHECK (matches (rope, input + 3, size + 1 - 3));
      else
        {
          CHECK (emacs_rope_end (rope).byte == size - 6);
          CHECK (emacs_rope_line_feeds (rope) == 3);
          unsigned char last[6];
          CHECK (emacs_rope_copy (rope, size - 12, size - 6, last));
          CHECK (!memcmp (last, "𠀀\r\n", 6));
        }
      emacs_rope_release (rope);
    }
  struct emacs_utf8_format format = {EMACS_UTF8_AUTO, false};
  struct emacs_utf8_chunk chunk = {input, size};
  input[size - 1] = 0xff;
  CHECK (!emacs_rope_from_reader (read_chunk, &chunk, size, &format, &allocated));
  CHECK (!allocated && format.eol == EMACS_UTF8_AUTO);
  free (input);
  return 0;
}

static int
reader_sharing (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES, size = block * 20;
  size_t allocated, n;
  unsigned char *text = malloc (size + 8), *disk = malloc (size + 256);
  CHECK (text && disk);
  for (size_t i = 0; i < size; ++i)
    text[i] = 'a' + i % 23;
  memcpy (text, "前", 3);
  text[block - 1] = '\n';
  size_t at = size / 2;
  struct emacs_rope *base = emacs_rope_from_utf8 (text, size, &allocated);
  CHECK (base);
  const int shifts[] = {-125, -4, -3, -2, -1, 0, 1, 2, 3, 4, 125};
  for (size_t i = 0; i < sizeof shifts / sizeof *shifts; ++i)
    {
      int shift = shifts[i];
      /* Read a narrowed region with BOM and CRLF.  Larger changes
         require alignment from the end of the old selection.  */
      memcpy (disk, "\xef\xbb\xbf", 3);
      memcpy (disk + 3, text + 3, at - 3);
      disk[block - 1] = '\r';
      memcpy (disk + block, text + block - 1, at - block + 1);
      if (shift > 0)
        memset (disk + at + 1, '!', shift);
      size_t from = at + (shift < 0 ? -shift : 0);
      memcpy (disk + from + shift + 1, text + from, size - from);
      struct emacs_utf8_chunk chunk = {disk, size + shift + 1};
      struct emacs_utf8_format format = {EMACS_UTF8_AUTO, true};
      enum emacs_utf8_eol retry = EMACS_UTF8_AUTO;
      bool wide = shift < -4 || shift > 4;
      struct emacs_rope *rope = wide
        ? emacs_rope_reload_range (read_chunk, &chunk, SIZE_MAX, &format, &allocated,
                                   base, 3, size, chunk.size, &retry)
        : emacs_rope_reload (read_chunk, &chunk, chunk.size, &format, &allocated,
                             base, 3, &retry);
      CHECK (rope && !retry && format.eol == EMACS_UTF8_CRLF);
      CHECK (emacs_rope_copied (rope) <= (shift ? block : 0));
      CHECK (allocated < 2 * block);
      CHECK (emacs_rope_span (base, size - 1, &n)
             == emacs_rope_span (rope, size + shift - 4, &n));
      struct emacs_rope *stale = NULL;
      if (wide)
        {
          /* Stat raced a file change.  A wrong hint cannot change the
             length, output or encoding, even for repeated content.  */
          format = (struct emacs_utf8_format) {EMACS_UTF8_AUTO, true};
          chunk = (struct emacs_utf8_chunk) {disk, size + shift + 1};
          stale = emacs_rope_reload_range (read_chunk, &chunk, SIZE_MAX,
                                           &format, &allocated, base, 3, size,
                                           size - shift, &retry);
          CHECK (stale && !retry && format.eol == EMACS_UTF8_CRLF);
        }
      memmove (disk + block - 1, disk + block, size + shift + 1 - block);
      CHECK (matches (rope, disk + 3, size + shift - 3));
      if (stale)
        {
          CHECK (matches (stale, disk + 3, size + shift - 3));
          emacs_rope_release (stale);
        }
      emacs_rope_release (rope);
    }
  struct emacs_utf8_format format = {EMACS_UTF8_AUTO, false};
  enum emacs_utf8_eol retry = EMACS_UTF8_AUTO;
  /* An insertion longer than the old document exhausts the forward
     cursor.  Keep the old version available for the matching suffix.  */
  size_t inserted = size + block;
  unsigned char *large = malloc (inserted + size);
  CHECK (large);
  memset (large, '!', inserted);
  memcpy (large + inserted, text, size);
  struct emacs_utf8_chunk chunk = {large, inserted + size};
  struct emacs_rope *grown = emacs_rope_reload_range (
    read_chunk, &chunk, chunk.size, &format, &allocated, base, 0, size,
    chunk.size, &retry);
  CHECK (grown && !retry && matches (grown, large, inserted + size));
  CHECK (emacs_rope_copied (grown) == inserted);
  CHECK (emacs_rope_span (base, 0, &n) == emacs_rope_span (grown, inserted, &n));
  emacs_rope_release (grown);
  free (large);

  format = (struct emacs_utf8_format) {EMACS_UTF8_AUTO, false};
  chunk = (struct emacs_utf8_chunk) {text, 2};
  CHECK (!emacs_rope_reload (read_chunk, &chunk, 2, &format, &allocated,
                             base, 0, &retry));
  CHECK (!retry && !allocated);
  text[1] = 'x';
  text[2] = 'x';
  text[0] = '\r';
  text[block - 1] = 'x';
  text[block + 1] = '\n';
  chunk = (struct emacs_utf8_chunk) {text, size};
  CHECK (!emacs_rope_reload (read_chunk, &chunk, size, &format, &allocated,
                             base, 0, &retry));
  CHECK (retry == EMACS_UTF8_LF && !allocated && format.eol == EMACS_UTF8_AUTO);
  emacs_rope_release (base);
  free (disk);
  free (text);
  return 0;
}

static int
reader_mixed_endings (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES, size = block * 12;
  unsigned char *text = malloc (size);
  CHECK (text);
  for (int pair = 0; pair <= 1; ++pair)
    {
      memset (text, 'a', size);
      text[100] = '\r';
      if (pair)
        text[101] = '\n';
      text[size - 1] = '\n';
      size_t allocated, n;
      struct emacs_rope *base = emacs_rope_from_utf8 (text, size, &allocated);
      CHECK (base);
      /* A change in the first block must not hide the preserved CR.
         Only the last byte validates our prediction.  */
      text[7] = 'b';
      struct emacs_utf8_chunk chunk = {text, size};
      struct emacs_utf8_format format = {EMACS_UTF8_AUTO, false};
      enum emacs_utf8_eol retry = EMACS_UTF8_AUTO;
      struct emacs_rope *rope = emacs_rope_reload (read_chunk, &chunk, size,
                                                  &format, &allocated, base,
                                                  0, &retry);
      CHECK (rope && !retry && format.eol == EMACS_UTF8_LF);
      CHECK (matches (rope, text, size) && emacs_rope_copied (rope) == block);
      CHECK (emacs_rope_span (base, size - 1, &n)
             == emacs_rope_span (rope, size - 1, &n));
      emacs_rope_release (rope);

      /* Remove the final LF.  The same evidence now predicts incorrectly.
         Neither the tentative data nor its coding may escape.  */
      format.eol = EMACS_UTF8_AUTO;
      chunk = (struct emacs_utf8_chunk) {text, size - 1};
      CHECK (!emacs_rope_reload (read_chunk, &chunk, size, &format, &allocated,
                                 base, 0, &retry));
      CHECK (retry == (pair ? EMACS_UTF8_CRLF : EMACS_UTF8_CR));
      CHECK (!allocated && format.eol == EMACS_UTF8_AUTO);
      chunk = (struct emacs_utf8_chunk) {text, size - 1};
      rope = emacs_rope_reload (read_chunk, &chunk, size, &format, &allocated,
                                base, 0, &retry);
      CHECK (rope && !retry && format.eol == (pair ? EMACS_UTF8_CRLF : EMACS_UTF8_CR));
      emacs_rope_release (base);
      if (pair)
        memmove (text + 100, text + 101, size - 102);
      else
        text[100] = '\n';
      CHECK (matches (rope, text, size - 1 - pair));
      emacs_rope_release (rope);
    }
  free (text);
  return 0;
}

static int
block_matching (void)
{
  const size_t n = EMACS_ROPE_BLOCK_BYTES;
  unsigned char *text = malloc (3 * n);
  CHECK (text);
  memset (text, 'a', 3 * n);
  memcpy (text + n - 2, "𠀀漢", 7);
  size_t allocated;
  struct emacs_rope *base = emacs_rope_from_utf8 (text, 3 * n, &allocated);
  CHECK (base);
  /* An exact pipe read can span leaves but cannot split a scalar.  */
  size_t origin, chars;
  CHECK (emacs_rope_match_bytes (base, n - 3, text + n - 3, 9, &origin, &chars));
  CHECK (origin == n - 3 && chars == 4);
  CHECK (!emacs_rope_match_bytes (base, n - 3, text + n - 3, 4, &origin, &chars));
  CHECK (!emacs_rope_match_bytes (base, n, text + n, 8, &origin, &chars));
  CHECK (!emacs_rope_match_bytes (base, SIZE_MAX, text, 1, &origin, &chars));
  CHECK (!emacs_rope_match_bytes (base, 1, text, SIZE_MAX, &origin, &chars));
  CHECK (!emacs_rope_match_bytes (base, 0, text, 0, &origin, &chars));
  CHECK (!emacs_rope_match_bytes (base, n - 2, text, 7, &origin, &chars));
  for (size_t before = 0; before <= 7; ++before)
    {
      size_t after = n - 11;
      size_t size = 3 * n - before - after;
      for (int change = 0; change < 2; ++change)
        {
          memcpy (text + n - 2, change ? "𠀁" : "𠀀", 4);
          struct emacs_rope *part = emacs_rope_from_utf8 (text + before, size, &allocated);
          CHECK (part);
          struct emacs_rope_match m = emacs_rope_match_block (base, part, before, after);
          if (change)
            {
              CHECK (m.prefix == n - 2 - before);
              CHECK (m.suffix == size - (n + 2 - before) - 2);
            }
          else
            CHECK (m.prefix == size - 5 && m.suffix == size - 5 && m.origin == before);
          CHECK (emacs_rope_common_edge (base, before, part, 0, size - 5, false)
                 == m.prefix);
          CHECK (emacs_rope_common_edge (base, before, part, 0, size - 5, true)
                 == m.suffix);
          m = emacs_rope_match_block (base, part, SIZE_MAX, SIZE_MAX);
          CHECK (!m.prefix && !m.suffix);
          emacs_rope_release (part);
        }
    }
  /* A common trailing continuation byte is not a common scalar.  */
  const unsigned char *a = (const unsigned char *) "漢";
  const unsigned char *b = (const unsigned char *) "\u7f22";
  struct emacs_rope *x = emacs_rope_from_utf8 (a, 3, &allocated);
  struct emacs_rope *y = emacs_rope_from_utf8 (b, 3, &allocated);
  CHECK (x && y);
  CHECK (!emacs_rope_common_edge (x, 0, y, 0, 1, true));
  CHECK (!emacs_rope_common_edge (x, 0, y, 0, 1, false));
  CHECK (!emacs_rope_common_edge (x, 0, x, 0, SIZE_MAX, true));
  CHECK (!emacs_rope_common_edge (x, 0, x, SIZE_MAX, 1, false));
  CHECK (!emacs_rope_common_edge (NULL, 0, x, 0, 1, true));
  CHECK (emacs_rope_common_edge (x, 0, x, 0, 1, true) == 1);
  struct emacs_rope_match m = emacs_rope_match_block (x, y, 0, 0);
  CHECK (!m.prefix && !m.suffix);
  emacs_rope_release (x);
  emacs_rope_release (y);
  emacs_rope_release (base);
  free (text);
  return 0;
}

static int
append_versions (void)
{
  /* A checkpoint may fall exactly at the old end or inside a new scalar.  */
  static const unsigned char row[] = "𠀀漢か\n한";
  const size_t width = sizeof row - 1;
  unsigned char text[20000];
  for (size_t initial = 1020; initial <= 1023; ++initial)
    {
      memset (text, 'a', initial);
      size_t allocated, bytes = initial, chars = initial, units = initial;
      struct emacs_rope *root = emacs_rope_from_utf8 (text, initial, &allocated);
      CHECK (root);
      struct emacs_rope *saved = NULL;
      for (size_t i = 0; i < 1000; ++i)
        {
          struct emacs_rope_edit_range edit = {chars, chars, row, width, 5};
          struct emacs_rope_delta change;
          struct emacs_rope *next = emacs_rope_edit (root, &edit, 1, &change, &allocated);
          CHECK (next && change.first_byte == bytes && change.last_byte == bytes
                 && change.offset == bytes && change.characters == 5);
          if (i == 1)
            {
              size_t a, b;
              CHECK (emacs_rope_span (root, 0, &a) == emacs_rope_span (next, 0, &b));
              CHECK (a == bytes && b == a + width && emacs_rope_copied (next) == width);
              saved = root;
            }
          else
            emacs_rope_release (root);
          root = next;
          memcpy (text + bytes, row, width);
          chars += 5;
          units += 6;
          bytes += width;
          size_t offset;
          CHECK (emacs_rope_byte_offset (root, chars - 1, &offset) && offset == bytes - 3);
          CHECK (emacs_rope_utf16_offset (root, chars - 1, &offset) && offset == units - 1);
          CHECK (emacs_rope_utf16_character (root, units - 1, &offset) && offset == chars - 1);
          CHECK (!emacs_rope_utf16_character (root, units - 5, &offset));
          if (!(i % 37))
            CHECK (matches (root, text, bytes));
        }
      CHECK (matches (root, text, bytes));
      CHECK (matches (saved, text, initial + width));
      /* A second branch from a retained prefix must get independent bytes.  */
      size_t end = initial + 5;
      struct emacs_rope_edit_range edit = {end, end, (const unsigned char *) "!", 1, 1};
      struct emacs_rope *branch = emacs_rope_edit (saved, &edit, 1, NULL, &allocated);
      CHECK (branch && matches (root, text, bytes));
      emacs_rope_release (root);
      emacs_rope_release (saved);
      text[initial + width] = '!';
      CHECK (matches (branch, text, initial + width + 1));
      emacs_rope_release (branch);
    }
  return 0;
}

/* Keep enough entries in the last page for a middle splice to normally
   retain it whole.  Neither its old end nor its old LF count is current.  */
static int
append_directory (void)
{
  enum { leaves = 41, width = 512, start = leaves * width };
  static const unsigned char row[] = "葛\U000e0100か\u3099한𠀀\n";
  enum { bytes = sizeof row - 1, chars = 7 };
  unsigned char text[start + 2 * bytes], copy[2 * bytes];
  memset (text, 'x', start);
  memcpy (text + start, row, bytes);
  memcpy (text + start + bytes, row, bytes);
  size_t allocated, pos;
  struct emacs_rope *piece = emacs_rope_from_utf8 (text, width, &allocated);
  CHECK (piece);
  const struct emacs_rope *parts[leaves];
  for (int i = 0; i < leaves; i++)
    parts[i] = piece;
  struct emacs_rope *root = emacs_rope_insert (NULL, 0, parts, leaves, &allocated);
  emacs_rope_release (piece);
  CHECK (root && matches (root, text, start));
  struct emacs_rope_edit_range edit = {start, start, row, bytes, chars};
  struct emacs_rope *first = emacs_rope_edit (root, &edit, 1, NULL, &allocated);
  emacs_rope_release (root);
  CHECK (first);
  edit.start = edit.end = start + chars;
  struct emacs_rope *next = emacs_rope_edit (first, &edit, 1, NULL, &allocated);
  CHECK (next && emacs_rope_shared_pages (next) == 2);
  CHECK (matches (first, text, start + bytes));
  emacs_rope_release (first);
  struct emacs_rope *view = emacs_rope_slice (next, 0, start + 2 * chars, &allocated);
  emacs_rope_release (next);
  CHECK (view && matches (view, text, sizeof text));
  CHECK (emacs_rope_copy (view, start, sizeof text, copy)
         && !memcmp (copy, text + start, sizeof copy));
  struct emacs_rope_range line;
  CHECK (emacs_rope_line_range (view, 1, &line)
         && line.start.byte == start + bytes && line.end.byte == sizeof text);
  CHECK (emacs_rope_line_at (view, start + chars + 1, &pos) && pos == 1);
  CHECK (emacs_rope_utf16_offset (view, start + chars + 2, &pos) && pos == start + 12);
  CHECK (!emacs_rope_utf16_character (view, start + 11, &pos));
  edit = (struct emacs_rope_edit_range) {3, 4, (const unsigned char *) "\n", 1, 1};
  root = emacs_rope_edit (view, &edit, 1, NULL, &allocated);
  emacs_rope_release (view);
  text[3] = '\n';
  CHECK (root && matches (root, text, sizeof text));
  emacs_rope_release (root);
  return 0;
}

static int
fragments (void)
{
  size_t allocated, n, m;
  static const unsigned char text[] = "a\xe4\xb8\xad" "b";
  static const unsigned char emoji[] = "\xf0\x9f\x98\x80";
  static const unsigned char expected[] = "a\xe4\xb8\xad"
    "\xf0\x9f\x98\x80\xf0\x9f\x98\x80" "b";
  struct emacs_rope *a = emacs_rope_capture (NULL, 3, text, 5, &allocated);
  struct emacs_rope *b = emacs_rope_capture (NULL, 1, emoji, 4, &allocated);
  CHECK (a && b);
  const unsigned char *begin, *end;
  const unsigned char *middle = emacs_rope_scalar (a, 1, &begin, &end);
  CHECK (middle == begin + 1 && end - begin == 5 && *middle == 0xe4);
  CHECK (!emacs_rope_scalar (a, 3, &begin, &end));
  const struct emacs_rope *parts[] = {b, b, NULL};
  CHECK (!emacs_rope_insert (a, 4, parts, 2, &allocated));
  CHECK (!emacs_rope_insert (a, 0, parts, 3, &allocated));
  CHECK (!emacs_rope_insert (NULL, 0, NULL, 1, &allocated));
  struct emacs_rope *both = emacs_rope_insert (NULL, 0, parts, 2, &allocated);
  CHECK (both && !emacs_rope_copied (both));
  parts[0] = both;
  struct emacs_rope *result = emacs_rope_insert (a, 2, parts, 1, &allocated);
  CHECK (result && !emacs_rope_copied (result));
  CHECK (emacs_rope_span (result, 0, &n) == emacs_rope_span (a, 0, &m));
  CHECK (emacs_rope_span (result, 12, &n) == emacs_rope_span (a, 4, &m));
  CHECK (emacs_rope_span (result, 4, &n) == emacs_rope_span (b, 0, &m));
  const unsigned char *leaf = emacs_rope_leaf (result, 7, &n, &m);
  CHECK (leaf && n == 4 && m == 8 && !memcmp (leaf, emoji, 4));
  CHECK (!emacs_rope_leaf (result, 13, &n, &m));
  CHECK (!emacs_rope_leaf (NULL, 0, &n, &m));
  CHECK (!emacs_rope_replace_range (a, 2, 1, a, 0, 1, &allocated));
  CHECK (!emacs_rope_replace_range (a, 0, 4, a, 0, 1, &allocated));
  CHECK (!emacs_rope_replace_range (a, 0, 1, a, 2, 1, &allocated));
  CHECK (!emacs_rope_replace_range (a, 0, 1, a, 2, 4, &allocated));
  struct emacs_rope *shared
    = emacs_rope_replace_range (a, 1, 2, result, 1, 4, &allocated);
  CHECK (shared && !emacs_rope_copied (shared) && emacs_rope_local (shared));
  CHECK (emacs_rope_span (shared, 4, &n) == emacs_rope_span (b, 0, &m));
  struct emacs_rope *self
    = emacs_rope_replace_range (a, 0, 2, a, 1, 3, &allocated);
  CHECK (self && !emacs_rope_copied (self));
  struct emacs_rope_piece pieces[] = {
    {NULL, 1, 3}, {text, 0, 1}, {NULL, 1, 2}
  };
  struct emacs_rope *mixed = emacs_rope_compose (a, pieces, 3, &allocated);
  CHECK (mixed && emacs_rope_copied (mixed) == 1);
  CHECK (emacs_rope_span (mixed, 0, &n) == middle);
  CHECK (emacs_rope_span (mixed, 5, &n) == middle);
  pieces[1].end = 2; /* Incomplete UTF-8.  */
  CHECK (!emacs_rope_compose (a, pieces, 3, &allocated) && !allocated);
  CHECK (!emacs_rope_compose (a, NULL, 1, &allocated));
  emacs_rope_release (both);
  emacs_rope_release (a);
  emacs_rope_release (b);
  CHECK (matches (result, expected, sizeof expected - 1));
  emacs_rope_release (result);
  CHECK (matches (shared, expected, sizeof expected - 1));
  CHECK (matches (self, (const unsigned char *) "\xe4\xb8\xad" "bb", 5));
  CHECK (matches (mixed, (const unsigned char *) "\xe4\xb8\xad" "ba\xe4\xb8\xad", 8));
  emacs_rope_release (mixed);
  emacs_rope_release (shared);
  emacs_rope_release (self);
  return 0;
}

static int
versions (void)
{
  enum { size = 32768 * 8, pos = 100001 };
  static unsigned char original[size], changed[size + 4];
  for (size_t i = 0; i < size; ++i)
    original[i] = i % 127;
  memcpy (changed, original, pos);
  memcpy (changed + pos, "\xf0\x9f\x98\x80", 4);
  memcpy (changed + pos + 4, original + pos, size - pos);

  size_t allocated, n, m;
  struct emacs_rope *a = emacs_rope_capture (NULL, size, original, size, &allocated);
  CHECK (a && allocated >= size && emacs_rope_copied (a) == size);
  struct emacs_rope *b = emacs_rope_capture (a, size + 1, changed, size + 4, &allocated);
  CHECK (b && allocated < size / 2 && emacs_rope_copied (b) == 32768 + 4);
  CHECK (!emacs_rope_local (b));
  struct emacs_rope_change insert = {pos, 0, 4}, remove = {pos, 4, 0};
  struct emacs_rope *local = emacs_rope_splice (a, size + 1, changed, size + 4,
                                                &insert, 1, &allocated);
  CHECK (local && emacs_rope_local (local) && matches (local, changed, size + 4));
  CHECK (emacs_rope_copied (local) == 32768 + 4);
  CHECK (emacs_rope_span (a, 21, &n) == emacs_rope_span (local, 21, &m));
  struct emacs_rope *restored = emacs_rope_splice (local, size, original, size,
                                                   &remove, 1, &allocated);
  emacs_rope_release (local);
  CHECK (restored && matches (restored, original, size));
  emacs_rope_release (restored);
  CHECK (!emacs_rope_splice (a, size, original, size, &insert, 1, &allocated));
  /* An invalid insertion must not escape even within a single leaf.  */
  changed[pos] = 0x80;
  insert.start = pos;
  CHECK (!emacs_rope_splice (a, size + 1, changed, size + 4, &insert, 1,
                              &allocated));
  changed[pos] = 0xf0;
  insert.start = SIZE_MAX;
  CHECK (!emacs_rope_splice (a, size + 1, changed, size + 4, &insert, 1,
                              &allocated));
  CHECK (emacs_rope_span (a, 21, &n) == emacs_rope_span (b, 21, &m));
  CHECK (emacs_rope_span (a, size - 7, &n) == emacs_rope_span (b, size - 3, &m));
  CHECK (n == m && m == 7);
  CHECK (matches (a, original, size) && matches (b, changed, size + 4));
  CHECK (!emacs_rope_capture (b, size, changed, size + 4, &allocated));
  CHECK (!emacs_rope_capture (b, size + 1, changed, pos + 1, &allocated));
  /* Inserting text at both ends must preserve all interior leaves,
     including a leaf containing a supplementary scalar.  */
  const unsigned char marker[] = {0, 'x'};
  struct emacs_rope_edit_range edits[] = {
    {0, 0, marker, 1, 1}, {0, 0, marker + 1, 1, 1},
    {size + 1, size + 1, marker, 2, 2}
  };
  struct emacs_rope_delta offsets[3];
  struct emacs_rope *p = emacs_rope_edit (b, edits, 3, offsets, &allocated);
  CHECK (p && offsets[0].offset == 0 && offsets[1].offset == 1 && offsets[2].offset == size + 6);
  CHECK (offsets[2].first_byte == size + 4 && offsets[2].last_byte == size + 4);
  CHECK (p && emacs_rope_copied (p) == 4);
  CHECK (emacs_rope_span (p, pos + 2, &n) == emacs_rope_span (b, pos, &m));
  CHECK (!memcmp (emacs_rope_span (p, 0, &n), marker, 2));
  CHECK (n == 2);
  CHECK (!memcmp (emacs_rope_span (p, size + 6, &n), marker, 2));
  struct emacs_rope_edit_range cut = {2, size + 3, NULL, 0, 0};
  struct emacs_rope *q = emacs_rope_edit (p, &cut, 1, offsets, &allocated);
  CHECK (q && offsets[0].first_byte == 2 && offsets[0].last_byte == size + 6);
  emacs_rope_release (p);
  const unsigned char expected[] = {0, 'x', 0, 'x'};
  CHECK (q && matches (q, expected, sizeof expected));
  emacs_rope_release (q);
  edits[0].end = 1;
  CHECK (!emacs_rope_edit (b, edits, 3, NULL, &allocated));
  edits[0].characters = 2;
  CHECK (!emacs_rope_edit (b, edits, 1, NULL, &allocated));
  /* Single edits are validated while indexing.  Batches must reject
     invalid pieces even when concatenating them would yield valid UTF-8.  */
  const unsigned char split[] = {0xc2, 0xa2, 'x'};
  struct emacs_rope_edit_range bad[] = {
    {1, 1, split, 1, 1}, {1, 1, split + 1, 2, 1}
  };
  CHECK (!emacs_rope_edit (b, bad, 1, NULL, &allocated));
  CHECK (!emacs_rope_edit (b, bad, 2, NULL, &allocated));
  bad[0].bytes = 3;
  CHECK (!emacs_rope_edit (b, bad, 1, NULL, &allocated));
  bad[0].text = NULL;
  CHECK (!emacs_rope_edit (b, bad, 1, NULL, &allocated));
  CHECK (matches (b, changed, size + 4));
  CHECK (!emacs_rope_edit (b, NULL, 1, NULL, &allocated));
  /* Two ordinary insertions shift the interior by one byte.  The
     second offset is in the coordinate system after the first edit.  */
  static unsigned char scattered[size + 2];
  scattered[0] = 'x';
  memcpy (scattered + 1, original, size);
  scattered[size + 1] = 'y';
  struct emacs_rope_change shifts[] = {{0, 0, 1}, {size + 1, 0, 1}};
  struct emacs_rope *r = emacs_rope_recapture (a, size + 2, scattered, size + 2,
                                               shifts, 2, &allocated);
  CHECK (r && matches (r, scattered, size + 2) && emacs_rope_copied (r) == 2);
  CHECK (emacs_rope_span (a, pos, &n) == emacs_rope_span (r, pos + 1, &m));
  emacs_rope_release (r);
  /* A later untracked change, an overflowing shift, and an invalid
     scalar must never be hidden by a stale hint.  */
  scattered[pos] = 'z';
  shifts[0].inserted = SIZE_MAX;
  r = emacs_rope_recapture (a, size + 2, scattered, size + 2,
                            shifts, 2, &allocated);
  CHECK (r && matches (r, scattered, size + 2));
  emacs_rope_release (r);
  shifts[0].inserted = 1;
  scattered[pos] = 0x80;
  CHECK (!emacs_rope_recapture (a, size + 2, scattered, size + 2,
                                shifts, 2, &allocated));
  CHECK (!allocated);
  emacs_rope_release (a);
  struct emacs_rope *c = emacs_rope_capture (b, size, original, size, &allocated);
  CHECK (c && matches (b, changed, size + 4));
  emacs_rope_release (b);
  CHECK (matches (c, original, size));
  struct emacs_rope *d = emacs_rope_capture (c, 0, NULL, 0, &allocated);
  CHECK (d && matches (d, NULL, 0));
  emacs_rope_release (d);
  emacs_rope_release (c);
  emacs_rope_release (NULL);
  return 0;
}

static int
byte_offsets (void)
{
  /* Compare sparse seeks with a linear walk over every scalar boundary,
     including sequences straddling KiB anchors and rope block edges.  */
  enum { count = 100000 };
  static unsigned char data[4 * count];
  static const unsigned char samples[][4] =
    {{0}, {0xc2, 0x80}, {0xe4, 0xb8, 0xad}, {0xf0, 0x9f, 0x98, 0x80}};
  size_t n = 0, allocated, byte;
  for (size_t i = 0; i < count; ++i)
    {
      size_t k = (i * 47 % 71) % 4;
      memcpy (data + n, samples[k], k + 1);
      n += k + 1;
    }
  struct emacs_rope *rope = emacs_rope_capture (NULL, count, data, n,
                                                &allocated);
  CHECK (rope);
  /* Include a shared boundary, a skipped interior and a final insertion.
     Compare the streaming cursor against independent index seeks.  */
  const struct emacs_rope_edit_range edits[] = {
    {0, 1, samples[3], 4, 1}, {1, 1, samples[1], 2, 1},
    {719, 80321, NULL, 0, 0}, {80322, 80329, samples[2], 3, 1},
    {count, count, samples[0], 1, 1}
  };
  enum { n_edits = sizeof edits / sizeof *edits };
  struct emacs_rope_delta changes[n_edits];
  struct emacs_rope *result = emacs_rope_edit (rope, edits, n_edits, changes, &allocated);
  CHECK (result);
  size_t consumed = 0, produced = 0;
  for (size_t i = 0; i < n_edits; ++i)
    {
      const struct emacs_rope_delta *d = &changes[i];
      CHECK (d->start == edits[i].start && d->end == edits[i].end);
      CHECK (d->characters == edits[i].characters && d->bytes == edits[i].bytes);
      CHECK (emacs_rope_byte_offset (rope, d->start, &byte) && byte == d->first_byte);
      CHECK (emacs_rope_byte_offset (rope, d->end, &byte) && byte == d->last_byte);
      produced += d->start - consumed;
      CHECK (emacs_rope_byte_offset (result, produced, &byte) && byte == d->offset);
      produced += d->characters;
      consumed = d->end;
    }
  emacs_rope_release (result);
  size_t character = 0, units = 0, pos;
  for (size_t i = 0; i < n; ++i)
    if ((data[i] & 0xc0) != 0x80)
      {
        CHECK (emacs_rope_utf16_offset (rope, character, &pos) && pos == units);
        CHECK (emacs_rope_utf16_character (rope, units, &pos) && pos == character);
        if (data[i] >= 0xf0)
          {
            CHECK (!emacs_rope_utf16_character (rope, ++units, &pos));
            CHECK (pos == character);
          }
        ++units;
        CHECK (emacs_rope_byte_offset (rope, character++, &byte) && byte == i);
      }
  for (size_t i = 0, scalar = 0; i < n; ++i)
    {
      if (i && (data[i] & 0xc0) != 0x80)
        ++scalar;
      CHECK (emacs_rope_character_at_byte (rope, i, &pos) && pos == scalar);
      size_t rounded = i, expected = i;
      while (expected < n && (data[expected] & 0xc0) == 0x80)
        ++expected;
      CHECK (emacs_rope_ceil_position (rope, &rounded, &pos));
      CHECK (rounded == expected && pos == scalar + (expected != i));
    }
  size_t eof = n, invalid = SIZE_MAX;
  CHECK (emacs_rope_ceil_position (rope, &eof, &pos) && eof == n && pos == count);
  CHECK (!emacs_rope_ceil_position (rope, &invalid, &pos));
  CHECK (invalid == SIZE_MAX && pos == count);
  CHECK (emacs_rope_character_at_byte (rope, n, &pos) && pos == count);
  CHECK (!emacs_rope_character_at_byte (rope, n + 1, &pos) && pos == count);
  CHECK (!emacs_rope_character_at_byte (rope, SIZE_MAX, &pos) && pos == count);
  CHECK (!emacs_rope_character_at_byte (NULL, 0, &pos));
  CHECK (!emacs_rope_character_at_byte (rope, 0, NULL));
  CHECK (emacs_rope_utf16_offset (rope, count, &pos) && pos == units);
  CHECK (emacs_rope_utf16_character (rope, units, &pos) && pos == count);
  CHECK (!emacs_rope_utf16_character (rope, units + 1, &pos) && pos == count);
  CHECK (!emacs_rope_utf16_offset (rope, SIZE_MAX, &pos) && pos == count);
  CHECK (!emacs_rope_utf16_offset (NULL, 0, &pos));
  CHECK (!emacs_rope_utf16_character (rope, 0, NULL));
  CHECK (emacs_rope_byte_offset (rope, count, &byte) && byte == n);
  CHECK (!emacs_rope_byte_offset (rope, count + 1, &byte) && byte == n);
  CHECK (!emacs_rope_byte_offset (rope, SIZE_MAX, &byte) && byte == n);
  CHECK (!emacs_rope_byte_offset (NULL, 0, &byte));
  CHECK (!emacs_rope_byte_offset (rope, 0, NULL));
  emacs_rope_release (rope);
  return 0;
}

static int
lines (void)
{
  /* The first line ends exactly at a page boundary.  The next line
     spans two entire pages without LF, then ends after a scalar.  */
  enum { page = 32 * EMACS_ROPE_BLOCK_BYTES, end = 3 * page };
  static unsigned char text[end + 6];
  memset (text, 'x', end);
  text[page - 1] = '\n';
  memcpy (text + end, "\xf0\x9f\x98\x80\n\n", 6);
  /* An isolated high byte cannot be skipped by an ASCII word scan.
     Check every byte value at each possible position within a word.  */
  unsigned char word[25];
  size_t allocation;
  for (size_t i = 1; i <= 8; ++i)
    for (int c = 0; c < 256; ++c)
      {
        memset (word, 'a', sizeof word);
        word[i] = c;
        CHECK (emacs_utf8_valid (word, sizeof word) == (c < 128));
        struct emacs_rope *root = emacs_rope_from_utf8 (word, sizeof word,
                                                        &allocation);
        CHECK ((root != NULL) == (c < 128));
        if (root)
          CHECK (matches (root, word, sizeof word));
        emacs_rope_release (root);
      }
  memset (word, '\n', sizeof word);
  word[0] = 'x';
  struct emacs_rope *dense = emacs_rope_from_utf8 (word, sizeof word, &allocation);
  CHECK (dense && matches (dense, word, sizeof word));
  emacs_rope_release (dense);
  CHECK (!emacs_rope_line_statistics (NULL).lines);
  size_t allocated, line;
  struct emacs_rope *a = emacs_rope_capture (NULL, end + 3, text, sizeof text,
                                             &allocated);
  CHECK (a && emacs_rope_line_feeds (a) == 3);
  CHECK (matches (a, text, sizeof text));
  CHECK (emacs_rope_line_statistics (a).longest == 2 * page + 4);
  struct emacs_rope_range r;
  CHECK (emacs_rope_line_range (a, 1, &r));
  CHECK (r.start.byte == page && r.start.character == page);
  CHECK (r.end.byte == end + 5 && r.end.character == end + 2);
  CHECK (emacs_rope_line_at (a, page - 1, &line) && line == 0);
  CHECK (emacs_rope_line_at (a, page, &line) && line == 1);
  CHECK (emacs_rope_line_at (a, end + 1, &line) && line == 1);
  CHECK (emacs_rope_line_at (a, end + 3, &line) && line == 3);
  CHECK (!emacs_rope_line_at (a, SIZE_MAX, &line) && line == 3);
  CHECK (!emacs_rope_line_range (a, SIZE_MAX, &r) && r.start.byte == page);
  CHECK (!emacs_rope_line_range (NULL, 0, &r));
  CHECK (!emacs_rope_line_at (NULL, 0, &line));
  struct emacs_rope_position hit;
  ptrdiff_t found;
  CHECK (emacs_rope_find_newline (a, 0, end + 2, 2, &found, &hit));
  CHECK (found == 2 && hit.byte == end + 5 && hit.character == end + 2);
  CHECK (emacs_rope_find_newline (a, end + 3, page, -2, &found, &hit));
  CHECK (found == -2 && hit.byte == end + 5 && hit.character == end + 2);
  CHECK (emacs_rope_find_newline (a, end + 3, page, PTRDIFF_MIN, &found, &hit));
  CHECK (found == -2 && hit.byte == page && hit.character == page);
  CHECK (emacs_rope_find_newline (a, 0, end + 1, PTRDIFF_MAX, &found, &hit));
  CHECK (found == 1 && hit.byte == end + 4 && hit.character == end + 1);
  CHECK (!emacs_rope_find_newline (a, 0, page, -1, &found, &hit));
  CHECK (!emacs_rope_find_newline (a, 0, SIZE_MAX, 1, &found, &hit));
  CHECK (!emacs_rope_find_newline (a, 0, page, 0, &found, &hit));
  CHECK (found == 1 && hit.character == end + 1);
  size_t stop;
  CHECK (emacs_rope_find_newline_bytes (a, 0, end + 2, 2, &found, &stop));
  CHECK (found == 1 && stop == end + 2);
  CHECK (emacs_rope_find_newline_bytes (a, end + 2, end + 6, 1, &found, &stop));
  CHECK (found == 1 && stop == end + 5);
  CHECK (emacs_rope_find_newline_bytes (a, end + 6, page, -2, &found, &stop));
  CHECK (found == -2 && stop == end + 5);
  CHECK (emacs_rope_find_newline_bytes (a, end + 6, 0, PTRDIFF_MIN, &found, &stop));
  CHECK (found == -3 && !stop);
  CHECK (!emacs_rope_find_newline_bytes (a, 0, page, 1, &found, NULL));
  CHECK (!emacs_rope_find_newline_bytes (a, 0, SIZE_MAX, 1, &found, &stop));
  CHECK (found == -3 && !stop);
  struct emacs_rope_edit_range edit = {0, 0, (const unsigned char *) "\n\n", 2, 2};
  struct emacs_rope *b = emacs_rope_edit (a, &edit, 1, NULL, &allocated);
  CHECK (b && emacs_rope_shared_pages (b) >= 2);
  struct emacs_line_statistics stats = emacs_rope_line_statistics (b);
  CHECK (stats.longest == 2 * page + 4 && stats.lines == 5);
  CHECK (stats.content_bytes == sizeof text - 3);
  emacs_rope_release (a);
  size_t pos;
  CHECK (emacs_rope_utf16_offset (b, end + 3, &pos) && pos == end + 4);
  CHECK (!emacs_rope_utf16_character (b, end + 3, &pos));
  CHECK (emacs_rope_utf16_character (b, end + 4, &pos) && pos == end + 3);
  CHECK (emacs_rope_line_range (b, 3, &r));
  CHECK (r.start.byte == page + 2 && r.end.character == end + 4);
  CHECK (emacs_rope_line_at (b, 2 * page, &line) && line == 3);
  CHECK (emacs_rope_line_range (b, 5, &r));
  CHECK (r.start.byte == end + 8 && r.end.byte == end + 8);
  emacs_rope_release (b);
  return 0;
}

static int
cut_versions (void)
{
  const unsigned char raw[] = "a漢𠀀\nb", changed[] = "z漢𠀀\nb";
  size_t bytes, handle, first, after, units;
  struct emacs_rope *base = emacs_rope_from_utf8 (raw, sizeof raw - 1, &bytes);
  CHECK (base);
  struct emacs_rope *source = emacs_rope_substitute (
    base, 0, 1, raw, changed, 1, &first, &after, &bytes);
  CHECK (source && emacs_rope_shared_pages (source) == 1);
  struct emacs_rope *part = base;
  CHECK (!emacs_rope_cut (source, 2, 6, &part, &bytes) && !part && !bytes);
  struct emacs_rope *rest = emacs_rope_cut (source, 1, 3, &part, &bytes);
  CHECK (rest && part && matches (part, raw + 1, 7));
  CHECK (matches (rest, (const unsigned char *) "z\nb", 3));
  struct emacs_rope *undo = emacs_rope_replace_range (rest, 1, 1, part, 0, 2,
                                                      &handle);
  CHECK (undo && matches (undo, changed, sizeof changed - 1));
  CHECK (emacs_rope_shared_pages (undo) == 1 && emacs_rope_local (undo));
  CHECK (emacs_rope_utf16_offset (undo, 3, &units) && units == 4);
  struct emacs_rope *again;
  struct emacs_rope *redo = emacs_rope_cut (undo, 1, 3, &again, &bytes);
  CHECK (redo && again && bytes == 2 * handle);
  CHECK (matches (again, raw + 1, 7) && matches (redo, (const unsigned char *) "z\nb", 3));
  emacs_rope_release (redo);
  emacs_rope_release (again);

  /* A different point, a partial fragment or a replacement of one
     entry in the same directory must all use ordinary insertion.  */
  struct emacs_rope *other = emacs_rope_replace_range (rest, 0, 0, part, 0, 2, &bytes);
  CHECK (other && matches (other, (const unsigned char *) "漢𠀀z\nb", 10));
  emacs_rope_release (other);
  other = emacs_rope_replace_range (rest, 1, 1, part, 1, 2, &bytes);
  CHECK (other && matches (other, (const unsigned char *) "z𠀀\nb", 7));
  emacs_rope_release (other);
  struct emacs_rope *branch = emacs_rope_substitute (
    rest, 0, 1, changed, raw, 1, &first, &after, &bytes);
  CHECK (branch && emacs_rope_shared_pages (branch) == 1);
  other = emacs_rope_replace_range (branch, 1, 1, part, 0, 2, &bytes);
  CHECK (other && matches (other, raw, sizeof raw - 1));
  emacs_rope_release (other);
  emacs_rope_release (branch);

  /* A fresh insertion can undo directly into both retained indexes,
     including the single-entry override in SOURCE.  */
  unsigned char payload[EMACS_ROPE_BLOCK_BYTES];
  memset (payload, 'x', sizeof payload);
  struct emacs_rope *input = emacs_rope_from_utf8 (payload, sizeof payload, &bytes);
  CHECK (input);
  const struct emacs_rope *parts[] = {input};
  for (int batch = 0; batch < 2; ++batch)
    {
      other = batch ? emacs_rope_insert (source, 2, parts, 1, &bytes)
        : emacs_rope_replace_range (source, 2, 2, input, 0, sizeof payload, &bytes);
      CHECK (other);
      redo = emacs_rope_cut (other, 2, 2 + sizeof payload, &again, &bytes);
      CHECK (redo && again && bytes == 2 * handle);
      CHECK (matches (redo, changed, sizeof changed - 1));
      CHECK (matches (again, payload, sizeof payload));
      struct emacs_rope *replay = emacs_rope_replace_range (
        redo, 2, 2, again, 0, sizeof payload, &bytes);
      CHECK (replay && bytes == handle);
      emacs_rope_release (replay);
      emacs_rope_release (again);
      emacs_rope_release (redo);
      emacs_rope_release (other);
    }
  other = emacs_rope_replace_range (source, 2, 2, input, 0, sizeof payload, &bytes);
  emacs_rope_release (input);
  redo = emacs_rope_cut (other, 2, 2 + sizeof payload, &again, &bytes);
  CHECK (redo && again && bytes > 2 * handle);
  CHECK (matches (redo, changed, sizeof changed - 1));
  CHECK (matches (again, payload, sizeof payload));
  emacs_rope_release (again);
  emacs_rope_release (redo);
  emacs_rope_release (other);

  /* BASE still owns the directory, but the override has expired.  */
  emacs_rope_release (source);
  emacs_rope_release (undo);
  other = emacs_rope_replace_range (rest, 1, 1, part, 0, 2, &bytes);
  CHECK (other && bytes > handle && matches (other, changed, sizeof changed - 1));
  emacs_rope_release (other);
  emacs_rope_release (part);
  emacs_rope_release (rest);
  emacs_rope_release (base);
  return 0;
}

static int
cut_mixed (void)
{
  enum { rows = 16384, n = rows * 8, first = 501, last = first + 22000 };
  static unsigned char data[n];
  for (size_t i = 0; i < rows; ++i)
    memcpy (data + i * 8, "𠀀aé\n", 8);
  size_t bytes;
  struct emacs_rope *original = emacs_rope_from_utf8 (data, n, &bytes);
  CHECK (original);
  struct emacs_rope *part;
  struct emacs_rope *rest = emacs_rope_cut (original, first, last, &part, &bytes);
  CHECK (rest && part && !emacs_rope_copied (rest) && !emacs_rope_copied (part));
  CHECK (matches (part, data + first / 4 * 8 + 4, (last - first) * 2));
  struct emacs_rope *split = emacs_rope_replace_range (rest, first, first, part,
                                                       0, last - first, &bytes);
  CHECK (split && matches (split, data, n) && !emacs_rope_copied (split));
  emacs_rope_release (rest);
  emacs_rope_release (part);
  emacs_rope_release (original);
  rest = emacs_rope_cut (split, first, last, &part, &bytes);
  CHECK (rest && part);
  struct emacs_rope *restored = emacs_rope_replace_range (
    rest, first, first, part, 0, last - first, &bytes);
  CHECK (restored && emacs_rope_shared_pages (restored) && matches (restored, data, n));
  emacs_rope_release (restored);
  emacs_rope_release (split);
  /* With no live original directory the retained pieces suffice.  */
  restored = emacs_rope_replace_range (rest, first, first, part, 0, last - first, &bytes);
  CHECK (restored && matches (restored, data, n));
  emacs_rope_release (restored);
  emacs_rope_release (part);
  emacs_rope_release (rest);
  return 0;
}

static int
whole_versions (void)
{
  /* The short trailing page exercises the usual repacking boundary.
     Full copies retain it as part of the immutable directory.  */
  enum { size = 65 * EMACS_ROPE_BLOCK_BYTES };
  static unsigned char text[size];
  memset (text, 'a', size);
  memcpy (text + size - 5, "\n\xf0\xa0\x80\x80", 5);
  size_t allocated, handle, byte, units;
  struct emacs_rope *empty = emacs_rope_from_utf8 (NULL, 0, &handle);
  struct emacs_rope *source = emacs_rope_from_utf8 (text, size, &allocated);
  CHECK (source && empty && allocated >= size);
  size_t chars = size - 3;
  struct emacs_rope *part = emacs_rope_slice (source, 0, chars, &allocated);
  CHECK (part && allocated == handle && emacs_rope_shared_pages (part) == 3);
  CHECK (!emacs_rope_local (part) && !emacs_rope_copied (part));
  CHECK (emacs_rope_copied (source) == size);
  emacs_rope_release (source);
  const struct emacs_rope *parts[] = {part};
  struct emacs_rope *loaded = emacs_rope_insert (NULL, 0, parts, 1, &allocated);
  CHECK (loaded && allocated == handle && emacs_rope_shared_pages (loaded) == 3);
  struct emacs_rope *restored
    = emacs_rope_replace_range (empty, 0, 0, part, 0, chars, &allocated);
  CHECK (restored && allocated == handle && emacs_rope_local (restored));
  emacs_rope_release (part);
  emacs_rope_release (empty);
  CHECK (emacs_rope_utf16_offset (restored, chars, &units) && units == chars + 1);
  CHECK (!emacs_rope_utf16_character (restored, chars, &units));
  CHECK (emacs_rope_byte_offset (restored, chars - 1, &byte) && byte == size - 4);
  struct emacs_rope_range line;
  CHECK (emacs_rope_line_range (restored, 1, &line) && line.start.byte == size - 4);
  const struct emacs_rope_edit_range edit = {0, 1, NULL, 0, 0};
  struct emacs_rope *edited = emacs_rope_edit (restored, &edit, 1, NULL, &allocated);
  emacs_rope_release (restored);
  CHECK (edited && matches (edited, text + 1, size - 1));
  CHECK (matches (loaded, text, size));
  emacs_rope_release (edited);
  for (int i = 0; i < 2000; ++i)
    {
      struct emacs_rope *next = emacs_rope_edit (loaded, NULL, 0, NULL, &allocated);
      CHECK (next && allocated == handle && emacs_rope_shared_pages (next) == 3);
      emacs_rope_release (loaded);
      loaded = next;
    }
  CHECK (matches (loaded, text, size));
  emacs_rope_release (loaded);
  return 0;
}

static int
pages (void)
{
  enum { size = 96 * EMACS_ROPE_BLOCK_BYTES, mid = size / 2 };
  static unsigned char text[size], edited[size + 5];
  for (size_t i = 0; i < size; ++i)
    text[i] = i % 127;
  size_t allocated, n, m;
  struct emacs_rope *a = emacs_rope_capture (NULL, size, text, size,
                                             &allocated);
  CHECK (a && !emacs_rope_shared_pages (a));
  const unsigned char emoji[] = {0xf0, 0x9f, 0x98, 0x80};
  memcpy (edited, emoji, 4);
  memcpy (edited + 4, text, size);
  edited[size + 4] = '\n';
  /* Insert at the end first, then at the beginning.  Only the directory
     offsets of the middle page change, by different byte and scalar deltas.  */
  struct emacs_rope_change changes[] = {{size, 0, 1}, {0, 0, 4}};
  struct emacs_rope *b = emacs_rope_splice (a, size + 2, edited, size + 5,
                                          changes, 2, &allocated);
  CHECK (b && emacs_rope_local (b) && emacs_rope_shared_pages (b) == 1);
  CHECK (emacs_rope_line_feeds (b) == emacs_rope_line_feeds (a) + 1);
  CHECK (emacs_rope_copied (b) == 2 * EMACS_ROPE_BLOCK_BYTES + 5);
  CHECK (emacs_rope_span (a, mid, &n) == emacs_rope_span (b, mid + 4, &m));
  CHECK (n == m);
  CHECK (matches (a, text, size));
  struct emacs_rope *verified
    = emacs_rope_recapture (a, size + 2, edited, size + 5,
                            changes, 2, &allocated);
  CHECK (verified && emacs_rope_shared_pages (verified) == 3);
  emacs_rope_release (a);
  CHECK (matches (verified, edited, size + 5));
  emacs_rope_release (verified);
  CHECK (matches (b, edited, size + 5));
  static unsigned char copy[size + 7];
  memset (copy, 0xff, sizeof copy);
  CHECK (!emacs_rope_copy (b, 2, 1, copy));
  CHECK (!emacs_rope_copy (b, 1, SIZE_MAX, copy));
  CHECK (!emacs_rope_copy (b, 0, 1, NULL));
  CHECK (!emacs_rope_copy (NULL, 0, 0, copy));
  CHECK (emacs_rope_copy (b, size + 5, size + 5, NULL));
  CHECK (copy[0] == 0xff);
  /* Partial first and last leaves, including a shared middle page.  */
  CHECK (emacs_rope_copy (b, 2, size - 1, copy + 1));
  CHECK (copy[0] == 0xff && copy[size - 2] == 0xff);
  CHECK (!memcmp (copy + 1, edited + 2, size - 3));
  CHECK (emacs_rope_copy (b, 0, size + 5, copy + 1));
  CHECK (!memcmp (copy + 1, edited, size + 5));
  CHECK (copy[0] == 0xff && copy[size + 6] == 0xff);
  struct emacs_rope_edit_range cuts[] = {
    {0, 1, NULL, 0, 0}, {size + 1, size + 2, NULL, 0, 0}
  };
  struct emacs_rope *c = emacs_rope_edit (b, cuts, 2, NULL, &allocated);
  CHECK (c && emacs_rope_shared_pages (c) >= 1);
  emacs_rope_release (b);
  CHECK (matches (c, text, size));
  changes[1].removed = SIZE_MAX;
  CHECK (!emacs_rope_splice (c, size, text, size, changes, 2, &allocated));
  CHECK (!allocated);
  emacs_rope_release (c);
  return 0;
}

#ifdef __APPLE__
static bool
page_info (const unsigned char *ptr, vm_page_info_basic_data_t *info)
{
  mach_msg_type_number_t count = VM_PAGE_INFO_BASIC_COUNT;
  return mach_vm_page_info (mach_task_self (), (uintptr_t) ptr,
                            VM_PAGE_INFO_BASIC, (vm_page_info_t) info,
                            &count) == KERN_SUCCESS;
}
#endif

static int
staging (void)
{
  size_t n = 5 * 1024 * 1024 + 17, allocated;
  unsigned char *copy = malloc (n + 3), *expected = malloc (n);
  CHECK (copy && expected);
  unsigned char *input = copy + 3;
  for (size_t i = 0; i < n; ++i)
    expected[i] = 'a' + i % 26;
  for (size_t i = 32767; i + 4 <= n; i += 32768)
    memcpy (expected + i, "\xf0\x9f\x98\x80", 4);
#if defined __APPLE__ || defined __linux__
  size_t page = getpagesize (), size = (n + 3 + page - 1) / page * page;
  unsigned char *area = mmap (NULL, size, PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANON, -1, 0);
  CHECK (area != MAP_FAILED);
  /* A probe can outlive the original input and its following edits.  */
  memcpy (area, expected, n);
  struct emacs_rope *sample = emacs_rope_binary_sample (area, n, &allocated);
  CHECK (sample && allocated >= n);
  memset (area, 0xff, n);
  CHECK (emacs_rope_copy (sample, 0, n, input) && !memcmp (input, expected, n));
  emacs_rope_release (sample);
  /* A raw visit transfers the private mapping, including invalid bytes.
     Its edited successor must keep the untouched windows alive.  */
  CHECK (!emacs_rope_binary_take_mapping (area, size, size + 1, &allocated)
         && !allocated && area[n - 1] == 0xff);
  sample = emacs_rope_binary_take_mapping (area, size, n, &allocated);
  CHECK (sample && allocated >= size && !emacs_rope_copied (sample));
  CHECK (emacs_rope_end (sample).byte == n && !emacs_rope_binary_utf8_p (sample));
  size_t window = 1024 * 1024;
  struct emacs_rope *edited = emacs_rope_binary_edit (
    sample, window - 1, window + 1, (const unsigned char *) "ab", 2, NULL, 0, &allocated);
  emacs_rope_release (sample);
  CHECK (edited && emacs_rope_copy (edited, 0, n, input));
  for (size_t i = 0; i < n; ++i)
    CHECK (input[i] == (i == window - 1 ? 'a' : i == window ? 'b' : 0xff));
  emacs_rope_release (edited);
  area = mmap (NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
  CHECK (area != MAP_FAILED);
  /* The first window ends inside this four-byte character.  */
  size_t cross = 1024 * 1024 - 5;
  memcpy (expected + cross, "\xf0\xa0\x80\x80", 4);
  memcpy (area + 3, expected, n);
  area[n + 2] = 0xff;
  CHECK (!emacs_rope_take_mapping (area, size, 3, n, SIZE_MAX, &allocated)
         && !allocated);
  area[n + 2] = expected[n - 1];
  CHECK (!emacs_rope_take_mapping (area, size, 3, n, n, &allocated) && !allocated);
  CHECK (!emacs_rope_take_mapping (area, size, size, n, SIZE_MAX, &allocated));
  CHECK (!memcmp (area + 3, expected, n));
  struct emacs_rope *root = emacs_rope_take_mapping (area, size, 3, n,
                                                    SIZE_MAX, &allocated);
  CHECK (root && allocated >= size && !emacs_rope_copied (root));
  size_t available;
  for (size_t i = 0; i < n; i += available)
    CHECK (emacs_rope_span (root, i, &available) == area + 3 + i && available);
  /* A leaf crossing a mapping boundary must retain both windows.  */
  size_t pos;
  CHECK (emacs_rope_character_at_byte (root, cross, &pos));
  struct emacs_rope *seam = emacs_rope_slice (root, pos, pos + 1, &allocated);
  CHECK (seam);

  /* A short payload inside a large reservation owns only its pages.
     Late rejection leaves both padding regions accessible to the caller.  */
  size_t reserve = 3 * window, offset = window + page - 2;
  unsigned char *padded = mmap (NULL, reserve, PROT_READ | PROT_WRITE,
                                MAP_PRIVATE | MAP_ANON, -1, 0);
  CHECK (padded != MAP_FAILED);
  padded[0] = padded[reserve - 1] = 42;
  memcpy (padded + offset, expected + cross, 4);
  CHECK (!emacs_rope_take_mapping (padded, reserve, offset, 3, 1, &allocated));
  CHECK (!emacs_rope_take_mapping (padded, reserve, SIZE_MAX, 4, 1, &allocated));
  CHECK (!emacs_rope_take_mapping (padded, reserve, offset, SIZE_MAX, 1, &allocated));
  CHECK (!emacs_rope_take_mapping (padded, reserve, offset, 0, 0, &allocated));
  CHECK (padded[0] == 42 && padded[reserve - 1] == 42);
  struct emacs_rope *tiny = emacs_rope_take_mapping (padded, reserve, offset,
                                                     4, 1, &allocated);
  CHECK (tiny && allocated >= 2 * page && allocated < window);
  size_t two_pages = allocated;
  unsigned char *one = mmap (NULL, page, PROT_READ | PROT_WRITE,
                             MAP_PRIVATE | MAP_ANON, -1, 0);
  CHECK (one != MAP_FAILED);
  memcpy (one, expected + cross, 4);
  struct emacs_rope *single = emacs_rope_take_mapping (one, page, 0, 4, 1, &allocated);
  CHECK (single && allocated + page == two_pages);
  emacs_rope_release (single);
  CHECK (emacs_rope_span (tiny, 0, &available) == padded + offset && available == 4);
  CHECK (matches (tiny, expected + cross, 4) && !emacs_rope_copied (tiny));
  emacs_rope_release (tiny);

  unsigned char *raw = mmap (NULL, size, PROT_READ | PROT_WRITE,
                             MAP_PRIVATE | MAP_ANON, -1, 0);
  CHECK (raw != MAP_FAILED);
  raw[3] = 'x';
  raw[4] = 0xc1;
  raw[5] = 0xbf;
  CHECK (!emacs_rope_take_mapping (raw, size, 3, 3, 2, &allocated)
         && !allocated);
  CHECK (!emacs_rope_storage_take_mapping (raw, size, 3, 3, 3, &allocated)
         && !allocated);
  struct emacs_rope *mixed
    = emacs_rope_storage_take_mapping (raw, size, 3, 3, 2, &allocated);
  CHECK (mixed && emacs_rope_has_byte8 (mixed) && !emacs_rope_copied (mixed));
  CHECK (!emacs_rope_slice (mixed, 0, 2, &allocated));
  emacs_rope_release (mixed);
#else
  struct emacs_rope *root = emacs_rope_from_utf8 (expected, n, &allocated);
  CHECK (root);
#endif
  memset (input, 'x', n);
  CHECK (matches (root, expected, n));
  CHECK (emacs_rope_materialize (root, n, n, NULL));
  CHECK (!emacs_rope_materialize (NULL, 0, n, input));
  CHECK (!emacs_rope_materialize (root, 1, 0, input));
  CHECK (!emacs_rope_materialize (root, 0, n + 1, input));
  CHECK (!emacs_rope_materialize (root, 0, n, NULL));
  CHECK (input[0] == 'x');
  /* The requested range has unaligned ends and spans many windows.  */
  CHECK (emacs_rope_materialize (root, 37, n - 9, input + 37));
  CHECK (input[36] == 'x' && input[n - 9] == 'x');
  CHECK (!memcmp (input + 37, expected + 37, n - 46));
#ifdef __APPLE__
  vm_page_info_basic_data_t source, frozen;
  size_t at = 5 * 512 * 1024;
  const unsigned char *view = emacs_rope_span (root, at, &available);
  CHECK (page_info (input + at, &source) && page_info (view, &frozen));
  if ((uintptr_t) copy % page == 0)
    CHECK (source.object_id == frozen.object_id && source.offset == frozen.offset);
  input[at] = '!';
  CHECK (page_info (input + at, &source) && page_info (view, &frozen));
  CHECK (source.object_id != frozen.object_id || source.offset != frozen.offset);
  CHECK (view[0] == expected[at]);
  /* Large copied runs can also restore shared pages.  The first write
     must detach the view without modifying either retained snapshot.  */
  unsigned char *dest = mmap (NULL, size, PROT_READ | PROT_WRITE,
                              MAP_PRIVATE | MAP_ANON, -1, 0);
  CHECK (dest != MAP_FAILED);
  struct emacs_rope *owned = emacs_rope_capture
    (NULL, emacs_rope_end (root).character, expected, n, &allocated);
  CHECK (owned && allocated >= n && emacs_rope_copied (owned) == n);
  CHECK (emacs_rope_materialize (owned, 0, n, dest));
  CHECK (!memcmp (expected, dest, n));
  view = emacs_rope_span (owned, at, &available);
  CHECK (page_info (dest + at, &source) && page_info (view, &frozen));
  CHECK (source.object_id == frozen.object_id && source.offset == frozen.offset);
  dest[at] ^= 1;
  CHECK (*view == expected[at] && matches (owned, expected, n));
  CHECK (!munmap (dest, size));
  emacs_rope_release (owned);
#endif
  /* A subsequent move can have a different page offset.  */
  CHECK (emacs_rope_materialize (root, 0, n - 1, input + 1));
  CHECK (!memcmp (input + 1, expected, n - 1));
  free (copy);
  struct emacs_rope *part = emacs_rope_slice (root, 500000, 3500000, &allocated);
  size_t first, last;
  CHECK (part && emacs_rope_byte_offset (root, 500000, &first)
         && emacs_rope_byte_offset (root, 3500000, &last));
  emacs_rope_release (root);
  CHECK (matches (part, expected + first, last - first));
  emacs_rope_release (part);
#if defined __APPLE__ || defined __linux__
  CHECK (matches (seam, expected + cross, 4));
  emacs_rope_release (seam);
#endif
  free (expected);
  return 0;
}

static struct emacs_utf8_chunk
map_run (void *context, struct emacs_utf8_chunk input, const unsigned char *next)
{
  const struct emacs_utf8_chunk *replacement = context;
  return next && *next == 'y' ? *replacement : input;
}

static int
mapping (void)
{
  enum { block = EMACS_ROPE_BLOCK_BYTES, size = 4 * block };
  static unsigned char text[size];
  memset (text, 'x', size);
  text[block] = 'y';
  size_t allocated, n, m;
  struct emacs_rope *base = emacs_rope_capture (NULL, size, text, size,
                                                &allocated);
  CHECK (base);
  struct emacs_utf8_chunk output = {(const unsigned char *) "\xff", 1};
  CHECK (!emacs_rope_map (base, block - 1, size, map_run, &output, &allocated));
  CHECK (!emacs_rope_map (base, 0, size + 1, map_run, &output, &allocated));
  CHECK (!emacs_rope_map (base, 0, size, NULL, &output, &allocated));
  CHECK (!emacs_rope_storage_map (base, block - 1, size, map_run, &output, &allocated));
  output = (struct emacs_utf8_chunk) {(const unsigned char *) "\xc1\xbf", 2};
  CHECK (!emacs_rope_map (base, block - 1, size, map_run, &output, &allocated));
  struct emacs_rope *mixed = emacs_rope_storage_map (
    base, block - 1, size, map_run, &output, &allocated);
  CHECK (mixed && emacs_rope_has_byte8 (mixed) && emacs_rope_copied (mixed) == 2);
  CHECK (!emacs_rope_map (mixed, 0, size, map_run, &output, &allocated));
  output = (struct emacs_utf8_chunk) {(const unsigned char *) "x", 1};
  struct emacs_rope *restored = emacs_rope_storage_map (
    mixed, block - 1, size, map_run, &output, &allocated);
  CHECK (restored && !emacs_rope_has_byte8 (restored) && matches (restored, text, size));
  emacs_rope_release (restored);
  emacs_rope_release (mixed);
  output = (struct emacs_utf8_chunk) {(const unsigned char *) "AB", 2};
  struct emacs_rope *result = emacs_rope_map (base, block - 1, size - 1,
                                               map_run, &output, &allocated);
  CHECK (result && emacs_rope_copied (result) == 2);
  CHECK (emacs_rope_span (result, block + 1, &n) == emacs_rope_span (base, block, &m));
  CHECK (matches (base, text, size));
  emacs_rope_release (base);
  unsigned char edge[4];
  CHECK (emacs_rope_end (result).character == size + 1);
  CHECK (emacs_rope_copy (result, block - 2, block + 2, edge));
  CHECK (!memcmp (edge, "xABy", 4));
  emacs_rope_release (result);
  return 0;
}

static int
interior_directory (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES, size = 99 * block;
  size_t at = block * 33 + 19, tail = 90 * block + 7;
  unsigned char *text = malloc (size + 64), *copy = malloc (size + 64);
  CHECK (text && copy);
  memset (text, 'x', size);
  text[at + 11] = text[tail] = '\n';
  size_t alloc;
  struct emacs_rope *root = emacs_rope_from_utf8 (text, size, &alloc);
  CHECK (root);
  /* Create the small cursor leaf, then grow and shrink it across the
     directory's original extent.  The second LF is in a later page.  */
  static const struct { const char *s; size_t chars, units, feeds; } edits[] = {
    {"1234567", 7, 7, 0}, {"中\n😀\nxyz", 7, 8, 2}, {"", 0, 0, 0},
    {"😀", 1, 2, 0}, {"\n\n", 2, 2, 2}, {"ab中𠀀\n", 5, 6, 1}
  };
  size_t old_bytes = 0, old_chars = 0;
  for (size_t i = 0; i < sizeof edits / sizeof *edits; ++i)
    {
      size_t bytes = strlen (edits[i].s), chars = edits[i].chars;
      const unsigned char *s = (const unsigned char *) edits[i].s;
      struct emacs_rope_edit_range edit = {at, at + old_chars, s, bytes, chars};
      struct emacs_rope_delta delta;
      struct emacs_rope *next = emacs_rope_edit (root, &edit, 1, &delta, &alloc);
      CHECK (next && (!i || alloc < 2048));
      CHECK (delta.first_byte == at && delta.last_byte == at + old_bytes
             && delta.offset == at && delta.bytes == bytes);
      CHECK (matches (root, text, size + old_bytes));
      memmove (text + at + bytes, text + at + old_bytes, size - at);
      memcpy (text + at, s, bytes);
      CHECK (matches (next, text, size + bytes));
      CHECK (emacs_rope_copy (next, 0, size + bytes, copy));
      CHECK (!memcmp (copy, text, size + bytes));
      const size_t offsets[] = {at, at + 12, 34 * block, 64 * block, tail + 1, size};
      for (size_t j = 0; j < sizeof offsets / sizeof *offsets; ++j)
        {
          size_t pos = offsets[j], value;
          CHECK (emacs_rope_byte_offset (next, pos + chars, &value)
                 && value == pos + bytes);
          CHECK (emacs_rope_character_at_byte (next, pos + bytes, &value)
                 && value == pos + chars);
          CHECK (emacs_rope_utf16_offset (next, pos + chars, &value)
                 && value == pos + edits[i].units);
          CHECK (emacs_rope_utf16_character (next, pos + edits[i].units, &value)
                 && value == pos + chars);
          CHECK (emacs_rope_line_at (next, pos + chars, &value)
                 && value == edits[i].feeds + (pos > at + 11) + (pos > tail));
        }
      struct emacs_rope_range range;
      CHECK (emacs_rope_line_range (next, edits[i].feeds + 1, &range));
      CHECK (range.start.byte == at + bytes + 12 && range.start.character == at + chars + 12);
      CHECK (emacs_rope_line_range (next, edits[i].feeds + 2, &range));
      CHECK (range.start.byte == tail + bytes + 1 && range.start.character == tail + chars + 1);
      emacs_rope_release (root);
      root = next;
      old_bytes = bytes;
      old_chars = chars;
    }
  /* Editing a large leaf must preserve the earlier override.  */
  struct emacs_rope_edit_range last = {tail + old_chars, tail + old_chars + 1,
                                       (const unsigned char *) "!", 1, 1};
  struct emacs_rope *folded = emacs_rope_storage_edit (root, &last, false, &alloc);
  text[tail + old_bytes] = '!';
  CHECK (folded && matches (folded, text, size + old_bytes));
  emacs_rope_release (root);
  emacs_rope_release (folded);
  free (text);
  free (copy);
  return 0;
}

/* Keep simultaneous edits in one page and across page boundaries.
   Visit slots out of order, then force the ninth slot to repack.  */
static int
cursor_directory (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES, n = 76 * block;
  const size_t blocks[] = {1, 2, 3, 30, 31, 32, 33, 60, 72};
  const unsigned order[] = {5, 1, 3, 6, 2, 0, 7, 4, 8};
  unsigned char *text = malloc (n + 128), *copy = malloc (n + 128);
  CHECK (text && copy);
  memset (text, 'x', n);
  size_t alloc, length = n;
  struct emacs_rope *root = emacs_rope_from_utf8 (text, n, &alloc);
  CHECK (root);
  /* Split the large leaves away from their edges.  */
  for (size_t i = 9; i-- > 0; )
    {
      size_t at = blocks[i] * block + 2049;
      struct emacs_rope_edit_range edit = {at, at, (const unsigned char *) "a", 1, 1};
      struct emacs_rope *next = emacs_rope_edit (root, &edit, 1, NULL, &alloc);
      CHECK (next && emacs_rope_copied (next) <= 2);
      memmove (text + at + 1, text + at, length++ - at);
      text[at] = 'a';
      emacs_rope_release (root);
      root = next;
    }
  const unsigned char payload[] = "中\n😀";
  bool wide[9] = {false};
  for (size_t step = 0; step < 36; ++step)
    {
      size_t i = order[step % 9], earlier = 0;
      for (size_t j = 0; j < i; ++j)
        earlier += wide[j];
      size_t at = blocks[i] * block + 2049 + i;
      size_t pos = at + earlier * 2, byte = at + earlier * 7;
      size_t old = wide[i] ? 8 : 1, bytes = wide[i] ? 1 : 8;
      struct emacs_rope_edit_range edit = {
        pos, pos + (wide[i] ? 3 : 1), wide[i] ? (const unsigned char *) "a" : payload,
        bytes, wide[i] ? 1 : 3
      };
      struct emacs_rope_delta delta;
      struct emacs_rope *next = emacs_rope_edit (root, &edit, 1, &delta, &alloc);
      CHECK (next && delta.first_byte == byte && delta.last_byte == byte + old);
      if (step < 8)
        CHECK (alloc < 4096 && emacs_rope_shared_pages (next) >= 3);
      CHECK (matches (root, text, length));
      memmove (text + byte + bytes, text + byte + old, length - byte - old);
      memcpy (text + byte, edit.text, bytes);
      length = length - old + bytes;
      wide[i] = !wide[i];
      CHECK (matches (next, text, length));
      CHECK (emacs_rope_copy (next, 0, length, copy) && !memcmp (text, copy, length));
      size_t feeds = 0;
      for (size_t j = 0; j < 9; ++j)
        {
          size_t original = blocks[j] * block + 2049 + j, value;
          size_t scalar = original + feeds * 2, offset = original + feeds * 7;
          CHECK (emacs_rope_byte_offset (next, scalar, &value) && value == offset);
          CHECK (emacs_rope_character_at_byte (next, offset, &value) && value == scalar);
          CHECK (emacs_rope_utf16_offset (next, scalar, &value) && value == scalar + feeds);
          CHECK (emacs_rope_utf16_character (next, scalar + feeds, &value) && value == scalar);
          CHECK (emacs_rope_line_at (next, scalar, &value) && value == feeds);
          if (wide[j])
            {
              struct emacs_rope_range range;
              ++feeds;
              CHECK (emacs_rope_line_range (next, feeds, &range));
              CHECK (range.start.byte == offset + 4 && range.start.character == scalar + 2);
            }
        }
      emacs_rope_release (root);
      root = next;
    }
  emacs_rope_release (root);
  free (copy);
  free (text);
  return 0;
}

static int
observable_substitution (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES, size = 70 * block;
  const size_t at = block + 17, tail = 50 * block + 5;
  unsigned char *text = malloc (size);
  CHECK (text);
  memset (text, 'a', size);
  text[at + 2] = text[tail] = '\n';
  size_t n, first, after, line;
  struct emacs_rope *root = emacs_rope_from_utf8 (text, size, &n);
  CHECK (root);
  /* Move the feed count above and below the directory's original
     value, then fold the override into a page on a distant edit.  */
  const size_t offsets[] = {at, at + 1, at + 3, at + 2, at + 1, at, tail + 2};
  const unsigned char edits[] = "\n\nbaaa\n";
  for (size_t i = 0; i < sizeof edits - 1; ++i)
    {
      size_t pos = offsets[i];
      struct emacs_rope *next = emacs_rope_substitute (
        root, pos, pos + 1, text + pos, edits + i, 1, &first, &after, &n);
      CHECK (next && first == pos && after == pos + 1);
      CHECK (emacs_rope_copied (next) <= 256 && matches (root, text, size));
      text[pos] = edits[i];
      CHECK (matches (next, text, size));
      size_t feeds = (text[at] == '\n') + (text[at + 1] == '\n')
                     + (text[at + 2] == '\n');
      CHECK (emacs_rope_line_at (next, tail, &line) && line == feeds);
      struct emacs_rope_range range;
      CHECK (emacs_rope_line_range (next, feeds + 1, &range));
      CHECK (range.start.byte == tail + 1 && range.start.character == tail + 1);
      emacs_rope_release (root);
      root = next;
    }
  emacs_rope_release (root);
  free (text);
  return 0;
}

static int
substitution (void)
{
  const size_t n = 4 * EMACS_ROPE_BLOCK_BYTES;
  unsigned char *text = malloc (n);
  CHECK (text);
  memset (text, 'x', n);
  text[0] = text[1] = text[n - 2] = text[n - 1] = 'a';
  size_t allocated, first, after;
  const unsigned char a[] = "a", lf[] = "\n", bad[] = {0xff};
  struct emacs_rope *base = emacs_rope_capture (NULL, n, text, n, &allocated);
  CHECK (base && emacs_rope_find_scalar (base, 2, n, a, 1) == n - 2);
  CHECK (emacs_rope_find_scalar_run (base, 1, n, text + 2, 1, &after) == 2
         && after == n - 2);
  CHECK (emacs_rope_find_scalar_run (base, 1, n - 3, text + 2, 1, &after) == 2
         && after == n - 3);
  CHECK (emacs_rope_find_scalar_run (base, 2, n - 2, a, 1, &after) == n - 2
         && after == n - 2);
  CHECK (!emacs_rope_substitute (base, 0, n, a, bad, 1, &first, &after, &allocated));
  CHECK (!emacs_rope_substitute (base, 0, n + 1, a, lf, 1, &first, &after, &allocated));
  struct emacs_rope *next = emacs_rope_substitute (base, 1, n - 1, a, lf, 1,
                                                   &first, &after, &allocated);
  CHECK (next && first == 1 && after == n - 1);
  CHECK (emacs_rope_copied (next) == 2 * EMACS_ROPE_BLOCK_BYTES);
  CHECK (matches (base, text, n));
  emacs_rope_release (base);
  text[1] = text[n - 2] = '\n';
  CHECK (matches (next, text, n));
  struct emacs_rope *same = emacs_rope_substitute (next, 1, n - 1, a, lf, 1,
                                                   &first, &after, &allocated);
  CHECK (same && first == n - 1 && after == first && !emacs_rope_copied (same));
  emacs_rope_release (next);
  CHECK (matches (same, text, n));
  emacs_rope_release (same);
  free (text);
  return 0;
}

static int
escape_counts (void)
{
  /* Cross multiple pages and split scalar boundaries at checkpoints.
     Each row has two escapes, one surrogate pair and one line feed.  */
  enum { rows = 240000, chars = 5 * rows, bytes = 10 * rows };
  unsigned char *data = malloc (bytes);
  CHECK (data);
  for (size_t i = 0; i < rows; ++i)
    memcpy (data + 10 * i, "a\300\200\301\277𠀀\n", 10);
  size_t alloc;
  struct emacs_rope *root = emacs_rope_storage_copy (
    NULL, 0, 0, (struct emacs_utf8_chunk) {data, bytes}, false, chars, bytes, &alloc);
  free (data);
  CHECK (root);
  struct emacs_unicode_output utf8 = {0};
  struct emacs_unicode_output utf16 = {.utf16 = true, .eol = EMACS_UTF8_CRLF};
  const size_t octets[] = {0, 1, 2, 3, 7}, units[] = {0, 1, 3, 5, 7};
  for (size_t i = 0; i < 8192; ++i)
    {
      size_t a = (i * 2017) % chars, b = a + (i * 337) % (chars - a + 1);
      size_t n = (b / 5 - a / 5) * 8 + octets[b % 5] - octets[a % 5];
      size_t u = (b / 5 - a / 5) * 9 + units[b % 5] - units[a % 5];
      CHECK (emacs_rope_storage_encoded_size (root, a, b, utf8, 0) == n);
      CHECK (emacs_rope_storage_encoded_size (root, a, b, utf16, 0x10000) == 2 * u);
    }
  const size_t rounded[] = {0, 1, 2, 3, 4, 4, 4, 4};
  for (size_t i = 0; i < 8 * rows; i += 31)
    CHECK (emacs_decode_position (root, i) == (i / 8) * 5 + rounded[i % 8]);
  CHECK (emacs_decode_position (root, 8 * rows) == chars);
  struct emacs_rope *step = emacs_rope_storage_batch_step (
    root, 10 * 120001 + 3, root, 10 * 70001 + 3, &alloc);
  CHECK (step);
  for (size_t i = 0; i < 8 * (rows + 50000); i += 127)
    CHECK (emacs_decode_position (step, i) == (i / 8) * 5 + rounded[i % 8]);
  emacs_rope_release (step);
  struct emacs_rope *out = emacs_rope_storage_export_binary (
    root, 8 * rows, NULL, 0, &alloc);
  emacs_rope_release (root);
  CHECK (out && emacs_rope_end (out).byte == 8 * rows);
  unsigned char row[8];
  for (size_t i = 0; i < rows; i += 79)
    {
      CHECK (emacs_rope_copy (out, i * 8, i * 8 + 8, row));
      CHECK (!memcmp (row, "a\200\377𠀀\n", 8));
    }
  emacs_rope_release (out);
  return 0;
}

static int
binary_export (void)
{
  enum { chars = 3 * EMACS_ROPE_BLOCK_BYTES, bytes = chars + 5,
         mask = (bytes + 7) / 8 };
  unsigned char input[bytes], output[bytes + 1], forced[mask] = {0}, raw[mask];
  size_t allocated;
  memset (input, 'a', bytes);
  /* Two escapes spelling a valid scalar, an astral scalar just before
     a checkpoint, a pure leaf with a wide scalar, and an escaped EOF.  */
  memcpy (input, "\303\251", 2);
  forced[0] = 3;
  memcpy (input + 255, "\360\240\200\200", 4);
  memcpy (input + chars / 2 + 3, "\344\270\255", 3);
  input[bytes - 1] = 255;
  forced[mask - 1] = 1u << ((bytes - 1) % 8);
  struct emacs_utf8_chunk chunk = {input, bytes};
  struct emacs_rope *root = emacs_rope_storage_decode_binary (
    chunk, forced, mask, &allocated);
  CHECK (root && emacs_rope_end (root).character == chars);
  memset (raw, 255, mask);
  struct emacs_rope *binary = emacs_rope_storage_export_binary (
    root, bytes, raw, mask, &allocated);
  CHECK (binary && emacs_rope_copied (binary) < bytes);
  CHECK (!memcmp (raw, forced, mask));
  struct emacs_rope *restored = emacs_rope_storage_decode_view (
    binary, raw, mask, &allocated);
  CHECK (restored && emacs_rope_copied (restored) < bytes);
  CHECK (emacs_rope_end (restored).character == chars);
  CHECK (emacs_decode_position (binary, 0) == SIZE_MAX);
  struct emacs_unicode_output utf8 = {0};
  for (size_t pos = 0; pos <= chars; ++pos)
    {
      size_t offset = pos + (pos >= 256 ? 3 : 0) + (pos > chars / 2 ? 2 : 0);
      CHECK (emacs_decode_position (root, offset) == pos);
      CHECK (emacs_decode_position (restored, offset) == pos);
      CHECK (emacs_rope_storage_encoded_size (root, 0, pos, utf8, 0) == offset);
      CHECK (emacs_rope_storage_encoded_size (root, pos, chars, utf8, 0) == bytes - offset);
    }
  CHECK (emacs_decode_position (root, bytes + 1) == SIZE_MAX);
  CHECK (!emacs_rope_storage_export_binary (root, bytes, raw, mask - 1, &allocated));
  CHECK (!emacs_rope_storage_export_binary (root, bytes - 1, NULL, 0, &allocated));
  CHECK (!emacs_rope_storage_export_binary (root, bytes + 1, NULL, 0, &allocated));
  emacs_rope_release (root);
  CHECK (emacs_rope_copy (binary, 0, bytes, output));
  CHECK (!memcmp (input, output, bytes));
  emacs_rope_release (binary);
  CHECK (emacs_rope_storage_encode_exact (
    restored, 0, emacs_rope_end (restored).byte, utf8, 0, output, bytes));
  CHECK (!memcmp (input, output, bytes));
  emacs_rope_release (restored);
  return 0;
}

static int
decode_fragmented (void)
{
  /* Four independent one-byte leaves form a valid scalar. A forced
     escape on a continuation invalidates the entire sequence. */
  const unsigned char bytes[] = {0xf0, 0xa0, 0x80, 0x80, 0xff, 'x'};
  size_t allocated;
  struct emacs_rope *root = emacs_rope_from_utf8 (NULL, 0, &allocated);
  for (size_t i = sizeof bytes; i; --i)
    {
      struct emacs_rope *next = emacs_rope_binary_edit (
        root, 0, 0, bytes + i - 1, 1, NULL, 0, &allocated);
      CHECK (next);
      emacs_rope_release (root);
      root = next;
    }
  CHECK (!emacs_rope_binary_as_utf8 (root, &allocated) && !allocated);
  struct emacs_rope *valid = emacs_rope_binary_edit (
    root, 4, 5, NULL, 0, NULL, 0, &allocated);
  CHECK (valid);
  struct emacs_rope *unicode = emacs_rope_binary_as_utf8 (valid, &allocated);
  emacs_rope_release (valid);
  CHECK (unicode && emacs_rope_copied (unicode) == 4);
  CHECK (matches (unicode, (const unsigned char *) "𠀀x", 5));
  emacs_rope_release (unicode);
  for (unsigned char mask = 0; mask < 16; ++mask)
    {
      struct emacs_rope *decoded = emacs_rope_storage_decode_view (
        root, &mask, 1, &allocated);
      CHECK (decoded && emacs_rope_end (decoded).character == (mask ? 6 : 3));
      for (size_t i = 0; i <= sizeof bytes; ++i)
        CHECK (emacs_decode_position (decoded, i)
               == (mask || !i ? i : i <= 4 ? 1 : i - 3));
      emacs_rope_release (decoded);
    }
  emacs_rope_release (root);
  return 0;
}

static int
strict_sample (void)
{
  enum { block = EMACS_ROPE_BLOCK_BYTES, size = block * 2 + 11 };
  unsigned char *input = malloc (size);
  CHECK (input);
  for (size_t split = 0; split <= 4; ++split)
    {
      memset (input, 'a', size);
      memcpy (input + block - split, "𠀀", 4);
      size_t allocated, available;
      struct emacs_rope *sample = emacs_rope_binary_sample (input, size, &allocated);
      CHECK (sample);
      struct emacs_rope *text = emacs_rope_binary_as_utf8 (sample, &allocated);
      CHECK (text && emacs_rope_copied (text) == (split && split < 4 ? 4 : 0));
      const unsigned char *first = emacs_rope_span (sample, 0, &available);
      CHECK (first && emacs_rope_span (text, 0, &available) == first);
      emacs_rope_release (sample);
      CHECK (matches (text, input, size));
      emacs_rope_release (text);
      input[block - split + 2] = 0xff;
      sample = emacs_rope_binary_sample (input, size, &allocated);
      CHECK (sample && !emacs_rope_binary_as_utf8 (sample, &allocated) && !allocated);
      CHECK (*emacs_rope_span (sample, block - split + 2, &available) == 0xff);
      emacs_rope_release (sample);
    }
  free (input);
  return 0;
}

static int
binary_decode (void)
{
  /* Preserve stray, surrogate and truncated bytes at every alignment.  */
  unsigned char input[128], output[128], raw[16] = {0};
  memset (input, 'a', sizeof input);
  memcpy (input + 63, "\360\240\200\200\377\355\240\200\303\251", 10);
  input[127] = 0xc2;
  struct emacs_unicode_output format = {.eol = EMACS_UTF8_LF};
  size_t allocated;
  for (int forced = 0; forced < 2; ++forced)
    {
      if (forced)
        raw[71 / 8] = 1u << (71 % 8);
      for (size_t offset = 0; offset < 64; ++offset)
        {
          unsigned char padded[sizeof input + 64];
          memcpy (padded + offset, input, sizeof input);
          struct emacs_utf8_chunk chunk = {padded + offset, sizeof input};
          struct emacs_rope *root = emacs_rope_storage_decode_binary (
            chunk, raw, sizeof raw, &allocated);
          CHECK (root && emacs_rope_has_byte8 (root));
          CHECK (emacs_rope_end (root).character == 124 + forced);
          for (size_t i = 0; i <= sizeof input; ++i)
            {
              size_t pos = i < 64 ? i : i < 67 ? 64 : i - 3;
              if (!forced && i >= 73)
                --pos;
              CHECK (emacs_decode_position (root, i) == pos);
            }
          CHECK (emacs_rope_storage_encode_exact (
            root, 0, emacs_rope_end (root).byte, format, 0, output, sizeof output));
          CHECK (!memcmp (input, output, sizeof input));
          emacs_rope_release (root);
        }
    }
  struct emacs_utf8_chunk all = {input, sizeof input};
  CHECK (!emacs_rope_storage_decode_binary (all, raw, 15, &allocated));
  CHECK (emacs_decode_position (NULL, 0) == SIZE_MAX);
  return 0;
}

static int
raw_decode (void)
{
  size_t n = EMACS_ROPE_BLOCK_BYTES / 2, allocated;
  unsigned char *data = malloc (n + 4);
  CHECK (data);
  memset (data, 255, n - 1);
  memcpy (data + n - 1, "\r\n\200\r\n", 5);
  struct emacs_rope *raw = emacs_rope_storage_from_raw (
    data, n + 4, EMACS_UTF8_LF, &allocated);
  struct emacs_rope *dos = emacs_rope_storage_from_raw (
    data, n + 4, EMACS_UTF8_CRLF, &allocated);
  free (data);
  CHECK (raw && dos && emacs_rope_has_byte8 (dos));
  CHECK (!emacs_rope_decode_crlf (raw, &allocated));
  CHECK (!emacs_rope_slice (raw, 0, n + 4, &allocated));
  struct emacs_rope *slice = emacs_rope_storage_slice (raw, 1, n + 4, &allocated);
  emacs_rope_release (raw);
  CHECK (slice);
  struct emacs_rope *decoded = emacs_rope_storage_decode_crlf (slice, &allocated);
  emacs_rope_release (slice);
  CHECK (decoded && emacs_rope_end (decoded).character == n + 1);
  CHECK (emacs_rope_end (dos).character == n + 2);
  CHECK (emacs_rope_common_edge (dos, 1, decoded, 0, n + 1, false) == n + 1);
  unsigned char tail[6];
  CHECK (emacs_rope_materialize (decoded, 2 * n - 6, 2 * n, tail));
  CHECK (!memcmp (tail, "\301\277\n\300\200\n", 6));
  emacs_rope_release (dos);
  emacs_rope_release (decoded);
  return 0;
}

static int
decode_crlf (void)
{
  const size_t block = EMACS_ROPE_BLOCK_BYTES;
  size_t allocated, n;
  unsigned char *text = malloc (3 * block);
  CHECK (text);
  memset (text, 'a', 3 * block);
  text[block - 1] = '\r';
  text[block] = '\n';
  memcpy (text + 3 * block - 8, "\r\r\nX\r\nY\r", 8);
  struct emacs_rope *source = emacs_rope_from_utf8 (text, 3 * block, &allocated);
  CHECK (source);
  struct emacs_rope *out = emacs_rope_decode_crlf (source, &allocated);
  CHECK (out && matches (source, text, 3 * block));
  const unsigned char *first = emacs_rope_span (source, 0, &n);
  CHECK (first == emacs_rope_span (out, 0, &n));
  const unsigned char *shared = emacs_rope_span (source, block, &n);
  CHECK (shared == emacs_rope_span (out, block - 1, &n));
  CHECK (emacs_rope_copied (out) == block - 2);
  emacs_rope_release (source);
  memmove (text + block - 1, text + block, 2 * block);
  memcpy (text + 3 * block - 9, "\r\nX\nY\r", 6);
  CHECK (matches (out, text, 3 * block - 3));
  emacs_rope_release (out);
  free (text);
  const struct emacs_rope_piece pieces[] = {
    {(const unsigned char *) "\r", 0, 1}, {(const unsigned char *) "\n", 0, 1}
  };
  source = emacs_rope_from_utf8 (NULL, 0, &allocated);
  CHECK (source);
  struct emacs_rope *split = emacs_rope_compose (source, pieces, 2, &allocated);
  CHECK (split);
  out = emacs_rope_decode_crlf (split, &allocated);
  CHECK (out && matches (out, (const unsigned char *) "\n", 1));
  CHECK (!emacs_rope_copied (out));
  emacs_rope_release (out);
  emacs_rope_release (split);
  emacs_rope_release (source);
  return 0;
}

/* Short validation always uses the scalar decoder.  Compare with a
   longer run that splits the same sequence between lanes 15 and 0.  */
static int
vector_boundaries (void)
{
  unsigned char text[128];
  memset (text, 'x', sizeof text);
  size_t count = SIZE_MAX;
  CHECK (emacs_utf8_measure (NULL, 0, &count) && count == 0);
  CHECK (!emacs_utf8_measure (NULL, 1, &count) && count == 0);
  unsigned char *seq = text + 63;
  for (unsigned lead = 0; lead < 256; ++lead)
    for (unsigned second = 0; second < 256; ++second)
      {
        seq[0] = lead;
        seq[1] = second;
        seq[2] = lead >= 0xe0 ? 0x80 : 'x';
        seq[3] = lead >= 0xf0 ? 0x80 : 'x';
        size_t a = SIZE_MAX, b = SIZE_MAX;
        bool valid = emacs_utf8_measure (seq, 4, &a);
        CHECK (emacs_utf8_measure (text, sizeof text, &b) == valid);
        CHECK (valid ? b == a + sizeof text - 4 : a == SIZE_MAX && b == SIZE_MAX);
      }

  const unsigned char samples[][4] = {
    {0xc2, 0x80}, {0xe0, 0xa0, 0x80}, {0xed, 0x9f, 0xbf},
    {0xf0, 0x90, 0x80, 0x80}, {0xf4, 0x8f, 0xbf, 0xbf}
  };
  for (size_t i = 0; i < sizeof samples / sizeof *samples; ++i)
    for (size_t start = 60; start < 96; ++start)
      {
        size_t width = i == 0 ? 2 : i < 3 ? 3 : 4;
        memset (text, '\n', sizeof text);
        memcpy (text + start, samples[i], width);
        for (size_t k = 1; k < width; ++k)
          CHECK (!emacs_utf8_valid (text, start + k));
        size_t n = start + width, allocated, units;
        CHECK (emacs_utf8_measure (text, n, &count) && count == start + 1);
        struct emacs_rope *r = emacs_rope_capture (NULL, start + 1, text, n, &allocated);
        CHECK (r && matches (r, text, n));
        CHECK (emacs_rope_utf16_offset (r, start + 1, &units)
               && units == start + 1 + (width == 4));
        emacs_rope_release (r);
        CHECK (!emacs_rope_capture (NULL, start, text, n, &allocated));
        for (size_t k = 1; k < width; ++k)
          {
            text[start + k] = 'x';
            CHECK (!emacs_utf8_valid (text, sizeof text));
            text[start + k] = samples[i][k];
          }
      }
  return 0;
}

static int
ascii_map_blocks (void)
{
  unsigned char table[128], data[65], output[66];
  for (int i = 0; i < 128; ++i)
    table[i] = i;
  unsigned char *src = data + 1;
  for (unsigned i = 0; i < 64; ++i)
    src[i] = (i * 37) % 128;
  uint64_t changes = 0;
  memset (output, 255, sizeof output);
  CHECK (emacs_ascii_map64 (src, table, output + 1, &changes));
  CHECK (!changes && output[1] == 255);
  for (unsigned i = 0; i < 64; ++i)
    {
      unsigned char x = src[i];
      table[x] ^= 127;
      CHECK (emacs_ascii_map64 (src, table, output + 1, &changes));
      CHECK (changes == (UINT64_C (1) << i));
      for (unsigned j = 0; j < 64; ++j)
        CHECK (output[j + 1] == table[src[j]]);
      CHECK (output[0] == 255 && output[65] == 255);
      memset (output, 255, sizeof output);
      table[x] = 128;
      CHECK (!emacs_ascii_map64 (src, table, output + 1, &changes));
      table[x] = x;
      src[i] |= 128;
      CHECK (!emacs_ascii_map64 (src, table, output + 1, &changes));
      src[i] = x;
      CHECK (changes == (UINT64_C (1) << i));
      for (unsigned j = 0; j < sizeof output; ++j)
        CHECK (output[j] == 255);
    }
  for (int i = 0; i < 128; ++i)
    table[i] ^= 127;
  CHECK (emacs_ascii_map64 (src, table, output + 1, &changes));
  CHECK (changes == UINT64_MAX);
  return 0;
}

static int
ascii_edges (void)
{
  size_t n = EMACS_ROPE_BLOCK_BYTES, allocated, pos;
  unsigned char *text = malloc (n + 3);
  CHECK (text);
  for (size_t at = 1023; at <= 2049; ++at)
    {
      if (at > 1025 && at < 2047)
        continue;
      memset (text, 'x', n);
      struct emacs_rope *root = emacs_rope_from_utf8 (text, n, &allocated);
      CHECK (root);
      const unsigned char replacement[] = {0xf0, 0xa0, 0x80, 0x80};
      struct emacs_rope_edit_range edit = {at, at + 1, replacement, 4, 1};
      struct emacs_rope *next = emacs_rope_edit (root, &edit, 1, NULL, &allocated);
      CHECK (next && matches (root, text, n));
      emacs_rope_release (root);
      memcpy (text + at, replacement, 4);
      memset (text + at + 4, 'x', n - at - 1);
      CHECK (matches (next, text, n + 3));
      for (size_t i = 0; i <= n; ++i)
        {
          size_t bytes = i + (i > at ? 3 : 0), units = i + (i > at);
          CHECK (emacs_rope_character_at_byte (next, bytes, &pos) && pos == i);
          CHECK (emacs_rope_utf16_character (next, units, &pos) && pos == i);
          CHECK (emacs_rope_utf16_offset (next, i, &pos) && pos == units);
        }
      emacs_rope_release (next);
    }
  free (text);
  return 0;
}

static int
covered_changes (void)
{
  const unsigned char text[] = "前abc𠀀";
  size_t allocated;
  struct emacs_rope *base = emacs_rope_from_utf8 (text, sizeof text - 1, &allocated);
  CHECK (base);
  struct emacs_rope_position prefix = {3, 1}, suffix = {4, 1};
  struct emacs_rope_change edits[] = {{3, 0, 2}, {8, 0, 2}, {4, 4, 1}};
  CHECK (emacs_rope_changes_within (base, edits, 3, prefix, suffix, 11));
  CHECK (!emacs_rope_changes_within (base, edits, 3, prefix, suffix, 10));
  CHECK (!emacs_rope_changes_within (base, NULL, 3, prefix, suffix, 11));
  CHECK (!emacs_rope_changes_within (base, edits, 0, prefix, suffix, 10));
  CHECK (!emacs_rope_changes_within (base, edits, 3, suffix, prefix, 11));
  edits[2] = (struct emacs_rope_change) {2, 1, 1};
  CHECK (!emacs_rope_changes_within (base, edits, 3, prefix, suffix, 14));
  edits[2] = (struct emacs_rope_change) {10, 1, 1};
  CHECK (!emacs_rope_changes_within (base, edits, 3, prefix, suffix, 14));
  edits[2] = (struct emacs_rope_change) {10, 0, SIZE_MAX};
  CHECK (!emacs_rope_changes_within (base, edits, 3, prefix, suffix, 13));
  emacs_rope_release (base);
  return 0;
}

static int
batch_steps (void)
{
  static const unsigned char a[] = "中\n𠀀a\0\nか";
  static const unsigned char b[] = "é\n𠀀X\n字";
  unsigned char text[sizeof a + sizeof b], copy[sizeof text];
  size_t allocated, x, y;
  struct emacs_rope *left = emacs_rope_from_utf8 (a, sizeof a - 1, &allocated);
  struct emacs_rope *right = emacs_rope_from_utf8 (b, sizeof b - 1, &allocated);
  CHECK (left && right);
  for (size_t i = 0; i < sizeof a; ++i)
    for (size_t j = 0; j < sizeof b; ++j)
      {
        struct emacs_rope *step = emacs_rope_batch_step (left, i, right, j, &allocated);
        if ((a[i] & 0xc0) == 0x80 || (b[j] & 0xc0) == 0x80)
          {
            CHECK (!step && !allocated);
            continue;
          }
        size_t n = i + sizeof b - 1 - j;
        memcpy (text, a, i);
        memcpy (text + i, b + j, n - i);
        CHECK (step && matches (step, text, n) && !emacs_rope_copied (step));
        CHECK (emacs_rope_copy (step, 0, n, copy) && !memcmp (copy, text, n));
        size_t chars = 0, units = 0, line = 0, start = 0;
        for (size_t p = 0; p <= n; ++p)
          {
            if (p < n && (text[p] & 0xc0) == 0x80)
              {
                CHECK (emacs_rope_character_at_byte (step, p, &x) && x == chars - 1);
                continue;
              }
            CHECK (emacs_rope_byte_offset (step, chars, &x) && x == p);
            CHECK (emacs_rope_character_at_byte (step, p, &x) && x == chars);
            CHECK (emacs_rope_utf16_offset (step, chars, &x) && x == units);
            CHECK (emacs_rope_utf16_character (step, units, &x) && x == chars);
            CHECK (emacs_rope_line_at (step, chars, &x) && x == line);
            struct emacs_rope_range range;
            CHECK (emacs_rope_line_range (step, line, &range) && range.start.byte == start);
            if (p == n)
              break;
            if (text[p] == '\n')
              {
                ++line;
                start = p + 1;
                CHECK (range.end.byte == start && range.end.character == chars + 1);
              }
            if (text[p] >= 0xf0)
              CHECK (!emacs_rope_utf16_character (step, ++units, &y));
            ++units;
            ++chars;
          }
        /* Feed a retained intermediate back through the builder.  */
        struct emacs_rope *again = emacs_rope_batch_step (step, i, step, i, &allocated);
        emacs_rope_release (step);
        CHECK (again && matches (again, text, n));
        emacs_rope_release (again);
      }
  CHECK (!emacs_rope_batch_step (left, sizeof a, right, 0, &allocated));
  emacs_rope_release (left);
  emacs_rope_release (right);
  return 0;
}

static int
bounded_edits (void)
{
  static const unsigned char old[] = "𠀀字a", end[] = "é";
  size_t allocated;
  bool large;
  struct emacs_rope *base = emacs_rope_from_utf8 (old, 8, &allocated);
  CHECK (base);
  struct emacs_rope_delta deltas[2];
  struct emacs_rope_edit_range edits[] = {
    {0, 1, NULL, 0, 0}, {3, 3, end, 2, 1}
  };
  /* In descending order, 8 -> 10 -> 6.  A detached writer need
     only fit the final root.  A live writer must also fit the peak.  */
  CHECK (!emacs_rope_edit_bounded (base, edits, 2, deltas, 6, 9, &large, &allocated));
  CHECK (large && !allocated);
  CHECK (!emacs_rope_edit_bounded (base, edits, 2, deltas, 5, SIZE_MAX, &large,
                                    &allocated));
  CHECK (large && !allocated);
  struct emacs_rope *result = emacs_rope_edit_bounded (
    base, edits, 2, deltas, 6, 10, &large, &allocated);
  CHECK (result && !large && matches (result, (const unsigned char *) "字aé", 6));
  CHECK (deltas[0].last_byte == 4 && deltas[1].first_byte == 8 && deltas[1].offset == 4);
  emacs_rope_release (result);
  struct emacs_rope *part = emacs_rope_from_utf8 (end, 2, &allocated);
  const struct emacs_rope *parts[] = {NULL, part};
  CHECK (part);
  /* Reject ambiguous payloads, inconsistent lengths and oversized
     intermediate versions before publishing any fragment.  */
  CHECK (!emacs_rope_transaction (base, edits, parts, true, 2, deltas,
                                  6, 10, &large, &allocated));
  CHECK (!large && !allocated);
  edits[1].text = NULL;
  edits[1].bytes = 1;
  CHECK (!emacs_rope_transaction (base, edits, parts, true, 2, deltas,
                                  6, 10, &large, &allocated));
  CHECK (!large && !allocated);
  edits[1].bytes = 2;
  CHECK (!emacs_rope_transaction (base, edits, parts, true, 2, deltas,
                                  6, 9, &large, &allocated));
  CHECK (large && !allocated);
  result = emacs_rope_transaction (base, edits, parts, true, 2, deltas,
                                   6, 10, &large, &allocated);
  emacs_rope_release (part);
  CHECK (result && !large && matches (result, (const unsigned char *) "字aé", 6));
  CHECK (deltas[0].last_byte == 4 && deltas[1].first_byte == 8 && deltas[1].offset == 4);
  emacs_rope_release (result);
  edits[1].text = end;
  /* An initially oversized document can shrink into the allowed size.  */
  result = emacs_rope_edit_bounded (base, edits, 1, NULL, 4, 4, &large, &allocated);
  CHECK (result && !large && matches (result, old + 4, 4));
  emacs_rope_release (result);
  CHECK (!emacs_rope_edit_bounded (base, NULL, 0, NULL, 7, SIZE_MAX, &large,
                                    &allocated));
  CHECK (large && !allocated);
  edits[1].bytes = 1;
  CHECK (!emacs_rope_edit_bounded (base, edits + 1, 1, NULL, 0, 0, &large, &allocated));
  CHECK (!large && !allocated);
  CHECK (matches (base, old, 8));
  emacs_rope_release (base);
  return 0;
}

static int
exchange_bytes (void)
{
  static const size_t sizes[] = {0, 1, 17, 4095, 4096, 4097, 8192, 8439, 15360, 27001};
  unsigned char *text = malloc (90000), *expected = malloc (90000);
  CHECK (text && expected);
  for (size_t i = 0; i < sizeof sizes / sizeof *sizes; ++i)
    for (size_t j = 0; j < sizeof sizes / sizeof *sizes; ++j)
      for (size_t k = 0; k <= sizeof sizes / sizeof *sizes; ++k)
        {
          size_t a = sizes[i], b = sizes[j], mid = k ? sizes[k - 1] : 0;
          size_t len = a + mid + b;
          for (size_t x = 0; x < len + 2; ++x)
            text[x] = (x * 71 + x / 233) & 255;
          memcpy (expected, text + 1 + a + mid, b);
          memcpy (expected + b, text + 1 + a, mid);
          memcpy (expected + b + mid, text + 1, a);
          unsigned char guard = text[len + 1];
          emacs_exchange_bytes (text + 1, a, text + 1 + a + mid, b);
          CHECK (!memcmp (text + 1, expected, len));
          CHECK (!text[0] && text[len + 1] == guard);
        }
  free (text);
  free (expected);
  return 0;
}

static int
uniform_positions (void)
{
  const char *samples[] = {"a", "é", "中", "𠀀"};
  for (size_t width = 1; width <= 4; ++width)
    {
      size_t count = EMACS_ROPE_BLOCK_BYTES * 2 + 13, n = width * count;
      unsigned char *data = malloc (n);
      CHECK (data);
      for (size_t i = 0; i < n; i += width)
        memcpy (data + i, samples[width - 1], width);
      size_t allocated;
      struct emacs_rope *root = emacs_rope_from_utf8 (data, n, &allocated);
      free (data);
      CHECK (root);
      for (size_t byte = 0; byte <= n; ++byte)
        {
          size_t pos, rounded = byte, next = (byte + width - 1) / width;
          CHECK (emacs_rope_character_at_byte (root, byte, &pos) && pos == byte / width);
          CHECK (emacs_rope_ceil_position (root, &rounded, &pos));
          CHECK (pos == next && rounded == next * width);
        }
      emacs_rope_release (root);
    }
  return 0;
}

static int
binary_output (void)
{
  size_t allocated, n = 1 << 20;
  unsigned char *data = malloc (n + 5), *actual = malloc (n + 5);
  CHECK (data && actual);
  memcpy (data, "x\xef\xbb\xbf", 4);
  for (size_t i = 4; i < n + 4; i += 4)
    memcpy (data + i, "\xf0\xa0\x80\x80", 4);
  data[n + 4] = 'y';
  struct emacs_rope *base = emacs_rope_from_utf8 ((const unsigned char *) "xy", 2, &allocated);
  struct emacs_rope *src = emacs_rope_from_utf8 (data, n + 5, &allocated);
  CHECK (src && base);
  struct emacs_unicode_output fmt = { .eol = EMACS_UTF8_LF };
  CHECK (!emacs_rope_binary_encode (base, 1, src, 5, n + 4, fmt, 0, n - 1, &allocated));
  CHECK (!emacs_rope_binary_encode (base, 1, src, 4, n + 3, fmt, 0, n - 1, &allocated));
  CHECK (!emacs_rope_binary_encode (base, 1, src, 4, n + 4, fmt, 0, n + 1, &allocated));
  struct emacs_rope *plain = emacs_rope_binary_encode (
    base, 1, src, 4, n + 4, fmt, 0, n, &allocated);
  CHECK (plain && !emacs_rope_copied (plain));
  fmt.signature = true;
  struct emacs_rope *bom = emacs_rope_binary_encode (
    base, 1, src, 4, n + 4, fmt, 0, n + 3, &allocated);
  CHECK (bom && emacs_rope_copied (bom) == 3);
  CHECK (!emacs_rope_retire (NULL));
  const struct emacs_rope *pin = emacs_rope_retain (src);
  CHECK (!emacs_rope_retire (src));
  CHECK (emacs_rope_copy (pin, 0, n + 5, actual) && !memcmp (actual, data, n + 5));
  CHECK (emacs_rope_retire (pin) > 0);
  emacs_rope_release (base);
  CHECK (emacs_rope_copy (plain, 0, n + 2, actual));
  CHECK (*actual == 'x' && !memcmp (actual + 1, data + 4, n + 1));
  CHECK (emacs_rope_copy (bom, 0, n + 5, actual) && !memcmp (actual, data, n + 5));
  emacs_rope_release (bom);
  data[1] = 255;
  struct emacs_utf8_chunk input = { data + 1, n + 3 }, chunk = input;
  CHECK (!emacs_rope_binary_read (plain, 1, n + 1, read_chunk, &chunk, n + 2, &allocated));
  chunk = input;
  CHECK (!emacs_rope_binary_read (plain, 1, n + 1, read_chunk, &chunk, n + 4, &allocated));
  CHECK (!emacs_rope_binary_read (plain, 1, n + 1, read_chunk, NULL, n, &allocated));
  chunk = input;
  struct emacs_rope *out = emacs_rope_binary_read (
    plain, 1, n + 1, read_chunk, &chunk, n + 3, &allocated);
  emacs_rope_release (plain);
  CHECK (out && emacs_rope_copied (out) == n + 3);
  memcpy (actual, data, n + 5);
  memset (data, 0, n + 5);
  CHECK (emacs_rope_copy (out, 0, n + 5, data) && !memcmp (actual, data, n + 5));
  emacs_rope_release (out);
  free (actual);
  free (data);
  return 0;
}

static int
binary_overwrites (void)
{
  enum { n = 2 * EMACS_ROPE_BLOCK_BYTES };
  unsigned char expected[n], actual[n];
  memset (expected, 'a', n);
  memcpy (expected + 257, "🙂", 4);
  size_t allocated;
  struct emacs_rope *seed = emacs_rope_from_utf8 (expected, n, &allocated);
  CHECK (seed);
  unsigned char lf = '\n';
  struct emacs_rope *line = emacs_rope_binary_edit (
    seed, 3, 4, &lf, 1, NULL, 0, &allocated);
  CHECK (line && emacs_rope_binary_utf8_p (line) && matches (seed, expected, n));
  expected[3] = lf;
  CHECK (matches (line, expected, n));
  /* Break a scalar, then repair it through the opaque path.  */
  unsigned char bad = 255;
  struct emacs_rope *broken = emacs_rope_binary_edit (
    line, 259, 260, &bad, 1, NULL, 0, &allocated);
  CHECK (broken && !emacs_rope_binary_as_utf8 (broken, &allocated));
  struct emacs_rope *root = emacs_rope_binary_edit (
    broken, 259, 260, expected + 259, 1, NULL, 0, &allocated);
  CHECK (root);
  struct emacs_rope *text = emacs_rope_binary_as_utf8 (root, &allocated);
  CHECK (text && matches (text, expected, n));
  emacs_rope_release (text);
  emacs_rope_release (root);
  root = emacs_rope_binary_sample (expected, n, &allocated);
  CHECK (root);
  for (size_t i = 0; i < 8192; ++i)
    {
      size_t pos = i < 4096 ? i : n - 1 - (i - 4096);
      expected[pos] = (unsigned char) i;
      struct emacs_rope *next = emacs_rope_binary_edit (
        root, pos, pos + 1, expected + pos, 1, NULL, 0, &allocated);
      CHECK (next && emacs_rope_copied (next) <= 1024);
      emacs_rope_release (root);
      root = next;
    }
  CHECK (emacs_rope_copy (root, 0, n, actual) && !memcmp (expected, actual, n));
  size_t spans = 0;
  for (size_t pos = 0; pos < n; ++spans)
    {
      size_t bytes;
      CHECK (emacs_rope_span (root, pos, &bytes) && bytes && bytes <= n - pos);
      pos += bytes;
    }
  CHECK (spans <= 10);
  CHECK (emacs_rope_copy (broken, 259, 260, actual) && actual[0] == bad);
  CHECK (emacs_rope_copy (line, 257, 261, actual) && !memcmp (actual, "🙂", 4));
  emacs_rope_release (root);
  emacs_rope_release (broken);
  emacs_rope_release (line);
  emacs_rope_release (seed);
  return 0;
}

static int
binary_edits (void)
{
  size_t allocated;
  const size_t n = 5 * EMACS_ROPE_BLOCK_BYTES;
  unsigned char *bytes = malloc (n + 4096), *actual = malloc (n + 4096);
  CHECK (bytes && actual);
  memset (bytes, 'a', n);
  struct emacs_rope *seed = emacs_rope_from_utf8 (bytes, n, &allocated);
  CHECK (seed && emacs_rope_binary_utf8_p (seed));
  CHECK (!emacs_rope_binary_edit (seed, 1, 0, NULL, 0, NULL, 0, &allocated));
  CHECK (!emacs_rope_binary_edit (seed, 0, 0, NULL, 5, seed, n - 4, &allocated));
  struct emacs_rope *root = emacs_rope_binary_edit (
    seed, 0, n, NULL, n, seed, 0, &allocated);
  CHECK (root && !emacs_rope_copied (root));
  struct emacs_byte_step steps[512] = {0};
  struct emacs_byte_changes changes;
  const size_t edge = EMACS_ROPE_BLOCK_BYTES;
  steps['a'] = (struct emacs_byte_step) {'a', true, false};
  steps[256 + 'a'] = (struct emacs_byte_step) {255, false, true};
  CHECK (!emacs_rope_binary_map (root, n, n + 1, steps, true, &changes, &allocated));
  struct emacs_rope *mapped = emacs_rope_binary_map (
    root, edge - 1, edge + 2, steps, true, &changes, &allocated);
  CHECK (mapped && changes.first == edge && changes.after == edge + 1
         && changes.count == 1 && emacs_rope_copied (mapped) == edge);
  CHECK (!emacs_rope_binary_utf8_p (mapped));
  CHECK (emacs_rope_copy (mapped, 0, n, actual) && actual[edge] == 255);
  actual[edge] = 'a';
  CHECK (!memcmp (actual, bytes, n));
  emacs_rope_release (mapped);
  mapped = emacs_rope_binary_map (root, 0, n, steps, false, &changes, &allocated);
  CHECK (mapped && !changes.count && !emacs_rope_copied (mapped));
  CHECK (emacs_rope_copy (mapped, 0, n, actual) && !memcmp (actual, bytes, n));
  emacs_rope_release (mapped);
  steps['a'] = (struct emacs_byte_step) {'A', false, true};
  mapped = emacs_rope_binary_map (root, edge - 7, edge + 128, steps, false,
                                  &changes, &allocated);
  CHECK (mapped && changes.first == edge - 7 && changes.after == edge + 128
         && changes.count == 135 && emacs_rope_binary_utf8_p (mapped));
  CHECK (emacs_rope_copy (mapped, 0, n, actual));
  for (size_t i = 0; i < n; ++i)
    CHECK (actual[i] == (i >= edge - 7 && i < edge + 128 ? 'A' : 'a'));
  emacs_rope_release (mapped);
  size_t length = n;
  uint32_t state = 797;
  for (size_t i = 0; i < 1024; ++i)
    {
      state = state * 1664525u + 1013904223u;
      size_t pos = state % (length + 1);
      size_t count = (state >> 17) % 7;
      if (count > length - pos)
        count = length - pos;
      unsigned char input[] = {0xff, i, 0, i >> 8};
      struct emacs_rope *next = emacs_rope_binary_edit (
        root, pos, pos + count, input, sizeof input, NULL, 0, &allocated);
      CHECK (next && !emacs_rope_binary_utf8_p (next));
      CHECK (emacs_rope_copied (next) == sizeof input);
      memmove (bytes + pos + sizeof input, bytes + pos + count, length - pos - count);
      memcpy (bytes + pos, input, sizeof input);
      length = length - count + sizeof input;
      emacs_rope_release (root);
      root = next;
      CHECK (emacs_rope_end (root).byte == length);
      CHECK (emacs_rope_copy (root, 0, length, actual));
      CHECK (!memcmp (bytes, actual, length));
    }
  for (size_t i = 0; i < 128; ++i)
    {
      state = state * 1664525u + 1013904223u;
      size_t a = state % (length / 4), b = a + (i % 7 ? state % 8193 : 0);
      size_t c = length / 2 + state % (length / 4);
      size_t d = c + (i % 5 ? (state >> 16) % 16001 : 0);
      struct emacs_transposition t = {a, b, c, d};
      struct emacs_rope *swap = emacs_rope_binary_transpose (root, t, &allocated);
      CHECK (swap && !emacs_rope_copied (swap));
      CHECK (emacs_rope_binary_equal (root, swap, 0, a));
      CHECK (emacs_rope_binary_equal (root, swap, d, length));
      CHECK (emacs_rope_copy (root, 0, length, actual));
      CHECK (!memcmp (actual, bytes, length));
      emacs_exchange_bytes (bytes + a, b - a, bytes + c, d - c);
      CHECK (emacs_rope_copy (swap, 0, length, actual));
      CHECK (!memcmp (actual, bytes, length));
      emacs_rope_release (root);

      unsigned char from = bytes[a], to = i % 2 ? 255 : 10;
      size_t first, after, stop = d;
      root = emacs_rope_binary_substitute (swap, a, d, from, to,
                                          &first, &after, &allocated);
      CHECK (root && first == a);
      while (bytes[stop - 1] != from)
        --stop;
      CHECK (after == stop);
      for (size_t pos = a; pos < d; ++pos)
        if (bytes[pos] == from)
          bytes[pos] = to;
      CHECK (emacs_rope_copy (root, 0, length, actual));
      CHECK (!memcmp (actual, bytes, length));
      emacs_rope_release (swap);
    }
  struct emacs_rope *decoded = emacs_rope_storage_decode_view (
    root, NULL, 0, &allocated);
  CHECK (decoded && emacs_rope_has_byte8 (decoded));
  emacs_rope_release (root);
  struct emacs_rope *exported = emacs_rope_storage_export_binary (
    decoded, length, NULL, 0, &allocated);
  CHECK (exported && emacs_rope_copy (exported, 0, length, actual));
  emacs_rope_release (exported);
  CHECK (!memcmp (actual, bytes, length));
  CHECK (emacs_rope_copy (seed, 0, n, actual));
  for (size_t i = 0; i < n; ++i)
    CHECK (actual[i] == 'a');
  emacs_rope_release (decoded);
  emacs_rope_release (seed);
  free (actual);
  free (bytes);
  return 0;
}

int
main (void)
{
  CHECK (!binary_output ());
  CHECK (!binary_overwrites ());
  CHECK (!binary_edits ());
  CHECK (!uniform_positions ());
  CHECK (!exchange_bytes ());
  CHECK (!interior_directory ());
  CHECK (!cursor_directory ());
  int failure = batch_steps ();
  if (failure)
    return failure;
  failure = bounded_edits ();
  if (failure)
    return failure;
  failure = covered_changes ();
  if (failure)
    return failure;
  failure = vector_boundaries ();
  if (failure)
    return failure;
  failure = ascii_map_blocks ();
  if (failure)
    return failure;
  failure = ascii_edges ();
  if (failure)
    return failure;
  failure = block_matching ();
  if (failure)
    return failure;
  failure = reader_mixed_endings ();
  if (failure)
    return failure;
  failure = reader_sharing ();
  if (failure)
    return failure;
  failure = encode_blocks ();
  if (failure)
    return failure;
  failure = reader_utf16_bmp ();
  if (failure)
    return failure;
  failure = reader_utf16 ();
  if (failure)
    return failure;
  failure = reader_utf16_suffix ();
  if (failure)
    return failure;
  failure = reader_utf16_stream ();
  if (failure)
    return failure;
  failure = reader_estimate ();
  if (failure)
    return failure;
  failure = reader_endings ();
  if (failure)
    return failure;
  failure = append_directory ();
  if (failure)
    return failure;
  failure = append_versions ();
  if (failure)
    return failure;
  CHECK (!deletion_history ());
  failure = typing_undo ();
  if (failure)
    return failure;
  failure = mixed_stream ();
  if (failure)
    return failure;
  failure = mixed_storage ();
  if (failure)
    return failure;
  failure = encode_ascii ();
  if (failure)
    return failure;
  failure = escape_counts ();
  if (failure)
    return failure;
  failure = binary_export ();
  if (failure) return failure;
  failure = decode_fragmented ();
  if (failure) return failure;
  failure = strict_sample ();
  if (failure) return failure;
  failure = binary_decode ();
  if (failure) return failure;
  failure = raw_decode ();
  if (failure) return failure;
  failure = decode_crlf ();
  if (failure)
    return failure;
  failure = mapping ();
  if (failure)
    return failure;
  failure = observable_substitution ();
  if (failure)
    return failure;
  failure = substitution ();
  if (failure)
    return failure;
  failure = staging ();
  if (failure)
    return failure;
  failure = byte_offsets ();
  if (failure)
    return failure;
  failure = lines ();
  if (failure)
    return failure;
  failure = cut_mixed ();
  if (failure)
    return failure;
  failure = cut_versions ();
  if (failure)
    return failure;
  failure = whole_versions ();
  if (failure)
    return failure;
  failure = pages ();
  if (failure)
    return failure;
  failure = fragments ();
  if (failure)
    return failure;
  failure = versions ();
  if (failure)
    return failure;
  size_t allocated;
  const unsigned char text[] = {0, 0x7f, 0xc2, 0x80, 0xed, 0x9f, 0xbf,
                                0xee, 0x80, 0x80, 0xf4, 0x8f, 0xbf, 0xbf};
  struct emacs_rope *raw = emacs_rope_from_utf8 (text, sizeof text, &allocated);
  CHECK (raw && emacs_rope_end (raw).character == 6);
  CHECK (matches (raw, text, sizeof text));
  emacs_rope_release (raw);
  CHECK (!emacs_rope_from_utf8 (NULL, 1, &allocated));
  CHECK (!emacs_rope_from_reader (read_chunk, NULL, 16, NULL, &allocated));
  CHECK (allocated == 0);
  CHECK (!emacs_rope_from_reader (NULL, NULL, 1, NULL, &allocated));
  unsigned char *region = malloc (EMACS_ROPE_BLOCK_BYTES + 8);
  CHECK (region);
  for (size_t carry = 0; carry <= 3; ++carry)
    {
      size_t prefix = EMACS_ROPE_BLOCK_BYTES - carry;
      memset (region, 'a', prefix);
      memcpy (region + prefix, "\xf0\xa0\x80\x80\n", 5);
      struct emacs_utf8_chunk chunk = {region, prefix + 5};
      raw = emacs_rope_from_reader (read_chunk, &chunk, 2 * prefix, NULL, &allocated);
      CHECK (raw && matches (raw, region, prefix + 5) && !chunk.size);
      CHECK (emacs_rope_copied (raw) == prefix + 5);
      emacs_rope_release (raw);
      chunk = (struct emacs_utf8_chunk) {region, prefix + 3};
      CHECK (!emacs_rope_from_reader (read_chunk, &chunk, 2 * prefix, NULL, &allocated));
      CHECK (allocated == 0);
    }
  free (region);
  CHECK (!emacs_rope_from_chunks (NULL, 1, 1, &allocated));
  struct emacs_utf8_chunk overflow[] = {{text, 1}, {text, SIZE_MAX}};
  CHECK (!emacs_rope_from_chunks (overflow, 2, 1, &allocated));
  for (size_t split = 0; split <= sizeof text; ++split)
    {
      struct emacs_utf8_chunk chunks[] = {
        {text, split}, {NULL, 0}, {text + split, sizeof text - split}
      };
      for (size_t limit = 1; limit <= sizeof text; ++limit)
        {
          size_t end = limit;
          while (end < sizeof text && (text[end] & 0xc0) == 0x80)
            --end;
          raw = emacs_rope_from_chunks (chunks, 3, limit, &allocated);
          CHECK (raw && matches (raw, text, end));
          CHECK (emacs_rope_end (raw).byte == end);
          emacs_rope_release (raw);
        }
    }
  for (size_t end = 0; end <= sizeof text; ++end)
    {
      size_t chars = 0;
      for (size_t i = 0; i < end; ++i)
        chars += (text[i] & 0xc0) != 0x80;
      bool boundary = end == sizeof text || (text[end] & 0xc0) != 0x80;
      struct emacs_rope *rope = emacs_rope_capture (NULL, chars, text, end, &allocated);
      CHECK ((rope != NULL) == boundary);
      if (rope)
        CHECK (matches (rope, text, end));
      emacs_rope_release (rope);
    }
  CHECK (!emacs_rope_capture (NULL, 5, text, sizeof text, &allocated));
  CHECK (!emacs_rope_capture (NULL, 1, NULL, 1, &allocated));
  const unsigned char invalid[][4] = {
    {0x80}, {0xc0, 0x80}, {0xc1, 0xbf}, {0xe0, 0x9f, 0xbf}, {0xed, 0xa0, 0x80},
    {0xf0, 0x8f, 0xbf, 0xbf}, {0xf4, 0x90, 0x80, 0x80}, {0xf5, 0x80, 0x80, 0x80},
    {0xf0, 0x90, 0x80, 0x40}
  };
  for (size_t i = 0; i < sizeof invalid / sizeof *invalid; ++i)
    for (size_t n = 1; n <= 4; ++n)
      {
        CHECK (!emacs_rope_from_utf8 (invalid[i], n, &allocated));
        CHECK (!allocated);
        CHECK (!emacs_rope_capture (NULL, 1, invalid[i], n, &allocated));
        CHECK (!allocated);
      }
  /* Apply from right to left.  Inserts sharing an offset keep their
     original order after the batch has been committed.  */
  struct emacs_edit_plan plan = {5, 5};
  CHECK (emacs_plan_edit (&plan, 3, 5, text, sizeof text, 6, 9) == EMACS_EDIT_OK);
  CHECK (plan.boundary == 3 && plan.characters == 9);
  CHECK (emacs_plan_edit (&plan, 2, 4, NULL, 0, 0, 9) == EMACS_EDIT_RANGE);
  CHECK (emacs_plan_edit (&plan, 3, 2, NULL, 0, 0, 9) == EMACS_EDIT_RANGE);
  CHECK (emacs_plan_edit (&plan, 3, 3, text, 1, 1, 9) == EMACS_EDIT_OVERFLOW);
  CHECK (emacs_plan_edit (&plan, 1, 2, invalid[0], 1, 1, 9) == EMACS_EDIT_ENCODING);
  CHECK (plan.boundary == 3 && plan.characters == 9);
  CHECK (emacs_plan_edit (&plan, 1, 3, NULL, 0, 0, 9) == EMACS_EDIT_OK);
  CHECK (emacs_plan_edit (&plan, 1, 1, text, 1, 1, 9) == EMACS_EDIT_OK);
  CHECK (emacs_plan_edit (&plan, 1, 1, text, 1, 1, 9) == EMACS_EDIT_OK);
  CHECK (plan.boundary == 1 && plan.characters == 9);
  plan.characters = (size_t) -1;
  CHECK (emacs_plan_edit (&plan, 1, 1, text, 1, 1, (size_t) -1)
         == EMACS_EDIT_OVERFLOW);
  return 0;
}
