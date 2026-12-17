// SPDX-License-Identifier: GPL-3.0-or-later
// One local file per process.  A successful exit commits the byte stream.
// Never invoke Lisp or inherit pointers to a buffer in this worker.
#include "unicode-stream.hpp"
#include <limits>
#include "file-version.h"

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {
enum Status { ok, usage, inaccessible, not_regular, changed, invalid_utf8, io_error, invalid_utf16 };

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

constexpr size_t block_size = 65536;

// Only normalize endings after the probe has verified uniform input.
Status
deliver (unsigned char *bytes, size_t n, int coding, off_t &decoded)
{
  int eol = coding & EMACS_FILE_EOL_MASK;
  if (eol == EMACS_FILE_CRLF)
    n = std::remove (bytes, bytes + n, '\r') - bytes;
  else if (eol == EMACS_FILE_CR)
    std::replace (bytes, bytes + n, '\r', '\n');
  if (n > uintmax_t (decoded))
    return changed;
  if (!send_bytes (bytes, n))
    return io_error;
  decoded -= n;
  return ok;
}

// The visit header commits to a decoded UTF-8 byte count before any
// text is delivered.  Probe and replay the same descriptor, retaining
// one output block.  No decoded copy of the whole file is needed.
struct Utf16File
{
  int fd;
  Status status = ok;

  static size_t refill (void *context, unsigned char *out, size_t size)
  {
    auto &file = *static_cast<Utf16File *> (context);
    size_t pos = 0;
    while (pos < size)
      {
        ssize_t n = read (file.fd, out + pos, size - pos);
        if (n < 0 && errno == EINTR)
          continue;
        if (n <= 0)
          {
            file.status = n ? io_error : changed;
            return SIZE_MAX;
          }
        pos += n;
      }
    return size;
  }

  Status pass (off_t size, int &coding, off_t &decoded, bool probe)
  {
    if (size % 2 || uintmax_t (size - 2) > SIZE_MAX)
      return invalid_utf16;
    if (lseek (fd, 2, SEEK_SET) != 2)
      return io_error;
    emacs_unicode::Utf16Input input {refill, this, size_t (size - 2),
      bool (coding & EMACS_FILE_UTF16LE), true, {}, 0, 0, {}};
    unsigned char bytes[block_size];
    bool previous_cr = false;
    uintmax_t count = 0, cr = 0, lf = 0, pairs = 0;
    for (;;)
      {
        size_t n = input.fill (bytes, sizeof bytes);
        if (n == SIZE_MAX)
          return status == ok ? invalid_utf16 : status;
        if (!n)
          break;
        if (probe)
          {
            count += n;
            for (size_t i = 0; i < n; ++i)
              {
                lf += bytes[i] == '\n';
                pairs += previous_cr && bytes[i] == '\n';
                previous_cr = bytes[i] == '\r';
                cr += previous_cr;
              }
          }
        else if (Status result = deliver (bytes, n, coding, decoded); result != ok)
          return result;
      }
    if (probe)
      {
        if (pairs && cr == pairs && lf == pairs)
          {
            coding |= EMACS_FILE_CRLF;
            count -= pairs;
          }
        else if (cr && !lf)
          coding |= EMACS_FILE_CR;
        if (count > uintmax_t (std::numeric_limits<off_t>::max ()))
          return io_error;
        decoded = count;
      }
    return ok;
  }
};

// Keep the first read for streaming.  Further probes use pread so the
// sequential file offset stays just past the cached bytes.
Status
detect (int fd, off_t size, unsigned char *first, size_t &cached,
        int &coding, off_t &decoded)
{
  constexpr unsigned char bom[] = {0xef, 0xbb, 0xbf};
  const size_t prefix = std::min<off_t> (size, sizeof bom);
  while (cached < prefix)
    {
      ssize_t n = read (fd, first + cached,
                        std::min<off_t> (block_size - cached, size - cached));
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        return n ? io_error : changed;
      cached += n;
    }
  if (cached >= 2 && ((first[0] == 0xff && first[1] == 0xfe)
                      || (first[0] == 0xfe && first[1] == 0xff)))
    {
      coding = EMACS_FILE_BOM | (first[0] == 0xff ? EMACS_FILE_UTF16LE : EMACS_FILE_UTF16BE);
      return Utf16File {fd}.pass (size, coding, decoded, true);
    }
  off_t pos = cached;
  if (cached >= sizeof bom && !std::memcmp (first, bom, sizeof bom))
    {
      coding = EMACS_FILE_BOM;
      decoded -= sizeof bom;
      cached -= sizeof bom;
      std::memmove (first, first + sizeof bom, cached);
    }

  // Conversion requires uniform endings.  A bare LF or both a lone CR
  // and a pair settle the decision even if the rest of the file is huge.
  unsigned char probe[block_size];
  const unsigned char *data = first;
  size_t length = cached;
  bool previous_cr = false, lone_cr = false;
  off_t pairs = 0;
  for (;;)
    {
      if (length && !std::memchr (data, '\n', length))
        {
          lone_cr |= previous_cr || std::memchr (data, '\r', length - 1);
          previous_cr = data[length - 1] == '\r';
        }
      else
        for (size_t i = 0; i < length; ++i)
          {
            if (data[i] == '\n')
              {
                if (!previous_cr)
                  return ok;
                ++pairs;
              }
            else if (previous_cr)
              lone_cr = true;
            previous_cr = data[i] == '\r';
          }
      // A trailing CR may still pair with the next block's first LF.
      if (pairs && lone_cr)
        return ok;
      if (pos == size)
        break;
      ssize_t n;
      do
        n = pread (fd, probe, std::min<off_t> (block_size, size - pos), pos);
      while (n < 0 && errno == EINTR);
      if (n <= 0)
        return n ? io_error : changed;
      pos += n;
      data = probe;
      length = n;
    }
  lone_cr |= previous_cr;
  if (pairs && !lone_cr)
    {
      coding |= EMACS_FILE_CRLF;
      decoded -= pairs;
    }
  else if (lone_cr && !pairs)
    coding |= EMACS_FILE_CR;
  return ok;
}

Status
stream (int fd, const char *path, const struct stat &before, bool visit)
{
  struct stat current;
  if (fstat (fd, &current) != 0 || !emacs_same_file_version (before, current))
    return changed;
  // Bind the payload to the exact version opened, including replacement
  // between worker exit and publication of an editor buffer.
  unsigned char buf[block_size + 4];
  size_t cached = 0;
  char header[EMACS_FILE_VERSION_SIZE + 32];
  int len = emacs_file_version (header, &before);
  if (!len)
    return io_error;
  int coding = EMACS_FILE_LF;
  off_t remaining = before.st_size, decoded = remaining;
  if (visit)
    {
      Status status = detect (fd, remaining, buf, cached, coding, decoded);
      if (status != ok)
        return status;
      if (coding & EMACS_FILE_UTF16_MASK)
        remaining = 0;
      else if (coding & EMACS_FILE_BOM)
        remaining -= 3;
      int extra = std::snprintf (header + len - 1, 32, " %d %lld\n",
                                  coding, static_cast<long long> (decoded));
      if (extra <= 0 || extra >= 32)
        return io_error;
      len += extra - 1;
    }
  if (!send_bytes (reinterpret_cast<unsigned char *> (header), len))
    return io_error;
  if (coding & EMACS_FILE_UTF16_MASK)
    {
      Status status = Utf16File {fd}.pass (before.st_size, coding, decoded, false);
      if (status != ok)
        return status;
    }
  size_t held = 0;
  while (remaining > 0)
    {
      ssize_t n = cached;
      if (cached)
        cached = 0;
      else
        n = read (fd, buf + held, std::min<off_t> (block_size, remaining));
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0)
        return io_error;
      if (!n)
        return changed;
      remaining -= n;
      size_t end = held + n;
      size_t complete = emacs_unicode::validated_prefix (buf, end, remaining != 0);
      if (complete == SIZE_MAX)
        return invalid_utf8;
      if (Status result = deliver (buf, complete, coding, decoded); result != ok)
        return result;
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
  if (fstat (fd, &current) != 0 || !emacs_same_file_version (before, current)
      || stat (path, &current) != 0 || !emacs_same_file_version (before, current))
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
