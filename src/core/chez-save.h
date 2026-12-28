// SPDX-License-Identifier: GPL-3.0-or-later
// Included once by the platform file implementation after PreparedSave.
// Scheme owns batch ordering and recovery. The native side owns the
// sibling temporary and never keeps a pointer into the Scheme heap.
#pragma once
#include <climits>
#include <map>
#include <memory>

namespace {
thread_local std::map<int, std::unique_ptr<PreparedSave>> pending_saves;
thread_local int next_save_id = 1;
}

// Native save results are shared by both platforms and (cf files).
// 0 means a changed file, -1 another I/O failure, -2 an unsuitable
// target, -3 no disk space or quota, and -4 a file size limit.
extern "C" int
cf_file_save (const char *path, int operation, const char *old, size_t old_len,
              const char *text, size_t len) noexcept
try
{
  PreparedSave file (path);
  int status = file.prepare (operation, text, len);
  return status == 1 ? file.publish (old, old_len) : status;
}
catch (...) { return -1; }

// Return a positive one-use ID. Failed preparation has the same result
// codes as cf_file_save. Discard is idempotent, including after publish.
extern "C" int
cf_file_prepare (const char *path, int operation, const char *old, size_t old_len,
                 const char *text, size_t len) noexcept
try
{
  auto file = std::make_unique<PreparedSave> (path);
  int status = file->prepare (operation, text, len);
  if (status != 1) return status;
  if (!file->current (old, old_len)) return 0;
  int id = next_save_id;
  next_save_id = id == INT_MAX ? 1 : id + 1;
  return pending_saves.emplace (id, std::move (file)).second ? id : -1;
}
catch (...) { return -1; }

extern "C" int
cf_file_publish (int id, const char *old, size_t old_len) noexcept
try
{
  auto file = pending_saves.extract (id);
  return file.empty () ? -1 : file.mapped ()->publish (old, old_len);
}
catch (...) { return -1; }

extern "C" void
cf_file_discard (int id) noexcept
{
  pending_saves.erase (id);
}
