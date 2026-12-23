// SPDX-License-Identifier: GPL-3.0-or-later
// File operations selected in Scheme. Never overwrite an existing entry,
// even if another process creates it while the confirmation is on screen.
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

namespace {
struct File
{
  int fd;
  ~File () { if (fd >= 0) close (fd); }
};

// Opaque 56-byte snapshot shared with (cf actions) and (cf git).
void
stamp (const struct stat &st, unsigned char *out)
{
#ifdef __APPLE__
  auto m = st.st_mtimespec, c = st.st_ctimespec;
#else
  auto m = st.st_mtim, c = st.st_ctim;
#endif
  uint64_t data[] = {uint64_t (st.st_dev), uint64_t (st.st_ino), uint64_t (st.st_size),
                     uint64_t (m.tv_sec), uint64_t (m.tv_nsec),
                     uint64_t (c.tv_sec), uint64_t (c.tv_nsec)};
  std::memcpy (out, data, sizeof data);
}

bool
matches (const struct stat &st, const unsigned char *expected)
{
  unsigned char now[56];
  stamp (st, now);
  return S_ISREG (st.st_mode) && !std::memcmp (now, expected, sizeof now);
}

int
exclusive_rename (const char *from, const char *to)
{
#ifdef __APPLE__
  return renamex_np (from, to, RENAME_EXCL);
#elif defined __linux__ && defined RENAME_NOREPLACE
  return renameat2 (AT_FDCWD, from, AT_FDCWD, to, RENAME_NOREPLACE);
#else
  errno = ENOTSUP;
  return -1;
#endif
}
}

extern "C" int
cf_file_stamp (const char *path, unsigned char *out)
{
  struct stat st {};
  if (lstat (path, &st))
    return errno == ENOENT ? 0 : -1;
  if (!S_ISREG (st.st_mode))
    return -1;
  stamp (st, out);
  return 1;
}

// Dired displays and marks the same snapshot. Prefix the metadata with
// the exact stamp used for guarded publication. Never follow a symlink.
extern "C" int
cf_directory_info (const char *path, unsigned char *out)
{
  struct stat st {};
  if (lstat (path, &st))
    return -1;
  stamp (st, out);
  uint64_t extra[] = {uint64_t (st.st_mode & 07777), uint64_t (st.st_nlink),
                      uint64_t (st.st_uid == geteuid ())};
  std::memcpy (out + 56, extra, sizeof extra);
  return S_ISREG (st.st_mode) ? 1 : S_ISDIR (st.st_mode) ? 2 : S_ISLNK (st.st_mode) ? 3 : 0;
}

// A visited buffer can itself name a symlink. Follow it only to compare
// identities, never to choose the source of a write.
extern "C" int
cf_file_alias (const char *visited, const unsigned char *expected)
{
  struct stat st {};
  if (stat (visited, &st) || !S_ISREG (st.st_mode))
    return 0;
  unsigned char actual[56];
  stamp (st, actual);
  return !std::memcmp (actual, expected, 2 * sizeof (uint64_t));
}

extern "C" int
cf_file_action (int op, const char *from, const char *to, const unsigned char *expected) noexcept
try
  {
    auto result = [] (int rc) { return !rc ? 1 : errno == EEXIST ? 0 : -1; };
    if (op == 2)
      return result (mkdir (to, 0777));
    struct stat st {};
    if (lstat (from, &st))
      return -2;
    // Relocate a reviewed attachment to private trash, including the
    // link itself when it is a symlink. Never follow or modify its target.
    if (op == 7)
      {
        unsigned char now[56];
        stamp (st, now);
        if ((!S_ISREG (st.st_mode) && !S_ISLNK (st.st_mode))
            || std::memcmp (now, expected, sizeof now))
          return -2;
        if (st.st_uid != geteuid ())
          return -3;
        return result (exclusive_rename (from, to));
      }
    if (!matches (st, expected))
      return -2;
    if (op == 5 || op == 6)
      {
        if (op == 5 && st.st_uid != geteuid ())
          return -3;
        return result (op == 5 ? link (from, to) : symlink (from, to));
      }
    if (op == 1)
      {
        if (st.st_nlink != 1 || st.st_uid != geteuid ())
          return -3;
        return result (exclusive_rename (from, to));
      }
    if (op != 0 && op != 3 && op != 4)
      return -1;

    File input {open (from, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)};
    if (input.fd < 0 || fstat (input.fd, &st) || !matches (st, expected))
      return -2;
    std::string temp (to);
    temp += ".copy-XXXXXX";
    File output {mkstemp (temp.data ())};
    if (output.fd < 0)
      return -1;
    struct Cleanup
    {
      const char *path;
      ~Cleanup () { unlink (path); }
    } cleanup {temp.c_str ()};
    // Use descriptors for gzip too. Keep the source intact until the user
    // explicitly chooses to remove it. Publish only after a complete stream.
    struct Stream
    {
      gzFile stream = nullptr;
      ~Stream () { if (stream) gzclose (stream); }
    } gzip;
    if (op != 0)
      {
        int fd = dup (op == 3 ? output.fd : input.fd);
        if (fd < 0) return -1;
        gzip.stream = gzdopen (fd, op == 3 ? "wb" : "rb");
        if (!gzip.stream) { close (fd); return -1; }
        if (op == 4 && gzdirect (gzip.stream)) return -4;
      }
    // Copy only the reviewed length, even if another writer keeps appending.
    off_t left = st.st_size, expanded = 0;
    while (left > 0 || op == 4)
      {
        char buf[65536];
        ssize_t n = op == 4 ? gzread (gzip.stream, buf, sizeof buf)
          : read (input.fd, buf, left < off_t (sizeof buf) ? size_t (left) : sizeof buf);
        if (op == 4)
          {
            if (!n && gzeof (gzip.stream)) break;
            if (n <= 0 || (expanded += n) > 256 * 1024 * 1024) return -4;
          }
        if (n < 0 && errno == EINTR)
          continue;
        if (n <= 0)
          return -2;
        if (op != 4) left -= n;
        if (op == 3)
          {
            if (gzwrite (gzip.stream, buf, static_cast<unsigned> (n)) != n) return -1;
            continue;
          }
        for (ssize_t at = 0; at < n; )
          {
            ssize_t wrote = write (output.fd, buf + at, n - at);
            if (wrote < 0 && errno == EINTR)
              continue;
            if (wrote <= 0)
              return -1;
            at += wrote;
          }
      }
    if (gzip.stream)
      {
        auto status = gzclose (gzip.stream);
        gzip.stream = nullptr;
        if (status != Z_OK) return -4;
      }
    // The new file is private. Preserve the owner's executable bit.
    if (fchmod (output.fd, 0600 | (st.st_mode & S_IXUSR)) || fsync (output.fd))
      return -1;
    if (lstat (from, &st) || !matches (st, expected))
      return -2;
    return result (link (temp.c_str (), to));
  }
catch (...) { return -1; }

extern "C" int
cf_file_chmod (const char *path, int mode, const unsigned char *expected) noexcept
{
  if (mode < 0 || mode > 0777) return -1;
  File f {open (path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)};
  struct stat st {};
  if (f.fd < 0 || fstat (f.fd, &st) || !matches (st, expected)) return -2;
  if (st.st_nlink != 1 || st.st_uid != geteuid ()) return -3;
  return fchmod (f.fd, mode) == 0 ? 1 : -1;
}

// Read a plain or gzip-compressed Info manual from a configured directory.
// The byte cap also applies after decompression. zlib accepts concatenated
// streams and verifies each trailer before reporting end of input.
extern "C" intptr_t
cf_info_read (const char *file, unsigned char *out, size_t cap) noexcept
{
  File input {open (file, O_RDONLY | O_CLOEXEC | O_NONBLOCK)};
  struct stat st;
  if (input.fd < 0 || fstat (input.fd, &st) || !S_ISREG (st.st_mode)
      || st.st_size > 16 * 1024 * 1024 || cap > 16 * 1024 * 1024)
    return -1;
  auto stream = gzdopen (input.fd, "rb");
  if (!stream) return -1;
  input.fd = -1;
  int n = gzread (stream, out, static_cast<unsigned> (cap));
  bool complete = gzeof (stream);
  if (gzclose (stream) != Z_OK || n < 0) return -1;
  return complete ? n : -2;
}
