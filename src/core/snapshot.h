/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_SNAPSHOT_H
#define EMACS_CORE_SNAPSHOT_H

#include "position.h"
#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
/* Validate and optionally count Unicode scalars in one bounded pass.
   On failure leave CHARACTERS unchanged.  */
bool emacs_utf8_measure (const unsigned char *data, size_t bytes, size_t *characters);
bool emacs_utf8_valid (const unsigned char *data, size_t bytes);

/* Exchange ordered, disjoint byte ranges in one allocation.  For
   unequal sizes the intervening bytes must also be live text.  */
void emacs_exchange_bytes (unsigned char *, size_t, unsigned char *, size_t);

/* Map 64 ASCII bytes through a 128-byte table.  Non-ASCII input or
   output returns false and leaves both outputs untouched.  Bit i in
   CHANGES marks byte i.  Only write OUTPUT if at least one bit is set.  */
bool emacs_ascii_map64 (const unsigned char *input, const unsigned char *table,
                        unsigned char *output, uint64_t *changes);

/* Persistent paged rope.  The optional previous version is borrowed
   only during capture.  Shared leaves outlive either root independently.
   Return NULL on invalid input, setting *allocated to SIZE_MAX on OOM.
   Otherwise *allocated estimates new heap usage for GC scheduling.  */
enum { EMACS_ROPE_BLOCK_BYTES = 32768 };
/* Read a bounded range and allow one extra block for draft growth.  */
enum { EMACS_PAGE_RANGE_MAX = 8,
       EMACS_PAGE_DRAFT_BYTES = (EMACS_PAGE_RANGE_MAX + 1) * EMACS_ROPE_BLOCK_BYTES };
struct emacs_rope;
/* Borrow disjoint byte strings only during capture.  Freeze up to LIMIT
   bytes, backing up to a scalar boundary if more input follows.  Use
   emacs_rope_end to determine how many bytes were consumed.  */
struct emacs_utf8_chunk
{
  const unsigned char *data;
  size_t size;
};
struct emacs_rope *emacs_rope_from_chunks (const struct emacs_utf8_chunk *chunks,
                                          size_t count, size_t limit,
                                          size_t *allocated);
enum emacs_utf8_eol
{
  EMACS_UTF8_AUTO, EMACS_UTF8_LF, EMACS_UTF8_CR, EMACS_UTF8_CRLF
};
/* Compact an unpublished output batch in place.  The caller owns
   incomplete CRLF pairs at batch boundaries.  Return the byte count.  */
size_t emacs_normalize_endings (unsigned char *, size_t, enum emacs_utf8_eol);
struct emacs_utf8_format
{
  enum emacs_utf8_eol eol;
  bool strip_bom;
};

/* Fill leaves directly from a synchronous byte producer.  READ must
   fill CAPACITY bytes unless at EOF, return SIZE_MAX on error, and
   never retain the output pointer or unwind across this call.  LIMIT
   bounds the total input.  Scalars and CRLF can span deliveries.
   Null FORMAT preserves all bytes.  On success AUTO becomes the
   detected ending, or stays AUTO when there are no endings.  */
typedef size_t (*emacs_utf8_reader) (void *context, unsigned char *out,
                                     size_t capacity);
struct emacs_rope *emacs_rope_from_reader (emacs_utf8_reader read,
                                          void *context, size_t limit,
                                          struct emacs_utf8_format *format,
                                          size_t *allocated);
/* Read exactly BYTES of UTF-16 under the same synchronous callback
   contract.  Reject short reads and malformed pairs without publishing
   a prefix.  FORMAT applies to the decoded scalars, including a leading
   U+FEFF when strip_bom is set.  */
struct emacs_rope *emacs_rope_from_utf16_reader (
  emacs_utf8_reader read, void *context, size_t bytes, bool little_endian,
  struct emacs_utf8_format *format, size_t *allocated);
/* As above for a file range.  Stop at EOF or LIMIT bytes, whichever
   comes first.  ESTIMATE affects allocation only.  A short delivery
   indicates EOF, which must fall on a complete scalar boundary.  */
struct emacs_rope *emacs_rope_from_utf16_stream (
  emacs_utf8_reader read, void *context, size_t limit, size_t estimate,
  bool little_endian, struct emacs_utf8_format *format, size_t *allocated);
/* ESTIMATE guides leaf allocation only.  Read up to LIMIT or EOF even
   if the input has changed since its size was measured.  */
struct emacs_rope *emacs_rope_from_sized_reader (
  emacs_utf8_reader read, void *context, size_t limit, size_t estimate,
  struct emacs_utf8_format *format, size_t *allocated);
/* As above, borrowing BASE during the call to share equal decoded runs
   starting at byte OFFSET.  BASE may contain escaped bytes, but
   the result is always strict Unicode.  Initialize RETRY to AUTO.
   On a wrong EOL prediction this returns NULL and sets RETRY
   to a new prediction.
   Rewind before retrying.  Bound retries for concurrently changing
   files.  Success and all other errors reset RETRY to AUTO.  */
struct emacs_rope *emacs_rope_reload (emacs_utf8_reader read, void *context,
                                     size_t limit, struct emacs_utf8_format *format,
                                     size_t *allocated, const struct emacs_rope *base,
                                     size_t offset, enum emacs_utf8_eol *retry);
/* As above, also probe equal suffixes of BASE[OFFSET,END) using the
   estimated UTF-8 input size DISK_BYTES.  LIMIT remains authoritative.  */
struct emacs_rope *emacs_rope_reload_range (
  emacs_utf8_reader read, void *context, size_t limit,
  struct emacs_utf8_format *format, size_t *allocated, const struct emacs_rope *base,
  size_t offset, size_t end, size_t disk_bytes, enum emacs_utf8_eol *retry);
/* The same reload contract with a UTF-16 input byte limit.  BASE
   and OFFSET refer to the decoded UTF-8 text.  */
struct emacs_rope *emacs_rope_reload_utf16 (
  emacs_utf8_reader read, void *context, size_t limit, bool little_endian,
  struct emacs_utf8_format *format, size_t *allocated, const struct emacs_rope *base,
  size_t offset, enum emacs_utf8_eol *retry);
/* OFFSET and END are internal byte coordinates.  DISK_BYTES estimates
   the UTF-16 input including any signature and CRLF expansion.  */
struct emacs_rope *emacs_rope_reload_utf16_range (
  emacs_utf8_reader read, void *context, size_t limit, bool little_endian,
  struct emacs_utf8_format *format, size_t *allocated, const struct emacs_rope *base,
  size_t offset, size_t end, size_t disk_bytes, enum emacs_utf8_eol *retry);
/* Validate raw UTF-8 and count characters while building the index.  */
struct emacs_rope *emacs_rope_from_utf8 (const unsigned char *data,
                                        size_t bytes, size_t *allocated);
#if defined __APPLE__ || defined __linux__
/* Transfer an exclusive private anonymous mapping on success only.
   BASE and SIZE must be page aligned.  LEFT and RIGHT count UTF-8
   bytes before and after GAP unused bytes.  Each run must end at a
   character boundary.  SIZE_MAX skips the character count check.
   On failure the caller still owns the complete, unmodified mapping.  */
struct emacs_rope *emacs_rope_take_mapping (unsigned char *base, size_t size,
                                           size_t left, size_t gap, size_t right,
                                           size_t characters, size_t *allocated);
/* Internal editor bytes may also contain byte8 escapes.  Never use
   this variant to validate an external file or a public snapshot.  */
struct emacs_rope *emacs_rope_storage_take_mapping (
  unsigned char *base, size_t size, size_t left, size_t gap, size_t right,
  size_t characters, size_t *allocated);
/* Transfer a contiguous private mapping as opaque bytes.  Ownership
   stays with the caller on failure.  Padding after BYTES is not text.  */
struct emacs_rope *emacs_rope_binary_take_mapping (
  unsigned char *base, size_t size, size_t bytes, size_t *allocated);
#endif
struct emacs_rope *emacs_rope_capture (const struct emacs_rope *previous,
                                      size_t characters,
                                      const unsigned char *left, size_t left_size,
                                      const unsigned char *right, size_t right_size,
                                      size_t *allocated);
/* Byte changes are hints in chronological order, relative to the
   accessible start at the time of each change.  The caller need not
   retain replaced text.  Recapture checks every reused leaf against
   the gap, even if a hint predicts a matching offset.  */
struct emacs_rope_change
{
  size_t start, removed, inserted;
};

struct emacs_rope *emacs_rope_recapture (const struct emacs_rope *previous,
                                        size_t characters,
                                        const unsigned char *left, size_t left_size,
                                        const unsigned char *right, size_t right_size,
                                        const struct emacs_rope_change *changes,
                                        size_t change_count, size_t *allocated);
/* For exact chronological splices only.  The caller guarantees that
   bytes outside the splices are unchanged.  Revalidate the affected
   leaves and seams and retain unaffected index pages.  */
struct emacs_rope *emacs_rope_splice (const struct emacs_rope *previous,
                                     size_t characters,
                                     const unsigned char *left, size_t left_size,
                                     const unsigned char *right, size_t right_size,
                                     const struct emacs_rope_change *changes,
                                     size_t count, size_t *allocated);
/* Concatenate half-open ranges.  With LITERAL, offsets are bytes in
   that UTF-8 array.  Otherwise they are character offsets in SOURCE.
   Only literal payloads are copied.  */
struct emacs_rope_piece
{
  const unsigned char *literal;
  size_t start, end;
};
/* Exchange ordered, nonoverlapping scalar ranges, retaining source bytes.  */
struct emacs_rope *emacs_rope_transpose (const struct emacs_rope *,
                                        struct emacs_transposition,
                                        size_t *allocated);
/* Private buffer variant accepting escaped bytes.  */
struct emacs_rope *emacs_rope_storage_transpose (const struct emacs_rope *,
                                        struct emacs_transposition,
                                        size_t *allocated);
struct emacs_rope *emacs_rope_compose (const struct emacs_rope *source,
                                      const struct emacs_rope_piece *pieces,
                                      size_t count, size_t *allocated);
/* Retain the bytes of [START, END) in character coordinates.  The
   resulting root survives release of SOURCE, including partial leaves.  */
struct emacs_rope *emacs_rope_slice (const struct emacs_rope *source,
                                    size_t start, size_t end, size_t *allocated);
/* Editor-only slices and newline conversion preserve byte escapes.
   External raw input maps each high byte to a single escaped scalar.
   The caller resolves automatic line endings before conversion.  */
struct emacs_rope *emacs_rope_storage_slice (const struct emacs_rope *,
                                            size_t, size_t, size_t *allocated);
struct emacs_rope *emacs_rope_storage_decode_crlf (const struct emacs_rope *,
                                                  size_t *allocated);
/* Share strict leaves and collapse escaped octets into new binary leaves.
   Optional RAW records escaped octets for lossless undo, low bit first.  */
struct emacs_rope *emacs_rope_storage_export_binary (
  const struct emacs_rope *, size_t size,
  unsigned char *raw, size_t raw_size, size_t *allocated);

/* RAW optionally marks forced escapes, low bit first, one bit per input byte.  */
struct emacs_rope *emacs_rope_storage_decode_binary (
  struct emacs_utf8_chunk left, struct emacs_utf8_chunk right,
  const unsigned char *raw, size_t raw_size,
  size_t *allocated);
struct emacs_rope *emacs_rope_storage_decode_view (
  const struct emacs_rope *, const unsigned char *raw, size_t raw_size,
  size_t *allocated);
/* External byte offset to character, rounding interior positions forward.
   Return SIZE_MAX for an invalid offset or an opaque binary root.  */
size_t emacs_decode_position (const struct emacs_rope *, size_t offset);

struct emacs_rope *emacs_rope_storage_from_raw (const unsigned char *, size_t,
                                               enum emacs_utf8_eol,
                                               size_t *allocated);
/* Drop only the CR of each CRLF pair, retaining unchanged leaves.  */
struct emacs_rope *emacs_rope_decode_crlf (const struct emacs_rope *source,
                                          size_t *allocated);
/* Count LF bytes in the editor representation, including shared pages.  */
size_t emacs_rope_line_feeds (const struct emacs_rope *);
/* Whole-buffer byte lengths exclude LF.  Count a nonempty final line
   even if it has no terminator.  A null root has no lines.  */
struct emacs_line_statistics
{
  size_t lines, longest, content_bytes;
};
struct emacs_line_statistics emacs_rope_line_statistics (const struct emacs_rope *);
/* Logical lines and offsets are zero-based.  Ranges include the LF.
   EOF belongs to the final (possibly empty) line.  On failure the output
   is unchanged.  No allocation and no borrowed pointers in the result.  */
struct emacs_rope_position
{
  size_t byte, character;
};
/* Cached UTF-8 and character lengths.  A null root is empty.  */
struct emacs_rope_position emacs_rope_end (const struct emacs_rope *);
struct emacs_rope_range
{
  struct emacs_rope_position start, end;
};
/* For an exact chronological history, check that every splice stayed
   between unchanged PREFIX and SUFFIX lengths of the original root.
   The final document contains BYTES bytes and may include raw text.  */
bool emacs_rope_changes_within (const struct emacs_rope *,
                                const struct emacs_rope_change *, size_t count,
                                struct emacs_rope_position prefix,
                                struct emacs_rope_position suffix, size_t bytes);
/* Borrow the scalar at POSITION and its containing [BEGIN, END) leaf.
   Return NULL at EOF.  The caller must keep the root alive.  */
const unsigned char *emacs_rope_scalar (const struct emacs_rope *, size_t position,
                                       const unsigned char **begin,
                                       const unsigned char **end);
/* Search [START, END) in byte coordinates.  Return END on a miss.
   Storage searches also accept a single escaped byte.
   FROM and TO must each encode one UTF-8 scalar of WIDTH bytes.
   Substitution retains unchanged leaves and reports the first and
   past-last changed byte.  On a miss both offsets equal END.  */
size_t emacs_rope_find_scalar (const struct emacs_rope *, size_t start,
                               size_t end, const unsigned char *from, size_t width);
/* As above, also set AFTER to the end of the first contiguous run
   of matches, or END on a miss.  Both offsets are in storage bytes.  */
size_t emacs_rope_find_scalar_run (const struct emacs_rope *, size_t start,
                                   size_t end, const unsigned char *, size_t width,
                                   size_t *after);
struct emacs_rope *emacs_rope_substitute (const struct emacs_rope *,
                                          size_t start, size_t end,
                                          const unsigned char *from,
                                          const unsigned char *to, size_t width,
                                          size_t *first, size_t *after,
                                          size_t *allocated);
/* Private buffer variant accepting escaped bytes.  */
struct emacs_rope *emacs_rope_storage_substitute (const struct emacs_rope *,
                                          size_t start, size_t end,
                                          const unsigned char *from,
                                          const unsigned char *to, size_t width,
                                          size_t *first, size_t *after,
                                          size_t *allocated);
/* Transform a scalar range using bounded, scalar-aligned runs.  NEXT
   points at the following scalar within the range or is NULL.  Return
   INPUT unchanged to retain its storage, or supply replacement UTF-8
   until the next call.  The callback must return normally.  */
typedef struct emacs_utf8_chunk (*emacs_run_mapper)
  (void *, struct emacs_utf8_chunk input, const unsigned char *next);
struct emacs_rope *emacs_rope_map (const struct emacs_rope *, size_t start,
                                   size_t end, emacs_run_mapper, void *,
                                   size_t *allocated);
/* Private variant.  Both mapper input and output can contain byte escapes.  */
struct emacs_rope *emacs_rope_storage_map (const struct emacs_rope *, size_t start,
                                           size_t end, emacs_run_mapper, void *,
                                           size_t *allocated);
/* Map a scalar boundary (including EOF) to a UTF-8 byte offset.  */
bool emacs_rope_byte_offset (const struct emacs_rope *, size_t character,
                             size_t *byte);
/* Scalar containing BYTE, or the scalar count at EOF.  A continuation
   byte maps to the same scalar as its leading byte.  */
bool emacs_rope_character_at_byte (const struct emacs_rope *, size_t byte,
                                   size_t *character);
/* Round *BYTE up to a character boundary and return its character offset.
   EOF is valid.  Leave both outputs unchanged on failure.  */
bool emacs_rope_ceil_position (const struct emacs_rope *, size_t *byte,
                               size_t *character);
/* Exact boundaries including EOF.  On failure leave the output untouched.  */
bool emacs_rope_utf16_offset (const struct emacs_rope *, size_t character,
                              size_t *offset);
bool emacs_rope_utf16_character (const struct emacs_rope *, size_t offset,
                                 size_t *character);
bool emacs_rope_line_range (const struct emacs_rope *, size_t line,
                            struct emacs_rope_range *range);
bool emacs_rope_line_at (const struct emacs_rope *, size_t character,
                         size_t *line);
/* Scan COUNT LFs towards LIMIT in scalar coordinates.  Return the
   position just after the matching LF in either direction, or LIMIT
   when exhausted.  FOUND is signed like COUNT.  Reject zero counts,
   wrong directions and invalid bounds without modifying the outputs.  */
bool emacs_rope_find_newline (const struct emacs_rope *, size_t start,
                              size_t limit, ptrdiff_t count, ptrdiff_t *found,
                              struct emacs_rope_position *result);
/* Same contract with byte offsets throughout.  A bound inside a
   multibyte character is preserved exactly if the scan exhausts it.  */
bool emacs_rope_find_newline_bytes (const struct emacs_rope *, size_t start,
                                    size_t limit, ptrdiff_t count,
                                    ptrdiff_t *found, size_t *byte);
size_t emacs_rope_shared_pages (const struct emacs_rope *);
bool emacs_rope_local (const struct emacs_rope *);
/* Builders return one owning reference.  Retain a live, published root
   before handing it to another owner.  This preserves version identity,
   including edit metadata, and allocates nothing.  Release once per
   owner on any thread.  Both operations accept null.  */
const struct emacs_rope *emacs_rope_retain (const struct emacs_rope *);
void emacs_rope_release (const struct emacs_rope *);
/* Release one reference and return a lower bound on the bytes retired
   with the handle.  Shared leaves and directory nodes are excluded.  */
size_t emacs_rope_retire (const struct emacs_rope *);
size_t emacs_rope_copied (const struct emacs_rope *);
/* Copy [START, END) in bytes to a disjoint destination in one pass.
   Invalid bounds leave DEST untouched.  An empty range accepts NULL.  */
bool emacs_rope_copy (const struct emacs_rope *, size_t start, size_t end,
                      unsigned char *dest);
/* Restore [START, END) into private writable editor memory.  Like
   emacs_rope_copy, but may install copy-on-write pages.  The destination
   must be disjoint from the root and must not be shared or file-backed.  */
bool emacs_rope_materialize (const struct emacs_rope *, size_t start, size_t end,
                             unsigned char *dest);
/* Match a complete scalar-aligned byte range and return its character
   offset and length.  No storage is allocated or retained.  */
bool emacs_rope_match_bytes (const struct emacs_rope *base, size_t offset,
                             const unsigned char *data, size_t bytes,
                             size_t *origin, size_t *characters);

/* Equal prefix (or suffix when BACKWARD) of two COUNT-character ranges.
   Offsets and result count characters.  Invalid ranges return zero.
   Both roots may contain internal byte escapes.  */
size_t emacs_rope_common_edge (const struct emacs_rope *a, size_t first,
                               const struct emacs_rope *b, size_t second,
                               size_t count, bool backward);

/* Match a decoded block with BEFORE and AFTER bytes elsewhere in the
   stream.  PREFIX and SUFFIX count complete scalars and can overlap.
   ORIGIN is the source character offset for a full suffix match.  */
struct emacs_rope_match { size_t prefix, suffix, origin; };
struct emacs_rope_match emacs_rope_match_block (const struct emacs_rope *base,
                                                const struct emacs_rope *part,
                                                size_t before, size_t after);

/* Borrow the whole leaf containing OFFSET, with absolute byte bounds.
   Both ends are scalar boundaries.  Return NULL outside the text.  */
const unsigned char *emacs_rope_leaf (const struct emacs_rope *, size_t offset,
                                      size_t *start, size_t *end);
/* Borrow a contiguous run beginning at byte OFFSET until root release.
   Return NULL and zero available bytes at or beyond EOF.  */
const unsigned char *emacs_rope_span (const struct emacs_rope *, size_t offset,
                                      size_t *available);

struct emacs_unicode_output
{
  enum emacs_utf8_eol eol;
  bool utf16, little_endian, signature;
};
/* Exact output bytes for the half-open character range, including
   the signature.  Return SIZE_MAX for invalid bounds or overflow.  */
size_t emacs_rope_encoded_size (const struct emacs_rope *, size_t start,
                                size_t end, struct emacs_unicode_output);
/* Encode complete scalars from [*OFFSET, END), advancing the byte offset.
   The stream owner emits any signature separately.  Return bytes written
   or SIZE_MAX for invalid boundaries or less than four bytes of room.  */
size_t emacs_rope_encode (const struct emacs_rope *, size_t *offset, size_t end,
                          struct emacs_unicode_output, unsigned char *out, size_t room);

/* Like emacs_rope_encode, but emit and consume FORMAT's signature on
   the first nonempty block.  Allow seven bytes when it is pending.  */
size_t emacs_rope_encode_block (const struct emacs_rope *, size_t *offset, size_t end,
                                struct emacs_unicode_output *format,
                                unsigned char *out, size_t room);
/* Private storage variant.  Emit escaped bytes verbatim in UTF-8 or
   replace each with REPLACEMENT (a Unicode scalar) in UTF-16.  */
size_t emacs_rope_storage_encode_block (
  const struct emacs_rope *, size_t *offset, size_t end,
  struct emacs_unicode_output *format, unsigned replacement,
  unsigned char *out, size_t room);
/* Private output from a non-public storage root.  Measure the external
   bytes of a character range, then encode the corresponding byte range
   into exact space.  REPLACEMENT has the same meaning as above.  */
size_t emacs_rope_storage_encoded_size (const struct emacs_rope *, size_t start,
                                       size_t end, struct emacs_unicode_output,
                                       unsigned replacement);
bool emacs_rope_storage_encode_exact (const struct emacs_rope *, size_t start,
                                      size_t end, struct emacs_unicode_output,
                                      unsigned replacement, unsigned char *out,
                                      size_t capacity);
/* Insert exactly BYTES of encoded output at byte AT in a binary version.
   START and END are scalar-aligned byte offsets in SOURCE.  */
struct emacs_rope *emacs_rope_binary_encode (
  const struct emacs_rope *base, size_t at, const struct emacs_rope *source,
  size_t start, size_t end, struct emacs_unicode_output, unsigned replacement,
  size_t bytes, size_t *allocated);
/* Make an independent, editable binary sample for a file coding probe.  */
struct emacs_rope *emacs_rope_binary_sample (
  const unsigned char *data, size_t bytes, size_t *allocated);
/* Replace [FIRST,LAST) with exactly BYTES arbitrary octets.  READ uses
   the synchronous reader contract above.  A final one-byte request
   must report EOF.  No partial version is published on failure.  */
struct emacs_rope *emacs_rope_binary_read (
  const struct emacs_rope *base, size_t first, size_t last,
  emacs_utf8_reader read, void *context, size_t bytes, size_t *allocated);
/* Encode a nonempty byte range into private multibyte leaves.  Each
   external byte becomes one character.  Never expose as Unicode.  */
struct emacs_rope *emacs_rope_storage_encode_fragment (
  const struct emacs_rope *, size_t start, size_t end, struct emacs_unicode_output,
  unsigned replacement, size_t *allocated);
/* Write the complete byte range, including an optional signature.  The
   caller provides exactly the capacity reported by emacs_rope_encoded_size.
   Discard the output on failure.  */
bool emacs_rope_encode_exact (const struct emacs_rope *, size_t start, size_t end,
                              struct emacs_unicode_output, unsigned char *out,
                              size_t capacity);
/* ASCII output can be inserted as Unicode.  Retain unchanged leaves
   of the character range and translate only its line endings.  */
struct emacs_rope *emacs_rope_encode_ascii (const struct emacs_rope *, size_t start,
                                            size_t end, enum emacs_utf8_eol,
                                            size_t *allocated);

/* Character ranges refer to the original root, in ascending order.
   Replacement data is borrowed only during emacs_rope_edit.  */
struct emacs_rope_edit_range
{
  size_t start, end;
  const unsigned char *text;
  size_t bytes, characters;
};

/* A committed splice has no borrowed text.  START..END and
   FIRST_BYTE..LAST_BYTE are half-open ranges in the original version.
   OFFSET addresses the replacement in the result, including pending
   bytes in a partial leaf.  Ignore OUTPUT on failure.  */
struct emacs_rope_delta
{
  size_t start, end, first_byte, last_byte;
  size_t characters, bytes, offset;
};
struct emacs_rope *emacs_rope_edit (const struct emacs_rope *source,
                                   const struct emacs_rope_edit_range *edits,
                                   size_t count, struct emacs_rope_delta *output,
                                   size_t *allocated);
/* Editor-only storage.  In addition to Unicode, accept Emacs two-byte
   escapes for individual raw bytes.  Never expose a mixed root as a
   Unicode snapshot.  Use it only for storage edits, byte copies, scalar
   access and position lookups.  For UNIBYTE input, escape each high
   byte while building leaves.  EDIT then counts external bytes.  */
bool emacs_rope_has_byte8 (const struct emacs_rope *);
/* Private byte view of strict UTF-8 or a previous binary edit.  Byte
   offsets can split scalars.  Until binary_utf8_p succeeds, only byte
   reads, ownership, byte length and further binary edits are valid.
   Copy SIZE bytes of DATA or share [OFFSET, OFFSET + SIZE) of PART.  */
bool emacs_rope_binary_utf8_p (const struct emacs_rope *);
/* Validate a byte version without copying complete scalar runs.
   Return NULL on malformed input and leave the source intact.  */
struct emacs_rope *emacs_rope_binary_as_utf8 (const struct emacs_rope *,
                                             size_t *allocated);
/* All coordinates for binary operations count bytes, including inside
   UTF-8 scalars.  A missing match returns END for both bounds.  */
size_t emacs_rope_find_byte_run (const struct emacs_rope *, size_t start,
                                 size_t end, unsigned char byte, size_t *after);
bool emacs_rope_binary_equal (const struct emacs_rope *, const struct emacs_rope *,
                              size_t first, size_t last);
struct emacs_rope *emacs_rope_binary_transpose (const struct emacs_rope *,
                                               struct emacs_transposition,
                                               size_t *allocated);
/* Byte translation, optionally carrying word state between leaves.
   Supply 256 entries for a stateless map or two rows of 256 for
   contextual casing.  Initial state is false.  */
struct emacs_byte_step { unsigned char byte; bool inword, changed; };
struct emacs_byte_changes { size_t first, after, count; };
struct emacs_rope *emacs_rope_binary_map (
  const struct emacs_rope *, size_t start, size_t end,
  const struct emacs_byte_step *table, bool contextual,
  struct emacs_byte_changes *, size_t *allocated);
struct emacs_rope *emacs_rope_binary_substitute (
  const struct emacs_rope *, size_t start, size_t end,
  unsigned char from, unsigned char to, size_t *first, size_t *after,
  size_t *allocated);
struct emacs_rope *emacs_rope_binary_edit (
  const struct emacs_rope *, size_t first, size_t last,
  const unsigned char *data, size_t size, const struct emacs_rope *part,
  size_t offset, size_t *allocated);
/* True for a valid half-open character range containing no escapes.
   Does not allocate or export the enclosing root.  */
bool emacs_rope_unicode_range (const struct emacs_rope *, size_t start, size_t end);
struct emacs_rope *emacs_rope_storage_edit (const struct emacs_rope *,
                                           const struct emacs_rope_edit_range *,
                                           bool unibyte, size_t *allocated);
/* GROUP is the tentative zero-based start of a typing undo entry
   or the start of a deletion recorded for undo.  SIZE_MAX disables
   recording new groups.  */
struct emacs_rope *emacs_rope_storage_edit_grouped (
  const struct emacs_rope *, const struct emacs_rope_edit_range *,
  bool unibyte, size_t group, size_t *allocated);
/* A descending transaction after applying one more delta.  Join
   ORIGINAL[0,PREFIX) with RESULT[SUFFIX,EOF) at scalar-aligned byte
   offsets.  The returned version can outlive both input handles.  */
struct emacs_rope *emacs_rope_batch_step (const struct emacs_rope *original,
                                         size_t prefix,
                                         const struct emacs_rope *result,
                                         size_t suffix, size_t *allocated);
/* Editor-only join. Preserve escapes on either retained side.  */
struct emacs_rope *emacs_rope_storage_batch_step (
  const struct emacs_rope *original, size_t prefix,
  const struct emacs_rope *result, size_t suffix, size_t *allocated);
/* Like emacs_rope_edit, checking FINAL_LIMIT on the result and STEP_LIMIT
   after each right-to-left splice, in bytes.  SIZE_MAX disables a limit.
   A capacity rejection sets TOO_LARGE and allocates no result.  */
struct emacs_rope *emacs_rope_edit_bounded (
  const struct emacs_rope *source, const struct emacs_rope_edit_range *edits,
  size_t count, struct emacs_rope_delta *output, size_t final_limit,
  size_t step_limit, bool *too_large, size_t *allocated);
/* FRAGMENTS is null or a parallel array of borrowed Unicode roots.
   Each non-null root replaces TEXT (which must be null) and must match
   the declared sizes.  CHECKPOINTS retains weak undo/redo endpoints.  */
struct emacs_rope *emacs_rope_transaction (
  const struct emacs_rope *source, const struct emacs_rope_edit_range *edits,
  const struct emacs_rope *const *fragments, bool checkpoints,
  size_t count, struct emacs_rope_delta *output, size_t final_limit,
  size_t step_limit, bool *too_large, size_t *allocated);
/* Slice the original during commit (RESULT supplied), or the current
   intermediate during replay (RESULT null).  */
struct emacs_rope *emacs_rope_undo_slice (const struct emacs_rope *source,
                                        size_t first, size_t last,
                                        const struct emacs_rope *result,
                                        size_t *allocated);
/* Delete [FIRST, LAST) and return both owned roots.  ALLOCATED includes
   both handles.  On failure FRAGMENT is null.  Reinserting the entire
   fragment at FIRST into the result may share SOURCE's live directory.  */
struct emacs_rope *emacs_rope_cut (const struct emacs_rope *source,
                                  size_t first, size_t last,
                                  struct emacs_rope **fragment, size_t *allocated);
/* Editor-only cut.  Both outputs can contain escaped bytes.  */
struct emacs_rope *emacs_rope_storage_cut (const struct emacs_rope *source,
                                          size_t first, size_t last,
                                          struct emacs_rope **fragment, size_t *allocated);
/* Replace [FIRST, LAST) with INPUT's [START, END), in characters.
   Both roots stay immutable and may be identical.  */
struct emacs_rope *emacs_rope_replace_range (const struct emacs_rope *base,
                                            size_t first, size_t last,
                                            const struct emacs_rope *input,
                                            size_t start, size_t end,
                                            size_t *allocated);
/* Private editor variant.  Either version may contain escape characters.
   Check the result before exposing a snapshot.  */
struct emacs_rope *emacs_rope_storage_replace_range (
  const struct emacs_rope *base, size_t first, size_t last,
  const struct emacs_rope *input, size_t start, size_t end, size_t *allocated);
/* Copy two borrowed runs into private storage.  A null BASE denotes
   an empty destination with FIRST and LAST both zero.  For binary sources
   expand high bytes to escapes.  CHARS and BYTES describe the output.  */
struct emacs_rope *emacs_rope_storage_copy (
  const struct emacs_rope *base, size_t first, size_t last,
  struct emacs_utf8_chunk left, struct emacs_utf8_chunk right,
  bool binary, size_t chars, size_t bytes, size_t *allocated);
/* Replace [FIRST,LAST) in storage with COUNT individually escaped
   octets from a binary version, starting at byte OFFSET.  */
struct emacs_rope *emacs_rope_storage_escape_range (
  const struct emacs_rope *base, size_t first, size_t last,
  const struct emacs_rope *source, size_t offset, size_t count,
  size_t bytes, size_t *allocated);
/* Insert immutable PARTS at character OFFSET, retaining their leaves.
   A null SOURCE denotes an empty document for concatenation.  */
struct emacs_rope *emacs_rope_insert (const struct emacs_rope *source,
                                     size_t offset,
                                     const struct emacs_rope *const *parts,
                                     size_t count, size_t *allocated);
/* Validate edits in the order they will be executed, from right to
   left.  Initialize both fields to the accessible character count.
   The suffix already planned can never shift an earlier edit.  */
struct emacs_edit_plan
{
  size_t boundary;
  size_t characters;
};

enum emacs_edit_status
{
  EMACS_EDIT_OK,
  EMACS_EDIT_RANGE,
  EMACS_EDIT_OVERFLOW,
  EMACS_EDIT_ENCODING
};

/* On failure leave PLAN unchanged.  No memory is retained.  */
enum emacs_edit_status emacs_plan_fragment (
  struct emacs_edit_plan *, size_t start, size_t end,
  const struct emacs_rope *fragment, size_t limit);
enum emacs_edit_status emacs_plan_edit (struct emacs_edit_plan *plan,
                                       size_t start, size_t end,
                                       const unsigned char *text,
                                       size_t bytes, size_t characters,
                                       size_t limit);

#ifdef __cplusplus
}
#endif
#endif
