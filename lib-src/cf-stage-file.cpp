// SPDX-License-Identifier: GPL-3.0-or-later
// Stage the snapshot and optional backup beside their destinations.
// Only the editor can publish either file.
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
seal (int output, const struct stat &original, bool backup)
{
  if (fsync (output) < 0)
    return write_error;
  struct stat result;
  if (fstat (output, &result) < 0 || result.st_uid != original.st_uid
      || result.st_gid != original.st_gid || result.st_mode != original.st_mode
      || result.st_nlink != 1 || (backup && result.st_size != original.st_size))
    return metadata_error;
  char header[EMACS_FILE_VERSION_SIZE];
  int len = emacs_file_version (header, &result);
  return len && send_all (STDOUT_FILENO, header, len) ? ok : write_error;
}

Status
stage (int source, int output, const struct stat &original, bool backup)
{
  // Bound the backup by the size at open even if a writer appends.
  char data[65536];
  off_t offset = 0;
  while (!backup || offset < original.st_size)
    {
      off_t remaining = original.st_size - offset;
      ssize_t n = backup
        ? pread (source, data, remaining < 65536 ? remaining : 65536, offset)
        : read (STDIN_FILENO, data, sizeof data);
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0 || !send_all (output, data, n))
        return write_error;
      if (!n)
        {
          if (backup)
            return unsafe_file;
          break;
        }
      if (backup)
        offset += n;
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
#ifdef __APPLE__
  const timespec times[] = {original.st_atimespec, original.st_mtimespec};
#else
  const timespec times[] = {original.st_atim, original.st_mtim};
#endif
  if (fchmod (output, original.st_mode & 0777) < 0
      || futimens (output, backup ? times : nullptr) < 0)
    return metadata_error;
  return seal (output, original, backup);
}

Status
stage_in (int source, const struct stat &original, const char *path, bool backup)
{
  struct stat directory;
  int dir = open (path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
  if (dir < 0 || fstat (dir, &directory) < 0 || directory.st_uid != geteuid ()
      || (directory.st_mode & 0777) != 0700
      || (!backup && directory.st_dev != original.st_dev))
    return create_error;
  bool cloned = false;
#ifdef __APPLE__
  // Clone from the already checked descriptor.  Filesystems without
  // copy-on-write and backups on another volume use the bounded copy.
  if (backup && directory.st_dev == original.st_dev)
    cloned = fclonefileat (source, dir, "data", CLONE_ACL) == 0;
#endif
  int output = openat (dir, "data", O_WRONLY | O_NOFOLLOW | O_NONBLOCK
                       | (cloned ? 0 : O_CREAT | O_EXCL), 0600);
  close (dir);
  if (output < 0)
    return create_error;
  Status result = cloned ? seal (output, original, true)
                         : stage (source, output, original, backup);
  return close (output) < 0 && result == ok ? write_error : result;
}
}

int
main (int argc, char **argv)
{
  if ((argc != 4 && argc != 5) || argv[1][0] != '/' || argv[2][0] != '/'
      || (argc == 5 && argv[4][0] != '/'))
    return usage;
  int source = open (argv[1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY);
  struct stat original;
  char version[EMACS_FILE_VERSION_SIZE];
  if (source < 0 || fstat (source, &original) < 0 || !S_ISREG (original.st_mode)
      || original.st_nlink != 1 || original.st_uid != geteuid ()
      || (original.st_mode & 07000) || !(original.st_mode & S_IWUSR)
      || !emacs_file_version (version, &original) || std::strcmp (version, argv[3]))
    return unsafe_file;
  Status result = stage_in (source, original, argv[2], false);
  if (result != ok || argc == 4)
    return result;
  result = stage_in (source, original, argv[4], true);
  struct stat current;
  if (fstat (source, &current) < 0 || !emacs_file_version (version, &current)
      || std::strcmp (version, argv[3]))
    return unsafe_file;
  return result;
}
