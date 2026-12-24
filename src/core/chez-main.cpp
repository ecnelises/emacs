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

static void
usage (std::ostream &out)
{
  out << "Usage: revemacs [-nw | --gui | --batch] [-Q | --scheme-init=FILE] [--recover] [--] [FILE ...]\n"
         "       revemacs [-nw | --gui] [--server[=NAME] | --daemon[=NAME] | --fg-daemon[=NAME]]\n"
         "       revemacs --script FILE [ARG ...]\n"
         "  -nw, --tty   edit in the current terminal\n"
         "  --gui        open the Cocoa editor on macOS\n"
         "  --batch      read line-oriented Scheme editor commands from stdin\n"
         "  --mcp        run the MCP JSON-RPC 2.0 server on stdio\n"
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
    int background_index = 0, notify = -1;
    std::string server_name = "server";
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
    if (server && (mode == "native" || mode == "mcp" || !script.empty ()))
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
        if (recover && (mode == "native" || mode == "mcp"))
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
        if (recover) args.push_back ("--recover");
        if (mode != "native" && mode != "mcp") args.push_back ("--");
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
