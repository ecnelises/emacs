// SPDX-License-Identifier: GPL-3.0-or-later
// Stage the snapshot and optional backup beside their destinations.
// Only the editor can publish either file.
#include "file-stage.h"
#include "unicode-stream.hpp"
#include <charconv>
#ifdef __linux__
# include <sys/inotify.h>
# include <time.h>
#endif

namespace {
enum Status { ok, usage, unsafe_file, create_error, write_error, metadata_error,
              incomplete_input };

using emacs_stage::send_all;

#ifdef __linux__
// Do not hand a same-tick timestamp to the editor as a stable seal.
// Wait in the worker only.  The private staging directory must remain
// unchanged until a subsequent write would advance the file's ctime.
bool
stable_tick (const char *directory, const timespec &stamp)
{
  timespec now;
  auto elapsed = [&] {
    return clock_gettime (CLOCK_REALTIME_COARSE, &now) == 0
      && (stamp.tv_sec < now.tv_sec
          || (stamp.tv_sec == now.tv_sec && stamp.tv_nsec < now.tv_nsec));
  };
  if (elapsed ())
    return true;
  int fd = inotify_init1 (IN_NONBLOCK | IN_CLOEXEC);
  if (fd < 0)
    return false;
  bool stable = false;
  if (inotify_add_watch (fd, directory, IN_MODIFY | IN_ATTRIB | IN_DELETE
                         | IN_MOVE | IN_MOVE_SELF | IN_DELETE_SELF) >= 0)
    {
      constexpr timespec pause {0, 500000};
      for (int i = 0; i < 200 && !elapsed (); ++i)
        nanosleep (&pause, nullptr);
      char events[4096];
      stable = elapsed () && read (fd, events, sizeof events) < 0 && errno == EAGAIN;
    }
  close (fd);
  return stable;
}
#endif

Status
seal (int output, const struct stat &original, bool backup, const char *directory)
{
  if (fsync (output) < 0)
    return write_error;
  struct stat result;
  if (fstat (output, &result) < 0 || result.st_uid != original.st_uid
      || result.st_gid != original.st_gid || result.st_mode != original.st_mode
      || result.st_nlink != 1 || (backup && result.st_size != original.st_size))
    return metadata_error;
#ifdef __linux__
  if (!stable_tick (directory, result.st_ctim))
    return unsafe_file;
#endif
  char header[EMACS_FILE_VERSION_SIZE];
  int len = emacs_file_version (header, &result);
  return len && send_all (STDOUT_FILENO, header, len) ? ok : write_error;
}

// A pipe may split a scalar anywhere.  Only pass validated spans to
// the same encoder used for pinned Rope leaves by synchronous saves.
Status
write_utf16 (int output, int coding, size_t expected)
{
  using emacs_unicode::encode_utf16_run;
  bool little = coding & EMACS_FILE_UTF16LE;
  if ((coding & EMACS_FILE_BOM)
      && !send_all (output, little ? "\xff\xfe" : "\xfe\xff", 2))
    return write_error;
  int ending = coding & EMACS_FILE_EOL_MASK;
  auto eol = ending == EMACS_FILE_CRLF ? EMACS_UTF8_CRLF
    : ending == EMACS_FILE_CR ? EMACS_UTF8_CR : EMACS_UTF8_LF;
  auto encode = little ? encode_utf16_run<true> : encode_utf16_run<false>;
  unsigned char input[65536], bytes[65536];
  size_t held = 0;
  for (;;)
    {
      ssize_t n = read (STDIN_FILENO, input + held, sizeof input - held);
      if (n < 0 && errno == EINTR)
        continue;
      if (n < 0)
        return write_error;
      if (!n)
        return expected || held ? incomplete_input : ok;
      if (size_t (n) > expected)
        return incomplete_input;
      expected -= n;
      size_t end = held + n;
      size_t complete = emacs_unicode::validated_prefix (input, end, expected != 0);
      if (complete == SIZE_MAX)
        return incomplete_input;
      for (size_t pos = 0; pos < complete; )
        {
          size_t used;
          size_t count = encode ({input + pos, complete - pos}, bytes,
                                 sizeof bytes, eol, used);
          if (!count || !send_all (output, reinterpret_cast<char *> (bytes), count))
            return write_error;
          pos += used;
        }
      held = end - complete;
      std::memmove (input, input + complete, held);
    }
}

Status
write_bytes (int source, int output, const struct stat &original, bool backup,
             int coding, size_t expected)
{
  if (!backup && (coding & EMACS_FILE_BOM)
      && !send_all (output, "\xef\xbb\xbf", 3))
    return write_error;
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
      if (n < 0)
        return write_error;
      if (!n)
        {
          if (backup)
            return unsafe_file;
          if (expected)
            return incomplete_input;
          break;
        }
      if (backup)
        offset += n;
      else
        {
          // Count input bytes before BOM and line-ending conversion.
          if (static_cast<size_t> (n) > expected)
            return incomplete_input;
          expected -= n;
        }
      int eol = coding & EMACS_FILE_EOL_MASK;
      if (!backup && eol != EMACS_FILE_LF)
        {
          char encoded[2 * sizeof data];
          size_t count = 0;
          for (ssize_t i = 0; i < n; ++i)
            {
              if (data[i] == '\n')
                {
                  encoded[count++] = '\r';
                  if (eol == EMACS_FILE_CR)
                    continue;
                }
              encoded[count++] = data[i];
            }
          if (!send_all (output, encoded, count))
            return write_error;
        }
      else if (!send_all (output, data, n))
        return write_error;
    }
  return ok;
}

Status
stage (int source, int output, const struct stat &original, bool backup, int coding,
       const char *directory, size_t expected)
{
  Status status = !backup && (coding & EMACS_FILE_UTF16_MASK)
    ? write_utf16 (output, coding, expected)
    : write_bytes (source, output, original, backup, coding, expected);
  if (status != ok)
    return status;
  if (!emacs_stage::preserve_metadata (source, output, original, backup))
    return metadata_error;
  return seal (output, original, backup, directory);
}

Status
stage_in (int source, const struct stat &original, const char *path, bool backup,
          int coding, size_t expected)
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
  Status result = cloned ? seal (output, original, true, path)
                         : stage (source, output, original, backup, coding, path, expected);
  return close (output) < 0 && result == ok ? write_error : result;
}
}

int
main (int argc, char **argv)
{
  int coding = EMACS_FILE_LF;
  if (argc >= 5 && std::strncmp (argv[argc - 1], "--coding=", 9) == 0)
    {
      const char *value = argv[--argc] + 9;
      const char *end = value + std::strlen (value);
      auto parsed = std::from_chars (value, end, coding);
      if (parsed.ec != std::errc {} || parsed.ptr != end || value[0] == '-'
          || (value[0] == '0' && value[1]) || !emacs_file_coding_valid (coding))
        return usage;
    }
  if (argc < 5 || std::strncmp (argv[argc - 1], "--bytes=", 8))
    return usage;
  const char *value = argv[--argc] + 8;
  const char *end = value + std::strlen (value);
  size_t expected;
  auto parsed = std::from_chars (value, end, expected);
  if (parsed.ec != std::errc {} || parsed.ptr != end)
    return usage;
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
  Status result = stage_in (source, original, argv[2], false, coding, expected);
  if (result != ok || argc == 4)
    return result;
  result = stage_in (source, original, argv[4], true, EMACS_FILE_LF, 0);
  struct stat current;
  if (fstat (source, &current) < 0 || !emacs_file_version (version, &current)
      || std::strcmp (version, argv[3]))
    return unsafe_file;
  return result;
}
