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
EMACS_COCOA_METAL=0 out/daily/revemacs -Q --gui
EMACS_COCOA_METAL=1 out/daily/revemacs -Q --gui
EMACS_COCOA_METAL=verify out/daily/revemacs -Q --gui
```

## Pane updates and the caret

The Scheme library `(cf cocoa-display)` tracks each pane's text revision,
folds, heading layout, inline labels, styles and visible line groups.
It updates input state independently of the ruler. Changing cursor shape
does not reinstall fonts or rebuild the Org layout.

For two successive complete foreground-only maps, the host compares the
temporary colors actually held by TextKit with each requested run and
the gaps between runs. It updates only mismatched ranges. Switching
documents, changing the palette, or applying fonts, underlines,
folds or overlapping styles goes through the full styling path.
No previous document string or copy of its color map is retained.

With the `'system` palette, each window follows the application's effective
appearance. The host assigns it explicitly to the window and observes
changes until the user selects a fixed palette. On the test Mac an
inherited window appearance could produce zero presentation timestamps
for every drawable inside a scrolling text view, even while a control
layer in the same clip view presented frames. GPU readback alone passed
in both cases.

Org capture keeps the configured renderer. The horizontal guide and
line-number gutter clip their drawing to their own bounds, including
when AppKit invalidates the entire scroll view.

During Org capture the insertion bar is two points wide. The theme
supplies its color. The bar stays visible while the editor retains first
responder, even as the key window changes. Selecting text or moving focus
to a prompt hides it. Explicit box and horizontal cursors keep their shape.
TextKit supplies the insertion rectangle for both Metal and AppKit.

Rebuild the native host and bundled Scheme libraries together. The private
Cocoa interface now sends editability, cursor style, emphasis and draft state through
`cf_gui_input_state`. Existing Scheme profiles need no changes.

## Direct drawing

The editor, line numbers, mode line, Workbench, Dired, sidebar, integrated
terminal and minibuffer labels and matches share a Metal queue and glyph
cache. Each text pane still has one TextKit document. TextKit handles
shaping, layout, selection, hit testing and marked input. The editable
minibuffer field, menus, window controls and accessibility use AppKit.

* The main thread records positioned glyph IDs, their actual fallback
  fonts, temporary style attributes and solid rectangles. The same
  coordinate system controls the cursor and selections. It constructs
  no CPU reference frame for normal direct repaints.
* While dragging a window edge, AppKit redraws the text as each new
  width reflows. It also paints the backing under the first drawable
  of a new size. The Metal queue resumes after the drag, using the
  same TextKit layout manager and selection.
* TextKit selects actual bold and italic faces for headings and emphasis.
  The file prompt and the editable path share a font. The field editor's
  shaped first glyph determines the baseline correction for fallback fonts.
* For the full 9–42 pt editor range at 1× and 2×, Core Text rasterizes
  new glyphs of the same face into a reusable 256 × 256 alpha surface.
  The renderer uploads their masks together. `hintedMasks` counts these
  new masks. Larger and synthetically slanted outlines use GPU area
  integration. Color emoji and bitmap-only fonts keep their own paths.
* At 2×, text lighter than its background uses thin strokes. Dark text
  on light backgrounds and all 1× text use normal font smoothing.
  Antialiasing stays on in both cases. Selection and terminal colors
  count toward the local background. No profile changes are needed.
  The 24 MiB cache distinguishes smoothing, font, backing scale, slant,
  glyph ID and horizontal subpixel position.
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
minibuffer and drawable failures. It requires presentation feedback from
both text paths when the display is awake and the window is visible.
It also changes the probe application's appearance, checks fixed and
system palettes, and checks cursor pixels after movement
and loss of focus, marked input, selection, scrolling, rapid cancellation
and cache rollback. The UI fixture compares real GPU ink to expected colors
at known Org glyph positions, scrolls a large file independently of point,
drives the file picker and resizes Dired. It checks reverse selection,
the sidebar, line numbers, Workbench and emoji font selection. Set
`CHEZ_TEST_SNAPSHOT_DIR` to a new empty directory to retain fixture PNGs.
Only the fixture enables the direct readback switch. The last two targets
exercise the editing workflow with the default and reference backends.

To run just the capture check on macOS, use
`CHEZ_UI_ONLY_CAPTURE=1 cmake --build --preset daily --target check-emacs-ui`.
It scrolls to the last of 1,500 headings and tests four cases on each
backend. `M-x org-capture` followed by clicking a template opens a pane
below the source. The split cases cover a Task, a blank Plain capture
and one with the caret on a new line after a label. They check that
the source receives the new text without moving its point. `C-c c t`
exercises the single-pane option. All check the narrowed view, header,
marked text, save and return. The test draws the enclosing scroll view,
including its rulers, before sampling the caret, template, committed
Chinese text and selection. Metal runs also sample the GPU frame.

With `CHEZ_TEST_SNAPSHOT_DIR` set, the check saves separate
`org-capture-*-layout.png` drawings of the fixture window contents,
including the header and surrounding panes. These are offscreen AppKit
drawings. The `*-body.png` and `*-typed.png` images crop the scroll view
to the draft before and after typing. A timeout logs focus, selection and viewport details and saves
the current layout as `*-timeout.png` if the window exists.

## Timing one key and its first changed frame

On macOS run `cmake --build --preset daily --target check-emacs-input`
for a short check, then start with a new output file. The target builds
the test module. No changes to a personal profile are needed.

```sh
python3 test/core/cocoa-bench.py out/daily/revemacs \
  out/daily/libchez_input_probe.so out/daily/share/chez-emacs \
  --case cpp --output cocoa-input.jsonl
python3 test/core/cocoa-bench.py --summarize cocoa-input.jsonl
```

Each of five rounds reverses the order of Metal and AppKit. Each session
visits an isolated fixture with a copy of the bundled profile, discards
six warmup pairs from the summary, checks 200 insert/delete pairs and
compares the saved bytes. The JSONL keeps warmups. Use repeated `--profile`
options for `minimal`, `default`, `no-syntax`, `no-completion` and `hooks`.
The minimal profile keeps the same fonts and modes for the fixtures,
omits optional commands and services, and disables syntax and automatic
completion. The hooks variant adds an empty before and after callback.
Use repeated `--level control --level frames --level full` to measure
observer cost. The common clock starts at posting a synthetic key to
NSApp. Control keeps just the text storage change observer and edit
checks. Frames adds dispatch and drawing. Full also times Scheme,
including hooks, style generation, applying attributes and layout setup.
Heap traffic and collection time include the observer itself.

`--summarize` reads completed sessions without starting an editor. It
checks the event sequence, renderer, recorded outcomes, round order and
sample counts. Within a group it also checks the window size, scale,
maximum screen rate, font size and pacing. Check `rounds` against the
intended run length after an interruption. `visible_at_end` and
`asleep_at_end` count sessions at their final sample only. The
`before_scheme` interval runs from dequeue to the Scheme loop's entry.
`profile_to_view` starts inside the test profile and ends when the timer
first observes the expected unmodified text in the active document view.
It excludes earlier process initialization and the subsequent warmup
delay. First paint and physical presentation have separate clocks.

Most timestamps are nanoseconds relative to posting that input.
`post_ns` is relative to the first post. Fields ending in `_ns` other than
`post_ns` are accumulated durations. The first draw of the changed text
gets a token that stays with that frame on the render queue. A later
blink or redraw cannot supply a missing timestamp. The summary counts
inputs with no draw, replaced or retired frames, submissions with no
feedback and zero timestamps separately. Only Metal reports actual
drawable presentation. GPU completion and AppKit draw completion do
not measure it. Physical keyboard and panel delays are outside the test.

Background windows can be fully occluded. Use `--visible` to order the
test window in front without activating the app, and `--require-presentation`
to require positive Metal feedback in every measured session. The
display maximum in the output is not a measurement of the active refresh
rate. Keep the display, power source and load stable. Run without GPU
validation, screenshots or readback.

## Baseline before 2× Core Text masks, 2026-12-21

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
