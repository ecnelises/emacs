// SPDX-License-Identifier: GPL-3.0-or-later
// POSIX services for the independent Scheme editor.
#include "blake3.h"
#include <sys/file.h>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <poll.h>
#include <string>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>
#ifdef __APPLE__
# include <copyfile.h>
# include <sys/random.h>
#elif defined __linux__
# include <sys/xattr.h>
#endif

namespace {
termios saved;
bool active, detached;
bool mouse;

bool
send_all (int fd, const char *p, size_t n)
{
  while (n)
    {
      ssize_t written = write (fd, p, n);
      if (written < 0 && errno == EINTR)
        continue;
      if (written <= 0)
        return false;
      p += written;
      n -= written;
    }
  return true;
}

struct File
{
  int fd;
  ~File () { if (fd >= 0) close (fd); }
};

bool
matches (int fd, const char *expected, size_t n)
{
  char buf[8192];
  for (;;)
    {
      ssize_t got = read (fd, buf, sizeof buf);
      if (got < 0 && errno == EINTR)
        continue;
      if (got <= 0)
        return got == 0 && !n;
      if (size_t (got) > n || std::memcmp (buf, expected, got))
        return false;
      n -= got;
      expected += got;
    }
}
}

extern "C" {
int
cf_uuid_bytes (unsigned char *out) noexcept
{
  return getentropy (out, 16) == 0;
}

// Resolve directory aliases, retaining the final component because
// guarded saves deliberately refuse to replace a symbolic link.
int
cf_file_key (const char *path, char *key) noexcept
try
  {
    std::string name (path);
    auto slash = name.rfind ('/');
    auto dir = slash == std::string::npos ? "." : name.substr (0, slash + 1);
    char *resolved = realpath (dir.c_str (), nullptr);
    if (!resolved)
      return -1;
    std::string canonical (resolved);
    free (resolved);
    canonical += "/" + name.substr (slash + 1);
    emacs_blake3_hex (reinterpret_cast<const unsigned char *> (canonical.data ()),
                      canonical.size (), key);
    return 1;
  }
catch (...) { return -1; }

// Never follow a link at either private directory. A positive handle
// holds the directory lock across file renames.
int
cf_draft_lock (const char *root, const char *key) noexcept
{
  auto private_dir = [] (int parent, const char *name) {
    if (mkdirat (parent, name, 0700) && errno != EEXIST)
      return -1;
    int fd = openat (parent, name, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
    struct stat st {};
    if (fd >= 0 && (fstat (fd, &st) || st.st_uid != geteuid () || (st.st_mode & 077)))
      {
        close (fd);
        return -1;
      }
    return fd;
  };
  File parent {private_dir (AT_FDCWD, root)};
  if (parent.fd < 0)
    return -1;
  File lock {private_dir (parent.fd, key)};
  if (lock.fd < 0)
    return -1;
  if (flock (lock.fd, LOCK_EX | LOCK_NB))
    return 0;
  int handle = lock.fd + 1;
  lock.fd = -1;
  return handle;
}

void
cf_draft_unlock (int handle)
{
  if (handle > 0)
    close (handle - 1);
}

int
cf_tty_mouse (int enable)
{
  if (!active) return 0;
  if (mouse == bool (enable)) return 1;
  constexpr char start[] = "\033[?1006h\033[?1002h";
  constexpr char stop[] = "\033[?1002l\033[?1006l";
  if (enable) mouse = true; // End must also reset a partially written sequence.
  if (!send_all (1, enable ? start : stop, sizeof start - 1)) return 0;
  mouse = enable;
  return 1;
}

void
cf_tty_end ()
{
  if (active)
    {
      cf_tty_mouse (0);
      active = false;
      tcsetattr (0, TCSANOW, &saved);
      constexpr char reset[] = "\033[0m\033[?25h\033[?2004l\033[?1049l";
      send_all (1, reset, sizeof reset - 1);
    }
}

void cf_tty_detached (int enabled) { detached = enabled; }

int
cf_tty_begin ()
{
  if (detached) return 1;
  if (active || !isatty (1) || tcgetattr (0, &saved))
    return 0;
  static const int registered = std::atexit (cf_tty_end);
  termios raw = saved;
  cfmakeraw (&raw);
  if (registered || tcsetattr (0, TCSANOW, &raw))
    return 0;
  active = true;
  constexpr char setup[] = "\033[?1049h\033[?2004h";
  if (!send_all (1, setup, sizeof setup - 1))
    cf_tty_end ();
  return active;
}

int
cf_tty_erase ()
{
  return saved.c_cc[VERASE];
}

unsigned
cf_tty_size ()
{
  winsize w {};
  if (ioctl (1, TIOCGWINSZ, &w) || !w.ws_row || !w.ws_col)
    return (24u << 16) | 80;
  return (unsigned (w.ws_row) << 16) | w.ws_col;
}

int cf_server_wait (int, int);

// Zero means idle. A hangup must terminate the input loop.
static int
read_input (unsigned char *buf, int capacity)
{
  ssize_t n = read (0, buf, capacity);
  return n < 0 && errno == EINTR ? 0 : n > 0 ? n : -1;
}

int
cf_tty_read_event (unsigned char *buf, int capacity, int timeout)
{
  if (detached && (timeout < 0 || timeout > 50)) timeout = 50;
  int ready = cf_server_wait (detached ? -1 : 0, timeout);
  return ready > 0 ? read_input (buf, capacity) : ready;
}

int
cf_tty_read (unsigned char *buf, int capacity, int timeout)
{
  if (detached)
    {
      poll (nullptr, 0, timeout < 0 || timeout > 50 ? 50 : timeout);
      return 0;
    }
  pollfd p {0, POLLIN, 0};
  int ready = poll (&p, 1, timeout);
  if (!ready || (ready < 0 && errno == EINTR))
    return 0;
  if (ready < 0)
    return -1;
  return read_input (buf, capacity);
}

// One metadata lookup per entry. Directory listings never open the file,
// follow a link, or read from a FIFO to determine its size.
int
cf_path_info (const char *path, unsigned char *out)
{
  struct stat st;
  if (lstat (path, &st) < 0)
    return -1;
  if (!S_ISREG (st.st_mode) && !S_ISDIR (st.st_mode))
    return 0;
#ifdef __APPLE__
  const timespec mtime = st.st_mtimespec;
#else
  const timespec mtime = st.st_mtim;
#endif
  int64_t info[] = {st.st_size, mtime.tv_sec, mtime.tv_nsec};
  memcpy (out, info, sizeof info);
  return S_ISDIR (st.st_mode) ? 2 : 1;
}

// Read one small preference without following a link or waiting on a
// special file. Distinguish a missing file from an unsafe destination.
int
cf_theme_read (const char *path, unsigned char *bytes, size_t capacity)
{
  File file {open (path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)};
  if (file.fd < 0)
    return errno == ENOENT ? -1 : -2;
  struct stat st {};
  if (fstat (file.fd, &st) || !S_ISREG (st.st_mode)
      || st.st_nlink != 1 || st.st_uid != geteuid ()
      || st.st_size <= 0 || size_t (st.st_size) >= capacity)
    return -2;
  ssize_t n;
  do
    n = read (file.fd, bytes, capacity);
  while (n < 0 && errno == EINTR);
  return n == st.st_size ? int (n) : -2;
}

}

namespace {
bool
same_file (const struct stat &a, const struct stat &b)
{
  return a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

bool
unchanged (const char *path, const struct stat &before)
{
  struct stat now {};
  if (lstat (path, &now) || !same_file (before, now)
      || now.st_nlink != 1 || now.st_size != before.st_size)
    return false;
#ifdef __APPLE__
  auto a = before.st_ctimespec, b = now.st_ctimespec;
#else
  auto a = before.st_ctim, b = now.st_ctim;
#endif
  return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec;
}

// Validate the input and flush the full replacement before publishing
// any member of a batch. Keep neither a descriptor nor a Scheme bytevector
// per buffer while waiting for the other files.
struct PreparedSave
{
  std::string path, name;
  struct stat before {}, staged {};
  bool created = false, replace = false;

  explicit PreparedSave (const char *destination) : path (destination), name (path + ".chez-XXXXXX") {}
  static int write_error ()
  {
    if (errno == ENOSPC || errno == EDQUOT) return -3;
    return errno == EFBIG ? -4 : -1;
  }

  ~PreparedSave ()
  {
    struct stat now {};
    if (created && !lstat (name.c_str (), &now) && same_file (staged, now))
      unlink (name.c_str ());
  }

  int prepare (int operation, const char *text, size_t len)
  {
    File tmp {mkstemp (name.data ())};
    if (tmp.fd < 0) return write_error ();
    if (fstat (tmp.fd, &staged))
      {
        unlink (name.c_str ());
        return -1;
      }
    created = true;
    if (!send_all (tmp.fd, text, len)) return write_error ();
    // 0 creates a private file, 1 replaces a regular file, 2 creates
    // an owner-executable script. Never chmod a live path.
    if (operation == 0 || operation == 2)
      {
        struct stat now {};
        if (!lstat (path.c_str (), &now)) return 0;
        if (errno != ENOENT || (operation == 2 && fchmod (tmp.fd, 0700))) return write_error ();
      }
    else if (operation == 1)
      {
        replace = true;
        File src {open (path.c_str (), O_RDWR | O_NOFOLLOW | O_NONBLOCK)};
        if (src.fd < 0 || fstat (src.fd, &before) || !S_ISREG (before.st_mode)
            || before.st_nlink != 1 || before.st_uid != geteuid ()
            || !(before.st_mode & S_IWUSR) || (before.st_mode & (S_ISUID | S_ISGID)))
          return -2;
        if (fchown (tmp.fd, before.st_uid, before.st_gid)
            || fchmod (tmp.fd, before.st_mode & 0777))
          return write_error ();
#ifdef __APPLE__
        if (fcopyfile (src.fd, tmp.fd, nullptr, COPYFILE_XATTR | COPYFILE_ACL)) return write_error ();
#elif defined __linux__
        // Never silently drop extended attributes, including POSIX ACLs.
        if (flistxattr (src.fd, nullptr, 0) != 0) return -2;
#endif
      }
    else return -1;
    if (fsync (tmp.fd) || fstat (tmp.fd, &staged)) return write_error ();
    return 1;
  }

  bool current (const char *old, size_t old_len) const
  {
    if (!replace) return true;
    File src {open (path.c_str (), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)};
    struct stat now {};
    return src.fd >= 0 && !fstat (src.fd, &now) && same_file (before, now)
      && matches (src.fd, old, old_len) && unchanged (path.c_str (), before);
  }

  int publish (const char *old, size_t old_len)
  {
    if (!unchanged (name.c_str (), staged)) return 0;
    if (!replace)
      {
        if (!link (name.c_str (), path.c_str ())) return 1;
        return errno == EEXIST ? 0 : write_error ();
      }
    if (!current (old, old_len)) return 0;
    if (rename (name.c_str (), path.c_str ())) return write_error ();
    created = false;
    return 1;
  }
};
}

#include "chez-save.h"
