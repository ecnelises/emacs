// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef EMACS_REMOTE_SAVE_H
#define EMACS_REMOTE_SAVE_H

#include "file-stage.h"
#include "buffer.hpp"
#include "remote-watch.h"
#include <algorithm>
#include <limits>
#include <string>
#include <sys/file.h>
#if defined __APPLE__ || defined __linux__
# include <sys/random.h>
#endif

namespace emacs_stage {
enum class Save { saved, conflict, refused, failed };

inline bool
copy_range (int source, int output, off_t start, off_t end)
{
  char block[65536];
  while (start < end)
    {
      size_t count = std::min<off_t> (sizeof block, end - start);
      ssize_t n = pread (source, block, count, start);
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        return false;
      // Leave holes for all-zero blocks in large sparse files.
      if (std::all_of (block, block + n, [] (char c) { return c == 0; }))
        {
          if (lseek (output, n, SEEK_CUR) < 0)
            return false;
        }
      else if (!send_all (output, block, n))
        return false;
      start += n;
    }
  return true;
}

inline bool
write_text (int fd, const emacs::text::TextStorage &text)
{
  for (size_t pos = 0; pos < text.bytes (); )
    {
      auto part = text.span (pos);
      if (!send_all (fd, reinterpret_cast<const char *> (part.data ()), part.size ()))
        return false;
      pos += part.size ();
    }
  return true;
}

// A save ends the session.  Hold the advisory lock until the source
// closes so two participating helpers cannot both publish this version.
inline Save
replace_range (int source, const char *path, const struct stat &original,
               const RemoteWatch &watch, off_t start, off_t end,
               const emacs::text::TextStorage &text)
{
  size_t length = text.bytes ();
  if (original.st_uid != geteuid () || original.st_nlink != 1
      || !(original.st_mode & S_IWUSR) || (original.st_mode & 07000)
      || start < 0 || start > end || end > original.st_size)
    return Save::refused;
  off_t kept = original.st_size - (end - start);
  if (std::numeric_limits<off_t>::max () - kept < static_cast<off_t> (length))
    return Save::refused;
  if (flock (source, LOCK_EX | LOCK_NB) < 0 || !watch.matches ())
    return Save::conflict;

  const char *leaf = std::strrchr (path, '/') + 1;
  std::string parent (path, leaf);
  int dir = open (parent.c_str (), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
  if (dir < 0)
    return Save::refused;
  struct stat directory;
  auto current = [&] {
    struct stat st;
    return fstatat (dir, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0
      && S_ISREG (st.st_mode) && emacs_same_file_version (original, st)
      && watch.matches ();
  };
  if (fstat (dir, &directory) < 0
      || ((directory.st_mode & 0022) && !(directory.st_mode & S_ISVTX))
      || !current ())
    {
      close (dir);
      return Save::refused;
    }

  unsigned long long nonce;
#if defined __APPLE__ || defined __linux__
  if (getentropy (&nonce, sizeof nonce) != 0)
#endif
    {
      close (dir);
      return Save::failed;
    }
  char name[48];
  std::snprintf (name, sizeof name, ".emacs-range-%016llx", nonce);
  int output = openat (dir, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC
                       | O_NOFOLLOW, 0600);
  if (output < 0)
    {
      close (dir);
      return Save::failed;
    }

  struct stat staged, entry;
  bool ready = copy_range (source, output, 0, start)
    && write_text (output, text)
    && copy_range (source, output, end, original.st_size)
    && ftruncate (output, kept + length) == 0
    && preserve_metadata (source, output, original, false)
    && fsync (output) == 0 && fstat (output, &staged) == 0
    && staged.st_size == kept + static_cast<off_t> (length)
    && staged.st_uid == original.st_uid && staged.st_gid == original.st_gid
    && staged.st_mode == original.st_mode && staged.st_nlink == 1;
  Save result = Save::failed;
  if (close (output) == 0 && ready
      && fstatat (dir, name, &entry, AT_SYMLINK_NOFOLLOW) == 0
      && emacs_same_file_version (staged, entry))
    {
      if (!current ())
        result = Save::conflict;
      else if (renameat (dir, name, dir, leaf) == 0)
        {
          result = Save::saved;
          // The rename has committed even if directory sync is unsupported.
          (void) fsync (dir);
        }
    }
  if (result != Save::saved)
    unlinkat (dir, name, 0);
  close (dir);
  return result;
}
}
#endif
