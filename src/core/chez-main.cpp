// SPDX-License-Identifier: GPL-3.0-or-later
// Standalone entry point. The editor and its extensions run in one Chez heap.
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string_view>
#include <vector>
#include <unistd.h>
#include <sys/socket.h>
#include <fcntl.h>
#include <poll.h>
#include <cerrno>
#include "chez-socket.h"
#ifdef __APPLE__
# include <mach-o/dyld.h>
extern "C" void cf_gui_terminate (void);
#endif
#include "scheme.h"

namespace fs = std::filesystem;

extern "C" void cf_tty_detached (int);
extern "C" void cf_server_notify_fd (int);

// Spawn before building the Scheme heap. The parent returns only after
// the child has loaded the profile and bound its private server socket.
static int
background (const fs::path &exe, int argc, const char **argv, int index)
{
  int pair[2];
  if (socketpair (AF_UNIX, SOCK_STREAM, 0, pair))
    throw std::runtime_error ("Cannot create startup channel");
  std::string foreground = "--fg-daemon" + std::string (argv[index] + 8);
  std::string notify = "--daemon-notify=" + std::to_string (pair[1]);
  std::vector<char *> args {const_cast<char *> (exe.c_str ()), notify.data ()};
  for (int i = 1; i < argc; ++i)
    args.push_back (i == index ? foreground.data () : const_cast<char *> (argv[i]));
  args.push_back (nullptr);
  auto pid = fork ();
  if (pid < 0) throw std::runtime_error ("Cannot fork daemon");
  if (!pid)
    {
      close (pair[0]);
      int dev = open ("/dev/null", O_RDWR);
      if (setsid () < 0 || dev < 0 || dup2 (dev, 0) < 0 || dup2 (dev, 1) < 0 || dup2 (dev, 2) < 0)
        _exit (1);
      if (dev > 2) close (dev);
      execv (exe.c_str (), args.data ());
      _exit (1);
    }
  close (pair[1]);
  char reply[512];
  pollfd p {pair[0], POLLIN, 0};
  int result;
  do result = poll (&p, 1, 30000); while (result < 0 && errno == EINTR);
  ssize_t n = result > 0 ? read (pair[0], reply, sizeof reply) : 0;
  close (pair[0]);
  if (n <= 0 || reply[0] != '/')
    throw std::runtime_error (n > 0 ? std::string (reply, n) : "Daemon failed to start");
  std::cout << "Rev Emacs daemon " << pid << " at " << std::string (reply, n) << '\n';
  return 0;
}

static fs::path
executable (const char *argv0)
{
#ifdef __APPLE__
  uint32_t size = 0;
  _NSGetExecutablePath (nullptr, &size);
  std::vector<char> path (size);
  if (!_NSGetExecutablePath (path.data (), &size))
    return fs::canonical (path.data ());
#elif defined __linux__
  return fs::canonical ("/proc/self/exe");
#endif
  return fs::canonical (argv0);
}

static int
connect_rpc_socket (const std::string &socket_name)
{
  const auto addr = rev::endpoint (socket_name, false);
  rev::fd sock (socket (AF_UNIX, SOCK_STREAM, 0));
  if (sock.value < 0)
    throw std::runtime_error ("Cannot create local RPC socket");
  if (connect (sock.value, reinterpret_cast<const sockaddr *> (&addr), sizeof addr) < 0)
    throw std::runtime_error (std::string ("Cannot connect to editor socket: ") + std::strerror (errno));
  if (!rev::same_user (sock.value))
    throw std::runtime_error ("Editor socket belongs to another user");
  int raw = sock.value;
  sock.value = -1;
  return raw;
}

static bool
write_all (int fd, const char *data, size_t len)
{
  size_t off = 0;
  while (off < len)
    {
      ssize_t n = write (fd, data + off, len - off);
      if (n > 0) { off += static_cast<size_t> (n); continue; }
      if (n < 0 && errno == EINTR) continue;
      return false;
    }
  return true;
}

static int
run_rpc_oneshot (const std::string &socket_name, const std::string &method,
                 const std::string &params)
{
  rev::fd sock (connect_rpc_socket (socket_name));
  std::string req = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"" + method
                    + "\",\"params\":" + params + "}\n";
  if (!write_all (sock.value, req.data (), req.size ()))
    throw std::runtime_error ("Failed to write RPC request");
  std::string reply;
  char buf[4096];
  for (;;)
    {
      ssize_t n = read (sock.value, buf, sizeof buf);
      if (n < 0 && errno == EINTR) continue;
      if (n <= 0) break;
      reply.append (buf, static_cast<size_t> (n));
      if (auto nl = reply.find ('\n'); nl != std::string::npos)
        {
          reply.resize (nl + 1);
          break;
        }
    }
  if (reply.empty ())
    throw std::runtime_error ("Editor closed RPC connection without replying");
  if (!write_all (STDOUT_FILENO, reply.data (), reply.size ()))
    return 1;
  return reply.find ("\"error\":") != std::string::npos ? 1 : 0;
}

static int
run_rpc_stdio (const std::string &socket_name)
{
  rev::fd sock (connect_rpc_socket (socket_name));
  pollfd fds[2] {
    {STDIN_FILENO, POLLIN, 0},
    {sock.value, POLLIN, 0},
  };
  bool stdin_open = true;
  char buf[8192];
  for (;;)
    {
      fds[0].fd = stdin_open ? STDIN_FILENO : -1;
      int rc = poll (fds, 2, -1);
      if (rc < 0)
        {
          if (errno == EINTR) continue;
          return 1;
        }
      if (stdin_open && (fds[0].revents & (POLLIN | POLLHUP | POLLERR)))
        {
          ssize_t n = read (STDIN_FILENO, buf, sizeof buf);
          if (n > 0)
            {
              if (!write_all (sock.value, buf, static_cast<size_t> (n)))
                return 1;
            }
          else if (n == 0)
            {
              stdin_open = false;
              shutdown (sock.value, SHUT_WR);
            }
          else if (errno != EINTR)
            return 1;
        }
      if (fds[1].revents & (POLLIN | POLLHUP | POLLERR))
        {
          ssize_t n = read (sock.value, buf, sizeof buf);
          if (n > 0)
            {
              if (!write_all (STDOUT_FILENO, buf, static_cast<size_t> (n)))
                return 1;
            }
          else if (n == 0)
            return 0;
          else if (errno != EINTR)
            return 1;
        }
    }
}

static void
usage (std::ostream &out)
{
  out << "Usage: revemacs [-nw | --gui | --batch] [-Q | --scheme-init=FILE] [--recover] [--] [FILE ...]\n"
         "       revemacs [-nw | --gui] [--server[=NAME] | --daemon[=NAME] | --fg-daemon[=NAME]]\n"
         "       revemacs --attach [--socket=NAME | --transport=CMD]\n"
         "       revemacs --rpc [--socket=NAME] METHOD [JSON-PARAMS]\n"
         "       revemacs --rpc-stdio [--socket=NAME]\n"
         "       revemacs --script FILE [ARG ...]\n"
         "  -nw, --tty   edit in the current terminal\n"
         "  --gui        open the Cocoa editor on macOS\n"
         "  --batch      read line-oriented Scheme editor commands from stdin\n"
         "  --mcp        run the MCP JSON-RPC 2.0 server on stdio\n"
         "  --attach     attach a thin TTY client to a running editor over rev-emacs/1\n"
         "  --rpc        send one JSON-RPC 2.0 request to a running editor\n"
         "  --rpc-stdio  bridge JSON-RPC 2.0 lines between stdio and a running editor\n"
         "  -Q           use the bundled profile only\n"
         "  --recover    reopen matching drafts\n";
}

int
main (int argc, const char **argv)
try
  {
    const auto exe = executable (argv[0]);
    auto dir = exe.parent_path ();
    const bool bundle = dir.filename () == "MacOS";
    auto root = bundle ? dir.parent_path () / "Resources" : dir / "share" / "chez-emacs";
    if (!bundle && dir.filename () == "bin" && !fs::is_directory (root))
      root = dir.parent_path () / "share" / "chez-emacs";
#ifdef EMACS_DEFAULT_COCOA
    std::string mode = "gui";
#else
    std::string mode = bundle ? "gui" : "tty";
#endif
    const char *profile = nullptr;
    bool recover = false, server = false, daemon = false;
    bool rpc_oneshot = false, rpc_stdio = false;
    int background_index = 0, notify = -1;
    std::string server_name = "server";
    std::string transport_cmd;
    std::string socket_name;
    if (const char *env_sock = std::getenv ("REV_EMACS_SOCKET_NAME"))
      socket_name = env_sock;
    else
      socket_name = "server";
    std::vector<const char *> args {argv[0]};
    fs::path script;
    int i = 1;
    for (; i < argc; ++i)
      {
        const std::string_view opt = argv[i];
        if (opt == "--")
          { ++i; break; }
        if (opt == "--version")
          {
            std::cout << "Rev Emacs 31.1 (Chez " VERSION ", " MACHINE_TYPE ")\n";
            return 0;
          }
        if (opt == "-h" || opt == "--help")
          { usage (std::cout); return 0; }
        if (opt == "--script" && i + 1 < argc)
          { script = fs::absolute (argv[++i]); ++i; break; }
        if (opt == "-nw" || opt == "--tty") mode = "tty";
        else if (opt == "--gui") mode = "gui";
        else if (opt == "--batch") mode = "native";
        else if (opt == "--mcp") mode = "mcp";
        else if (opt == "--attach") mode = "attach";
        else if (opt == "--rpc") { rpc_oneshot = true; ++i; break; }
        else if (opt == "--rpc-stdio") rpc_stdio = true;
        else if (opt.starts_with ("--socket=") && opt.size () > 9)
          socket_name = opt.substr (9);
        else if (opt.starts_with ("--transport=") && opt.size () > 12)
          transport_cmd = opt.substr (12);
        else if (opt == "--recover") recover = true;
        else if (i == 1 && opt.starts_with ("--daemon-notify="))
          notify = std::stoi (argv[i] + 16);
        else if (opt == "--server" || opt.starts_with ("--server=")
                 || opt == "--daemon" || opt.starts_with ("--daemon=")
                 || opt == "--fg-daemon" || opt.starts_with ("--fg-daemon="))
          {
            if (server) throw std::runtime_error ("Choose a single server option");
            server = true;
            daemon = !opt.starts_with ("--server");
            if (opt.starts_with ("--daemon")) background_index = i;
            if (auto at = opt.find ('='); at != std::string_view::npos)
              server_name = opt.substr (at + 1);
            else if (const char *name = std::getenv ("REV_EMACS_SOCKET_NAME"))
              server_name = name;
          }
        else if (opt == "-Q") profile = "";
        else if (opt.starts_with ("--scheme-init=") && opt.size () > 14)
          profile = argv[i] + 14;
        else if (bundle && opt.starts_with ("-psn_")) continue;
        else if (!opt.starts_with ("-")) break;
        else
          {
            std::cerr << "Unrecognized option " << opt << '\n';
            usage (std::cerr);
            return 2;
          }
      }
    if (rpc_stdio)
      return run_rpc_stdio (socket_name);
    if (rpc_oneshot)
      {
        if (i < argc && std::string_view (argv[i]).starts_with ("--socket="))
          {
            socket_name = argv[i] + 9;
            ++i;
          }
        if (i >= argc)
          throw std::runtime_error ("--rpc requires a method name");
        std::string method = argv[i++];
        std::string params = i < argc ? argv[i] : "{}";
        return run_rpc_oneshot (socket_name, method, params);
      }
    if (server && (mode == "native" || mode == "mcp" || mode == "attach" || !script.empty ()))
      throw std::runtime_error ("Server needs an interactive editor");
    if (background_index) return background (exe, argc, argv, background_index);
    if (notify >= 0)
      {
        if (!daemon || notify < 3) throw std::runtime_error ("Invalid startup channel");
        cf_server_notify_fd (notify);
      }
    unsetenv ("REV_EMACS_START_SERVER");
    unsetenv ("REV_EMACS_DAEMON");
    if (server) setenv ("REV_EMACS_START_SERVER", server_name.c_str (), 1);
    if (daemon)
      {
        setenv ("REV_EMACS_DAEMON", mode.c_str (), 1);
        if (mode == "tty") cf_tty_detached (1);
      }
#ifdef __APPLE__
    const bool gui_session = script.empty () && mode == "gui";
#endif
    if (script.empty ())
      {
#ifndef __APPLE__
        if (mode == "gui")
          { std::cerr << "Cocoa requires macOS\n"; return 2; }
#endif
        if (recover && (mode == "native" || mode == "mcp" || mode == "attach"))
          { std::cerr << "Recovery requires an interactive editor\n"; return 2; }
        if (profile)
          setenv ("CHEZ_EDITOR_PROFILE", *profile ? profile : (root / "init.scm").c_str (), 1);
        // Finder can start an untitled workspace in the filesystem root.
        if (bundle && mode == "gui" && i == argc && fs::current_path () == "/")
          if (const char *home = std::getenv ("HOME"); home && fs::is_directory (home))
            fs::current_path (home);
        setenv ("EMACS_CHEZ", exe.c_str (), 1);
        script = root / (mode + ".scm");
        args.push_back ("@embedded");
        if (mode == "attach")
          {
            args.push_back (socket_name.c_str ());
            if (!transport_cmd.empty ())
              {
                args.push_back ("--transport");
                args.push_back (transport_cmd.c_str ());
              }
          }
        if (recover) args.push_back ("--recover");
        if (mode != "native" && mode != "mcp" && mode != "attach") args.push_back ("--");
      }
    args.insert (args.end (), argv + i, argv + argc);
    const auto petite = root / "petite.boot", boot = root / "chez.boot";
    if (!fs::is_regular_file (script) || !fs::is_regular_file (petite)
        || !fs::is_regular_file (boot))
      {
        std::cerr << "Missing script " << script << " or Chez boot images in " << root << '\n';
        return 1;
      }
    Sscheme_init (nullptr);
    Sregister_boot_file (petite.c_str ());
    Sregister_boot_file (boot.c_str ());
    Sbuild_heap (exe.c_str (), nullptr);
    const int result = Sscheme_script (script.c_str (), args.size (), args.data ());
    Sscheme_deinit ();
#ifdef __APPLE__
    if (!result && gui_session) cf_gui_terminate ();
#endif
    return result;
  }
catch (const std::exception &e)
  {
    std::cerr << "revemacs: " << e.what () << '\n';
    return 1;
  }
