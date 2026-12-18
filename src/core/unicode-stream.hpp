// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "snapshot.h"
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <span>
#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
# include <arm_neon.h>
#endif

namespace emacs_unicode {
// Input may end inside a scalar.  Withhold the final non-ASCII
// sequence until the next delivery, then validate it with its suffix.
inline size_t
validated_prefix (const unsigned char *data, size_t end, bool more)
{
  size_t complete = end;
  if (more && end && data[end - 1] >= 0x80)
    {
      do
        {
          --complete;
          if (end - complete > 4)
            return SIZE_MAX;
        }
      while (complete && (data[complete] & 0xc0) == 0x80);
    }
  return emacs_utf8_valid (data, complete) ? complete : SIZE_MAX;
}

// The input and output boundaries are independent.  Refill between
// code units, even within a pair.  A leaf can end within one UTF-8
// scalar, so retain its remaining bytes for the next delivery.
struct Utf16Input
{
  emacs_utf8_reader read;
  void *context;
  size_t remaining;
  bool little, exact;
  unsigned char input[4096];
  size_t pos = 0, size = 0;
  unsigned char pending[4];
  unsigned carry = 0;

  static constexpr int eof = -2;

  int unit ()
  {
    if (pos == size)
      {
        size_t want = std::min (remaining, sizeof input);
        size = want ? read (context, input, want) : 0;
        if (size > want || size % 2 || (exact && size != want))
          return -1;
        remaining = size == want ? remaining - size : 0;
        pos = 0;
        if (!size)
          return eof; // Valid between scalars, never inside a pair.
      }
    int a = input[pos++], b = input[pos++];
    return little ? a | (b << 8) : (a << 8) | b;
  }

  static size_t deliver (void *p, unsigned char *out, size_t capacity)
  {
    return static_cast<Utf16Input *> (p)->fill (out, capacity);
  }

#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
  // Only consume a complete group of uniform-width scalars.  A pair
  // or a mixed group goes through unit (), including across refills.
  size_t group (unsigned char *out, size_t room)
  {
    auto bytes = vld2q_u8 (input + pos);
    auto lo = bytes.val[!little], hi = bytes.val[little];
    if (!vmaxvq_u8 (vorrq_u8 (hi, vshrq_n_u8 (lo, 7))))
      {
        vst1q_u8 (out, lo);
        return 16;
      }
    if (room < 48 || vminvq_u8 (hi) < 8
        || vmaxvq_u8 (vceqq_u8 (vshrq_n_u8 (hi, 3), vdupq_n_u8 (0x1b))))
      return 0;
    // U+0800..U+FFFF excluding D800..DFFF.  Split the payload 4/6/6.
    uint8x16x3_t triples;
    triples.val[0] = vorrq_u8 (vdupq_n_u8 (0xe0), vshrq_n_u8 (hi, 4));
    triples.val[1] = vorrq_u8 (vdupq_n_u8 (0x80),
                               vsliq_n_u8 (vshrq_n_u8 (lo, 6),
                                           vandq_u8 (hi, vdupq_n_u8 (15)), 2));
    triples.val[2] = vorrq_u8 (vdupq_n_u8 (0x80), vandq_u8 (lo, vdupq_n_u8 (63)));
    vst3q_u8 (out, triples);
    return 48;
  }
#endif

  size_t fill (unsigned char *out, size_t capacity)
  {
    size_t written = 0;
    if (carry)
      {
        size_t n = std::min<size_t> (capacity, carry);
        std::memcpy (out, pending, n);
        carry -= n;
        if (carry)
          std::memmove (pending, pending + n, carry);
        written = n;
      }
    while (written < capacity && (pos < size || remaining))
      {
#if defined __aarch64__ && defined __ARM_NEON && defined __AARCH64EL__
        // Probe each group only once even for alternating scripts.
        if (pos % 32 == 0 && size - pos >= 32 && capacity - written >= 16)
          if (auto n = group (out + written, capacity - written))
            {
              pos += 32;
              written += n;
              continue;
            }
#endif
        int c = unit ();
        if (c == eof)
          break;
        if (c < 0 || (c >= 0xdc00 && c <= 0xdfff))
          return SIZE_MAX;
        if (c >= 0xd800 && c <= 0xdbff)
          {
            int low = unit ();
            if (low < 0xdc00 || low > 0xdfff)
              return SIZE_MAX;
            c = 0x10000 + ((c - 0xd800) << 10) + (low - 0xdc00);
          }
        if (c < 0x80)
          {
            out[written++] = c;
            continue;
          }
        unsigned width = c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
        size_t room = capacity - written;
        auto dest = room >= width ? out + written : pending;
        for (unsigned i = width - 1; i; --i)
          {
            dest[i] = 0x80 | (c & 0x3f);
            c >>= 6;
          }
        dest[0] = (width == 2 ? 0xc0 : width == 3 ? 0xe0 : 0xf0) | c;
        if (room < width)
          {
            std::memcpy (out + written, pending, room);
            carry = width - room;
            std::memmove (pending, pending + room, carry);
            return capacity;
          }
        written += width;
      }
    return written;
  }
};

// Scalar-aligned, validated input.  Private storage can additionally
// contain C0/C1 byte escapes.  A replacement is a literal scalar, so
// even a replacement LF must bypass newline conversion.
template<bool little, bool mixed>
size_t
encode_utf16_storage (std::span<const unsigned char> input, unsigned char *out, size_t room,
                  emacs_utf8_eol eol, size_t &used, unsigned replacement)
{
  used = 0;
  if (room < 4)
    return 0;
  auto p = out;
  auto unit = [&] (unsigned value) {
    p[little] = value >> 8;
    p[!little] = value;
    p += 2;
  };
  while (used < input.size () && size_t (p - out) <= room - 4)
    {
      unsigned c = input[used++];
      if (mixed && (c & 0xfe) == 0xc0)
        {
          ++used;
          c = replacement;
        }
      else if (c >= 0xc0)
        {
          unsigned extra = c < 0xe0 ? 1 : c < 0xf0 ? 2 : 3;
          c &= 0x3f >> extra;
          while (extra--)
            c = (c << 6) | (input[used++] & 0x3f);
        }
      else if (c == '\n')
        {
          if (eol == EMACS_UTF8_CRLF)
            unit ('\r');
          else if (eol == EMACS_UTF8_CR)
            c = '\r';
        }
      if (c >= 0x10000)
        {
          c -= 0x10000;
          unit (0xd800 + (c >> 10));
          c = 0xdc00 + (c & 0x3ff);
        }
      unit (c);
    }
  return p - out;
}

template<bool little>
size_t
encode_utf16_run (std::span<const unsigned char> input, unsigned char *out, size_t room,
                  emacs_utf8_eol eol, size_t &used)
{
  return encode_utf16_storage<little, false> (input, out, room, eol, used, 0);
}
}
