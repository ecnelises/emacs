// SPDX-License-Identifier: GPL-3.0-or-later
// Independent output streams for a build and short Git queries.
#include <cerrno>
#include <csignal>
#include <cstring>
#include <vector>
#include <sys/socket.h>
#include <fcntl.h>
#include <map>
#include <string>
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
} git;
std::map<std::string, Job, std::less<>> builds;

// A GUI process need not inherit all three standard descriptors. Keep
// both pipe ends clear of the numbers replaced by the spawn actions.
bool
above_stdio (int (&pair)[2])
{
  for (int &fd : pair)
    if (fd <= STDERR_FILENO)
      {
        int next = fcntl (fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
        if (next < 0)
          return false;
        close (fd);
        fd = next;
      }
  return true;
}

int
launch (Job &job, const char *program, const char *const *args, bool merge_errors,
        int input = -1, const char *directory = nullptr)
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
#ifdef __APPLE__
  char **env = *_NSGetEnviron ();
  constexpr short flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT;
#else
  char **env = environ;
  constexpr short flags = POSIX_SPAWN_SETPGROUP;
#endif
  pid_t pid;
  bool ok = init && attr && above_stdio (fds)
    && fcntl (fds[0], F_SETFL, O_NONBLOCK) == 0
    && fcntl (fds[0], F_SETFD, FD_CLOEXEC) == 0
#if defined __APPLE__ && __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ >= 260000
    && (!directory || !posix_spawn_file_actions_addchdir (&actions, directory))
#elif defined __APPLE__ || (defined __GLIBC__ && defined _GNU_SOURCE)
    && (!directory || !posix_spawn_file_actions_addchdir_np (&actions, directory))
#endif
    && posix_spawnattr_setflags (&attrs, flags) == 0
    && posix_spawnattr_setpgroup (&attrs, 0) == 0
    && (input >= 0 ? posix_spawn_file_actions_adddup2 (&actions, input, 0)
                   : posix_spawn_file_actions_addopen (&actions, 0, "/dev/null", O_RDONLY, 0)) == 0
    && posix_spawn_file_actions_adddup2 (&actions, fds[1], 1) == 0
    && (merge_errors ? posix_spawn_file_actions_adddup2 (&actions, fds[1], 2)
                     : posix_spawn_file_actions_addopen (&actions, 2, "/dev/null", O_WRONLY, 0)) == 0
    && posix_spawn_file_actions_addclose (&actions, fds[0]) == 0
    && posix_spawn_file_actions_addclose (&actions, fds[1]) == 0
    && posix_spawnp (&pid, program, &actions, &attrs, const_cast<char **> (args), env) == 0;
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
int
read_output (Job &job, unsigned char *bytes, int capacity)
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
}

extern "C" int
cf_job_start (const char *dir, const char *command) noexcept
try
{
  const char *args[] = {"sh", "-c", "unset CDPATH; cd \"$1\" && exec /bin/sh -c \"$2\"",
                        "chez-editor", dir, command, nullptr};
  return launch (builds[dir], "/bin/sh", args, true);
}
catch (...) { return 0; }

extern "C" int
cf_job_poll (const char *dir, unsigned char *bytes, int n)
{
  auto it = builds.find (dir);
  if (it == builds.end ())
    return -256;
  int result = read_output (it->second, bytes, n);
  if (result < 0)
    builds.erase (it);
  return result;
}

extern "C" void
cf_job_cancel (const char *dir)
{
  if (auto it = builds.find (dir); it != builds.end ())
    builds.erase (it);
}

// Channel 0 is reserved for synchronous tools, 1..8 for resident language
// servers, 9..29 for async tasks, 30 for remote jobs, 31 for remote files
// and 32 for the interactive debug adapter.
namespace {
constexpr unsigned tool_count = 33;
struct Tool : Job {
  int input = -1;
  void finish_input ()
  {
    if (input >= 0) close (input);
    input = -1;
  }
  ~Tool () { finish_input (); }
} tools[tool_count];
}

extern "C" void
cf_tool_close (unsigned channel)
{
  if (channel < tool_count)
    {
      tools[channel].finish_input ();
      tools[channel].cancel ();
    }
}

extern "C" int
cf_tool_start (unsigned channel, const char *dir, const char *args, size_t n) noexcept
try
  {
    if (channel >= tool_count || !n || args[n - 1] || !args[0]) return 0;
    std::vector<const char *> argv;
    for (size_t i = 0; i < n; i += std::strlen (args + i) + 1)
      argv.push_back (args + i);
    argv.push_back (nullptr);
    cf_tool_close (channel);
    Tool &tool = tools[channel];
    int fd[2];
    if (socketpair (AF_UNIX, SOCK_STREAM, 0, fd)) return 0;
#ifdef SO_NOSIGPIPE
    int enabled = 1;
    setsockopt (fd[0], SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof enabled);
#endif
    bool ok = above_stdio (fd) && !fcntl (fd[0], F_SETFD, FD_CLOEXEC)
      && !fcntl (fd[1], F_SETFD, FD_CLOEXEC)
      && !fcntl (fd[0], F_SETFL, O_NONBLOCK)
      && launch (tool, argv.front (), argv.data (), false, fd[1], dir);
    close (fd[1]);
    if (!ok)
      {
        close (fd[0]);
        return 0;
      }
    tool.input = fd[0];
    return 1;
  }
catch (...) { return 0; }

extern "C" int
cf_tool_send (unsigned channel, const char *bytes, size_t offset, size_t n)
{
  if (channel >= tool_count || tools[channel].input < 0) return -1;
  if (!n)
    {
      tools[channel].finish_input ();
      return 0;
    }
#ifdef MSG_NOSIGNAL
  constexpr int flags = MSG_NOSIGNAL;
#else
  constexpr int flags = 0;
#endif
  auto count = send (tools[channel].input, bytes + offset, n, flags);
  if (count < 0 && (errno == EAGAIN || errno == EINTR)) return 0;
  return count;
}

extern "C" int
cf_tool_read (unsigned channel, unsigned char *bytes, int n)
{
  return channel < tool_count ? read_output (tools[channel], bytes, n) : -256;
}

// Fixed read-only operations. Keep project paths out of the shell, use
// literal pathspecs and keep diagnostics out of the NUL-delimited stream.
extern "C" int
cf_git_start (const char *program, const char *dir, int mode, const char *file)
{
  const char *args[24] = {program, "--no-pager", "--no-optional-locks",
                          "--literal-pathspecs", "-C", dir, "-c", "core.fsmonitor=false",
                          "--git-dir=.git", "--work-tree=."};
  auto append = args;
  while (*append)
    ++append;
  if (mode == 3)
    {
      *append++ = "ls-files";
      *append++ = "--cached";
      *append++ = "--others";
      *append++ = "--exclude-standard";
      *append++ = "-z";
      *append = nullptr;
      return launch (git, program, args, false);
    }
  if (mode == 0)
    {
      *append++ = "status";
      *append++ = "--porcelain=v1";
      *append++ = "-z";
      *append++ = "--branch";
      *append++ = "--untracked-files=all";
    }
  else if (mode == 1 || mode == 2)
    {
      *append++ = "diff";
      if (mode == 2)
        *append++ = "--cached";
      *append++ = "--no-ext-diff";
      *append++ = "--no-textconv";
      *append++ = "--no-color";
      *append++ = "--no-renames";
    }
  else
    return 0;
  *append++ = "--ignore-submodules=all";
  *append++ = "--";
  if (mode)
    *append++ = file;
  *append = nullptr;
  return launch (git, program, args, false);
}

extern "C" int cf_git_poll (unsigned char *bytes, int n) { return read_output (git, bytes, n); }
extern "C" void cf_git_cancel () { git.cancel (); }
