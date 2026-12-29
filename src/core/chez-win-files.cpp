// SPDX-License-Identifier: GPL-3.0-or-later
#include "chez-win.h"
#include "blake3.h"
#include <aclapi.h>
#include <bcrypt.h>
#include <sddl.h>
#include <rpc.h>
#include <fcntl.h>
#include <io.h>
#include <zlib.h>
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <map>
#include <memory>
#include <vector>

namespace fs = std::filesystem;
using rev::win::Handle;
using rev::win::wide;

namespace {
constexpr DWORD shared = FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE;
constexpr DWORD no_follow = FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT;

bool missing (DWORD code) { return code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND; }
int exclusive_result (BOOL ok)
{
  if (ok) return 1;
  auto code = GetLastError ();
  return code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS ? 0 : -1;
}

struct FileInfo
{
  FILE_BASIC_INFO basic {};
  BY_HANDLE_FILE_INFORMATION info {};

  bool read (const Handle &h)
  {
    return h && GetFileType (h.value) == FILE_TYPE_DISK
      && GetFileInformationByHandle (h.value, &info)
      && GetFileInformationByHandleEx (h.value, FileBasicInfo, &basic, sizeof basic);
  }
  int kind () const
  {
    if (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) return 3;
    return info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY ? 2 : 1;
  }
  uint64_t size () const { return (uint64_t (info.nFileSizeHigh) << 32) | info.nFileSizeLow; }
  std::array<uint64_t, 7> stamp () const
  {
    // Split Windows FILETIME ticks into seconds and nanoseconds for the
    // Scheme consumers that display stamps as Unix timestamps.
    constexpr int64_t origin = 116444736000000000LL, second = 10000000;
    auto m = basic.LastWriteTime.QuadPart - origin;
    auto c = basic.ChangeTime.QuadPart - origin;
    return {info.dwVolumeSerialNumber, (uint64_t (info.nFileIndexHigh) << 32) | info.nFileIndexLow,
            size (), uint64_t (m / second), uint64_t (m % second * 100),
            uint64_t (c / second), uint64_t (c % second * 100)};
  }
  bool matches (const unsigned char *expected) const
  {
    auto actual = stamp ();
    return !std::memcmp (actual.data (), expected, sizeof actual);
  }
};

Handle
open_path (const fs::path &path, DWORD access = FILE_READ_ATTRIBUTES,
           DWORD share = shared, DWORD flags = no_follow)
{
  return Handle (CreateFileW (path.c_str (), access, share, nullptr, OPEN_EXISTING, flags, nullptr));
}

std::vector<unsigned char>
current_user ()
{
  HANDLE raw;
  if (!OpenProcessToken (GetCurrentProcess (), TOKEN_QUERY, &raw)) return {};
  Handle token (raw);
  DWORD n = 0;
  GetTokenInformation (token.value, TokenUser, nullptr, 0, &n);
  std::vector<unsigned char> user (n);
  if (!n || !GetTokenInformation (token.value, TokenUser, user.data (), n, &n)) return {};
  return user;
}

bool
owned (const Handle &file)
{
  auto user = current_user ();
  if (user.empty ()) return false;
  PSID owner;
  PSECURITY_DESCRIPTOR raw = nullptr;
  auto status = GetSecurityInfo (file.value, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
                                 &owner, nullptr, nullptr, nullptr, &raw);
  std::unique_ptr<void, decltype (&LocalFree)> descriptor (raw, LocalFree);
  return status == ERROR_SUCCESS && EqualSid (owner, reinterpret_cast<TOKEN_USER *> (user.data ())->User.Sid);
}

Handle
private_directory (const fs::path &path, PSID user)
{
  LPWSTR sid;
  if (!ConvertSidToStringSidW (user, &sid)) return {};
  std::unique_ptr<void, decltype (&LocalFree)> sid_storage (sid, LocalFree);
  auto sddl = std::wstring (L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;") + sid + L")";
  PSECURITY_DESCRIPTOR raw = nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW (sddl.c_str (), SDDL_REVISION_1, &raw, nullptr))
    return {};
  std::unique_ptr<void, decltype (&LocalFree)> security (raw, LocalFree);
  SECURITY_ATTRIBUTES attrs {sizeof attrs, raw, FALSE};
  if (!CreateDirectoryW (path.c_str (), &attrs) && GetLastError () != ERROR_ALREADY_EXISTS)
    return {};
  auto dir = open_path (path, READ_CONTROL | FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE);
  FileInfo info;
  if (!info.read (dir) || info.kind () != 2) return {};
  PSID owner;
  PACL acl;
  raw = nullptr;
  auto status = GetSecurityInfo (dir.value, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                                 &owner, nullptr, &acl, nullptr, &raw);
  security.reset (raw);
  if (status != ERROR_SUCCESS || !acl || !EqualSid (owner, user)) return {};
  for (DWORD i = 0; i < acl->AceCount; ++i)
    {
      void *ace;
      if (!GetAce (acl, i, &ace)) return {};
      auto type = static_cast<ACE_HEADER *> (ace)->AceType;
      if (type == ACCESS_DENIED_ACE_TYPE) continue;
      if (type != ACCESS_ALLOWED_ACE_TYPE) return {};
      auto sid = &static_cast<ACCESS_ALLOWED_ACE *> (ace)->SidStart;
      if (!EqualSid (sid, user) && !IsWellKnownSid (sid, WinLocalSystemSid)
          && !IsWellKnownSid (sid, WinBuiltinAdministratorsSid))
        return {};
    }
  return dir;
}

struct DraftLock { Handle root, directory, file; };
std::map<int, DraftLock> locks;

struct Temporary
{
  fs::path path;
  Handle file;
  DWORD error = ERROR_GEN_FAILURE;
  explicit Temporary (const fs::path &destination)
  {
    UUID id;
    auto code = UuidCreate (&id);
    if (code != RPC_S_OK && code != RPC_S_UUID_LOCAL_ONLY) return;
    RPC_WSTR name;
    if (UuidToStringW (&id, &name) != RPC_S_OK) return;
    auto cleanup = [](RPC_WSTR n) { RpcStringFreeW (&n); };
    std::unique_ptr<unsigned short, decltype (cleanup)> uuid (name, cleanup);
    path = destination.parent_path () / (std::wstring (L".chez-") + reinterpret_cast<wchar_t *> (name));
    file.reset (CreateFileW (path.c_str (), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                             FILE_ATTRIBUTE_NORMAL, nullptr));
    if (!file)
      {
        error = GetLastError ();
        path.clear ();
      }
  }
  ~Temporary ()
  {
    file.reset ();
    if (!path.empty ()) DeleteFileW (path.c_str ());
  }
  bool flush ()
  {
    if (!FlushFileBuffers (file.value)) return false;
    return CloseHandle (file.release ()) != FALSE;
  }
  int move_to (const fs::path &destination)
  {
    BOOL moved = MoveFileExW (path.c_str (), destination.c_str (), MOVEFILE_WRITE_THROUGH);
    if (!moved) error = GetLastError ();
    int result = exclusive_result (moved);
    if (result == 1) path.clear ();
    return result;
  }
};

bool
same_bytes (HANDLE file, const char *data, size_t size)
{
  while (size)
    {
      char buf[8192];
      DWORD got, count = DWORD (std::min (size, sizeof buf));
      if (!ReadFile (file, buf, count, &got, nullptr) || got != count || std::memcmp (buf, data, got))
        return false;
      data += got;
      size -= got;
    }
  return true;
}

gzFile
gzip (HANDLE file, const char *mode, int access)
{
  HANDLE copy;
  auto process = GetCurrentProcess ();
  if (!DuplicateHandle (process, file, process, &copy, 0, FALSE, DUPLICATE_SAME_ACCESS)) return nullptr;
  Handle duplicate (copy);
  int fd = _open_osfhandle (reinterpret_cast<intptr_t> (copy), _O_BINARY | access);
  if (fd < 0) return nullptr;
  duplicate.release ();
  auto stream = gzdopen (fd, mode);
  if (!stream) _close (fd);
  return stream;
}

int
rename_handle (HANDLE source, const fs::path &destination)
{
  auto to = fs::absolute (destination).native ();
  size_t bytes = to.size () * sizeof (wchar_t);
  std::vector<unsigned char> data (sizeof (FILE_RENAME_INFO) + bytes);
  auto info = reinterpret_cast<FILE_RENAME_INFO *> (data.data ());
  info->FileNameLength = DWORD (bytes);
  std::memcpy (info->FileName, to.data (), bytes);
  return exclusive_result (SetFileInformationByHandle (source, FileRenameInfo, info, DWORD (data.size ())));
}
}

extern "C" {
int
cf_uuid_bytes (unsigned char *out) noexcept
{
  return BCryptGenRandom (nullptr, out, 16, BCRYPT_USE_SYSTEM_PREFERRED_RNG) == 0;
}

int
cf_file_key (const char *path, char *key) noexcept
try
{
  fs::path name (wide (path));
  auto parent = fs::canonical (name.has_parent_path () ? name.parent_path () : fs::path (L"."));
  auto filename = name.filename ().native ();
  auto dir = open_path (parent);
  FILE_CASE_SENSITIVE_INFO sensitivity {};
  if (!dir || !GetFileInformationByHandleEx (dir.value, FileCaseSensitiveInfo, &sensitivity,
                                             sizeof sensitivity) || !(sensitivity.Flags & 1))
    CharUpperBuffW (filename.data (), DWORD (filename.size ()));
  auto canonical = rev::win::utf8 ((parent / filename).native ());
  emacs_blake3_hex (reinterpret_cast<const unsigned char *> (canonical.data ()), canonical.size (), key);
  return 1;
}
catch (...) { return -1; }

int
cf_draft_lock (const char *root, const char *key) noexcept
try
{
  std::string_view slot (key);
  if (slot.empty () || slot.find_first_not_of ("abcdefghijklmnopqrstuvwxyz0123456789-_") != slot.npos)
    return -1;
  auto user = current_user ();
  if (user.empty ()) return -1;
  PSID sid = reinterpret_cast<TOKEN_USER *> (user.data ())->User.Sid;
  fs::path base (wide (root));
  auto base_handle = private_directory (base, sid);
  if (!base_handle) return -1;
  auto child = base / wide (slot);
  auto dir = private_directory (child, sid);
  if (!dir) return -1;
  Handle lock (CreateFileW ((child / L".lock").c_str (), GENERIC_WRITE, 0, nullptr, OPEN_ALWAYS,
                            FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (!lock) return GetLastError () == ERROR_SHARING_VIOLATION ? 0 : -1;
  FileInfo info;
  if (!info.read (lock) || info.kind () != 1 || info.info.nNumberOfLinks != 1) return -1;
  int id = 1;
  while (locks.contains (id)) ++id;
  locks.emplace (id, DraftLock {std::move (base_handle), std::move (dir), std::move (lock)});
  return id;
}
catch (...) { return -1; }

void cf_draft_unlock (int id) { locks.erase (id); }

int
cf_path_info (const char *path, unsigned char *out) noexcept
try
{
  // Project enumeration only needs the kind. Avoid opening a handle
  // and querying a version for every path returned by git ls-files.
  if (!out)
    {
      DWORD attributes = GetFileAttributesW (wide (path).c_str ());
      if (attributes == INVALID_FILE_ATTRIBUTES) return -1;
      if (attributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE)) return 0;
      return (attributes & FILE_ATTRIBUTE_DIRECTORY) ? 2 : 1;
    }
  auto file = open_path (wide (path));
  FileInfo info;
  if (!info.read (file)) return -1;
  auto kind = info.kind ();
  if (kind == 3) return 0;
  auto stamp = info.stamp ();
  std::memcpy (out, stamp.data () + 2, 3 * sizeof (uint64_t));
  return kind;
}
catch (...) { return -1; }

int
cf_file_stamp (const char *path, unsigned char *out) noexcept
try
{
  auto file = open_path (wide (path));
  if (!file) return missing (GetLastError ()) ? 0 : -1;
  FileInfo info;
  if (!info.read (file) || info.kind () != 1) return -1;
  auto stamp = info.stamp ();
  std::memcpy (out, stamp.data (), sizeof stamp);
  return 1;
}
catch (...) { return -1; }

int
cf_directory_info (const char *path, unsigned char *out) noexcept
try
{
  auto file = open_path (wide (path), FILE_READ_ATTRIBUTES | READ_CONTROL);
  FileInfo info;
  if (!info.read (file)) return -1;
  auto stamp = info.stamp ();
  std::memcpy (out, stamp.data (), sizeof stamp);
  unsigned mode = info.info.dwFileAttributes & FILE_ATTRIBUTE_READONLY ? 0444 : 0666;
  if (info.kind () == 2) mode |= 0111;
  uint64_t extra[] = {mode, info.info.nNumberOfLinks, owned (file)};
  std::memcpy (out + sizeof stamp, extra, sizeof extra);
  return info.kind ();
}
catch (...) { return -1; }

int
cf_file_alias (const char *path, const unsigned char *expected) noexcept
try
{
  auto file = open_path (wide (path), FILE_READ_ATTRIBUTES, shared, FILE_FLAG_BACKUP_SEMANTICS);
  FileInfo info;
  if (!info.read (file) || info.kind () != 1) return 0;
  auto actual = info.stamp ();
  return !std::memcmp (actual.data (), expected, 2 * sizeof (uint64_t));
}
catch (...) { return 0; }

int
cf_theme_read (const char *path, unsigned char *bytes, size_t capacity) noexcept
try
{
  auto file = open_path (wide (path), GENERIC_READ, FILE_SHARE_READ);
  if (!file) return missing (GetLastError ()) ? -1 : -2;
  FileInfo info;
  if (!info.read (file) || info.kind () != 1 || !owned (file) || info.info.nNumberOfLinks != 1
      || !info.size () || info.size () >= capacity || info.size () > INT_MAX) return -2;
  DWORD got;
  return ReadFile (file.value, bytes, DWORD (info.size ()), &got, nullptr) && got == info.size ()
    ? int (got) : -2;
}
catch (...) { return -2; }

int
cf_file_action (int op, const char *from, const char *to, const unsigned char *expected) noexcept
try
{
  fs::path destination (wide (to));
  if (op == 2) return exclusive_result (CreateDirectoryW (destination.c_str (), nullptr));
  if (op == 8) // Create or verify Dired's trash with a private Windows ACL.
    {
      auto user = current_user ();
      if (user.empty ()) return -1;
      auto sid = reinterpret_cast<TOKEN_USER *> (user.data ())->User.Sid;
      return private_directory (destination, sid) ? 1 : -1;
    }
  auto src = wide (from);
  DWORD access = GENERIC_READ | ((op == 1 || op == 7) ? DELETE : 0);
  auto source = open_path (src, access, FILE_SHARE_READ);
  FileInfo before;
  if (!before.read (source) || (before.kind () != 1 && !(op == 7 && before.kind () == 3))
      || !before.matches (expected)) return -2;
  if (op == 1 || op == 7)
    {
      if (!owned (source) || (op == 1 && before.info.nNumberOfLinks != 1)) return -3;
      return rename_handle (source.value, destination);
    }
  if (op == 5)
    return owned (source) ? exclusive_result (CreateHardLinkW (destination.c_str (), src.c_str (), nullptr)) : -3;
  if (op == 6)
    return exclusive_result (CreateSymbolicLinkW (destination.c_str (), src.c_str (), SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE));
  if (op != 0 && op != 3 && op != 4) return -1;
  Temporary temp (destination);
  if (!temp.file) return -1;
  std::unique_ptr<gzFile_s, decltype (&gzclose)> stream (nullptr, gzclose);
  if (op != 0)
    {
      stream.reset (op == 3 ? gzip (temp.file.value, "wb", _O_WRONLY) : gzip (source.value, "rb", _O_RDONLY));
      if (!stream) return -1;
      if (op == 4 && gzdirect (stream.get ())) return -4;
    }
  uint64_t left = before.size (), expanded = 0;
  while (left || op == 4)
    {
      char buf[65536];
      DWORD n;
      if (op == 4)
        {
          int read = gzread (stream.get (), buf, sizeof buf);
          if (!read && gzeof (stream.get ())) break;
          if (read <= 0 || (expanded += read) > 256 * 1024 * 1024) return -4;
          n = DWORD (read);
        }
      else
        {
          DWORD count = DWORD (std::min (left, uint64_t (sizeof buf)));
          if (!ReadFile (source.value, buf, count, &n, nullptr) || !n) return -2;
          left -= n;
        }
      if (op == 3 ? gzwrite (stream.get (), buf, n) != int (n)
                  : !rev::win::write_all (temp.file.value, buf, n)) return -1;
    }
  if (stream && gzclose (stream.release ()) != Z_OK) return -4;
  if (!temp.flush ()) return -1;
  return temp.move_to (destination);
}
catch (...) { return -1; }

int
cf_file_chmod (const char *path, int mode, const unsigned char *expected) noexcept
try
{
  if (mode != 0444 && mode != 0666) return -1;
  auto file = open_path (wide (path), FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES | READ_CONTROL, FILE_SHARE_READ);
  FileInfo info;
  if (!info.read (file) || info.kind () != 1 || !info.matches (expected)) return -2;
  if (info.info.nNumberOfLinks != 1 || !owned (file)) return -3;
  FILE_BASIC_INFO update {};
  update.FileAttributes = info.basic.FileAttributes & ~FILE_ATTRIBUTE_READONLY;
  if (mode == 0444) update.FileAttributes |= FILE_ATTRIBUTE_READONLY;
  if (!update.FileAttributes) update.FileAttributes = FILE_ATTRIBUTE_NORMAL;
  return SetFileInformationByHandle (file.value, FileBasicInfo, &update, sizeof update) ? 1 : -1;
}
catch (...) { return -1; }

intptr_t
cf_info_read (const char *path, unsigned char *out, size_t capacity) noexcept
try
{
  auto file = open_path (wide (path), GENERIC_READ, FILE_SHARE_READ);
  FileInfo info;
  if (!info.read (file) || info.kind () != 1 || info.size () > 16 * 1024 * 1024 || capacity > 16 * 1024 * 1024)
    return -1;
  auto stream = gzip (file.value, "rb", _O_RDONLY);
  if (!stream) return -1;
  int n = gzread (stream, out, unsigned (capacity));
  bool complete = gzeof (stream);
  if (gzclose (stream) != Z_OK || n < 0) return -1;
  return complete ? n : -2;
}
catch (...) { return -1; }
}

namespace {
struct PreparedSave
{
  fs::path path;
  Temporary temp;
  FileInfo before, staged;
  bool replace = false, ready = false;

  explicit PreparedSave (const char *destination) : path (wide (destination)), temp (path) {}

  bool stage_intact () const
  {
    auto file = open_path (temp.path);
    FileInfo now;
    return now.read (file) && now.kind () == 1 && now.info.nNumberOfLinks == 1
      && now.stamp () == staged.stamp ();
  }
  ~PreparedSave ()
  {
    if (ready && !temp.path.empty () && !stage_intact ()) temp.path.clear ();
  }

  static int write_error (DWORD code)
  {
    if (code == ERROR_DISK_FULL || code == ERROR_HANDLE_DISK_FULL
        || code == ERROR_DISK_QUOTA_EXCEEDED || code == ERROR_DISK_RESOURCES_EXHAUSTED)
      return -3;
    return code == ERROR_FILE_TOO_LARGE ? -4 : -1;
  }

  int prepare (int operation, const char *text, size_t len)
  {
    if (!temp.file) return write_error (temp.error);
    if (!rev::win::write_all (temp.file.value, text, len) || !temp.flush ())
      return write_error (GetLastError ());
    if (!staged.read (open_path (temp.path)) || staged.kind () != 1
        || staged.size () != len) return -1;
    ready = true;
    if (operation == 0 || operation == 2)
      {
        if (GetFileAttributesW (path.c_str ()) != INVALID_FILE_ATTRIBUTES) return 0;
        return missing (GetLastError ()) ? 1 : -1;
      }
    if (operation != 1) return -1;
    replace = true;
    auto source = open_path (path, GENERIC_READ | FILE_WRITE_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_DELETE);
    if (!before.read (source) || before.kind () != 1 || before.info.nNumberOfLinks != 1
        || before.info.dwFileAttributes & FILE_ATTRIBUTE_READONLY || !owned (source)) return -2;
    return 1;
  }

  bool current (const char *old, size_t old_len) const
  {
    if (!replace) return true;
    auto source = open_path (path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE);
    FileInfo now;
    return now.read (source) && now.kind () == 1 && now.info.nNumberOfLinks == 1
      && now.stamp () == before.stamp () && before.size () == old_len
      && same_bytes (source.value, old, old_len);
  }

  int publish (const char *old, size_t old_len)
  {
    if (!stage_intact ()) return 0;
    if (!replace)
      {
        int result = temp.move_to (path);
        return result < 0 ? write_error (temp.error) : result;
      }
    auto source = open_path (path, GENERIC_READ | FILE_WRITE_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_DELETE);
    FileInfo now;
    if (!now.read (source) || now.kind () != 1 || now.info.nNumberOfLinks != 1
        || now.stamp () != before.stamp () || before.size () != old_len
        || !same_bytes (source.value, old, old_len)) return 0;
    // ReplaceFile preserves the target's ACL and named streams.
    if (!ReplaceFileW (path.c_str (), temp.path.c_str (), nullptr, 0, nullptr, nullptr))
      return write_error (GetLastError ());
    temp.path.clear ();
    return 1;
  }
};
}

#include "chez-save.h"
