// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <stdexcept>
#include <string>
#include <string_view>
#include <unistd.h>

namespace rev {
struct fd
{
  int value = -1;
  fd () = default;
  explicit fd (int n) : value (n) {}
  fd (const fd &) = delete;
  fd &operator= (const fd &) = delete;
  ~fd () { reset (); }
  void reset (int n = -1)
  {
    if (value != -1) close (value);
    value = n;
  }
};

inline sockaddr_un
endpoint (std::string name, bool create)
{
  const std::string dir = "/tmp/rev-emacs-" + std::to_string (geteuid ());
  if (name.empty ()) name = "server";
  if (name.starts_with (dir + "/")) name.erase (0, dir.size () + 1);
  if (name.empty () || name[0] == '.' || name.find_first_not_of (
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.") != std::string::npos)
    throw std::runtime_error ("Invalid local server name");
  sockaddr_un address {};
  address.sun_family = AF_UNIX;
  std::string path = dir + "/" + name;
  if (path.size () >= sizeof address.sun_path)
    throw std::runtime_error ("Server name is too long");
  if (create && mkdir (dir.c_str (), 0700) && errno != EEXIST)
    throw std::runtime_error ("Cannot create the socket directory");
  struct stat st {};
  if (lstat (dir.c_str (), &st) || !S_ISDIR (st.st_mode)
      || st.st_uid != geteuid () || (st.st_mode & 0077))
    throw std::runtime_error ("No private Rev Emacs socket directory");
  std::memcpy (address.sun_path, path.c_str (), path.size () + 1);
  return address;
}

inline bool
same_user (int socket)
{
#if defined(__linux__)
  struct ucred info {};
  socklen_t size = sizeof info;
  return !getsockopt (socket, SOL_SOCKET, SO_PEERCRED, &info, &size) && info.uid == geteuid ();
#else
  uid_t uid;
  gid_t gid;
  return !getpeereid (socket, &uid, &gid) && uid == geteuid ();
#endif
}

inline std::string
quote (std::string_view text)
{
  std::string encoded;
  if (text.starts_with ("-")) encoded = "&";
  for (char c : text)
    switch (c)
      {
      case ' ': encoded += "&_"; break;
      case '\n': encoded += "&n"; break;
      case '&': encoded += "&&"; break;
      default: encoded += c;
      }
  return encoded;
}
} // namespace rev
