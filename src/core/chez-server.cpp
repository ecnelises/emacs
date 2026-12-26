// SPDX-License-Identifier: GPL-3.0-or-later
// Local file requests. A nonblocking, bounded reader on the editor's own
// thread never waits on an incomplete command or an idle client.
#include "chez-socket.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <map>
#include <signal.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <poll.h>

extern "C" int cf_tty_begin ();
extern "C" void cf_tty_end ();
extern "C" void cf_tty_detached (int);

namespace {
using namespace rev;
using clock_type = std::chrono::steady_clock;
fd listener, lease, saved_input, saved_output, startup;
std::string path, failure;
dev_t device;
ino_t inode;
unsigned sequence, attached;

struct client
{
  unsigned id = 0;
  fd channel, terminal;
  std::string request;
  std::string pending;
  bool dispatched = false;
  bool subscribed = false;
  clock_type::time_point deadline;
  void finish (const char *message)
  {
    if (!id) return;
    if (id == attached)
      {
        cf_tty_end ();
        dup2 (saved_input.value, 0);
        dup2 (saved_output.value, 1);
        saved_input.reset ();
        saved_output.reset ();
        cf_tty_detached (1);
        attached = 0;
      }
    std::string response = *message ? "-error " + quote (message) + "\n"
                                    : "-emacs-pid " + std::to_string (getpid ()) + "\n";
    send (channel.value, response.data (), response.size (), MSG_NOSIGNAL);
    channel.reset ();
    terminal.reset ();
    id = 0;
    request.clear ();
    pending.clear ();
    dispatched = false;
    subscribed = false;
  }
  bool read_more ()
  {
    if (auto end = pending.find ('\n'); end != std::string::npos)
      {
        request = pending.substr (0, end);
        pending.erase (0, end + 1);
        if (request.empty ())
          { finish ("Invalid request"); return false; }
        if (request[0] != '{' && !pending.empty ())
          { finish ("One command per connection"); return false; }
        return true;
      }
    char data[8192];
    iovec iov {data, sizeof data};
    alignas (cmsghdr) char control[CMSG_SPACE (sizeof (int))] {};
    msghdr msg {};
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control;
    msg.msg_controllen = sizeof control;
    ssize_t n = recvmsg (channel.value, &msg, 0);
    if (n == 0) { finish (""); return false; }
    if (n < 0 && (errno == EAGAIN || errno == EINTR || errno == EWOULDBLOCK)) return false;
    bool valid = n > 0 && !(msg.msg_flags & (MSG_TRUNC | MSG_CTRUNC));
    if (n >= 0)
      for (cmsghdr *c = CMSG_FIRSTHDR (&msg); c; c = CMSG_NXTHDR (&msg, c))
        if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS)
          for (size_t i = 0; i + sizeof (int) <= c->cmsg_len - CMSG_LEN (0); i += sizeof (int))
            {
              int tty;
              std::memcpy (&tty, CMSG_DATA (c) + i, sizeof tty);
              if (terminal.value == -1 && isatty (tty)
                  && (fcntl (tty, F_GETFL) & O_ACCMODE) == O_RDWR && !fcntl (tty, F_SETFD, FD_CLOEXEC))
                terminal.reset (tty);
              else
                { close (tty); valid = false; }
            }
    if (!valid || pending.size () + n > 256 * 1024 || std::memchr (data, 0, n))
      { finish ("Invalid request"); return false; }
    pending.append (data, n);
    auto end = pending.find ('\n');
    if (end == std::string::npos) return false;
    request = pending.substr (0, end);
    pending.erase (0, end + 1);
    if (request.empty ())
      { finish ("Invalid request"); return false; }
    if (request[0] != '{' && !pending.empty ())
      { finish ("One command per connection"); return false; }
    return true;
  }
};
std::array<client, 32> clients;
size_t next_client = 0;

void unlink_owned ()
{
  struct stat info {};
  if (!path.empty () && !lstat (path.c_str (), &info)
      && info.st_dev == device && info.st_ino == inode && S_ISSOCK (info.st_mode))
    unlink (path.c_str ());
  path.clear ();
}

bool nonblocking (int socket)
{
  return socket >= 0 && !fcntl (socket, F_SETFD, FD_CLOEXEC)
         && !fcntl (socket, F_SETFL, O_NONBLOCK);
}
}

extern "C" {
void cf_server_notify_fd (int channel)
{
  if (fcntl (channel, F_SETFD, FD_CLOEXEC) == 0 && rev::same_user (channel))
    startup.reset (channel);
}

void cf_server_ready (const char *message)
{
  if (startup.value < 0) return;
  send (startup.value, message, std::strlen (message), MSG_NOSIGNAL);
  startup.reset ();
}

void
cf_server_stop ()
{
  for (auto &c : clients) c.finish ("Editor server stopped");
  listener.reset ();
  unlink_owned ();
  lease.reset ();
}

const char *
cf_server_start (const char *name)
{
  if (listener.value >= 0) return "Server already running";
  try
    {
      const auto addr = rev::endpoint (name, true);
      std::string lock = addr.sun_path;
      lock.insert (lock.rfind ('/') + 1, ".");
      lock += ".lock";
      lease.reset (open (lock.c_str (), O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600));
      struct stat st {};
      if (lease.value < 0 || fstat (lease.value, &st) || !S_ISREG (st.st_mode)
          || st.st_uid != geteuid () || flock (lease.value, LOCK_EX | LOCK_NB))
        throw std::runtime_error ("Server name is in use");
      // Keep the lock until the socket is removed, including on startup
      // failures. Never replace a symlink, plain file, or a live server.
      if (!lstat (addr.sun_path, &st))
        {
          rev::fd probe (socket (AF_UNIX, SOCK_STREAM, 0));
          if (!S_ISSOCK (st.st_mode) || st.st_uid != geteuid () || !nonblocking (probe.value)
              || !connect (probe.value, reinterpret_cast<const sockaddr *> (&addr), sizeof addr)
              || errno != ECONNREFUSED || unlink (addr.sun_path))
            throw std::runtime_error ("Existing socket path cannot be used");
        }
      listener.reset (socket (AF_UNIX, SOCK_STREAM, 0));
      if (!nonblocking (listener.value)
          || bind (listener.value, reinterpret_cast<const sockaddr *> (&addr), sizeof addr)
          || lstat (addr.sun_path, &st))
        throw std::runtime_error ("Cannot bind local editor socket");
      path = addr.sun_path;
      device = st.st_dev;
      inode = st.st_ino;
      if (chmod (path.c_str (), 0600) || listen (listener.value, 16))
        throw std::runtime_error ("Cannot listen on local editor socket");
      static const int registered = std::atexit (cf_server_stop);
      if (registered) throw std::runtime_error ("Cannot register server cleanup");
      return "";
    }
  catch (const std::exception &e)
    {
      failure = e.what ();
      cf_server_stop ();
      return failure.c_str ();
    }
}

const char *cf_server_path () { return path.c_str (); }

// Wait only at the top of the editor loop. A server event is an idle
// turn for Scheme, never a byte in an escape sequence or a partial scalar.
// Give simultaneous terminal input priority. Do not watch the listener
// while there is no free slot to accept the next connection.
int
cf_server_wait (int input, int timeout)
{
  std::array<pollfd, clients.size () + 2> fds;
  size_t count = 0;
  if (input >= 0) fds[count++] = {input, POLLIN, 0};
  if (listener.value >= 0)
    {
      bool available = false;
      for (const auto &c : clients)
        if (!c.id)
          available = true;
        else if (!c.dispatched)
          {
            fds[count++] = {c.channel.value, POLLIN, 0};
            // read_more may already have read a second, complete request.
            if (c.pending.find ('\n') != std::string::npos) timeout = 0;
          }
      if (available) fds[count++] = {listener.value, POLLIN, 0};
    }
  int result = poll (fds.data (), count, timeout);
  if (result < 0) return errno == EINTR ? 0 : -1;
  return input >= 0 && result && fds[0].revents;
}

int
cf_server_poll (unsigned char *bytes, size_t size)
{
  if (listener.value < 0) return 0;
  auto now = clock_type::now ();
  for (auto &c : clients)
    {
      if (!c.id)
        {
          int peer = accept (listener.value, nullptr, nullptr);
          if (peer < 0) break;
          if (!nonblocking (peer) || !rev::same_user (peer))
            { close (peer); continue; }
          c.channel.reset (peer);
          if (!++sequence) ++sequence;
          c.id = sequence;
          c.subscribed = false;
          c.deadline = now + std::chrono::seconds (10);
        }
    }
  // A pipelined client must not monopolize dispatch.
  for (size_t i = 0; i < clients.size (); ++i)
    {
      auto index = (next_client + i) % clients.size ();
      auto &c = clients[index];
      if (!c.id || c.dispatched) continue;
      if (!c.subscribed && now > c.deadline) { c.finish ("Incomplete request"); continue; }
      if (!c.read_more ()) continue;
      if (c.request.size () + 4 > size) { c.finish ("Request too large"); continue; }
      std::memcpy (bytes, &c.id, 4);
      std::memcpy (bytes + 4, c.request.data (), c.request.size ());
      c.dispatched = true;
      int length = c.request.size ();
      c.request.clear ();
      next_client = (index + 1) % clients.size ();
      return length;
    }
  return 0;
}

int
cf_server_attach (unsigned id)
{
  if (attached || !id) return 0;
  for (auto &c : clients)
    if (c.id == id && c.terminal.value >= 0)
      {
        saved_input.reset (fcntl (0, F_DUPFD_CLOEXEC, 3));
        saved_output.reset (fcntl (1, F_DUPFD_CLOEXEC, 3));
        if (saved_input.value < 0 || saved_output.value < 0) return 0;
        attached = id;
        cf_tty_detached (0);
        if (dup2 (c.terminal.value, 0) < 0 || dup2 (c.terminal.value, 1) < 0
            || !cf_tty_begin ())
          { c.finish ("Cannot attach terminal"); return 0; }
        return 1;
      }
  return 0;
}

int
cf_server_connected (unsigned id)
{
  for (auto &c : clients)
    if (id && c.id == id)
      {
        pollfd p {c.channel.value, POLLIN, 0};
        return poll (&p, 1, 0) <= 0;
      }
  return 0;
}

void
cf_server_finish (unsigned id, const char *error)
{
  for (auto &c : clients) if (id && c.id == id) c.finish (error);
}

void
cf_server_reply_raw (unsigned id, const char *data, int keep_open)
{
  for (auto &c : clients)
    if (id && c.id == id)
      {
        std::string payload = std::string (data) + "\n";
        size_t sent = 0;
        auto deadline = clock_type::now () + std::chrono::seconds (2);
        bool ok = true;
        while (sent < payload.size ())
          {
            ssize_t n = send (c.channel.value, payload.data () + sent,
                              payload.size () - sent, MSG_NOSIGNAL);
            if (n > 0)
              {
                sent += static_cast<size_t> (n);
                continue;
              }
            if (n < 0 && errno == EINTR) continue;
            if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
              {
                if (clock_type::now () >= deadline) { ok = false; break; }
                pollfd p {c.channel.value, POLLOUT, 0};
                poll (&p, 1, 50);
                continue;
              }
            ok = false;
            break;
          }
        if (ok && keep_open)
          {
            c.dispatched = false;
            c.deadline = clock_type::now () + std::chrono::seconds (30);
          }
        else
          {
            c.channel.reset ();
            c.terminal.reset ();
            c.id = 0;
            c.request.clear ();
            c.pending.clear ();
            c.dispatched = false;
            c.subscribed = false;
          }
        return;
      }
}

void
cf_server_set_subscribed (unsigned id, int on)
{
  for (auto &c : clients)
    if (id && c.id == id)
      {
        c.subscribed = (on != 0);
        if (c.subscribed)
          c.deadline = clock_type::now () + std::chrono::hours (24);
        return;
      }
}

int
cf_server_notify_subscribers (const char *data)
{
  if (!data) return 0;
  std::string payload = std::string (data) + "\n";
  int alive = 0;
  for (auto &c : clients)
    if (c.id && c.subscribed && c.channel.value >= 0)
      {
        size_t sent = 0;
        auto deadline = clock_type::now () + std::chrono::milliseconds (200);
        bool ok = true;
        while (sent < payload.size ())
          {
            ssize_t n = send (c.channel.value, payload.data () + sent,
                              payload.size () - sent, MSG_NOSIGNAL);
            if (n > 0) { sent += static_cast<size_t> (n); continue; }
            if (n < 0 && errno == EINTR) continue;
            if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
              {
                if (clock_type::now () >= deadline) { ok = false; break; }
                pollfd p {c.channel.value, POLLOUT, 0};
                poll (&p, 1, 20);
                continue;
              }
            ok = false;
            break;
          }
        if (ok)
          ++alive;
        else
          {
            c.channel.reset ();
            c.terminal.reset ();
            c.id = 0;
            c.request.clear ();
            c.pending.clear ();
            c.dispatched = false;
            c.subscribed = false;
          }
      }
  return alive;
}

namespace {
std::map<int, std::string> rpc_buffers;
std::map<int, pid_t> rpc_children;
}

int
cf_rpc_connect_cmd (const char *cmd)
{
  if (!cmd || !*cmd) return -1;
  int pair[2];
  if (socketpair (AF_UNIX, SOCK_STREAM, 0, pair) < 0) return -1;
  pid_t pid = fork ();
  if (pid < 0)
    {
      close (pair[0]);
      close (pair[1]);
      return -1;
    }
  if (pid == 0)
    {
      close (pair[0]);
      if (dup2 (pair[1], STDIN_FILENO) < 0 || dup2 (pair[1], STDOUT_FILENO) < 0)
        _exit (127);
      if (pair[1] > STDERR_FILENO) close (pair[1]);
      execl ("/bin/sh", "sh", "-c", cmd, static_cast<char *> (nullptr));
      _exit (127);
    }
  close (pair[1]);
  if (fcntl (pair[0], F_SETFD, FD_CLOEXEC) < 0)
    {
      close (pair[0]);
      kill (pid, SIGTERM);
      int status = 0;
      waitpid (pid, &status, 0);
      return -1;
    }
  rpc_buffers[pair[0]].clear ();
  rpc_children[pair[0]] = pid;
  return pair[0];
}

int
cf_rpc_connect (const char *name)
{
  try
    {
      const auto addr = rev::endpoint (name ? name : "server", false);
      int sock = socket (AF_UNIX, SOCK_STREAM, 0);
      if (sock < 0) return -1;
      if (fcntl (sock, F_SETFD, FD_CLOEXEC) < 0
          || connect (sock, reinterpret_cast<const sockaddr *> (&addr), sizeof addr) < 0
          || !rev::same_user (sock))
        {
          close (sock);
          return -1;
        }
      rpc_buffers[sock].clear ();
      return sock;
    }
  catch (...)
    {
      return -1;
    }
}

int
cf_rpc_send (int sock, const char *line)
{
  if (sock < 0 || !line) return 0;
  std::string payload = std::string (line) + "\n";
  size_t off = 0;
  while (off < payload.size ())
    {
      ssize_t n = send (sock, payload.data () + off, payload.size () - off, MSG_NOSIGNAL);
      if (n > 0) { off += static_cast<size_t> (n); continue; }
      if (n < 0 && errno == EINTR) continue;
      return 0;
    }
  return 1;
}

int
cf_rpc_recv (int sock, unsigned char *buf, size_t cap, int timeout_ms)
{
  if (sock < 0 || !buf || cap == 0) return -1;
  auto &pending = rpc_buffers[sock];
  for (;;)
    {
      if (auto nl = pending.find ('\n'); nl != std::string::npos)
        {
          if (nl > cap) return -1;
          std::memcpy (buf, pending.data (), nl);
          pending.erase (0, nl + 1);
          return static_cast<int> (nl);
        }
      pollfd p {sock, POLLIN, 0};
      int rc = poll (&p, 1, timeout_ms);
      if (rc == 0) return 0;
      if (rc < 0)
        {
          if (errno == EINTR) continue;
          return -1;
        }
      char chunk[8192];
      ssize_t n = recv (sock, chunk, sizeof chunk, 0);
      if (n > 0)
        {
          if (pending.size () + static_cast<size_t> (n) > 16 * 1024 * 1024)
            return -1;
          pending.append (chunk, static_cast<size_t> (n));
          continue;
        }
      if (n < 0 && errno == EINTR) continue;
      return -1;
    }
}

void
cf_rpc_close (int sock)
{
  if (sock >= 0)
    {
      rpc_buffers.erase (sock);
      close (sock);
      auto it = rpc_children.find (sock);
      if (it != rpc_children.end ())
        {
          pid_t pid = it->second;
          rpc_children.erase (it);
          int status = 0;
          pid_t r = waitpid (pid, &status, WNOHANG);
          if (r == 0)
            {
              kill (pid, SIGTERM);
              for (int k = 0; k < 20; ++k)
                {
                  r = waitpid (pid, &status, WNOHANG);
                  if (r != 0) break;
                  poll (nullptr, 0, 25);
                }
              if (r == 0)
                {
                  kill (pid, SIGKILL);
                  waitpid (pid, &status, 0);
                }
            }
        }
    }
}
}
