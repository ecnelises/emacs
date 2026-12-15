// SPDX-License-Identifier: GPL-3.0-or-later
#include "blake3.h"
#include <cstdio>
#include <cstring>

int
main ()
{
  // Input pattern from the BLAKE3 test vectors.  Expected digests
  // independently generated with LLVM's BLAKE3 1.8.2 implementation.
  unsigned char data[32771];
  for (size_t i = 0; i < sizeof data; ++i)
    data[i] = i % 251;
  constexpr struct { size_t size; const char *digest; } cases[] = {
    {0, "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"},
    {1, "2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213"},
    {63, "e9bc37a594daad83be9470df7f7b3798297c3d834ce80ba85d6e207627b7db7b"},
    {64, "4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98"},
    {65, "de1e5fa0be70df6d2be8fffd0e99ceaa8eb6e8c93a63f2d8d1c30ecb6b263dee"},
    {1023, "10108970eeda3eb932baac1428c7a2163b0e924c9a9e25b35bba72b28f70bd11"},
    {1024, "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7"},
    {1025, "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444"},
    {2048, "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a"},
    {3073, "7124b49501012f81cc7f11ca069ec9226cecb8a2c850cfe644e327d22d3e1cd3"},
    {32768, "162183d1f9184474f5a5c9e6224e66720cdb6523f822e52d9b1efa30893f48f9"},
    {32771, "63e44654880804299ca85b610e0502fab8de2debe062d84e3fd7102ec892b517"},
  };
  for (auto [size, expected] : cases)
    {
      char digest[65];
      emacs_blake3_hex (data, size, digest);
      if (std::strcmp (digest, expected))
        {
          std::fprintf (stderr, "BLAKE3 mismatch at %zu bytes\n", size);
          return 1;
        }
    }
}
