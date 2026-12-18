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
  seed-bytes paint-tiles changed-tiles surface-tiles full-paints full-repairs spare-uses spare-ready glyph-draws
  fill-batches style-slots style-reuses
  surface-rects surface-pixels drawable-pixels surface-blits surface-draws
  background-runs background-pixels background-scans visible)

(defun core-metal-report-glyphs (label before after)
  "Report completed scene work between BEFORE and AFTER."
  (when (and before after)
    (princ (format "%s glyphs candidates=%d runs=%d glyphs=%d color=%d backdrop=%d draws=%d errors=%d\n"
                   label
                   (- (core-metal-candidates after) (core-metal-candidates before))
                   (- (core-metal-runs after) (core-metal-runs before))
                   (- (core-metal-glyphs after) (core-metal-glyphs before))
                   (- (core-metal-color-glyphs after) (core-metal-color-glyphs before))
                   (- (core-metal-backdrop-pixels after) (core-metal-backdrop-pixels before))
                   (- (core-metal-glyph-draws after) (core-metal-glyph-draws before))
                   (- (core-metal-errors after) (core-metal-errors before)))
           'external-debugging-output)))

(defun core-metal-report-surface (label before after)
  "Report drawable pixels sourced from the current writer."
  (let ((rects (- (core-metal-surface-rects after) (core-metal-surface-rects before)))
        (pixels (- (core-metal-surface-pixels after) (core-metal-surface-pixels before)))
        (total (- (core-metal-drawable-pixels after) (core-metal-drawable-pixels before)))
        (blits (- (core-metal-surface-blits after) (core-metal-surface-blits before)))
        (draws (- (core-metal-surface-draws after) (core-metal-surface-draws before))))
    (princ (format "%s surface %d/%d pixels %d rectangles %d blits %d draws\n"
                   label pixels total rects blits draws)
           'external-debugging-output)
    (let ((runs (- (core-metal-background-runs after) (core-metal-background-runs before)))
          (filled (- (core-metal-background-pixels after) (core-metal-background-pixels before)))
          (scanned (- (core-metal-background-scans after) (core-metal-background-scans before))))
      (princ (format "%s background %d pixels %d runs %d scanned\n" label filled runs scanned)
             'external-debugging-output)
      (unless (and (<= 0 filled (- total pixels)) (<= 0 scanned total))
        (error "Invalid Metal background counters")))
    (unless (and (<= 0 pixels total) (<= 0 (+ blits draws) rects)
                 (eq (zerop rects) (zerop (+ blits draws))))
      (error "Invalid Metal surface counters"))))

(provide 'cocoa-metal)
;;; cocoa-metal.el ends here
