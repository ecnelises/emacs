# Metal in Rev Emacs

The Cocoa app uses direct Metal by default. Use `M-x renderer-status`
after the first redraw to inspect the current editor pane. Use
`M-x metal-mode` to switch the window between Metal and AppKit. The View
menu exposes both commands. Switching leaves the document, selection,
undo history, layout manager and fold state in place. New splits
inherit the current renderer.

To choose a persistent preference, put these forms in a trusted Scheme
profile before `profile-serve`. Reload with `C-c , R`.

```scheme
(import (cf extensions))
(set-default! 'cocoa-renderer 'auto)
```

| Setting | Effect |
| --- | --- |
| `'auto` | Read the startup environment. With no override, use direct Metal. |
| `'metal` | Request direct Metal. |
| `'appkit` | Use standard Cocoa drawing. |
| `'verify` | Run the older reference-image presenter and compare its output on the GPU readback path. |

An existing profile that forces `'appkit` keeps that choice. Remove the
override or use `'auto` for the new default. To troubleshoot without
editing the profile, use the bundled profile in a new process.

```sh
EMACS_COCOA_METAL=0 out/daily/emacs -Q --gui
EMACS_COCOA_METAL=1 out/daily/emacs -Q --gui
EMACS_COCOA_METAL=verify out/daily/emacs -Q --gui
```

## Direct drawing

The editor, line numbers, mode line, Workbench, Dired, sidebar, integrated
terminal and minibuffer labels and matches share a Metal queue and glyph
cache. Each text pane still has one TextKit document. TextKit handles
shaping, layout, selection, hit testing and marked input. The editable
minibuffer field, menus, window controls and accessibility use AppKit.

* The main thread records positioned glyph IDs, their actual fallback
  fonts, temporary style attributes and solid rectangles. The same
  coordinate system controls the cursor and selections. It constructs
  no CPU reference frame in direct mode.
* TextKit selects actual bold and italic faces for headings and emphasis.
  The file prompt and the editable path share a font. The field editor's
  shaped first glyph determines the baseline correction for fallback fonts.
* On a cache miss the render worker usually flattens a font outline
  into edges. A compute shader integrates the signed area of those
  edges in each pixel. At 1×, Core Text fits stems to the pixel grid
  for small type. For sizes below 20 pt the worker draws new glyphs
  of the same face into a reusable 256 × 256 alpha surface and uploads
  their masks together. `hintedMasks` counts this subset of newly
  rasterized masks. Synthetic italics still use transformed outlines.
  Bitmap-only glyphs and color emoji supply their own bitmap uploads.
  The private cache is bounded at 24 MiB and keyed by font, backing
  scale, slant, glyph ID and horizontal subpixel position.
* Metal composites the background, selection rectangles, glyphs,
  decorations and cursor into a framebuffer-only drawable. The normal
  direct path performs no framebuffer readback. Each pane has one
  frame in flight and one replaceable pending frame. Resizing retires
  old requests. A drawable wait already in progress can still finish.
* A missing drawable is retried after 50 and 100 ms. A third failure,
  unavailable device, oversized drawable or failed command switches the
  affected view to AppKit. Toggle the renderer to retry. The limit is
  16,384 pixels per side and 40 million pixels total.
* `C-x =` describes the character at point and the Core Text font for its
  cluster. See [fonts and mode line](EXTENSIONS.md#type-and-mode-line).
  A font lacking the requested character may need another installed
  typeface. The editor does not download fonts.

The separate `verify` backend keeps a CPU-painted IOSurface, records the
scene, checks reusable rows and repairs differences against that reference.
It exercises the previous tile and scroll algorithms. Direct mode draws
the visible viewport from geometry on each repaint and has its own
pixel tests. The two backends can differ in edge antialiasing.

## Reproducing the checks

On a Mac with a Metal device and a window server, use a Release build.
These tests create short-lived windows. Keyboard events are local to
each editor process.

```sh
cmake --preset daily
cmake --build --preset daily
cmake --build --preset daily --target check-chez-metal
MTL_DEBUG_LAYER=1 cmake --build --preset daily --target check-emacs-ui
cmake --build --preset daily --target check-emacs-gui
cmake --build --preset daily --target check-emacs-metal
```

The first probe group covers the recorder, atlas, text, terminal grid,
minibuffer and drawable failures. It checks cursor pixels after movement
and loss of focus, marked input, selection, scrolling, rapid cancellation
and cache rollback. The UI fixture compares real GPU ink to expected colors
at known Org glyph positions, scrolls a large file independently of point,
drives the file picker and resizes Dired. It checks reverse selection,
the sidebar, line numbers, Workbench and emoji font selection. Set
`CHEZ_TEST_SNAPSHOT_DIR` to a new empty directory to retain fixture PNGs.
Only the fixture enables the direct readback switch. The last two targets
exercise the editing workflow with the default and reference backends.

## Local Release run, 2026-12-21

The direct atlas test renders the same 1,024 distinct CJK glyphs twice.
These are medians from five runs, without Metal API validation. CPU
time ends at command submission. GPU time excludes test readback.
Both scales use offscreen textures. Neither measures typing latency
or visible frame rate.

| Scale | Pass | New masks | CPU (ms) | GPU (ms) |
| --- | --- | ---: | ---: | ---: |
| 1× | First | 1,024 | 5.106 | 0.053 |
| 1× | Repeat | 0 | 0.117 | 0.061 |
| 2× | First | 1,024 | 3.149 | 3.465 |
| 2× | Repeat | 0 | 0.113 | 0.116 |

At 1× the 1,024 alpha masks matched a separate Core Text drawing of
each glyph pixel for pixel. The mixed-script fixture also includes a
42 pt character. Its summed absolute alpha difference against regular
Core Text was 549 / 265,260 (0.21%) at 1× and 11,613 / 1,058,030
(1.10%) at 2×. The separate bold and slanted passes deliberately
differ from the regular reference.

Renderer status computes nearest-rank P95 over at most 128 samples per
stage and resets pane counters on a new drawable size, scale or renderer.
