// SPDX-License-Identifier: GPL-3.0-or-later
// The Scheme layer validates both decoded text and byte-exact round trips.
// Keep the same guarded writer for all on-disk encodings.
#include <cstddef>
#include <cstdint>
#ifdef _WIN32
# include "chez-win.h"
# include <cstring>
#else
# include <iconv.h>
#endif
#ifdef __APPLE__
# include <CoreFoundation/CoreFoundation.h>
# include <cstring>
#endif

#ifdef _WIN32
namespace {
struct Encoding { UINT codepage; bool utf16; bool big_endian; };

Encoding
encoding (std::string_view name)
{
  if (name == "UTF-16LE") return {0, true, false};
  if (name == "UTF-16BE") return {0, true, true};
  if (name == "UTF-8") return {CP_UTF8, false, false};
  if (name == "GBK") return {936, false, false};
  if (name == "GB18030") return {54936, false, false};
  if (name == "BIG5") return {950, false, false};
  if (name == "SHIFT_JIS") return {932, false, false};
  if (name == "EUC-JP") return {51932, false, false};
  if (name == "ISO-8859-1") return {28591, false, false};
  if (name == "WINDOWS-1252") return {1252, false, false};
  return {};
}
}
#endif

extern "C" intptr_t
cf_transcode (const char *from, const char *to, char *input, size_t length,
              char *output, size_t capacity) noexcept
{
#ifdef _WIN32
  try
    {
      auto source = encoding (from), target = encoding (to);
      if ((!source.utf16 && !source.codepage) || (!target.utf16 && !target.codepage))
        return -1;
      if (!length) return 0;
      if (length > INT_MAX) return -2;
      std::wstring text;
      if (source.utf16)
        {
          if (length % 2) return -2;
          text.resize (length / 2);
          auto *bytes = reinterpret_cast<unsigned char *> (input);
          int high = source.big_endian ? 0 : 1;
          for (size_t i = 0; i < text.size (); ++i)
            text[i] = wchar_t ((bytes[2*i + high] << 8) | bytes[2*i + 1 - high]);
        }
      else
        {
          int n = MultiByteToWideChar (source.codepage, MB_ERR_INVALID_CHARS, input, int (length), nullptr, 0);
          if (!n) return -2;
          text.resize (n);
          if (!MultiByteToWideChar (source.codepage, MB_ERR_INVALID_CHARS,
                                   input, int (length), text.data (), n))
            return -2;
        }
      if (target.utf16)
        {
          if (text.size () > capacity / 2) return -2;
          int high = target.big_endian ? 0 : 1;
          for (size_t i = 0; i < text.size (); ++i)
            {
              output[2*i + high] = char (text[i] >> 8);
              output[2*i + 1 - high] = char (text[i] & 255);
            }
          return intptr_t (2 * text.size ());
        }
      bool unicode = target.codepage == CP_UTF8 || target.codepage == 54936;
      BOOL replaced = FALSE;
      int room = capacity > INT_MAX ? INT_MAX : int (capacity);
      if (!room) return -2;
      int n = WideCharToMultiByte (target.codepage, unicode ? WC_ERR_INVALID_CHARS : WC_NO_BEST_FIT_CHARS,
                                   text.data (), int (text.size ()), output, room,
                                   nullptr, unicode ? nullptr : &replaced);
      return n && !replaced ? n : -2;
    }
  catch (...) { return -2; }
#else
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
#endif
}
