// SPDX-License-Identifier: GPL-3.0-or-later
// --job is a different SSH channel from document traffic. Builds receive
// only a command typed and confirmed in the editor. Project paths remain
// ordinary arguments to chdir. The child never inherits the protocol pipe.

// Capture the working directory's identity and the launch time on the
// host doing the build. A client clock can be ahead or behind by hours.
// Keep the stamp in the job frame, separate from untrusted command output.
std::string
job_stamp (int dir)
{
  struct stat st;
  timespec now;
  if (fstat (dir, &st) != 0 || clock_gettime (CLOCK_REALTIME, &now) != 0)
    return {};
  return std::to_string (now.tv_sec) + " " + std::to_string (now.tv_nsec)
    + " " + std::to_string ((uint64_t) st.st_dev)
    + " " + std::to_string ((uint64_t) st.st_ino);
}

// LOCATE re-reads one build source under the project root on the separate
// workspace channel. Walk components relative to open descriptors. A
// diagnostic is data, never an arbitrary absolute path or shell argument.
Status
locate_source (const char *root, std::string_view body)
{
  uint64_t sec, ns, dev, ino;
  if (!field (body, sec, ' ') || !field (body, ns, ' ') || ns >= 1000000000
      || !field (body, dev, ' ') || !field (body, ino, '\n')
      || body.empty () || !text_data (body)
      || std::any_of (body.begin (), body.end (), [] (unsigned char c) {
           return c < 32 || c == 127;
         }))
    return protocol;
  std::string path (root);
  if (!path.ends_with ('/'))
    path += '/';
  path += body;
  if (path.size () > 4096)
    return inaccessible;
  int fd = open (root, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (fd < 0)
    return inaccessible;
  struct stat st;
  if (fstat (fd, &st) != 0 || dev != (uint64_t) st.st_dev || ino != (uint64_t) st.st_ino)
    {
      close (fd);
      return stale_edit;
    }
  for (;;)
    {
      size_t slash = body.find ('/');
      auto component = body.substr (0, slash);
      int next = -1;
      if (!component.empty () && component != "." && component != "..")
        {
          int flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY;
          if (slash != body.npos)
            flags |= O_DIRECTORY;
          next = openat (fd, std::string (component).c_str (), flags);
        }
      close (fd);
      if (next < 0)
        return inaccessible;
      fd = next;
      if (slash == body.npos)
        break;
      body.remove_prefix (slash + 1);
    }
  auto recent = [=] (timespec t) {
    return t.tv_sec >= 0 && ((uint64_t) t.tv_sec > sec
           || ((uint64_t) t.tv_sec == sec && (uint64_t) t.tv_nsec >= ns));
  };
  Status result;
  if (fstat (fd, &st) != 0 || !S_ISREG (st.st_mode) || st.st_size < 0)
    result = not_regular;
  else if (st.st_size > (off_t) document_limit)
    result = out_of_range;
  // A replacement or a write followed by restoring mtime changes ctime.
#if defined __APPLE__
  else if (recent (st.st_mtimespec) || recent (st.st_ctimespec))
#else
  else if (recent (st.st_mtim) || recent (st.st_ctim))
#endif
    result = stale_edit;
  else
    {
      RemoteWatch watch (fd, path.c_str (), st);
      result = stream_document (fd, st.st_size, watch);
    }
  close (fd);
  return result;
}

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
  int dir = open (path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (dir < 0)
    return inaccessible;
  auto stamp = job_stamp (dir);
  if (stamp.empty () || pipe (streams) < 0)
    {
      close (dir);
      return io_error;
    }
  pid_t child = fork ();
  if (!child)
    {
      close (streams[0]);
      int null = open ("/dev/null", O_RDONLY);
      if (setpgid (0, 0) < 0 || fchdir (dir) < 0 || null < 0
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

  close (dir);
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
  std::string response = std::to_string (code) + (truncated ? " 1 " : " 0 ")
                         + stamp + "\n";
  if (used == capacity)
    response.append (output.get () + end, capacity - end);
  response.append (output.get (), end);
  return send_data (response) ? ok : io_error;
}
