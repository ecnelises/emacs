// SPDX-License-Identifier: GPL-3.0-or-later
// Independent output streams for a build and short Git queries.
#include <map>
#include <string>
#include <cstring>
#include <vector>
#ifdef _WIN32
# include "chez-win-process.h"
# include <filesystem>
#else
#include <cerrno>
#include <csignal>
#include <sys/socket.h>
#include <fcntl.h>
#include <poll.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
# include <crt_externs.h>
#endif
#endif

namespace {
#ifdef _WIN32
using namespace rev::win;
struct Job {
  Process child;
  Handle output;

  void cancel ()
  {
    output.reset ();
    child.stop ();
  }
} git;
std::map<std::string, Job, std::less<>> builds;

int
launch (Job &job, const std::wstring &program, std::wstring line, bool merge_errors,
        HANDLE input, const char *directory)
{
  if (job.child.process || !std::filesystem::path (program).is_absolute ()) return 0;
  SECURITY_ATTRIBUTES sa {sizeof sa, nullptr, TRUE};
  Handle null_file (CreateFileW (L"NUL", GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                 &sa, OPEN_EXISTING, 0, nullptr));
  Handle reader, writer;
  // Git can produce several MiB of paths in a burst. Let it fill two
  // reader chunks before blocking, without enlarging every job's pipe.
  if (!null_file || !output_pipe (reader, writer, &job == &git ? 65536 : 0)) return 0;
  HANDLE inherited[] = {writer.value, null_file.value, input};
  Attributes attributes;
  if (!attributes.set (PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherited, sizeof (HANDLE) * (input ? 3 : 2)))
    return 0;
  STARTUPINFOEXW startup {};
  startup.lpAttributeList = attributes.list;
  startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
  startup.StartupInfo.hStdInput = input ? input : null_file.value;
  startup.StartupInfo.hStdOutput = writer.value;
  startup.StartupInfo.hStdError = merge_errors ? writer.value : null_file.value;
  if (!job.child.start (program, std::move (line), directory, startup, true, CREATE_NO_WINDOW)) return 0;
  job.output = std::move (reader);
  return 1;
}

int
launch (Job &job, const char *program, const char *const *args, bool merge_errors,
        HANDLE input = nullptr, const char *directory = nullptr) noexcept
try
{
  return launch (job, wide (program), command_line (args), merge_errors, input, directory);
}
catch (...) { return 0; }

int
read_output (Job &job, unsigned char *bytes, int capacity)
{
  if (!job.child.process || capacity <= 0) return -256;
  // A short-lived child can write its final bytes between an empty
  // PeekNamedPipe and the exit check. Always drain after observing exit.
  bool exited = job.child.exited ();
  if (job.output)
    {
      int n = read_available (job.output.value, bytes, DWORD (capacity));
      if (n > 0) return n;
      if (n < 0) job.output.reset ();
    }
  if (!exited) return 0;
  DWORD status;
  if (!GetExitCodeProcess (job.child.process.value, &status)) status = 255;
  job.cancel ();
  return -1 - int (std::min (status, DWORD (255)));
}
#else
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
#endif

std::vector<const char *>
arguments (const char *args, size_t n)
{
  if (!n || !args || args[n - 1] || !args[0]) return {};
  std::vector<const char *> argv;
  for (size_t i = 0; i < n; i += std::strlen (args + i) + 1)
    argv.push_back (args + i);
  argv.push_back (nullptr);
  return argv;
}

// A working directory is shared by any number of independent jobs.
// Retain only live children. A failed launch must not reserve its key.
template<class Start>
int
start_build (const char *key, Start start) noexcept
try
{
  auto [it, fresh] = builds.try_emplace (key);
  if (!fresh) return 0;
  try
    {
      if (start (it->second)) return 1;
    }
  catch (...) {}
  builds.erase (it);
  return 0;
}
catch (...) { return 0; }
}

// Script names are literal arguments, even when they contain shell
// punctuation. Keep the usual build output, cancellation and directory.
extern "C" int
cf_job_start_program_named (const char *key, const char *dir, const char *args, size_t n) noexcept
{
  return start_build (key, [=] (Job &job) {
    auto argv = arguments (args, n);
    if (argv.empty ()) return 0;
#ifdef _WIN32
    return launch (job, argv.front (), argv.data (), true, nullptr, dir);
#else
    return launch (job, argv.front (), argv.data (), true, -1, dir);
#endif
  });
}

extern "C" int
cf_job_start_named (const char *key, const char *dir, const char *command) noexcept
{
  return start_build (key, [=] (Job &job) {
#ifdef _WIN32
    std::wstring system (MAX_PATH, L'\0');
    auto n = GetSystemDirectoryW (system.data (), UINT (system.size ()));
    if (!n || n >= system.size ()) return 0;
    system.resize (n);
    system += L"\\cmd.exe";
    return launch (job, system, quote_argument (system) + L" /d /s /c \"" + wide (command) + L"\"",
                   true, nullptr, dir);
#else
    const char *args[] = {"sh", "-c", "unset CDPATH; cd \"$1\" && exec /bin/sh -c \"$2\"",
                          "chez-editor", dir, command, nullptr};
    return launch (job, "/bin/sh", args, true);
#endif
  });
}

// Keep the original directory-keyed entry points for existing callers.
extern "C" int
cf_job_start_program (const char *dir, const char *args, size_t n) noexcept
{
  return cf_job_start_program_named (dir, dir, args, n);
}

extern "C" int
cf_job_start (const char *dir, const char *command) noexcept
{
  return cf_job_start_named (dir, dir, command);
}

extern "C" int
cf_job_poll (const char *key, unsigned char *bytes, int n)
{
  auto it = builds.find (key);
  if (it == builds.end ())
    return -256;
  int result = read_output (it->second, bytes, n);
  if (result < 0)
    builds.erase (it);
  return result;
}

extern "C" void
cf_job_cancel (const char *key)
{
  if (auto it = builds.find (key); it != builds.end ())
    builds.erase (it);
}

// Channel 0 is reserved for synchronous tools, 1..8 for resident language
// servers, 9..29 for async tasks, 30 for remote jobs, 31 for remote files
// 32 for the interactive debug adapter and 33..36 for Codex threads.
namespace {
constexpr unsigned tool_count = 37;
struct Tool : Job {
#ifdef _WIN32
  Handle input;
  void finish_input () { input.reset (); }
#else
  int input = -1;
  void finish_input ()
  {
    if (input >= 0) close (input);
    input = -1;
  }
  ~Tool () { finish_input (); }
#endif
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
    if (channel >= tool_count) return 0;
    auto argv = arguments (args, n);
    if (argv.empty ()) return 0;
    cf_tool_close (channel);
    Tool &tool = tools[channel];
#ifdef _WIN32
    Handle reader, writer;
    if (!input_pipe (reader, writer) || !launch (tool, argv.front (), argv.data (), false, reader.value, dir))
      return 0;
    tool.input = std::move (writer);
    return 1;
#else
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
#endif
  }
catch (...) { return 0; }

extern "C" int
cf_tool_send (unsigned channel, const char *bytes, size_t offset, size_t n)
{
#ifdef _WIN32
  if (channel >= tool_count || !tools[channel].input) return -1;
#else
  if (channel >= tool_count || tools[channel].input < 0) return -1;
#endif
  if (!n)
    {
      tools[channel].finish_input ();
      return 0;
    }
#ifdef _WIN32
  return write_available (tools[channel].input.value, bytes + offset, n);
#else
#ifdef MSG_NOSIGNAL
  constexpr int flags = MSG_NOSIGNAL;
#else
  constexpr int flags = 0;
#endif
  auto count = send (tools[channel].input, bytes + offset, n, flags);
  if (count < 0 && (errno == EAGAIN || errno == EINTR)) return 0;
  return count;
#endif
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

extern "C" int
cf_git_poll (unsigned char *bytes, int n)
{
  int result = read_output (git, bytes, n);
  if (result) return result;
  // Return to Scheme at least every two milliseconds to check for
  // cancellation. On a streaming pipe wake as soon as more data arrives.
#ifdef _WIN32
  WaitForSingleObject (git.child.process.value, 2);
#else
  pollfd fd {git.output, POLLIN, 0};
  poll (&fd, 1, 2);
#endif
  return read_output (git, bytes, n);
}
extern "C" void cf_git_cancel () { git.cancel (); }
