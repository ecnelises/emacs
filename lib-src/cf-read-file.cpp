// SPDX-License-Identifier: GPL-3.0-or-later
// One local file per process.  A successful exit commits the byte stream.
// Never invoke Lisp or inherit pointers to a buffer in this worker.
#include "snapshot.h"

#include <cerrno>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {
enum Status { ok, usage, inaccessible, not_regular, changed, invalid_utf8, io_error };

bool
same_version (const struct stat &a, const struct stat &b)
{
#ifdef __APPLE__
  auto am = a.st_mtimespec, bm = b.st_mtimespec;
  auto ac = a.st_ctimespec, bc = b.st_ctimespec;
#else
  auto am = a.st_mtim, bm = b.st_mtim;
  auto ac = a.st_ctim, bc = b.st_ctim;
#endif
  return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
    && am.tv_sec == bm.tv_sec && am.tv_nsec == bm.tv_nsec
    && ac.tv_sec == bc.tv_sec && ac.tv_nsec == bc.tv_nsec;
}

bool
send_bytes (const unsigned char *data, size_t size)
{
  while (size)
    {
      ssize_t n = write (STDOUT_FILENO, data, size);
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        return false;
      data += n;
      size -= n;
    }
  return true;
}

Status
stream (int fd, const char *path, const struct stat &before)
{
  struct stat current;
  if (fstat (fd, &current) != 0 || !same_version (before, current))
    return changed;
  // Bind the payload to the exact version opened, including replacement
  // between worker exit and publication of an editor buffer.
#ifdef __APPLE__
  auto m = before.st_mtimespec, c = before.st_ctimespec;
#else
  auto m = before.st_mtim, c = before.st_ctim;
#endif
  char header[192];
  int len = std::snprintf (header, sizeof header, "%lld %llu %lld %lld %ld %lld %ld\n",
                           static_cast<long long> (before.st_size),
                           static_cast<unsigned long long> (before.st_ino),
                           static_cast<long long> (before.st_dev),
                           static_cast<long long> (m.tv_sec), m.tv_nsec,
                           static_cast<long long> (c.tv_sec), c.tv_nsec);
  if (len <= 0 || static_cast<size_t> (len) >= sizeof header
      || !send_bytes (reinterpret_cast<unsigned char *> (header), len))
    return io_error;

  unsigned char buf[65536 + 4];
  size_t held = 0;
  off_t remaining = before.st_size;
  while (remaining > 0)
    {
      ssize_t n = read (fd, buf + held, remaining > 65536 ? 65536 : remaining);
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0)
        return io_error;
      if (!n)
        return changed;
      remaining -= n;
      size_t end = held + n, complete = end;
      // Defer the final non-ASCII scalar when it could straddle reads.
      if (remaining && buf[end - 1] >= 0x80)
        {
          do
            {
              --complete;
              if (end - complete > 4)
                return invalid_utf8;
            }
          while (complete && (buf[complete] & 0xc0) == 0x80);
        }
      if (!emacs_utf8_valid (buf, complete))
        return invalid_utf8;
      if (!send_bytes (buf, complete))
        return io_error;
      held = end - complete;
      std::memmove (buf, buf + complete, held);
    }
  // Some virtual files advertise a zero size but still return data.
  ssize_t extra;
  do
    extra = read (fd, buf, 1);
  while (extra < 0 && errno == EINTR);
  if (extra < 0)
    return io_error;
  if (extra)
    return changed;
  // Detect both writes through the open file and replacement at PATH.
  if (fstat (fd, &current) != 0 || !same_version (before, current)
      || stat (path, &current) != 0 || !same_version (before, current))
    return changed;
  return ok;
}
}

int
main (int argc, char **argv)
{
  if (argc != 2 || argv[1][0] != '/')
    return usage;
  struct stat before;
  if (stat (argv[1], &before) != 0)
    return inaccessible;
  if (!S_ISREG (before.st_mode) || before.st_size < 0)
    return not_regular;
  int fd = open (argv[1], O_RDONLY | O_NONBLOCK | O_NOCTTY);
  if (fd < 0)
    return inaccessible;
  Status result = stream (fd, argv[1], before);
  return close (fd) != 0 && result == ok ? io_error : result;
}
