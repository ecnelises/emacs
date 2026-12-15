// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef EMACS_FILE_STAGE_H
#define EMACS_FILE_STAGE_H

#include "file-version.h"
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>
#ifdef __APPLE__
#include <copyfile.h>
#include <sys/clonefile.h>
#elif defined __linux__
#include <sys/xattr.h>
#endif

namespace emacs_stage {
inline bool
send_all (int fd, const char *bytes, size_t count)
{
  while (count)
    {
      ssize_t n = write (fd, bytes, count);
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        return false;
      bytes += n;
      count -= n;
    }
  return true;
}

inline bool
preserve_metadata (int source, int output, const struct stat &original, bool backup)
{
#ifdef __APPLE__
  if (fcopyfile (source, output, nullptr, COPYFILE_METADATA) < 0)
    return false;
#elif defined __linux__
  // Do not silently drop an ACL or inherit a new one on replacement.
  if (flistxattr (source, nullptr, 0) != 0 || flistxattr (output, nullptr, 0) != 0)
    return false;
#else
  return false;
#endif
#ifdef __APPLE__
  const timespec times[] = {original.st_atimespec, original.st_mtimespec};
#else
  const timespec times[] = {original.st_atim, original.st_mtim};
#endif
  if (fchmod (output, original.st_mode & 0777) < 0
      || futimens (output, backup ? times : nullptr) < 0)
    return false;
  return true;
}
}
#endif
