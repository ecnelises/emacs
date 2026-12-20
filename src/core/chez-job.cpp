// SPDX-License-Identifier: GPL-3.0-or-later
// One foreground build per standalone editor. No callbacks into Chez.
#include <cerrno>
#include <csignal>
#include <fcntl.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
# include <crt_externs.h>
#endif

namespace {
struct Job {
  pid_t pid = -1;
  int output = -1;

  void close_output ()
  {
    if (output >= 0)
      close (output);
    output = -1;
  }

  void cancel ()
  {
    close_output ();
    if (pid > 0)
      {
        kill (-pid, SIGKILL);
        while (waitpid (pid, nullptr, 0) < 0 && errno == EINTR)
          {}
        pid = -1;
      }
  }

  ~Job () { cancel (); }
} job;
}

extern "C" int
cf_job_start (const char *dir, const char *command)
{
  if (job.pid > 0)
    return 0;
  int fds[2];
  if (pipe (fds) < 0)
    return 0;
  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attrs;
  bool init = posix_spawn_file_actions_init (&actions) == 0;
  bool attr = posix_spawnattr_init (&attrs) == 0;
  // The directory and user command are distinct arguments, even when the
  // project path contains shell metacharacters. Never change the editor cwd.
  const char *args[] = {"sh", "-c", "unset CDPATH; cd \"$1\" && exec /bin/sh -c \"$2\"",
                        "chez-editor", dir, command, nullptr};
#ifdef __APPLE__
  char **env = *_NSGetEnviron ();
  constexpr short flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT;
#else
  char **env = environ;
  constexpr short flags = POSIX_SPAWN_SETPGROUP;
#endif
  pid_t pid;
  bool ok = init && attr && fds[0] > STDERR_FILENO
    && fcntl (fds[0], F_SETFL, O_NONBLOCK) == 0
    && posix_spawnattr_setflags (&attrs, flags) == 0
    && posix_spawnattr_setpgroup (&attrs, 0) == 0
    && posix_spawn_file_actions_addopen (&actions, 0, "/dev/null", O_RDONLY, 0) == 0
    && posix_spawn_file_actions_adddup2 (&actions, fds[1], 1) == 0
    && posix_spawn_file_actions_adddup2 (&actions, fds[1], 2) == 0
    && posix_spawn_file_actions_addclose (&actions, fds[0]) == 0
    && posix_spawn_file_actions_addclose (&actions, fds[1]) == 0
    && posix_spawn (&pid, "/bin/sh", &actions, &attrs,
                    const_cast<char **> (args), env) == 0;
  if (init)
    posix_spawn_file_actions_destroy (&actions);
  if (attr)
    posix_spawnattr_destroy (&attrs);
  close (fds[1]);
  if (!ok)
    {
      close (fds[0]);
      return 0;
    }
  job.output = fds[0];
  job.pid = pid;
  return 1;
}

// Positive = bytes, zero = pending, negative = -(exit status + 1).
extern "C" int
cf_job_poll (unsigned char *bytes, int capacity)
{
  if (job.pid <= 0)
    return -256;
  if (job.output >= 0)
    {
      ssize_t n = read (job.output, bytes, capacity);
      if (n > 0)
        return n;
      if (n < 0 && (errno == EAGAIN || errno == EINTR))
        return 0;
      if (n < 0)
        {
          job.cancel ();
          return -256;
        }
      job.close_output ();
    }
  int status;
  pid_t result = waitpid (job.pid, &status, WNOHANG);
  if (!result || (result < 0 && errno == EINTR))
    return 0;
  job.pid = -1;
  if (result < 0)
    return -256;
  return -1 - (WIFEXITED (status) ? WEXITSTATUS (status) : 128 + WTERMSIG (status));
}

extern "C" void
cf_job_cancel ()
{
  job.cancel ();
}
