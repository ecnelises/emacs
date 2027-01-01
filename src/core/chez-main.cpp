// SPDX-License-Identifier: GPL-3.0-or-later
// Standalone entry point. The editor and its extensions run in one Chez heap.
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string_view>
#include <vector>
#ifdef _WIN32
# include "chez-win.h"
# include <fcntl.h>
# include <io.h>
#else
#include <unistd.h>
#include <sys/socket.h>
#include <fcntl.h>
#include <poll.h>
#include <cerrno>
#include "chez-socket.h"
#endif
#ifdef __APPLE__
# include <mach-o/dyld.h>
extern "C" void cf_gui_terminate (void);
#elif defined CHEZ_GTK
extern "C" bool cf_gtk_init (const char *icons);
#endif
#include "scheme.h"

#include "rev-version.h"

#if defined __APPLE__
# define REV_PLATFORM "macos"
# define REV_WINDOW_FEATURES "cocoa metal"
#elif defined _WIN32
# define REV_PLATFORM "windows"
# define REV_WINDOW_FEATURES "win32"
#elif defined CHEZ_GTK
# define REV_PLATFORM "linux"
# define REV_WINDOW_FEATURES "gtk"
#else
# define REV_PLATFORM "linux"
# define REV_WINDOW_FEATURES ""
#endif

#ifdef CHEZ_TREESITTER
# define REV_FEATURES REV_WINDOW_FEATURES " tree-sitter"
#else
# define REV_FEATURES REV_WINDOW_FEATURES
#endif

static const char *
build_info ()
{
  return "(\"" REV_VERSION "\" \"" REV_REVISION "\" " REV_API " " REV_PLATFORM
         " \"" VERSION "\" \"" MACHINE_TYPE "\" (tty " REV_FEATURES "))";
}

static void
print_version (std::string_view format)
{
  if (format == "--json")
    std::cout << "{\"version\":\"" REV_VERSION "\",\"full\":\"" REV_FULL
                 "\",\"base\":\"" REV_BASE "\",\"revision\":\"" REV_REVISION
                 "\",\"api\":" REV_API ",\"build\":" REV_BUILD ",\"macBuild\":\"" REV_MAC_BUILD
                 "\",\"platform\":\"" REV_PLATFORM "\",\"machine\":\"" MACHINE_TYPE
                 "\",\"chez\":\"" VERSION "\",\"features\":\"tty " REV_FEATURES "\"}\n";
  else
    {
      std::cout << "Rev Emacs " REV_FULL "\n";
      if (format == "--verbose")
        std::cout << "Revision: " REV_REVISION "\nBuild: " REV_BUILD "\nPlatform: " REV_PLATFORM
                     " (" MACHINE_TYPE ")\nFeatures: tty " REV_FEATURES "\nChez Scheme: " VERSION
                     "\nScheme API: " REV_API "\nDerived from GNU Emacs 31 development tree\n";
    }
}

namespace fs = std::filesystem;

static bool restart_allowed, restart_requested;

static int
request_restart (int commit)
{
  if (!restart_allowed) return 0;
  if (commit) restart_requested = true;
  return 1;
}

#ifdef _WIN32
// With the embedded detached policy Explorer starts us without a console.
// Older Windows releases can still give us a private one. Detach only in
// that case, keeping a caller's terminal and redirected handles intact.
static bool
gui_without_terminal ()
{
  if (!GetConsoleCP ()) return true;
  DWORD processes[2];
  if (GetConsoleProcessList (processes, 2) != 1 || processes[0] != GetCurrentProcessId ())
    return false;
  auto redirect = [] (DWORD stream, FILE *file, const wchar_t *mode) {
    DWORD flags;
    if (GetConsoleMode (GetStdHandle (stream), &flags))
      {
        FILE *replacement;
        _wfreopen_s (&replacement, L"NUL", mode, file);
      }
  };
  redirect (STD_INPUT_HANDLE, stdin, L"r");
  redirect (STD_OUTPUT_HANDLE, stdout, L"w");
  redirect (STD_ERROR_HANDLE, stderr, L"w");
  return FreeConsole ();
}

static void
bind_console_stream (DWORD stream, int fd, const wchar_t *device, DWORD access)
{
  DWORD mode;
  // AllocConsole updates the Win32 handles after the CRT has already
  // initialized the descriptors that Chez uses for terminal output.
  HANDLE current = GetStdHandle (stream);
  if (GetConsoleMode (current, &mode) && current == reinterpret_cast<HANDLE> (_get_osfhandle (fd)))
    return;
  rev::win::Handle console (CreateFileW (device, access, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                        nullptr, OPEN_EXISTING, 0, nullptr));
  if (!console) throw std::runtime_error ("No Windows console is attached. Use a terminal or --batch.");
  int replacement = _open_osfhandle (reinterpret_cast<intptr_t> (console.value), _O_BINARY);
  if (replacement < 0) throw std::runtime_error ("Cannot open the Windows console stream");
  console.release ();
  if (replacement != fd)
    {
      int result = _dup2 (replacement, fd);
      _close (replacement);
      if (result) throw std::runtime_error ("Cannot bind the Windows console stream");
    }
  if (!SetStdHandle (stream, reinterpret_cast<HANDLE> (_get_osfhandle (fd))))
    throw std::runtime_error ("Cannot set the Windows console handle");
}

static UINT initial_codepage;
static void restore_codepage () { if (initial_codepage) SetConsoleOutputCP (initial_codepage); }
#endif

#ifndef _WIN32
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
#endif

static fs::path
input_path (const char *s)
{
#ifdef _WIN32
  return rev::win::wide (s);
#else
  return s;
#endif
}

static std::string
path_string (const fs::path &path)
{
#ifdef _WIN32
  return rev::win::utf8 (path.native ());
#else
  return path.native ();
#endif
}

static void
set_env (const char *name, const char *value)
{
#ifdef _WIN32
  auto key = rev::win::wide (name);
  auto text = value ? rev::win::wide (value) : std::wstring {};
  if (!SetEnvironmentVariableW (key.c_str (), value ? text.c_str () : nullptr)
      && (value || GetLastError () != ERROR_ENVVAR_NOT_FOUND))
    throw std::runtime_error (std::string ("Cannot set ") + name);
#else
  if (value) setenv (name, value, 1);
  else unsetenv (name);
#endif
}

static fs::path
executable (const char *argv0)
{
#ifdef _WIN32
  std::wstring path (32768, L'\0');
  auto size = GetModuleFileNameW (nullptr, path.data (), DWORD (path.size ()));
  if (!size || size == path.size ())
    throw std::runtime_error ("Cannot locate the Rev Emacs executable");
  path.resize (size);
  return fs::canonical (path);
#elif defined __APPLE__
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

#ifndef _WIN32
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
      auto start = reply.size ();
      reply.append (buf, static_cast<size_t> (n));
      if (auto nl = reply.find ('\n', start); nl != std::string::npos)
        {
          reply.resize (nl + 1);
          break;
        }
    }
  if (reply.empty ())
    throw std::runtime_error ("Editor closed RPC connection without replying");
  if (reply.back () != '\n')
    throw std::runtime_error ("Editor closed RPC connection during reply");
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
#endif

static void
usage (std::ostream &out)
{
  out <<
         "Usage: revemacs [-nw | --gui | --batch] [-Q | --scheme-init=FILE] [--recover] [--] [FILE ...]\n"
#ifndef _WIN32
         "       revemacs [-nw | --gui] [--server[=NAME] | --daemon[=NAME] | --fg-daemon[=NAME]]\n"
         "       revemacs --attach [--socket=NAME | --transport=CMD]\n"
         "       revemacs --rpc [--socket=NAME] METHOD [JSON-PARAMS]\n"
         "       revemacs --rpc-stdio [--socket=NAME]\n"
#endif
         "       revemacs --script FILE [ARG ...]\n"
         "  -nw, --tty, --no-window-system  edit in the current terminal\n"
#ifdef _WIN32
         "  --gui        open a native Windows window (default)\n"
#elif defined __APPLE__
         "  --gui        open a Cocoa window (default)\n"
#elif defined CHEZ_GTK
         "  --gui        open a GTK window (default when a display is available)\n"
#else
         "  This build has no window system. The default is terminal editing.\n"
#endif
         "  --version [--verbose | --json]  show build information\n"
         "  --batch      read line-oriented Scheme editor commands from stdin\n"
         "  --mcp        run the MCP JSON-RPC 2.0 server on stdio\n"
#ifndef _WIN32
         "  --attach     attach a thin TTY client to a running editor over rev-emacs/1\n"
         "  --rpc        send one JSON-RPC 2.0 request to a running editor\n"
         "  --rpc-stdio  bridge JSON-RPC 2.0 lines between stdio and a running editor\n"
#endif
         "  -Q           use the bundled profile only\n"
         "  --recover    reopen matching drafts\n";
}

static int
run_editor (int argc, const char **argv)
try
  {
#ifndef _WIN32
    const auto startup_directory = fs::current_path ();
#endif
    const auto exe = executable (argv[0]);
    auto dir = exe.parent_path ();
#ifdef __APPLE__
    const bool bundle = dir.filename () == "MacOS" && dir.parent_path ().filename () == "Contents";
#else
    const bool bundle = false;
#endif
    auto root = bundle ? dir.parent_path () / "Resources" : dir / "share" / "chez-emacs";
    if (!bundle && dir.filename () == "bin" && !fs::is_directory (root))
      root = dir.parent_path () / "share" / "chez-emacs";
    std::string mode;
    std::string_view display;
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
            print_version (i + 1 < argc ? argv[i + 1] : "");
            return 0;
          }
        if (opt == "-h" || opt == "--help")
          { usage (std::cout); return 0; }
        if (opt == "--script" && i + 1 < argc)
          { script = fs::absolute (input_path (argv[++i])); ++i; break; }
        if (opt == "-nw" || opt == "--tty" || opt == "--no-window-system") display = "tty";
        else if (opt == "--gui") display = "gui";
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
    set_env ("REV_EMACS_START_SERVER", nullptr);
    set_env ("REV_EMACS_DAEMON", nullptr);
#ifdef _WIN32
    if (server || notify >= 0 || rpc_stdio || rpc_oneshot || mode == "attach" || !transport_cmd.empty ())
      throw std::runtime_error ("Editor sockets, daemon mode and attach are currently unavailable on Windows");
    if (!GetEnvironmentVariableW (L"HOME", nullptr, 0))
      {
        DWORD n = GetEnvironmentVariableW (L"USERPROFILE", nullptr, 0);
        std::wstring home (n, L'\0');
        if (n && GetEnvironmentVariableW (L"USERPROFILE", home.data (), n) == n - 1)
          SetEnvironmentVariableW (L"HOME", home.c_str ());
      }
#else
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
    if (server) set_env ("REV_EMACS_START_SERVER", server_name.c_str ());
#endif
    // Select a window system only for an interactive session. Never open
    // a display when running a script, serving stdio or starting a TTY daemon.
    if (script.empty () && mode.empty ())
      {
        if (display == "tty" || (display.empty () && daemon))
          mode = "tty";
#if defined _WIN32 || defined __APPLE__
        else mode = "gui";
#else
# ifdef CHEZ_GTK
        else if (cf_gtk_init ((root.parent_path () / "icons").c_str ())) mode = "gui";
# endif
        else if (display == "gui")
          {
# ifdef CHEZ_GTK
            std::cerr << "Cannot open a GTK display. Use -nw to edit in a terminal.\n";
# else
            std::cerr << "This build has no GUI support. Use -nw or rebuild with GTK 3.\n";
# endif
            return 2;
          }
        else mode = "tty";
#endif
      }
#ifndef _WIN32
    if (daemon)
      {
        set_env ("REV_EMACS_DAEMON", mode.c_str ());
        if (mode == "tty") cf_tty_detached (1);
      }
    restart_allowed = !daemon && script.empty () && (mode == "gui" || mode == "tty");
#endif
#ifdef __APPLE__
    const bool gui_session = script.empty () && mode == "gui";
#endif
    if (script.empty ())
      {
        if (recover && (mode == "native" || mode == "mcp" || mode == "attach"))
          { std::cerr << "Recovery requires an interactive editor\n"; return 2; }
#ifdef _WIN32
        if (mode == "tty")
          {
            // Shell and ConPTY launches already have their own console.
            // A desktop shortcut with -nw explicitly asks for one.
            if (!GetConsoleCP () && !AllocConsole ())
              throw std::runtime_error ("Cannot open a Windows console for -nw");
            // A child attached to ConPTY may still inherit redirected
            // standard handles. Bind its actual console before Chez boots.
            bind_console_stream (STD_INPUT_HANDLE, 0, L"CONIN$", GENERIC_READ | GENERIC_WRITE);
            bind_console_stream (STD_OUTPUT_HANDLE, 1, L"CONOUT$", GENERIC_READ | GENERIC_WRITE);
          }
        else if (mode == "gui" && gui_without_terminal () && argc == 1)
          {
            // Double-clicking the executable should not create a workspace
            // in its installation directory. Preserve all relative file arguments.
            if (auto home = _wgetenv (L"USERPROFILE"); home && fs::is_directory (home))
              fs::current_path (home);
          }
#endif
        if (profile)
          set_env ("CHEZ_EDITOR_PROFILE", *profile ? profile : path_string (root / "init.scm").c_str ());
        // Finder can start an untitled workspace in the filesystem root.
        if (bundle && mode == "gui" && i == argc && fs::current_path () == "/")
          if (const char *home = std::getenv ("HOME"); home && fs::is_directory (home))
            fs::current_path (home);
        set_env ("EMACS_CHEZ", path_string (exe).c_str ());
        script = root / (mode + ".scm");
#if defined _WIN32 || defined CHEZ_GTK
        if (mode == "gui") script = root / "desktop-gui.scm";
#endif
        if (mode == "tty" || mode == "gui")
          {
            // Compiled front ends refer to the bindings in editor.fasl.
            // Keep a locally edited entry script usable without rebuilding.
            const auto library = root / "editor.fasl";
            auto compiled = script;
            compiled.replace_extension (".fasl");
            if (fs::is_regular_file (compiled) && fs::is_regular_file (library)
                && fs::is_regular_file (script)
                && fs::last_write_time (compiled) >= fs::last_write_time (script)
                && fs::last_write_time (compiled) >= fs::last_write_time (library))
              script = compiled;
          }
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
#ifdef _WIN32
    initial_codepage = GetConsoleOutputCP ();
    if (initial_codepage) std::atexit (restore_codepage);
#endif
    Sscheme_init (nullptr);
    Sregister_boot_file (path_string (petite).c_str ());
    Sregister_boot_file (path_string (boot).c_str ());
    Sbuild_heap (path_string (exe).c_str (), nullptr);
    Sforeign_symbol ("rev_build_info", reinterpret_cast<void *> (build_info));
    Sforeign_symbol ("rev_request_restart", reinterpret_cast<void *> (request_restart));
    const int result = Sscheme_script (path_string (script).c_str (), int (args.size ()), args.data ());
    Sscheme_deinit ();
#ifndef _WIN32
    if (!result && restart_requested)
      {
        // Resolve relative startup arguments from the original directory.
        // Scheme has already closed the editor and restored the terminal.
        fs::current_path (startup_directory);
        std::vector<char *> original {const_cast<char *> (exe.c_str ())};
        for (int j = 1; j < argc; ++j) original.push_back (const_cast<char *> (argv[j]));
        original.push_back (nullptr);
        execv (exe.c_str (), original.data ());
        throw std::runtime_error ("Cannot restart the editor");
      }
#endif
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

#ifdef _WIN32
int
wmain (int argc, wchar_t **argv)
try
{
  std::vector<std::string> storage;
  storage.reserve (argc);
  for (int i = 0; i < argc; ++i) storage.push_back (rev::win::utf8 (argv[i]));
  std::vector<const char *> args;
  args.reserve (argc);
  for (const auto &arg : storage) args.push_back (arg.c_str ());
  return run_editor (argc, args.data ());
}
catch (const std::exception &e)
{
  std::cerr << "revemacs: " << e.what () << '\n';
  return 1;
}
#else
int
main (int argc, const char **argv)
{
  return run_editor (argc, argv);
}
#endif
