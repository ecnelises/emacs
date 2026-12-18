;;; cocoa-metal.el --- Shared Metal test counters -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

(require 'cl-lib)

(cl-defstruct (core-metal (:type list) (:constructor nil))
  ;; Order matches EmacsMetalPresenter.status.  The probe appends visibility.
  submitted completed busy pending coalesced checked failed offered
  presented skipped attached acknowledged reused copied full unchanged errors candidates runs glyphs
  replayed validated sample-bytes mixed-switches scroll-copies scroll-pixels
  backgrounds decorations cursors backdrop-pixels scroll-written scroll-requested color-glyphs
  compared-tiles band-tiles partial-repeats texture-creates texture-hits async-flushes wave-replays retained-tiles
  seed-bytes paint-tiles changed-tiles surface-tiles full-paints full-repairs spare-uses spare-ready visible)

(provide 'cocoa-metal)
;;; cocoa-metal.el ends here
