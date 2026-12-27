#include "rev-version.h"
// SPDX-License-Identifier: GPL-3.0-or-later
// File-only local client. GNU emacsclient can send the same file protocol
// to this server with -s /tmp/rev-emacs-UID/NAME.
#include "chez-socket.h"
#include <filesystem>
#include <iostream>
#include <cstdlib>
#include <termios.h>

namespace {
struct terminal_guard
{
  termios before {};
  bool restore = false;
  ~terminal_guard () { if (restore) tcsetattr (0, TCSANOW, &before); }
};
std::string
unquote (std::string_view text)
{
  std::string result;
  for (size_t i = 0; i < text.size (); ++i)
    if (text[i] != '&' || i + 1 == text.size ()) result += text[i];
    else
      {
        char c = text[++i];
        result += c == '_' ? ' ' : c == 'n' ? '\n' : c;
      }
  return result;
}

void
usage ()
{
  std::cout << "Usage: emacsclient [-s NAME] [-n] [-c | -t] [--] [+LINE[:COLUMN]] FILE ...\n"
               "       emacsclient [-s NAME] --ping | --shutdown\n"
               "  -c  open a frame    -t  attach to a terminal daemon\n"
               "  -n  return after opening the files, without waiting for C-x #\n";
}
}

int
main (int argc, char **argv)
try
  {
    const char *setting = std::getenv ("REV_EMACS_SOCKET_NAME");
    std::string name = setting ? setting : "";
    bool nowait = false, frame = false, tty = false, options = true;
    std::string files, action;
    for (int i = 1; i < argc; ++i)
      {
        std::string_view arg = argv[i];
        if (options && arg == "--") { options = false; continue; }
        if (options && (arg == "--help" || arg == "-h")) { usage (); return 0; }
        if (options && arg == "--version") { std::cout << "Rev Emacs client " REV_FULL "\n"; return 0; }
        if (options && (arg == "-s" || arg == "--socket-name") && i + 1 < argc) name = argv[++i];
        else if (options && arg.starts_with ("--socket-name=")) name = arg.substr (14);
        else if (options && (arg == "--no-wait" || arg == "-n")) nowait = true;
        else if (options && (arg == "--create-frame" || arg == "-c")) frame = true;
        else if (options && (arg == "--tty" || arg == "-t" || arg == "-nw")) tty = true;
        else if (options && (arg == "--ping" || arg == "--shutdown")) action = arg.substr (1);
        else if (options && arg.starts_with ("-"))
          throw std::runtime_error ("Unknown client option " + std::string (arg));
        else if (options && arg.starts_with ("+") && arg.size () > 1
                 && arg.find_first_not_of ("0123456789:", 1) == std::string_view::npos)
          files += "-position " + rev::quote (arg) + " ";
        else
          files += "-file " + rev::quote (std::filesystem::absolute (arg).string ()) + " ";
      }
    if ((tty && (nowait || frame)) || (!action.empty () && (tty || frame || !files.empty ()))
        || (files.empty () && action.empty () && !frame && !tty))
      { usage (); return 2; }
    auto addr = rev::endpoint (name, false);
    rev::fd channel (socket (AF_UNIX, SOCK_STREAM, 0));
    if (channel.value < 0 || connect (channel.value, reinterpret_cast<sockaddr *> (&addr), sizeof addr)
        || !rev::same_user (channel.value))
      throw std::runtime_error (std::string ("No Rev Emacs server at ") + addr.sun_path);
    std::string request;
    if (!action.empty ()) request = action;
    else
      {
        if (nowait) request += "-nowait ";
        if (frame) request += "-window-system ";
        if (tty) request += "-rev-terminal ";
        request += files;
      }
    request += '\n';
    if (request.size () > 262144) throw std::runtime_error ("Request too large");
    terminal_guard terminal;
    ssize_t sent = 0;
    if (tty)
      {
        if (!isatty (0) || !isatty (1)) throw std::runtime_error ("-t requires a terminal");
        // Recover the caller's terminal even if a daemon exits abruptly.
        if (tcgetattr (0, &terminal.before)) throw std::runtime_error ("Cannot read tty settings");
        terminal.restore = true;
        const char *device = ttyname (0);
        if (!device) throw std::runtime_error ("Cannot identify this terminal");
        rev::fd term ((fcntl (0, F_GETFL) & O_ACCMODE) == O_RDWR
                      ? fcntl (0, F_DUPFD_CLOEXEC, 3)
                      : open (device, O_RDWR | O_NOCTTY | O_CLOEXEC | O_NOFOLLOW));
        if (term.value < 0) throw std::runtime_error ("Cannot access this terminal");
        alignas (cmsghdr) char control[CMSG_SPACE (sizeof (int))] {};
        msghdr msg {};
        iovec iov {request.data (), request.size ()};
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;
        msg.msg_control = control;
        msg.msg_controllen = sizeof control;
        cmsghdr *header = CMSG_FIRSTHDR (&msg);
        header->cmsg_level = SOL_SOCKET;
        header->cmsg_type = SCM_RIGHTS;
        header->cmsg_len = CMSG_LEN (sizeof (int));
        std::memcpy (CMSG_DATA (header), &term.value, sizeof term.value);
        sent = sendmsg (channel.value, &msg, MSG_NOSIGNAL);
        if (sent < 0) throw std::runtime_error ("Cannot send terminal");
      }
    while (static_cast<size_t> (sent) < request.size ())
      {
        ssize_t n = send (channel.value, request.data () + sent, request.size () - sent, MSG_NOSIGNAL);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) throw std::runtime_error ("Cannot send request");
        sent += n;
      }
    std::string reply;
    while (reply.size () < 8192 && !reply.ends_with ('\n'))
      {
        char buf[2048];
        ssize_t n = read (channel.value, buf, sizeof buf);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) throw std::runtime_error ("Server disconnected");
        reply.append (buf, n);
      }
    if (reply.starts_with ("-error ")) throw std::runtime_error (unquote (reply.substr (7, reply.size () - 8)));
    if (!reply.starts_with ("-emacs-pid ")) throw std::runtime_error ("Invalid server reply");
    if (action == "-ping") std::cout << addr.sun_path << " pid " << reply.substr (11);
    return 0;
  }
catch (const std::exception &e)
  {
    std::cerr << "emacsclient: " << e.what () << '\n';
    return 1;
  }
