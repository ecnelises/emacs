// SPDX-License-Identifier: GPL-3.0-or-later
// Linear-space Myers bisection. Work is bounded for unrelated files.
// If the search budget is exhausted we return a larger valid replacement,
// never a partial script or a guessed match.
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <string>
#include <string_view>
#include <vector>

namespace {
constexpr size_t max_tokens = 1 << 20;
constexpr size_t max_bytes = 32 << 20;
using Hunk = std::array<uint32_t, 4>;

struct Tokens
{
  std::string normalized;
  std::vector<std::string_view> entries;

  bool scan (std::string_view s, int flags)
  {
    size_t written = 0;
    if (flags & 1) normalized.resize (s.size ());
    while (!s.empty ())
      {
        if (entries.size () >= max_tokens) return false;
        if (flags & 2)
          {
            size_t n = 1;
            while (n < s.size () && (static_cast<unsigned char> (s[n]) & 0xc0) == 0x80)
              ++n;
            entries.push_back (s.substr (0, n));
            s.remove_prefix (n);
            continue;
          }
        auto eol = s.find ('\n');
        size_t n = eol == s.npos ? s.size () : eol + 1;
        auto part = s.substr (0, n);
        if (flags & 1)
          {
            auto begin = written;
            for (char c : part)
              if (c != ' ' && c != '\t' && c != '\r') normalized[written++] = c;
            part = std::string_view (normalized).substr (begin, written - begin);
          }
        entries.push_back (part);
        s.remove_prefix (n);
      }
    return true;
  }
};

struct Changes
{
  const Tokens &a, &b;
  int budget = 12'000'000;
  int64_t bytes = 256ll << 20;
  std::vector<int> forward, reverse;
  std::vector<Hunk> hunks;

  Changes (const Tokens &a, const Tokens &b) : a (a), b (b) {}

  bool equal (int i, int j)
  {
    auto left = a.entries[i], right = b.entries[j];
    if (left.size () != right.size ()) return false;
    bytes -= static_cast<int64_t> (left.size ());
    return left == right;
  }

  // Advance one diagonal of the edit graph from each end in turn.
  // On odd edit distances, a forward edge meets the preceding reverse
  // frontier. Even distances meet on the reverse pass.
  bool middle (int a0, int a1, int b0, int b1, int &sx, int &sy)
  {
    const int n = a1 - a0, m = b1 - b0, delta = n - m;
    const int limit = (n + m + 1) / 2, base = limit + 1;
    forward.assign (2 * limit + 3, -1);
    reverse.assign (2 * limit + 3, -1);
    forward[base + 1] = reverse[base + 1] = 0;
    for (int d = 0; d <= limit; ++d)
      for (int pass : {0, 1})
        {
          auto &here = pass ? reverse : forward;
          const auto &other = pass ? forward : reverse;
          for (int k = -d; k <= d; k += 2)
            {
              if (--budget < 0 || bytes < 0) return false;
              int p = base + k;
              int x = k == -d || (k != d && here[p - 1] < here[p + 1])
                      ? here[p + 1] : here[p - 1] + 1;
              int y = x - k;
              if (x < 0 || y < 0 || x > n || y > m)
                {
                  here[p] = -1;
                  continue;
                }
              while (x < n && y < m && (pass ? equal (a1 - 1 - x, b1 - 1 - y)
                                              : equal (a0 + x, b0 + y)))
                { ++x; ++y; }
              here[p] = x;
              if (bool (delta % 2) == bool (pass)) continue;
              int opposite = delta - k, reach = pass ? d : d - 1;
              if (opposite < -reach || opposite > reach) continue;
              int length = other[base + opposite];
              if (length < 0 || x + length < n) continue;
              sx = pass ? a1 - x : a0 + x;
              sy = pass ? b1 - y : b0 + y;
              return (sx != a0 || sy != b0) && (sx != a1 || sy != b1);
            }
        }
    return false;
  }

  void visit (int a0, int a1, int b0, int b1, int level = 0)
  {
    while (a0 < a1 && b0 < b1 && equal (a0, b0)) { ++a0; ++b0; }
    while (a0 < a1 && b0 < b1 && equal (a1 - 1, b1 - 1)) { --a1; --b1; }
    if (a0 == a1 && b0 == b1) return;
    int x, y;
    if (a0 < a1 && b0 < b1 && level < 64 && budget > 0 && bytes > 0
        && middle (a0, a1, b0, b1, x, y))
      {
        visit (a0, x, b0, y, level + 1);
        visit (x, a1, y, b1, level + 1);
      }
    else
      {
        Hunk next {uint32_t (a0), uint32_t (a1), uint32_t (b0), uint32_t (b1)};
        if (!hunks.empty () && hunks.back ()[1] == next[0] && hunks.back ()[3] == next[2])
          {
            hunks.back ()[1] = next[1];
            hunks.back ()[3] = next[3];
          }
        else hunks.push_back (next);
      }
  }
};
}

extern "C" int
cf_diff_ranges (const char *left, size_t alen, const char *right, size_t blen,
                int flags, unsigned char *out, size_t capacity) noexcept
{
  if (alen > max_bytes || blen > max_bytes || flags < 0 || flags > 2
      || (!left && alen) || (!right && blen)) return -1;
  try
    {
      Tokens a, b;
      if (!a.scan ({left, alen}, flags) || !b.scan ({right, blen}, flags)) return -1;
      Changes changes {a, b};
      changes.visit (0, static_cast<int> (a.entries.size ()), 0, static_cast<int> (b.entries.size ()));
      const auto n = changes.hunks.size ();
      if (n && n <= capacity && out) std::memcpy (out, changes.hunks.data (), n * sizeof (Hunk));
      return static_cast<int> (n);
    }
  catch (...) { return -1; }
}
