/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_NEWLINE_H
#define EMACS_CORE_NEWLINE_H

#include <stddef.h>

struct emacs_line_scan
{
  size_t consumed;
  size_t found;
};

#ifdef __cplusplus
extern "C"
#endif
/* Scan a borrowed contiguous byte range through the LIMITth LF or its
   end.  Consume nothing for a zero limit.  No pointers escape the call.  */
struct emacs_line_scan emacs_scan_lines (const unsigned char *data,
                                        size_t length, size_t limit);

#endif
