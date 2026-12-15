// SPDX-License-Identifier: GPL-3.0-or-later
// One local file per process.  A successful exit commits the byte stream.
// Never invoke Lisp or inherit pointers to a buffer in this worker.
#include "snapshot.h"
#include "file-version.h"

#include <algorithm>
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

// Inspect before streaming so a late mixed ending never requires undoing
// transformations already sent to the editor.  A bare LF is decisive:
// both Unix and mixed files retain every byte after the optional BOM.
Status
detect (int fd, off_t size, unsigned char *buf, int &coding, off_t &decoded)
{
  const unsigned char bom[] = {0xef, 0xbb, 0xbf};
  bool signature = size >= 3, previous_cr = false, bare_lf = false;
  off_t cr = 0, pairs = 0;
  for (off_t pos = 0; pos < size && !bare_lf; )
    {
      ssize_t n = pread (fd, buf, std::min<off_t> (65536, size - pos), pos);
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        return n ? io_error : changed;
      for (ssize_t i = 0; i < n; ++i)
        {
          unsigned char c = buf[i];
          if (pos + i < 3 && c != bom[pos + i])
            signature = false;
          if (c == '\n')
            {
              if (!previous_cr)
                {
                  bare_lf = true;
                  break;
                }
              ++pairs;
            }
          previous_cr = c == '\r';
          cr += previous_cr;
        }
      pos += n;
    }
  if (signature)
    {
      coding = EMACS_FILE_BOM;
      decoded -= 3;
    }
  if (bare_lf)
    return ok;
  if (cr && pairs == cr)
    {
      coding |= EMACS_FILE_CRLF;
      decoded -= pairs;
    }
  else if (cr && !pairs)
    coding |= EMACS_FILE_CR;
  return ok;
}

Status
stream (int fd, const char *path, const struct stat &before, bool visit)
{
  struct stat current;
  if (fstat (fd, &current) != 0 || !same_version (before, current))
    return changed;
  // Bind the payload to the exact version opened, including replacement
  // between worker exit and publication of an editor buffer.
  unsigned char buf[65536 + 4];
  char header[EMACS_FILE_VERSION_SIZE + 32];
  int len = emacs_file_version (header, &before);
  if (!len)
    return io_error;
  int coding = EMACS_FILE_LF;
  off_t remaining = before.st_size, decoded = remaining;
  if (visit)
    {
      Status status = detect (fd, remaining, buf, coding, decoded);
      if (status != ok)
        return status;
      if (coding & EMACS_FILE_BOM)
        {
          if (lseek (fd, 3, SEEK_SET) != 3)
            return io_error;
          remaining -= 3;
        }
      int extra = std::snprintf (header + len - 1, 32, " %d %lld\n",
                                  coding, static_cast<long long> (decoded));
      if (extra <= 0 || extra >= 32)
        return io_error;
      len += extra - 1;
    }
  if (!send_bytes (reinterpret_cast<unsigned char *> (header), len))
    return io_error;
  size_t held = 0;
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
      size_t count = complete;
      if ((coding & EMACS_FILE_EOL_MASK) == EMACS_FILE_CRLF)
        count = std::remove (buf, buf + complete, '\r') - buf;
      else if ((coding & EMACS_FILE_EOL_MASK) == EMACS_FILE_CR)
        std::replace (buf, buf + complete, '\r', '\n');
      if (count > static_cast<size_t> (decoded))
        return changed;
      if (!send_bytes (buf, count))
        return io_error;
      decoded -= count;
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
  if (extra || decoded)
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
  bool visit = argc == 3 && std::strcmp (argv[2], "--visit") == 0;
  if ((argc != 2 && !visit) || argv[1][0] != '/')
    return usage;
  struct stat before;
  if (stat (argv[1], &before) != 0)
    return inaccessible;
  if (!S_ISREG (before.st_mode) || before.st_size < 0)
    return not_regular;
  int fd = open (argv[1], O_RDONLY | O_NONBLOCK | O_NOCTTY);
  if (fd < 0)
    return inaccessible;
  Status result = stream (fd, argv[1], before, visit);
  return close (fd) != 0 && result == ok ? io_error : result;
}
