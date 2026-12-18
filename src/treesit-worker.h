/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_TREESIT_WORKER_H
#define EMACS_TREESIT_WORKER_H
#include <tree_sitter/api.h>
#include "core/snapshot.h"

#if TREE_SITTER_LANGUAGE_VERSION >= 15
#define EMACS_TREESIT_WORKER 1
#ifdef __cplusplus
extern "C" {
#endif
struct treesit_job;
/* All arguments are borrowed during launch only.  The parser owns the
   job until disposal.  Bounds are zero-based bytes in the full root.  */
struct treesit_job *treesit_launch (const TSParser *, const TSTree *,
                                    const struct emacs_rope *, intmax_t,
                                    size_t, size_t);
bool treesit_matches (const struct treesit_job *, intmax_t, size_t, size_t);
bool treesit_finished (const struct treesit_job *);
bool treesit_ready (const struct treesit_job *);
void treesit_cancel (struct treesit_job *);
TSTree *treesit_take (struct treesit_job *);
void treesit_dispose (struct treesit_job *);
#ifdef __cplusplus
}
#endif
#endif
#endif
