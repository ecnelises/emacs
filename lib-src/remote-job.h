// SPDX-License-Identifier: GPL-3.0-or-later
// --job is a different SSH channel from document traffic. Builds receive
// only a command typed and confirmed in the editor. Project paths remain
// ordinary arguments to chdir. The child never inherits the protocol pipe.
Status
run_job (const char *path, std::string_view op, const std::string &body)
{
  if (op == "BUILD" || op == "TEST")
    {
      if (body.empty () || body.size () > 8192 || !text_data (body))
        return protocol;
    }
  else if (!body.empty () || (op != "STATUS" && op != "DIFF" && op != "INDEX"))
    return protocol;
  constexpr size_t capacity = 262144;
  auto output = std::make_unique<char[]> (capacity);
  size_t used = 0, end = 0;
  bool truncated = false;
  int streams[2];
  if (pipe (streams) < 0)
    return io_error;
  pid_t child = fork ();
  if (!child)
    {
      close (streams[0]);
      int null = open ("/dev/null", O_RDONLY);
      if (setpgid (0, 0) < 0 || chdir (path) < 0 || null < 0
          || dup2 (null, STDIN_FILENO) < 0 || dup2 (streams[1], STDOUT_FILENO) < 0
          || dup2 (streams[1], STDERR_FILENO) < 0)
        _exit (126);
      close (null);
      close (streams[1]);
      if (op == "BUILD" || op == "TEST")
        execl ("/bin/sh", "sh", "-c", body.c_str (), static_cast<char *> (nullptr));
      else
        {
          const char *args[24] = {"git", "--no-pager", "--no-optional-locks",
                                  "--literal-pathspecs", "-c", "core.fsmonitor=false",
                                  "-c", "core.hooksPath=/dev/null"};
          auto p = args + 8;
          if (op == "STATUS")
            {
              *p++ = "status";
              *p++ = "--short";
              *p++ = "--branch";
            }
          else
            {
              *p++ = "diff";
              *p++ = "--no-color";
              *p++ = "--no-ext-diff";
              *p++ = "--no-textconv";
              if (op == "INDEX")
                *p++ = "--cached";
            }
          *p++ = "--ignore-submodules=all";
          *p++ = "--";
          *p++ = ".";
          execvp (args[0], const_cast<char **> (args));
        }
      _exit (127);
    }

  close (streams[1]);
  if (child < 0)
    {
      close (streams[0]);
      return io_error;
    }
  (void) setpgid (child, child);
  auto stop = std::chrono::steady_clock::now () + std::chrono::seconds (110);
  int status = 0;
  bool eof = false, finished = false;
  while (std::chrono::steady_clock::now () < stop)
    {
      // The client leaves its input channel open. On cancellation or
      // disconnect SSH closes it, even when the command itself is silent.
      pollfd pipes[] = {{STDIN_FILENO, POLLIN, 0}, {eof ? -1 : streams[0], POLLIN, 0}};
      if (poll (pipes, 2, 50) < 0)
        {
          if (errno == EINTR) continue;
          break;
        }
      if (pipes[0].revents)
        break;
      if (pipes[1].revents)
        {
          ssize_t n = read (streams[0], output.get () + end, capacity - end);
          if (n < 0)
            {
              if (errno == EINTR) continue;
              break;
            }
          eof = !n;
          truncated |= used + n > capacity;
          used = std::min (used + n, capacity);
          end = (end + n) % capacity;
        }
      if (eof && waitpid (child, &status, WNOHANG) == child)
        {
          finished = true;
          break;
        }
    }
  close (streams[0]);
  if (!finished)
    {
      kill (-child, SIGKILL);
      kill (child, SIGKILL);
      while (waitpid (child, nullptr, 0) < 0 && errno == EINTR) {}
      return io_error;
    }
  int code = WIFEXITED (status) ? WEXITSTATUS (status) : 128 + WTERMSIG (status);
  std::string response = std::to_string (code) + (truncated ? " 1\n" : " 0\n");
  if (used == capacity)
    response.append (output.get () + end, capacity - end);
  response.append (output.get (), end);
  return send_data (response) ? ok : io_error;
}
