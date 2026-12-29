// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "chez-win.h"
#include <rpc.h>
#include <algorithm>
#include <cstddef>
#include <memory>
#include <vector>

namespace rev::win {
inline std::wstring
quote_argument (std::wstring_view s)
{
  std::wstring out (1, L'"');
  size_t slashes = 0;
  for (auto c : s)
    {
      if (c == L'\\') { ++slashes; continue; }
      out.append (c == L'"' ? 2 * slashes + 1 : slashes, L'\\');
      slashes = 0;
      out += c;
    }
  out.append (2 * slashes, L'\\');
  out += L'"';
  return out;
}

inline std::wstring
command_line (const char *const *args)
{
  std::wstring line;
  for (; *args; ++args)
    {
      if (!line.empty ()) line += L' ';
      line += quote_argument (wide (*args));
    }
  return line;
}

inline std::vector<const char *>
parse_argv (const char *bytes, size_t n)
{
  if (!bytes || !n || bytes[n - 1] || !*bytes) return {};
  std::vector<const char *> result;
  for (size_t i = 0; i < n; ++i)
    if (!i || !bytes[i - 1]) result.push_back (bytes + i);
  result.push_back (nullptr);
  return result;
}

// The child reads a blocking pipe. The editor writes as much as fits
// without tying up an editor event loop when the child stops reading.
inline bool
input_pipe (Handle &reader, Handle &writer)
{
  UUID id;
  auto status = UuidCreate (&id);
  if (status != RPC_S_OK && status != RPC_S_UUID_LOCAL_ONLY) return false;
  RPC_WSTR raw;
  if (UuidToStringW (&id, &raw) != RPC_S_OK) return false;
  auto cleanup = [](RPC_WSTR s) { RpcStringFreeW (&s); };
  std::unique_ptr<unsigned short, decltype (cleanup)> uuid (raw, cleanup);
  std::wstring name = L"\\\\.\\pipe\\revemacs-" + std::wstring (reinterpret_cast<wchar_t *> (raw));
  SECURITY_ATTRIBUTES inherit {sizeof inherit, nullptr, TRUE};
  reader.reset (CreateNamedPipeW (name.c_str (), PIPE_ACCESS_INBOUND | FILE_FLAG_FIRST_PIPE_INSTANCE,
                                  PIPE_TYPE_BYTE | PIPE_REJECT_REMOTE_CLIENTS, 1, 65536, 65536, 0, &inherit));
  if (!reader) return false;
  writer.reset (CreateFileW (name.c_str (), GENERIC_WRITE | FILE_WRITE_ATTRIBUTES, 0, nullptr,
                             OPEN_EXISTING, 0, nullptr));
  DWORD nonblocking = PIPE_NOWAIT;
  return writer && SetNamedPipeHandleState (writer.value, &nonblocking, nullptr, nullptr);
}

inline bool
output_pipe (Handle &reader, Handle &writer, DWORD capacity = 0)
{
  SECURITY_ATTRIBUTES inherit {sizeof inherit, nullptr, TRUE};
  HANDLE read, write;
  if (!CreatePipe (&read, &write, &inherit, capacity)) return false;
  reader.reset (read);
  writer.reset (write);
  return SetHandleInformation (read, HANDLE_FLAG_INHERIT, 0);
}

inline int
read_available (HANDLE pipe, void *buffer, DWORD capacity)
{
  DWORD available, got;
  if (!PeekNamedPipe (pipe, nullptr, 0, nullptr, &available, nullptr)) return -1;
  if (!available) return 0;
  return ReadFile (pipe, buffer, std::min (available, capacity), &got, nullptr) ? int (got) : -1;
}

inline int
write_available (HANDLE pipe, const char *data, size_t n)
{
  DWORD written;
  if (WriteFile (pipe, data, DWORD (std::min (n, size_t (65536))), &written, nullptr))
    return int (written);
  return GetLastError () == ERROR_NO_DATA ? 0 : -1;
}

struct Attributes
{
  std::vector<std::byte> storage;
  LPPROC_THREAD_ATTRIBUTE_LIST list = nullptr;
  Attributes ()
  {
    SIZE_T size = 0;
    InitializeProcThreadAttributeList (nullptr, 1, 0, &size);
    storage.resize (size);
    auto ptr = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST> (storage.data ());
    if (size && InitializeProcThreadAttributeList (ptr, 1, 0, &size)) list = ptr;
  }
  Attributes (const Attributes &) = delete;
  Attributes &operator= (const Attributes &) = delete;
  ~Attributes () { if (list) DeleteProcThreadAttributeList (list); }
  bool set (DWORD_PTR key, void *value, size_t size)
  {
    return list && UpdateProcThreadAttribute (list, 0, key, value, size, nullptr, nullptr);
  }
};

struct Process
{
  Handle process, job;
  ~Process () { stop (); }
  void stop ()
  {
    job.reset ();
    process.reset ();
  }
  bool start (const std::wstring &program, std::wstring line, const char *dir,
              STARTUPINFOEXW &startup, bool inherit, DWORD flags)
  {
    if (program.empty () || line.empty () || !startup.lpAttributeList) return false;
    auto directory = dir ? wide (dir) : std::wstring {};
    Handle group (CreateJobObjectW (nullptr, nullptr));
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limit {};
    limit.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!group || !SetInformationJobObject (group.value, JobObjectExtendedLimitInformation, &limit, sizeof limit))
      return false;
    PROCESS_INFORMATION child {};
    startup.StartupInfo.cb = sizeof startup;
    if (!CreateProcessW (program.c_str (), line.data (), nullptr, nullptr, inherit,
                         EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED | flags, nullptr,
                         dir ? directory.c_str () : nullptr, &startup.StartupInfo, &child))
      return false;
    Handle proc (child.hProcess), thread (child.hThread);
    if (!AssignProcessToJobObject (group.value, proc.value) || ResumeThread (thread.value) == DWORD (-1))
      {
        TerminateProcess (proc.value, 1);
        return false;
      }
    process = std::move (proc);
    job = std::move (group);
    return true;
  }
  bool exited () const { return !process || WaitForSingleObject (process.value, 0) == WAIT_OBJECT_0; }
};
}
