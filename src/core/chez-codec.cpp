// SPDX-License-Identifier: GPL-3.0-or-later
// The Scheme layer validates both decoded text and byte-exact round trips.
// Keep the same guarded writer for all on-disk encodings.
#include <cstddef>
#include <cstdint>
#include <iconv.h>
#ifdef __APPLE__
# include <CoreFoundation/CoreFoundation.h>
# include <cstring>
#endif

extern "C" intptr_t
cf_transcode (const char *from, const char *to, char *input, size_t length,
              char *output, size_t capacity) noexcept
{
#ifdef __APPLE__
  // Darwin iconv rejects valid four-byte GB18030 sequences above U+FFFF.
  // Core Foundation handles them, including supplementary CJK characters.
  if (!std::strcmp (from, "GB18030") || !std::strcmp (to, "GB18030"))
    {
      auto encoding = [] (const char *name) -> CFStringEncoding {
        if (!std::strcmp (name, "GB18030")) return kCFStringEncodingGB_18030_2000;
        return kCFStringEncodingUTF8;
      };
      auto s = CFStringCreateWithBytes (nullptr, reinterpret_cast<const UInt8 *> (input),
                                        length, encoding (from), false);
      if (!s) return -2;
      auto n = CFStringGetLength (s);
      CFIndex written = 0;
      auto converted = CFStringGetBytes (s, CFRangeMake (0, n), encoding (to), 0, false,
                                         reinterpret_cast<UInt8 *> (output), capacity, &written);
      CFRelease (s);
      return converted == n ? written : -2;
    }
#endif
  auto codec = iconv_open (to, from);
  if (codec == (iconv_t) -1)
    return -1;
  auto room = capacity;
  bool ok = (!length || (iconv (codec, &input, &length, &output, &room) == 0 && !length))
    && iconv (codec, nullptr, nullptr, &output, &room) == 0;
  iconv_close (codec);
  return ok ? static_cast<intptr_t> (capacity - room) : -2;
}
