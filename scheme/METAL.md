# Metal in Chez Emacs

Use **M-x metal-mode** to switch all editing panes between AppKit and
Metal. **M-x renderer-status** reports the active pane after the next
redraw. The same commands are on the View menu. A new split inherits
the current renderer. Changing the renderer keeps the text system,
selection, folding, undo history and temporary attributes in place.

To keep a preference, put these forms in a trusted Scheme profile before
the profile is served. Reload with C-c , R.

```scheme
(import (cf extensions))
(set-default! 'cocoa-renderer 'metal)
```

| Setting | Effect |
| --- | --- |
| `'auto` | Use the startup environment. The default with no setting is AppKit. |
| `'appkit` | Use standard NSTextView drawing. |
| `'metal` | Enable the Metal presenter. |
| `'verify` | Read each completed GPU frame back and compare it to the reference. This has extra cost. |

An environment variable also works with the bundled profile.

```sh
EMACS_COCOA_METAL=1 out/daily/emacs -Q --gui
EMACS_COCOA_METAL=verify out/daily/emacs -Q --gui
```

## What reaches Metal

TextKit still owns layout, hit testing, input and selection. The same
layout manager paints visible text to a bounded BGRA IOSurface and
captures shaped glyphs with their fallback fonts. 1/256-pixel horizontal
positions and immutable scene commands go to the existing Metal render
queue. It checks the atlas and opaque fills against actual reference
pixels, verifies reusable scroll rows and copies all unclaimed pixels.
A run with a decoration, overlap or unsupported transform can therefore
use the bitmap. A zero atlas count on a short document is possible.

The view tracks changed regions in the coordinate space of the bitmap.
Partial paints repair stale tiles from the latest surface. A scroll
currently repaints the viewport on the CPU before testing the proposed
GPU copy. This is a hybrid renderer. TextKit shaping and reference
rasterization remain measurable CPU costs. Minibuffer, rulers, terminal
and Workbench pages keep their existing AppKit drawing.

Metal is opt-in. Live resize, marked input, unsupported backing scales or
a missing device use native drawing. A failed command falls back to
the latest reference image. Toggle the renderer off to return to AppKit.
Each backing size, scale or renderer change starts fresh pane counters.
The repair error count is cumulative across presenters in the process.

## Verification

On a Mac with a Metal device and a window server, configure the daily
preset and run these targets. The first briefly shows a test window.
The second drives the embedded editor with AppKit keyboard events and
asserts that the active text pane actually completed verified GPU frames.

```sh
cmake --preset daily
cmake --build out/daily --target check-chez-metal
cmake --build out/daily --target check-emacs-metal
```

The first target exercises scene recording, monochrome and color glyph
atlases, clipping and patterned fills, scrolling through CJK and emoji,
selection replacement, partial repaint, marked input, viewport resize
and switching renderers while preserving the layout manager.

The status command computes nearest-rank P95 over up to 128 recent
samples per stage. Preparation measures main-thread drawing and scene
handoff up to the offer. GPU time comes from command-buffer timestamps.
Only positive Metal presentation feedback gives a display time measured
from the offer. These measurements exclude keyboard dispatch. The GPU
and preparation times alone cannot establish frame rate or input latency.

### Local Release run, 2026-12-21

With 2× backing scale, the mixed-text verification fixture at 670 × 385
points checked 58 completed frames, replayed 1,681 atlas glyphs, reused
38,776,920 scrolling pixels and reported zero repair errors. The separate
normal-mode scroll at 542 × 271 points recorded 40 offers including the
first draw. Preparation P95 was 2.926 ms and GPU execution P95 was
0.063 ms. The display was asleep and supplied no positive presentation
timestamps. Repeat on an awake display before drawing conclusions about
visible latency. The two viewport workloads differ and should not be
compared as a measure of verification overhead.
