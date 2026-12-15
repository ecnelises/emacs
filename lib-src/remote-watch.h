// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef EMACS_REMOTE_WATCH_H
#define EMACS_REMOTE_WATCH_H

#include "file-version.h"
#include <cerrno>
#include <poll.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined __APPLE__
# include <sys/event.h>
#elif defined __linux__
# include <sys/inotify.h>
#endif

// Watch a single file and the request pipe in the same thread.  A timer
// also covers path changes that don't affect the watched inode (e.g. a
// symlink retarget), unsupported filesystems and exhausted watch quotas.
class RemoteWatch
{
  int fd;
  const char *path;
  struct stat version;
  int queue = -1;
  static constexpr int interval = 2;

public:
  enum Event { input, recheck, invalidated, failure };

  RemoteWatch (int file, const char *name, const struct stat &initial)
    : fd (file), path (name), version (initial)
  {
#if defined __APPLE__
    struct stat st;
    // Regular stdin (batch frames) must report EOF even at zero bytes.
    if (fstat (STDIN_FILENO, &st) != 0 || S_ISREG (st.st_mode))
      return;
    queue = kqueue ();
    if (queue < 0)
      return;
    struct kevent changes[2];
    EV_SET (&changes[0], STDIN_FILENO, EVFILT_READ, EV_ADD, 0, 0, nullptr);
    EV_SET (&changes[1], file, EVFILT_VNODE, EV_ADD | EV_CLEAR,
            NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_DELETE
            | NOTE_RENAME | NOTE_REVOKE | NOTE_LINK, 0, nullptr);
    if (kevent (queue, changes, 2, nullptr, 0, nullptr) == 0)
      return;
#elif defined __linux__
    queue = inotify_init1 (IN_CLOEXEC | IN_NONBLOCK);
    if (queue < 0)
      return;
    if (inotify_add_watch (queue, path, IN_MODIFY | IN_ATTRIB | IN_DELETE_SELF
                           | IN_MOVE_SELF) >= 0)
      return;
#else
    return;
#endif
    close (queue);
    queue = -1;
  }

  RemoteWatch (const RemoteWatch &) = delete;
  RemoteWatch &operator= (const RemoteWatch &) = delete;

  ~RemoteWatch ()
  {
    if (queue >= 0)
      close (queue);
  }

  bool matches () const
  {
    struct stat st;
    return fstat (fd, &st) == 0 && emacs_same_file_version (version, st)
      && stat (path, &st) == 0 && emacs_same_file_version (version, st);
  }

  Event wait () const
  {
#if defined __APPLE__
    if (queue >= 0)
      {
        struct kevent events[2];
        const timespec timeout {interval, 0};
        int n = kevent (queue, nullptr, 0, events, 2, &timeout);
        if (n < 0)
          return errno == EINTR ? recheck : failure;
        for (int i = 0; i < n; ++i)
          if (events[i].filter == EVFILT_VNODE)
            return invalidated;
        return n ? input : recheck;
      }
#endif
    pollfd fds[] = {{STDIN_FILENO, POLLIN, 0}, {queue, POLLIN, 0}};
    int n = poll (fds, queue < 0 ? 1 : 2, interval * 1000);
    if (n < 0)
      return errno == EINTR ? recheck : failure;
    // Every subscribed event invalidates the session.  Also stop on
    // queue overflow or watch removal.  No event stream to drain on exit.
    if (fds[1].revents)
      return invalidated;
    return n ? input : recheck;
  }
};
#endif
