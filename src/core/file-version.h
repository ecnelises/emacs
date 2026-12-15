/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_FILE_VERSION_H
#define EMACS_CORE_FILE_VERSION_H

#include <stdio.h>
#include <sys/stat.h>

/* Shared by both file workers and the editor's final rename check.
   Include status-change time so restoring mtime does not hide a write.  */
enum { EMACS_FILE_VERSION_SIZE = 192 };

/* Shared with cf-emacs--file-codings.  */
enum { EMACS_FILE_LF = 0, EMACS_FILE_CRLF = 1, EMACS_FILE_CR = 2,
       EMACS_FILE_EOL_MASK = 3, EMACS_FILE_BOM = 4 };

static inline int
emacs_file_version (char *header, const struct stat *st)
{
#ifdef __APPLE__
  struct timespec m = st->st_mtimespec, c = st->st_ctimespec;
#else
  struct timespec m = st->st_mtim, c = st->st_ctim;
#endif
  int len = snprintf (header, EMACS_FILE_VERSION_SIZE,
                      "%lld %llu %lld %lld %ld %lld %ld\n",
                      (long long) st->st_size, (unsigned long long) st->st_ino,
                      (long long) st->st_dev, (long long) m.tv_sec, m.tv_nsec,
                      (long long) c.tv_sec, c.tv_nsec);
  return len > 0 && len < EMACS_FILE_VERSION_SIZE ? len : 0;
}
#endif
