// SPDX-License-Identifier: GPL-3.0-or-later
// Drive the standalone helper through pipes without requiring an editor.
#include "blake3.h"
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <string>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __linux__
# include <sys/xattr.h>
#endif

namespace {
using std::string;
#define CHECK(expr) do { if (!(expr)) { \
  std::fprintf (stderr, "remote-live:%d: %s failed (errno %d)\n", __LINE__, #expr, errno); \
  std::exit (1); } } while (false)

string
digest (const string &text)
{
  char hash[65];
  emacs_blake3_hex (reinterpret_cast<const unsigned char *> (text.data ()),
                    text.size (), hash);
  return hash;
}

void
send_bytes (int fd, const string &data)
{
  for (size_t i = 0; i < data.size (); )
    {
      ssize_t n = write (fd, data.data () + i, data.size () - i);
      CHECK (n > 0);
      i += n;
    }
}

void
expect_bytes (int fd, const string &expected)
{
  string got (expected.size (), 0);
  for (size_t i = 0; i < got.size (); )
    {
      ssize_t n = read (fd, got.data () + i, got.size () - i);
      CHECK (n > 0);
      i += n;
    }
  CHECK (got == expected);
}

struct Session
{
  pid_t pid;
  int input[2], output[2];

  Session (const char *helper, const string &path)
  {
    CHECK (pipe (input) == 0 && pipe (output) == 0);
    pid = fork ();
    CHECK (pid >= 0);
    if (!pid)
      {
        if (dup2 (input[0], STDIN_FILENO) < 0 || dup2 (output[1], STDOUT_FILENO) < 0)
          _exit (126);
        for (int fd : {input[0], input[1], output[0], output[1]})
          close (fd);
        execl (helper, helper, "--edit", static_cast<char *> (nullptr));
        _exit (127);
      }
    close (input[0]);
    close (output[1]);
    send ("ER2 " + std::to_string (path.size ()) + "\n" + path + "P 1\n");
    expect ("CAPS 2 batch find reverse delta shift save\nER1 1 65540 32768 32768\n" + string (32768, 'b'));
  }

  void send (const string &frame) { send_bytes (input[1], frame); }
  void expect (const string &reply) { expect_bytes (output[0], reply); }

  void finish (int code)
  {
    // Leave stdin open. The helper must exit on its own, including
    // when a file change interrupts a partial request.
    int status;
    CHECK (waitpid (pid, &status, 0) == pid);
    CHECK (WIFEXITED (status) && WEXITSTATUS (status) == code);
    char c;
    CHECK (read (output[0], &c, 1) == 0);
    close (input[1]);
    close (output[0]);
  }
};

void
write_file (const string &path, const string &text)
{
  int fd = open (path.c_str (), O_WRONLY | O_CREAT | O_TRUNC, 0600);
  CHECK (fd >= 0);
  send_bytes (fd, text);
  CHECK (fchmod (fd, 0640) == 0 && close (fd) == 0);
}

void
check_file (const string &path, const string &text)
{
  int fd = open (path.c_str (), O_RDONLY);
  struct stat st;
  CHECK (fd >= 0 && fstat (fd, &st) == 0);
  CHECK ((st.st_mode & 07777) == 0640 && st.st_size == static_cast<off_t> (text.size ()));
  expect_bytes (fd, text);
  CHECK (close (fd) == 0);
}
}

int
main (int argc, char **argv)
{
  CHECK (argc == 2);
  alarm (25);
  const char *tmp = std::getenv ("TMPDIR");
  string dir = string (tmp && *tmp == '/' ? tmp : "/tmp") + "/remote-live-XXXXXX";
  CHECK (mkdtemp (dir.data ()));
  string path = dir + "/file 中\n";
  string prefix (32768, 'a'), page (32768, 'b'), suffix ("\0end", 4);
  string original = prefix + page + suffix;
  string edited = "😀" + string (32766, 'b') + "中";
  string body = "0 1 4\n😀32767 32768 3\n中";
  write_file (path, original);
  for (bool locked : {true, false})
    {
      Session session (argv[1], path);
      session.send ("C " + digest (page) + " 1\n");
      session.expect ("SAME 1 65540 32768 32768\n");
      session.send ("E " + digest (page) + " 2 B 2 " + std::to_string (body.size ()) + "\n" + body);
      session.expect ("EDIT 3 " + digest (edited) + "\n");
      check_file (path, original);
      int fd = open (path.c_str (), O_RDONLY);
      CHECK (fd >= 0);
      if (locked)
        CHECK (flock (fd, LOCK_EX | LOCK_NB) == 0);
      session.send ("S " + digest (edited) + " 3\n");
      if (!locked)
        session.expect ("SAVED 3 " + digest (edited) + "\n");
      session.finish (locked ? 4 : 0);
      CHECK (close (fd) == 0);
      check_file (path, locked ? original : prefix + edited + suffix);
    }
  std::puts ("Conditional read, batch, lock conflict and range save passed");
#ifdef __linux__
  write_file (path, original);
  if (setxattr (path.c_str (), "user.emacs-test", "tag", 3, 0) == 0)
    {
      Session session (argv[1], path);
      session.send ("E " + digest (page) + " 1 0 32768 0\n");
      session.expect ("EDIT 2 " + digest ("") + "\n");
      session.send ("S " + digest ("") + " 2\n");
      session.finish (11);
      check_file (path, original);
      char value[3];
      CHECK (getxattr (path.c_str (), "user.emacs-test", value, 3) == 3);
      CHECK (string (value, 3) == "tag");
      std::puts ("Refused destructive metadata loss");
    }
  else
    {
      CHECK (errno == ENOTSUP || errno == EPERM);
      std::puts ("No writable user xattrs on test filesystem");
    }
#endif
  for (int i = 0; i < 3; ++i)
    {
      write_file (path, original);
      Session session (argv[1], path);
      if (i)
        session.send ("E " + digest (page) + " 1 0 1 4\nxy");
      auto start = std::chrono::steady_clock::now ();
      if (!i)
        write_file (path, "external");
      else if (i == 1)
        {
          write_file (dir + "/other", "external");
          CHECK (rename ((dir + "/other").c_str (), path.c_str ()) == 0);
        }
      else
        CHECK (unlink (path.c_str ()) == 0);
      session.finish (4);
      auto ms = std::chrono::duration_cast<std::chrono::milliseconds>
        (std::chrono::steady_clock::now () - start);
      std::printf ("Invalidation %d took %lld ms\n", i, (long long) ms.count ());
    }
  CHECK (rmdir (dir.c_str ()) == 0);
}
