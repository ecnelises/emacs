# Standalone editing experiments

## Follow-up checks, December 26, 2026

Baseline `11d31d5488c`, macOS arm64, daily Release. The local progress
notes and the pre-existing build directory do not affect this build.
All text fixtures use temporary files and isolated editor state.

* C, high. In a file containing `!`, bracket-paste and undo each of
  `one`, `two`, `three` in that order. Type `C-u C-y M-y two RET ?`.
  The text buffer saves `two?three!` and an Org buffer saves `two?!`.
  GNU Emacs 31.1 -Q, with the same three kills and `yank-pop` selecting
  the previous kill, gives `?two!` in both modes. The replacement must
  remove the entire previous insertion and preserve which end has point.
  With this ring, `C-u 0 C-y` should insert `one` and `C-u -1 C-y` should
  insert `two`. Both currently insert `three`. Org also ignores positive
  counts. Keep the Workbench picker on plain `M-y`.
* E, medium. Search lines with `M-s L`, filter by two terms and exclude
  a third. There is no way to take that exact match set into Occur for
  navigation or editing. Re-entering it as a single regexp changes its
  meaning. Check more than 200 hits, narrowed views and stale results.
* D, medium. A package can replace an editor command but cannot compose
  a wrapper around it or remove just that wrapper. Check independent
  owners, failed replacement, command errors and unloading out of order.
* A/F, measurement gap. The short terminal benchmark reports at most
  100 repetitions per typing scenario. The native parser falls back
  above 512 KiB of UTF-8. Measure the active backend, scalar positions
  and editing cost around that boundary before changing parser policy.

## Sustained typing with diagnostics

A/F. Ran the [paced trial](EXTENSIONS.md#local-performance-record) on
macOS 27.2, M4 Max, 64 GiB, AC, daily Release, Chez 10.4.1 with PCRE2
and Tree-sitter compiled in, no external grammar. We used the bundled
profile, a 140 × 30 PTY and a replay server sending 32 diagnostics per
sync. The first executable was built from an archive matching
`554c75eb323`. The second used a pinned app at `14611990eef`. Local
plan notes and build products did not enter either binary. Both runs
shared the machine with development work, including GUI tests. The
second run also wrote progress snapshots outside the timed key spans.

One verified 30-minute session per version, 7,201 pairs each at four
pairs per second. Both passed the final save and byte comparison.
Interrupted sessions are excluded. These intervals end at the expected
PTY cursor response. Do not interpret them as screen latency.

| Measurement | `554c75eb323` | `14611990eef` |
| --- | ---: | ---: |
| Diagnostic batches | 5,008 | 5,032 |
| Insert p50 / p95 / p99, ms | 0.85 / 2.87 / 6.30 | 0.91 / 3.58 / 4.34 |
| Delete p50 / p95 / p99, ms | 0.75 / 2.22 / 6.37 | 0.75 / 2.34 / 2.79 |
| Inserts over 16 / 33 / 100 ms | 3 / 0 / 0 | 1 / 0 / 0 |
| Deletes over 16 / 33 / 100 ms | 2 / 0 / 0 | 1 / 0 / 0 |
| Idle CPU, two seconds, % | 0.047 | 0.059 |
| Peak sampled editor RSS / final change, MiB | 98.42 / +1.44 | 108.73 / −34.53 |

RSS was sampled every 100 pairs. A negative delta includes any pages
reclaimed by macOS. A single run cannot establish a memory trend or
the cause of a tail change. Use the short alternating runs to check
repeatability and the long run to exercise ongoing server traffic.

## Matching Cocoa input to presentation

A/B, high measurement risk. At `708ab5209c9`, daily Release on macOS
arm64, with only the existing plan and build directory outside Git,
open a temporary text file, type and delete a character, then inspect
`M-x renderer-status`. The direct renderer knows when each drawable
appears but its summary starts after TextKit generated the frame.
Repeated samples can include unrelated blinks. The AppKit path has no
drawable feedback. The PTY harness cannot supply either timestamp.

With the same temporary document and window, match synthetic key
dispatch, completed edits, Scheme work, first draw of the changed text,
Metal submission and its own presentation callback. Count overwritten
frames, absent feedback and zero timestamps separately. Reject a wrong
renderer, focus or document. Include a control with timing disabled.
Use anonymous counters and durations only. Run without screenshots,
readback and graphics validation. Hardware key travel and scanout remain
outside these measurements.

## Reapplying source colors on Cocoa

B/F, high. Reproduced on the signed `c1d5efa15fd` daily Release build
on arm64, AC power, 2×, 17 pt, 900 × 612 pt visible text, built-in profile,
no external grammar. The local plan notes and untracked build directory
are unchanged. Run `cocoa-bench.py` as in [METAL.md](METAL.md) with the
`cpp` fixture. Insert one letter before the first of 1,536 identical
`int value = 42;` lines, delete it, then repeat. In round one after six
warmup pairs, the median of 400 edits spent 7.94 ms in `cf_gui_styles`
out of 9.61 ms until the Scheme loop finished on Metal. AppKit took
7.27 ms out of 9.10 ms. The Metal window was occluded and all 400
presentation timestamps were zero. These are processing times.

Each edit removes five temporary attributes from the entire string
and reapplies every color. Preserve unchanged runs without assuming
that TextKit retains attributes across a splice. Check shifted and
removed colors, multiline comments, Unicode, marked text, overlays,
folds, windowed styling, undo and renderer changes. Compare both
renderers with the same timings and isolated fixtures.

Repeated with the foreground comparison in `src/core/chez-cocoa.m` on
`7d2379278a5`. Same machine and build as above, alternating renderer
order for five rounds, six warmup pairs then 200 measured pairs each.
The background PTY diagnostic soak ran throughout both sets. Each
cell is p50 / p95 / p99 in ms for 1,000 events of a single kind.

| Stage | Input | Original | Compare foreground runs |
| --- | --- | --- | --- |
| Metal apply attributes | Insert | 7.93 / 8.49 / 9.03 | 0.23 / 0.24 / 0.25 |
| Metal post to commit | Insert | 10.59 / 13.52 / 14.62 | 2.68 / 4.59 / 6.19 |
| Metal post to commit | Delete | 10.21 / 10.96 / 11.49 | 2.40 / 2.65 / 3.01 |
| AppKit post to draw end | Insert | 9.96 / 12.47 / 13.73 | 2.80 / 5.39 / 6.86 |
| AppKit post to draw end | Delete | 9.62 / 10.26 / 10.62 | 2.52 / 2.77 / 2.96 |

Original Metal commits exceeded 16 ms once for insert and five times
for delete. AppKit draw exceeded 16 ms on five deletes. None exceeded
33 or 100 ms. All corresponding updated stages finished within 16 ms.
Background Metal feedback was zero for 2,000 original and 1,200 revised
frames. The revised 400 inserts and 400 deletes with nonzero feedback
had a post-to-presentation p95 of 27.00 and 26.89 ms respectively.
Those samples do not establish a presentation improvement.

The UI regression checks the whole attributed source after a prefix
shift, a multiline comment with astral text, a syntax toggle and undo.
Both backends passed with Metal validation enabled outside timing runs.
To roll back, revert the foreground comparison in the Cocoa host. The
probe and tests can run separately. Scheme profiles need no changes.

## Large Org and single-line documents in TextKit

B, high. Repeat the [Cocoa input probe](METAL.md) with `--case org`
on the pinned daily Release `ecf74efaf74` (macOS arm64, 2×, 17 pt,
900 × 612 pt, AC power, default profile). The concurrent local plan
and packaging changes are outside the pinned app. Insert `x` before
`Notes`, delete it and repeat above 10,000 bilingual headings. In the
first 200 measured pairs after six warmups, `cf_gui_styles` alone took
82.26 ms median on Metal and 82.69 ms on AppKit. The initial short run
with eight pairs had been closer to 35 ms. Inspect the cost of applying
fonts to the visible groups and clearing styles beyond them as more
lines receive layout. Keep scroll, folds, font fallback and editing
of previously styled lines correct. Check both renderers.

B, high. In the same build with `--case long --warmup 2 --pairs 8
--rounds 1` a single 1 MiB line took 147.28 ms median from event post
to Scheme entry for insertion on Metal and 146.32 ms on AppKit. Delete
took 0.08 ms and 0.93 ms respectively to that stage. Verify layout and
the accepted text before changing the input path. These are synthetic
in-process times. They exclude hardware latency and panel scanout.

### macOS follow-up

`8cd89238331` compares ordered, disjoint foreground runs, bounds stale
font cleanup and lets TextKit finish font substitution once on loading
65,536–262,144 UTF-16 units. Underlines, backgrounds, strikes, folds and
diagnostics keep their full cleanup. Cursor notifications avoid a second
layout while text storage is editing. `6fc3aed6356` sends plain ASCII
typing through `gui-edit` before the native splice if a line extends at
least 32,768 UTF-16 units to either side of point. Selections, paste
and marked text keep their native paths. Ship `gui.scm` with the matching
Cocoa executable. Profiles and command hooks need no changes.

Daily Release `f4fdb50c256`, same Mac, font and window as above. Only
local plan notes and the untracked build directory were outside the
commit. Run the [input probe](METAL.md) with `--case org --case long
--rounds 5 --pairs 40 --period-ms 12`. For each row, 200 insertions and
200 deletions follow six warmup pairs per launch. The table measures
time from synthetic event post to the end of Scheme dispatch, in ms.

| Input | Renderer | Insert p50 / p95 / p99 | Delete p50 / p95 / p99 |
| --- | --- | --- | --- |
| 10,000 headings | Metal | 2.05 / 4.62 / 6.18 | 1.82 / 1.99 / 2.08 |
| 10,000 headings | AppKit | 2.10 / 4.80 / 5.61 | 1.81 / 2.06 / 2.12 |
| 1 MiB line | Metal | 1.31 / 4.70 / 9.50 | 0.95 / 1.04 / 1.08 |
| 1 MiB line | AppKit | 1.30 / 4.27 / 9.22 | 0.93 / 1.07 / 1.08 |

No dispatch exceeded 16 ms. Only 73 of 800 Metal events returned a
nonzero presentation time. All AppKit events had a draw completion.
These runs used a shorter period and fewer pairs than the 25 ms,
200-pair baseline. They verify the fixes under repeated edits. They
do not establish a precise speedup or a key-to-screen latency.
Two earlier trials failed validation before the background window
fixes and are excluded. `check-emacs-ui` also covers a rejected edit,
grouped undo, composition, mirrored frames, scroll and face changes.
Revert the two changes independently to restore the previous behavior.

## Lifetime of typed Scheme views

D, high. Daily Release at `ecf74efaf74` on macOS arm64, with the
pre-existing plan notes and untracked build directory. Open a temporary
file containing `old文😀` and a newline. Define these commands in an
isolated profile, then run them in order.

```scheme
(import (cf extensions))
(define retained #f)
(define-editor-command (try-change v tx) "Change"
  (set! retained v)
  (transaction-replace! tx 0 3 "new")
  (transaction-commit! tx)
  (format "after:~a/~a" (view-read v 0 3) (view-read (current-view) 0 3)))
(define-interactive (try-read ctx) "Read"
  (format "later:~a" (view-read retained 0 3)))
```

The packaged PTY returns `after:new/new` and `Expired command context`.
An immutable view should give `after:old/new` and `later:old`. Its delayed
revision, selection text and line queries must agree even after narrowing,
switching buffers, closing the source and collecting the Scheme heap.
Retaining a view must never retain write permission for a later command.
Check that taking a view of a long file does not copy its entire text.

The regression now reads `after:old/new` and `later:old`. A read-only
handle shares the native draft. A per-command identity gates commits
and never captures the workspace. `core.chez-native` exercises 300
simultaneous handles over 1 Mi characters with less than 4 MiB of Chez
allocation for taking them. After a full collection, six ordinary
queries drained the released handles. `core.extensions` verifies delayed
hashing, Unicode selection, line queries, widening, a process callback,
undo, close and stale writes. Keep `(cf native)`, `(cf interactive)`
and `(cf model)` together on rollback. Existing commands that read
through an old view to see their own writes must request a fresh one.

## Package completion sources

D/E, medium. Daily Release `6fc3aed6356` on macOS arm64. The local
plan notes and untracked build directory are outside the editor. In a
temporary C file enter `中文😀 @du` and request `C-c l TAB` at the end.
With no server or matching local word the picker reports "No matching
completion". A trusted package can register a static snippet. It has
no public entry point to offer a computed replacement of `@du` with
`@due-date` for just this request, with an annotation and documentation.

GNU Emacs 31.1 `-Q --batch`, in the same text, replaces the last three
characters when a buffer-local `completion-at-point-functions` entry
returns `(list (- (point) 3) (point) (list "@due-date"))`. In Rev, check
the equivalent in visible scalar positions, merging with buffer and
server results, preview, cancellation, one undo, error handling and
unloading a package. Verify idle suggestions never start a provider.
The source supplies data. Completion should run the user's selected
replacement through the same edit path as the other sources.

## Inspecting a completion before insertion

E, medium. At `0aec6998c65` in a temporary C file containing `square
squeeze sq`, move to the end and type `C-c l TAB are C-j`. The editor
immediately writes `square`. On `square sq`, `C-u C-c l TAB` also writes
the only candidate without showing it. There is no way to inspect a
truncated candidate or take its expansion to another location without
editing the source first. These PTY checks used the macOS arm64 daily
Release build with idle suggestions off. Separate packaging work in
progress does not affect the command.

Keep plain `RET` and automatic acceptance of an unambiguous result.
Check an explicit picker for one result, matching actions for local and
server items, preview and return to a filtered selection, cancellation,
copy and one undo. In `core.completion`, verify that inspecting a snippet
does not start its prompts or execute server commands or side edits.

Both examples now leave the original bytes alone until insertion.
`core.completion` filters 20,000 server items to 10, previews the last
and checks the restored selection. It checks copy and paste of CJK text,
CRLF, snippet defaults and a server import requiring review. With
`CHEZ_UI_ONLY_EDIT=1`, `check-emacs-ui` also commits marked Chinese
text in the picker, previews, restores the query and undoes on Metal.
Physical candidate windows remain untested. Use `RET` in key macros
that previously used `C-j` to accept a completion. Revert the actions
change to restore that behavior. The profile needs no changes.

## Adjacent transaction edits

D, high. At `62b2bd92792` (daily Release, macOS arm64, existing plan
and build directory excluded), use `define-editor-command` on `abc`.
Insert `[` at 0, replace [0,1) with `A` and insert `]` at 1, all on the
same snapshot. Three of six registration orders save `[A]bc`. The
other three report `invalid text operation`, leave `abc` and return
true from `transaction-committed?`. In a separate run, changing the
text field of the first vector returned by `transaction-edits` to `B`
after registering the replacement changes the saved result to `Bbc`.

Check all orders, one undo, isolated inspections and rejected submits
via `core.extensions`. Keep the existing rejection of duplicate inserts
and edits inside replacements. This is a Scheme command issue. No
keyboard layout or specific display backend is involved.

With the fix, all six orders produce `[A]bc`. Inspecting and modifying
the copy leaves `Abc` after the separate replacement. The PTY regression
also brackets an emoji and a CJK character, checks the final selection
and restores the original bytes with one undo. A failed second submission
in a single command reports false and cannot be retried. Revert the model
change to reproduce. Existing extensions using the edit procedures keep
their interface. See [Typed model API](EXTENSIONS.md#typed-model-api).

## Losing an SSH save reply

H, high. At `0ad59e1979b`, daily Release on macOS arm64, with the
existing plan notes and build directory, used the private loopback
OpenSSH fixture from `check-emacs-openssh` with an extra gate on its
return path. The editor sent `!Xother writer` and a newline. Once those
exact bytes were on disk, the proxy closed the connection before
delivering the reply.

* Type `Y` at point while waiting. `C-x p R` offers to replace unsaved
  changes. Cancel and rescue to a local file to see `!XYother writer`.
  The reader has enough information to acknowledge the preceding save
  without touching that Y or the undo history.
* In a fresh trial, undo the X after the lost reply. The document reports
  clean, yet the server still has X. `C-x p R` silently puts X back.
  Keep the document dirty until verified and preserve that local undo.

Check actual saved bytes, delayed delivery, verification followed by a
new guarded save, an unrelated external change, cancellation, and both
transports. No real remote host or personal SSH settings are needed.

With the fix, `check-emacs-openssh` delays two local replies until the
real file matches the transmitted bytes, then drops the connection.
Verification preserves the later Y and, in a second trial, the undo
of Z. The next explicit save is guarded by the newly verified bytes.
`core.ssh` exercises the same case through the Python helper with
non-ASCII text. `core.remote-editor` covers conflicting contents,
cancellation and invalidated replies. No SSH configuration or protocol
change is required. To roll back, revert the recovery and request code
together and use local Save As before re-reading interrupted saves.

## Client and parser latency, December 26, 2026

F/H, high. On macOS arm64 with the daily Release app at `e008ad26fe9`
and the updated PTY harness, start a private `-nw -Q --daemon` and ask
`buffer/symbols` over a persistent stdio bridge for 1,002, 2,002, 4,002
and 8,002 Scheme definitions. Median times for five requests are 66,
100, 247 and 810 ms. Both the daemon and MCP recompute line numbers
from the beginning for each definition. The daemon parses the document
twice. Verify all lines, names, offsets, backend and revision with UTF-8,
CRLF, two definitions on a line and a datum comment.

Even `protocol/hello` on a ready connection takes about 51 ms. The
detached TTY sleeps up to 50 ms per iteration without watching the
server sockets. Test a burst of requests, two clients, incomplete
messages and terminal input in the same session.

```sh
EMACS_TEST_SYMBOL_BENCH=1 EMACS_TEST_RPC_BENCH=1 \
  python3 test/core/protocol-workflow.py out/daily/revemacs
```

With `0194427c4d5` the symbol medians fell to 52.91, 53.57, 54.90
and 57.03 ms. Adding the POSIX TTY socket wakeup in this change gave
1.44, 2.32, 4.89 and 10.14 ms. For `protocol/hello` run the RPC probe
five times with 200 requests per run. Round-trip p50/p95/p99 in ms
went from 51.07/54.39/60.34 to 0.037/0.062/0.079. Counts over
16/33/100 ms went from 1000/999/0 to 0/0/0. These are local bridge
times including JSON decoding. No Cocoa, network or display timings
are inferred. A 30-minute diagnostics replay ran alongside the checks.
`core.server` also checks an incomplete request, interleaved clients,
prompt cancellation and ordering. Reverting the wakeup leaves the
line lookup independent. No profile setting enables the wakeup.

H, high. On `da46f721da4` with just a new PTY probe, open 100,000
copies of `一🙂line` plus LF in the background. Subscribe on a second
socket and request `buffer/read` followed by `protocol/hello`. Leave the
first response unread as soon as it becomes readable. A hello on the
other socket waits 2,037 ms. The original connection closes after
8,192 bytes of an incomplete JSON line. The server waits synchronously
on responses and on each subscriber. Check that the foreground can
still move point, the peer can reply, and resuming the reader gives
the exact text, the next reply and a valid state update. Also test
disconnects, inactivity, repeated subscriptions and large revisions.

With nonblocking writes, the other socket answered in 0.12–0.15 ms
over five runs. Resuming the reader delivered all 1,200,000 UTF-8
bytes intact, followed by a complete hello and point notification.
The live subscriber set belongs to the transport. The Scheme reporter
remembers one document ID, edit stamp and revision, without retaining
its text. With this file focused, a subscriber and 200 hello calls
per run, five runs gave p50/p95/p99 of 5.26/5.86/8.15 ms with writes
alone and 0.034/0.066/0.093 ms with the reporter change. Neither run
had a request over 16 ms. Same macOS Release build conditions as above.

```sh
EMACS_TEST_RPC_BENCH=1 EMACS_TEST_LARGE_RPC=1 \
  python3 test/core/server-workflow.py --embedded \
  out/daily/revemacs out/daily/share/chez-emacs
EMACS_TEST_SUBSCRIBER_BENCH=1 \
  python3 test/core/protocol-workflow.py out/daily/revemacs
```

The optional large test also holds a socket past the write timeout,
checks a JSON frame too large for the 16 MiB transport and reads a
smaller range on the same connection. Rebuild native and Scheme server
code together on upgrade or rollback. Profiles need no changes.

F, medium. With the C++ grammar from the boundary test, pass 32,766
copies of `int value = 42;` followed by LF (524,256 bytes in total) to
`cf_parse_source` with capacity 131,072. The initial call emits 98,298
spans in about 75 ms. Repeating unchanged input reuses the tree but
walks it again in about 22 ms. Verify exact spans across repeated calls,
small output buffers, multi-byte edits and changing grammar directories.
Keep the input and memory limits explicit.

### Packed syntax spans

Compare the daily Release module from `14611990eef` (identical syntax
source through `7e0c052d74b`) to `a5f6a29b566` plus this change to symbol
classification and cursor traversal. Use macOS arm64, AC power, the
same static Tree-sitter runtime and trusted C++ v0.23.4, Ruby v0.23.1
and Swift 0.7.1 modules. The private PTY replay continued in parallel.
Save a copy of `libchez_text.so` from the old build as `$OLD`, then run

```sh
cmake --build --preset daily --target chez_text
python3 test/core/syntax-bench.py out/daily/libchez_text.so \
  --grammar-dir "$GRAMMARS" --baseline "$OLD" --rounds 10 > syntax.jsonl
```

The two libraries ran in alternating order. Medians in ms, before →
after, include the FFI and span copy. Cold means a fresh grammar and
tree with a warm OS file cache. Append one space, then move that space
from the end to the beginning. The latter invalidates a much larger
region. The hashes cover all packed scalar ranges and style classes.

| Input bytes | Cold | Same input | Append | Move |
| --- | ---: | ---: | ---: | ---: |
| C++ 40,000 | 5.64 → 4.63 | 1.55 → 0.006 | 2.12 → 1.33 | 5.89 → 5.03 |
| C++ 524,256 | 77.97 → 67.88 | 22.02 → 0.038 | 32.32 → 19.92 | 85.98 → 74.05 |
| C++ 288,000 | 100.32 → 88.11 | 24.77 → 0.028 | 82.30 → 68.71 | 106.90 → 93.99 |
| Ruby 240,000 | 89.87 → 77.70 | 23.39 → 0.025 | 28.83 → 17.75 | 98.64 → 89.20 |
| Swift 148,500 | 45.69 → 38.00 | 13.12 → 0.017 | 16.71 → 9.95 | 58.61 → 50.73 |

All spans matched, including 3,600 extra parses of incomplete or
multibyte edits. An earlier eight-round run under higher load gave
87.91 → 132.30 ms for the largest cold C++ case (range 60–271 ms for
the new code). The ten-round rerun recorded thread CPU too, with
77.43 → 67.70 ms in that case. Cold rankings need a quiet machine.
The cost of reparsing after edits is still visible. Large document
painting stays on the viewport scanner. The one-result cache costs
at most 1.5 MiB per loaded language per thread in addition to the
tree, source and symbol metadata. Revert the traversal and cache in
reverse order to restore the former parser, without profile changes.

### Changing the grammar directory in a running session

F, medium. On `ce73f2ac3a5`, daily Release and the same C++ module,
analyze `struct C { int sum(int a) { return a+1; } };`. With document
and stamp fixed, change `CHEZ_EDITOR_GRAMMARS` from the valid directory
to `.`. Fresh analysis reports Scheme and only `C`. The cached pane
still reports Tree-sitter, and project symbols still include `sum`.
Even supplying fresh spans leaves the decorated pane and the same
source in an Org `cpp` block stale. Check all four against fresh
analysis after disabling, switching and restoring an absolute path,
including a return to the same buffer after visiting a second one.

## Extension metadata on text

D, medium. On `6ec1f12f73b` (daily Release on macOS arm64), an async
package can name a set of overlays, but cannot attach independent
metadata to the characters. Editing anywhere inside an overlay removes
the whole mark. A single enclosing changed region also loses untouched
text between two edits. The package stress test passes 120 cycles
without this feature (live heap +353,256 bytes between cycles 20 and 120).

GNU Emacs 31.1 `-Q`, offsets translated to zero-based scalars. Start with
`a中🙂bcd`, mark [1,4) with `task=one`, and `insert` X at 2. The property
survives on [1,2) and [3,5), with a hole for X. Using `insert-and-inherit`
instead marks X too. Put `task=two` on [2,4) and delete that interval.
The two remaining runs of `one` meet at 2 and the next change from 1
is 3. Check ordinary non-inheriting insert, adjacent and overlapping
values, multi-edit batches, narrowing, grouped typing, undo, extension
rollback and unload. Keep file content and syntax overlays independent.

With `c231ea5a786` and `15aedd51472` plus the notes update, run
`core.chez-ranges`, `core.text-properties`, `core.scopes` and
`EMACS_CHEZ_PACKAGE_STRESS=1 ctest --preset daily -V -R '^core\.packages$'`.
The scalar oracle checks 600 sequences of identical emoji, multiple
edits per batch, joined history and inverse ranges. The package tests
use 301 Chinese/emoji-compatible lines and a 300-note limit, verify
intact targets across edits and check removal of properties and keys.
The updated package passed 120 scan/reload/unload cycles (+31,112 bytes
of live Chez heap from cycle 20 to 120). Heap deltas vary with collection
timing. They do not measure process RSS. To roll back, restore the
package before removing the Scheme API and its native range mapping.

## Live Org table references

G1, medium. At `943d3846f54`, daily Release on macOS arm64, open two
temporary Org files. In the first put `| 2 | | |` followed by
`#+TBLFM: $2=vsum(remote(prices-01,@2$2..@>$2))::$3=$2*$1`. In the
second give a heading ID `prices-01`, a two-column table with one header
and data values 6 and 9. On the formula line, `C-c C-c` reports an unknown
table. GNU Emacs 31.1 `-Q` with Org 9.8.13 and the temporary ID location
registered gives 15 and 30. A local `#+NAME: PRICES-01` with a first
row value of 99 wins over that ID for `remote(prices-01,@1$2)` in GNU
Org and also fails here. Check live unsaved values, duplicate IDs,
closed sources, automatic field motion, literal blocks and one undo.
References must never turn a cell into a filename or a network request.

`core.org-table` now checks these two outputs against GNU Org and
replays both in the packaged editor. With 9 changed to 4 but unsaved,
explicit iteration produces 10 and 20. One undo restores the destination.
The source has its own undo history and the saved file still contains 9.
Missing and duplicated IDs also leave preceding tables untouched during
buffer recalculation. The per-command lookup deliberately ignores closed
files even if an ID location is recorded. For rollback, use local table
labels and revert the formula context and grid lookup together. No
profile change is required.

## Project review gaps, December 26, 2026

At `c36314fdbbe`, daily Release on macOS arm64, only local plan notes and
an untracked build directory differed. Use a new temporary directory
with an empty `.chez-project` marker.

* C/F, high. Visit `main.scm` containing `(define before 1)`. Start
  `C-x p r before RET after RET`. While the first question is open,
  change `1` to `2` on disk and restore the original mtime. Typing `!`
  reports one replacement and leaves `(define after 1)` in the buffer.
  Disk still contains `(define before 2)`. Reject the whole review on
  a stale target, including changes to a previously accepted file while
  answering a later question. Cover closed files and undo separately.
* F, medium. Put `(define (square x) (* x x))` in one Scheme file and
  `(square 3) "square" 'square ; square` in another. `M-?` sees the two
  code references. Project regexp replacement also proposes the literal,
  quoted data and comment. With no language server, there is no command
  to apply only the reference matches. Use GNU Emacs 31.1's
  `xref-find-references-and-replace` as the interaction model. Repeat
  with Ruby and mixed scripts. Check review, cancel, one undo, stale
  files and retained local edits. Lexical matches can span unrelated
  scopes, so keep this action separate from semantic server renames.

## Git review gaps, December 26, 2026

At `2a859da85ce` (daily Release, macOS arm64, local notes and build
directory only), use disposable repositories with hooks disabled.

* G2, high. Change a tracked file from `base` to `seen`, open `C-x g`,
  externally write `new!` and restore the timestamp. The porcelain status
  is unchanged. `s yes RET` stages `new!`. Repeat with `seen` staged and
  add `new!` externally. `u yes RET` resets the new index entry to `base`.
  Detect both changes before confirmation, then require a refresh. Repeat
  with `C-c g`, with a partially staged file and during the confirmation.
* G2, high. Add `*.txt conflict-marker-size=3` to `.gitattributes`.
  Merge branches changing one line to `mine` and `theirs`. The result
  contains `<<< HEAD`, `===` and `>>> topic`. Smerge misses the conflict.
  `git-mark-resolved` accepts it unchanged and `git ls-files -u` becomes
  empty. Keep unmerged stages intact until the conflict is resolved and
  saved. Cover customized widths, changed attributes and diff3.

At `3e5b5d936cf`, with the same build and local differences, open a
temporary `git-rebase-todo` containing `pick abcd123 First` and
`pick abcde12 Second` on separate lines. `C-n f` inserts an ordinary
letter, leaving an invalid `fpick`. G2, medium. Provide a mode to edit
the plan while Git owns the interactive rebase. Verify a fixup, order,
abbreviated instructions, barriers, malformed IDs, CRLF, undo and an
empty plan cancellation. Run Git only on a disposable history.

## Org backlinks, December 26, 2026

G1, medium. At `14611990eef` (macOS arm64, daily Release, local plan
and build directory only), open `note.org` at `* Design` with ID `stable`
and CUSTOM_ID `main`. In `org/links.org` write the following.

```org
* ByID
[[id:stable]]
* ByName
[[file:../note.org::*Design]]
* ByAnchor
[[file:../note.org::#main]]
```

`org-occur-link-in-agenda-files` finds only ByID. Keep exact lookup.
GNU ELPA Org 9.8.13 also searches the single stored link. Add a separate
way to collect the unambiguous references together. Verify duplicates,
same-named headings in other files, literal examples, live edits,
same-size disk changes and navigation. Lookup should create no IDs,
visit no unrelated targets and run no code from the files.

With 9,999 unrelated headings, one link per section and one final hit,
repeating the exact lookup takes roughly 49 ms at the PTY. The agenda
scans each file and then scans every section again to search for links.
Check cold and warm timings and record the cache lifetime.

Rerun on `14611990eef` and `e008ad26fe9` with the same Release build
and the benchmark in the second checkout. Each of five PTYs measures
the first exact lookup, then 200 repetitions interleaved with verified
insertions and deletions in the destination document.

```sh
python3 test/core/interaction-bench.py --embedded out/daily/revemacs out/daily/share/chez-emacs \
  --case org-backlinks --idle 0.35 --output backlinks.jsonl
```

| PTY response, ms | Before | With the in-memory inventory |
| --- | ---: | ---: |
| First query, p50 of 5 | 57.25 | 35.88 |
| Repeated query, p50 / p95 / p99 of 1,000 | 48.17 / 56.84 / 81.95 | 7.60 / 8.09 / 8.77 |
| Repeated queries over 16 / 33 / 100 ms | 1,000 / 1,000 / 4 | 0 / 0 / 0 |
| Peak sampled RSS, MiB | 115.6 | 119.2 |

These runs shared the machine with other tests. The warmed speedup
comes with retained syntax and link locations. Recheck exact bytes on
disk and unsaved buffers by running `core.org-backlinks`. The cache
belongs to one set of agenda commands and drops omitted documents on
refresh. Reload the profile to discard it. The additional grouped
`org-backlinks` command is outside this timing comparison.

## Parser and paint boundaries, December 26, 2026

Baseline editor `554c75eb323`, daily Release, macOS arm64. Only the PTY
harness, local plan notes and pre-existing build directory differed.
The C++ grammar was built from tree-sitter-cpp v0.23.4 (`f41e1a0`).
Run the following with an absolute, trusted grammar directory.

```sh
python3 test/core/interaction-bench.py --embedded out/daily/revemacs out/daily/share/chez-emacs \
  --boundaries --grammar-dir "$GRAMMARS" --idle 0.2 --output cpp.jsonl
```

Each trial opens a C++ file with Chinese and emoji, asks for syntax
information, indents a return statement, checks its saved bytes, undoes,
then inserts and deletes at the beginning of the file. Five launches per
row, 1,000 samples per edit direction. Times in milliseconds end at the
PTY response. Syntax information may reuse a tree previously built for
painting. The two columns on the left are the sizes before insertion.

| Scalars | UTF-8 bytes | Full analysis | Info p50 | Tab p50 | Insert p95 | Delete p95 |
| ---: | ---: | --- | ---: | ---: | ---: | ---: |
| 65,535 | 65,542 | Tree-sitter | 3.77 | 0.20 | 4.05 | 4.09 |
| 65,536 | 65,543 | Tree-sitter | 3.65 | 0.20 | 0.18 | 3.26 |
| 65,537 | 65,544 | Tree-sitter | 9.14 | 0.22 | 0.16 | 0.14 |
| 524,280 | 524,287 | Tree-sitter | 71.98 | 0.23 | 0.19 | 0.18 |
| 524,281 | 524,288 | Tree-sitter | 71.04 | 0.22 | 0.18 | 0.18 |
| 524,282 | 524,289 | Scheme | 13.66 | 0.23 | 0.11 | 0.11 |

* High. Type at 65,536 characters. The entire buffer loses syntax
  highlighting. Backspace restores it. Large buffers need bounded
  redisplay work, independent of full-buffer analysis.
* Medium. After one successful C++ parse in a process, passing a missing
  or relative grammar directory to the native parser still succeeds.
  Verify the directory on every request and fall back on a miss.
* Medium. With tree-sitter-ruby v0.23.1 and tree-sitter-swift 0.7.1,
  `def sum(a)` and `func sum(_ a: Int)` disappear from definitions.
  Verify definitions, references, incremental edits and scalar offsets
  with real modules. The native C++ spans also omit primitive types and
  character literals.

## Scheme packages and project navigation, December 26, 2026

Measured the daily Release build on the same Apple Silicon Mac before
and after the changes to `ea7a78a0e99`. Run
`EMACS_CHEZ_TTY_BENCH=1 ctest --preset daily -V -R '^core.emacs$'`
without other tests in parallel. Each cell gives p50 / p95 in milliseconds
for one run. Times end at the PTY cursor-show sequence and exclude Cocoa
and display latency. The queries use a warm filesystem cache.

| Workload | Samples | Pulled version | Revised version |
| --- | ---: | ---: | ---: |
| Missing literal in 128 files, 918,144 bytes | 20 | 9.20 / 11.04 | 5.38 / 9.07 |
| Diagnostics on the same project | 20 | 10.29 / 17.18 | 3.52 / 4.30 |
| Four-term filter on 20,000 lines | 20 | 4.40 / 6.87 | 3.14 / 3.56 |
| Three-term filter on 4,096 paths | 20 | 1.39 / 1.64 | 1.04 / 1.16 |
| Typing in 1,536 Scheme forms | 100 | 2.957 / 4.509 | 0.767 / 1.264 |
| Same Scheme buffer in three panes | 100 | 2.908 / 4.089 | 0.772 / 1.323 |
| Typing in 1,000,000 plain text characters | 100 | 0.055 / 0.109 | 0.057 / 0.095 |

The first project diagnosis took 29.11 ms before and 21.78 ms after.
The index compares fresh disk bytes or a live document revision before
reusing decoded source. Display no longer builds a list of every identifier.
Orderless can stop on the first matching substring without capturing a
continuation for each candidate. Scheduling varies across runs.

Run `EMACS_CHEZ_PACKAGE_STRESS=1 ctest --preset daily -V -R '^core.packages$'`
for 120 cycles of autoload, asynchronous note lookup, reload and unload.
The regression prints live Scheme heap bytes after full collections every
20 cycles. In three Release runs, growth from cycle 20 to cycle 120 was
334,296–334,408 bytes. From cycle 40 to cycle 120 it was at most 4,288 bytes.
An earlier isolated comparison also collected before the first load.
On that fixture, sharing immutable imports reduced growth between cycles
20 and 120 from 24,705,920 to 8,016 bytes. Both measurements exclude native
allocations. Reloading an entire profile with `C-c , R` still creates fresh
mutable top-level bindings. In a separate 60-reload run, cycles 10 to 60
retained about 61 KiB each. Prefer `reload-package` when editing one package.

## Visible rows on Win32 and GTK, December 26, 2026

Run `revemacs --script test/core/desktop-rows.scm` in the checkout
with a graphical build. The fixture submits 32 mixed Latin, Han and
emoji rows with face ranges, using the same calls as the desktop host.
Each value is the median elapsed time in milliseconds for 200 updates
across five Release processes per version. The Windows test used a
hidden Win32 window. The Debian 13 test used GTK 3.24 and Xvfb in WSL.
Compare versions on the same backend. The test includes text shaping
and publishing the rows. It excludes document traversal, input
processing and screen presentation.

| Update | DirectWrite before | DirectWrite after | Pango before | Pango after |
| --- | ---: | ---: | ---: | ---: |
| Edit a row and restyle another | 241 | 26 | 136 | 9 |
| Scroll by one line | 238 | 17 | 133 | 5 |
| Replace all visible rows | 237 | 234 | 133 | 134 |

Each pane retains its last visible rows. Reuse requires a matching
logical line, UTF-8 slice and relative face ranges. After an edit
above a retained line, the new frame supplies its absolute offsets.
Changing the font or palette invalidates reuse. Run the
`core.desktop-rows` test to check these rules without a display.

## Org reference for Rev Emacs, December 22, 2026

The compatibility target is [GNU ELPA Org 9.8.13](https://elpa.gnu.org/packages/org-9.8.13.tar)
(`org-version` reports `9.8.13-e24d7f`), run under GNU Emacs 31.1 on
Apple Silicon. The reference tarball has SHA-256
`58b0d27649837d4053ff57e13165f3468b07e6b835ff46100b4caf6b0098f1e9`.
Keep this version pinned for comparisons. Record any change of reference
and regenerate expectations before interpreting differences as regressions.

Use an unpacked release as ORG_SOURCE. Check the load path as well as
the version so the system Org library cannot silently become the reference.

```sh
emacs -Q --batch -L "$ORG_SOURCE" --eval "(progn (require 'org) (princ (org-version nil t)))"
GNU_EMACS="$(command -v emacs)" ORG_SOURCE="$ORG_SOURCE" \
  python3 test/core/org-options-workflow.py --embedded out/daily/revemacs out/daily/share/chez-emacs
python3 test/core/org-reference.py "$(command -v emacs)" "$ORG_SOURCE" > org-commands.tsv
```

The second command compares the same four formula tables with both
editors. Without ORG_SOURCE, CTest compares Rev against the recorded
results. The source tests also check the 71 names returned by
`(mapcar #'car org-startup-options)`, line visibility and numbering.
See [Org coverage](ORG.md#upstream-comparison) for differences that a
name check cannot detect. Only the GNU reference process runs Elisp.

The third command compares names against Rev's bundled profile after a
daily build. On December 23, 2026, the GNU process loaded 725 interactive
`org-*` commands from the pinned tree. Rev registered 670 of the same
names and lacked 55. Among them, 123 of 137 commands from org-agenda.el
and 74 of 74 from org-table.el had exact name matches. The
[inventory script](../test/core/org-reference.py) lists the modules it
requires. It includes their dependencies, filters out unloaded autoloads
and keeps compatibility aliases. Commands exposed through other names
can have similar behavior. Matching names still require behavioral tests.

Add `--extended` to include optional modules such as org-colview,
org-habit, org-timer, org-lint and org-mouse. Keep this second sample
separate so changes in loaded modules do not inflate the historical
comparison. The expanded sample currently has 827 commands, with
710 same-name matches including 29 of 30 in org-colview and 8 of 8 in
org-timer. The base sample excludes these optional modules.

### Differential task and display checks

The same pinned reference is used by the optional differential PTY tests.
Set `GNU_EMACS` to the unmodified GNU executable and `ORG_SOURCE` to the
unpacked 9.8.13 directory. Each case creates an isolated home.

```sh
export GNU_EMACS ORG_SOURCE
cmake --build --preset daily
ctest --preset daily -R '^core\.(org.*|indirect|info)$' --output-on-failure
```

As of December 23, 33 workflow scripts use the pinned source when
`ORG_SOURCE` is set. Some compare text, point, outline visibility or
dates. Others read upstream data such as the Info manual and the entity
catalog. The ordinary build needs neither a GNU executable nor the tarball.
Keep the two runs separate when recording results.

The column-view fixture compares twelve complete dynamic tables, including
row and tag filters, formulas, CJK widths and links. It also edits the
source through the grid, changes column order and rejects stale edits.

The agenda fixture compares the edited source after changing the hours and
minutes of individual occurrences. It also checks the ordered results of a
two-block agenda with a duration budget, reversed priority order and an
entry limit. Clock checks compare the four messages for overlap, gap,
short and long records. The stopwatch suite fixes elapsed time at 70
seconds for six text and point comparisons and checks two changes to a
region. Rev deliberately handles an existing sign as part of the field
during recalibration. See [timers](ORG.md#stopwatch-and-countdown).
The AppKit test exercises preview, priority and undo in a temporary home.

Compare visible line starts in five initial states and three subsequent
TAB states each, exact buffers for ten TODO transitions, four cookie
updates, eight repeating tasks and four multi-paragraph footnote operations,
plus counts for eight agenda days. The footnote fixtures also run with CRLF.
The table suite compares 24 additional formula buffers and nine structural
operations, including absolute reference changes on row and column moves.
The Babel suite runs 12 fixed examples with GNU Org and Rev. It uses only
the trusted test sources in the repository and a temporary working directory.
The Rev side also tests four persistent child interpreters and cancellation.
The export suite compares included and excluded content with execution
disabled, including the four Babel `:exports` modes. Its Rev-only cases
cover local site publication, scopes, output races and region replacement.
It compiles article and slide PDFs when XeLaTeX, xeCJK and Beamer are
installed. The Cocoa test also requests rendered formula images when
LaTeX and dvipng are available.
Org normalizes month overflow. January 31, 2028 plus one month lands
on March 2, 2028. Keep the literal expected buffers in CTest so local
testing can run without GNU Emacs or a network connection.

## Embedded editor on Apple Silicon

Release, Chez 10.4.1, local filesystem. Reproduce with the same PTY
driver as `core.emacs` from the checkout after building the daily preset.

```sh
EMACS_CHEZ_TTY_BENCH=1 python3 test/core/chez-tty.py --embedded \
  "$PWD/out/daily/revemacs" "$PWD/out/daily/share/chez-emacs"
```

### Background tasks and Org, December 21, 2026

Release build on Apple Silicon, Chez 10.4.1. The command above gave
these PTY input-to-cursor-show times in milliseconds. Each input row
uses 100 samples after ten warmups. Searches use twenty warm queries.

| Workload | p50 | p95 |
| --- | ---: | ---: |
| 24 buffers | 0.030 | 0.035 |
| Scheme syntax and gutter | 2.610 | 3.725 |
| Three panes with syntax | 2.628 | 3.730 |
| Million-character line | 0.040 | 0.056 |
| Million-character line with a build | 0.038 | 0.059 |
| 4,096 file picker | 1.25 | 2.71 |
| 20,000 line picker | 3.95 | 4.29 |

A second run used a 132 × 20 PTY, a one-line Scheme file and one ASCII
keystroke per redraw. Input took 0.040 ms p50 and 0.051 ms p95 before
starting a formatter that waits two seconds, then 0.044 ms p50 and
0.058 ms p95 during the wait. Each burst comprised 110 characters
with the first ten discarded. Cancelling the process with `C-g` and
saving preserved all 220 characters. Display hardware, physical input,
network latency and idle completion are outside these measurements.

The integration tests use a real clangd when available. An offline
protocol fixture substitutes for Racket. The SSH test replaces only
the local SSH executable and runs the shipped remote helper against
temporary files. It does not establish a network connection.

### Workbench profile and .scm sources, December 20, 2026

Release build with 45 Scheme libraries. From a fresh process, the
first cursor-show sequence for a one-line Scheme file on a 120 × 18 PTY
took 60.35 ms p50 and 63.32 ms p95 with `-Q`. With the personal profile,
local preferences and theme discovery it took 62.43 ms p50 and 64.83 ms
p95. The measurement started before PTY creation. Each run used the
same temporary state directory and file, alternating the two profiles
for 22 runs each and discarding the first two of each. These are warm
filesystem measurements. No dashboard or external service was opened.

The driver above exercises the bundled profile in a 90 × 12 PTY. Times
in milliseconds measure input through receipt of the cursor-show escape.
They exclude terminal rasterization, physical keyboards, display latency,
idle suggestion delays and AppKit. The project file query now uses
`ctlgscm 3709 !old` to match the renamed fixtures.

| Workload | Samples | First | p50 | p95 |
| --- | ---: | ---: | ---: | ---: |
| 24 buffers | 100 | — | 0.030 | 0.035 |
| Scheme syntax and gutter | 100 | — | 2.605 | 3.543 |
| Same source in three panes | 100 | — | 2.571 | 3.522 |
| 16 characters | 100 | — | 0.033 | 0.051 |
| Million-character line | 100 | — | 0.037 | 0.041 |
| Same line, mirrored | 100 | — | 0.048 | 0.059 |
| Same line, narrowed | 100 | — | 0.036 | 0.044 |
| Same line, background job | 100 | — | 0.036 | 0.056 |
| 4,096 project paths | 20 | 14.21 | 1.19 | 2.46 |
| 20,000 lines | 20 | 8.46 | 3.81 | 4.16 |
| Diagnostics, 128 files | 20 | 20.60 | 7.90 | 8.01 |
| Search, 128 files | 20 | 9.22 | 7.59 | 7.68 |

The Cocoa workflow posts key events to AppKit windows in the embedded,
packaged and source builds. It checks Option-arrow word motion, backward
extension, typing over a selection, `C-x u`, IME marked text, theme
changes, file browsing and multi-buffer editing. The terminal workflow
uses real PTYs with both common erase settings and temporary clipboard
programs. These checks leave the user's general pasteboard untouched.

### After retiring the Elisp host, December 20, 2026

The same Release PTY driver with the bundled Workbench profile and
automatic suggestions enabled produced the following milliseconds.
It measures input through the cursor-show escape on a 90 × 12 PTY,
after 10 warmups. These continuous keystrokes exclude the idle delay
for suggestions, physical input, terminal rasterization and Cocoa.

| Workload, 100 samples | p50 | p95 |
| --- | ---: | ---: |
| 24 open buffers | 0.028 | 0.034 |
| 35,328 Scheme characters with syntax and gutter | 2.592 | 3.718 |
| Same source in three panes | 2.572 | 3.595 |
| 16 plain characters | 0.032 | 0.044 |
| Million-character plain line | 0.036 | 0.044 |
| Same line, mirrored | 0.043 | 0.050 |
| Same line, narrowed | 0.033 | 0.040 |
| Same line, sleeping build | 0.033 | 0.043 |

| Query, 20 repeats | First | p50 | p95 |
| --- | ---: | ---: | ---: |
| 4,096 project files | 13.02 | 1.14 | 1.19 |
| 20,000 lines | 8.14 | 3.81 | 4.21 |
| Diagnostics, 128 files | 20.33 | 7.78 | 7.90 |
| Literal search, 128 files | 8.98 | 7.45 | 7.63 |

Syntax analysis still dominates the smaller styled buffer. The large
plain-text case bypasses that work. The service, action and language
PTY tests use isolated projects. The AppKit probe also exercises font
reset, tab restoration, completion, undo and sidebar clicks. In the
completion test, collapse the selection before inserting at the end.
Inserting into a different explicit range can leave the old selection
active and correctly send Tab to indentation.

### Workspace and source display, December 2026

A Release run with the bundled profile, local grammars available to
the Python parser test and precompiled Chez libraries produced the
following PTY samples in milliseconds. The driver sends a single ASCII
character and waits for the cursor-show escape. It drops 10 warmups
and reports the 50th and 95th of 100 sorted samples. These exclude
hardware key handling, terminal rasterization and Cocoa display.

| Workload | p50 | p95 |
| --- | ---: | ---: |
| 24 open documents, editing one | 0.029 | 0.037 |
| 35,328 Scheme characters with colors and line numbers | 2.486 | 3.482 |
| Same source shown in three nested panes | 2.529 | 3.544 |
| 16 characters, single pane | 0.030 | 0.033 |
| 1,000,000 characters, single pane | 0.034 | 0.041 |
| 1,000,000 characters, mirrored | 0.040 | 0.049 |
| 1,000,000 characters, narrowed to 32 | 0.031 | 0.035 |
| 1,000,000 characters, background job | 0.038 | 0.043 |

The uncompiled run of the same workload measured 0.034 ms p95 for
24 documents and 3.668 ms for the three-pane source case. Syntax
analysis is shared by visible panes with the same revision. It is
still synchronous on each edited revision. The million-character
plain-text case bypasses source analysis. This earlier build skipped
automatic coloring beyond 65,536 accessible characters.

The 4,096-file chooser opened in 11.49 ms. Warm filtering measured
1.07 / 1.27 ms p50 / p95. The 20,000-line picker opened in 6.92 ms
with warm filtering at 3.83 / 4.00 ms. Project diagnostics and literal
misses over 128 files measured 7.91 / 8.80 and 7.53 / 7.95 ms after
initial scans of 19.71 and 8.03 ms.

Batch startup regressed as the Scheme libraries grew. A source-loaded
batch quit reached a median of 152.33 ms for 11 processes. To compare
the two ways of loading the same libraries, launch each command 11 times
from the checkout and pipe the same three input forms into each process.

```sh
printf '(insert-text "ok")\n(show)\n(quit)\n' | out/daily/revemacs -Q --batch
printf '(insert-text "ok")\n(show)\n(quit)\n' | out/daily/revemacs --script scheme/native.scm @embedded
```

The first command with the bundled library took 34.89 ms median. The
second loaded the same sources and took 144.90 ms. The timer includes
process launch, initialization, executing the forms and exiting. Both
used the bundled profile with no personal profile override. Build all
libraries together to keep generated identities consistent, then
concatenate their compiled objects. Loading user profiles from source
keeps command replacement and failed reload recovery independent of
the library build.

### Regression cases worth keeping

* Use a 24-document grouped replace, undo, redo and save. Open a document
  between undo and redo, seek it and step through the older frames.
  The 81-buffer test checks that moving the live cursor detaches a shared
  draft. Merely comparing saved bytes misses that failure.
* After splitting, replace one scalar before a selection containing an
  emoji in a second pane. A Cocoa edit notification for typing a single
  letter included five unchanged characters. Treating the whole range as
  replaced collapsed the other selection at zero. Trim the unchanged
  prefix and suffix for marker updates. Use UTF-16 ranges for AppKit.
* Hide one project shell after setting a variable, start a second shell
  and switch back. Test both process identity and the variable. In
  parallel, stop one build and inspect the other project's output.
* Exercise a definition lookup after an emoji in a file whose path
  contains Chinese text. Check definition navigation, unsaved diagnostics, completion,
  undo and reconnect with a real clangd. For formatting, make a test
  tool write text and then exit unsuccessfully. Compare the original
  bytes and the still-unsaved user edit.
* Configure once with both `EMACS_CHEZ_TREESITTER` and
  `EMACS_CHEZ_PRECOMPILE` disabled. Run `core.emacs` from that build.
  This caught a missing size declaration masked by the parser header.
  Separately, set `EMACS_TEST_GRAMMAR_DIR` to a trusted directory with
  a Python grammar for the incremental parse and undo test.
* The Cocoa probe posts local events to the development executable,
  module host and packaged app. It simulates marked text and
  invokes text input methods. A real candidate window, physical layouts,
  focus switching between applications and long editing sessions remain
  manual checks.

### Earlier measurements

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
`out/daily/revemacs -Q --batch` with `(quit)` on stdin measured 80.7 ms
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

## Stage edits by document

[edit-drafts.scm](cf/edit-drafts.scm) owns the private handles for a
command or history step. Reads borrow the live handle until a write
creates a branch. Copying from a different buffer always reads its
original text, even if that source has already been edited in the batch.
A move needs a private view but does not create text history.

Publish only the staged slots after validation and any precommit callback.
An exception or nonlocal exit releases their private handles. A review
that leaves a document unchanged preserves its mark. Commands still
submit every peer, including those with no edits.

From the checkout root, run the following benchmark with Chez to check
how unrelated open buffers affect one targeted edit followed by undo.
The measurement excludes opening files, rendering and saving.

```sh
chez --script test/core/chez-transaction-bench.scm out/daily/libchez_text.so
```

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

[edit-history.scm](cf/edit-history.scm) stores the previous draft and
anchor only for slots whose revision changed. Opening a document takes
no copies of it in history. Closing one renumbers surviving entries.
Each group has a stable identity for guarded Agenda undo. An independent
buffer can skip newer groups. Overlapping groups impose an order in
both directions. A fresh edit prunes dependent redos transitively.
The native suite checks joint changes and closure, and compares 1,800
random operations with three independent string histories.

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
scanner now tracks pending datum comments and nested delimiter pairs.
Indexing, highlighting, structural selection and indentation share the
same lexical bounds for Scheme and Racket. Indentation reads a bounded
prefix which can start inside a multiline literal.

The PTY workflow copies cf/hooks.scm, locates a nested expression, selects
and narrows it, wraps it in a call to not, undoes, redoes and saves. It
checks every byte against the expected single replacement and loads only
the temporary copy in a fresh Chez process to verify the changed behavior.

## Measuring range costs

From the checkout root with the editor-off build configured, run

```sh
cmake --build out/chez-only -j 6
ctest --test-dir out/chez-only --output-on-failure
out/local/chezscheme/10.4.1/bin/chez --script test/core/chez-narrow-bench.scm out/chez-only/libchez_text.so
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
`core.vt-width-parity` checks every range against the tracked plain-text Unicode data.
For intentional changes, regenerate a candidate with
`cmake -DINPUT=admin/unidata/terminal-widths.txt -DOUTPUT=out/widths.inc -P cmake/VTWidths.cmake`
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
