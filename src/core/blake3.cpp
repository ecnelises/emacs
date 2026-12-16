// SPDX-License-Identifier: GPL-3.0-or-later
// One-shot BLAKE3 for content comparison.  No keyed or XOF modes.
#include "blake3.h"
#include "buffer.hpp"
#include <algorithm>
#include <array>
#include <bit>
#include <cstdint>
#include <span>

namespace {
using Word = std::uint32_t;
using Chain = std::array<Word, 8>;
using Block = std::array<Word, 16>;
constexpr Chain iv {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
constexpr Word start = 1, end = 2, parent = 4, root = 8;

Chain
compress (Chain cv, Block m, std::uint64_t counter, Word len, Word flags)
{
  Block v {cv[0], cv[1], cv[2], cv[3], cv[4], cv[5], cv[6], cv[7],
           iv[0], iv[1], iv[2], iv[3], Word (counter), Word (counter >> 32),
           len, flags};
  auto mix = [&] (int a, int b, int c, int d, Word x, Word y) {
    v[a] += v[b] + x;
    v[d] = std::rotr (v[d] ^ v[a], 16);
    v[c] += v[d];
    v[b] = std::rotr (v[b] ^ v[c], 12);
    v[a] += v[b] + y;
    v[d] = std::rotr (v[d] ^ v[a], 8);
    v[c] += v[d];
    v[b] = std::rotr (v[b] ^ v[c], 7);
  };
  for (int r = 0; r < 7; ++r)
    {
      for (int i = 0; i < 4; ++i)
        mix (i, i + 4, i + 8, i + 12, m[2*i], m[2*i+1]);
      for (int i = 0; i < 4; ++i)
        mix (i, 4 + (i+1)%4, 8 + (i+2)%4, 12 + (i+3)%4, m[8+2*i], m[9+2*i]);
      m = {m[2], m[6], m[3], m[10], m[7], m[0], m[4], m[13],
           m[1], m[11], m[12], m[5], m[9], m[14], m[15], m[8]};
    }
  for (int i = 0; i < 8; ++i)
    cv[i] = v[i] ^ v[i+8];
  return cv;
}

Chain
subtree (const auto &read, size_t size, std::uint64_t chunk, Word flags)
{
  if (size > 1024)
    {
      // The left subtree is the largest complete tree strictly smaller
      // than the input.  Only the final compression carries ROOT.
      size_t split = std::bit_floor (size - 1);
      auto left = subtree (read, split, chunk, 0);
      auto right = subtree (read, size - split, chunk + split / 1024, 0);
      Block pair;
      std::copy (left.begin (), left.end (), pair.begin ());
      std::copy (right.begin (), right.end (), pair.begin () + 8);
      return compress (iv, pair, 0, 64, parent | flags);
    }
  auto bytes = read (chunk * 1024, size);
  Chain cv = iv;
  Word first = start;
  for (;;)
    {
      Block m {};
      size_t n = std::min<size_t> (64, bytes.size ());
      for (size_t i = 0; i < n; ++i)
        m[i / 4] |= Word (bytes[i]) << (8 * (i % 4));
      if (n == bytes.size ())
        return compress (cv, m, chunk, Word (n), first | end | flags);
      cv = compress (cv, m, chunk, 64, first);
      first = 0;
      bytes = bytes.subspan (64);
    }
}

void
hex (Chain digest, char out[65])
{
  constexpr char digits[] = "0123456789abcdef";
  for (int i = 0; i < 32; ++i)
    {
      Word byte = (digest[i / 4] >> (8 * (i % 4))) & 255;
      out[2*i] = digits[byte >> 4];
      out[2*i+1] = digits[byte & 15];
    }
  out[64] = 0;
}

}

void
emacs_blake3_hex (const unsigned char *data, size_t size, char out[65])
{
  auto read = [=] (size_t pos, size_t n) {
    return std::span (data, size).subspan (pos, n);
  };
  hex (subtree (read, size, 0, root), out);
}

void
emacs::text::TextStorage::digest (char out[65]) const
{
  // BLAKE3 chunk boundaries are independent of UTF-8 leaf boundaries.
  // Only a straddling chunk needs a temporary copy.
  unsigned char scratch[1024];
  auto read = [&] (size_t pos, size_t n) -> std::span<const unsigned char> {
    auto part = span (pos);
    if (part.size () >= n)
      return part.first (n);
    for (size_t used = 0; used < n; )
      {
        size_t count = std::min (n - used, part.size ());
        std::copy_n (part.data (), count, scratch + used);
        used += count;
        if (used < n)
          part = span (pos + used);
      }
    return {scratch, n};
  };
  hex (subtree (read, bytes (), 0, ::root), out);
}
