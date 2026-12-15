// SPDX-License-Identifier: GPL-3.0-or-later
// Write a snapshot into a new private staging directory.  The editor
// alone decides whether the completed file can replace the original.
#include "file-version.h"

#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>
#ifdef __APPLE__
#include <copyfile.h>
#elif defined __linux__
#include <sys/xattr.h>
#endif

namespace {
enum Status { ok, usage, unsafe_file, create_error, write_error, metadata_error };

bool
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

Status
stage (int source, int output, const struct stat &original)
{
  char data[65536];
  for (;;)
    {
      ssize_t n = read (STDIN_FILENO, data, sizeof data);
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0 || !send_all (output, data, n))
        return write_error;
      if (!n)
        break;
    }
#ifdef __APPLE__
  if (fcopyfile (source, output, nullptr, COPYFILE_METADATA) < 0)
    return metadata_error;
#elif defined __linux__
  // Do not silently drop an ACL or inherit a new one on replacement.
  if (flistxattr (source, nullptr, 0) != 0 || flistxattr (output, nullptr, 0) != 0)
    return metadata_error;
#else
  return metadata_error;
#endif
  if (fchmod (output, original.st_mode & 0777) < 0 || futimens (output, nullptr) < 0)
    return metadata_error;
  if (fsync (output) < 0)
    return write_error;
  struct stat result;
  if (fstat (output, &result) < 0 || result.st_uid != original.st_uid
      || result.st_gid != original.st_gid || result.st_mode != original.st_mode
      || result.st_nlink != 1)
    return metadata_error;
  char header[EMACS_FILE_VERSION_SIZE];
  int len = emacs_file_version (header, &result);
  return len && send_all (STDOUT_FILENO, header, len) ? ok : write_error;
}
}

int
main (int argc, char **argv)
{
  if (argc != 4 || argv[1][0] != '/' || argv[2][0] != '/')
    return usage;
  int source = open (argv[1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY);
  struct stat original, directory;
  char version[EMACS_FILE_VERSION_SIZE];
  if (source < 0 || fstat (source, &original) < 0 || !S_ISREG (original.st_mode)
      || original.st_nlink != 1 || original.st_uid != geteuid ()
      || (original.st_mode & 07000) || !(original.st_mode & S_IWUSR)
      || !emacs_file_version (version, &original) || std::strcmp (version, argv[3]))
    return unsafe_file;
  int dir = open (argv[2], O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
  if (dir < 0 || fstat (dir, &directory) < 0 || directory.st_uid != geteuid ()
      || (directory.st_mode & 0777) != 0700 || directory.st_dev != original.st_dev)
    return create_error;
  int output = openat (dir, "data", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
  if (output < 0)
    return create_error;
  Status result = stage (source, output, original);
  return close (output) < 0 && result == ok ? write_error : result;
}
