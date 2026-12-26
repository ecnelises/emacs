# Emacs 31 fork roadmap

## Current Chez application

Checked against the macOS daily Release on 2026-12-21. The old frontend
was retired in `c38c4275605`. Status here describes the executable that
ships. For keys and migration see [Daily](scheme/DAILY.md),
[Workbench](scheme/WORKBENCH.md) and [Live extensions](scheme/EXTENSIONS.md).

The same `revemacs` executable selects Cocoa, Win32 or GTK when
available. Pass `-nw` for terminal editing. Windows and GTK share the
Scheme desktop command loop, buffer tabs and split panes. The Cocoa
display and Metal measurements below are specific to macOS.

### P0 · Display and Metal

The default Cocoa renderer uses a Metal compute pipeline for outline
glyphs and GPU compositing for the editor, line numbers, mode line,
pages, sidebar, terminal and completion rows. TextKit handles input,
shaping and layout. AppKit handles the native input field. Color and
bitmap-only fonts can supply individual bitmap glyphs. The direct path
needs no CPU reference frame. See [measurements and setup](scheme/METAL.md)
for the fallback, the legacy verification path and pixel-level tests.
Use M-x renderer-status after a redraw or M-x metal-mode to switch.

[Scheme display ranges](scheme/EXTENSIONS.md#faces-and-overlays) track
Unicode offsets through splices. Cocoa and Terminal share faces, Org
folds and diagnostics. The next performance gates are matched visible
window measurements, keyboard-to-presentation latency, less CPU work
on scroll, and visual checks with a hardware input method.

### P0 · Daily editing

[Org](scheme/ORG.md) covers per-level faces, drawer and priority editing,
folding, capture, tasks, time and repeaters,
seven-day projections, tables, links, refile, outline navigation and
monthly archives. Capture and the agenda should use the same canonical
file. Structural edits and ordinary saves use separate transactions.
Check archive behavior before relying on undo. Spreadsheet formulas,
general export and the complete GNU Org package ecosystem remain open.

### P1 · Remote development and project tools

[Native workspaces](scheme/REMOTE.md) use a persistent SSH helper with
ER3 capability negotiation, paged reads, checked patches and explicit
conflict recovery. They support cancellable directory completion,
source-checked jumps between build diagnostics, project search,
confirmed builds, tests and read-only Git, interactive shells and language
servers. Ordinary ssh:// URLs retain the single-file Python transport.
The default tests run real processes behind a local stand-in for SSH.
See the [local benchmark](scheme/REMOTE-BENCH.md). On macOS, run
`cmake --build --preset daily --target check-emacs-openssh` as an
ordinary user for a separate OpenSSH test. It uses temporary client and
host keys and a connected loopback pair. The listener closes before
sshd starts. The editor passed a paged read, save, undo, external
conflict, reconnect and recovery. This needs local permission to run
sshd and a noninteractive login shell with clean stdout. Remote Linux
deployment, WAN loss testing, lazy editing beyond 16 MiB and a remote
draft policy remain open.

Local C++ development includes build and test commands, clangd,
diagnostic highlighting, rename review and a [debugger terminal](scheme/DAILY.md#debugging-a-local-executable).
[Asynchronous Scheme commands](scheme/EXTENSIONS.md#asynchronous-extension-commands)
publish results against a checked buffer revision and selection. This
application does not load Elisp. Port personal extensions to .scm.

---

## Historical engineering notes

The rest of this file records work on the retired host through
`ebf0fa2e4ea`. Its targets and performance results describe that checkout.

## 0 · P0 · Measure interactive latency

The [profiler](EVOLUTION.md#continuous-latency-events-cmake-editor)
records nested spans, self time and input and frame IDs. It retains
4,096 events and session aggregates in memory. It covers keyboard,
command hooks, redisplay, layout, shaping, drawing, Metal, GC, process
callbacks, timers, waits, file I/O, codecs and Rope materialization.
Allocation coverage includes requests through `lisp_malloc` of at least
64 KiB. Blocking calls have partial coverage. Load the service library
before testing Eglot, JSON-RPC, Magit refresh and peer dispatch.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'jank-profiler)
  (jank-profiler-reset))
;; Edit normally. Evaluate these separately before quitting.
(jank-profiler-session)
(jank-profiler-input-session)
(jank-profiler-frame)
(jank-profiler-summary)
(jank-profiler-events)
(jank-profiler-export)
```

Use `M-x cf-emacs-jank-report` during a session. Session percentiles
are upper bounds. The retained summary gives exact P50/P95/P99 and
cumulative 8/16/33/100 ms counts. Export returns recent NDJSON.
Only an explicit filename writes it. The recorder omits edited text,
paths, command names and key values. Reset and exit discard history.

**Next check.** Compare matched sessions with recording on and off
for CJK typing, scrolling, Eglot, Magit and remote saves. Alternate
order and record workload, backend, refresh rate and sample counts.
Rank slow inputs by main-thread self time and detached waits separately.
Only timed Metal feedback establishes first display here. Report
coalesced, skipped, expired and pending inputs alongside timed samples.
Collect daily distributions before claiming under 1% overhead.

### Paired recording cost

macOS arm64 Terminal, three fresh processes per script. Each number
is a median of paired on/off ratios within a process. Negative estimates
are consistent with noise. These synthetic trials exclude daily GUI
work and network latency.

| Workload | Run 1 | Run 2 | Run 3 | Median |
| --- | ---: | ---: | ---: | ---: |
| Keyboard macro, 20 pairs × 20,000 commands | −0.174% | 0.532% | −0.312% | −0.174% |
| Local JSON-RPC, 21 pairs × 10,000 requests | 1.07% | 1.76% | 0.61% | 1.07% |

```sh
for run in 1 2 3; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/jank-bench.el
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/jank-rpc-bench.el
done
```

## 1 · P0 · Finish Rope storage

[Indexed text and binary versions](BUFFER.md#ownership-and-coordinates)
share persistent storage. The writer publishes immutable versions.
Full-root retention is constant time. Restricted snapshots can require
additional indexing. Character, byte, UTF-16 and newline queries,
markers, undo, redo branches and revision-checked parser reads already
use this machinery. [Indexed writes](BUFFER.md#indexed-character-writes)
reject invalid scalar input. The editor has removed its physical gap.
[Raw staging](BUFFER.md#byte-positions-in-raw-storage) uses one contiguous
allocation. The session profiler records whole-view copies by reason.
The 100 MiB and 1 GiB scattered edit and search probes saw none.
[Interior binary typing](BUFFER.md#interior-binary-typing) now packs
20,000 consecutive single-byte writes into three leaves in the core
benchmark. [Scattered insertions followed by backspace](BUFFER.md#scattered-binary-edits)
restore the original leaf count. [Bounded binary overwrites](BUFFER.md#bounded-binary-overwrites)
reduce fragmentation for nearby edits. Sparse edits on large files still
split leaves. The 1 MiB benchmark now measures retained core versions.
Measure Lisp undo records and large file histories separately.

1. Keep contiguous access scoped and explicit. Check `insdel.c`, search, regexp, syntax, Font Lock,
   Tree-sitter, redisplay, coding and file I/O with materialization counts.
2. Require zero whole-document materializations for ordinary edits,
   searches and scrolling. Measure copied bytes, retained memory and
   index scaling on fragmented 100 MiB and GiB inputs. Verify logarithmic
   lookups and constant-time snapshot acquisition where promised.
3. Compare randomized edits against a reference across Unicode, byte
   escapes, narrowing, indirect views, markers, overlays and undo.
   Exercise stale workers, cancellation and writer ownership under
   ASan and TSan before retiring the remaining raw storage.

## 2 · P0 · Display and Metal

[Cocoa](EVOLUTION.md#ordered-cocoa-drawing) uses ordered drawing plans.
[Metal](EVOLUTION.md#experimental-metal-presentation) has asynchronous
presentation, scroll copies, atlas glyphs, decorations and tile reuse.
Both Metal modes retain a CPU reference image. The [terminal](EVOLUTION.md#terminal-cell-layout)
has Unicode cells, incremental output, scrolling, RGB, opt-in Kitty
disambiguation and synchronized output.

The [fractional rasterization trial](EVOLUTION.md#fractional-rasterization-on-cocoa)
uses native Cocoa ink positions and a 256-phase Metal atlas. Ordinary
text backgrounds, selections, cursors and native hits share backing
pixel edges. Fractional font heights and float spacing accumulate over
rows. See [coverage and limits](EVOLUTION.md#shared-cocoa-text-boundaries).
Next, extend the same geometry to decorations, special fills and
integer-size mixed-font line metrics. Verify scrolling across display
scales and measure atlas misses on long mixed-script sessions.

[Long-line point adjustment](EVOLUTION.md#long-line-point-adjustment)
skips trigger-free prefixes during automatic composition.
[Pair filtering](EVOLUTION.md#filtering-unmatched-composition-pairs)
also skips provably unmatched triggers. The
[interactive terminal probe](EVOLUTION.md#long-line-composition-in-an-interactive-terminal)
covers native modifier pairs and varied Han text.
[Prepared glyph strings](EVOLUTION.md#reusing-prepared-glyph-strings)
reduce duplicate dispatch and terminal shaping.
[Graphical point queries](EVOLUTION.md#graphical-composition-during-point-queries)
reuse short cached runs in plain buffers and
[styled text](EVOLUTION.md#composition-across-styled-runs), including
[fragmented properties and static remapping](EVOLUTION.md#fragmented-properties-and-face-remapping).
[Fontified Lisp comments](EVOLUTION.md#composition-in-fontified-lisp-comments)
cover completed syntax processing and alternating faces. Measure edits
that invalidate syntax and trigger refontification, including unmatched
triggers and dynamic height calls.
Keep batch and interactive measurements separate, including first-use costs.

1. Separate snapshot layout, immutable scene and damage tracking.
   Share scene semantics across backends. Keep live Lisp objects off
   rendering workers. Measure invalidated rows and full redraws per key.
2. Finish CoreText shaping and atlas coverage for CJK, emoji, ligatures,
   selections, cursor and clipped decorations. Eliminate routine full
   CPU copies. Recheck resource reuse and scroll reversal against Cocoa.
3. Compare visible, matched Cocoa and Metal runs. Require scroll P95
   below 8.33 ms at 120 Hz and 16.67 ms at 60 Hz, no full-window redraw
   for ordinary input and a real editing advantage before changing the
   default. Check ghosting, tearing, alignment and cursor flicker by eye.
   Repeat terminal scenarios in real emulators and multiplexers.

### 2.4 · Native terminal mode

The [embedded terminal](EVOLUTION.md#native-terminal-mode) runs a local
PTY in either CMake editor via `M-x native-terminal`. The C++23 screen,
split-stream replay, changed-row buffer updates, copy mode and initial
EAT comparison are in place. Project sessions, primary screen reflow,
search across soft wraps, DEC graphics, bounded device replies,
button and wheel reporting and [incremental scrolling](EVOLUTION.md#native-terminal-scrolling)
are available. The [graphical grid](EVOLUTION.md#native-terminal-grid)
presents published row strings directly and shares column boundaries
with mouse hits. Cocoa uses native Han fallback on first display.
Flood tests cover timed reads, PTY exit and concurrent edits through
redisplay return. Use `native-terminal-screen-string` for live text.

1. Check malformed streams, input backpressure and saved cursor behavior
   on resize. Measure input through visible presentation under load.
2. Check overhanging ink, IME input, accessibility of live rows,
   physical mouse and trackpad events and mixed GUI/TTY views.
3. Compare real shells, Vim and tmux against EAT on Cocoa and TTY.
   Verify Metal separately. Publish results and keybinding migration
   before considering a default switch. Keep EAT available meanwhile.

## 3 · P1 · Native macOS editing

[Appearance, toolbar, text ranges](EVOLUTION.md#cocoa-appearance),
read-only accessibility, fractional metrics, trackpad scrolling and
asynchronous file operations have working paths. Test Chinese writing
and programming and Japanese composition across replacements, candidate
placement, split views, zoom and Retina display changes. Verify VoiceOver,
accent and accessibility preferences, gestures, momentum, file watches,
cancellation and save conflicts with real applications and devices.

## 4 · P1 · Remote development

[Page sessions](EVOLUTION.md#paged-utf-8-file-access) support bounded
UTF-8 reads, literal search, capability negotiation, caching, watches,
draft recovery and reviewed range saves. SSH requires a deployed helper.
Both Linux architectures have cross-build instructions. Earlier ARM64
guest results do not establish physical-host behavior.

Automate deployment and version negotiation. Extend multiplexed services
to directory operations, ripgrep, Git, builds, tests, LSP and diagnostics.
Integrate Dired, Magit and Eglot with optional TRAMP. On physical x86_64
and ARM64 Linux hosts test concurrent clients, interrupted saves, stale
caches and reconnects at 30–150 ms RTT. Input and scroll must continue
without waiting for network responses.

## 5 · P2 · Runtime and Chez

The nonmoving collector uses [precise bytecode roots](EVOLUTION.md#segmented-bytecode-stacks-and-precise-roots)
on per-thread segmented stacks. Native C stacks and registers still
require conservative scanning. Use `gc-thread-root-stats` after a
collection to compare live VM slots, capacity and native stack spans.
[Roots and handle tests](EVOLUTION.md#dynamic-roots) and Clang checks
cover selected interfaces. The [heap edge audit](EVOLUTION.md#heap-edges-and-write-barriers)
checks direct writes to conses, vectors, records, overlays, char-tables,
strong tables and plain, aliased or buffer-local symbols. Sort tests cover
GC, throw, signal and quit during callbacks.
[Incremental collection](EVOLUTION.md#incremental-collection) now marks
conses and floats between Lisp safepoints in interactive sessions.
A bounded write log and synchronous final tracing handle mutation,
weak closure and sweep. [Budgeted mark steps](EVOLUTION.md#budgeted-mark-steps)
keep borrowed native ranges inside that final pause. Measure slices,
final pauses and total GC cost separately. Further heap coverage and
incremental sweep are deferred.
[GC pause accounting](EVOLUTION.md#gc-pause-accounting-and-block-sweeping)
now includes undo compaction and separates mark roots and sweep blocks.
[Free-list reuse](EVOLUTION.md#reusing-free-lists-across-collections)
reduced the median sweep for stable sparse blocks. Repeated allocation
in the same holes still requires rebuilding. Compare allocation cost
and live heap size in sustained sessions with frequent edits.

[Resident Chez commands](EVOLUTION.md#resident-chez-commands) reuse an
external process across reviewed edits. Each call gets fresh buffer
branches and optional window, process and file snapshots. Startup,
cancellation, handler errors and process death have integration tests.
[Scheme editor operations](EVOLUTION.md#scheme-editor-operations) now
cover indexed line queries, host-side range copies and explicitly
granted window navigation. File and process output insertions use
frozen snapshots and require review. [Chez buffer transactions](EVOLUTION.md#chez-buffer-transactions)
now share preflight, rollback and grouped undo with reviewed Eglot
renames. Scheme declarations can publish interactive editing commands.

### Scheme profiles and Elisp retirement

The `daily`, `terminal` and `cocoa` presets build the editor without an
Elisp bootstrap. The embedded Chez heap runs the commands, prompts,
mode activation, hooks, history, workspace and recovery. Both front ends
share the C++ text engine, job runner and PTY. The macOS package test
rebuilds a source subset without `lisp/`, relocates the application and
CLI, and exercises batch and terminal editing with system tools on PATH.
[Keyboard tests and limits](tools/chez/DAILY.md) cover the two front
ends. [Experiments](tools/chez/EDITING-NOTES.md) record timings.

The [Scheme workspace](tools/chez/DAILY.md#workspaces-and-window-history)
shares the project, window and code commands between PTY and Cocoa.
Recursive splits use per-view markers and share untouched drafts across
undo frames. The [code tools](tools/chez/DAILY.md#language-tools) include
an optional Tree-sitter runtime, local stdio language servers and guarded
formatter edits. The PTY fixture exercises 24 documents. The native test
checks undo and redo with 81 buffers. Cocoa probes cover nested split views,
marked text and live palette changes.

Keep the optional Lisp host for packages and services outside that workflow.

1. Verify physical keyboard layouts, real system IME composition and
   cancellation, accessibility, long sessions and distribution on another Mac.
2. Extend the per-document save and draft protocols to recover interrupted
   multi-file writes. Measure concurrent writers and large-file memory use.
3. Extend lexical Scheme tools with binding-aware navigation and move
   language requests off the interaction loop. Measure syntax update
   times above the current automatic highlighting limit. [Workbench packages in Scheme](tools/chez/DAILY.md#workbench-packages-in-scheme)
   cover the action picker, project and directory navigation, read-only
   Git inspection, searchable kill history, Org tasks and archives,
   Consult navigation, Orderless filtering, recent files and search counts.
   Full Org agendas and Babel, Consult previews, Eglot, Magit staging and
   commits, Dired file operations and Elisp themes still use the optional editor.
4. Compare the project terminal against full terminal workflows, including
   scrollback, mouse input and application-specific escape sequences.

## 6 · P2 · Agent editing

[Reviewed proposals](EVOLUTION.md#reviewing-proposals), detached branches,
peer RPC and [grouped Eglot rename undo](EVOLUTION.md#reviewing-symbol-renames)
provide starting points. Generalize version checks, diff review, conflict
handling and one-step rollback to concurrent multi-file proposals.
Test overlapping human and agent edits, stale diagnostics and partial
failures. Expose syntax, symbols, diagnostics and test results through
the same editor services before adding local or remote MCP adapters.

## Checkpoint verification

On macOS arm64, configure, build and test each preset separately.
For both Tree-sitter tests set [the grammar variables](EVOLUTION.md#interactive-defaults-and-scanner-coverage)
before running CTest. The GUI targets require a graphical login.

```sh
for preset in core terminal cocoa; do
  cmake --preset "$preset" &&
    cmake --build --preset "$preset" &&
    ctest --preset "$preset" || exit 1
done
cmake --build --preset elisp-cocoa --target check-cocoa-gui
cmake --build --preset elisp-cocoa --target check-cocoa-metal
```

| Check | Result |
| --- | --- |
| Core / Terminal / Cocoa CTest | 19/19, 55/55, 58/58 with eight grammars |
| Default Cocoa GUI | 215/215 |
| Metal verification | 232/232 on rerun. First run timed out in `core-cocoa-metal-wave-replay` waiting for atlas progress. Cause unresolved. |

Each editor's batch suite skipped four individual ERT cases for file
panels, visit windows, save tick watches and mode-line formatting.
This checkpoint did not rerun Linux, sanitizer suites, GiB workloads
or sustained visible frame benchmarks.

Keep stages independently committed with migration notes and reproducible
before/after measurements for optimizations. Prefer C++23, Objective-C++
on macOS and CMake entry points. Keep ownership explicit. Never carry
RAII objects across unhandled Lisp nonlocal exits. Implement experiments
against the current architecture on this branch.
