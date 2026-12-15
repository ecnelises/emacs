// SPDX-License-Identifier: GPL-3.0-or-later
// A single read-only file session on stdin/stdout.  No path arguments,
// shell parsing, directory traversal commands or listening sockets.
#include "blake3.h"
#include "file-version.h"
#include "snapshot.h"

#include <algorithm>
#include <array>
#include <cerrno>
#include <charconv>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <string_view>
#include <unistd.h>

namespace {
constexpr off_t page_size = EMACS_ROPE_BLOCK_BYTES;
enum Status { ok, protocol, inaccessible, not_regular, changed, invalid_utf8,
              io_error, out_of_range };

bool
parse (const char *line, std::string_view prefix, off_t &value)
{
  std::string_view input (line);
  if (!input.starts_with (prefix) || !input.ends_with ('\n'))
    return false;
  input.remove_prefix (prefix.size ());
  input.remove_suffix (1);
  const char *end = input.data () + input.size ();
  auto result = std::from_chars (input.data (), end, value);
  return result.ec == std::errc {} && result.ptr == end && value >= 0;
}

bool
matches (int fd, const char *path, const struct stat &version)
{
  struct stat st;
  return fstat (fd, &st) == 0 && emacs_same_file_version (version, st)
    && stat (path, &st) == 0 && emacs_same_file_version (version, st);
}

Status
serve (int fd, const char *path)
{
  struct stat st;
  if (fstat (fd, &st) != 0)
    return inaccessible;
  if (!S_ISREG (st.st_mode) || st.st_size < 0)
    return not_regular;
  const off_t size = st.st_size;
  char line[96];
  while (std::fgets (line, sizeof line, stdin))
    {
      off_t page;
      std::string_view known;
      if (line[0] == 'C')
        {
          std::string_view request (line);
          if (!request.starts_with ("C ") || request.size () < 69
              || request[66] != ' ' || !parse (line + 67, "", page))
            return protocol;
          known = request.substr (2, 64);
          if (known.find_first_not_of ("0123456789abcdef") != known.npos)
            return protocol;
        }
      else if (!parse (line, "P ", page))
        return protocol;
      if (page > (size ? (size - 1) / page_size : 0))
        return out_of_range;
      if (!matches (fd, path, st))
        return changed;

      // Round each interior page boundary down to the start of its
      // scalar.  Adjacent requests agree even when served out of order.
      const off_t start = page * page_size;
      const off_t end = start + std::min (size - start, page_size);
      const off_t base = std::max<off_t> (0, start - 3);
      const size_t need = end - base + (end < size);
      std::array<unsigned char, page_size + 4> data;
      for (size_t done = 0; done < need; )
        {
          ssize_t n = pread (fd, data.data () + done, need - done, base + done);
          if (n < 0 && errno == EINTR)
            continue;
          if (n <= 0)
            return n ? io_error : changed;
          done += n;
        }
      if (!matches (fd, path, st))
        return changed;

      auto boundary = [&] (off_t pos) {
        size_t i = pos - base;
        if (pos != size)
          while (i && (data[i] & 0xc0) == 0x80)
            --i;
        return i;
      };
      size_t first = boundary (start), last = boundary (end);
      if (end - base - (off_t) last > 3 || last < first || (size && first == last)
          || !emacs_utf8_valid (data.data () + first, last - first))
        return invalid_utf8;
      size_t count = last - first;
      bool same = false;
      if (!known.empty ())
        {
          char digest[65];
          emacs_blake3_hex (data.data () + first, count, digest);
          same = known == digest;
        }
      if (std::printf ("%s %lld %lld %lld %zu\n", same ? "SAME" : "ER1",
                       (long long) page, (long long) size,
                       (long long) (base + first), count) < 0
          || (!same && std::fwrite (data.data () + first, 1, count, stdout) != count)
          || std::fflush (stdout) != 0)
        return io_error;
    }
  return std::feof (stdin) ? ok : io_error;
}
}

int
main (int argc, char **argv)
{
  char line[64], path[16385];
  off_t length;
  if (argc != 2 || std::strcmp (argv[1], "--stdio") != 0
      || !std::fgets (line, sizeof line, stdin)
      || !parse (line, "ER1 ", length) || !length || length >= (off_t) sizeof path
      || std::fread (path, 1, length, stdin) != (size_t) length
      || path[0] != '/' || std::memchr (path, 0, length)
      || !emacs_utf8_valid (reinterpret_cast<unsigned char *> (path), length))
    return protocol;
  path[length] = 0;
  int fd = open (path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
  if (fd < 0)
    return inaccessible;
  Status result = serve (fd, path);
  close (fd);
  return result;
}
