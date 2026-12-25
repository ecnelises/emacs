// SPDX-License-Identifier: GPL-3.0-or-later
// Editor and project searches return Unicode scalar positions, like the
// text store. Project searches retain POSIX leftmost-longest semantics.
#include <cstdint>
#include <cstring>
#ifndef _WIN32
# include <locale.h>
# include <regex.h>
#endif
#ifdef __APPLE__
# include <xlocale.h>
#endif
#ifdef CHEZ_PCRE2
# define PCRE2_CODE_UNIT_WIDTH 8
# include <pcre2.h>
#endif

namespace {
#ifdef _WIN32
using regoff_t = int32_t;
struct regmatch_t { regoff_t rm_so, rm_eo; };
#endif

struct Pattern
{
#ifndef _WIN32
  locale_t locale;
  regex_t compiled;
#endif
#ifdef CHEZ_PCRE2
  pcre2_code *code;
  pcre2_match_data *data;
  pcre2_match_context *context;
#endif
};

#ifndef _WIN32
struct UseLocale
{
  locale_t previous;
  explicit UseLocale (locale_t locale) : previous (uselocale (locale)) {}
  ~UseLocale () { if (previous) uselocale (previous); }
};
#endif

int search (Pattern *p, const char *bytes, size_t cursor, size_t limit, bool eol,
            regmatch_t *matches, int groups)
{
#ifdef CHEZ_PCRE2
  if (p->code)
    {
      auto options = PCRE2_NO_UTF_CHECK | (eol ? 0 : PCRE2_NOTEOL);
      auto n = pcre2_match (p->code, reinterpret_cast<PCRE2_SPTR> (bytes), limit,
                            cursor, options, p->data, p->context);
      if (n == PCRE2_ERROR_NOMATCH) return 0;
      if (n < 0) return -2;
      auto *offsets = pcre2_get_ovector_pointer (p->data);
      for (int i = 0; i < groups; ++i)
        {
          bool set = (!n || i < n) && offsets[2*i] != PCRE2_UNSET;
          matches[i].rm_so = set ? static_cast<regoff_t> (offsets[2*i]) : -1;
          matches[i].rm_eo = set ? static_cast<regoff_t> (offsets[2*i + 1]) : -1;
        }
      return 1;
    }
#endif
#ifdef _WIN32
  return -1;
#else
  matches[0].rm_so = static_cast<regoff_t> (cursor);
  matches[0].rm_eo = static_cast<regoff_t> (limit);
  int flags = REG_STARTEND | (cursor && bytes[cursor - 1] != '\n' ? REG_NOTBOL : 0)
    | (eol ? 0 : REG_NOTEOL);
  int code = regexec (&p->compiled, bytes, groups, matches, flags);
  return code == REG_NOMATCH ? 0 : (code ? -1 : 1);
#endif
}
}

extern "C" int
cf_regexp_pcre () noexcept
{
#ifdef CHEZ_PCRE2
  return 1;
#else
  return 0;
#endif
}

extern "C" Pattern *
cf_regexp_new (const char *expression, int flags) noexcept
try
  {
    auto *p = new Pattern {};
#ifdef CHEZ_PCRE2
#ifndef _WIN32
    if (flags & 2)
#endif
      {
        int err;
        PCRE2_SIZE at;
        auto options = PCRE2_UTF | PCRE2_UCP | PCRE2_MULTILINE | PCRE2_ALT_CIRCUMFLEX
          | PCRE2_NEVER_BACKSLASH_C
          | ((flags & 1) ? PCRE2_CASELESS : 0);
        p->code = pcre2_compile (reinterpret_cast<PCRE2_SPTR> (expression), PCRE2_ZERO_TERMINATED,
                                 options, &err, &at, nullptr);
        p->data = pcre2_match_data_create (10, nullptr);
        p->context = pcre2_match_context_create (nullptr);
        if (p->code && p->data && p->context)
          {
            pcre2_set_match_limit (p->context, 1000000);
            pcre2_set_depth_limit (p->context, 2000);
            pcre2_set_heap_limit (p->context, 8192);
            return p;
          }
        pcre2_match_context_free (p->context);
        pcre2_match_data_free (p->data);
        pcre2_code_free (p->code);
        delete p;
        return nullptr;
      }
#endif
#ifndef _WIN32
    p->locale = newlocale (LC_ALL_MASK, "C.UTF-8", nullptr);
    if (!p->locale) p->locale = newlocale (LC_ALL_MASK, "en_US.UTF-8", nullptr);
    if (p->locale)
      {
        UseLocale use (p->locale);
        if (use.previous && regcomp (&p->compiled, expression,
                                    REG_EXTENDED | REG_NEWLINE | ((flags & 1) ? REG_ICASE : 0)) == 0)
          return p;
      }
    if (p->locale) freelocale (p->locale);
    delete p;
    return nullptr;
#endif
  }
catch (...) { return nullptr; }

extern "C" void
cf_regexp_free (Pattern *p) noexcept
{
  if (!p) return;
#ifdef CHEZ_PCRE2
  if (p->code)
    {
      pcre2_match_context_free (p->context);
      pcre2_match_data_free (p->data);
      pcre2_code_free (p->code);
    }
# ifndef _WIN32
  else
# endif
#endif
#ifndef _WIN32
    {
      regfree (&p->compiled);
      freelocale (p->locale);
    }
#endif
  delete p;
}

// The caller supplies a Scheme string encoded by string->utf8. No foreign
// pointers into it survive the call. A negative direction asks for only the
// last hit, a positive one the first hit, and zero a full scan.
extern "C" int
cf_regexp_range (Pattern *p, const char *bytes, size_t length, unsigned char *out,
                 int capacity, int groups, int from, int to, int direction) noexcept
{
  if (!p || length > INT32_MAX || capacity < 1 || capacity > 10000 || groups < 1 || groups > 10
      || from < 0 || (to != -1 && to < from))
    return -1;
#ifndef _WIN32
  UseLocale use (p->locale);
  if (!use.previous) return -1;
#endif
  if (!length) bytes = "";
  auto boundary = [&] (size_t i) { return i == length || (bytes[i] & 0xc0) != 0x80; };
  auto advance = [&] (size_t a, size_t b, uint32_t pos) {
    while (a < b) pos += boundary (a++);
    return pos;
  };
  auto skip = [&] (size_t i, int n) {
    while (i < length && n > 0)
      {
        do ++i; while (!boundary (i));
        --n;
      }
    return i;
  };
  int count = 0;
  uint32_t offset = from;
  size_t cursor = skip (0, from);
  size_t limit = to < 0 ? length : skip (cursor, to - from);
  while (cursor <= limit)
    {
      regmatch_t matches[10];
      int code = search (p, bytes, cursor, limit, limit == length || bytes[limit] == '\n',
                         matches, groups);
      if (code == 0) break;
      if (code < 0) return code;
      if (direction) count = 1;
      else if (++count > capacity) break;
      size_t a = matches[0].rm_so, b = matches[0].rm_eo;
      if (a < cursor || b < a || b > limit || !boundary (a) || !boundary (b)) return -1;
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
          std::memcpy (out + i * sizeof pair, pair, sizeof pair);
        }
      if (direction > 0) break;
      if (direction == 0) out += 8 * groups;
      cursor = b;
      offset = end;
      if (a == b)
        {
          if (cursor == limit) break;
          cursor = skip (cursor, 1);
          ++offset;
        }
    }
  return count;
}

extern "C" int
cf_regexp_scan (Pattern *p, const char *bytes, size_t length, unsigned char *out,
                int capacity, int groups) noexcept
{
  return cf_regexp_range (p, bytes, length, out, capacity, groups, 0, -1, 0);
}
