# Standalone editing experiments

## Embedded editor on Apple Silicon

Release, Chez 10.4.1, local filesystem. Reproduce with the same PTY
driver as `core.emacs` from the checkout after building the daily preset.

```sh
EMACS_CHEZ_TTY_BENCH=1 python3 test/core/chez-tty.py --embedded \
  "$PWD/out/daily/emacs" "$PWD/out/daily/share/chez-emacs"
```

Elapsed milliseconds from a one-byte append through the final cursor-show
sequence on a 90 by 12 PTY. Each case drops 10 warmups and measures 100
insertions. The million-character buffer starts as one long ASCII line.
A hidden pane, disk checkpoint or real display can have different costs.

| Starting length and layout | p50 | p95 |
| --- | ---: | ---: |
| 16, single | 0.025 | 0.030 |
| 1,000,000, single | 0.024 | 0.028 |
| 1,000,000, same buffer in both panes | 0.029 | 0.034 |
| 1,000,000, narrowed to the last 32 characters | 0.024 | 0.028 |
| 1,000,000, sleeping compile job | 0.021 | 0.036 |

The same run scanned 128 files containing 918,144 bytes. The first
structure check took 20.56 ms. The next 20 measured 7.61 / 8.27 ms
p50 / p95. A literal miss took 7.89 ms first and 7.89 / 8.56 ms on
repeat. The OS file cache stayed warm. Eleven separate launches of
`out/daily/emacs -Q --batch` with `(quit)` on stdin measured 80.7 ms
median from process start through exit. This includes loading Scheme
code. It excludes terminal rendering, AppKit layout and display latency.

### Workbench package measurements

The integrated Workbench fixture creates 4,096 empty files across 16
directories under a project marker. The first C-c f includes the live
buffer overlay, directory walk, metadata lookup, path folding, first 200
labels and PTY redraw. The query `ctlgss 3709 !old` selects a single
file by subsequence, number and exclusion. Each timed iteration sends
the whole query and waits for its exact prompt and cursor-show sequence.
C-u clears the query outside the timed interval. The driver discards
one warmup and measures 20 queries. These are local Release runs in ms.

| Sample | Open file list | Path filter p50 / p95 | 20,000 lines p50 / p95 | Million-character append p50 / p95 |
| --- | ---: | ---: | ---: | ---: |
| Initial integration | 21.89 | 1.39 / 3.16 | 4.21 / 5.17 | 0.059 / 0.381 |
| Repeat after sharing project traversal | 12.94 | 1.17 / 1.25 | 3.96 / 4.28 | 0.025 / 0.032 |

The repeat scanned 128 files for a missing literal in 7.95 / 8.23 ms
p50 / p95. Structural diagnostics took 8.38 / 8.69 ms. Scheduling varied
across runs, including unrelated insertion times, so this comparison
cannot isolate the effect of the traversal refactor.

* Visit live buffers first, keep their slots and deduplicate disk paths.
  A shared walk gives navigation and project search the same ignore rules.
  A single `lstat` per visible disk entry distinguishes regular files,
  directories and unsupported targets without opening file contents.
* Keep Git status and diff output separate from build diagnostics.
  Split status on NUL, including the additional source name for a rename.
  The PTY fixture creates an isolated repository and checks its index
  byte for byte. Another run hides all external tools from PATH and
  exercises file selection, directory browsing and project search.
* Retain the paste range only while document identity, revision,
  accessible scope and point agree. Cocoa's probe negotiates the text
  view's supported formats on private pasteboards. It checks a Unicode
  paste, a filtered replacement and two independent undo steps.

### Earlier line-picker baseline

With the bundled Org, Consult, recent file and search count settings,
the command above also generates 20,000 UTF-8 lines. Opening `M-s l`
includes building and folding the candidate list. Each subsequent sample
sends `BETA x1 !bad 文档` in one PTY write and waits for the complete
filter, the 2,000-match count and the cursor-show sequence. C-u clears
the filter outside the timed interval. The driver discards one warmup
and measures 20 queries per run. All numbers below are milliseconds.

| Release run | First open | Filter p50 | Filter p95 | Million-character append p50 / p95 |
| --- | ---: | ---: | ---: | ---: |
| During the regression run | 7.61 | 4.07 | 5.30 | 0.023 / 0.029 |
| After the regression run | 6.39 | 3.82 | 4.81 | 0.025 / 0.028 |

These are local end-to-end PTY samples. They measure a complete query
delivered together. Typing characters separately can trigger a new scan
per key. The same machine showed substantial scheduling noise in an
earlier run, including a 2.435 ms p95 for short-buffer insertions.
Recheck under the expected workload before drawing latency conclusions.

* Fold labels once for each picker. Return the full match count and at
  most 200 clipped labels with separate jump targets. Matching a long
  line or selecting the second of two identical rows then stays reliable.
* Keep the Cocoa search field alive across modal returns. Let AppKit
  handle marked text and return to Scheme after committed changes.
  This avoids reentering the Scheme command loop from a delegate.
* Verify the layout manager's glyph rectangle before converting a
  checkbox click from UTF-16 to a scalar position. Check the exact Org
  marker in Scheme. The Cocoa probe covers a second bracketed string on
  the same line after an emoji. An inactive window can consume its first
  click, so the probe checks the hit view and calls its mouse handler
  directly. Physical mouse routing and IME candidate windows remain
  manual checks.
* Prepare both sides of an archive operation before writing. A command
  hook can still reject the edit. Check the destination contents after
  confirmation, publish the archive first and leave the source deletion
  undoable. The two files have independent save and recovery lifetimes.

### Integration observations

The end-to-end PTY fixture starts with an incomplete caller and a second
Scheme file. In one process it completes the identifier, follows the
definition, goes back, renames both occurrences, reloads the profile,
undoes and saves, then redoes and saves both buffers. The saved program
must print `answer=49`. The project shell verifies the renamed definition
on disk. The test then checks both files byte for byte and checks for
leftover drafts. A separate after-save failure exercises a partial save
and retries just the outstanding file.

* `Sscheme_script` consumes the executable argument. Supply it explicitly
  so the script receives the embedded entry marker and every file in
  order. Register both boot files by absolute path before building the
  heap. Resolving the executable also keeps the CLI usable after moving
  an installation or invoking it from a symlink.
* During `finishLaunching` AppKit can replay command line paths as
  Open Documents events. Suppress matching launch arguments during that
  phase only. Later opens must still focus existing buffers. The GUI
  regression uses the production entry and installs a timer through an
  explicit test profile. The shipped application contains no test module.
* Darwin requires an open slave before the first PTY resize. Hold a slave
  descriptor while setting the size. The child creates a session and
  reopens the slave for a controlling terminal. Tests check a foreground
  interrupt, sizes of 11 by 89 and 21 by 99, and the same shell PID
  after hiding, editing and resuming.
* AppKit can derive characters from the hardware key code. A synthetic
  event with a string containing a whole shell command and key code zero
  produced a single `a`. The test now posts separate P, W, D and Return
  events and checks the grid for the project's directory. Marked text is
  injected through NSTextInputClient. Physical keyboard and system input
  source behavior still require separate verification.
* The native command prompt and identifier picker only consume data.
  Completion uses the same content-keyed index as definition lookup.
  Tests cover a Unicode identifier, duplicates, cancellation, builtin
  names, undo and a source file that would raise if evaluated.
  Trusted profile side effects remain outside transaction rollback.

## Keep persistence independent of the visible range

A document owns an immutable rope root. The writer's View tracks an
absolute half-open interval with markers. Each command branch inherits
the interval. A transaction adds the origin exactly once to destinations.
A slice source uses its own visible coordinates, which may have a different
origin. Check both endpoints before adding an offset in unsigned arithmetic.

| Consumer | Coordinates and content |
| --- | --- |
| Scheme command, mark, terminal, line table | Scalars in the visible slice |
| AppKit storage and selection | UTF-16 units in that slice |
| Transactions, split markers, saved place | Absolute scalars |
| Save checks, file hooks, crash drafts | Whole UTF-8 document |

The same stamp can have different presentations after narrowing. The peer
cache key therefore includes the restriction ID. Comparing old and new
visible ropes produces the correct AppKit splice even when point does not
move. Reset the cached slice on a commit or restriction change. Scrolling
and cursor moves can share it.

An undo frame records its restriction. Undo crossing an incompatible
restriction on a changed file widens it and converts the active mark back
to absolute coordinates. The initial implementation also widened unchanged
files when undoing in a different buffer. The regression now checks that
matching stamps carry the live restriction across the history boundary.

To reproduce the persistence check, narrow the middle of a line containing
an emoji, replace a string that also occurs outside, then kill the editor
after its checkpoint. The PTY test checks the entire draft, recovers it,
edits the restricted range and checks the entire saved file. A second
test uses seed 424242 for 500 edits with CRLF, emoji, CJK, deletion and
boundary insertion. After each edit it compares a simple Scheme string
model against both visible and persisted content.

## Dispatch and rollback

Resolve the file mode from the focused path at dispatch. Register hooks
and modes in the same staging registry as profile validation. A failure
during reload must leave the live registry alone. Run after-command after
validating the returned point and mark, before dropping redo or publishing
any branch. The PTY regression deliberately throws at this point during a
two-buffer replace, redoes an earlier insertion, then saves both documents.
After-save has different semantics because disk publication has completed.

For AppKit, route insertNewline: and insertTab: from the text view into
Scheme only in code buffers without marked text. Handling every raw Return
as indentation would interfere with composition. A separate window test
caught a missed Select All in a test window without global keyboard focus. The next character
appended to the selection's old contents. The editor now addresses Select
All to the event window's active view. AppKit tests post local events,
including simulated composition. System IME and hardware layout behavior
still require desktop testing.

## Structural editing

The scanner advances in 8192-scalar pages. It does not evaluate source.
A character literal such as `#\)` consumes three scalars. An early version
skipped only the prefix and treated the character as a closing delimiter.
Tests now include that case, nested comments, a block comment opening at
a page boundary, escaped strings, mismatches and incomplete forms. The
scanner rejects datum comments because ignoring the next datum correctly
requires more reader state. Newline indentation starts at the current line,
so multiline strings and comments remain ambiguous.

The PTY workflow copies cf/hooks.sls, locates a nested expression, selects
and narrows it, wraps it in a call to not, undoes, redoes and saves. It
checks every byte against the expected single replacement and loads only
the temporary copy in a fresh Chez process to verify the changed behavior.

## Measuring range costs

From the checkout root with the editor-off build configured, run

```sh
cmake --build out/chez-only -j 6
ctest --test-dir out/chez-only --output-on-failure
out/local/chezscheme/10.4.1/bin/chez --script test/core/chez-narrow-bench.ss out/chez-only/libchez_text.so
EMACS_CHEZ_TTY_BENCH=1 ctest --test-dir out/chez-only -V -R '^core.chez-tty$'
cmake --build out/chez-only --target check-chez-gui
```

The microbenchmark uses one million Unicode scalars, 100,000 lines and
the interval [12345, 987654). A probe queries a line and converts a scalar
offset to UTF-16 and back. After 500 warmups it records five batches of
5,000 probes. A second workload inserts one character before each probe,
five batches of 100, with normal history retention. The numbers below are
medians of batch means on Apple Silicon, in microseconds, Chez 10.4.1.
Both modules used the same editor-off core and compiler flags.

| Implementation | Probe, unchanged root | Insert plus probe |
| --- | ---: | ---: |
| Rebuild the visible rope slice on every read | 659.907 | 418.920 |
| Cache the slice on the draft | 13.417 | 163.010 |

For the control, compile a temporary copy of src/core/chez-text.cpp with
the three cache lines in Draft::visible replaced by `return view.text ();`
after the unrestricted fast path. Use the same compile and link commands
shown by `ninja -C out/chez-only -t commands chez_text`, directing the
object and module to temporary paths. Pass that module as the benchmark's
last argument. It also passed the native Scheme regression. Two earlier
probe-only runs reversed the order of the modules and showed the same
ordering. The workloads visit different positions and roots. Compare
implementations within a column. A fresh edit invalidates the cache, so
the warm-query ratio does not predict typing latency. The separate
[PTY measurements](DAILY.md#full-screen-terminal) include input and
redisplay through the final cursor sequence.

## Project latency and relocation

Run `EMACS_CHEZ_TTY_BENCH=1 python3 test/core/chez-tty.py --package out/chez-release/ChezEditor`
after extracting a Release build. The PTY test alternates two commands over
128 distinct Scheme files (918,144 UTF-8 bytes, 32,768 definitions). Wait for
the result label and then the cursor-show sequence. Waiting only for a cursor
update accidentally measures the minibuffer prompt. Repeating the exact same
status can also suppress a redraw. These measurements include input handling,
scanning and terminal output through the PTY, excluding physical screen refresh.

Apple Silicon, local filesystem, Chez 10.4.1, times in milliseconds.
The first sample refers to an empty editor cache. OS caches were not flushed.

| Operation | First | Next 20 p50 | Next 20 p95 |
| --- | ---: | ---: | ---: |
| Structure check, Release before caching | 15.77 | 16.91 | 18.16 |
| Structure check, Release with cache | 19.69 | 7.76 | 8.35 |
| Literal miss, Release with cache | 9.18 | 8.01 | 8.33 |
| Structure check, unset CMAKE_BUILD_TYPE with cache | 49.52 | 35.56 | 35.82 |

The content digest adds first-pass work. Keep native optimization enabled.
The two generations each cover at most 256 entries and 2,097,152 input
scalars. This bounds indexed source volume, not heap bytes. Definitions
and diagnostic locations can be shared across identical source contents.
References are query-specific and rescanned. Every disk query reads current
contents. An equal-size rewrite with restored mtime invalidates the old
result. Recheck the chosen file's digest under the normal opening guard.
The scan deadline cannot interrupt a slow filesystem call or a single
large open buffer.

For 100 insertions after ten warmups on the same Release package, p50/p95
were 0.022/0.026 ms on a 16-character line, 0.022/0.030 ms on a million
characters, 0.031/0.045 ms split and 0.024/0.033 ms narrowed.

The independent build consumes the checked-in native width table.
`core.vt-width-parity` compares with the historical Lisp data when present.
For intentional changes, regenerate a candidate with
`cmake -DINPUT=lisp/international/characters.el -DOUTPUT=out/widths.inc -P cmake/VTWidths.cmake`
and review against src/core/vt-widths.inc. The isolated package test
omits both the Lisp tree and the importer. Explicit boot paths and a
package-local library directory allow a launch from an unrelated working
directory with spaces and no Chez installation on PATH.

## Background jobs and compiler navigation

The POSIX module spawns a new process group with /dev/null on stdin.
The editor reads a nonblocking pipe and checks the exit status separately.
An empty pipe can mean the child is still running, and a child can close
stdout and stderr before it exits. Drain output up to eight reads per
event-loop turn. The terminal uses a 15 ms wait while a job is active
and restores its 200 ms idle wait otherwise. AppKit polls between events.
The Scheme layer owns prompts, command history, bounded output and jumps.
Run commands from the root in a child process so the editor's cwd remains
stable. Pass paths with spaces, quotes and dollar signs through the tests.

Capture bytes before decoding. A UTF-8 character can span pipe reads.
Keep the tail so the final failure survives noisy builds. After a wrap,
skip the leading fragment before parsing locations. Render a snapshot
on demand. AppKit's popup convenience method drops repeated titles, so
append menu items directly to keep each row aligned with its location.

The packaged PTY regression runs Chez on malformed input and Clang on
an undeclared identifier, navigates to both errors, repairs them and
reruns successfully. Chez can report the position just after a bad
closing delimiter. In the reader fixture, move back one scalar before
replacing it. Check both the child status and the saved file contents.
A status label can occur again in the output picker, so wait for a fresh
running status before checking the next exit code.

A Release run with EMACS_CHEZ_TTY_BENCH=1 measured 100 single-character
insertions on a million-character line after ten warmups. PTY input to
cursor output was 0.022 ms median and 0.043 ms p95 without a child, and
0.025 ms median and 0.032 ms p95 with a sleeping child. This measures
polling overhead only. It excludes screen presentation and CPU contention
from a busy compiler. A separate 300,000-byte burst checked truncation
and retention of the last message.
