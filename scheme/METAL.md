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
Plain Org indents and hidden stars can use this comparison too. Inline
labels, numbering and image runs keep the full styling pass.

For unnumbered Org buffers of at least 8,192 characters, each pane can
reuse its sparse heading index across an ordinary single-line edit.
Two shared snapshots locate the original heading by line number and
check the previous line. TextKit repairs the changed paragraph and
shifts the following hidden stars in UTF-16 units. Changes to heading
depth, directives, drawers, multiple lines, restrictions or settings
rebuild the index. The UI test edits a body above 10,000 nested tasks,
checks the last hidden stars after inserting and undoing an emoji, then
deepens a heading and checks mouse hit testing on both renderers.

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
* During a live resize, direct Metal keeps the layer attached and
  changes its drawable size as TextKit reflows the text. The previous
  frame stays anchored at the top left. AppKit still primes a new
  canvas, including on a backing scale change. The reference renderer
  still uses AppKit while resizing.
* Org thumbnails and rendered formulas use the same direct pass as
  the text. AppKit rasterizes just the image on first use at a given
  backing scale. A 32 MiB texture cache serves later frames. The GPU
  clips the quad at the viewport edge and draws the caret above it.
  The canvas test reuses a scale-sensitive image through a 1× → 2× → 1×
  sequence. It checks the pixels on a real GPU with synthetic scales.
  A physical drag between two displays still needs separate testing.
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
  frame in flight and one replaceable pending frame. If the size
  changes during drawable acquisition, the worker leaves the newest
  geometry queued until a matching drawable arrives.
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

Run `CHEZ_UI_ONLY_MIXED=1 cmake --build --preset daily --target check-emacs-ui`
to open an Org pane next to a live shell buffer. The test changes text
size and line numbers, replaces a backward selection containing Chinese
and an emoji, then simulates an input method cancelling with Escape.
Both renderers must restore the text, selection direction and saved
state. The test also checks the Org indent and candidate anchor during
preedit, resize and window movement, drags across lines and checks the
first key after changing panes twice. The shell pane checks cancellation
and two successive commits against the actual PTY echo. No shell command
is submitted.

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
The reused pane and the new-line template use 23 pt text and line
numbers. The test checks the input method's screen rectangle against
the shaped preedit before and after resizing. It uses marked text
directly. Check the actual Pinyin candidate panel with a live IME.

With `CHEZ_TEST_SNAPSHOT_DIR` set, the check saves separate
`org-capture-*-layout.png` drawings of the fixture window contents,
including the header and surrounding panes. These are offscreen AppKit
drawings, as are `*-marked.png` and `*-selected.png`. Metal saves
`*-body.png` and `*-typed.png` from the drawable before and after typing.
AppKit saves `*-typed.png` from the scroll view. A timeout logs focus,
selection and viewport details and saves the current layout as
`*-timeout.png` if the window exists.

`check-chez-metal` simulates live resizing on a window, checks that
intermediate and final frames complete without AppKit backing paints,
and verifies selection and layout manager identity. A separate 1× and
2× GPU test holds the old drawable during a size change, then checks
pixels at the far corner after growth, shrinkage and the final repaint.
It checks a partially visible two-color picture and an overlaid cursor
at both scales. Compare `org-preview-metal.png` with `org-preview.png`
for the GPU and AppKit versions of the Org fixture.
The two texture scales do not exercise physical cross-display dragging.

## Chinese input on macOS

Run `CHEZ_UI_ONLY_PREEDIT=1 cmake --build --preset daily --target check-emacs-ui`
to check the empty Org body margin and the second marked glyph before
a heading with hidden stars, with both `ni` and `正文` as marked text.
The probe uses AppKit's marked-text API
with both renderer settings. It does not drive the system candidate
window. Committed display offsets must never hide a new marked glyph.

Use a temporary Org file containing `** Test` followed by `正文😀` on
the next line. Enable line numbers and Solarized Light. With Apple
Shuangpin, type `ni` at the start of the body, then press Escape.
Repeat with 正文 selected. The first cancel should leave point before
正, the second should select 正文 again. Accept a candidate over that
selection and undo once. Check the original text, selection and saved
state. The body must stay indented throughout.

On macOS 27.3.1 at 23 pt, the body indent stayed at 55.2 points through
both cancellations, committing 你 and undo. Before the fix, preedit
lost the indent and cancelling over a selection deleted the original
text. For a single line of ASCII preedit, the editor uses the insertion
edges when TextKit reports wider ink bounds next to emoji.

In `M-x`, enter `a中文😀b`, select 中文😀, type `ni` and press Escape.
The query and its selection should return without closing the prompt.
In both `M-x term` and `⌘4`, type `ni`, cancel, then type it again and
choose 你. Only 你 should appear in the shell's echo. In `M-x term`,
start another syllable and press `C-c C-j`. Resume with `C-c C-k`,
then repeat with `M-x` and dismiss the prompt. On macOS 27.3.1 with
Apple Shuangpin both transitions cleared the syllable and left the
shell's echo unchanged. Switching from one live shell to another with
`⌘]` in the same pane also cleared the marked text without echoing
`ni` or 你 in the second shell. The automated checks use marked text directly
and leave the user's input source alone. They also check the caret
pixels at the start, middle and end of a 110-character preedit.

Inspect the system panel separately. Resizing with the top left corner
fixed kept candidates below `ni`. When moving the window without
typing, the panel stayed behind for over a second in both Rev and a
plain AppKit `NSTextView`. AppKit next asked for coordinates on the
following key, even though Rev invalidated them on scroll and window
movement.

After moving the window, try three ways of continuing `ni` separately.
Space should choose the first candidate, a digit should choose its
numbered candidate and `h` should extend the syllables at the new
location. Rev refreshes Apple Shuangpin's anchor on an unmodified
letter at the end of a phonetic run. Reactivating the input context
on the move itself can make Space commit literal `ni`.

Rev also groups geometry updates during scroll, window moves, zoom,
resize and changes of screen or backing scale. It brackets each burst
with AppKit's scrolling notifications and ends it when the next key
arrives or after 60 ms of inactivity. With Apple Shuangpin on the
single 2× test screen, the text anchor moved from (494, 401) to
(574, 397) during a scroll and two window moves. The system panel
remained at (477, 407) until `h`, then moved to (557, 403). In separate
runs Space committed 你 and Escape cancelled the extended composition.
Continuous panel tracking without a key and physical cross-display
transitions remain unverified on other systems.

The following panel origins were measured in screen points from the
top left on macOS 27.3.1. The tests used separate compositions and
read the floating window bounds independently of TextKit.

| Action while composing `ni` | Before | Before next key | After `h` |
| --- | --- | --- | --- |
| Move the window right 80 and down 50 | (534, 413) | (534, 413) | (614, 463) |
| Scroll the text up 54 | (637, 463) | (637, 463) | (637, 409) |
| Move the window with `M-x` open | (483, 765) | (483, 765) | (563, 815) |
| Move right 80 and down 50 in `C-s` | (572, 765) | (572, 765) | (652, 815) |
| Same move in a split Capture pane, Metal | (465, 676) | (465, 676) | (545, 726) |
| Same move in a reused Capture pane, AppKit | (465, 267) | (465, 267) | (545, 317) |
| Move left 80 and up 50 in `M-x term` | (669, 237) | (669, 237) | (589, 187) |
| Move right 80 and down 50 in `⌘4` | (536, 191) | (536, 191) | (616, 241) |

For the search and Capture rows, Escape discarded the extended syllable.
Entering `ni` again and pressing Space committed 你. Cancelling search
returned to the original document. Finishing each plain Capture with
`C-c C-c` saved exactly `Text\n你\n` and restored the unmodified source.
The Capture runs used Solarized Light, line numbers and 23 pt text.

Scroll the marked line completely out of view and type another letter.
Both renderers must expose the line before handing the key to AppKit.
Escape should cancel the marked text without modifying the document.
Repeat with a physical drag between displays and with other input sources.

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

## Editing a large Org outline

On macOS 27.3.1 arm64 at 2×, the `org` fixture has 10,000 headings.
Use `--visible --case org --rounds 5 --warmup 6 --pairs 110 --period-ms 40`.
Each backend saw 1,100 measured edits, alternating insertion and deletion
at the start. The table pools both actions and gives P50 / P95 / P99 in
milliseconds. The interval is a minimum. The driver waits for dispatch
to finish before posting the next key.

| Stage | Before | After |
| --- | --- | --- |
| Metal layout setup | 223.45 / 248.32 / 251.33 | 7.07 / 7.55 / 8.01 |
| Metal post to presentation | 283.57 / 301.18 / 305.56 | 42.05 / 56.12 / 57.78 |
| AppKit post to draw entry | 257.48 / 280.13 / 283.98 | 19.26 / 33.48 / 35.76 |

TextKit already shifts paragraph attributes with edits. The host now
compares the existing runs and changes only mismatches. Clearing temporary
styles skips unstyled gaps. Previously even removing an absent underline
invalidated the entire laid-out glyph range.

Metal returned 1,094 positive timestamps before and 1,100 after.
Five AppKit edits had no observed draw after the change. Missing feedback
does not establish that a frame was dropped. After the change, Metal GPU
duration was 0.07 / 0.18 / 0.43 ms. The Scheme probes counted 1,540
collections totaling 686 ms during those 1,100 Metal dispatches.
The same five-round baseline measured 28.92 / 33.83 / 36.10 ms to
presentation on `large-cpp` and 29.04 / 34.78 / 36.53 ms on `scroll-org`.
Other local checks ran during parts of the replay. These are scripted
measurements, with no physical keyboard or all-day session data.

The subsequent single-line index and foreground comparison changes
used a separate paired run. Use `--visible --require-presentation
--case org --rounds 3 --warmup 5 --pairs 42 --period-ms 40`. Each
backend had 252 measured edits. Times below are P50 / P95 / P99 in ms.

| Stage | Before | After |
| --- | --- | --- |
| Metal layout setup | 7.075 / 7.419 / 7.702 | 0.008 / 0.014 / 0.020 |
| Metal applying attributes | 4.526 / 4.672 / 4.832 | 0.135 / 0.225 / 0.309 |
| Metal post to dispatch completion | 16.82 / 19.89 / 25.62 | 2.11 / 5.06 / 11.83 |
| Metal post to presentation | 39.61 / 43.62 / 47.19 | 25.75 / 30.89 / 35.41 |
| AppKit post to draw entry | 19.04 / 22.17 / 27.44 | 5.11 / 10.44 / 15.93 |

Mean Scheme allocation per edit went from 11.90 MB to 1.77 MB.
Collections fell from 354 to 51 for each renderer. The AppKit
measurement ends on entry to draw and excludes physical presentation.

### Thirty-minute Org replay

Use `--case org --renderer metal --rounds 1 --warmup 4 --pairs 3000
--period-ms 300` with the same driver. The input probe samples the
process physical footprint before warmup, at ten-second intervals
between inputs and at the end. The peak is the largest sample.

On macOS 27.3.1 at 2× the first and last measured posts were 1,808.8
seconds apart. During 6,000 edits the initial, peak and final readings
were 549.0, 549.0 and 430.6 MiB. The Scheme counters reported 8,400
collections totaling 3,595.6 ms. Other builds and tests ran alongside
the replay. This background run preceded the scroll timer change.

| Stage | P50 / P95 / P99 (ms) |
| --- | --- |
| Post to text change | 1.270 / 3.502 / 4.701 |
| Post to end of command processing | 35.611 / 54.615 / 55.613 |
| Layout setup | 7.087 / 9.375 / 9.874 |
| GPU execution | 0.074 / 0.246 / 0.698 |

All 6,000 commands took over 16 ms, 4,333 took over 33 ms and none
took over 100 ms. The window was usually occluded. Metal reported 147
positive and 5,853 zero presentation timestamps. Use the visible replay
above for presentation timing. A normal working day and physical
display drops were not measured.

## Home, End and line motion

The timings below predate the switch to Scheme line motion for Home and
End. Historical Home and End samples measured viewport-only jumps. New
runs of the `scroll` cases use Ctrl+End and Ctrl+Home and check both the
viewport and point. Use `--case edges-emoji --case edges-daily` to check
plain End and Home on the first line. The probe checks UTF-16 offsets.

For an image-heavy test, use `--case scroll-images --visible --rounds 5
--warmup 6 --pairs 100 --period-ms 40 --require-presentation`. The probe
requires all 32 local PNG previews to be present before starting.
TextKit looks up only the image anchors in the current line fragment
when computing its height. Hidden anchors do not enlarge a folded line.

On macOS 27.3.1 arm64 at 2× each backend processed 500 End and 500 Home
events with one viewport change each. The values below are P50 / P95 /
P99 in milliseconds. Metal reported 1,000 presentations. AppKit had
no observed text view draw for these jumps between cached viewports.

| Stage | End | Home |
| --- | --- | --- |
| Metal viewport arrival | 4.36 / 7.99 / 9.23 | 4.20 / 7.85 / 9.56 |
| AppKit viewport arrival | 4.12 / 7.70 / 9.51 | 4.26 / 7.49 / 10.27 |
| Metal presentation | 26.00 / 30.35 / 31.35 | 25.68 / 30.17 / 31.64 |

### Text fixtures

Run with an awake display and a fresh output path. The probe posts
Cocoa key events in an isolated editor without screenshots or readback.

```sh
python3 test/core/cocoa-bench.py out/daily/revemacs \
  out/daily/libchez_input_probe.so out/daily/share/chez-emacs \
  --case scroll-org --case scroll-emoji --case scroll-daily \
  --case motion-org --case motion-emoji --case motion-daily \
  --visible --rounds 1 --warmup 2 --pairs 16 --period-ms 45 \
  --output cocoa-motion.jsonl
python3 test/core/cocoa-bench.py --summarize cocoa-motion.jsonl --require-presentation
```

The `scroll` cases send Ctrl+End then Ctrl+Home. `change` measures the first clip
change, `arrival` the first notification within one point of the edge,
and `moves` counts bounds changes. Point moves between the document ends. The `motion`
cases send C-e then C-a on line one and check the UTF-16 line end and
start. AppKit may reuse a cached viewport or move the native insertion
point without drawing the text view. Only Metal reports presentation.
A scroll can trigger several Scheme passes. The phase counters describe
the first pass observed after dequeue.

On macOS 27.3.1 arm64 at 2×, the original animated scroll took about
1.25–1.27 seconds to reach an edge on all three fixtures (three measured
pairs per backend). Direct jumps produced one clip change per key after
warmup. TextKit retained the styles at both ends, with no style sends
in the measured passes. The table gives median milliseconds from post
to viewport arrival or selection change for 16 pairs per backend.

| Document | Metal Home / End | AppKit Home / End | Metal C-a / C-e | AppKit C-a / C-e |
| --- | --- | --- | --- | --- |
| 3,500 Org headings | 5.78 / 5.50 | 8.48 / 7.96 | 0.88 / 0.93 | 0.75 / 0.85 |
| 3,500 lines with emoji | 5.66 / 5.19 | 8.61 / 8.18 | 0.60 / 0.71 | 0.57 / 0.65 |
| `scheme/DAILY.md` | 8.07 / 7.46 | 7.19 / 5.91 | 0.77 / 0.85 | 0.65 / 0.77 |

All 96 measured Metal scroll events returned positive presentation
timestamps. Median time to presentation by key and fixture ranged
from 26.1 to 32.6 ms. These short runs exclude physical keyboard delay.

### Repeated jumps and the scroll timer

Use the three `scroll` text cases above in the background with
`--rounds 5 --warmup 4 --pairs 100 --period-ms 22`. On macOS 27.3.1
arm64, the direct jump reached the edge promptly, but a second jump
inside the continuous scroll throttle could wait for the 50 ms idle
timeout before Scheme saw it. Discrete jumps now publish immediately.
For continuous scrolling the event loop wakes at the next paint deadline.

Each run below pools 6,000 jumps across the three documents and both
renderers. The interval starts at viewport arrival and ends on entering
Scheme. These are background timings with concurrent test load.

| Event loop | P50 / P95 / P99 (ms) | Non-viewport dispatches |
| --- | --- | ---: |
| Before | 51.159 / 52.923 / 53.433 | 4,128 |
| After | 0.057 / 0.066 / 0.071 | 0 |

Each jump had one clip change and no style sends. After the change,
post to viewport arrival P99 ranged from 7.83 to 8.61 ms. The probe
now rejects an ordinary command or idle dispatch in place of the
dedicated viewport notification during these isolated tests.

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
stage and resets pane counters when a canvas is replaced. Live resizing at the
same backing scale retains the counters.
