// SPDX-License-Identifier: GPL-3.0-or-later
// A single read-only file session on stdin/stdout.  No path arguments,
// shell parsing, directory traversal commands or listening sockets.
#include "blake3.h"
#include "snapshot.h"
#include "remote-watch.h"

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

// Keep read-ahead visible to the event loop.  stdio can hide a complete
// request from poll, or block on a partial line while the file changes.
class Requests
{
  char buffer[1024];
  size_t pos = 0, used = 0;

public:
  Status read_frame (char *dest, size_t limit, bool line,
                     const RemoteWatch *watch = nullptr)
  {
    for (size_t i = 0; i < limit; ++i)
      {
        while (pos == used)
          {
            if (watch)
              switch (watch->wait ())
                {
                case RemoteWatch::failure: return io_error;
                case RemoteWatch::invalidated: return changed;
                case RemoteWatch::recheck:
                  if (!watch->matches ())
                    return changed;
                  continue;
                case RemoteWatch::input: break;
                }
            ssize_t n = read (STDIN_FILENO, buffer, sizeof buffer);
            if (n < 0 && errno == EINTR)
              continue;
            if (n < 0)
              return io_error;
            if (!n)
              {
                dest[0] = 0;
                return i || !watch ? protocol : ok;
              }
            pos = 0;
            used = n;
          }
        dest[i] = buffer[pos++];
        if (dest[i] == 0)
          return protocol;
        if (line && dest[i] == '\n')
          {
            dest[i + 1] = 0;
            return ok;
          }
      }
    dest[limit] = 0;
    return line ? protocol : ok;
  }
};

Status
serve (int fd, const char *path, Requests &requests)
{
  struct stat st;
  if (fstat (fd, &st) != 0)
    return inaccessible;
  if (!S_ISREG (st.st_mode) || st.st_size < 0)
    return not_regular;
  const off_t size = st.st_size;
  RemoteWatch watch (fd, path, st);
  char line[96];
  for (;;)
    {
      Status status = requests.read_frame (line, sizeof line - 1, true, &watch);
      if (status != ok || !line[0])
        return status;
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
      if (!watch.matches ())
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
      if (!watch.matches ())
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
}
}

int
main (int argc, char **argv)
{
  char line[64], path[16385];
  Requests requests;
  off_t length;
  if (argc != 2 || std::strcmp (argv[1], "--stdio") != 0
      || requests.read_frame (line, sizeof line - 1, true) != ok
      || !parse (line, "ER1 ", length) || !length || length >= (off_t) sizeof path
      || requests.read_frame (path, length, false) != ok
      || path[0] != '/'
      || !emacs_utf8_valid (reinterpret_cast<unsigned char *> (path), length))
    return protocol;
  int fd = open (path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
  if (fd < 0)
    return inaccessible;
  Status result = serve (fd, path, requests);
  close (fd);
  return result;
}
