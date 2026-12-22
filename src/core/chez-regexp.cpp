// SPDX-License-Identifier: GPL-3.0-or-later
// POSIX ERE for project search. Keep the locale thread-local to this
// operation and translate match offsets back to editor scalar positions.
#include <cstdint>
#include <cstring>
#include <locale.h>
#include <regex.h>
#ifdef __APPLE__
# include <xlocale.h>
#endif

namespace {
struct Pattern
{
  locale_t locale;
  regex_t compiled;
};

struct UseLocale
{
  locale_t previous;
  explicit UseLocale (locale_t locale) : previous (uselocale (locale)) {}
  ~UseLocale () { if (previous) uselocale (previous); }
};
}

extern "C" Pattern *
cf_regexp_new (const char *expression, int fold) noexcept
try
  {
    auto *p = new Pattern {};
    p->locale = newlocale (LC_ALL_MASK, "C.UTF-8", nullptr);
    if (!p->locale) p->locale = newlocale (LC_ALL_MASK, "en_US.UTF-8", nullptr);
    if (p->locale)
      {
        UseLocale use (p->locale);
        if (use.previous && regcomp (&p->compiled, expression,
                                    REG_EXTENDED | REG_NEWLINE | (fold ? REG_ICASE : 0)) == 0)
          return p;
      }
    if (p->locale) freelocale (p->locale);
    delete p;
    return nullptr;
  }
catch (...) { return nullptr; }

extern "C" void
cf_regexp_free (Pattern *p) noexcept
{
  regfree (&p->compiled);
  freelocale (p->locale);
  delete p;
}

// Each record contains the whole match followed by any requested groups.
// A return value above capacity distinguishes a truncated scan from an
// exact fit. Never keep a pointer into a Scheme bytevector across calls.
extern "C" int
cf_regexp_scan (Pattern *p, const char *bytes, size_t length, unsigned char *out,
                int capacity, int groups) noexcept
{
  if (!p || length > INT32_MAX || capacity < 1 || capacity > 10000 || groups < 1 || groups > 10)
    return -1;
  UseLocale use (p->locale);
  if (!use.previous) return -1;
  if (!length) bytes = "";
  auto boundary = [&] (size_t i) { return i == length || (bytes[i] & 0xc0) != 0x80; };
  auto advance = [&] (size_t a, size_t b, uint32_t pos) {
    while (a < b) pos += boundary (a++);
    return pos;
  };
  int count = 0;
  uint32_t offset = 0;
  size_t cursor = 0;
  while (cursor <= length)
    {
      regmatch_t matches[10];
      matches[0].rm_so = static_cast<regoff_t> (cursor);
      matches[0].rm_eo = static_cast<regoff_t> (length);
      int flags = REG_STARTEND | (cursor && bytes[cursor - 1] != '\n' ? REG_NOTBOL : 0);
      int code = regexec (&p->compiled, bytes, groups, matches, flags);
      if (code == REG_NOMATCH) break;
      if (code) return -1;
      if (++count > capacity) break;
      size_t a = matches[0].rm_so, b = matches[0].rm_eo;
      if (a < cursor || b < a || b > length || !boundary (a) || !boundary (b)) return -1;
      offset = advance (cursor, a, offset);
      uint32_t end = advance (a, b, offset);
      for (int i = 0; i < groups; ++i)
        {
          uint32_t pair[] = {UINT32_MAX, UINT32_MAX};
          if (matches[i].rm_so >= 0)
            {
              size_t lo = matches[i].rm_so, hi = matches[i].rm_eo;
              if (lo < a || hi < lo || hi > b || !boundary (lo) || !boundary (hi)) return -1;
              pair[0] = lo == a ? offset : advance (a, lo, offset);
              pair[1] = hi == b ? end : advance (lo, hi, pair[0]);
            }
          std::memcpy (out, pair, sizeof pair);
          out += sizeof pair;
        }
      cursor = b;
      offset = end;
      if (a == b)
        {
          if (cursor == length) break;
          do ++cursor; while (!boundary (cursor));
          ++offset;
        }
    }
  return count;
}
