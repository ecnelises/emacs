// SPDX-License-Identifier: GPL-3.0-or-later
// Only this test module substitutes Win32 calls. Use real sibling files
// and the editor's normal save entry points, including staged batches.
#include <windows.h>
#include <string>

namespace {
std::string fault;

BOOL fail (DWORD error)
{
  fault.clear ();
  SetLastError (error);
  return FALSE;
}

BOOL test_write (HANDLE file, const void *data, DWORD count, DWORD *written, OVERLAPPED *overlap)
{
  if (fault == "quota") return fail (ERROR_DISK_QUOTA_EXCEEDED);
  if (fault == "partial" && count > 1)
    {
      fault = "quota";
      count /= 2;
    }
  if (fault == "zero")
    {
      fault.clear ();
      *written = 0;
      SetLastError (ERROR_DISK_FULL); // Stale on a successful call.
      return TRUE;
    }
  return WriteFile (file, data, count, written, overlap);
}

BOOL test_flush (HANDLE file)
{
  if (fault == "flush") return fail (ERROR_DISK_FULL);
  if (fault == "truncate")
    {
      fault.clear ();
      LARGE_INTEGER start {};
      if (!SetFilePointerEx (file, start, nullptr, FILE_BEGIN) || !SetEndOfFile (file)) return FALSE;
    }
  return FlushFileBuffers (file);
}

BOOL test_replace (LPCWSTR dst, LPCWSTR src, LPCWSTR backup, DWORD flags, LPVOID p, LPVOID q)
{
  if (fault == "replace") return fail (ERROR_DISK_RESOURCES_EXHAUSTED);
  return ReplaceFileW (dst, src, backup, flags, p, q);
}

BOOL test_move (LPCWSTR src, LPCWSTR dst, DWORD flags)
{
  if (fault == "move") return fail (ERROR_HANDLE_DISK_FULL);
  return MoveFileExW (src, dst, flags);
}
}

extern "C" void cf_test_save_fault (const char *name) { fault = name; }

#define WriteFile test_write
#define FlushFileBuffers test_flush
#define ReplaceFileW test_replace
#define MoveFileExW test_move
#include "chez-win-files.cpp"
