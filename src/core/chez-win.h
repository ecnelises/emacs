// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include <windows.h>
#include <climits>
#include <string>
#include <string_view>
#include <stdexcept>
#include <utility>

namespace rev::win {
struct Handle
{
  HANDLE value = nullptr;
  Handle () = default;
  explicit Handle (HANDLE handle) : value (handle) {}
  Handle (const Handle &) = delete;
  Handle &operator= (const Handle &) = delete;
  Handle (Handle &&other) noexcept : value (std::exchange (other.value, nullptr)) {}
  Handle &operator= (Handle &&other) noexcept
  {
    reset (std::exchange (other.value, nullptr));
    return *this;
  }
  ~Handle () { reset (); }
  explicit operator bool () const { return value && value != INVALID_HANDLE_VALUE; }
  void reset (HANDLE handle = nullptr)
  {
    if (*this) CloseHandle (value);
    value = handle;
  }
  HANDLE release () { return std::exchange (value, nullptr); }
};

inline std::wstring
wide (std::string_view s)
{
  if (s.empty ()) return {};
  int n = s.size () <= INT_MAX
    ? MultiByteToWideChar (CP_UTF8, MB_ERR_INVALID_CHARS, s.data (), int (s.size ()), nullptr, 0)
    : 0;
  if (!n) throw std::runtime_error ("Invalid UTF-8");
  std::wstring out (n, L'\0');
  if (!MultiByteToWideChar (CP_UTF8, MB_ERR_INVALID_CHARS, s.data (), int (s.size ()), out.data (), n))
    throw std::runtime_error ("Invalid UTF-8");
  return out;
}

inline std::string
utf8 (std::wstring_view s)
{
  if (s.empty ()) return {};
  int n = s.size () <= INT_MAX
    ? WideCharToMultiByte (CP_UTF8, WC_ERR_INVALID_CHARS, s.data (), int (s.size ()), nullptr, 0, nullptr, nullptr)
    : 0;
  if (!n) throw std::runtime_error ("Invalid UTF-16");
  std::string out (n, '\0');
  if (!WideCharToMultiByte (CP_UTF8, WC_ERR_INVALID_CHARS, s.data (), int (s.size ()), out.data (), n, nullptr, nullptr))
    throw std::runtime_error ("Invalid UTF-16");
  return out;
}

inline bool
write_all (HANDLE handle, const char *data, size_t length)
{
  while (length)
    {
      DWORD written = 0;
      DWORD count = length < 65536 ? DWORD (length) : 65536;
      if (!WriteFile (handle, data, count, &written, nullptr)) return false;
      if (!written)
        {
          SetLastError (ERROR_WRITE_FAULT);
          return false;
        }
      data += written;
      length -= written;
    }
  return true;
}
}
