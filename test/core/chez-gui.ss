;; SPDX-License-Identifier: GPL-3.0-or-later
(import (chezscheme))
(load-shared-object (cadr (command-line)))
((foreign-procedure "cf_gui_test" (string) void) (car (last-pair (command-line))))
(parameterize ((command-line (reverse (cdr (reverse (cddr (command-line)))))))
  (load (car (command-line))))
