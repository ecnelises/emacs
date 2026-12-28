# Buffer storage migration

> **Historical engineering notes.** The Elisp application described below
> was retired after `ebf0fa2e4ea`. See [README](README.org) for active builds,
> [Scheme editing](scheme/DAILY.md) for extension APIs and
> [Workbench](scheme/WORKBENCH.md) for personal package migration.


The editor no longer stores a Gap Buffer. Indexed text and binary edits
publish Rope versions. Bootstrap and unindexed writers use a [contiguous
raw allocation](#byte-positions-in-raw-storage). Earlier measurements
below describe their original implementations, including split layouts.

The first consumer of [the C++23 API](src/core/buffer.hpp) is the editable
range in `emacs-remote`. Its only published text is a persistent rope.
The local editor publishes full Unicode versions without carrying
a split position between edits. Its Lisp snapshots and
the C++ buffer use the same leaf, index and edit implementation in
[snapshot.cpp](src/core/snapshot.cpp).

## Ownership and coordinates

The editor has one publication rule for splices. A complete candidate
supplies its own lengths and replaces the previous raw view. With no
candidate, only an unindexed writer or bootstrap can stage a raw splice.
In both cases the editor updates point, markers, undo and change hooks. Decoders insert
at the view's point and leave it before the inserted text. Case maps,
translations, substitutions and transpositions have no second copy
step. Reacquire native pointers after publishing a version.

The private mapped allocator for large raw views is independent of
Rope ownership. [Binary views](#editing-binary-views) share the directory.
Fresh unibyte buffers start on that same directory. An explicit raw view request
can still materialize the whole buffer. Once initialized,
`prepare_unindexed_write` and `reserve_unindexed_splice` reject a live
text or binary root before reserving writable space. Conversion failure
cannot silently demote an indexed document through these entry points.
The editor no longer selects a different publication path based on
its allocator or byte-combining debug flags.

The [session profiler](EVOLUTION.md#continuous-latency-events-cmake-editor)
attributes full raw copies to the request in `buffer.c`. The reasons
are `swap`, `partial-snapshot`, `explicit`, `index-conversion`,
`multibyte-switch`, `unindexed-write` and `edit-reserve`.
Growth of an existing allocation cannot request another view.
These counters do not measure internal leaf copies
or retained memory.

On macOS arm64, both sizes below stayed deferred with zero recorded
whole-document copies. Each run replaces 4,096 scattered ASCII characters
with Han characters, checks byte coordinates and searches forward by
regexp and backward by literal string. Measurement starts after loading
and publishing the initial root.

```sh
for mib in 100 1024; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/raw-view-benchmark.el \
    --eval "(core-benchmark-raw-views $mib)"
done
```

For a regression check run the Terminal editor with
`-Q --batch -l test/core/transaction-benchmark.el --eval '(core-benchmark-direct-splice 100)'`.
Three alternating macOS arm64 processes per build each measured the
median of seven trials of 200 distant insert/delete pairs. At
`b1b866de1ab` they took 2.141, 2.097 and 2.047 ms. With the single
publication path they took 2.087, 2.062 and 2.076 ms. Both builds
kept the 100 MiB document deferred and recorded no materialization.
The timings overlap.

* A single writer owns a `Buffer`. It publishes a new immutable root and
  a monotonically increasing revision after each commit, undo, redo or reset.
  The owner must serialize calls to the buffer, including acquisition of
  snapshots. Readers can independently retain a captured `Snapshot`.
* A snapshot holds a shared `TextStorage` and its revision. Taking a
  snapshot retains the root without walking its pages. A reader can keep
  it after the buffer goes away. `read` copies a half-open character range.
  `span` borrows bytes from one leaf at a byte offset. Retain the storage
  throughout use of the span. EOF yields an empty span.
* A `Transaction` owns its replacement strings. Insertions, deletions and
  replacements use ascending, nonoverlapping, zero-based Unicode scalar
  ranges on one starting version. A stale revision or a different root
  rejects the entire transaction. The splice builder validates UTF-8
  and checks the byte limit before constructing the candidate. Invalid
  input leaves the current root and undo history intact.
* Each successful batch occupies one undo slot. Undo restores the exact
  old root under a fresh revision. Redo restores the successor in the
  same way. A proposal made before the reverted edit stays stale.
  A divergent commit keeps the previous child available at the fork.
  Failed commits leave all paths intact. Reset clears every path.
  The default limit is 64 historical roots across all paths. Retained
  bytes depend on sharing and snapshots held by other readers.

### Live editor writer ownership

`check_buffer_writer` guards text change preparation before modification
hooks. Direct insertion, deletion, replacement, decoding, buffer swaps,
mode conversion and undo paths that bypass or precede preparation also
check the owner. Lisp transaction entry points check before grouping
edits. These checks concern text edits. Lisp still shares mutable
objects, including markers and buffer-local variables. Worker code
should operate on immutable inputs and private results.

`cf-emacs-edit-async` branches the captured storage without source
access for the compute callback. The worker validates the proposal and
copies its strings to a private descending batch. It returns a tagged
result with its own error data. Commit reuses the existing revision,
narrowing, undo, hook and rollback checks.

The main thread registers a dormant one-shot timer and allocates a
deferred call cell in the worker's traced fields. At exit, while still
holding the interpreter lock, the worker links the cell into
`pending_funcalls` without allocating or executing Lisp. Registration
after exit queues the same notification immediately. Both paths write
one byte to a nonblocking pipe. The main thread opens one pipe lazily
for the process lifetime. Only its wait mask includes the read end.
A full pipe already guarantees a wakeup. The bytes carry no Lisp
objects, identifiers or counts. Draining them cannot drop a callback.

The deferred call arms the one-shot timer in the normal main loop.
Timer dispatch handles profiling, redisplay and cancellation, and only
joins a finished worker. Delivery clears the timer function so the
recent timer history cannot retain the worker and its input snapshot.
Windows and systems without a selectable pipe keep the 10 ms polling
fallback. Cancellation suppresses delivery and leaves computation
running. Lisp execution still shares the interpreter lock.

Using the updated benchmark file on macOS ARM64, each worker waited
2 ms before recording a timestamp and returning a single insertion.
The editor waited in `sleep-for` for 40 ms per sample. Elapsed time
ends at callback entry, including validation, scheduling and commit.
The 41 samples exclude initial thread creation and screen presentation.

| Batch host | P50 ms | P95 ms | Max ms |
| --- | ---: | ---: | ---: |
| Terminal c95ae4089bc | 10.006 | 10.102 | 11.833 |
| Terminal with notification | 0.108 | 0.167 | 1.843 |
| Cocoa with notification | 0.098 | 0.194 | 1.118 |

On macOS ARM64 Terminal, 32 workers read the final character of a
100 MiB ASCII body followed by one Han character and proposed different
replacements on the same revision. One committed, 31 received stale
snapshot errors, and the profiler recorded no Rope materialization
during submission and delivery. One undo restored the original tail.
This tests revision races under the Lisp runtime lock. Native parallel
readers have separate core tests.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  -f core-benchmark-worker-delivery -f core-benchmark-snapshot-workers
```

### Publishing a complete edit

Insertion, deletion, case mapping, substitution, translation,
transposition and UTF-8 promotion publish a complete successor with
one argument. The root supplies both lengths. The raw adapter sets
its two split coordinates to the full end, even through a narrowed
indirect view. Only an operation that needs writable space chooses a
new internal split. A first capture of an unindexed layout can still
retain the original split. An empty decoded fragment can bind a version
without invalidating input staged in an empty buffer.

Run the following with each Terminal executable on macOS arm64.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-direct-splice 100) (core-benchmark-transpose 100))'
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-direct-splice 1024)'
```

At 100 MiB, three processes per build ran in old/new, new/old,
new/old order. The median for 200 distant insert/delete pairs went
from 2.003 ms at 7ed27990ff5 to 2.004 ms. The median exchange of
unequal ends with 32 fixed markers took 0.027 and 0.025 ms across
nine trials per build. All exchanges left the raw view deferred.
At 1 GiB one process per build measured 6.941 and 6.504 ms for the
edit pairs. Each splice benchmark takes the median of seven trials
and rejects any recorded materialization. These timings do not
establish a speedup.

### Bounded transaction construction

`emacs_rope_edit_bounded` accepts ascending splice ranges and two byte
limits. The standalone writer limits the final root. The live editor
also limits each descending step because hooks can observe those
intermediate versions. A restricted root without an enclosing document
index has less room by the bytes outside the restriction. For example,
removing 𠀀 at the beginning of an eight-byte document and inserting é
at its end yields six bytes. A right-to-left commit temporarily needs
ten. A final limit of six permits the standalone commit. A live step
limit of nine rejects the batch before the first hook.

When the original bytes plus all replacements fit both limits, the
builder skips extra byte lookups. Otherwise it validates the ranges and
UTF-8, then subtracts the removed bytes using the original scalar index
and checks each addition against the remaining capacity. A rejection
allocates no candidate and leaves marker positions, revision and both
history directions unchanged. Invalid encoding still reports an invalid
edit. The separate single-fragment adapter checks the byte span before
sharing leaves. Transposition keeps its existing size-preserving path.

Immediate Elisp edits and branches validate the caller's ascending
vector without allocating a second set of strings. The native builder
rechecks the input and completes the immutable candidate before any
modification hook. A callback may overwrite the proposal and run GC.
The candidate and delta array supply all subsequent reads. Reviewed,
queued and multi-buffer proposals retain the private descending list
because their source strings can change before the native call.

Run these commands against matching builds of the core and editor,
including the matching compiled service Lisp for each build. Use the
same benchmark sources on both revisions.

```sh
cmake --build out/core --target buffer_bench
for size in 1 16 100; do out/core/buffer_bench "$size" limit; done
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(dolist (branch (quote (nil t)))
            (core-benchmark-edit-vector 1 4194304 branch)
            (core-benchmark-edit-vector 1024 32 branch))'
```

On macOS arm64, the standalone benchmark replaces the middle character
of 前𠀀後 with a prebuilt ASCII payload and caps the result at the payload
size. Median of three processes, each averaging five rejected commits,
in milliseconds for 1, 16 and 100 MiB respectively, fell from
0.227, 3.759 and 22.730 to 0.154, 2.471 and 15.445. The transaction
still owns its input and scans it for scalar count and validity.

Terminal medians across three processes per build, each taking the
median of seven trials with GC before timing. The process order was
old/new, new/old, old/new. Each row replaces one ASCII character per
edit with the specified number of copies of 𠀀. String bytes count
new Lisp string payload via `memory-use-counts`, excluding the existing
proposal, native Rope allocations and other Lisp objects.

| Operation | Edits × scalars | 20b1ab52a48 ms | Vector ms | Old string bytes | New string bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Commit | 1 × 4194304 | 7.318 | 6.857 | 16777217 | 1 |
| Branch | 1 × 4194304 | 7.203 | 6.875 | 16777216 | 0 |
| Commit | 1024 × 32 | 1.806 | 1.755 | 132096 | 1024 |
| Branch | 1024 × 32 | 0.106 | 0.088 | 131072 | 0 |

The remaining live string bytes are consistent with one small undo
payload per removed character. This change does not unify the editor's
hook-aware rollback with the standalone writer's history.

### Selection replacement

After command resolution, `command-execute` dispatches marked commands
to `delete-selection--execute`. A change group covers deletion and the
interactive command, including argument acquisition. Failure cancels
the group and restores point and mark in the original live buffer.
Commands that cancel silently must signal quit or error to roll back.
Changes in other buffers, register and kill ring updates, and external
hook effects remain outside this group.

Ordinary paste skips the selection comparison. For mouse selections,
`internal--region-equal-string-p` checks character and byte lengths
and compares successive reader spans against the kill ring string.
The comparison ignores properties, allocates no region string and
checks for quit at least every 64 KiB. Equal mouse selections still
require a linear scan.

Terminal batch medians over seven trials, replacing a selection of
four-byte characters with one character, before (13c64ed4b85) and
after the dispatch change. The allocation column measures the delta
in string data reported by `memory-use-counts`, excluding setup.

| Selection | Mouse match | Before ms | After ms | String data before → after |
|---|---|---:|---:|---:|
| 16 MiB | no | 0.231 | 0.014 | 16 MiB → 0 |
| 100 MiB | no | 2.908 | 0.028 | 100 MiB → 0 |
| 16 MiB | yes | 0.568 | 0.367 | 16 MiB → 0 |
| 100 MiB | yes | 4.043 | 3.722 | 100 MiB → 0 |

Run the same benchmark file against each build with its matching Lisp.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(dolist (mouse (list nil t))
            (core-benchmark-selection-paste 16 mouse)
            (core-benchmark-selection-paste 100 mouse))'
```

### Local redo branches

Use `M-x undo-redo-branch` after undoing alternate edits at the same
position in history. The picker shows character counts and positions
without extracting the edited text. Elisp can save a token from
`(undo-redo-branches)` and pass it to `(undo-redo-branch token)` at
that fork. Compare tokens with `eq`. Tokens are opaque and local to
the live undo log. They expire when records are collected. No changes
are needed for existing `undo-redo` callers or Scheme clients.

The editor follows `undo-equiv-table` from the newest redo group
toward older siblings. A weak table on the base buffer associates a
replayed inverse with its original destination. Indirect views see the
same choices. A second weak table gives equivalent records the same
token, so repeated visits do not duplicate menu entries. These tables
are allocated on demand. Ordinary edits and undo do no extra indexing.

Each selection uses `primitive-undo` inside an atomic change group and
keeps its generated inverse. Shared Rope fragments, text properties and
marker adjustments therefore use the same restoration code as linear
undo. Replay respects narrowing and rejects stale choices. Region-only
undo records are excluded. Arbitrary custom undo functions remain
responsible for their own external side effects. The log is governed
by the editor's undo limits, independently of the C++ writer's edge
budget. Enumerating alternatives costs time proportional to records
visited. There is no separate persistent branch database.

`core-snapshot-undo-branch-walk` compares 1,800 deterministic actions
with a flat-string tree including 327 branch selections. Run the probe
below with the same benchmark file on each Terminal build.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-redo-branch 16)'
```

On macOS arm64 ordinary redo at 3e997a4cd0d took a median 6 µs for
a styled 16 MiB insertion over nine trials. Listing the single choice
and replaying it with a retained inverse took 7, 8 and 7 µs across
three runs of nine. Both paths kept the raw view deferred. This
probe excludes the interactive picker and deep history traversal.

### Branches and replay

`Buffer branch (source.snapshot ())` creates a separate writer at revision
1 with a fresh root identity sharing the immutable page directory. Create
transactions from the branch's own snapshot. A transaction for the
source is stale on the branch even when the revision numbers match.
Transfer snapshots by value to readers. Only the writer thread may
touch the corresponding Buffer, View or Marker. Elisp and Scheme
entry points have not changed. The standalone API does not replace
the editor's property and hook-aware undo system.

Within a single writer, `redo_branches ()` lists the current node's
children in most recently undone order. Pass an ID to `redo (id)` to
select a child. Plain `redo ()` takes the first choice. IDs are original
commit revisions local to one writer. Zero, siblings of the current
node, deeper descendants and pruned IDs are rejected without changing
the revision or moving markers. Use a fresh snapshot for the next
transaction even after returning to a known node.

Each edge holds one shared destination root, edit deltas and weak
position records. Undo reverses the edge and puts it after its undone
descendants. Redo reverses just the chosen edge. This preserves the
oldest undone leaf at the front of the redo deque. When the total
budget is reached, a new edit drops that leaf first. With no undone
edges it drops the oldest ancestor. Scanning for a branch and removing
an interior edge can take linear time in the history limit. The limit
of zero used by the remote writer disables all history.

`core.buffer` compares 12,000 seeded operations at four history limits
with an explicit tree of flat strings. Separate checks cover shared
leaf identity, Unicode marker offsets, narrowed views, transposition
and stale transactions. Rebuild `buffer_bench` and run
`out/core/buffer_bench 100` three times. Each trial makes 100 siblings
by editing and undoing at the same root. On macOS arm64 the median
of the per-process means at 02d32ceffb5 and with bounded branching
was 6.57/6.87 µs per edit, 0.057/0.039 µs per undo and 0.027/0.029 µs
per default redo. Both copied 42 bytes per insertion on average with
203.4 MiB median peak RSS. These measurements cover the standalone
writer. The local editor uses the hook-aware replay path below.

`core.snapshot-readers` runs two concurrent branches against a retained
version while the writer performs 1,200 seeded edits around a leaf
boundary. It compares bytes, scalar and UTF-16 indexes with a flat model.
For sanitizer checks configure separate builds with both C and C++ flags
`-fsanitize=address,undefined` or `-fsanitize=thread`, then run CTest
with `-R 'core.(snapshot|buffer|jank)'`.

Build the `buffer_bench` target and run `out/core/buffer_bench 1024`.
On this Mac, 100 local insertions each followed by undo, redo and undo
copied a mean 42 text bytes per insertion for both 100 MiB and 1 GiB.
For 1 GiB, capture averaged 3.17 ns and commit 21.07 µs. Peak RSS was
2067 MiB including the initial mapped input and the indexed copy.
This measures the standalone writer after initial loading. The editor's
raw decoder and compatibility materializations remain separate work.
For `buffer_bench 1 10000`, restricting weak local marker saves to
touched intervals reduced mean undo from 74.55 to 42.58 µs. The
earlier run performed a single undo per edit without the redo check.

### Mixed-width character and byte seeks

After locating the leaf and checkpoint, the immutable reader counts
scalar starts in 64-byte and then 16-byte groups. A continuation is
any byte with high bits 10, including inside an internal byte escape.
Little-endian ARM64 sums signed comparison masks with NEON. The
portable path uses unaligned-safe word copies and population counts.
No new index memory or shared cursor is required.

A forward seek consumes a group only if all its starts precede the
target. After the last group, skip any remaining continuation bytes
before stepping through the short tail. The inverse seek rounds down
to the lead byte before counting. Both directions stay within the
published leaf length even while another writer extends an append block.

On macOS ARM64, running `-Q --batch -l test/core/marker-benchmark.el`
with each Terminal executable gave 20.353 ms at 491bbb26dd7 and
14.929 ms after this change for 20,000 mixed-script coordinate pairs
(median of three processes, each reporting seven-trial medians).
See [terminal redisplay](EVOLUTION.md#mixed-width-redisplay-cost)
for the corresponding editing measurement. Elisp and Scheme APIs
are unchanged.

### UTF-8 validation and indexing on ARM64

Little-endian AArch64 builds with NEON check 16 bytes at a time for
runs of at least 64 bytes. The preceding vector supplies the three
possible lead positions for each continuation. Second-byte constraints
reject overlong sequences, surrogates and values above U+10FFFF. A
zero-padded tail detects incomplete scalars without reading beyond the
slice. The same pass counts scalars, supplementary characters and LF
runs for the leaf checkpoints. Smaller inputs and other architectures
use the scalar decoder. Elisp and Scheme APIs are unchanged.

Use the current benchmark source with both builds. The core benchmark
times validation, construction including validation, and a separate
read into preallocated memory. Each column gives five-trial medians in
milliseconds on macOS ARM64 at `e89e300d6c3` and with the vector path.
Each input has as many complete rows as fit in 100 MiB.

```sh
cmake --build out/core --target buffer_bench
out/core/buffer_bench 100 index
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(progn (core-benchmark-large-insert 100) (core-benchmark-raw-recovery 1024))"
```

| Text | Validate | Capture | Read |
| --- | ---: | ---: | ---: |
| ASCII | 12.191 → 4.121 | 24.643 → 14.393 | 3.149 → 2.876 |
| Mixed code | 81.039 → 18.404 | 93.711 → 30.697 | 2.520 → 2.850 |
| Han and kana | 88.601 → 18.513 | 94.821 → 30.276 | 3.459 → 3.006 |
| Supplementary Han | 67.622 → 18.334 | 75.693 → 29.681 | 3.055 → 2.743 |

The editor's single 100 MiB insertion fell from 73.498 to 30.285 ms.
The 1 GiB raw insertion and recovery cycle remained below 1 ms at the
median (0.976 and 0.852 ms). Readback uses unchanged code. These runs
do not measure interactive typing or performance on x86. The snapshot
test compares all 65,536 lead and second-byte pairs across a vector
boundary with short scalar validation, plus truncated tails and LF runs.

### Marker coordinates

Marker conversion uses point and restriction boundaries, then the current
Rope indexes. Raw fallback scanning, UTF-16 counting and debug validation
borrow scalar-aligned runs through text-reader.h. None uses the physical
split as a coordinate hint. Raw text still needs the compatibility layout
inside the reader. Elisp and Scheme offsets are unchanged.

Run `out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/marker-benchmark.el`.
On this Mac, seven-run medians for 20,000 mixed-width byte/character
pairs on the indexed path were 19.89 ms before and 20.16 ms after.
For 2,000 raw fallback pairs they were 8.66 ms and 4.55 ms. Sample
counts differ across paths. The indexed result shows no speedup.
The editor test also checks narrowing, insertion affinity, split
surrogate rejection and retention of the deferred view.

## Indexed character writes

A multibyte root accepts Unicode scalars and Emacs byte escapes.
Only a scalar-only accessible range can be exported as a Unicode
snapshot. Binary views use byte coordinates. Earlier measurements of
fallback writes below describe the builds measured at the time.

The four variadic Elisp insertion primitives check arguments after the
first before publishing a prefix into indexed text. ASCII and unibyte
strings need no scan. Other tail strings use the core UTF-8 validator,
then check individual characters if byte escapes are possible. This
adds a pass over multibyte tails. A single large string still goes
directly to the splice. Hooks can change the destination or arguments,
so the writer must still validate at publication. Use a snapshot
transaction when the whole operation must roll back on hook failure.

The ordinary UTF-8 decoder exposes invalid octets individually. The
streaming UTF-16 decoder consumes a surrogate pair together, retaining
partial input between reads. An isolated unit yields its original two
bytes in wire order. ASCII bytes become ordinary characters, so saving
this decoded text as UTF-16 cannot guarantee a byte-for-byte copy.
Use binary I/O for that. Strict asynchronous file visits can reject
malformed input. See [migration](EVOLUTION.md#extension-migration).

## Live views

Each local buffer has one `emacs_view` containing three character and byte
pairs for point and the accessible bounds. When a document gains another
view, three marker nodes refer to these pairs directly. The nodes keep
their Lisp identities for undo. Switching buffers and temporary redisplay
selection no longer copy coordinates to or from marker objects. GC and
buffer death unlink the nodes. Swapping text rebinds them to the receiving
view. The portable dump resolves a view pointer through its buffer owner.

Both editor edits and standalone view transactions pass the writing
view and marker chain to `emacs_publish_positions`. It maps point and
updates the accessible
end by the net character and byte deltas of the splice. The lower bound
is fixed because the edit lies inside the restriction. A batch applies
these changes right to left. No marker bias is temporarily overwritten.
The marker walk skips the writer's three anchors and moves sibling views.
A document-wide commit and undo have no distinguished writer.

The editor records replacement undo before staging the new bytes. It
keeps the insertion origin for property grafting and parser notifications.
Decoder insertions use before affinity at point. Case conversions that
expand characters can still supply a more precise point from the new
root. The core clips point as a pair,
including on restoration into an inactive view. Labeled restrictions and
Elisp point motion hooks still belong to the editor.

The standalone writer returns a noncopyable `View` from `Buffer::view()`.
Keep it on the writer thread. Use absolute zero-based scalar offsets for
`move`, `narrow` and transactions. Reversed bounds are accepted. Moving
outside the restriction throws. A view rejects a transaction with any
out-of-range edit before publishing changes. Use `Buffer::commit` for a
document-wide operation. Undo belongs to the document. The writing point
follows insertions, while a sibling point at the same location stays put.

```cpp
using namespace emacs::text;
Buffer doc ("a漢𠀀한z");
auto view = doc.view ();
view.narrow (1, 4);
view.move (2);
auto retained = view.text ();  // Shared slice with its own zero origin.
Transaction tx (doc.snapshot ());
tx.insert (2, "文");
if (view.commit (tx) == Result::committed)
  assert (view.positions ().point.bytepos == 7);
```

A reset or writer destruction detaches the view. `live()` becomes false,
commits return `Result::stale` and position or text queries throw
`std::logic_error`. Previously retained slices remain readable. Undo
recovers collapsed coordinates unless the caller has repositioned them
since the edit.

In macOS arm64 Terminal, 100,000 round trips between a base and a
narrowed indirect buffer took 15.832 ms before this change (7c0697487ef)
and 14.028 ms with live coordinates. These are medians of five timed
loops in `(core-benchmark-view-switch 100000)` from
`test/core/transaction-benchmark.el`. The benchmark excludes setup,
redisplay and verification.

### Repeated restricted snapshots

The base buffer traces one slice of its published root. Indirect buffers
share this slot. After checking the enclosing root and revision, the
editor matches the first character, character count and byte count.
An unchanged restriction takes constant time to capture again. Publishing
or clearing the root drops the slice. Cloning and dumping omit the slot.
Explicit caller slices never acquire child caches. Full captures still
return the published root and preserve its edit history.

Run the following from the checkout with a Terminal build. For a baseline,
run the same benchmark file with the editor from `6c15cb9b28a`.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-narrow-snapshot '(1 16 100 500 1024))"
```

Median milliseconds for 100 native captures over five batches on macOS,
excluding initial capture and GC, with ASCII and CJK in each 256-byte row.

| MiB | Before | After |
| ---: | ---: | ---: |
| 1 | 0.481 | 0.017 |
| 16 | 0.521 | 0.015 |
| 100 | 0.643 | 0.013 |
| 500 | 1.041 | 0.013 |
| 1024 | 1.431 | 0.013 |

### Broad restrictions across different ranges

On a cache miss, a nonempty restriction covering at least half the
bytes of an available enclosing Unicode index takes constant time to
acquire. Its
GC-traced parent owns the index. The editor already knows both character
and byte bounds. Text reads and detached subranges address that index
directly. Line lookups clip both ends, including an empty last line.
UTF-16 conversions subtract the prefix in the destination coordinate
system and reject positions outside the view or within a surrogate pair.

The editor thread calls `snapshot_exact_rope` when a consumer needs a
standalone zero-based root, including before arming pipe callbacks.
After successful slicing the view releases its parent. Both forms
denote the same immutable text. No worker observes the Lisp cache.
Nested restrictions refer directly to an exact index, so there are no
parent chains. The table below measures the original optimization for
broad views. See the sliding range measurements for smaller views.

Run the same benchmark file with the Terminal builds from `23bf40f9237`
and this change. Each iteration switches the starting character between
ASCII and CJK, captures the new range and reads its first character.
The table reports median milliseconds for 1,000 iterations in five
batches on macOS. The timing includes widening and narrowing.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-alternating-snapshot '(1 16 100 500 1024))"
```

| MiB | Before | After |
| ---: | ---: | ---: |
| 1 | 5.444 | 0.642 |
| 16 | 6.291 | 0.740 |
| 100 | 7.459 | 0.800 |
| 500 | 12.406 | 0.833 |
| 1024 | 16.489 | 0.867 |

### Sliding and nested restrictions

A bound snapshot stores its absolute character and byte origins. The
editor subtracts the backing snapshot's origins when reading the range.
The backing index can belong to a smaller exact slice. A child may
survive both the preceding view and the original document. An explicit
restriction of a caller's snapshot stays within its bounds.

When two successive requests to the published root overlap but the
cached index cannot cover the second, the editor can build a local
index with margins of up to 4,096 characters on each side. Each margin
is capped at one eighth of the requested byte length in characters.
Even with four-byte scalars the logical index range covers at most
twice the requested bytes. Physical leaf allocations can extend beyond
these bounds. A following request inside that index covering at least
half its bytes reuses it in constant time. The first small capture,
a distant miss and a change of revision can still require slicing
boundary leaves and building a range directory. Mixed storage still
needs a separate check for escaped bytes before exporting Unicode.

Run the following with a Terminal build at `0855fcf3276` and with this
change, using the new benchmark file for both. Each iteration moves the
restriction one character and checks the first scalar against the live
buffer. Results are median milliseconds for 1,000 iterations over five
batches on macOS arm64, excluding initial indexing and explicit GC.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (width '(64 4096 65536 1048576)) (core-benchmark-sliding-snapshot 16 width))"
```

| Characters in range | Previous ms | Sliding ms |
| ---: | ---: | ---: |
| 64 | 1.248 | 0.869 |
| 4,096 | 1.485 | 1.205 |
| 65,536 | 3.326 | 1.164 |
| 1,048,576 | 4.237 | 1.285 |

Rebuild the executable and dump together. Elisp and Scheme offsets and
public APIs are unchanged. The `core-snapshot-sliding-restriction` test
covers nested UTF-16 and line coordinates, stale views after commit,
undo, parent collection and detached branches after buffer destruction.

## Live positions

`Buffer::track` returns a live handle. `position()` and `byte_position()`
report zero-based scalar and UTF-8 byte offsets. Both become empty after
reset or writer destruction. Use and release handles on the writer
thread. Snapshots never retain live positions.

The editor and standalone writer embed one [native node](src/core/markers.h)
in each marker. A document owns a weak doubly linked chain. Dropping
the last C++ handle immediately unlinks its node. History holds weak
references for collapsed positions. Replay also
saves affected splice endpoints and view anchors because clipping can
move point. A subsequent manual move or restriction wins over replay. The old
vector of weak handles and its publication-time cleanup are gone.

In the editor a Lisp marker keeps the view identity. Every indirect view
shares the chain in the base text. GC walks it once per base buffer and
unlinks dead nodes before reclaiming their owners. Killing a view removes
only its own markers. The portable dumper resolves each link through
the enclosing Lisp object and adds the node offset during relocation.

[Core operations](src/core/markers.cpp) update scalar and byte positions
together. At an insertion, BEFORE stays and AFTER and POINT advance.
A nonempty replacement keeps its start fixed, maps its end to the new
end and collapses interior markers to the start. POINT maps the interior
to the new end. Transpositions move both coordinates with the text.
For conversion of a nonempty range, including decompression, markers
at the two endpoints stay on their respective edges. An interior AFTER
marker follows the output. Overlay updates and Lisp undo records remain
editor duties.

Publication applies edits right to left after validation and allocation.
Undo restores the root and applies inverse edits left to right, including
to markers created after publication. For nonempty removals it also
restores original offsets in the closed range, since deletion can make
both endpoints indistinguishable. Cost is linear in live markers times
batch length in the worst case. Pure insertions skip the restoration scan.

### Publication and conversion hooks

The editor and standalone writer use the same logical `buffer_splice`
and publish character and byte positions in one traversal. The editor
installs the successor with no Lisp callback between position and text
publication. Temporary coding samples omit the marker chain. Scalar
maps that preserve character offsets still use the new Rope to remap
marker bytes. Native callers should replace separate view and marker
updates with `emacs_publish_positions` and rebuild the editor dump.

In-place encoding and decoding used to mark endpoints, delete, insert
and correct the endpoints after change hooks ran. A hook could observe
reversed boundaries and have its own marker moves overwritten. All
markers now reach their new positions before notification. A temporary
marker tracks the caller's point across nested hook edits and restores
it within the live restriction on normal return and nonlocal exit.
No pending conversion flags survive on individual markers.

Elisp hooks should read the final positions directly. Remove any manual
repair of reversed endpoints. Empty input that emits a signature now
follows insertion rules. Use `(copy-marker pos nil)` to stay before
the signature and `(copy-marker pos t)` to advance. The old behavior
reversed these two affinities. Scheme calls are unchanged.

Run both Terminal builds with the same driver using
`-Q --batch -l test/core/transaction-benchmark.el --eval '(core-benchmark-conversion-markers 32768)'`.
With undo disabled and markers alternating between the edges of one
UTF-8 input scalar, the two process medians at cf3a66a4bb4 were 200
and 194 µs. Single-pass publication took 64 and 65 µs. With zero
markers all four medians were 2 µs. Each process measured eleven
conversions in an ABBA comparison on macOS arm64. Setup, collection
and marker verification were outside the timer.

### Transpositions

`Transaction::transpose(a, b, c, d)` accepts zero-based scalar bounds
with `a <= b <= c <= d`. Use one transposition per transaction. Mixing
it with splice edits returns `Result::invalid`. The new root retains
the prefix, second range, middle, first range and suffix in that order.
Partial edges share their original allocation. Marker positions follow
the character at each offset, including the start of each range. EOF
stays fixed. Undo uses the inverse permutation for all live positions,
including markers created after commit. Unlike a deletion, an exchange
does not collapse positions.

The editor pins the original storage across preparation. If the revision
changes, it compares the full exchange range with the new version.
Temporary edits that restore the range and buffer length are allowed.
Without an original index only length and bounds are checked. The writer
pins the candidate across access fontification. Equal-length
disjoint ranges receive two fontification calls. The writer checks the
target after each call. Callbacks and any interruptible raw gap motion
finish before the exchange marks the buffer modified. A failed callback
can leave its own edits but adds no exchange records.
A rooted exchange discards the old raw layout. It needs no byte lookup
for a split inside either exchanged range. Unindexed layouts need both
ranges updated, including the middle when character or byte lengths differ.
Fixed markers and point use the new scalar index
to repair byte positions.
The after-change hook sees the published version. Without a current
root the editor retains the contiguous swap path.

Editor undo stores the inverse exchange of [a, a + d − c) and
[d − (b − a), d) and the fixed-marker flag. Short apply permits a
marker on the first character to move with it. Long apply would check
that the start marker stayed at a. Replaying the same operation also
moves current properties and records the forward exchange for redo.
The temporary interval cleanup creates no property undo records.
Exchanging unequal lengths still copies the middle interval tree.
Selective undo requires the complete surviving exchange. A partially
selected exchange stops traversal into older history because positions
inside the permutation cannot be adjusted with a single length delta.

The core tests enumerate all 210 ordered boundary tuples in a
six-character document. Editor tests exercise every nontrivial tuple
with moving and fixed markers, text properties, redo and markers created
after the exchange.

On macOS ARM64 Terminal, exchange one Han character and three characters
around an unchanged supplementary Han interior. Medians in ms over
three fresh buffers per size, against 250380e6962.

| Interior | Edit before | Edit after | Undo before | Undo after | Undo payload characters before → after |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | 0.004 | 0.006 | 0.002 | 0.002 | 262,148 → 0 |
| 16 MiB | 0.003 | 0.005 | 0.001 | 0.002 | 4,194,308 → 0 |
| 100 MiB | 0.008 | 0.011 | 0.003 | 0.004 | 26,214,404 → 0 |

These are logical text counts. Earlier records shared leaves and the
new record still occupies a fixed list of arguments. No speedup is
established at these durations. The 100 MiB middle marker now returns
to 13,107,200 on undo. Previously it collapsed to 1.
Run the same benchmark file with each executable.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el --eval "(mapc #'core-benchmark-transpose-undo '(1 16 100))"
```

Run the following for the fixed-marker benchmark.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  -f core-benchmark-transpose
```

On macOS Terminal, exchanging unequal ends around a 4 MiB U+20000
payload with 32 alternating distant markers took 46.123 ms before and
0.132 ms after (median of three fresh buffers). The first new trial
took 1.732 ms. Undo is disabled and setup and verification are outside
the timer. Results depend on page sharing and marker placement.
A separate 2,500-case randomized check compared mixed-width text,
point byte positions and the writable bytes after dropping the root.

These earlier trials started with the gap in the middle and captured
the root after insertion. A full capture now releases that layout.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-transpose size))"
```

| Han payload (MiB) | Eager (ms) | Deferred (ms) |
| ---: | ---: | ---: |
| 1 | 0.083 | 0.059 |
| 16 | 0.263 | 0.063 |
| 100 | 1.556 | 0.075 |
| 500 | 7.946 | 0.089 |

These are medians of three macOS arm64 Terminal trials per size against
848acc88a35, with undo disabled and 32 fixed markers. Only the call to
`transpose-regions` is timed. All twelve new trials kept the writable
view deferred through endpoint verification. This earlier build
still reserved the allocation. A subsequent raw address request can still copy all bytes.

### Exchanging and substituting text with escaped bytes

The editor can exchange two ranges of private storage by joining five
source slices. Whole pages survive and only clipped edges need new
indexes. Equal-width substitution scans leaf spans directly, including
on a miss. A change to newline or byte-escape membership rebuilds
the affected leaf index. Other replacements retain the coordinate
checkpoints. Access fontifiers see original matching ranges.
A successor containing escapes stays private. Removing the
last escape publishes a Unicode root. The public transaction and
substitution APIs continue to reject mixed inputs.

On this Mac, each cell shows milliseconds before and after the change.
Each number is the median of three fresh process medians, five trials
per process, with profiling enabled and undo disabled. Each buffer
contains 漢 and an escaped 255 at one end, supplementary Han in the
middle, and ab한 at the other end. The two end ranges have equal byte
lengths and different character counts. Point starts halfway through
the middle and a marker starts one quarter of the way through.

| Operation | 1 MiB | 100 MiB |
| --- | ---: | ---: |
| Exchange with markers following | 0.013 → 0.003 | 0.627 → 0.006 |
| Exchange with fixed positions | 0.348 → 0.002 | 40.612 → 0.006 |
| Replace one 漢 with 字 | 0.819 → 0.020 | 80.285 → 1.803 |
| Search for absent 語 | 0.820 → 0.019 | 79.365 → 1.936 |

All 120 baseline trials reported writable view materialization. No
new trial did. Substitution still scans the selected bytes. Timings
exclude construction, collection and result validation. Pinned mixed
views and unsupported internal characters can still require raw edits.
Run the same fixture on both binaries with this checkout's benchmark.

```sh
for trial in 1 2 3; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(dolist (n '(1 100)) (dolist (op '(exchange fixed substitute miss))
              (core-benchmark-mixed-edit n op)))"
done
```

## Synchronous process input

`process-send-region` passes character bounds through connection setup,
then resolves byte positions against the checked source version. With a
full Unicode root and verbatim UTF-8 stream encoding, each write borrows
one leaf span. The queue holds the snapshot and the byte offset and
length of the entire remaining selection. A partial write advances the
offset even when it ends inside a scalar. On backpressure the queue
retains the old version across filters, GC and recursive sends.

Datagrams retain a contiguous payload. Translation tables, pre-write
functions and other character encodings still use the general encoder
and can allocate an output string. A split raw unibyte selection uses
a string too. None of these paths needs to move the source gap to
prepare a contiguous input pointer.

For a blocked child input pipe with a separate descriptor and no
registered callback, the Unix event loop includes that descriptor in
its write set for one select at a time. It services other ready input
before retrying. The existing 20 ms timeout remains an upper bound for
each select. Windows and PTYs retain their previous wait policy.

ARM64 macOS Terminal sent repeated 1 MiB blocks of 349,525 copies of 漢
and one LF to `wc -c` over a local pipe. The table gives median elapsed
milliseconds for three synchronous sends with an interior gap and a
warm root. Each trial used a fresh child and verified its byte count
after EOF. The timer excludes setup and verification. Peak RSS covers
the entire editor process including setup, both text representations
and all three trials at one size.

| MiB | Previous ms (31.1.192) | New ms (31.1.195) | Previous / new peak MiB |
| ---: | ---: | ---: | ---: |
| 1 | 433.614 | 1.268 | 29.7 / 28.3 |
| 16 | 7160.059 | 3.665 | 124.0 / 59.6 |
| 100 | unmeasured | 21.922 | – / 229.1 |
| 500 | unmeasured | 106.338 | – / 1037.7 |

Streaming without the readiness change (31.1.194) kept the gap in place
but still took 414.107 ms at 1 MiB. Waking on pipe readiness accounts
for most of the latency improvement here. These results depend on
pipe capacity and reader speed. The snapshot tests separately compare
exact bytes for mixed CJK, NUL, CRLF, UTF-16 and recursive input.

```sh
for size in 1 16 100 500; do
  /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
    -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-process-region $size)"
done
```

### Streaming encoded selections under backpressure

For UTF-16, UTF-8 with signature or newline conversion and
[private mixed input](#streaming-mixed-storage-to-files-and-processes),
`process-send-region` uses the bounded encoder shared with synchronous
file output. Each queued send owns a snapshot, the next source byte
offset and end, the selected encoding and a reusable unibyte string of
at most 128 KiB plus three bytes. The queue tracks the unsent bytes in
that string independently of the source offset. A short write can stop
inside a signature, CRLF or surrogate pair. Only a fully drained block
allows another conversion. The profiler records each refill as `encode`.

A recursive send drains older entries first. During a wait the process
queue retains the encoder state. During a write an explicit GC root
retains the popped entry. The writer reacquires the output address
after each wait. A timer can edit the source, trigger GC or change the
process coding without changing pending bytes. The source version can
still keep all its original leaves alive until delivery completes.
The call is synchronous and a slow reader can still delay return.
No Elisp or Scheme changes are required.

Use the updated benchmark on bb52cc3ce67 and this revision. The table
uses three sends per ARM64 macOS Terminal process, with the same source
rows and byte count check described above. Each process sends 16 MiB
of UTF-8 source text per trial. RSS includes setup, all three trials and
GC. The Unix row is the existing verbatim path. Timings vary with pipe
scheduling and exclude the final wait for the child.

```sh
for c in utf-8-unix utf-8-dos utf-16le-with-signature-dos; do
  /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
    -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-process-region 16 '$c)"
done
```

| Encoding | Before median ms | After median ms | Before peak MiB | After peak MiB |
| --- | ---: | ---: | ---: | ---: |
| UTF-8 Unix | 4.101 | 3.563 | 44.84 | 44.77 |
| UTF-8 DOS | 40.970 | 5.165 | 108.91 | 44.97 |
| UTF-16LE DOS with signature | 31.668 | 6.921 | 71.27 | 44.55 |

## Character translation

For a current full Unicode root, `translate-region-internal` uses
`emacs_rope_map` when intermediate states are unobserved. Each changed
run reuses a scratch area bounded by four bytes per input character
and 128 KiB per operation. Unchanged runs retain their leaves. The
writer compares unshared spans of the two versions in character order,
tracking separate source and output byte offsets. Expanding and shrinking
scalars can cancel in the total size while shifting interior positions.
Publishing the map releases any populated view.
No matches leave the original root current.

Properties, overlays, fontifiers and active or pending after-change
callbacks can require incremental publication. Sequence mappings discard
the tentative map and restart through the scalar reader and range
replacement machinery. Width changes also take that path when additional
before-change hooks may observe each replacement. The initial preparation
runs any first-change hook on clean text. Once the buffer is modified,
a registered first-change hook alone cannot observe another replacement.
A callback can change a later mapping, so each edit reacquires its reader. Dense replacements
on this path can still build many successive roots. Unibyte buffers and
buffers without a current storage root retain the writable fallback.

### Translating text containing byte escapes

The private run mapper accepts escaped bytes on both sides of a
mapping. It validates changed runs and shares untouched pages, just
like the Unicode mapper. Only the private variant accepts byte escapes.
The undo comparison reads the same immutable input as the mapper.
The incremental path acquires a new storage reader after each change
so an after-change function can observe intermediate text.
Pinned unindexed input can still require the writable layout.

On this Mac, three trials per row translated two 汉 characters around
an ASCII interior with one escaped 255 at its midpoint. Profiling and
undo were enabled. Median command times exclude buffer construction
and result checks. All twelve baseline trials materialized the view.
None of the new trials did. Scanning the interior remains linear.

| Interior | Replacement | Before (ms) | After (ms) |
| --- | --- | ---: | ---: |
| 1 MiB | 漢 | 4.025 | 0.490 |
| 1 MiB | a | 4.012 | 0.460 |
| 100 MiB | 漢 | 407.792 | 44.503 |
| 100 MiB | a | 393.982 | 45.034 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (n '(1 100)) (dolist (c '(?漢 ?a))
            (core-benchmark-mixed-translation n c)))"
```


For one-to-one Unicode mappings that change UTF-8 width, the case
conversion and translation paths share `replace_mapped_range`. It
prepares space before recording translation undo, publishes one root,
and recomputes byte positions for point and markers. The Tree-sitter
notification uses the old and new byte limits. Sparse undo retains the
per-character order for both scalar overwrites and range replacements.

Median milliseconds over five fresh ARM64 macOS Terminal buffers on
2eb52f6a99e and the batched version follow. Each pair maps `x中` to
`😀y`. The timer covers translation and snapshot acquisition. Setup, GC
and checking both roots are outside the timer. Both builds in this
earlier comparison allocated individual undo records.

| Characters | Undo | Incremental | Batched |
| ---: | --- | ---: | ---: |
| 8,192 | off | 21.826 | 0.059 |
| 8,192 | on | 22.561 | 0.349 |
| 32,768 | off | 155.549 | 0.257 |

Use the same benchmark file with both editor builds.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-translate-width 4096 nil)
                 (core-benchmark-translate-width 4096 t)
                 (core-benchmark-translate-width 16384 nil))'
```

### Undo for dense translations

Each run of at least 128 consecutive changed characters gets a long-form
`apply` entry retaining a private slice of the original Rope. Unchanged
characters separate runs even when they match a translation target.
The undo budget includes
the logical payload bytes. Non-injective mappings can therefore undo
without reconstructing the translation table. Replaying an indexed
range shares the selected leaves, records the displaced text for redo
and updates marker byte positions without moving their characters.
The interval tree stays in place. The before-change callback can abort
the operation by changing the text or hiding the target range.

The selective undo planner tracks the original character offset of each
surviving span. New insertions split the destination. A deletion also
splits the source, even when its survivors are now adjacent. Clipped
undo entries keep the original fragment alive. If the destination has
lost its index, replay stages only the selected bytes and records an
ordinary string for redo. Short runs, sequence mappings and observable
incremental changes can still produce many undo records.

The following Terminal benchmark on macOS arm64 translates repeated
`x中` pairs to `😀y` and immediately calls `primitive-undo`. Each median
covers three fresh buffers with GC and verification outside the timers.
Use the current benchmark file with both executables.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-translation-undo 4096)
                 (core-benchmark-translation-undo 16384))'
```

| Pairs | Edit 0e35a49bdd1 (ms) | Edit shared (ms) | Undo 0e35a49bdd1 (ms) | Undo shared (ms) |
| ---: | ---: | ---: | ---: | ---: |
| 4,096 | 0.356 | 0.073 | 35.686 | 0.005 |
| 16,384 | 1.465 | 0.273 | 163.409 | 0.002 |

The original undo lists had 16,384 and 65,536 entries. Each shared
list had one. These full-buffer restores can reuse the entire index
and approach timer resolution. Interior restores can require index
joins and marker repair. The benchmark excludes redisplay.

Cocoa installs `ns-unselect-line` on `first-change-hook`. With the new
fragment writer but the old hook guard, the same 16,384-pair test in
`out/elisp-cocoa` still produced 65,536 records. Matching the actual hook
condition reduced the count to one, with median edit time dropping
from 173.642 to 0.292 ms and undo from 163.332 to 0.001 ms. To reproduce
the control, replace `(SAVE_MODIFF < MODIFF || NILP (Vfirst_change_hook))`
with `NILP (Vfirst_change_hook)` in `translate_rope`. A regression test
starts clean and changes the translation table from the first-change
hook, then verifies the mapping and undo back to a clean buffer.

### Separate translated runs

When every character from the first to the last match changes, the
mapper already knows both endpoints. Otherwise the undo writer compares
the source and successor by character with separate byte offsets.
It carries an unfinished run across either version's leaf boundaries.
A shared span ends the pending run immediately. For the first 127
characters the scan retains the original width and whether it changed.
That bounded information reproduces the incremental undo order for
short runs. Longer runs need only their character bounds to share a
slice. No additional scan of the mapped range is needed for replay.

These Terminal medians use the same macOS arm64 harness with
`abc698a3855` and the updated writer. Each row translates repeated
`x中` pairs to `😀y` and then calls `primitive-undo`. Two groups have
100,000 intervening copies of 界. The 128 groups have single spaces
between them. Each row summarizes three fresh buffers per build.

| Groups × pairs | Entries before → after | Edit before → after (ms) | Undo before → after (ms) |
| --- | ---: | ---: | ---: |
| 1 × 16,384 | 1 → 1 | 0.257 → 0.259 | 0.003 → 0.003 |
| 2 × 8,192 | 65,536 → 2 | 2.138 → 0.771 | 189.802 → 0.015 |
| 128 × 128 | 65,536 → 128 | 1.513 → 0.458 | 173.008 → 0.925 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-translation-undo 16384)
                 (core-benchmark-translation-undo 8192 2 (make-string 100000 ?界))
                 (core-benchmark-translation-undo 128 128 " ")
                 (core-benchmark-translation-undo 1 4096 " "))'
```

The last expression tests 4,096 isolated pairs. Alternating the two
executables five times with that expression alone gave 15 samples per
build. Both recorded 16,384 entries. Median edit time rose from 0.420
to 0.450 ms. Undo took 116.083 and 112.688 ms with overlapping ranges.
The extra run tracking has a cost when no group reaches the threshold.

For the existing equal-width control below, repeating the 16 MiB test
on these two builds measured 8.889 and 6.797 ms respectively, with
4,006 copied bytes in each build.

On ARM64 macOS Terminal, the first and last characters were 汉, mapped
to 漢 with ASCII x filling the interior. Each value is the median time
in milliseconds for translation plus the next snapshot in three fresh
buffers with undo enabled. Setup, initial capture, GC and verification
of both versions are outside the timer. Both builds copied 65,536 bytes
of Rope payload per operation. The original path recaptured with the old
snapshot as a reuse hint. The new path returns the published root.

| MiB | Previous (31.1.190) | Run mapper (31.1.192) |
| ---: | ---: | ---: |
| 1 | 1.899 | 0.573 |
| 16 | 30.221 | 5.811 |
| 100 | 189.169 | 39.417 |
| 500 | 959.967 | 198.335 |

An intermediate implementation scanned the whole selection again for
undo and took 2570.806 ms at 500 MiB. Skipping shared spans and caching
unchanged ASCII mappings removed that regression on this input. The
initial translation still scans the selection. These numbers describe
sparse edits with an ASCII interior. Dense CJK text, multi-character
mappings and per-character hooks have different costs.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-translate size))"
```

## Mapping Unicode case across leaves

`emacs_rope_map` takes a half-open scalar range and a synchronous run
mapper. The callback receives a scalar-aligned span and a pointer to the
next scalar within the selection, or null at its end. It must return
normally. Returning the input span shares its storage. The writer
validates replacement bytes while building the successor. It retains
unchanged runs and the unselected prefix and suffix.

The case adapter carries word state across leaves and uses one scratch
area bounded by six bytes per character in a 32 KiB block. A sigma at
the end of a leaf can inspect the following letter. Equal-width changes
refresh only modified spans in the writable view. For changed widths,
the writer installs the range from the first through the last change
and uses the new index to repair marker byte positions. A
successor can discard the writable copy. Missing roots and
unsupported custom mappings still use the scalar writer.

More than 64 expansions with markers, overlays, properties or other views
can require another pass over the pinned source to locate interior boundaries. Temporary
metadata scales with the number of markers. Large indexed undo records share
the old leaves. When undo is disabled and no fontifier is installed,
the writer skips extracting the deleted range.

On macOS ARM64 Terminal each input contained an uppercase ASCII interior
with one lowercase letter at either end. The table gives median milliseconds
for `upcase-region` plus requesting the next snapshot across three fresh
buffers per size. Undo was enabled with the outer limit disabled, and
GC ran outside the timer. Both versions copied 65,536 payload bytes
into the new Rope. Casing still scans the full selected range.

| MiB | Previous (31.1.186) | Run mapper (31.1.189) |
| ---: | ---: | ---: |
| 1 | 5.805 | 5.465 |
| 16 | 95.246 | 85.806 |
| 100 | 595.344 | 549.166 |
| 500 | 2902.648 | 2721.562 |

Across the same four runs, converting 12,000 copies of ß to SS took
0.305 ms before and 0.194 ms after (median of 12 trials). Separate
100 MiB processes measured with `/usr/bin/time -l` peaked at 325.4 and
325.6 MiB including setup. This measurement shows no peak memory saving.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-case size))"
```

### Block mapping for upper and lower case

For regions of at least 2048 characters, the editor computes an ASCII
mapping and word membership table once from the current buffer. A syntax
prefix or a mapping outside single-byte ASCII forces scalar handling of
that character. Capitalization and initials still use the context-sensitive
mapper. No table survives the command.

The C++ core checks 64 bytes at a time. Two AArch64 NEON lookups cover
the 128 input values. A portable implementation has the same contract.
Both validate the entire block before writing any output. Unchanged
blocks leave the scratch area untouched. A 64-bit change mask locates
the exact runs for the history budget below. A block containing a
non-ASCII byte falls back to character boundaries, where eligible ASCII
still uses the local table. The last mapped byte supplies the word state
for a following sigma even when it starts the next leaf.

The mapper saves up to 64 expansion positions and deltas in output
coordinates, independently of undo. When restoring metadata it subtracts
the preceding growth from each logged position to recover the original
boundary. Beyond 64 expansions the editor can still scan the pinned
source a second time. The first pass remains linear in selection size.
No SIMD speedup is assumed for other architectures.

On macOS ARM64, compare d90e4c8ff72 with the block mapper using the
same benchmark file. Median milliseconds for `upcase-region` with undo
enabled, with setup, GC and verification outside the timer. Sparse rows
use three fresh buffers, repeated inputs use five. The first sparse
case has ß before the ASCII interior and b after it. The last has a
before the interior, ß! after it, an interior property and marker, and
a trailing overlay. The last row used Cocoa in batch mode, all others
used Terminal in batch mode. These timings exclude redisplay.

| Input | Before ms | After ms |
| --- | ---: | ---: |
| Sparse 1 MiB | 5.491 | 0.065 |
| Sparse 16 MiB | 86.689 | 0.848 |
| Sparse 100 MiB | 537.089 | 5.501 |
| 4 MiB repeated a | 31.396 | 0.579 |
| 4 MiB repeated aX | 29.901 | 0.589 |
| 4 MiB repeated ASCII assignment | 31.089 | 0.574 |
| 4,193,280 bytes repeated 中aΣX and two spaces | 27.771 | 20.754 |
| 4 MiB repeated X | 21.492 | 0.204 |
| Late expansion 100 MiB | 1196.721 | 5.678 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(progn (dolist (n '(1 16 100)) (core-benchmark-case-undo n t)) (core-benchmark-case-runs 4))"
out/elisp-cocoa/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(core-benchmark-case-tail 100)"
```

### Undo for case changes

With undo enabled, the run mapper records up to 64 exact changed spans.
After that, fewer than 4096 intervening unchanged characters are included
in the preceding span when the next change arrives. Larger gaps always
split the record. The caller reserves space for 64 spans plus one per
4096 input characters before entering the mapper. It records the old
text after mapping succeeds and before publishing the new version.
A no-op needs no text record. Active access fontifiers and
the scalar fallback retain the full deletion and insertion pair.

For expansions the mapper tracks the cumulative character delta and
each span's own growth. It records runs right to left in source
coordinates. Undo restores the leftmost run first, so the next record
already has the correct position. Redo reverses that order. The
replacement writer captures its inverse before publishing and restores
property runs from detached text. Boundaries outside a changed run
survive both directions. Positions inside a dense replacement still
follow ordinary replacement semantics. Exact inverse mapping of every
interior position remains open.

On macOS ARM64 Terminal, uppercase ß and b around an unchanged ASCII
interior, then undo. Medians in ms over three fresh buffers per size
compared with fa377bf71e9. The middle marker previously collapsed to
position 1 and now returns to its original position in each trial.
Payload counts are logical characters, not physical memory consumption.

| Interior | Edit before / after | Undo before / after | History before / after |
| --- | ---: | ---: | ---: |
| 1 MiB | 5.446 / 5.499 | 0.003 / 0.008 | 1,048,578 / 2 |
| 16 MiB | 86.443 / 89.608 | 0.008 / 0.011 | 16,777,218 / 2 |
| 100 MiB | 537.544 / 549.532 | 0.008 / 0.014 | 104,857,602 / 2 |

The scan remains linear. These runs show slightly higher edit and
replay costs. Use the updated benchmark with both executables.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (n '(1 16 100)) (core-benchmark-case-undo n t))"
```

Translation fragments of up to 64 characters copy into independent
storage so a small undo or redo cannot pin a large source allocation.
Longer fragments share leaf storage and can retain memory outside their
logical bounds. Replay preserves character positions and properties.
Byte offsets follow the restored characters even for selective undo.

On macOS ARM64 Terminal, uppercase two letters around the indicated
unchanged ASCII interior, then undo. Medians in ms over three fresh
buffers per size, comparing 65115a32deb with this change.

| Interior | Edit before | Edit after | Undo before | Undo after | Recorded characters before → after |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | 5.607 | 5.214 | 0.002 | 0.004 | 1,048,578 → 2 |
| 16 MiB | 82.577 | 82.849 | 0.005 | 0.007 | 16,777,218 → 2 |
| 100 MiB | 533.574 | 530.035 | 0.009 | 0.012 | 104,857,602 → 2 |

The selection scan still dominates. Undo took a few extra microseconds.
The counts measure logical history payloads, excluding metadata and
shared storage. The middle marker previously moved to position 1 on
undo. It now stays at its original position in all three sizes.
Use the same benchmark file with each executable.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el --eval "(mapc #'core-benchmark-case-undo '(1 16 100))"
```

### Case conversion with byte escapes

The case adapter now uses the private run mapper for mixed
input. It pins the original version when expanding a character in text
with properties or indirect views. The second pass computes the new
property boundaries from the old characters, then resolves saved view
positions against the new storage index. No mixed root is exported.

On this Mac, three fresh buffers per row were timed with undo and
profiling enabled. Each buffer had one escaped 255 in the middle and
lowercase a and b at its ends. The sparse interior was 16 MiB of X.
The expansion interior consisted of 12,000 copies of ß. All six old
trials materialized a writable view and none of the new trials did.
The table reports median command time excluding result validation.

| Interior | Before (ms) | After (ms) |
| --- | ---: | ---: |
| Sparse | 100.366 | 84.000 |
| Expansion | 0.336 | 0.174 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-mixed-case 16)'
```

The `core-mixed-edit-differential` test compares 1,500 seeded operations
against the explicit raw layout. It checks text, point, marker positions
and byte coordinates after uppercasing, lowercasing, translation,
substitution and range exchange.

## Streaming JSON across text runs

The JSON parser consumes one run at a time through `text_reader`. Each
refill adds the previous run length to the byte offset. A one-byte
lookahead stays in its current run, including when reading past a number.
The buffer reader stops at ZV and uses the Rope newline index for error
lines when available. Strings remain a single contiguous input. The
synchronous parser borrows the runs without calling Lisp or running GC.

The serializer owns its bytes until the ordinary insertion writer returns.
Unibyte file input uses the same commit path as decoded runs. This removes
the separate adjustment pass that temporarily pulled the text back into
the gap. The serializer still allocates its own output.

For a single splice the leaf builder validates UTF-8 and the final scalar
count checks the supplied length. Batches validate each payload before
combining pieces. This rejects a split UTF-8 sequence that would otherwise
become valid when two separate edits were joined.

On macOS ARM64 Terminal, five fresh buffers each received a 16 MiB string
of U+20000 between two existing characters with undo disabled. Median
milliseconds include serialization in both write columns. The second
column of timings also includes requesting the new snapshot. Parsing is
timed separately. The new writer pays the indexing cost during insertion.
The first implementation validated the payload twice and took 39.315 ms
including capture.

| Version | Write | Write with snapshot | Parse |
| --- | ---: | ---: | ---: |
| 31.1.183 | 14.231 | 27.969 | 13.914 |
| 31.1.186 | 27.544 | 27.544 | 13.726 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-json 16)'
```

## Redisplay change ranges

Writers record the original character range before a splice changes the
buffer length. Inserting at position P touches [P, P). The unchanged
prefix counts characters from the beginning and the suffix counts back
from the end. Taking the smaller prefix and suffix across edits covers
all changed text, including disjoint edits through indirect buffers.
Changes to properties and overlays use the same bookkeeping. Moving or
resizing the writable gap has no effect on either count.

A completed redisplay records the text and overlay ticks and resets the
range to an empty edit at EOF. Windows with older display ticks cannot
reuse this range. Swapping text invalidates both buffers and changing
multibyte mode invalidates the entire document.

The Cocoa regression compares incremental text pixels against a full
redraw after a CJK substitution with an offscreen gap, edits from an
indirect view, newline insertion and deletion, face and overlay changes.
The benchmark alternates 中 and 新 on line four of a 200-line document.
It times synchronous redisplay alone after 20 warmups, with 200 samples
in each of three processes per version. Median process p50 and p95
were 172 and 186 µs with gap checks (31.1.212), and 55 and 61 µs with
logical ranges (31.1.213). These timings exclude editing and physical
screen presentation.

```sh
out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q --no-splash \
  -l test/core/cocoa-smoke.el -f core-cocoa-logical-redisplay-and-exit
```

## Modification hooks and buffer identity

The specpdl holds the live edit target across each first-change,
before-change and after-change dispatch and each individual overlay or
text-property callback. Normal return and nonlocal exits restore the
current buffer. If the target dies, a normal return signals an error
before the editor reuses its coordinates. The hook error handler
clears a failing hook list only in the original buffer. Substitution
with NOUNDO also saves the owner alongside its file name and undo list.
Its cleanup skips a dead owner.

On 9468d1e3927 a before-change function that selected a second buffer
could redirect the substitution there. Either a before or after hook
could leave the source with no file name and undo disabled, assigning
its saved metadata to the other buffer. The hook target tests exercise
both return and throw with collection, plus deletion of the target.

Elisp hooks should use `with-current-buffer` around work on another
buffer. A bare `set-buffer` can still affect later functions in the
same Lisp hook list, but cannot redirect the subsequent core edit.
The guard does not undo changes already made before an after-hook
fails. Scheme callers need no API changes.

## Equal-width character substitution

`emacs_rope_find_scalar` searches UTF-8 leaves for a single scalar.
A scalar cannot cross a leaf boundary. `emacs_rope_substitute` retains
runs of untouched leaves and copies each matching leaf once. It processes
adjacent matches together. Equal byte widths preserve character and
UTF-16 boundaries, so replacement leaves can share prefix indexes unless
the change adds or removes a newline.

The editor runs the before-change hook only after finding a match. It
builds the successor from the post-hook root, records undo against that
root and publishes without updating the writable layout.
The published version has no split. The new root is available to after-change
hooks and later splices. Dense rewrites can still copy every leaf.
Sparse matches still record undo individually.

The table gives median milliseconds over three fresh macOS ARM64 Terminal
buffers. Each trial replaces two ASCII characters at opposite ends of a
buffer and requests the next snapshot. Undo is disabled. Initial capture,
GC and verification are outside the timer. The baseline (31.1.179) scans
the gap and verifies the next capture. The new build (31.1.182) searches
the Rope and publishes the result directly. Both versions copy 65,536
payload bytes into the successor. Search time still grows with range size.

| MiB | Previous edit and snapshot | Rope edit and snapshot |
| ---: | ---: | ---: |
| 1 | 1.128 | 0.024 |
| 16 | 16.504 | 0.314 |
| 100 | 101.277 | 2.167 |
| 500 | 504.979 | 11.391 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-substitution size))"
```

### Undo for contiguous substitutions

Once the successor is ready, `emacs_rope_find_scalar_run` walks the
unchanged source by byte position, including across leaf boundaries.
Each match has the same width, so one index lookup locates the whole
run in character coordinates. A long-form inverse substitution records
one exact character pair and range per run. Runs of at least eight
matches always use this constant-size record. Smaller runs separated
by at most 16 untouched characters form a group. Below 64 runs the
writer records separate inverses. At 64 runs it switches to a single
pair of original and replacement Rope slices, extending both through nearby
matches. The writer retains only the first 64 pairs of bounds.
Restoring the slice includes the small intervening gaps and preserves
markers and text properties. Undo and redo compare the expected slice
with the live range, including those gaps, before preparing the change.
A mismatch aborts that record. Selective undo clips both slices using
the same character offset. The undo budget charges both logical sizes.
Large gaps and long runs split the group.

Selective undo adjusts both copies of the range in the entry. A skipped
later insertion splits a run around the new text, even if it contains
the target character. A skipped deletion clips surviving ranges.
Only the intersection with the selected characters is replayed.
Many skipped edits can increase the number of ranges to track.

The macOS arm64 Terminal trial replaces 32,768 identical characters
with undo enabled and immediately calls `primitive-undo`. Use the
current harness with both executables. Each time is the median of
three fresh buffers, excluding setup, GC and result checks.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-substitution-undo 32768 ?a ?b)
                 (core-benchmark-substitution-undo 32768 ?漢 ?字))'
```

| Pair | Edit 49a5bfc31e2 (ms) | Edit grouped (ms) | Undo 49a5bfc31e2 (ms) | Undo grouped (ms) |
| --- | ---: | ---: | ---: | ---: |
| a → b | 2.145 | 0.117 | 49.157 | 0.116 |
| 漢 → 字 | 4.978 | 0.145 | 75.469 | 0.152 |

The recorded list length fell from 65,536 to one in both cases.
This trial measures a single uninterrupted run.

### Substitution with access fontification

When NOUNDO is nil, the editor walks the post-hook text by maximal
matching runs. The access fontifier sees those exact ranges before any
substitution. Each call can retain the original snapshot. The next
search reacquires storage and checks the target, encoding, revision
and accessible range. Recursive text changes abort the pending
substitution. The hook's own effects remain. The final replacement
updates Tree-sitter and the after-change hook once. Binary buffers
and text outside the supported scalar set retain a writable fallback.

### Consecutive observable replacements

Older builds published a version per hit. The single-scalar leaf
rewrite is still useful for one-character edits and translation, but
substitution no longer exposes intermediate roots. For 20,000 adjacent
characters, each trial below records undo and counts access callbacks.
The count fell from 20,000 to one. Times are medians of three fresh
macOS ARM64 Terminal buffers, in milliseconds. Use each revision's
own dense harness because it checks the matching callback contract.

| From and to | 85016b0e7c2 | Batched |
| --- | ---: | ---: |
| a to b | 18.393 | 0.116 |
| 字 to 語 | 17.532 | 0.129 |
| 𠀀 to 😀 | 18.306 | 0.088 |
| a to LF | 18.735 | 0.105 |

For 20,000 copies of 字語, changing 字 to 語 with undo enabled took
3.478 ms before and 2.518 ms after. The original 40,000 undo entries
became one checked record. Replaying it took 0.003 ms versus 792.264 ms
previously. This measures one adjacent group, without callbacks or
properties. Restoring a slice still visits its boundary leaves and
affected markers. Separated groups require separate replay. Use the
new scattered harness with both binaries.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (pair '((?a ?b) (?字 ?語) (?𠀀 ?😀) (?a 10)))
            (apply #'core-benchmark-dense-fontified-substitution pair))"
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-scattered-substitution 20000)'
```

## Shared editor undo

For deletion, replacement and transposition, `make_undo_text` can retain
a detached slice of the current multibyte root or the pinned original
of a batch. A range of at least one Rope block (32 KiB) qualifies
even with text properties or buffer access fontification. Smaller
ranges, raw bytes without an indexed region and missing roots keep
the string path.

When the caller requests the deleted text, return a mutable copy of
the fragment or fallback string. Keep both objects rooted through the
splice and the result through notification. A fontifier runs once.
With undo disabled, return the original extraction directly.

Freeze the bytes first. A buffer access fontifier may allocate and
replace the interval tree. Root the fragment and recheck the document,
revision and range before collecting properties. Store clipped runs in
a GC-traced vector of exclusive character ends and property lists.
No native reader sees Lisp properties. Copy plist spines and retain
property values by reference, as for buffer substrings. An unstyled
range needs no vector. A slice can keep a larger allocation alive.
Both undo limit passes charge the snapshot header, internal byte count
and run vector. The sizes of objects referenced by property lists are
not included.

Replay splices the fragment into the destination root. The writable
layout is needed for an unindexed destination.
Restore the property tree in balanced order before the normal after-change
notifications. Explicit string copies locate the first and last runs
by binary search and reproduce only the overlapping properties. Each
copy gets independent lists. Character counts determine point, marker
and selective undo offsets. See EVOLUTION.md for Elisp migration.

### Escaped bytes in undo history

A mixed source uses a separate GC tag for detached undo text. The
fragment shares the snapshot ownership layout and traces the same
property runs. Public snapshot functions and the strict native cut
reject mixed input. Each result tracks its own byte8 flag, including
when a weak directory is restored. Removing the last escape makes the
remaining text eligible for Unicode APIs. Replay can make it private
again. An explicit extraction
still copies the requested range.

Run the current benchmark file in three fresh macOS Terminal processes
per executable. Each row reports the median of three five-trial medians
in milliseconds. The range contains supplementary Han characters and a
single escaped byte at its midpoint. The first column describes the
remaining text. GC runs before setup and is suppressed during each pair.

```sh
for trial in 1 2 3; do
  "$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
    "(dolist (n '(1 16 100)) (dolist (k '(nil t)) (core-benchmark-escaped-undo n k)))"
done
```

| Remaining | MiB | Cut 84812905601 | Cut shared | Undo 84812905601 | Undo shared |
|---|---:|---:|---:|---:|---:|
| Unicode | 1 | 0.015 | 0.002 | 0.415 | 0.001 |
| Mixed | 1 | 0.015 | 0.001 | 0.280 | 0.001 |
| Unicode | 16 | 0.231 | 0.002 | 6.415 | 0.001 |
| Mixed | 16 | 0.215 | 0.002 | 4.216 | 0.001 |
| Unicode | 100 | 1.749 | 0.005 | 40.653 | 0.002 |
| Mixed | 100 | 1.848 | 0.005 | 28.471 | 0.003 |

Neither executable reported full writable view materialization. The old
path allocated a deletion string. The new timings measure immediate
`primitive-undo` with the original directory still available. They
exclude GC, redisplay and property reconstruction. After collection,
replay may need to assemble a new index from retained leaves.

### Typing groups

The editor and storage adapter use `pending_insert_record` to recognize
an adjacent insertion in the current undo group. For small insertions
into nonempty indexed text, the first version records the insertion
position and weak references to the prior directory and override.
Consecutive insertions share this one record only if the previous run
ends at the new position and the undo entry still starts at the same
position. Disabling undo suppresses new records. No version retains
another handle. A saved entry cannot pin the old text.

An exact deletion starting at the saved offset and returning to the old
character count can restore that index directly. The edit still creates
a new revision and runs ordinary interval, marker and hook processing.
An expired index, an intervening replacement or a partial inverse uses
the usual edit builder.

Each typing record has a weak link to the prior group. A successful
inverse recovers that group and records the later directory, its
override and a link to the next redo candidate, all weak. The replay
record owns the matching group metadata. Neither record owns text.
Live intermediate versions allow repeated undo and redo to restore
their indexes. Collection can break the sequence at any point.

A redo candidate requires an insertion at the recorded character
offset with the same scalar and byte counts. Before reuse the builder
compares every proposed byte with the saved inserted range, even when
a sibling branch differs only in the last byte. The comparison costs
a lookup plus a scan of the insertion. Unibyte input requiring escape
conversion follows the normal builder. Replaying a string still runs
the editor's ordinary property restoration and hooks.

Run the Terminal editor with `-Q --batch -l test/core/transaction-benchmark.el
--eval '(core-benchmark-typing-undo 128 8)'`, also using 1 instead of 8.
The fixture holds the initial snapshot of mixed UTF-8 text, defers GC
and checks the final contents. Each process times 201 distributed
insertions of one or eight CJK characters, followed by grouped undo.
These macOS ARM64 medians use microsecond clock resolution. Processes
ran in old/new/new/old order. They exclude redisplay and command dispatch.

| Keys | 35cf26e204d insert / undo µs | Shared baseline insert / undo µs |
|---|---|---|
| 1 | 9 / 4, 9 / 4 | 8 / 1, 8 / 1 |
| 8 | 33 / 4, 34 / 4 | 27 / 1, 27 / 1 |

For repeated undo and redo, run the same command with
`(core-benchmark-typing-history 128 32)`. Each process measures 31
trials with 32 separate two-character groups at distributed positions.
Undo reverses all 32 groups and one inverse batch redoes them. The
test compares the first redo and final undo against complete snapshots.
Automatic GC is deferred. The table reports total median microseconds
per batch in two processes per build, in old/new/new/old order.

| Build | Undo µs | Redo µs |
|---|---|---|
| 1286f2d12ec | 179, 173 | 195, 193 |
| Weak links and checked replay | 20, 20 | 25, 24 |

These timings require live indexes and exclude redisplay. An editor
regression separately forces GC before undo and redo to check text,
properties, hooks, markers, revision advancement and narrowing.

### Interior deletion and restoration

For a partial deletion with a full multibyte root and at least 32 KiB of
undo text, `del_range_2` roots the successor slot before calling
`make_delete_undo_text`. The private `emacs_rope_storage_cut` builds the remaining
document and the detached fragment together. Both retain scalar-aligned
leaf spans, even on short edges. The native call returns before any Lisp
property access. Reentrant text changes still invalidate the deletion.

An immutable cut record holds weak references to three index directories
and their single-entry overrides, plus lengths and line summaries.
An undo fragment cannot keep the rest of the document alive through this
record. Replay checks the insertion offset, the full fragment and the
remaining version after modification hooks. A match can restore the old
directory in a new handle. Redo can recover both results of the cut
when they are still live. No handles point to older handles. An expired
directory or override, another branch, a different insertion point or
a partial fragment uses the normal range operation. Only the native
text index is reused. The editor still advances its revision and
processes markers, restrictions, interval changes and hooks.

Whole Rope insertions of at least 32 KiB into nonempty buffers now
record the inverse cut at publication. The first undo can recover both
live indexes, including a single overridden entry. This costs one fixed
weak record per eligible insertion, even with undo disabled. Small string edits use the typing path above. Partial Rope inputs
keep the ordinary path. No Lisp or Scheme
change is required.

Run the Terminal executable with `-Q --batch -l test/core/transaction-benchmark.el
--eval '(core-benchmark-insert-undo 10)'`. In three alternating processes
per build, median first undo of a shared 1 GiB insertion took 9/8/8 µs
at `8413fcc8ba0` and 1/1/1 µs with the inverse record (seven trials per
process). This measures only undo, with both inputs retained. The source
uses repeated shared text, so the result says nothing about disk I/O or
resident memory for a 1 GiB file.

A single-line leaf with one byte per scalar, three bytes per scalar
without supplementary characters, or four bytes per scalar has uniform
width. Scalar-aligned edges can share the original prefix table.
An average of two bytes alone does not establish uniformity. When
mixed-width text or line breaks require new edge checkpoints, undo
retains the newly split leaves by assembling a directory from both
results. This avoids rescanning those boundaries on the next cut.
A series of distinct cuts can leave extra short leaves. The first
cut still walks index pages and may scan the two boundary leaves.

Run the same benchmark file against the old and new macOS Terminal
executables. Use a separate process for each of the last two calls.

```sh
"$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
  '(dolist (n (quote (1 16 100)))
     (core-benchmark-interior-undo n 100)
     (core-benchmark-interior-undo n 100 t)
     (core-benchmark-interior-undo n 100 nil t)
     (core-benchmark-interior-undo n 100 t t))'
"$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
  '(core-benchmark-interior-undo 100 100 (quote fresh) t)'
"$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
  '(core-benchmark-interior-undo 1024 100 t t)'
```

Each process reports the median of five batches of 100 operations
with GC between batches and a live pre-deletion snapshot. Times below
are medians across three processes per build in µs per operation,
alternating old/new, new/old, old/new. Uniform text repeats 𠀀.
Mixed text repeats 𠀀aé and LF. The ranges cover about 39,012 bytes.
Repeat uses one position. Cycle reuses the same 100 positions in
each batch. Fresh visits 500 different positions.

| MiB | Input | Positions | bfbef535fd6 cut | New cut | Old undo | New undo |
| ---: | --- | --- | ---: | ---: | ---: | ---: |
| 1 | Mixed | Cycle | 1.56 | 1.41 | 1.41 | 0.54 |
| 16 | Mixed | Cycle | 1.47 | 1.17 | 1.51 | 0.55 |
| 100 | Uniform | Repeat | 1.24 | 0.36 | 1.77 | 0.52 |
| 100 | Uniform | Cycle | 2.05 | 1.84 | 2.29 | 0.46 |
| 100 | Mixed | Repeat | 1.24 | 0.34 | 1.79 | 0.56 |
| 100 | Mixed | Cycle | 2.38 | 1.92 | 2.41 | 0.48 |
| 100 | Mixed | Fresh | 13.86 | 14.28 | 2.43 | 2.44 |
| 1024 | Mixed | Cycle | 10.22 | 8.18 | 13.29 | 0.62 |

The 100 MiB fresh cuts cost an additional 0.42 µs and undo was nearly
unchanged. The cycle improvement depends on reuse. These timings exclude
initial loading, property hooks, explicit GC and interactive redisplay.
Native tests check restored handle sizes, branch isolation, expired
directories and overrides, and zero payload copies on mixed edges.
Concurrent readers undo and redo the same cut before diverging.

### Deletion with sparse properties

ARM64 macOS Terminal medians in milliseconds over three fresh buffers
of U+20000 with two short property ranges. Use the current benchmark
file with both builds. Setup, initial capture and later verification
are outside the timed calls. The benchmark disables the outer undo
limit. At each size the previous editor copied the whole payload back
into the Rope. The new root reports zero payload bytes copied. This
counter excludes property metadata, which scales with interval count.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(16 100 500)) (core-benchmark-deletion-undo m t))"
```

| MiB | 3e4d8e162d6 delete | Shared delete | 3e4d8e162d6 undo | Shared undo |
| ---: | ---: | ---: | ---: | ---: |
| 16 | 0.200 | 0.004 | 4.402 | 0.002 |
| 100 | 3.472 | 0.011 | 30.843 | 0.003 |
| 500 | 25.606 | 0.008 | 147.875 | 0.005 |

Dense syntax highlighting may still require many run allocations.
Normal snapshots, branch transactions and worker threads remain
text-only. Undo continues to replay individual editor operations.

### Extracting deleted text

Run the same command with `(core-benchmark-deletion-undo m t t)`.
Medians in milliseconds over three trials on the same machine follow.
The original editor shared the mutable result with its undo record.
The new editor still copies the requested bytes into the result, but
restores the fragment without copying payload bytes into the Rope.

| MiB | 16877446bd4 extract | Isolated extract | 16877446bd4 undo | Shared undo |
| ---: | ---: | ---: | ---: | ---: |
| 16 | 0.320 | 0.226 | 4.855 | 0.004 |
| 100 | 1.549 | 6.363 | 29.786 | 0.005 |
| 500 | 17.361 | 31.747 | 146.155 | 0.008 |

Extraction alone regressed at the two larger sizes in this run.
The 500 MiB baseline ranged from 8.307 to 38.527 ms and the isolated
version from 13.912 to 34.218 ms. String allocation and copying remain
linear. String-backed undo also requires a second copy for isolation.
Tests that simulate keyboard commands bind command history locally so
a subsequent test starts a fresh undo chain.

### Plain deletion baseline

On macOS ARM64 Terminal, the table compares string records (31.1.176)
and shared records (31.1.178). Each time is the median in milliseconds
of three fresh buffers filled with U+20000. Initial capture and GC
precede the timed deletion and single `primitive-undo` call. The benchmark
binds `undo-outer-limit` to nil and raises `gc-cons-threshold` for the trial.

| MiB | Delete string | Delete shared | Undo string | Undo shared |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.013 | 0.002 | 0.770 | 0.015 |
| 16 | 0.294 | 0.003 | 13.178 | 0.191 |
| 100 | 4.894 | 0.023 | 78.028 | 1.459 |
| 500 | 25.416 | 0.029 | 422.779 | 8.030 |

The restored Rope reported zero copied payload bytes at all four sizes,
down from the entire input. This counter excludes the writable gap.
In a separate 100 MiB trial with one buffer per process and GC after
capture, `/usr/bin/time -l` measured peak RSS including setup of 426.9 MiB
with strings and 325.3 MiB with fragments. In a Linux ARM64 VM, the
16 MiB shared case took 0.005 ms to delete and 0.339 ms to restore
(medians of three), with zero payload bytes copied into the Rope.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-deletion-undo size))"
```

### Native version ownership

The C++ writer, Lisp snapshots and Tree-sitter jobs share one atomic
owner count on each immutable native root. A private builder transfers
its initial reference on publication. To replace the former
`emacs_rope_storage_share` call, retain a live root with
`emacs_rope_retain` and release the const pointer once per owner with
`emacs_rope_release`. Retaining takes constant time without allocation.
A thread launch or synchronized queue must still publish the reference
to a reader. The last release destroys the native root on that thread.
C++ uses [RopeRef](src/core/rope-ref.hpp) for this lifetime. Lisp uses
its GC finalizer. A parser job releases its reference after parsing,
including cancellation. A worker never needs a Lisp object.

A detached branch without edits, a full slice, a swap and a full
Unicode load into an empty buffer can all hold the same root. A large
whole-buffer deletion outside a batch can retain this root in undo
and restore it into the empty document. Property runs, cursor caches,
copy counters, source identity and revision checks belong to the Lisp
handle. The internal diagnostic `internal--snapshot-same-root-p` tests
only native identity. Swapping back or undoing never revalidates an old
proposal. Independent standalone writers still create distinct initial
versions sharing the directory, so equal revision numbers on sibling
branches cannot authorize cross-document edits. Clipped views still
need an exact slice when exported. Rebuild native consumers and the
editor dump. Elisp and Scheme callers need no changes.

Run both Terminal executables with the same driver using
`-Q --batch -l test/core/transaction-benchmark.el --eval '(core-benchmark-retain-root 16 10000)'`.
Each trial keeps 10,000 detached branches and 10,000 full slices of
one 16 MiB root alive. Source creation, GC and checks are outside the
timer. In ABBA order on macOS arm64, the seven-trial process medians
were 2.906 and 2.953 ms at da6c83aa538, then 2.608 and 2.623 ms with
retained roots. Each Lisp result still allocates a wrapper.

As a separate check, build `buffer_bench` at each revision with
Clang C++23, -O3 and -DNDEBUG and run `buffer_bench 1024` in ABBA order.
Snapshot capture averaged 3.49 and 3.55 ns before, 3.56 and 3.60 ns
after. Mean edit times were 7.90 and 8.61 µs before, 7.56 and 8.64 µs
after. Each local edit copied 43 payload bytes in all runs. This test
shows no standalone speedup. Peak RSS including the input mapping
remained about 2,062 MiB.

### Whole-document restoration

A builder collects pages and retained subtrees in a private vector.
Finishing a nonempty root publishes a shared immutable AVL directory.
The low-level slice and replacement builders can create independent
versions by retaining one directory reference and copying the fixed-size
totals for bytes, scalars, UTF-16 units and lines.
Each handle keeps independent provenance and allocation counters. No
handle points back to the previous handle. A general partial splice
shares unaffected subtrees. A single small interior edit can reuse the
entire directory as described below.

Unmodified results from mapping, substitution or CRLF decoding can
reuse the same directory. Recapture still verifies the input before
reuse. The editor can also retain an existing root directly as described
under [native version ownership](#native-version-ownership).

Build with `cmake --build --preset core --target buffer_bench` and run
`out/core/buffer_bench 500 restore` (also 1, 16 and 100). Each trial
takes a whole-document slice, replaces an empty root with it and releases
both handles 2,000 times. The table compares Release builds on macOS
arm64 before (`0603efd7f17`) and after. Times are the median of three
process means. Bytes are the core allocation estimates per pair of
handles, excluding the input and allocator overhead.

| MiB | Before ns | After ns | Before bytes | After bytes |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 124.8 | 41.1 | 448 | 320 |
| 16 | 518.1 | 33.5 | 2,848 | 320 |
| 100 | 2,146.1 | 33.7 | 20,768 | 320 |
| 500 | 9,471.0 | 34.9 | 82,208 | 320 |

The editor at this stage still filled the writable gap and ran change hooks.
In separate Terminal trials of `core-benchmark-deletion-undo` the
500 MiB deletion median fell from 0.038 to 0.011 ms. Undo medians
before and after were 0.015/0.016, 0.219/0.243, 1.556/1.580 and
8.047/7.935 ms at the four sizes. These three-sample measurements
show no consistent end-to-end undo speedup. For ordinary 16 MiB
standalone insertions the median went from 9.22 to 9.06 µs and
undo from 0.030 to 0.041 µs across three processes.

### Deferred writable view

A null `buffer_text::raw.beg` on live nonempty text means the published
root owns the bytes. Base and indirect buffers share this state. A raw
request allocates the payload plus a terminator and optional tail reserve.
Changing multibyteness and partial capture can require this path. File
input owns a separate allocation whose pages can transfer to the Rope.

#### Raw address boundary

The public editor header no longer exposes split positions, writable
addresses, pointer subtraction or gap growth. Native readers should
use `buffer_read_at` for one scalar, `text_reader` for runs, and
`buffer_copy_bytes` for an independent range. Reacquire pointers after
callbacks. The private `buffer-layout.h` has been removed. The unindexed reader borrows an
existing allocation. It cannot trigger materialization. No Elisp or
Scheme changes are required.

A coding probe can promote the temporary sample to Unicode and narrow
or edit it. Unwind restores the full coordinates, adjusts markers and
overlays, then drops the sample without recreating its raw layout.
The editor prepares an empty root in the original mode before calling Lisp so an
interrupted probe can return to indexed editing without allocating a
root on the unwind path. A retained sample snapshot remains readable.
After detection the file reader can retain the edited version for
direct UTF-8 validation or binary publication.

Run the same benchmark file on db2d715402d and the rebuilt Terminal.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-probe-unwind 16) (core-benchmark-probe-unwind 100) (core-benchmark-direct-splice 100))'
```

Three alternating macOS arm64 processes per build each took the median
of seven trials. At 16 and 100 MiB, unwind materializations fell from
21/21 to 0/21 for each size. Median process times fell from 0.053 to
0.003 ms and 0.322 to 0.005 ms respectively. These probes exclude
setup, subsequent collection and initial file reading. The 100 MiB
control with 200 distant edit pairs took 2.118/2.155 ms, with overlapping
times. The portable Terminal dump shrank by 56 bytes in these builds.

#### Empty runtime buffers

On builds with deferred writable views, a new runtime buffer starts
with a null layout, no gap capacity and no allocated terminator.
The first Unicode edit can go directly from the empty root to the
successor. Changing the mode of an empty buffer updates the revision,
undo and indirect views without requesting an address. A first raw
insertion reserves space for the bytes and the terminator together.
Bootstrap buffers also start without an allocation. The portable
dumper skips empty payloads. For nonempty buffers it writes logical
bytes in blocks of at most 8192 bytes plus a zero terminator. It
records zero spare capacity and the split at the end. Rebuild the
editor and its dump together.

Elisp code should use `buffer-size` to check for empty text. A new
buffer can have zero reserved bytes. The internal diagnostic
`internal--buffer-view-deferred-p` now includes empty Unicode roots
without a writable allocation, including after a direct erase.
A zero gap alone does not prove the absence of an allocation.
There is no Scheme change.

Each ARM64 macOS Terminal trial creates and kills 10,000 temporary
buffers. The initial gap capacities summed to 200,000 bytes at
`92395fd9f5e` and zero after the change. This measures cumulative
reservation, excluding terminators and allocator overhead. Peak resident
memory was not measured. The table shows the median of three process medians,
each from five trials. The timings overlap across runs.

| Operation per buffer | Before ms | After ms |
| --- | ---: | ---: |
| Create and kill | 12.087 | 12.080 |
| Insert and erase two Unicode characters | 17.576 | 17.583 |
| Switch to binary and insert three bytes | 15.583 | 15.942 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (action '(empty edit binary)) (core-benchmark-new-buffers 10000 action))"
```

#### Indexing inserted strings once

The editor indexes Unicode and escaped bytes in the same pass. It can
build the first version directly from a complete multibyte string. For
later changes the builder retains the unaffected pages and validates
the inserted bytes. Its result determines whether a full public snapshot
is available. The public transaction API continues to require Unicode.

A converted string or a buffer range that needs a raw destination goes
directly to the reserved bytes. There is no second attempt to construct
a version from those writable bytes. Binary and unindexed destinations
still need this path. During bootstrap a private result also falls back
to raw text. The editor tests exercise byte escapes around 32 KiB
boundaries, marker movement, undo, retained snapshots and materialization.

Use the updated script for both Terminal executables on macOS arm64.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-large-insert 16) (core-benchmark-late-escape 16) (core-benchmark-direct-splice 100))'
```

Three process pairs ran in old/new, new/old, new/old order. The table
reports the median of their per-process medians in milliseconds, with
five trials for insertion and seven for the distant edit pairs.

| Operation | ee12297d287 | One pass |
| --- | ---: | ---: |
| 16 MiB Han into empty text | 4.415 | 4.710 |
| Same input with a final escaped byte | 8.900 | 4.500 |
| Same escaped input between two characters | 8.902 | 4.590 |
| 200 distant insert/delete pairs in 100 MiB | 2.038 | 2.078 |

A final escape used to discard almost a full document of indexed data
and trigger a second pass. Avoiding that work roughly halved both
escaped input times. The Unicode controls rose by 6.7% and 2.0% in this
run. The individual measurements overlapped between builds.

#### Private storage for escaped bytes

A buffer with a complete Unicode version can accept inserted characters
and strings containing Emacs byte escapes without expanding the writable
view. String replacements and deletions can also build this private
version. Unibyte input expands directly into bounded leaf batches.
The C++23 storage builder permits C0 and C1 followed by a continuation
byte only for the internal representation of bytes 128–255. Strict
UTF-8 capture and transaction validation still reject those sequences.
Surrogates and extended Emacs characters remain unsupported by the
storage builder.

The base buffer traces a separate `snapshot_mixed` while keeping its
last published Unicode root as a recovery baseline. Both indirect and
base views check character tick and lengths. The writer allocates the
GC owner before consuming string data. Leaf, page and directory flags
record whether any byte escapes survive a splice. Reusing an entire
page needs only its summary. Clipping a boundary rechecks that part
of the leaf. A final deletion or replacement can therefore publish
a Unicode root even after unrelated edits invalidated the old journal.
An exact inverse insertion can still recover the baseline directly.

`storage_reader_for` supplies Emacs character runs to search, regexp,
syntax, composition, indentation and redisplay. Regexp and indentation
can pin the private owner during callbacks. Character, byte, UTF-16
and line queries use the same directory. Each escaped byte counts as
one character, two storage bytes and one UTF-16 unit. A restricted
Unicode snapshot exposes only a validated range. Its cache belongs to
this revision. A restriction containing any escape yields nil. The
snapshot API never returns the private root itself.

### Unicode windows in mixed storage

`emacs_rope_unicode_range` checks half-open character offsets without
allocating a slice. The index compares escaped-octet prefix counts across
whole interior leaves and checks only the selected bytes in clipped
mixed leaves. An intermediate transaction routes the query through the
original prefix and the edited suffix at their respective character
offsets. The check costs logarithmic directory lookups plus at most two
boundary leaf scans per side.

The editor uses the same bounded windows as Unicode documents. A cached
view proves that the overlap is clean only at its own revision. Growing
the view checks the newly exposed parts, and a hidden escape in a proposed
margin cancels that margin. A broad view can trace the private index.
Its byte, line and UTF-16 reads stay clipped to the checked range. A
branch or process requiring an exact index gets a strict Unicode slice.
Distant small captures and the first export of a borrowed range can
still require building an index. Elisp and Scheme interfaces are unchanged.

Run the current benchmark file on the Terminal build at `5288e62fbc7`
and on this change. The document has a raw byte at each end. Values are
median milliseconds over three macOS arm64 processes, each reporting
the median of five batches of 1,000 shifts, captures and scalar checks.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (width '(64 4096 65536 1048576 12582912)) (core-benchmark-sliding-snapshot 16 width t))"
```

| Characters in range | Previous ms | Shared index ms |
| ---: | ---: | ---: |
| 64 | 1.225 | 0.929 |
| 4,096 | 1.480 | 1.186 |
| 65,536 | 3.405 | 1.197 |
| 1,048,576 | 4.219 | 1.238 |
| 12,582,912 | 4.031 | 1.292 |

The differential test moves an escape 60 times and checks 720 ranges
against a flat string. The integration test checks hidden bytes on both
edges, failed captures, batch edits, undo and a retained branch after
the source buffer dies.

### Mixed storage readers

All buffer run readers now start with `storage_reader_for`. A resumed
live read also checks for a newly published private version. The old
`text_reader_for` could expand a private version while returning exactly
the same internal bytes. A run carries no guarantee of valid UTF-8.
Unicode services must request a strict snapshot or validate their input.
JSON still checks string encoding and counts error lines from point.
XML and HTML receive the same bounded byte stream through libxml2.
Base64 maps escapes back to octets. Hashing counts the original bytes
and line statistics use the complete storage index.

A writable address request expands the private version and drops its
handle. Pinned conversions, unindexed sources and some buffer-to-buffer
operations can still take that path. `internal--buffer-view-deferred-p` continues
to test for a current Unicode root without a writable view. Its nil
result does not imply that a raw address is already available.

The following Terminal benchmark uses a fresh buffer for each trial.
A small accessible prefix precedes LF, 100 MiB of supplementary Han
and one escaped byte. The line and hash queries ignore narrowing.
The other three commands process only the prefix. Use the current
harness with both builds and libxml2 enabled.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-mixed-readers 100)'
```

| Operation | 54edb715f54 median (ms) | Storage reader median (ms) |
| --- | ---: | ---: |
| Line statistics | 6.660 | 0.002 |
| Buffer hash | 75.685 | 71.894 |
| JSON array | 0.797 | 0.004 |
| XML element | 0.822 | 0.022 |
| Base64 encode | 16.901 | 0.013 |

On macOS arm64 all 15 original trials recorded writable materialization.
None of the new trials did. Each median covers three calls excluding
setup and GC. Hashing still reads the whole document. The short parser
and codec trials measure the cost of accessing a small range, with
Base64 also replacing that range.

On macOS ARM64 Terminal, insert byte 255 at the midpoint of a buffer
of U+20000, check both neighbors and delete the byte. Record the
median of three process medians of five cycles. The timer excludes
document creation and GC. The previous version used copy-on-write
pages where possible. A materialization event counts construction of
the writable view, independent of how many pages become private.
Use the same benchmark file with both binaries.

```sh
for trial in 1 2 3; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(mapc #'core-benchmark-escaped-edit '(100 500 1024))"
done
```

| MiB | 0c1566eed37 ms | Private Rope ms | Views before / after |
| ---: | ---: | ---: | ---: |
| 100 | 0.130 | 0.003 | 15 / 0 |
| 500 | 0.451 | 0.007 | 15 / 0 |
| 1024 | 0.869 | 0.012 | 15 / 0 |

#### Returning from raw bytes to Unicode

When an edit still needs writable raw storage, the previous
Unicode root can still supply unchanged text. For a partial repair,
`emacs_rope_changes_within` verifies the byte and scalar lengths of
both surviving ranges against that root. It then checks each recorded
splice against the moving right boundary, including equal-length
replacements. The editor requires a matching original revision, an
exact journal through the current tick and the correct final byte
count. This takes two index lookups and a pass over at most 64 entries.

Deletion, region replacement and in-place decoding can now restore
Unicode text immediately when their range covers all these edits.
A string is validated during the edit. A buffer slice can share
immutable leaves or supply two unindexed runs, even when its source
aliases the destination. A full replacement needs no journal.
Publication happens after undo recording and before after-change
hooks. A canceled insertion can reuse the old directory under a fresh
revision. Clearing a multibyte buffer restores its empty root.

A partial repair with a change outside the selection, incomplete
history or an in-place rewrite can still require a
later capture. Invalid output retains writable storage. No Elisp or
Scheme API changes are required. Elisp after-change hooks should
expect a current snapshot immediately after a successful repair.

On ARM64 macOS Terminal the benchmark inserts two raw bytes around a
supplementary Han character, then times replacing all three characters
and acquiring a snapshot. These historical results predate private mixed storage. The initial raw insertions are outside the
timer. Medians cover five trials per size against `dee4db62972`. A
current Rope existed before the snapshot call in zero of 20 trials
before the change and all 20 after it.

| MiB | Before ms | After ms |
| ---: | ---: | ---: |
| 1 | 0.032 | 0.008 |
| 16 | 0.086 | 0.018 |
| 100 | 0.353 | 0.030 |
| 500 | 1.471 | 0.100 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-repair-region '(1 16 100 500))"
```

On macOS, copied runs of at least 256 KiB can use private windows of
up to 1 MiB. Leaf owners retain the windows and the allocator accounts
for unused space. The byte offset within a VM page follows the logical
document offset. Large writable views also round new gap capacity to a
page boundary when space permits. This lets both sides use the existing
copy-on-write restore path. A small slice can keep one or more backing
windows alive. The core test checks VM object identity and then writes
to the view and compares the entire immutable source.

Elisp should use logical positions and avoid assumptions about gap
capacity or a stale version after deleting a byte escape. Storage tests
can use `(internal--materialize-buffer-view t)` in an empty
base buffer to drop its index. The zero-argument form keeps the root.
No Scheme changes are needed.

Run the same benchmark file with both Terminal binaries. On ARM64 macOS,
each trial inserts one escaped byte at the midpoint of a supplementary
Han document, removes it and takes a snapshot. Recovery covers removal
and capture. Cycle also includes the raw insertion. Medians cover the
five trials after the first. Each cell gives milliseconds at
`50fb8bd9de2` followed by milliseconds with recovery.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-raw-recovery '(100 500 1024))"
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(core-benchmark-large-insert 100)"
```

| MiB | First recovery | Median recovery | Median cycle |
| ---: | ---: | ---: | ---: |
| 100 | 69.904 → 1.626 | 0.123 → 0.036 | 0.406 → 0.124 |
| 500 | 354.996 → 0.088 | 0.442 → 0.079 | 1.927 → 0.461 |
| 1024 | 717.562 → 0.122 | 0.718 → 0.114 | 3.579 → 0.954 |

The separate five-trial control for a single 100 MiB string insertion
into an empty document regressed from 70.035 to 74.163 ms. Window
allocation and first-touch costs warrant further work. An aligned
heap allocation failed the page-sharing check and was discarded.

#### Independent buffers sharing one source

Run each size three times in separate Terminal processes per build.

```sh
for size in 1 16 100 500; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-shared-layout $size)"
done
```

The benchmark samples `process-attributes` after GC with the U+20000
source already loaded. It inserts the source into four independent
buffers, adds 中 at each midpoint, verifies the edits, collects again
and measures the process delta with all five buffers live. Values are
macOS arm64 medians in KiB against 90066faa625.

| Source MiB | Virtual before | Virtual now | RSS before | RSS now |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 4160 | 0 | 288 | 48 |
| 16 | 65600 | 0 | 272 | 64 |
| 100 | 409664 | 0 | 288 | 80 |
| 500 | 2048064 | 0 | 464 | 240 |

Zero means no observable growth in process virtual size. In a single
ARM64 Alpine Linux guest trial, the 500 MiB case added 160 KiB of
virtual size and 128 KiB of RSS. Metadata and edited leaves still
need storage and can use existing allocator space.
The previous reservations were mostly untouched. RSS excludes neither
allocator caches nor other live objects. These are point samples,
not peak usage or the cost of forcing all four raw views.

#### Publishing after a raw read

`install_snapshot` now releases the writable layout on every
full nonempty publication. This also covers short raw captures and
same-width edits. Partial snapshots preserve the inaccessible text.
General file decoding retains input independently across hook bindings.

The following macOS ARM64 Terminal trials swap two four-byte Han
characters at opposite ends after forcing a raw read. The current
fixture explicitly requests a compatibility view for this test. Run each size
in a separate process. The timer includes the synchronous release.
RSS deltas compare samples immediately before and after the swap.
They exclude the peak during the earlier raw read. Each column gives
the median of three runs compared with `86503e8e4d8`.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-rooted-splice 100 t)'
```

| MiB | Previous ms | Release ms | Previous RSS change KiB | Release RSS change KiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.043 | 0.049 | 32 | -1008 |
| 16 | 0.046 | 0.115 | 16 | -16368 |
| 100 | 0.057 | 0.636 | 16 | -102400 |
| 500 | 0.079 | 3.027 | 32 | -512000 |

With the 500 MiB view already populated the first edit trades about
3 ms for the release of 500 MiB. Repeated raw reads between edits can
therefore be expensive. The peak during setup was 1530.4 MiB in both
builds, including the original input string.

#### Cost of releasing a populated view

In this earlier benchmark the first rooted edit released an existing raw
layout synchronously. For a deliberately populated document, this added latency to the
midpoint insertion. The same `core-benchmark-rooted-splice` command
as in [distant edits](#distant-edits-with-a-live-rope) produced these
macOS arm64 medians in ms over three trials per build and size.

| MiB | Retain layout (90066faa625) | Release layout |
| ---: | ---: | ---: |
| 1 | 0.007 | 0.013 |
| 16 | 0.004 | 0.114 |
| 100 | 0.016 | 0.619 |
| 500 | 0.030 | 3.100 |

This cost recurs if a caller forces a full raw view between edits.
Direct file input avoids creating that layout. With
`(core-benchmark-buffer-load 500 nil 'middle)` and resolved UTF-8, the
median initial load plus snapshot was 192.962 ms before and 180.019 ms
after. The median first midpoint edit took 0.031 and 0.028 ms. The
first edits in the two processes took 1.684 and 1.588 ms. These are
three-visit observations on one machine, sensitive to file caching.

#### Earlier measurements with reserved storage

Run `core-benchmark-deletion-undo` as above. After timing primitive
undo it verifies the endpoints, moves to the middle and times insertion
of 中 separately. The table gives medians in milliseconds for three
macOS arm64 Terminal trials against the preceding shared-directory
build. Each original document contains only U+20000.

| MiB | Undo before | Undo deferred | Insert before | Insert deferred |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.013 | 0.002 | 0.008 | 0.001 |
| 16 | 0.202 | 0.002 | 0.112 | 0.001 |
| 100 | 1.518 | 0.004 | 0.717 | 0.004 |
| 500 | 7.459 | 0.006 | 3.616 | 0.018 |

All twelve new trials still had a deferred view after insertion.
In separate 500 MiB runs, calling `buffer-swap-text` with an empty
buffer at this point took a median 7.405 ms including the forced fill.
That build kept its allocation and could retain old resident pages.
These timings do not measure RSS savings or interactive redraw.

### Swapping buffer text

Before `buffer-swap-text` moves any state, it prepares both incoming
handles and protects them from GC. Each `emacs_rope_retain` call
shares the complete native root, including text outside the restriction.
The original handles keep their source and version. After exchanging
the layouts, views and undo lists, the editor advances both ticks
beyond the previous maximum and publishes the new roots before
repairing window markers. Initialization and ordinary full edits use
the same owner-aware publication function.

When only one side has a complete current root, that side still shares
its index. The other side moves its raw layout and clears the destination
root and history baseline. A self-swap creates one fresh version.
Neither side can be indirect or have live indirect buffers.

A complete version with escaped bytes stays private. Its new handle
inherits the incoming index and receives the destination tick. Clear
the outgoing Unicode baseline and invalidate the incoming journal
because the two no longer describe the same text. A clean restriction
can obtain its own Unicode snapshot. Removing the last escape, including
through undo, publishes a new full Unicode root.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-buffer-swap size))"
```

Each trial swaps a deferred U+20000 document with an empty indexed
buffer while retaining the source snapshot. Only the swap is timed.
These are macOS arm64 Terminal medians of three fresh pairs per size,
one process per build.

| MiB | 467cf861cc2 (ms) | Shared versions (ms) |
| ---: | ---: | ---: |
| 1 | 0.062 | 0.001 |
| 16 | 0.836 | 0.001 |
| 100 | 5.502 | 0.002 |
| 500 | 24.241 | 0.002 |

The first 1 MiB calls took 1.548 and 1.344 ms. Warm measurements
approach the timer's microsecond resolution. All twelve new receivers
remained deferred. Marker chains and live windows still require work.
The benchmark excludes setup, redraw and future raw address requests.

Appending one escaped byte to each source exercised the previous
fallback to a writable layout. Using the updated harness with both
Terminal builds on the same Mac gave these three-run medians.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(16 100 500)) (core-benchmark-buffer-swap size t))"
```

| MiB before escape | 9434a8fab61 (ms) | Private shared version (ms) |
| ---: | ---: | ---: |
| 16 | 0.074 | 0.001 |
| 100 | 0.298 | 0.001 |
| 500 | 1.478 | 0.003 |

The first 16 MiB swaps took 1.764 and 1.798 ms. All nine receivers
previously needed writable storage and all nine now stay deferred.
The core test releases the source handle and checks shared pages,
zero copied payload bytes and rejection by the strict slice API.

### Deferred growth and batch replacement

Growing a deferred view only changes the split and logical capacity.
The first raw request uses the current size. Raw growth after staging
has begun must preserve the entire layout, including gap contents.

Complete replacement roots also preserve deferral. A snapshot batch
applies edits from right to left. With a full root, each
[intermediate version](#intermediate-transaction-snapshots) shares
the original prefix and final suffix. The last effective edit uses
the final root directly. A raw access can populate the view between edits.
The next full publication releases it again. Same-width substitution,
translation and case conversion no longer compare leaves to maintain
an unpinned copy.

Run the following with each Terminal binary. Each trial starts with
a deferred U+20000 document, inserts 48 KiB of Hangul at the midpoint,
then commits two replacements in the prefix. Batch time includes the
snapshot lookup and atomic change group. Times are medians in ms over
three macOS arm64 trials, compared with the initial deferred view.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-deferred-growth size))"
```

| MiB | Growth before | Growth now | Batch before | Batch now |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.158 | 0.058 | 0.098 | 0.088 |
| 16 | 1.461 | 0.066 | 0.504 | 0.088 |
| 100 | 8.689 | 0.084 | 2.691 | 0.099 |
| 500 | 41.020 | 0.090 | 10.329 | 0.105 |

In three separate processes per build, running only the 500 MiB case
under `/usr/bin/time -l` reduced median maximum resident set size from
1,533.4 to 1,033.0 MiB. This includes the input string, editor and
Rope. All new trials ended with a deferred view. A later raw address
request can still populate the entire reservation.

### Batch undo measurements

`core-benchmark-batch-undo` in `test/core/transaction-benchmark.el`
replaces eight adjacent equal runs of U+20000 with one 字 each in a
single atomic change group. It restores the group with `primitive-undo`.
The old path shared the rightmost range. After that edit invalidated
the cached full root, it copied the other seven into Lisp strings.
All eight now share leaves. In the 500 MiB case this removes 437.5 MiB
of string payloads. The gap mirror and the original root remain live.

macOS arm64 Terminal medians in milliseconds over three fresh buffers
per process, before (`94637c8b49b`) and after. Each size and build ran
in a separate process. Peak resident memory includes setup, initial
capture and all three trials. The timings exclude setup and GC. The
benchmark raises `gc-cons-threshold` and disables `undo-outer-limit`.

| MiB | Commit before | Commit after | Undo before | Undo after | Peak MiB before | Peak MiB after |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.201 | 0.006 | 0.605 | 0.026 | 29.1 | 27.2 |
| 16 | 3.962 | 0.011 | 9.308 | 0.208 | 101.0 | 72.6 |
| 100 | 24.916 | 0.021 | 60.879 | 1.395 | 502.7 | 326.1 |
| 500 | 130.688 | 0.047 | 307.400 | 7.303 | 2415.6 | 1533.5 |

```sh
for size in 1 16 100 500; do
  /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
    -l test/core/transaction-benchmark.el --eval "(core-benchmark-batch-undo $size)"
done
```

Contiguous ranges keep gap movement cheap. Sparse edits, text properties,
fontifiers and interactive undo limits can produce different results.

## First migration

Each page request resets the helper's buffer. A successful edit publishes
one revision. Saving still requires a successful edit since the last
request. The client owns interactive undo, so the helper retains zero
undo slots. Wire coordinates, digest encoding and conflict checks are
unchanged. File reads still use a bounded I/O buffer. The helper previously
kept a second 288 KiB draft array and copied every edited range into it.
It now writes leaf spans directly and hashes the rope in BLAKE3 order.
Only a 1 KiB hash chunk crossing a leaf needs a scratch copy. Computing a
digest still visits all bytes of the range.

## Snapshot transactions in the local editor

`internal--snapshot-commit` validates the originating view and its version.
It selects the shared full root when current, otherwise the supplied
accessible root. It validates offsets before adding the view displacement.
The C++ builder streams edits in ascending order. While building the new
root it records each payload's output byte position, including any bytes
in the partial leaf. Detached file inserts retain their input leaves and
use the old insertion boundary for the output offset.

The builder records both original byte endpoints alongside the scalar
range and replacement lengths. The standalone writer moves this array
into its undo history and uses it in both directions for marker motion.
On a 64-bit build each record takes 56 bytes, up from 32 for the former
standalone undo delta. The editor uses the same records until publication.
Applying edits right to left leaves the prefix before each replacement
intact. Even if a hook recaptures intermediate text, that prefix is
available from the pinned original. Large deletions retain slices and
property runs. Smaller ranges copy their text from the same version
and get properties from live intervals. A restricted root uses its own byte
origin. The candidate records its owner and modification tick. A
restricted Unicode result can coexist with a complete private root.

Only after building the candidate does the editor run modification hooks.
It applies immutable spans in reverse source order. A rooted
Unicode destination can publish each step without writing a gap.
The candidate stays rooted across GC. The undo group handles rollback.
The adapter checks hook effects and final lengths,
then publishes the same candidate without reading back the gap. This removes
the post-edit leaf walk, including the old full comparison when splice
history was unavailable. A regression test independently recaptures the
gap after a hook mutates the proposal. Single-edit publication and its
fallbacks are described below.

### Unicode transactions inside mixed storage

When a restriction excludes all escaped bytes, its public snapshot
is valid Unicode. A transaction can build its result in these local
coordinates. For a single replacement, convert the frozen output byte
offset to a character index and splice the corresponding range into
the current complete private Rope. The initial implementation did this
for every descending step. The untouched prefix still
uses the original restriction's byte origin. Hooks can capture intermediate
versions and undo can keep large deletions as detached Unicode slices.
The final candidate goes into the owner's restriction cache. The complete
private root retains both hidden edges, including their escaped bytes.
Widening across an escape still prevents public Unicode capture.

Terminal batch on ARM64 macOS, three fresh buffers per size. Each has
a hidden prefix of four-byte scalars and a five-character selection
between escaped bytes. Times are median milliseconds for committing
three edits with undo and profiling enabled, excluding setup and capture.

| Hidden prefix | 33877d2e8d3 | Private splices |
| --- | ---: | ---: |
| 1 MiB | 0.017 | 0.010 |
| 100 MiB | 0.394 | 0.016 |
| 1 GiB | unmeasured | 0.063 |

All six baseline transactions recorded materialization. All nine updated
runs retained deferred storage without a materialization event. Use the
same benchmark file with both executables. The 1 GiB check ran separately
on the updated editor.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(dolist (size (list 1 100)) (core-benchmark-mixed-transaction size))'
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-mixed-transaction 1024)'
```

### Sharing private versions in descending batches

For a batch with multiple changes, prepare a complete private result once
by replacing the accessible range with the frozen Unicode result. Root the
old and new complete versions across callbacks. Each intermediate join
adds the inaccessible prefix byte count to both proposal offsets. Undo
still indexes the original Unicode selection, so a hidden escape cannot
change the type or contents of a deleted fragment. Only the final step
publishes the complete prepared result. Its Unicode selection remains
a separate cache entry.

The editor-only `emacs_rope_storage_batch_step` counts leaves containing
escapes on each retained side. Directory entries store the count before
the page and a count within it. A boundary lookup inspects at most one
partial page per side and checks the clipped leaf separately. This lets
a join discard the last escape even if both inputs were mixed. Ordinary
`emacs_rope_batch_step` continues to reject either mixed input.

Terminal ARM64 macOS, median milliseconds over three fresh buffers,
1,000 disjoint replacements of alternating ASCII characters with 漢😀
between two escapes. The timed interval includes publication and undo
recording. It excludes initial capture and the final text check.

| Hidden prefix | 4c1a955f8d6 | Shared private versions |
| --- | ---: | ---: |
| 1 MiB | 12.768 | 1.802 |
| 100 MiB | 22.376 | 1.651 |
| 1 GiB | 121.398 | 1.833 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(dolist (size (list 1 100 1024)) (core-benchmark-mixed-batch size 1000))'
```

Preparing the private result still visits page references once. The
prefix count costs one additional size_t per page. A previously joined
input still requires flattening, and hooks requesting writable memory
can force a transition to the compatibility layout.

### Intermediate transaction snapshots

Given a complete original root and a frozen result, a descending
commit has only one moving boundary. Immediately after delta `e`, the
text is the original prefix ending at `e.first_byte` followed by the
result suffix starting at `e.offset`. Earlier replacements have not
run. All later replacements are already present. This also works for
deletions and consecutive insertions at the same original offset.

`emacs_rope_batch_step` shares both sealed directories and any overridden
entries. Each side stores its byte, scalar, UTF-16, leaf and LF offsets.
Only the two leaves intersecting the boundary may require new checkpoint
tables. This costs two logarithmic searches plus bounded leaf work and
does not allocate a directory proportional to the document. Byte spans
stop at the boundary. Copying a crossing range uses at most two walks.
Line and UTF-16 lookups translate coordinates through the corresponding
side, including an LF immediately before the join and the interior of
a surrogate pair. Whole-document longest-line statistics on an intermediate
version visit shared page summaries and the remaining individual leaves.

A retained version owns the two directory references independently of
both input handles. It can keep excluded text alive. No reference points
to the preceding intermediate version. Using a joined input in another
join flattens its selected ranges into a conventional directory, bounding
the lookup depth. Ordinary edits on these versions retain shared pages
and clipped leaves. The last effective edit still publishes the prepared
final root. Without a complete original root the editor retains the
per-splice fallback.

Run with both Terminal binaries on macOS arm64, using the same benchmark
source. The change hook retains every intermediate snapshot. Each edit
replaces one scalar with 新𠀀. Uniform text repeats 𠀀, mixed text repeats
𠀀aé and LF. Verification reads each replacement from the retained root
outside the timer. Undo can leave split leaves, so first-commit times
are separate from the median of five subsequent commits at the same
positions. GC and undo are outside the timed intervals.

```sh
"$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
  '(progn
     (dolist (m (quote (1 100)))
       (core-benchmark-intermediate m 256)
       (core-benchmark-intermediate m 256 t))
     (core-benchmark-intermediate 100 4096 t)
     (core-benchmark-intermediate 1024 256 t))'
/usr/bin/time -l "$EMACS" -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-intermediate 100 4096 t t)'
```

Median milliseconds over three processes per build, in old/new,
new/old, old/new order. The old build was f6c210346e4.

| MiB | Input | Steps | First old | First joined | Warm old | Warm joined |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 | Uniform | 256 | 2.473 | 2.418 | 0.991 | 0.961 |
| 1 | Mixed | 256 | 2.697 | 2.187 | 1.084 | 1.101 |
| 100 | Uniform | 256 | 5.458 | 3.341 | 1.175 | 0.431 |
| 100 | Mixed | 256 | 7.522 | 4.496 | 1.228 | 0.465 |
| 100 | Mixed | 4096 | 133.876 | 66.399 | 69.180 | 7.246 |
| 1024 | Mixed | 256 | 10.769 | 4.625 | 9.269 | 0.672 |

The warm 1 MiB mixed case increased by 0.017 ms. First-time mixed
cuts can still spend substantial time indexing partial leaves. In the
separate single-commit run without undo, median process peak RSS for
100 MiB and 4,096 edits fell from 547.6 to 264.2 MiB. This includes
input creation, the editor and the retained versions.

### Local editor transaction benchmark

Run the editor transaction benchmark after building the elisp-terminal preset.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el -f core-benchmark-transactions
```

Median elapsed milliseconds across three macOS trials, using the previous
editor and its matching Lisp at `59fdac7890c` and then the new pair.

| Workload | Gap first | Rope first |
| --- | ---: | ---: |
| 100 alternating ASCII/CJK replacements in a 16 MiB buffer | 3.195 | 1.815 |
| Insert one detached 16 MiB fragment | 0.574 | 0.254 |

Both cases warm the gap first and defer automatic GC. Initial capture,
file I/O and independent result checks are outside the timed interval.
The insertion still copies 16 MiB into the compatibility buffer.

## Inserting text from a live buffer

After before-change hooks run, `insert-buffer-substring` resolves source
positions against the updated text. With two current full Unicode roots
the destination retains the source leaves and both sides of its own
insertion point. Partial leaves alias their immutable allocation and
rebuild only their indexes. Self-insertion reads the previous root.
A small slice can keep a larger allocation alive. Text properties still
use editor intervals. A rooted destination can defer the writable copy
without reading back the gap to construct a root.

### Copying mixed text between buffers

After modification hooks, the editor resolves the source range against
the current version. The private storage splice accepts either strict or
mixed versions on both sides. It can share an entire source index, retain
full pages or reindex clipped edges. The result's escape flags describe
only the characters that survived. A strict selection taken from mixed
storage can therefore produce a Unicode destination. Public snapshot
replacement still rejects either mixed argument. Comparisons and
copies into binary buffers read private leaves directly.

For an unindexed source, the editor borrows at most two runs during one
core call. Multibyte input is validated across the split. Binary input
expands high bytes into escapes in blocks of at most 16 KiB. The core
checks the character and storage byte counts before publication.
Staged conversions can use the same path for a multibyte destination.
Unindexed destinations can still require the raw writer.
See [binary copies](#copying-characters-into-binary-rope-buffers)
for the current binary destination path.

When two views share text, insertion can split an interval inside the
source range or move it before the copy. The editor captures the selected
properties before insertion. This covers both self-insertion and
indirect buffers. Separate buffers can still use the original intervals
when copying their complete text.

Compare 244f54153f0 and this revision with the same updated harness
on ARM64 macOS Terminal. The destination shares an initial document of
supplementary Han characters. The mixed source starts from that same
version and adds the 4 KiB selection at its midpoint. The binary source
contains the selection between two delimiters. The repeated bytes are
FF, 00, 80 and LF. Insert at the destination midpoint or replace one
character there with an explicit zero diff budget. The timer excludes
setup, garbage collection and checks of the entire copied selection,
size and neighbors. Each cell gives the median of three process medians
of five fresh trials in milliseconds, before → after. All 180 original
calls recorded materialization. None of the 180 new calls did.

```sh
for mib in 100 500 1024; do
  for trial in 1 2 3; do
    out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-mixed-copy $mib)" || exit 1
  done
done
```

| MiB | Mixed insert | Mixed replace | Binary insert | Binary replace |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 2.461 → 0.004 | 2.396 → 0.006 | 0.086 → 0.007 | 0.083 → 0.008 |
| 500 | 13.156 → 0.009 | 12.974 → 0.008 | 0.381 → 0.010 | 0.375 → 0.011 |
| 1024 | 25.859 → 0.020 | 25.805 → 0.016 | 0.763 → 0.018 | 0.759 → 0.020 |

### Selecting Unicode from an unindexed source

A current destination root also supports `insert-buffer-substring` and
`replace-region-contents` from a source with no usable Unicode root.
After hooks run, the Rope core validates one or two runs and retains
the destination prefix and suffix. Bytes outside the requested range
can be invalid. ASCII from unibyte sources uses the same Unicode path.
Selections with escapes now use the private splice described above. No Elisp or Scheme migration is needed.

The macOS ARM64 Terminal benchmark inserts 64 KiB of supplementary Han
characters or replaces one ASCII character with that text. The source
split is inside the selection. Each cell is the median of five calls.
Document construction, verification and removal are outside the timer.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (n '(100 500 1024)) (core-benchmark-raw-source n) (core-benchmark-raw-source n t))"
```

| MiB | Insert at 50c38d2b2ba ms | Insert now ms | Replace at 50c38d2b2ba ms | Replace now ms |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 5.040 | 0.044 | 2.688 | 0.045 |
| 500 | 26.099 | 0.047 | 13.278 | 0.048 |
| 1024 | 62.954 | 0.054 | 25.692 | 0.059 |

### Sharing leaves between indexed buffers

Run the following with a Terminal build. Each process creates a UTF-8
file, opens it once, then inserts the entire source between two Han
characters in each of three fresh buffers. Timings include growing the
destination gap. File preparation and verification are outside the timer.

```sh
for mib in 1 16 100 500; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el \
    --eval "(core-benchmark-buffer-insert $mib)"
done
```

Local macOS medians compared with the build at `7bbc12baa24`. Peak RSS
includes source preparation and all three trials in one process per size.

| MiB | Previous median ms | Shared median ms | First in process ms (old / new) | Peak RSS MiB (old / new) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 4.545 | 0.019 | 6.208 / 1.569 | 29.4 / 30.3 |
| 16 | 25.171 | 0.246 | 27.815 / 2.492 | 103.0 / 84.8 |
| 100 | 136.665 | 1.559 | 147.287 / 7.302 | 445.8 / 341.2 |
| 500 | 704.768 | 7.866 | 704.768 / 28.776 | 2059.0 / 1550.8 |

For every size the Rope payload counter fell from the file length plus
six bytes to zero. It excludes indexes and the writable view. These
measurements cover a full source with a warm index. The first insertion
in each shared-build process was slower than the subsequent two.
In the Alpine Linux ARM64 guest the 100 MiB trial took 71.361 ms on
first use and 12.991 ms at the median, with zero Rope payload bytes
copied. That build still copied bytes into the Linux writable view.

### Copying into a buffer without a root

The conversion path in `buffer_range_bytes` borrows scalar-aligned runs
from the same reader as search. It clips each run to the requested end.
An unindexed destination can stage its own writes without requesting
a writable copy of the source. During replacement recovery, a binary
Rope can supply any number of leaves. Only unindexed text is borrowed
as a single contiguous range.

```sh
for mib in 1 16 100 500; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-unibyte-copy $mib)"
done
```

Each trial starts with a fresh shared Unicode source and copies seven
supplementary Han characters around its midpoint to a unibyte buffer.
The timer excludes source setup, GC before the copy and verification of
the seven zero bytes. These are medians of three macOS arm64 Terminal
trials per size. The shortest times are near the timer resolution.

| Source MiB | At `88fda47003b` µs | With run reader µs |
| ---: | ---: | ---: |
| 1 | 71 | 2 |
| 16 | 808 | 1 |
| 100 | 4930 | 1 |
| 500 | 23571 | 3 |

All twelve old trials materialized the source. All twelve new trials
kept it deferred. In a separate 500 MiB trial with a directly populated
source, the change in process RSS reported by `process-attributes` across
one copy fell from 512048 KiB to 32 KiB. These are process samples,
which include incidental allocations and do not measure peak usage.

## Literal search and substring comparison

`src/text-reader.h` caches a scalar-aligned run and its one-based
logical byte bounds. `emacs_rope_leaf` returns the containing leaf even
when a backward probe lands on a continuation byte. No copy or trailing
NUL is required. The fallback reader exposes one side of the gap.
Readers are local to the operation and cannot survive a buffer edit.

Boyer-Moore skips using offsets in one run and checks a candidate with
a separate cursor that may cross any number of leaves. A failed probe
leaves the skip cursor intact. Search registers are set after scanning,
including the last partial result if a requested count was too large.
The scalar path handles case mappings with different encoded widths.
Substring comparison skips identical byte runs in matching encodings.
For a differing run it decodes scalars and applies the caller's case
table, then reports the signed character index of the first mismatch.

Run the Terminal benchmark with

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/substring-benchmark.el -f core-benchmark-literal-reads
```

Two macOS runs of three trials each against `a5b0258d563`. Each buffer
has 16 MiB of supplementary Han text between two delimiters. Search
looks for a two-character literal at the far end in each direction.
Comparison differs only at the final character. Times are medians in ms.

| Operation | Previous run 1 / 2 | Rope run 1 / 2 |
| --- | ---: | ---: |
| Forward | 8.803 / 9.623 | 8.912 / 8.762 |
| Backward | 2.283 / 2.479 | 2.432 / 2.289 |
| Compare | 16.350 / 16.936 | 0.361 / 0.358 |

The search timings varied in both directions. On a separate 4 MiB
all-a input, a failed search for `ba` took 7.4 ms compared with 5.9 ms
previously in one trial. Frequent rejected candidates remain a cost.
The comparison speedup depends on long identical byte runs.
The Linux ARM64 guest recorded medians of 8.636 ms forward, 2.314 ms
backward and 4.223 ms for comparison on the same Han workload.

## Regular expressions across leaves

The matcher stores a byte offset from the accessible start in every
capture and failure frame. Offset zero is valid. The unset value is
-1. Only compiled pattern instructions use pointers on the failure
stack. The consuming limit can be earlier than the accessible end,
so line and word assertions may inspect a character outside the
match limit. Anchored scans search each candidate run for LF in the
requested direction, including when narrowing starts inside a leaf.

A buffer search pins the current full root across syntax callbacks.
For a live fallback the matcher roots the buffer and checks the text
tick and accessible byte range before borrowing each run. It retains
only the run bounds. A syntax callback can publish a first full Rope
and release the layout immediately. On resume the reader uses the
current snapshot's leaf cache without retaining its root across Lisp.
String input uses one fixed span. The fastmap stops at
each run boundary. Backreferences use separate cursors for the
capture and the candidate. Exact matching compares the common run
length. Folded matching advances the two scalars independently.

The callback regression starts in a raw buffer. After matching the
first capture, a syntax lookup publishes a root before the matcher
consumes a backreference. The test covers looking-at, both search
directions and GC. The benchmark omits GC during the callback.

Run the current benchmark file with each Terminal binary. Results
below are median milliseconds over three runs in each of three
processes per build on macOS arm64, 16 MiB. In the promotion case,
9daba965a6a retained a writable view in all nine trials. The live
reader released it in all nine. Forward scans were slightly slower.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/substring-benchmark.el \
  --eval '(progn (core-benchmark-regexp-reads) (core-benchmark-regexp-reads 16 t) (core-benchmark-regexp-promotion))'
```

| Input | Operation | 9daba965a6a | Live reader |
| --- | --- | ---: | ---: |
| Rope | Forward | 5.246 | 5.269 |
| Rope | Reverse | 0.647 | 0.647 |
| Rope | Backreference | 12.891 | 10.803 |
| Raw | Forward | 5.179 | 5.272 |
| Raw | Reverse | 0.599 | 0.606 |
| Raw | Backreference | 17.998 | 17.969 |
| Raw to Rope | Capture, promote and backreference | 21.716 | 19.310 |

The following benchmark uses 16 MiB of supplementary Han characters
with a separator between equal halves. It checks the final character,
searches backward for the first line start, then captures the first
half and matches the second by backreference.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/substring-benchmark.el -f core-benchmark-regexp-reads
```

Median milliseconds across three macOS Terminal trials compared with
`bcd3d6d2cc4`. Capture of the initial root is outside the timed region.

| Operation | Previous | Rope |
| --- | ---: | ---: |
| Forward character class and end anchor | 4.994 | 5.367 |
| Reverse line start | 6.852 | 0.624 |
| Capture and backreference | 8.835 | 12.084 |

The long single line favors the reverse LF scan. Forward search and
the capture workload regressed in this sample. The latter includes
the repeated character class that builds the capture. The benchmark
does not isolate the cost of comparing a backreference.
On the Linux ARM64 guest, the same three operations took 3.062 ms,
3.903 ms and 10.790 ms respectively at the median.

## Reordering captures

`emacs_rope_compose` interprets source ranges as scalar offsets and
literal ranges as byte offsets. It retains shared pages and slices of
edge leaves. The detached fragment has a GC owner during hooks.
After hooks, `replace_range_1` splices it into the then-current root
when available. Only eager views need the inserted bytes. Escaped
templates continue to drop text properties. Unibyte buffers, raw bytes
and missing roots use a bounded run reader and a flat replacement
string. Recording undo can still allocate the deleted text.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/substring-benchmark.el -f core-benchmark-replace-match
```

The benchmark swaps 8 MiB of supplementary Han characters with 8 MiB
of emoji and inserts one ASCII colon. It retains the original snapshot,
disables undo and times only `replace-match` with fixed case. It checks
both versions and the live text after each trial. Median of three
macOS Terminal runs, with a fresh buffer each time.

| Implementation | Time (ms) | Payload copied into published root |
| --- | ---: | ---: |
| `fb47bc9080c` | 30.711 | 16,777,217 bytes |
| Shared captures | 0.303 | 0 bytes |

The counter excludes the one literal byte copied into the fragment,
index allocations and compatibility gap writes. The latter can benefit
from macOS copy-on-write mappings. These numbers do not measure a
complete search or an undo-enabled interactive replacement. The same
shared-capture trial on Linux ARM64 took 0.440 ms at the median,
with zero payload bytes copied into the published root.

## Comparing and replacing live ranges

The editor first removes
the common prefix and then the nonoverlapping common suffix from the
comparison. This follows the same order as the first two loops of
`compareseq`. With two roots the C++ reader skips identical spans by address and
compares independent leaf spans by bytes. A mismatch inside a scalar
excludes the whole character on either side, including a byte escape.
Every 65,536 characters or sooner the C caller can quit or enforce the
deadline. A timeout replaces the original destination range with exactly
the requested source range, including vector bounds.

If either root is missing, two storage readers walk the same edges by
logical byte position. Each reader borrows only its current span until
the next interrupt check. Equal eight-byte words count as eight
characters when both sides are single-byte or the word is ASCII.
Otherwise the readers decode individual characters, mapping high
unibyte values to escaped bytes. The suffix starts at each range's
own end, so the byte counts can differ even for identical characters.

Only the remaining middle needs diagonals and change bitmaps. A bounded
draft comparison can predecode that middle. For other comparisons the
editor keeps a cursor per storage root. Adjacent comparisons advance or
back up within a leaf. A jump or leaf crossing seeks by character index.
When both accessible prefixes are ASCII, the cursor indexes bytes from
the leaf origin. Draft results are relative to the original inputs.
Before and after hooks still receive the original full replacement bounds.
The working set can still scale with both input lengths when changes
span the entire document. Independent equal inputs still need a linear scan.

After the before-change hooks return, the editor checks both text
revisions and verifies that the original ranges remain accessible.
A failed check signals an error before applying the script. Edits made
by the hook itself survive. Property changes alone keep the script
valid. If an indirect source shares the destination text, the editor
stages the source middle and its properties in a temporary buffer.
A replacement near the end can otherwise shift an earlier source
range. For example, replacing the first six characters of
`abcdefgbZcQhi` with characters 6 through 11 should yield
`fgbZcQgbZcQhi`. Reading the changing source produced
`gbbQcQgbZcQhi`. The regression suite compares 84 pairs of views
against independent source buffers, including properties and undo.
Individual runs still commit separately. A later undo callback failure
can leave earlier changes applied.

On this Mac the following median command times cover three fresh pairs
of independent buffers per row, with undo and profiling enabled. Two
equal runs of supplementary Han surround 漢 in the destination and 語a
in the source. The outermost characters are 前 or an escaped 255. Neither
version reported writable view materialization. In the 100 MiB case the
two diagonal arrays and bitmaps requested about 806 MiB before trimming
and 98 bytes afterwards on a 64-bit build. Those are allocation sizes,
not measured resident memory.

| Interior | Outer characters | Before (ms) | After (ms) |
| --- | --- | ---: | ---: |
| 1 MiB | Unicode | 1.918 | 0.035 |
| 1 MiB | Escaped | 10.744 | 0.030 |
| 100 MiB | Unicode | 184.258 | 3.238 |
| 100 MiB | Escaped | 2256.629 | 3.259 |

With a unibyte source and 16 MiB of ASCII around a change from `z` to
`ya`, the median of three runs
fell from 107.709 ms at `0b62fc59011` to 1.761 ms. With byte 255 on
both outer edges it fell from 108.781 ms to 1.520 ms. Neither run
materialized a writable view. The requested diff workspace fell from
about 516 MiB to 98 bytes. To compare, load the updated benchmark
file with both Terminal executables.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-region-diff 16 nil t) (core-benchmark-region-diff 16 t t))'
```

A separate shared-storage trial doubled a single MiB ten times and
compared two logical GiB documents with the same midpoint change. The
command took 6.289 ms. Peak process RSS including setup and undo was
29,900,800 bytes. The shared fixture measures reuse of existing leaves.
It does not measure reading two independent GiB files from disk.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 100)) (dolist (mixed '(nil t))
            (core-benchmark-region-diff size mixed)))"
/usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
  -l test/core/transaction-benchmark.el -f core-benchmark-shared-diff
```

`emacs_rope_replace_range` builds a root from the destination prefix,
the selected source range and the destination suffix. Insertion is the
empty destination range case. The inputs may be the same root. No
temporary slice is needed. Each changed run in a diff publishes its
own successor. A raw reader can recover the view from that version.
Conversions and buffers without two complete roots use the same
two-span reader for insertion and replacement. Overlapping fallback
replacements stage their bytes before deletion. Undo continues to
record deleted text and the editor handles properties separately.

Run both comparisons with the Terminal build.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/live-edit-benchmark.el \
  --eval '(core-benchmark-buffer-replace nil t)' -f core-benchmark-buffer-replace
```

Local macOS medians of three trials against `ecc7add3f0d`. Each pair
contains 262144 matching characters on either side of a single change.
The direct case sets MAX-SECS to zero to replace the entire range.
Total time includes obtaining the current snapshot using the previous
root as a baseline. Independent text checks follow the timed section.

| Input and operation | Edit ms (old / new) | Total ms (old / new) | Rope payload bytes copied (old / new) |
| --- | ---: | ---: | ---: |
| ASCII diff | 2.233 / 2.265 | 2.279 / 2.266 | 65536 / 0 |
| ASCII direct | 0.014 / 0.012 | 0.367 / 0.012 | 524289 / 0 |
| Supplementary Han diff | 338.787 / 4.015 | 338.853 / 4.015 | 65535 / 0 |
| Supplementary Han direct | 0.052 / 0.036 | 1.770 / 0.036 | 2097155 / 0 |

The counter excludes the writable view and index metadata. This workload
has long matching runs. Dense differences can still require many root
updates and partial leaf indexes.

## Short appends and retained versions

For a single EOF insertion of up to 1 KiB, the C++ writer can move a
256–1023 byte final leaf into an 8 KiB append block. The first version
pays for the block and copies the existing tail once. Subsequent
appends claim space beyond the last published byte and copy only the
new payload. The index resumes UTF-8 validation, LF statistics and
UTF-16 counting at the old scalar boundary. When a write crosses a
KiB checkpoint, the new prefix entry can fall exactly at the old end.

Promotion rebuilds the last page once to release the old leaf, which
could reference a large mapping. Further extensions share every sealed
page and the directory. The root owns one replacement entry for the
last slot, with no chain of prior versions. Page starts stay fixed.
A seek beyond the sealed end but below the version limit lands in that
slot. Line lookup, UTF-16 conversion and range reads use its new bounds.
A splice retaining the entire final page must repack it with the current
entry since the sealed page totals predate the extension.

Each version exposes a fixed byte length and checkpoint count. Only
one branch can extend a given end offset. A competing writer, a full
block or a non-EOF edit uses the ordinary splice builder. The leaf's
shared owner keeps the bytes and prefix entries alive independently
of the writer. Holding a short slice can pin the entire block. The
allocation estimate charges the block once, while the copied-byte
counter records bytes written by each edit. The version handle now
includes a pointer to the append block and a shared pointer to the
replacement entry. In the macOS arm64 restore benchmark, two handles
now account for 368 bytes at all four sizes (1, 16, 100 and 500 MiB).
This includes 32 bytes per pair for the new shared pointers. An extension
also charges for its new entry. Shared ownership bookkeeping and allocator
overhead are outside these estimates.

`core.snapshot` exercises four starting alignments, 1000 mixed-width
appends per alignment, a fork from an old version, UTF-16 surrogate
boundaries, line statistics and byte offsets. A separate macOS check
with address and undefined behavior sanitizers appended 3000 lines
on each of eight threads from the same version and verified the
source and every result against independent strings.

## Temporary buffers

Once the editor is initialized, hook suppression no longer selects a
storage backend. Multibyte temporary buffers start with the same empty
root as other buffers. The first Unicode insertion can publish its own
version without allocating the writable layout. Restoring multibyte
mode can build the index while validating the UTF-8 input. Binary buffers also start with an indexed root.

Tests and benchmarks that explicitly need the fallback use
`core-test-use-raw-text` from `test/core/raw-fixture.el`. The fixture requests
a writable address and drops the empty root explicitly. This exercises
the unindexed reader until the next capture, including newline caches, CJK columns,
regexp search, partial snapshots and indirect restrictions.

Run the following against the previous and current Terminal editors.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-temporary size))"
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  -f core-benchmark-append-lines
```

The first benchmark inserts one prebuilt string of U+20000 into a
fresh temporary buffer, then requests its first snapshot. The table
reports macOS arm64 medians of three trials in ms against ea358c0e18e.
Each column is a separate median.

| MiB | Old insert | New insert | Old snapshot | New snapshot | Old total | New total |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.053 | 0.623 | 0.605 | <0.001 | 0.658 | 0.623 |
| 16 | 0.783 | 10.648 | 11.194 | <0.001 | 12.067 | 10.648 |
| 100 | 4.808 | 61.476 | 63.719 | 0.001 | 68.527 | 61.477 |
| 500 | 24.955 | 334.461 | 337.400 | 0.001 | 363.570 | 334.462 |

Initial insertion now pays for validation and indexing. The first
snapshot reuses that version and approaches timer resolution. A caller
that never needs the index pays more for the write.

The second benchmark appends 10000 short mixed-script lines with normal
GC. The old temporary gap took 1.977 ms with no collections. Enabling
persistent versions before optimizing the tail took 88.106 ms and 25
collections. Shared tail storage reduced that to 28.503 ms and nine
collections.

In a paired macOS arm64 Terminal rerun, the median of three trials
fell from 29.421 ms at `3fd3d01e9e2` to 15.005 ms with shared index
pages. Collections fell from nine to four in each trial. In a Linux
arm64 guest the new median was 8.249 ms with one collection per trial.
There was no paired Linux baseline. Repeated short writes remain slower
than the unindexed path on macOS. Every insert still publishes a version
and allocates index metadata. Constructing one string before insertion
can reduce this cost when no intermediate change hooks are needed.

## Ordinary editing with a live root

A complete current Unicode root enables immediate publication in
`insert_1_both`, string and buffer insertion, `del_range_2`, buffer replacement and ordinary
same-encoding string replacement. All three insertion paths now share
one update of bounds, markers, intervals and the text tick. Direct input
can leave a nonempty rooted view deferred. Encoding conversions
and copies without two current Unicode roots can stage bytes in unused
gap space before building the candidate. The editor roots it across undo bookkeeping and installs it
on the base before after-change hooks. Narrowing still constrains the
edit. Undo uses the same writers when replaying insertions and deletions.

The single-edit builder retains untouched pages. It aliases large partial
leaf edges and rebuilds their sparse indexes. Edges shorter than 1 KiB
are packed with the payload to avoid one fragment per key. This bounds
the extra edge bytes copied per operation, though rebuilding indexes and
the page directory still costs time. Multi-edit batches retain their
streaming builder.

This path requires an existing complete root. Partial roots, raw bytes,
untracked in-place changes and direct gap writes still need fallback capture.
The editor retains its Lisp undo list. The standalone
C++ writer can restore a root directly, while editor undo replays changes.

Run `out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/live-edit-benchmark.el -f core-benchmark-live-edits`.
The macOS Terminal benchmark starts with a full 16 MiB ASCII root, warms
the gap, enables undo and defers automatic GC. Each trial inserts 1,000
CJK characters at one cursor and backspaces over them. The reader case
requests a snapshot after each operation. Values are medians of three
trial means in microseconds, compared with `3fb4d9b16cf`.

| Snapshot after each edit | Insert before | Insert now | Delete before | Delete now |
| --- | ---: | ---: | ---: | ---: |
| No | 0.509 | 2.295 | 0.280 | 2.007 |
| Yes | 15.551 | 2.416 | 15.221 | 2.126 |

Maintaining the root adds work with no readers. It avoids recapture for
readers tracking each version. The benchmark excludes redisplay and GC.

The standalone benchmark below was rerun with single-edit sharing.
Payload counts exclude index metadata. The earlier builder copied
32,443 bytes per distributed insertion on average.

| MiB | Load ms | Snapshot ns | Insert µs | Undo µs | Payload bytes | Peak MiB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1.05 | 3.56 | 23.73 | 0.038 | 42 | 4.0 |
| 16 | 14.27 | 3.55 | 25.50 | 0.038 | 42 | 34.3 |
| 100 | 85.29 | 3.60 | 27.92 | 0.032 | 42 | 203.8 |
| 500 | 425.03 | 3.60 | 30.02 | 0.038 | 41 | 1010.4 |

## Shared views in the local editor

The base buffer owns one GC-traced snapshot slot shared by all its
indirect views. Publication from capture, file load or transaction
updates that slot. Full views at the same character tick reuse the
same root. The native capture checks the optional caller baseline and
the published root. A missing or stale argument no longer forces a
second copy when a current enclosing version is available. Returning a
slice leaves the owner slot and its splice history unchanged.
A narrower view is derived only when the cached
range contains it. Otherwise the editor captures the accessible text
from the gap. The cache holds one reference per base, so disjoint views
without an enclosing snapshot can still displace each other.

The C++ `TextStorage::slice` and the editor call `emacs_rope_slice`.
Both ends use zero-based scalar offsets. Complete pages and leaves are
retained. For a partial leaf the new index aliases the selected bytes
through the original shared owner and rebuilds the sparse prefixes for
that range. The slice is readable after the parent dies. Empty ranges
allocate no leaves. A view no longer needs a parent field. Publication
replaces the base reference. Killing the base clears it. A fallback edit
can leave a stale baseline resident until recapture. This costs up to
one retained version per base, in addition to any explicit readers.

In a macOS terminal test with a 16 MiB ASCII base, a fresh indirect
view captured the middle 8 MiB and inserted a three-byte character.
The view previously allocated 8 MiB of new text and now allocates zero
text bytes. The base reused the root published by that transaction
after the view was killed. Index metadata and the edit itself still
allocate memory.

Point, restrictions, hooks and read-only checks remain local to the
requesting view. Character ticks and undo remain shared. A killed view
cannot authorize writes through a surviving base. Only the base can
start an asynchronous save. Public Elisp and Scheme APIs are unchanged.

## Character, byte and UTF-16 positions

`TextStorage` maps scalar offsets with `byte_offset` and `utf16_offset`.
The reverse operations are `character_at_byte` and `character_at_utf16`.
All accept EOF and return an empty optional outside the text. A UTF-8
continuation byte belongs to its enclosing scalar, matching Elisp
`byte-to-position`. An offset inside a surrogate pair has no exact
scalar boundary. Cocoa range clipping preserves the unused unit.

For a full current root, position conversion can now skip marker-list
searches, temporary marker allocation and walks over the gap spans.
After looking up the leaf, reverse byte lookup counts lead bytes from
the nearest indexed boundary. Known editor endpoints and single-byte
regions still allow direct interpolation. Stale, partial or non-Unicode
text retains the old scanner. Input context, accessibility ranges and
logical line queries use the displayed buffer's root.

The macOS Terminal load benchmark accepts a midpoint edit mode.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el \
  --eval "(core-benchmark-buffer-load 100 nil 'middle)"
```

Median milliseconds over three fresh mixed UTF-8 visits per build.
The first timer covers `goto-char`. The second covers insertion with
the initial snapshot retained. Microsecond measurements are approximate.

| MiB | Prior seek | Indexed seek | Prior insert | Indexed insert |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.192 | 0.001 | 0.014 | 0.018 |
| 16 | 3.158 | 0.001 | 1.095 | 1.093 |
| 100 | 19.590 | 0.001 | 7.244 | 7.273 |
| 500 | 98.149 | 0.001 | 36.191 | 36.405 |

At this stage midpoint insertion still moved half the compatibility
buffer. See [distant edits](#distant-edits-with-a-live-rope) for current costs.

## Indexed line motion

When a full Unicode root matches the current character tick and both
lengths, `find_newline_internal` sends scalar bounds to the rope. It
subtracts LF ranks and locates the matching line start, including the
byte position needed by redisplay. Both directions return the position
after the matching LF. Short scans and long jumps use the same rule.
Missing, partial and stale versions scan reader runs without triggering
capture. The region cache records only LF-free intervals. A reverse scan
resumes before the last LF if more matches are needed, but returns the
position after it when the requested count is reached.

Run from the repository root after building the elisp-terminal preset.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/line-motion-benchmark.el -f core-benchmark-line-motion
```

On macOS the median of three trials for 100 pairs of long jumps was
735.223 ms before publication and 0.081 ms with the index. Each pair
starts at the beginning, moves 600,000 lines forward and 400,000 back.
The benchmark checks the position sum and disables the region cache
in both cases. It excludes capture, uses repeated targets and measures
neither interactive redisplay nor short-distance motion.

Repeating this test against `306d4930105` on macOS gave 769.029 ms
before and 879.409 ms after the reader change for the unindexed path.
The indexed path took 0.084 and 0.082 ms respectively. The fallback
regression matters for temporary buffers and non-Unicode input.

## XML and HTML regions

`xmlReadIO` and `htmlReadIO` request bytes synchronously. The callback
copies at most the requested count into libxml2's input buffer, bounded
by the region end. It refreshes fallback addresses after allocations.
The parser handles partial UTF-8 characters across requests. There is
no editor-side copy of the full input. Building the DOM still costs
memory proportional to the document.

On macOS arm64 Terminal, parsing a single `<p>` containing 2,097,152
copies of 漢 with a current Rope took 16.23 ms before this change
and 16.20 ms after it (median of seven fresh buffers, timing only
`libxml-parse-xml-region`). The gap started at character position 5.
It previously moved to 2,097,160 and now stays at 5. Treat the timing
difference as noise. The regression test checks the DOM and gap for
both indexed text and unibyte UTF-8, including a split inside 𠀀.

## Base64 regions

The input cursor refills between octets. Triplets, quartets, wrapping
and padding can span leaves. The codec finishes reading before the
insert and delete operations run, retaining the existing marker and
undo behavior. Output still requires a contiguous temporary allocation.
For CJK text, explicitly select an encoding, for example
`(base64-encode-string (encode-coding-string text 'utf-8-unix) t)`.

Run `(core-benchmark-buffer-load 500 nil 'base64)` from
`test/core/buffer-load-benchmark.el` to time rejection of the first
two characters (emoji and Chinese) with the gap initially at EOF.
The table reports median microseconds over three visits on macOS arm64
with the Terminal build. It includes error handling and excludes loading,
snapshot creation and gap positioning. The first call incurred extra
startup cost. These numbers measure avoided gap movement on failure,
not successful conversion throughput.

| MiB | fd23dd2849f | Streaming |
| ---: | ---: | ---: |
| 1 | 102 | 1 |
| 16 | 2096 | 1 |
| 100 | 11854 | 2 |
| 500 | 59321 | 3 |

## Whole-buffer statistics

`TextStorage::line_statistics()` and `emacs_rope_line_statistics` read
an immutable root without traversing its pages. The summary for each
range holds LF count, leading and trailing fragment lengths and the
longest line in bytes. A join compares both maxima with the length of
the left tail plus the right head. If a range contains no LF, both
fragments cover its entire length. This handles a single line spanning
many shared pages without scanning the unchanged text after each edit.
A 32 KiB leaf uses four 16-bit fields in place of its old LF counter.
Each 32-leaf page uses four 32-bit fields in the directory. The root
uses native sizes.

UTF-8 validation collects this information alongside scalar and UTF-16
offsets. The scanner can consume eight plain ASCII bytes or eight LFs
together. A mixed word containing LF or any high byte goes through the
scalar loop. Existing per-KiB LF checkpoints still support line motion.
Equal-width substitutions reuse the summary only when LF membership
is unchanged. Splits index the new boundary slices.

Elisp `buffer-line-statistics` counts a final unterminated line only
when it has content. Thus an empty buffer has no lines and a trailing
LF adds no extra empty line. The snapshot position API still assigns
EOF a logical line. CR counts as content. Mean byte length is total
bytes excluding LF divided by the line count, or zero for empty text.
Both statistics and `buffer-hash` ignore narrowing. Hashing consumes
each run in order and remains linear. Without a current full root the
statistics scan tracks line start across runs. The old gap scan counted
the pre-gap bytes twice when advancing past a split line. For example,
a gap after `abc` in `abcde\nx\nyz\n` yielded two lines instead of three.

Run the UTF-8 file benchmark in a separate process for each size and
build. It checks 64-byte rows containing an emoji, a Han character,
ASCII and LF. Each visit warms the query, then averages five calls or
10,000 for a warm-up under 100 microseconds. Times include the Elisp
loop and result list allocation. The table reports macOS Terminal
medians across three visits against 3cf9bdb5f06. Load time includes
index construction and excludes the statistics calls.

```sh
for mib in 1 16 100 500; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el \
    --eval "(core-benchmark-buffer-load $mib nil 'statistics)"
done
```

| MiB | Previous query µs | Indexed query µs | Load ms (old / new) |
| ---: | ---: | ---: | ---: |
| 1 | 109.8 | 0.128 | 0.853 / 0.425 |
| 16 | 1737.2 | 0.127 | 12.002 / 5.792 |
| 100 | 10093.4 | 0.130 | 72.811 / 36.112 |
| 500 | 53148.8 | 0.135 | 361.303 / 190.685 |

The load improvement depends on the long ASCII runs in this fixture.
In a separate macOS check, 262,144 rows of 16 copies of 漢 followed
by 𠀀かな한字 and LF took 22.277 / 19.302 ms to insert from a UTF-8 file
into an empty indexed buffer (median of three). These rows use scalar
validation for the multibyte text. In the Linux ARM64 guest the original
100 MiB mixed fixture took 90.335 ms to load and 0.141 µs per indexed
query at the median.

## Redisplay and absolute byte ranges

`scan_buffer_lines` accepts absolute byte bounds. The Rope ranks LF
directly at either byte or scalar offsets with the same page and leaf
prefixes. A byte limit inside a scalar is returned unchanged when the
scan falls short. A successful reverse scan stops just after the LF.
Redisplay excludes that last LF from its returned line count. The
Tree-sitter adapter counts all intervening breaks and finds the start
of the target line only when the line changed. Selective display uses
a run scan for CR and LF. No query changes the buffer restriction.

The Tree-sitter input cursor belongs to a single synchronous
`ts_parser_parse` call. Its offsets are relative to the parser's
visible start. The callback stops at the visible end or the current
leaf boundary, whichever comes first. Without a current full root
it stops at the gap or buffer end instead of reading through the gap.
The buffer owns the borrowed text during synchronous parsing.
[Speculative parsing](EVOLUTION.md#background-tree-sitter-parsing) instead
pins an immutable native version before launching a worker. Its input
callback clips reads to that version's saved byte bounds.

On macOS Terminal, `core-benchmark-parser-input` in
`test/core/line-motion-benchmark.el` took 9.475 ms with the previous
one-character callback and 7.839 ms with runs (median of three fresh
parses, tree-sitter-json 0.24.8). The input is a quoted 4 MiB payload
of U+20000. Timing excludes buffer construction, snapshot publication
and parser creation. This measures initial parsing, not edit latency.

The parser borrows private mixed leaves as well. The callback supplies
the same internal byte stream as the gap reader, including invalid UTF-8
for byte escapes. Keep those offsets consistent with the edit and
line-column APIs. This change does not authorize private storage for
Unicode snapshot services. The JSON differential test compares trees
and node positions before insertion of an escape, after insertion and
after repair, with collection and a buffer switch between parses.

Run with tree-sitter-json 0.24.8 in GRAMMARS. Each fresh parser reads
a quoted 4 KiB payload after a hidden prefix of ASCII and one escape.
The following macOS Terminal numbers are the median of three process
medians, each covering five first parses without setup or GC.

```sh
for trial in 1 2 3; do
  "$EMACS" -Q --batch --eval '(setq treesit-extra-load-path (list (getenv "GRAMMARS")))' \
    -l test/core/line-motion-benchmark.el \
    --eval "(dolist (n '(1 100)) (core-benchmark-parser-mixed n))"
done
```

| Hidden MiB | 5a3b0d71345 ms | Mixed leaves ms | Full copies before / after |
|---|---:|---:|---:|
| 1 | 0.021 | 0.009 | 15 / 0 |
| 100 | 0.707 | 0.009 | 15 / 0 |

Each editor snapshot has an editor-thread cursor for scalar probes
including display, three machine words on a 64-bit build. Publication clears the
cursor. The snapshot owns the leaf storage, so redisplay can reacquire
the current version after callbacks without retaining old versions on
copied iterators. Buffers without a full current root use the
compatibility reader.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/line-motion-benchmark.el -f core-benchmark-display-lines
```

Median milliseconds across three trials in macOS Terminal on 16 MiB
of Han text with 65,536 lines. The root is published before timing.
The Tree-sitter probe measures coordinates from a reset point cache
and excludes parsing. The first indexed line-number trial took 1.572 ms.

| Operation | `f3bc9c9bcfa` | Indexed |
| --- | ---: | ---: |
| 100 line numbers near EOF | 59.526 | 0.079 |
| One Tree-sitter byte column near EOF | 6.091 | 0.002 |

On the Linux ARM64 guest the 100 indexed line numbers took 0.071 ms
at the median. This guest build did not expose the Tree-sitter probe.

## Character and syntax motion

`skip-chars-forward`, `skip-chars-backward`, `skip-syntax-forward` and
`skip-syntax-backward` share a cursor over scalar-aligned runs. The
cursor holds a character position and byte position, stops at the
requested limit and checks for quit at least every 65,536 characters.
Syntax scans end the run at the next property boundary before invoking
any propertization callback. A backward scan uses the run containing
the byte immediately before the cursor, even when point is at EOF.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/substring-benchmark.el -f core-benchmark-skip
```

Median milliseconds for three 16 MiB scans in macOS Terminal. Each
cell shows `306d4930105` followed by the reader implementation. Both
use a published root. The character set excludes a literal space and
the syntax set excludes whitespace. The benchmark checks the distance
after each scan and excludes snapshot creation.

| Input | Characters forward | Characters backward | Syntax forward | Syntax backward |
| --- | ---: | ---: | ---: | ---: |
| ASCII | 12.992 / 4.455 | 12.543 / 4.373 | 30.168 / 26.021 | 24.319 / 30.324 |
| Supplementary Han | 7.565 / 3.534 | 10.817 / 5.436 | 15.154 / 15.188 | 18.422 / 18.405 |

The byte map handles ASCII sets without decoding every scalar. ASCII
reverse syntax motion regressed in this sample. The Han syntax results
were close. These timings exclude dense property changes and callbacks.
In the same column order, Linux ARM64 medians for the reader were
4.133, 4.096, 28.750 and 28.938 ms for ASCII and 3.113, 6.797, 10.683
and 13.085 ms for supplementary Han.

### Scalar reads

`buffer_read_at` borrows one character or a byte inside it from the
current full root. The caller must consume it before the next allocation,
edit or callback. An EOF probe sees a zero sentinel. On a cache miss
the editor looks up one scalar-aligned leaf. The cache belongs to its
immutable version and includes a half-open range of one-based byte
positions. Indirect buffers can reuse it without sharing point or
narrowing. Unibyte, raw and stale inputs retain address-based reads.
The range reader `buffer_copy_bytes` copies only the requested bytes
from a full root, falling back to at most two contiguous spans.
Descending batch undo retains its explicit pinned source.

The benchmark starts with a deferred buffer and moves over one ASCII
word. It then times ten parses of the same 64 KiB prefix containing
parentheses, ASCII, Han, Hangul, kana and U+20000. The remainder is
U+20000. Results are macOS arm64 Terminal medians over three buffers
in ms. Scan time is per parse. The baseline is cbdea0bda75.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/line-motion-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-syntax-read size))"
```

| MiB | First motion before | First motion now | Scan before | Scan now |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.065 | 0.002 | 0.320 | 0.264 |
| 16 | 1.009 | 0.002 | 0.303 | 0.265 |
| 100 | 5.767 | 0.006 | 0.314 | 0.268 |
| 500 | 29.421 | 0.006 | 0.345 | 0.269 |

The old first motion filled the writable view. The new trials kept it
deferred throughout. The parser consumes a symbol character's decoded
width and syntax flags together, avoiding a second lookup on each
advance. These measurements exclude building the document and do not
predict whole-file parse time. Raw address requests can still trigger
a full copy.

## Indentation, columns and composition

`current-column` finds the line start once and reuses both coordinates
for the general width scan. The single-byte path can scan backward to
that boundary unless a display table can override LF. Indentation scans
stop at invisible-property boundaries and at reader run boundaries.
The existing approximations for very long lines still apply.

`text_reader_pin` registers the full snapshot owner for a scan that can
call Lisp. `text_reader_resume` can reuse an immutable leaf across GC
and reacquires movable fallback bytes on each probe. Composition
lookbehind saves offsets instead of pointers and reacquires input after
regexp and shaping callbacks. The reader never requires a trailing NUL
in leaf storage. Display tables, overlays, font selection and composition
rules still belong to the editor.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/substring-benchmark.el -f core-benchmark-columns
```

Median milliseconds for three macOS Terminal trials on 1 MiB lines
with a gap in the middle and a published root. The benchmark resets
the cached column at the beginning of the line before each trial.
It checks the resulting width and excludes initial snapshot capture.

| Operation | `a1d4ba1137a` | Reader |
| --- | ---: | ---: |
| Indentation, spaces | 0.541 | 0.621 |
| Current column, ASCII | 1.622 | 1.352 |
| Current column, supplementary Han | 5.430 | 5.305 |

Space-only indentation regressed in this sample. The benchmark excludes
interactive redisplay and variable font metrics. Linux ARM64 reader
medians in the same order were 0.814, 0.793 and 4.951 ms.

## Live substring reads

`current_buffer_rope` supplies the same full-version check to line
motion and string extraction. For multibyte text with non-ASCII bytes,
`make_buffer_string` converts both scalar endpoints through the sparse
leaf indexes. After allocating the result, `make_buffer_string_both`
reacquires the root and copies only the requested bytes into the Lisp
string. This also supplies string-backed undo records. The editor continues
to handle intervals and fontification. No leaf pointer crosses a hook.
When the guard fails, the fallback splits the range at the current gap.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/substring-benchmark.el -f core-benchmark-substrings
```

A macOS Terminal run measured 1,000 scattered 32-character reads from
1.2 million mixed Unicode characters. Three fresh buffers per path gave
median totals of 2.867 ms before capture and 0.894 ms after publication.
Both returned 58,750 bytes. This excludes preparing the buffer and
capturing the root. The benchmark measures allocation and copying of
plain strings. The regression test also checks properties, undo, raw
bytes and 500 ranges against an independent flat string.

## Decoded file visits

An initial insertion builds indexed leaves directly from the supplied
bytes. The writer publishes complete runs from independent storage
before change hooks. For streamed conversions in a full buffer,
file insertion captures settled text once if a visit or a previously
published root requires it. Independent detached loads retain their own
root. Binary buffers and invalid Unicode cannot supply a Unicode root.
Ordinary Unicode visits can release the writable layout.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el -f core-benchmark-buffer-load
```

The macOS Terminal benchmark visits a freshly written 16 MiB mixed
UTF-8 file in three fresh buffers per build. It fixes the coding system,
defers GC, checks the length and final row, and excludes major-mode
setup. Median times in milliseconds were as follows.

| Publication | File visit | First public snapshot | Combined |
| --- | ---: | ---: | ---: |
| On demand | 41.913 | 12.052 | 53.965 |
| During load | 54.377 | 0.002 | 54.378 |

First snapshot acquisition now reuses the loaded root. Total time was
similar across these trials. Readers that never take a snapshot still
pay the indexing cost during the visit.

### Streaming mixed storage to files and processes

For synchronous output the caller pins a storage version, including a
private one. The storage encoder checks scalar boundaries before the
first write. Each leaf selects its own encoder. Ordinary leaves keep
their Unicode path. On escaped leaves UTF-8 and raw text restore each
external byte. UTF-16 emits the coding system's default character for
each escape, including a surrogate pair when the replacement is a
supplementary scalar. A replacement LF bypasses newline conversion.
These rules match string encoding. The UTF-8 output can contain
invalid UTF-8 bytes. A private input never becomes a Unicode snapshot.

Each file interval or queued stream write uses at most 128 KiB plus
three bytes of encoding scratch. The queue also keeps the replacement
character alongside byte order and newline policy, so later changes to
the process coding do not affect refills. DOS newlines and signatures
are emitted once. Direct raw spans are safe only when the selected
bytes need no conversion. Annotations still use the string encoder.
General conversion reads escaped characters directly from pinned or
live leaves and can still allocate an output string. Datagram payloads
remain contiguous. This does not extend the asynchronous snapshot API
to private storage. Pre-write functions can allocate a work buffer.

Compare b01ab1d45e2 and this revision with the same updated harness
on ARM64 macOS Terminal. For the first three rows each fresh buffer
shares a supplementary Han document and adds a 4 KiB sample at its
midpoint. Only the sample is written. Each repeated record contains
two Han characters, a raw FF between them and a final LF. The last row
writes the entire repeated sample. Sizes refer to Unix UTF-8 output
before newline expansion. Timings include open, write and close with
fsync inhibited. Each cell gives the median of three process medians
of five writes in milliseconds, before → after. Every trial checks
file length and the first complete sample after timing. All 180 original
calls recorded materialization. None of the new calls did.

```sh
for mib in 100 500 1024 8; do
  for trial in 1 2 3; do
    out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-mixed-output $mib)" || exit 1
  done
done
```

| Document | UTF-8 Unix | UTF-16LE with BOM, DOS | Raw text DOS |
| --- | ---: | ---: | ---: |
| 100 MiB | 2.569 → 0.159 | 2.533 → 0.160 | 2.528 → 0.156 |
| 500 MiB | 12.790 → 0.195 | 13.585 → 0.177 | 13.024 → 0.157 |
| 1024 MiB | 25.127 → 0.162 | 25.198 → 0.159 | 25.105 → 0.150 |
| 8 MiB whole | 20.103 → 5.883 | 24.846 → 5.312 | 23.195 → 5.628 |

For process input alternate the same two Terminal binaries, using a
fresh process for each send. The timer covers `process-send-region`.
Each 1 MiB record contains 349524 Han characters followed by the bytes
80, FF, NUL and LF. The child checks the encoded byte count via
`wc -c`. The queue tests separately compare all bytes under backpressure.
These pipe times include scheduling and depend on the reader.

```sh
for coding in utf-8-unix utf-16le-with-signature-dos raw-text-dos; do
  for trial in 1 2 3 4 5; do
    for editor in "$before" "$after"; do
      "$editor" -Q --batch -l test/core/transaction-benchmark.el \
        --eval "(core-benchmark-process-region 16 '$coding t)" || exit 1
    done
  done
done
```

| 16 MiB pipe send | Previous median ms | New median ms |
| --- | ---: | ---: |
| utf-8-unix | 41.639 | 6.687 |
| utf-16le-with-signature-dos | 38.952 | 8.787 |
| raw-text-dos | 45.296 | 7.480 |

### Synchronous file output

For ordinary `write-region`, each unconverted buffer interval pins the
current full root across interruptible writes and clips its final run
to the requested end. Annotations still pass through the string writer.
The pin ends with that interval. This does not turn a synchronous save
into an atomic file replacement or add asynchronous conflict detection.

A validated UTF-8 root supplies bytes directly for Unix line endings
when the coding system needs no BOM, translation, selective display or
pre-write conversion. Other Unicode formats use bounded output as described below.
The encoder tracks character and byte positions separately, including
during translation lookahead. It reads movable spans when no current
root is available. For unibyte buffers, at most five bytes of scratch
space bridge a sequence split by the gap. The general encoder still uses
blocks of up to 8,388,608 characters. General encoder output now uses
a private byte array. Editable unibyte coding samples use binary Rope
versions.

Run the following with a CMake Terminal build.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-buffer-save size))"
```

Median elapsed milliseconds for three synchronous writes on macOS
Terminal, using 64-byte rows with emoji, Han, ASCII and LF. Construction,
publication, GC before each trial and fsync are excluded. The check
verifies file size. Times include opening, writing and closing a local
temporary file, and depend on filesystem caching.

| MiB | Previous encoder | Direct Rope |
| ---: | ---: | ---: |
| 1 | 5.248 | 0.310 |
| 16 | 46.087 | 2.765 |
| 100 | 247.447 | 17.290 |
| 500 | 1246.507 | 108.916 |

Separate differential tests compared SHA-256 digests from 448 writes
with the previous build across 14 encodings, including Shift JIS,
ISO-2022-JP, GB18030 and Korean ISO 8-bit. All matched. The snapshot
suite checks narrowed output, indirect edits, annotations, translation
keys, unibyte splits and preservation of the gap position.

### Bounded Unicode output

For synchronous saves of Unicode roots, `emacs_rope_encode` converts
UTF-16 in either byte order and UTF-8 with line ending conversion or
a signature. Each call advances the source byte offset only over
complete scalars. A surrogate pair or generated CRLF stays in one
output block. For each nonempty interval between annotations the C
writer pins the root and reserves at most 128 KiB plus three bytes.
The signature flag is consumed once in the coding context shared with
the string writer, even when an annotation precedes the first scalar.
The C++23 encoder returns before any interruptible write. The Lisp
unwind stack releases the root and scratch storage on quit or error.
Profiler `encode` events inside `write` measure each conversion block
and exclude the subsequent write.

Selective display, translation tables, pre-write callbacks, strings
and non-Unicode buffers retain the general encoder. The scratch bound
applies to the new conversion path only. Async file staging uses a
separate protocol. Elisp and Scheme callers need no changes.

Run the updated benchmark on a1356f0b31b and this revision. The values
are medians of three local Terminal writes on ARM64 macOS. Each source
contains 16 MiB of 64-byte rows with emoji, Han, ASCII and LF. The
timer includes opening and closing the file but excludes setup, GC,
fsync and the output size check. Results depend on filesystem caching.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el \
  --eval "(dolist (c '(utf-8-dos utf-8-with-signature-unix
                       utf-16le-unix utf-16be-with-signature-dos))
            (princ c) (terpri) (core-benchmark-buffer-save 16 c))"
```

| Coding | General ms | Bounded ms |
| --- | ---: | ---: |
| utf-8-dos | 86.336 | 26.946 |
| utf-8-with-signature-unix | 212.244 | 25.158 |
| utf-16le-unix | 88.714 | 36.595 |
| utf-16be-with-signature-dos | 95.845 | 34.891 |

### Charset queries

`find-charset-region` pins the shared root across charset map loads and
reads scalar-aligned runs through the text reader. The same classifier
accepts strings. After a lookup that could relocate mutable input it
resumes at the saved byte offset. Unibyte and unindexed buffers still
use the reader's fallback. No query copies the region. For multibyte
scans of at least 8 KiB, an 8 KiB temporary bitmap tracks which BMP
characters have already contributed to the result. Supplementary
characters are looked up directly. Only a whole multibyte range known
to be ASCII with no translation table can skip scanning nonempty text.

Run `core-benchmark-charsets` from `test/core/transaction-benchmark.el`
on an indexed buffer. The macOS arm64 Terminal results below are the
median of five groups of five scans in milliseconds per query. Each
sample has 1,048,576 characters except the sparse sample, which adds
16 supplementary Han characters. Setup and initial capture are excluded.

| Input | 052f5c89a32 | Leaf scan |
| --- | ---: | ---: |
| Repeated 漢 | 3.352 | 1.602 |
| ASCII with 𠀀 every 65,537 characters | 0.538 | 0.269 |
| Repeated U+4E00 through U+8DFF | 3.727 | 1.656 |
| Repeated 文件を開く한글𠀀 | 4.040 | 2.377 |

### Encoding checks before a save

`find-coding-systems-region-internal`, `check-coding-systems-region`
and `unencodable-char-position` scan by absolute byte offset and
retain character positions as they skip ASCII runs. Loading a charset
map can relocate mutable data. A query pins the full root when present
and reacquires movable buffer or string data after each lookup.
The first two queries accept absolute buffer bounds. The third checks
the visible region or an explicit string slice as before.

An extra regression covers an interior gap, narrow bounds, supplementary
Han, Hangul, count limits and invalid encodings followed by GC.
On macOS Terminal, 120 seeded region comparisons against the previous
build matched for candidate lists and unsupported character positions
across seven encodings.

### Encoding detection

`detect-coding-region` pins an available full Unicode version and
passes a reader and the first byte offset to the detectors. Lookahead
and backtracking use offsets relative to that selection. Raw unibyte
input can split an external character at any byte. UTF-8 consumes whole
sequences within a run and follows the reader across a split. A current
Unicode root already supplies the decoded character count. Without a
root, the multibyte path checks for Emacs byte escapes before reusing
that count. A plain ASCII result needs only the one-byte EOL scan.

The format and EOL checks use bounded reads without a region-sized
temporary string. Detection still scans input for controls and can
consider multiple encodings. Actual in-place decoding can still move
the gap and stage converted bytes there.

The snapshot suite covers narrowing, CRLF and ISO-2022 escapes across
leaves, raw byte escapes, both UTF-16 byte orders and every gap position
in seven encoded samples. A separate seeded comparison of 6,000 random
regions with 31.1.195 matched both candidate lists and highest-priority
results. Explicit UTF-16LE fixtures cover the intentional EOL correction.

On ARM64 macOS Terminal, each ASCII input had one CRLF with the gap
between its bytes. The table reports median milliseconds over three
calls requesting the highest priority coding. Each trial repositioned
the gap before timing. The old build moved it to the end. The new build
left it in place.

| MiB | Previous (31.1.195) | Run reader (31.1.200) |
| ---: | ---: | ---: |
| 1 | 1.420 | 0.098 |
| 16 | 21.828 | 1.474 |
| 100 | 136.479 | 9.359 |
| 500 | 672.618 | 47.180 |

For 16,769,024 bytes of repeated 漢字かな한𠀀ABC and LF, the median
fell from 18.410 to 3.845 ms with a current root, from 18.464 to
4.330 ms in a temporary buffer without a root, and from 19.041 to
7.681 ms with raw UTF-8 bytes. These timings exclude file I/O and
decoding.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-detect size))" \
  --eval "(core-benchmark-detect-mixed)"
```

### Decoding strings into live buffers

`decode-coding-string` with a buffer destination and `decode-coding-region`
now feed the same UTF-8 leaf builder. Its input cursor uses relative
byte offsets for either a unibyte string or a sequence of buffer runs.
String storage is borrowed after destination preparation and only
during the synchronous build. Each decoded byte belongs to the new
leaves. The insertion shares the surrounding version and does not
retain a pointer into a mutable Lisp string.

This path handles nonempty valid UTF-8 with Unix, DOS, Mac or automatic
line endings. The signature-aware variants skip one external BOM before
filling the first leaf. Unibyte destinations, multibyte string input,
translation tables and post-read conversion use the general decoder.
Validation failure discards the private fragment before fallback.
A destination without a full root may still need writable storage.
Returning a string without a buffer argument uses the existing converter.

```sh
for mib in 1 16 100 500; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-decode-string $mib)"
done
```

Each macOS arm64 Terminal trial decodes six scalars including a combining
kana mark, a supplementary Han character and LF at the midpoint of a
fresh shared document. Times are medians of three calls per size,
excluding document setup and verification of point, length and text.
The old build materialized every destination. All twelve new trials
kept the writable view deferred. These timings cover a small insertion,
not throughput for large incoming strings.

| Destination MiB | At `d49229249a8` µs | Direct insertion µs |
| ---: | ---: | ---: |
| 1 | 66 | 3 |
| 16 | 870 | 3 |
| 100 | 5637 | 4 |
| 500 | 28901 | 12 |

### Decoding across Rope leaves

The Shift JIS, Big5, ISO-2022, charset and fixed-endian UTF-16 decoders
share the detector's byte offsets and scalar-aligned input reader.
For a string result or a separate destination, the editor pins the
Unicode root before running destination hooks. Each decoder keeps its
state across leaf and output buffer boundaries. ISO-2022 designations,
JIS pairs and UTF-16 code units can straddle a leaf. Backtracking uses
offsets into the same version, including the final flush. Output and annotations
use the existing conversion buffer when a shared slice cannot represent them.

A DOS decoder holds a trailing CR only when more input can follow.
Reading the next character eagerly used to lose a non-byte scalar
following CR. The undecided coding probe also bounds its lookahead
at the end of the selection.

The following benchmark decodes 128 KiB at the start of each document.
The first leaf ends within an ISO-2022-JP designation for 漢. Each trial
uses a fresh document and verifies the entire result. Run each size in
a separate process. These macOS ARM64 Terminal medians compare three
reads per binary with `d11bc11382f`. Peak RSS includes document setup.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-run-decode 100)'
```

| MiB | Previous ms | Pinned ms | Previous peak MiB | Pinned peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.572 | 0.631 | 28.8 | 27.9 |
| 16 | 1.693 | 0.627 | 59.2 | 43.3 |
| 100 | 7.669 | 0.673 | 229.1 | 129.0 |
| 500 | 33.553 | 0.677 | 1036.2 | 537.6 |

The 1 MiB median increased by 0.059 ms. All twelve new reads kept
the source layout deferred. The first 500 MiB read took 2.358 ms.
The selection size stays fixed as the document grows. The ARM64 Linux
VM took 0.921 ms at the median for the same 100 MiB case.

### Sharing decoded Unicode regions

After detection, a final block on a pinned Unicode root can share a
selection when every scalar passes through unchanged except for EOL
conversion. This works for raw text, UTF-8, Emacs Mule, ASCII mappings
in Shift JIS, Big5 and charset decoders, and ISO-2022 in the ASCII
state without shift or escape controls. ISO-2022 checks just the
selected byte spans. Undecided uses the resolved decoder. Non-byte
scalars still report invalid input where the general decoder does.

The slice shares text only. Charset annotations, translations, post-read
hooks and state changes require the general decoder. In particular,
ISO-8859-1 can annotate even ASCII. A separate destination hook can
erase the source and run GC before slicing. The retained version supplies
both newline evidence and text. Replacement still runs change hooks and
records undo. A string result must copy its final bytes.

On macOS ARM64, each Terminal process decodes a 16 MiB selection into
five fresh buffers. Each MiB contains 262143 supplementary Han scalars
followed by two ASCII letters and CRLF. The table compares the median of
three process medians against `cd945d1e89d`. Peak RSS includes setup
and is also the median of three runs. These measurements cover already
decoded Unicode with sparse newlines, not external encoded files.

```sh
for coding in undecided japanese-shift-jis chinese-big5 emacs-mule us-ascii korean-iso-8bit iso-2022-jp
do
  for trial in 1 2 3
  do
    /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
      -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-raw-region 16 '$coding)" || exit 1
  done
done
```

| Coding | Previous ms | Shared ms | Previous peak MiB | Shared peak MiB |
| --- | ---: | ---: | ---: | ---: |
| undecided | 92.821 | 1.814 | 76.5 | 44.2 |
| japanese-shift-jis | 94.336 | 1.070 | 76.4 | 44.1 |
| chinese-big5 | 92.456 | 1.085 | 76.7 | 44.1 |
| emacs-mule | 87.356 | 1.092 | 76.6 | 44.1 |
| us-ascii | 93.837 | 1.139 | 76.6 | 44.1 |
| korean-iso-8bit | 100.210 | 2.338 | 76.6 | 44.1 |
| iso-2022-jp | 98.780 | 2.246 | 76.6 | 44.1 |

### Emacs Mule and CCL region input

All built-in decoders accept a pinned Unicode source. This removes the
last decoder allowlist and the cross-leaf selection allocation in
`prepare_decode_source`. A pinned run cannot contain raw byte escapes.
Emacs Mule therefore passes existing Unicode scalars to the normal
translation and EOL stages, just like UTF-8. Equal character and byte
counts permit widening ASCII directly into the conversion work array.
For external Mule bytes the composition parser uses byte offsets and
refreshes movable input after charset loading. DOS conversion holds a
trailing CR only on nonfinal blocks. A lone CR no longer consumes the
following non-byte scalar.

CCL fills its existing 1024-character input array across leaf boundaries.
The byte index table maps the prefix consumed by the interpreter back
to the selection when the output array fills. Only the last input batch
of a final block signals EOF. The final binary flush reads by offset
and emits bounded batches, even if conversion stopped early.

The tests compare pinned and movable sources, narrowed replacement,
undo and a CCL expansion with three outputs per scalar and a single
EOF suffix. Its destination hook erases the live source and forces GC.
The retained version still supplies all input. No Elisp or Scheme
signature changes are needed. Remove workarounds for lost characters
after a lone CR with `emacs-mule-dos`.

Compare d3b8ca8b839 and this build using the same new driver and
`test/core/codec-fixture.el`. Each ARM64 macOS Terminal process checks
five 8 MiB ASCII selections surrounded by sentinel bytes. The CCL
fixture disables the ASCII shortcut. Times are medians of three process
medians, RSS includes setup and the output string, and copy counts
are trials with a `rope-materialize` event out of fifteen.

```sh
for coding in emacs-mule core-snapshot-ccl; do
  for trial in 1 2 3; do
    /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
      -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-auto-decode 8 '$coding)"
  done
done
```

| Decoder | ms before / after | Peak MiB before / after | Copies before / after |
|---|---:|---:|---:|
| Emacs Mule | 27.792 / 18.202 | 74.5 / 66.5 | 15 / 0 |
| CCL | 46.021 / 42.501 | 74.4 / 66.5 | 15 / 0 |

These results cover Unicode sources only. Input without a pinnable root
still needs a private selection copy across callbacks. General conversion
can still stage the full decoded output and its annotations.

### Detecting the region encoding before allocating input

For a pinned Unicode selection, `undecided` and automatic UTF-16 now
probe byte offsets on the same immutable root that the decoder reads.
The ASCII scan stops at controls and checks CRLF across leaf boundaries.
The selected decoder continues reading from the same root.
Raw text can copy runs straight to the output or convert one character
at a time for a unibyte destination. The editor holds the root across
destination hooks and releases it on unwind.

Earlier revisions reported a cross-leaf Emacs Mule or CCL copy with a
`rope-materialize` span. This event can describe a selection as well
as a whole buffer view. Elisp consumers of profiler events should use
the enclosing decode span and check `internal--buffer-view-deferred-p`
before inferring that a buffer changed storage. No decoding call or
Scheme protocol changes are needed.

Use the new benchmark file with f9161683de6 and the current binary.

```sh
for coding in utf-16 undecided raw-text; do
  for trial in 1 2 3; do
    /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
      -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-auto-decode 8 '$coding)"
  done
done
```

The 8 MiB cases use big-endian UTF-16 without a signature, ISO-2022-JP
with a designation across leaves and raw ASCII. Each process checks
five string results. The macOS arm64 Terminal numbers are medians of
three process medians. Peak RSS includes fixture creation and output.

| Coding | Before ms | After ms | Before peak MiB | After peak MiB |
| --- | ---: | ---: | ---: | ---: |
| utf-16 | 65.474 | 69.470 | 86.9 | 86.8 |
| undecided | 59.012 | 64.507 | 83.3 | 75.2 |
| raw-text | 0.671 | 0.545 | unmeasured | 65.8 |

The raw baseline was taken after the detection change and before raw
run support. All three cases avoid a selection-sized input allocation.
Only ISO-2022-JP shows a clear peak reduction among the paired memory
measurements. Both automatic decoders took longer in this run. Keep
profiling per-byte traversal and the separate output work buffer.
The differential tests compare the detected coding and text with
flat storage, including split controls and non-byte Unicode scalars.

### Automatic UTF-8 on Unicode roots

A Unicode root contains scalar-aligned runs and no escaped bytes. For
`utf-8-auto`, the editor compares the byte and character counts to
identify ASCII and probes the start of a non-ASCII selection for a
signature. It resolves the coding before attempting a shared slice.
A leading U+FEFF already in the editor remains part of the selection.
The existing newline scan and persistent CRLF or CR conversion operate
on the selected range. A string result still needs its own storage.

If character translation or unibyte output requires the general UTF-8
decoder, it fills the conversion buffer from the pinned runs. This
retains the input across a destination hook that edits the original
buffer and runs GC. External strings, streams and buffers containing
escaped bytes keep the byte decoder for incomplete or invalid sequences.
No Elisp or Scheme changes are required.

Run the same benchmark file on f165a59a626 and this build.

```sh
for mixed in nil t; do
  for trial in 1 2 3; do
    /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
      -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-utf8-auto 8 $mixed)"
  done
done
```

Each process decodes an 8 MiB selection to a string five times and
checks the complete result. The table reports medians of three process
medians on macOS arm64 Terminal. Peak RSS includes fixture creation.

| Selection | Before ms | After ms | Before peak MiB | After peak MiB |
| --- | ---: | ---: | ---: | ---: |
| ASCII | 24.963 | 0.436 | 66.6 | 49.5 |
| ASCII, Han and emoji | 38.044 | 0.441 | 74.8 | 57.8 |

All 30 baseline conversions emitted a selection materialization event.
The new runs emitted none. Both builds kept the source view deferred.
These samples contain no line breaks or translations. They measure the
shared slice and string result path. Translation, binary destinations
and EOL conversion have separate correctness tests. The general
decoder still stages output in a writable buffer.

### Direct UTF-16 output

For complete UTF-16 regions and unibyte strings destined for a Unicode
buffer, `emacs_rope_from_utf16_reader` transcodes into private leaves.
Region conversions returning a string also use this path and copy the
completed result into a Lisp string. Byte order selection for `utf-16`
only needs the leading pair and the existing odd-length check. General
`undecided` detection still inspects byte distributions.

The C++ reader borrows a synchronous, non-throwing byte producer for
one call. The C adapter reads from the selected runs without calling
Lisp. It unescapes editor byte characters and rejects already decoded
non-ASCII scalars. The reader can refill its 4096-byte input between
surrogates and carry the rest of a UTF-8 scalar between leaf deliveries.
The maximum output before normalization is three bytes per code unit.
Private UTF-8 leaves handle signature and newline conversion before
publication. An invalid pair or short read discards the whole draft.
The editor retries with the general decoder using the original input.

Elisp and Scheme calls are unchanged. In-place replacement uses the
same snapshot publication, marker and undo paths as UTF-8. Translation
tables, post-read conversions and binary destinations still use the
general decoder. Streaming process reads and file insertion each have a
separate staging path below. The new path still needs memory for the
decoded leaves and can repeat most of the work on a late error.

Run the benchmark file from this change with 1fbf816bc08 and this build.

```sh
for trial in 1 2 3; do
  for region in nil t; do
    /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
      -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-utf16-output 8 $region)"
  done
  /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
    -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-auto-decode 8 'utf-16)"
done
```

The first two cases insert 8 MiB of UTF-16LE into a Unicode buffer.
The third decodes a big-endian region without a signature to a string.
Each process checks all five results. These macOS arm64 Terminal
figures are medians of three process medians. Peak RSS includes input
preparation and verification.

| Source → destination | Before ms | After ms | Before peak MiB | After peak MiB |
| --- | ---: | ---: | ---: | ---: |
| String → buffer | 55.300 | 10.870 | 90.9 | 77.7 |
| Region → buffer | 52.063 | 11.411 | 99.1 | 85.9 |
| Automatic region → string | 68.173 | 11.474 | 86.8 | 86.0 |

The automatic baseline was recorded after adding fixed-endian decoding,
while automatic regions still used the original path. Enabling the new
reader with the full byte distribution scan took 30.272 ms for this case.
The final signature probe avoids that scan. Returning a string retains
the output copy, with little difference in peak memory on this fixture.

### General decoders with a separate Rope destination

When the Unicode builder cannot handle a conversion, a private work
buffer now collects decoded text and annotations for a rooted Unicode
destination. The editor publishes the result before the after-change
hook. Raw byte escapes can still require a writable destination.
The work buffer can grow with the decoded selection.

For Elisp, edit source buffers **before** calling
`decode-coding-region`. A separate destination's before-change hook
now sees an already captured source range even for unibyte input.
Rope readers retain a version. Unrooted sources copy the selection.
A hook can still mutate a string in place, but changing its byte
length signals an error. Construct a resized string before calling
`decode-coding-string`. Leaving a hook by throwing restores the
calling buffer if it is alive. Scheme coordinates are unchanged.

The Terminal benchmark decodes 64 KiB of UTF-16LE from a string or
a unibyte region at the midpoint of an ASCII document. These ARM64
macOS medians cover five calls per case. All new destinations stayed
deferred. All destinations at `b266cae5a28` acquired a writable layout.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (n '(100 500 1024)) (core-benchmark-decode-target n) (core-benchmark-decode-target n t))"
```

| MiB | String before ms | String after ms | Region before ms | Region after ms |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 12.659 | 0.240 | 12.393 | 0.240 |
| 500 | 66.331 | 0.232 | 59.139 | 0.225 |
| 1024 | 133.015 | 0.254 | 126.469 | 0.247 |

### Direct UTF-16 file insertion and reload

Regular files with a selected UTF-16 coding can use the direct Unicode
reader on the same destinations as UTF-8. This includes a buffer with
a current Unicode root and large initial reads into an empty multibyte
buffer. The byte range starts at the requested file offset. Automatic
byte order probes the first pair in private coding state and replays
the same bytes into the reader. A failed attempt rewinds to the range
start with the original coding. Odd input, malformed pairs, translation
tables and post-read conversions keep the general decoder available.

`emacs_rope_from_utf16_stream` accepts EOF before the byte limit when
the last scalar is complete. File size guides allocation only. In
contrast, the selection reader still requires its exact byte count.
The C file callback reports errors and pending quits without unwinding
through C++. An interrupted direct read discards the draft. A manual
SIGINT check during insertion of a 128 MiB UTF-16LE regular file
preserved point, the original snapshot and the deferred view.

`emacs_rope_reload_utf16` matches decoded UTF-8 runs against the old
root at the start of the accessible range. Equal runs reuse old index
pages. Only mismatching text goes through the replacement hooks. If a
later line ending invalidates an earlier prediction, the next pass
rechecks the signature. After three failed predictions the reader
stages decoded leaves without matching. Large changes may still retain
a full set of new leaves. The reader must transcode the whole range
even if only one character changes. No Elisp or Scheme changes are
required. Devices, pipes and general coding detection retain their
existing paths.

Run the same benchmark file on 803c0cbb78e and this build.

```sh
for replace in nil t; do
  for trial in 1 2 3; do
    /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
      -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-utf16-file 8 $replace)"
  done
done
```

The macOS arm64 Terminal benchmark reads an 8 MiB UTF-16LE file of
repeated Han characters. It inserts between two brackets or corrects
one scalar at the midpoint. Each process checks five complete results.
Times are medians of three process medians. Peak RSS includes fixture
creation and output verification.

| Operation | Before ms | After ms | Before peak MiB | After peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Insert | 33.619 | 12.451 | 89.9 | 77.8 |
| Reload | 51.592 | 10.136 | 103.4 | 90.2 |

The intermediate reload without run sharing took 12.313 ms and peaked
at 102.5 MiB. The portable test checks the copied byte count separately
and verifies that the retained middle survives release of the old root.

### Decoding files into existing Rope buffers

Regular file insertion with a resolved charset, Shift JIS, Big5 or
ISO-2022 decoder uses private byte storage. Earlier UTF-16 measurements
below describe the conversion buffer implementation before direct
file decoding. After decoding, the editor checks the target
revision and inserts the snapshot and decoded intervals at point.
Malformed bytes can use private mixed leaves. See the reload paths
below for REPLACE. Temporary space can grow with the input.
Elisp and Scheme calls are unchanged.

On ARM64 macOS the Terminal benchmark inserts 64 KiB of UTF-16LE
at the midpoint of an ASCII document. Each median covers five
insertions, excluding setup and removal. Both versions reported a
deferred layout after returning, so the regression test also checks
for materialization events during the call.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-file-decode '(100 500 1024))"
```

| Document MiB | 804fcda48ea ms | Private decoder ms |
| ---: | ---: | ---: |
| 100 | 11.716 | 0.312 |
| 500 | 61.202 | 0.296 |
| 1024 | 124.658 | 0.313 |

### File insertion into mixed storage

For ordinary insertion the Unicode reader builds independent leaves.
It never needs to inspect the destination bytes. General decoders can
also use private byte storage while the destination retains a byte8
root. Recheck the destination revision and complete storage before
publishing the result. Malformed UTF-8 can take this second route and
retain escapes on both sides of the splice. Temporary storage can grow
with the input. Decoders requiring direct access can
still need writable memory. Reload with prefix matching has its own
eligibility checks.

Run the same benchmark file against each macOS Terminal build. Insert
at the midpoint of ASCII text with an escaped byte at the start. Rebuild
the destination before each trial. The table gives milliseconds, taking
the median of three processes with five repetitions each. The profiler
recorded a full destination materialization in all 120 baseline calls
and none after the change. The new private storage probe also confirmed
that the destination had no writable view before and after insertion.

```sh
for trial in 1 2 3; do
  "$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
    "(dolist (n '(1 100))
       (dolist (c '(nil t utf-8-unix iso-latin-1-unix))
         (core-benchmark-file-decode n nil c t)))"
done
```

| File input | 1 MiB 277bce64d25 | 1 MiB now | 100 MiB 277bce64d25 | 100 MiB now |
|---|---:|---:|---:|---:|
| UTF-16LE, 64 KiB | 0.346 | 0.145 | 8.233 | 0.157 |
| Detected UTF-8, 96 KiB | 0.261 | 0.218 | 8.263 | 0.254 |
| UTF-8, 32 KiB ASCII | 0.132 | 0.044 | 8.646 | 0.068 |
| Latin-1, 32 KiB ASCII | 0.135 | 0.057 | 8.273 | 0.075 |

### Fixed raw, Emacs Mule and CCL file input

The benchmarks below measured the earlier private work buffer for
resolved file decoders. The current implementation retains separate
input and output allocations and publishes directly into the target.
See Independent file decoder input for the ownership rules.

The Terminal benchmark inserts 32 KiB of ASCII at the midpoint of
each document. The table gives ARM64 macOS medians of five insertions
in milliseconds at `8c536918db1` and after this change. In all nine
cases, trials with a `rope-materialize` event fell from five to zero.
Both versions returned a deferred view. A materialization event can
include virtual memory remapping, so its presence alone does not
measure physical bytes copied.

| MiB | no-conversion before / after | raw-text-dos before / after | emacs-mule-unix before / after |
| ---: | ---: | ---: | ---: |
| 100 | 0.173 / 0.052 | 0.175 / 0.055 | 0.175 / 0.083 |
| 500 | 0.476 / 0.057 | 0.494 / 0.065 | 0.482 / 0.049 |
| 1024 | 0.902 / 0.058 | 1.038 / 0.062 | 0.929 / 0.079 |

Use the current benchmark with both builds.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(100 500 1024)) (dolist (c '(no-conversion raw-text-dos emacs-mule-unix)) (core-benchmark-file-decode m nil c) (garbage-collect)))"
```

`core-snapshot-file-staged-codecs` checks narrowing, marker affinity,
undo, hooks, EOL conversion and a CCL program with the ASCII shortcut
disabled. `core-snapshot-file-literal-bytes` inserts all 256 byte
values between Unicode characters and checks byte recovery and undo.
The stream test includes literal and DOS-style reads from /dev/zero.

### Automatic file detection in a live Rope

Regular file insertions can also detect the codec, byte order and EOL
in the private decoder, including the default undecided case. Explicit
UTF-8 that cannot use the direct reader takes this route too. The scratch
space scales with the incoming bytes. Escaped output can use
private mixed leaves. Detection for a new, empty buffer
continues to expose raw bytes to the auto-coding function.

The decoder returns the selected post-read function. Publication and
release of the file input precede that callback. It sees the insertion
in the destination at the original point, with undo disabled during
conversion. Unwinding adjusts the insertion's undo range even if the
hook throws. A hook that switches buffers no longer makes the file
reader count characters in the wrong buffer. Elisp and Scheme callers
need no changes. Converters should limit edits to the inserted region.
A nonlocal exit leaves any edits already made in place.

Use the new benchmark with the Terminal binary from either revision.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(100 500 1024)) (core-benchmark-file-decode m nil t))"
```

ARM64 macOS, 96 KiB of UTF-8 at the midpoint of each ASCII document.
Each median covers five calls. The event count records trials with at
least one full materialization. Both builds returned a deferred view.

| Document MiB | fb3835c5952 ms | Private detection ms | Materialized trials before / after |
| ---: | ---: | ---: | ---: |
| 100 | 0.354 | 0.264 | 5 / 0 |
| 500 | 0.661 | 0.255 | 5 / 0 |
| 1024 | 1.027 | 0.282 | 5 / 0 |

### Bounded file coding samples

For nonempty destinations, a regular file's coding callback receives
at most 4096 bytes in a temporary unibyte buffer dedicated to that
invocation. The first 1024 bytes and last 3072 bytes refer to the
requested file interval. A short file supplies its entire contents.
If seeking from EOF fails, retain the leading sample. Concurrent file
growth or truncation can still change what is read after detection.

Previously the second read skipped any overlap with the initial 4096
bytes. For whole files of 4096 and 4097 bytes this left only 1024
and 1025 bytes respectively. Both now yield 4096 bytes, including
a trailing local coding declaration. Each nested lookup has separate
storage. Unwinding restores the destination and releases the sample.
Before using saved replacement offsets, the reader checks the original
text revision, accessible byte range and multibyte flag.

Empty destinations still provide the complete editable unibyte input
to Lisp. A probe can narrow it, explicitly promote it or switch buffers.
Unwinding recovers the full byte sequence, including any edits. If a
before-change hook filled the empty destination before automatic
detection, preserve its edits and abort the read. A killed destination
cannot receive decoded output. Run the `core-snapshot-file-probe`
tests for these cases, partial reads, recursion and nonlocal exits.

Using the automatic detection command above on macOS arm64, the median
of three process medians (five insertions each) changed from 0.241 to
0.237 ms at 100 MiB and 0.240 to 0.244 ms at 500 MiB compared with
42fe6c95698. Neither build materialized a document in these trials.

### Editable coding samples in empty destinations

The editor publishes a private binary Rope before calling Lisp for
automatic coding detection. The file reader keeps independent ownership
of the input. Each sample leaf initially carries only byte coordinates.
The callback can edit the sample, retain a version, promote it to Unicode,
or exit nonlocally. Cleanup drops the temporary layout and restores an
empty root in the original mode. The decoder can still request a full
logical copy for encodings requiring conversion. A read-only callback
leaves the original input in place.

For aligned macOS input of at least 64 KiB, the core attempts a single
copy-on-write transfer of whole pages into a private mapping. Separate
owners release windows of up to 1 MiB independently. Other inputs and
platforms copy into bounded leaves. The private C staging function
`stage_coding_sample` is gone. The unwind handler passes its prepared
empty root to `reset_coding_sample`. Public Elisp and Scheme calls are
unchanged.

Compare the same driver on Terminal builds at `8d93584317e` and this
revision. The table reports medians of three process medians in ms on
macOS arm64 in ABBAAB order, seven trials per process.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-probe-edits 16)' \
  --eval '(core-benchmark-probe-read 16384)' \
  --eval '(core-benchmark-probe-read 64)'
```

| Timed operation | Raw layout | Binary Rope |
| --- | ---: | ---: |
| 16 alternating insertions near opposite ends of 16 MiB | 5.859 | 0.025 |
| Read 16 MiB through an unchanged probe | 5.194 | 5.300 |
| Read 64 KiB through an unchanged probe | 0.044 | 0.050 |

The edit timer excludes file input and exits before decoding. The two
read timers include detection and decoding. Both unchanged reads were
slightly slower in this run. The core test changes the original pages
after capture and verifies every sample byte. Editor tests cover NUL,
FF, retained snapshots, narrowing, recursive detection, same-size edits
and nonlocal exits from both binary and Unicode destinations.

### Reusing coding samples and private file mappings

An edited sample stays alive through coding setup via a retained
reference in the file input's unwind record. For verbatim UTF-8 Unix
input, the core shares a validated version or builds an index over the
sample's existing bytes. When a scalar straddles leaves, only that
scalar is copied, including when each byte has a separate owner.
Invalid sequences fall back to the general decoder with the original
edited bytes. Other encodings, translation tables, detection and
post-read hooks still use the general input path. A callback that
leaves unindexed text requires a copy before the sample is discarded.

Raw visits now switch the empty buffer's text owner along with its
multibyte mode. A byte-preserving read can publish the sample itself
with ordinary marker and undo handling. Without a sample, an empty
binary destination can adopt the private input mapping on macOS and
Linux. Each window owns at most 1 MiB. Any unused pages beyond the file
length remain outside the text. Failed adoption leaves the mapping with
the file reader. Bounded probes for nonempty destinations also use
binary Rope storage. No Elisp or Scheme calls change.

Run the current driver against Terminal builds at `6dd99857f04` and this
revision. On macOS arm64 each row is the median of three process medians
in ms, seven reads per process, ABBAAB order. Timings include the file
read, callback when present and final publication. Verification follows
the timer.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-probe-read 64 t)' \
  --eval '(core-benchmark-probe-read 16384 t)' \
  --eval '(core-benchmark-probe-read 16384)' \
  --eval '(core-benchmark-binary-visit 16)'
```

| Operation | Before | After |
| --- | ---: | ---: |
| 64 KiB UTF-8, one inserted byte | 0.054 | 0.050 |
| 16 MiB UTF-8, one inserted byte | 6.409 | 5.207 |
| 16 MiB UTF-8, unchanged control | 5.073 | 5.150 |
| 16 MiB binary, explicit coding | 2.467 | 1.250 |
| 16 MiB binary, unchanged probe | 2.436 | 1.200 |
| 16 MiB binary, edited probe | 3.694 | 1.158 |

All 63 binary visits kept Rope storage, up from zero. Unchanged UTF-8
was slightly slower in this run. The tests verify cross-window edits
after input release, every split of a four-byte scalar, malformed input,
alternate encodings and binary write-back followed by undo.

### Post-read result ownership

File, region and string conversions restore the destination before
measuring the callback's changes. The unwind handler repairs the leading
insertion undo record when its end still matches the converted range.
This assumes a local conversion. It cannot reconstruct unrelated edits
made while undo is disabled. Object conversions keep their protected
Lisp call and file conversions still propagate hook errors.

For native byte output after a hook, allocate based on the work buffer's
final byte count and copy the complete logical range with
`buffer_copy_bytes`. This works with an existing allocation, a split
layout or an immutable root. The native caller still owns the allocation.
TTY detection and post-read callbacks instead request a Lisp string.
Queue the remaining decoded characters ahead of existing unread events.
Only the input sequence has the 16-byte limit on that path. Expanded
output needs memory proportional to the number of events.

Run `out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/snapshot-tests.el
--eval '(ert-run-tests-batch-and-exit "post-read-target")'`. With the
callback inserting `!` then selecting an empty buffer, e1ec0043704
returned an empty string for 中😀 and a count of −2 when inserting into
前後. The same inputs now give !中😀 and 3. ASCII input abc with NOCOPY
changed from abc to !abc. The test also verifies undo and old snapshots.
`cmake --build out/elisp-terminal --target check-tty-keyboard` exercises 33
events from one byte, a discarded key and a split UTF-8 sequence.

### Pipe and device input

For plain insertion into a rooted document the same private decoder
handles non-regular input. Reads append to temporary storage until EOF,
the byte limit or a quit. On systems that restart a blocked read, a quit
can become pending while the kernel returns data or EOF. Record the
byte count before handling that quit. Publish the received prefix,
finish the normal insertion notifications, then signal quit. Other
errors propagate normally. Temporary space can grow with the stream.
A blocking read may still need data or EOF to wake up.

`core-snapshot-file-stream` checks bounded device reads and empty input.
`core-snapshot-file-stream-quit` sends split UTF-8 to a batch child,
interrupts its pipe and checks both publication and undo. A separate
named FIFO run on macOS retained 180,003 characters on EOF and on
SIGINT followed by EOF. Callers catching `quit` should account for the
inserted prefix before retrying. No Elisp or Scheme API changes.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(100 500 1024)) (core-benchmark-file-decode m 'device))"
```

ARM64 macOS Terminal medians of five 64 KiB UTF-16LE reads from
`/dev/zero` at the midpoint of each document. All fifteen calls
materialized the destination before this change, none afterward.

| Document MiB | bce26c8624f ms | Private stream ms |
| ---: | ---: | ---: |
| 100 | 13.092 | 0.200 |
| 500 | 65.296 | 0.219 |
| 1024 | 150.604 | 0.229 |

### Process output into a live Rope

`call-process` and the fast default asynchronous process filter pass
caller-owned blocks to the same decoder. Only the output of each
read needs private storage. Decoder carryover remains with the process across
reads, including splits inside a UTF-8 scalar or UTF-16 surrogate pair.
The asynchronous filter advances ordinary markers at the insertion
point. Synchronous output leaves them in place. Custom filters still
receive strings. No Elisp or Scheme migration is required.

These five-call medians on ARM64 macOS include launching `cat` and
inserting its 64 KiB UTF-16LE output at the document midpoint. Startup
noise matters for small documents. The test does not measure sustained
filter throughput or time spent in custom Lisp filters.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (n '(1 100 500 1024)) (core-benchmark-file-decode n t))"
```

| Document MiB | d1a08571374 ms | Staged blocks ms |
| ---: | ---: | ---: |
| 1 | 1.750 | 1.507 |
| 100 | 14.256 | 1.474 |
| 500 | 67.331 | 1.439 |
| 1024 | 127.891 | 1.316 |

### Streaming Unicode process output

For resolved UTF-8 and UTF-16, the reader validates the complete prefix
of each block into private Rope leaves. The default filter splices those
leaves into the destination. A Lisp filter receives an independent string
copied from the new leaves. The process owns up to three pending bytes
for a partial scalar or CRLF, including an odd byte after a high surrogate.
A nonblocking read without data leaves these bytes intact. At EOF the
reader attempts the entire remaining block. Malformed input, translation
tables and post-read hooks still use the general decoder. A raw byte
escape can force the destination out of Unicode storage.

Detection waits for a split UTF-8 signature and preserves the caller's
marker bias. A later U+FEFF stays in the text. No Elisp or Scheme API
changes are needed. Profiler events now include a nested `decode` span
for external blocks inside `filter`. The span includes insertion for the
fast default filter and string creation for custom filters.

Run the following with the same benchmark file on 0fd0c0b6d1d and this
revision. Each number is the median of three fresh ARM64 macOS Terminal
runs, each reporting the median of five deliveries. Each delivery includes
launching `cat` and reading 1024 lines of 1023 Han characters, one
supplementary scalar and LF. Custom filters collect strings. Verification
and concatenation occur outside the timer. These timings include pipe
scheduling and exclude the cost of downstream Lisp processing.

```sh
for trial in 1 2 3; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(dolist (coding '(utf-8-unix utf-16le-unix))
              (dolist (mode '(sync async filter))
                (core-benchmark-process-unicode coding mode)))"
done
```

| Encoding | Delivery | Staged ms | Direct ms |
| --- | --- | ---: | ---: |
| UTF-8 | Synchronous | 6.461 | 2.097 |
| UTF-8 | Default filter | 6.128 | 2.058 |
| UTF-8 | Custom filter | 5.402 | 2.034 |
| UTF-16LE | Synchronous | 7.148 | 4.008 |
| UTF-16LE | Default filter | 7.062 | 3.755 |
| UTF-16LE | Custom filter | 6.077 | 3.761 |

### Encoding a region to a string

For a nonempty Unicode selection, `encode-coding-region` with destination
`t` can allocate its final unibyte string once. The C++23 size query takes
two character offsets. It subtracts byte ranks for UTF-8 or UTF-16 ranks
for UTF-16, adds the LF rank difference for DOS output, and checks the
unit width and signature against overflow. Leading or trailing characters
outside the selection contribute nothing.

The editor pins the source across allocation. The same block encoder
used by writes and process sends fills the result directly. A short
final span uses seven bytes on the stack to meet the encoder's minimum
capacity even with a signature. The string is returned only after both
the input offset and output length match. The region command measures
the conversion once. Empty ranges, character translations, pre-write
callbacks, selective display, other codecs and unindexed input still use
the general encoder. A Lisp string necessarily occupies contiguous
space proportional to the result.

The separate `editor.encoding-ranges` CTest compares 4,000 seeded
selections against encoding a flat substring. Half the selections are
at most eight scalars long. Longer ranges can cross several leaves.
Run it with `ctest --test-dir out/elisp-terminal -R editor.encoding-ranges`.

On macOS ARM64 Terminal each fresh process times five conversions of
the same 16 MiB range, with GC before each conversion. Each MiB contains
262143 supplementary Han characters, 漢 and one LF. The table compares
three process medians per codec and binary, using the median of those
times and the median process peak RSS including setup. The benchmark
checks byte count, prefix, suffix and deferred source layout. These are
warm memory timings for a repetitive input with sparse newlines.

```sh
for coding in utf-8-unix utf-8-with-signature-dos utf-16le-unix utf-16be-with-signature-dos
do
  for trial in 1 2 3
  do
    /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
      -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-encoded-string 16 '$coding)" || exit 1
  done
done
```

| Coding | a551a74ba8c ms | Direct ms | Previous peak MiB | Direct peak MiB |
| --- | ---: | ---: | ---: | ---: |
| utf-8-unix | 26.590 | 0.247 | 140.8 | 60.8 |
| utf-8-with-signature-dos | 31.775 | 0.470 | 140.9 | 60.8 |
| utf-16le-unix | 23.794 | 7.219 | 140.8 | 60.8 |
| utf-16be-with-signature-dos | 23.985 | 7.083 | 140.9 | 60.7 |

### Encoding a selection containing escaped bytes

A complete mixed root supports direct UTF-8, UTF-16 and raw text
encoding. For a string or unibyte destination, use the character,
byte, UTF-16 and newline indexes to measure the output. For UTF-8
and raw text subtract one byte per escape. A supplementary UTF-16
replacement adds one code unit per escape. Only these corrections
require scanning for C0 and C1 in flagged leaves of the selection.
The exact writer carries the replacement scalar and signature state
through the last short block. It borrows the final destination only
after any hooks finish. No UTF-8 validity is implied by a raw byte.

For a multibyte target, the C++ encoder builds an immutable fragment
in one pass. Each external byte is one editor character. Each block
of at most 16 KiB expands to at most one 32 KiB leaf. The fragment's
index supplies both lengths. Keep the fragment rooted across hooks
and splice it into the destination, including for in-place replacement.
A private fragment with escapes never enters the strict insertion API.
This still allocates space proportional to the encoded result. An
unindexed destination can require an additional copy.

Run the current benchmark against eff534ad3c6 and the new macOS
Terminal build. Each sample encodes 8 MiB of repeated 漢, 𠀀 and LF
with a single escaped byte at the midpoint. Compare every output byte
against the string encoder after stopping the timer. Values in ms are
medians of three process medians, five trials each. Neither version
materialized the source. The previous multibyte path staged the result
in a conversion buffer.

```sh
for trial in 1 2 3; do
  "$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
    "(dolist (c '(utf-8-dos utf-16le-with-signature-dos raw-text-unix))
       (dolist (m '(string in-place target binary))
         (core-benchmark-mixed-region 8 c m)))"
done
```

| Destination | UTF-8 CRLF before → after | UTF-16LE BOM CRLF | Raw LF |
|---|---:|---:|---:|
| String | 16.578 → 5.410 | 15.787 → 3.076 | 15.844 → 0.138 |
| In place | 191.349 → 12.725 | 100.563 → 9.561 | 170.304 → 7.019 |
| Multibyte buffer | 188.558 → 12.617 | 99.292 → 9.554 | 172.688 → 6.972 |
| Unibyte buffer | 14.956 → 5.901 | 13.701 → 3.585 | 13.570 → 0.449 |

### Encoding directly into buffers

A final, nonempty region from a Unicode root supports these direct paths.

* For an ASCII selection encoded as UTF-8 without a signature or as
  raw text, a multibyte target accepts a detached Rope. This includes
  in-place replacement. LF output shares the slice. CR and CRLF output
  skip leaves with no LF and index new bytes only in changed leaves.
  An all-LF leaf can expand to two leaves. Unrelated non-ASCII text or
  newlines in the source edge leaves do not participate.
* For a separate unibyte target the editor pins the source, computes the
  encoded size, runs destination hooks and reserves the final byte span.
  UTF-8, UTF-16 and raw text write directly into that span. The exact
  writer is shared with Lisp string results. No Lisp callback runs while
  it borrows the destination. Only the final commit updates markers,
  records undo and publishes the new length. The binary target still
  requires contiguous storage.

* Other multibyte results use the same single pass as mixed inputs.
  Each external byte above 127 becomes one two-byte character. The
  encoder handles at most 16 KiB of output per block and builds a leaf
  of at most 32 KiB. All-high blocks have fixed-width checkpoints and
  no line feeds. Other blocks use the mixed validator. A UTF-16 result
  containing only seven-bit bytes, such as big-endian 中 (4E 2D),
  stays Unicode. The leaf index supplies both lengths before any
  destination hook runs. In-place encoding uses the ordinary conversion
  splice, sharing untouched text and recording the original for undo.
  Pinned or unindexed targets copy the finished fragment into their
  writable layout. No encoder runs while a replacement is open.

All paths fix the source before separate destination hooks. A hook
can kill the source and run GC. In-place preparation precedes format
selection, so a hook can enable translation. Pre-write functions,
character translations for Unicode codecs and other encoders use
the general byte writer.
`editor.encoding-ranges` compares 4,000 seeded ranges against flat
substring encoding for strings, unibyte and multibyte targets, including
supplementary scalars, signatures, short tails and CRLF.

The macOS ARM64 Terminal benchmark uses 16 MiB between two unselected
Han characters. In-place and separate Unicode tests use ASCII with
one LF per MiB. Binary tests use 262143 supplementary Han characters,
漢 and LF per MiB. Each trial starts with a new source and checks output
size and both ends. Times exclude setup and validation. The table gives
the median of three process medians of five trials, and median peak RSS
including setup. The very short Unix timings measure structural sharing
of unchanged ASCII. Dense newlines and non-ASCII multibyte output do
different work.

```sh
for kind in in-place unicode binary; do
  for coding in utf-8-unix utf-8-dos raw-text-mac utf-16le-with-signature-dos; do
    if test "$kind" != binary && test "$coding" = utf-16le-with-signature-dos; then continue; fi
    for trial in 1 2 3; do
      /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
        -l test/core/transaction-benchmark.el \
        --eval "(core-benchmark-encoded-buffer 16 '$coding '$kind)" || exit 1
    done
  done
done
```

| Destination | Coding | 0c89ce25f4c ms | Direct ms | Previous peak MiB | Direct peak MiB |
| --- | --- | ---: | ---: | ---: | ---: |
| in-place | utf-8-unix | 236.366 | 0.005 | 94.0 | 60.6 |
| in-place | utf-8-dos | 235.078 | 0.168 | 94.1 | 61.8 |
| in-place | raw-text-mac | 226.419 | 0.055 | 95.0 | 61.8 |
| unicode | utf-8-unix | 238.349 | 0.005 | 94.1 | 60.6 |
| unicode | utf-8-dos | 239.161 | 0.167 | 94.1 | 61.8 |
| unicode | raw-text-mac | 232.592 | 0.050 | 94.0 | 61.8 |
| binary | utf-8-unix | 25.422 | 0.818 | 77.9 | 61.9 |
| binary | utf-8-dos | 24.197 | 0.982 | 78.0 | 62.0 |
| binary | raw-text-mac | 24.748 | 1.032 | 77.9 | 61.9 |
| binary | utf-16le-with-signature-dos | 21.263 | 7.600 | 77.9 | 62.0 |

#### Single-pass multibyte encoding

The previous editor measured escaped output in a separate pass, then
encoded it again during insertion or replacement. The current editor
creates one detached fragment and reuses the standard splice. This
eliminates the special encoded replacement branch in `insdel.c`.
The entire result must still fit in memory and synchronous conversion
can exceed a frame interval.

Use the same supplementary Han fixture as the binary test above.
The table compares macOS ARM64 Terminal in milliseconds. Each column
uses the median of three fresh processes, each reporting its median
of five trials. The 16 MiB selection starts and ends between unselected
Han characters. These results exclude setup and verification.

```sh
for trial in 1 2 3; do
  "$EMACS" -Q --batch -l test/core/transaction-benchmark.el --eval \
    "(dolist (c '(utf-8-unix utf-8-dos utf-16le-with-signature-dos))
       (dolist (k '(escaped-in-place escaped-target))
         (core-benchmark-encoded-buffer 16 c k)))"
done
```

| Codec | In place 92d6cc79139 | In place now | Separate 92d6cc79139 | Separate now |
|---|---:|---:|---:|---:|
| UTF-8 LF | 3.521 | 2.062 | 3.455 | 2.063 |
| UTF-8 CRLF | 4.025 | 2.277 | 4.218 | 2.250 |
| UTF-16LE BOM CRLF | 28.522 | 19.718 | 29.403 | 19.340 |

#### Multibyte targets with byte escapes

On the same ARM64 macOS Terminal configuration, use the supplementary
Han input above with a multibyte destination and 8 MiB of selected
text. Run the updated harness with the b926b5904d4 and new binaries.
Each row reports the median of three five-trial process medians and
the median maximum resident set size including setup. Point, end
markers, undo, source destruction during a destination hook, GC and
full byte comparisons are checked separately by the editor tests.

```sh
for kind in escaped-in-place escaped-target; do
  for coding in utf-8-dos utf-16le-with-signature-dos raw-text-mac; do
    for trial in 1 2 3; do
      /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
        -l test/core/transaction-benchmark.el \
        --eval "(core-benchmark-encoded-buffer 8 '$coding '$kind)" || exit 1
    done
  done
done
```

| Destination | Coding | Previous ms | Direct ms | Previous peak MiB | Direct peak MiB |
| --- | --- | ---: | ---: | ---: | ---: |
| in place | utf-8-dos | 188.25 | 5.00 | 71.44 | 55.33 |
| in place | utf-16le-with-signature-dos | 97.83 | 12.05 | 62.88 | 50.89 |
| in place | raw-text-mac | 182.57 | 5.10 | 71.41 | 55.34 |
| separate | utf-8-dos | 189.50 | 4.92 | 71.39 | 55.36 |
| separate | utf-16le-with-signature-dos | 99.92 | 10.84 | 62.83 | 50.89 |
| separate | raw-text-mac | 183.78 | 4.76 | 71.30 | 55.38 |

#### Escaped selections in indexed buffers

Compare fc043b67f5f and this revision with the same updated harness
on ARM64 macOS Terminal. Each process inserts supplementary Han text,
then encodes a 4 KiB selection of Han, supplementary Han and LF at
the midpoint five times. A separate destination includes creation and
population of the small source in the timed interval. Result length,
contents and neighbors are checked outside it. The harness deletes
the output before the next trial. Each cell gives the median of three
process medians in milliseconds, before → after. All 180 previous
timed intervals recorded Rope materialization. None did after the change.

```sh
for mib in 100 500 1024; do
  for trial in 1 2 3; do
    out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
      --eval "(dolist (c '(utf-8-dos utf-16le-with-signature-dos))
                (dolist (same '(nil t))
                  (core-benchmark-encoded-selection $mib c same)))" || exit 1
  done
done
```

| MiB | UTF-8 separate | UTF-8 in place | UTF-16 separate | UTF-16 in place |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 0.109 → 0.020 | 2.447 → 0.016 | 0.098 → 0.014 | 2.429 → 0.010 |
| 500 | 0.371 → 0.024 | 12.626 → 0.022 | 0.377 → 0.022 | 11.779 → 0.014 |
| 1024 | 0.686 → 0.031 | 25.720 → 0.029 | 0.695 → 0.028 | 24.438 → 0.021 |

Repeat the 8 MiB command above on the same pair to measure the cost
of indexing the output itself. Peak RSS includes setup and collection
between trials. It increased in every case. Dense UTF-8 and raw text
benefit from uniform escapes. UTF-16 contains both ASCII and escaped
bytes in this workload and takes longer to index.

| Destination | Coding | Before → after ms | Peak MiB before → after |
| --- | --- | ---: | ---: |
| in place | utf-8-dos | 4.95 → 1.82 | 55.38 → 70.48 |
| in place | utf-16le-with-signature-dos | 11.99 → 12.34 | 50.83 → 60.94 |
| in place | raw-text-mac | 5.43 → 1.89 | 55.31 → 70.48 |
| separate | utf-8-dos | 4.64 → 1.89 | 55.34 → 70.53 |
| separate | utf-16le-with-signature-dos | 11.26 → 13.36 | 50.73 → 60.98 |
| separate | raw-text-mac | 4.74 → 1.85 | 55.31 → 70.47 |

### Encoding into a separate buffer

The general encoder consumes the source before the target's
before-change hook. Each conversion writes external bytes to its own
growable allocation. Charset loading cannot relocate that allocation.
The caller of a native byte conversion owns the result. For Lisp
destinations the unwind stack releases the current allocation on an
error, quit or nested exit. The old writable output buffer and its gap
growth and relocation callbacks are gone.

For Unicode targets the editor builds a detached Rope with one editor
character per external byte, escaping octets above 127. The rooted
result survives GC, nested conversion and edits to the source. A
unibyte insertion uses the finished bytes directly. In-place binary
conversion uses the same prepared block replacement as decompression.
The binary producer owns its blocks through undo recording. Plain
encoding no longer binds `inhibit-modification-hooks` in a hidden output
buffer. Use the destination's change hooks to observe publication.

On ARM64 macOS Terminal, insert 64 KiB of UTF-8 Unix ASCII at the
midpoint of a separate document. Each median covers five trials.
The former implementation populated the full target layout. The new
one kept it deferred.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-encode-target '(1 100 500))"
```

| MiB | b6d2bc8295a ms | Staged ms |
| ---: | ---: | ---: |
| 1 | 0.511 | 0.264 |
| 100 | 6.872 | 0.274 |
| 500 | 42.512 | 0.253 |

#### Independent encoder output measurements

On arm64 macOS, compare the Terminal binary at `ff36e46aab6` with the
independent byte writer. Load the same benchmark files into both
binaries. The values below are medians of three alternating process
medians in milliseconds. Each encoding case runs five times and each
decoding case runs seven times. The last two cases force translation.

```sh
"$EMACS" -Q --batch -l test/core/transaction-benchmark.el \
  -l test/core/decoder-eol-benchmark.el --eval \
  "(progn
     (dolist (mode '(unicode in-place binary))
       (core-benchmark-encoded-buffer 1 'iso-2022-jp mode))
     (dolist (mode '(escaped-in-place escaped-target))
       (core-benchmark-encoded-buffer 1 'japanese-shift-jis mode))
     (core-benchmark-encoded-selection 4 'big5 t)
     (core-benchmark-pre-write 4 t)
     (core-decoder-replacement-benchmark))"
```

| Case | Before ms | After ms |
| --- | ---: | ---: |
| ISO-2022-JP, separate Unicode | 5.012 | 4.653 |
| ISO-2022-JP, in place | 5.113 | 4.678 |
| ISO-2022-JP, binary | 6.648 | 6.302 |
| Shift JIS, escaped in place | 4.389 | 4.276 |
| Shift JIS, escaped separate | 4.362 | 4.229 |
| Big5, 4 KiB selection | 0.022 | 0.021 |
| Pre-write hook, 64 KiB selection | 0.268 | 0.222 |
| UTF-8 CRLF decode in place | 0.300 | 0.281 |
| ISO-2022-JP CRLF decode in place | 0.505 | 0.481 |

Big5 and pre-write trials recorded zero full materializations on both
builds. The Big5 difference is within one microsecond. The restricted
ISO-2022-JP test also checks the final version's copied-byte counter.
It catches loss of leaf sharing even when decoded characters match.
General output still needs contiguous temporary space. These timings
do not measure peak memory or interactive latency.

### In-place region encoding

When direct encoding is unavailable, the encoder reads only the selected
runs before replacing the original range. It checks the document
version after preparation and conversion. Unicode and private mixed
output share the detached leaves. For general conversions the byte
array and the final leaves can coexist, so peak space still scales
with the encoded selection.

The same 64 KiB ASCII region was encoded with UTF-8 Unix in place
on macOS ARM64 Terminal. The timer excludes snapshot preparation.
Each median covers five trials. The old path populated a full layout
on every trial. The new path stayed deferred.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(1 100 500)) (core-benchmark-region-read m t t))"
```

| MiB | dc2cc6f8d16 ms | Staged ms |
| ---: | ---: | ---: |
| 1 | 0.475 | 0.274 |
| 100 | 17.322 | 0.283 |
| 500 | 98.795 | 0.266 |

### Pre-write conversion and callback migration

For ordinary nonempty in-place encodings and separate buffer targets,
the editor gives the pre-write function a temporary buffer containing
just the selected text. Each invocation owns its buffer through the Lisp
unwind stack. No conversion buffer is kept alive for reuse. Nested calls
get independent buffers. Copy any data needed after the callback into
a string or snapshot. A Unicode source
buffer keeps its character mode even when the range contains only
ASCII. The encoder consumes the converted text and checks the in-place
target's revision and bounds before publishing one replacement. Errors
or throws in the staged callback leave the original selection intact.
Explicit edits performed by the callback itself are retained and a
conflicting in-place commit fails. A separate target's before-change
hook runs after encoding.

**Elisp migration.** A `:pre-write-conversion` function must edit the
supplied temporary buffer and leave it current. Use `with-current-buffer`
when consulting other buffers. Returning with another buffer current
now signals an error. The encoder no longer takes ownership of or kills
that buffer. A staged in-place change sends a single after-change
notification for the replacement. Remove code that expects the input
to have been deleted before the callback. Even ASCII string encoding
now runs a configured pre-write function. Recompile local copies of the
UTF-7, Chinese HZ, VIQR and ISCII adapters with this editor. The bundled
adapters have been migrated. Scheme coordinates are unchanged.

The private input can grow with the selection. A separate unibyte
target can still require a writable view.
String results and external byte streams retain their separate error
handling.

On ARM64 macOS Terminal a callback changed the first character of a
64 KiB ASCII selection. Each entry is a median of five trials in
milliseconds. The profiler recorded a materialization in all 30 trials
at `20fb2e305cb` and none after staging.

| MiB | In-place before / after | Separate target before / after |
| ---: | ---: | ---: |
| 1 | 0.383 / 0.302 | 0.443 / 0.273 |
| 100 | 6.869 / 0.282 | 6.949 / 0.285 |
| 500 | 38.963 / 0.279 | 33.548 / 0.264 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(1 100 500)) (dolist (separate '(nil t)) (garbage-collect) (core-benchmark-pre-write m separate)))"
```

### Staging in-place conversions

In the core editor, same-buffer region conversion stages the output
before changing the document, including empty regions and raw input.
The reusable work buffer and its indirect views need separate scratch
when they are the source. A conversion producing no text from an empty
region still runs change hooks and leaves no empty undo record. A codec
that emits a byte order mark on empty input still performs an insertion.

For Elisp, use the number returned by `decode-coding-region` or
`decode-coding-string` with a unibyte buffer destination directly as
the advance in buffer positions. Each inserted byte counts once.
Remove any workaround that converted the result from Unicode character
counts to bytes. After-change bounds and undo use the same units.
String results and Scheme coordinates are unchanged.

On ARM64 macOS Terminal, empty UTF-8 Unix conversions at the midpoint
of a snapshotted buffer materialized the document in 30 of 30 trials
at `0a1c74eb273` and zero after staging. Each entry is the median of
five trials in milliseconds. These timings measure empty ranges only.

| MiB | Encode before / after | Decode before / after |
| ---: | ---: | ---: |
| 1 | 0.014 / 0.003 | 0.010 / 0.003 |
| 100 | 0.093 / 0.001 | 0.090 / 0.002 |
| 500 | 0.413 / 0.002 | 0.385 / 0.002 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-empty-conversion '(1 100 500))"
```

#### Decoding selections with escaped bytes

The region detectors and decoders consume scalar-aligned internal
character runs. A mixed input can be pinned across a destination hook
even if the hook rewrites the source. For the shortcut that reuses
already decoded characters, a strict root proves the absence of byte
escapes. A mixed root requires checking the selected bytes for C0 and
C1. Escaped input goes through the byte decoder, including when the
two bytes of an external UTF-16 code unit occupy different leaves.

An indexed destination accepts validated fragments, including the
text of a temporary buffer carrying conversion properties. The private splice retains the
prefix and suffix with their escape flags. Removing the last escape
publishes Unicode storage directly. A surviving escape keeps the new
version private. The public replacement API still rejects mixed roots.
A staged result containing further byte escapes can enter private
mixed storage. Unindexed input may require a copy of the selection.

Compare 99fd4159ede and this revision with the same updated benchmark
on ARM64 macOS Terminal. Each process creates five fresh documents of
supplementary Han characters. At the midpoint it inserts the external
encoding of 4 KiB of UTF-8 text including LF. The mixed case adds byte
255 just before the selection. The timer covers in-place decoding.
Checks of the full result and both neighbors are outside it. Cells
show medians of three process medians in milliseconds, before → after.

```sh
for mib in 100 500 1024; do
  for trial in 1 2 3; do
    out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
      --eval "(dolist (c '(utf-8-dos utf-16le-with-signature-dos))
                (dolist (keep '(nil t))
                  (core-benchmark-decoded-selection $mib c keep)))" || exit 1
  done
done
```

| MiB | UTF-8 Unicode | UTF-8 mixed | UTF-16 Unicode | UTF-16 mixed |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 2.794 → 0.016 | 2.480 → 0.015 | 2.771 → 0.018 | 2.588 → 0.016 |
| 500 | 13.725 → 0.030 | 13.114 → 0.027 | 13.536 → 0.030 | 12.810 → 0.031 |
| 1024 | 29.932 → 0.052 | 29.747 → 0.047 | 31.502 → 0.052 | 30.193 → 0.054 |

All 180 baseline calls recorded Rope materialization. None of the 180
indexed calls did. These fixed-codec samples use valid external data.
The differential test separately checks 500 byte strings against
string decoding across seven codecs, including malformed sequences.
The general UTF-8 decoder now advances by logical input offsets so it
can retry a valid sequence immediately after a malformed one, even
across leaves. Emacs Mule also distinguishes mixed input from runs
of existing Unicode characters.

### In-place region decoding

For a nonempty selection in a document with a full Unicode root, the
editor splices an eligible UTF-8 fragment directly. The run decoders
above pin the source after the before-change hook and freeze the
private decoded bytes as a detached version. The replacement shares its
leaves. If the decoder emitted charset or composition annotations, it
installs those leaves in a temporary buffer to graft the intervals.
The enclosing replacement owns that buffer through publication.
Unibyte results and text outside the storage alphabet use Lisp strings. The original document stays intact during decoding. A
single edit publishes the result while preserving the deletion and
insertion order for markers and undo.

Detection and decoding share the pinned selection. A movable input requires a
copy of the selection and staging can hold the entire decoded result. The decoder can publish a Unicode root immediately if
the result replaces the last escape in indexed storage. For a
contiguous target, replacing the whole document or covering every
exact change since the previous root can restore Unicode storage.
Scratch buffers and output outside Unicode can still need writable
storage.

The ARM64 macOS Terminal benchmark below decodes 64 KiB of ASCII as
raw text in place. It obtains a full snapshot before timing each of
five trials. The old implementation lost its root and materialized the
source. The new implementation kept the source layout deferred.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(1 100 500)) (core-benchmark-region-read m t))"
```

| MiB | b96574a9dde median ms | Work buffer median ms |
| ---: | ---: | ---: |
| 1 | 0.200 | 0.053 |
| 100 | 15.398 | 0.057 |
| 500 | 77.245 | 0.060 |

Pass a second argument to the ISO-2022 benchmark to replace the 128 KiB
ISO-2022-JP selection in place. The test checks the decoded text, the
first untouched scalar and the final document length outside the timer.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-run-decode 100 t)'
```

Each row compares three trials per binary on macOS ARM64 Terminal
against `3fc5c8177c7`. Times are medians. Process peak RSS includes
document setup. Undo was disabled.

| MiB | Previous ms | Replacement ms | Previous peak MiB | Replacement peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.682 | 0.688 | 28.7 | 28.1 |
| 16 | 2.186 | 0.674 | 59.0 | 43.4 |
| 100 | 7.412 | 0.712 | 228.6 | 129.1 |
| 500 | 33.049 | 0.705 | 1036.3 | 537.4 |

The 1 MiB median increased by 0.006 ms. All twelve replacement trials
kept the document layout deferred. The first 500 MiB replacement took
2.250 ms. These timings cover a fixed selection as the document grows.

### Region reads

For a string result or separate destination, the editor pins the
current Unicode root before destination hooks. All decoders can now
read selections across leaves, including in-place conversion. This
preserves input across source edits and GC. The measurements below
describe the earlier transition to selection-sized copies.
Tests that need to force a raw view use
`internal--materialize-buffer-view` explicitly. Lisp callers of
`decode-coding-region` need no changes.

On ARM64 macOS, run the following function from the current benchmark
file with both Terminal binaries. Each trial first edits the end of the
document to drop any previous layout and then decodes the same 64 KiB
of ASCII as raw text. The table gives medians of five trials. Only the
previous binary created a writable view.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-region-read '(1 100 500))"
```

| MiB | 60532964b35 ms | Selection only ms |
| ---: | ---: | ---: |
| 1 | 0.065 | 0.008 |
| 100 | 5.308 | 0.008 |
| 500 | 26.681 | 0.010 |

The benchmark decodes six ASCII bytes as Latin-1 across the first
32 KiB boundary. Run each size in a fresh Terminal process. On ARM64
macOS the table compares `27b1263aa4e` with the new reader. Time is
the median of three first reads in fresh buffers. Peak RSS includes
the input strings and setup. The old source acquired a full writable
layout on every trial. The new source stayed deferred.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-short-decode 100)'
```

| MiB | Previous ms | Pinned ms | Previous peak MiB | Pinned peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.186 | 0.003 | 27.3 | 26.5 |
| 16 | 1.032 | 0.004 | 72.7 | 56.8 |
| 100 | 6.582 | 0.009 | 326.1 | 226.2 |
| 500 | 39.630 | 0.016 | 1532.9 | 1033.0 |

The first new 500 MiB trial took 1.497 ms. In an ARM64 Linux VM the
100 MiB median was 0.017 ms. These timings cover only a small selection.

### Raw text between Unicode buffers

For a complete region with a Unicode root and a multibyte buffer
destination, raw text decoding can share a detached Rope slice. This
includes `no-conversion`. DOS and Mac decoding reuse the UTF-8 Rope
newline operations. Automatic newline detection looks only inside the
slice. A bare LF can still change the decision after several CRLFs.
The fragment survives destination hooks that edit the source. An
in-place preparation hook that changes the buffer's multibyte mode
invalidates the prepared conversion.

String results, unibyte destinations, unrooted input, unresolved
character encodings and custom conversions still use the general
decoder. Unrooted input can require a contiguous copy of the selection.
Raw text consumes a block once even if conversion to unibyte reports
an invalid source character. A trailing CR waits for another byte
only on nonfinal DOS blocks. At EOF it is ordinary data. Elisp callers
can pass the final CR directly to `decode-coding-region` without
splitting off the suffix. No Scheme API changes are required.

On ARM64 macOS Terminal the input contains one CRLF per MiB of
supplementary Han and ASCII. The entire selection is decoded into a
separate multibyte buffer. Medians of five trials are in milliseconds,
before at `ca641edd07e` and after sharing the slice.

| MiB | Unix before / after | DOS before / after | Automatic before / after |
| ---: | ---: | ---: | ---: |
| 1 | 0.340 / 0.005 | 0.743 / 0.031 | 0.697 / 0.075 |
| 16 | 5.105 / 0.004 | 13.968 / 0.433 | 14.906 / 1.131 |
| 100 | 33.417 / 0.008 | 64.231 / 2.659 | 87.563 / 6.972 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (m '(1 16 100)) (dolist (c '(raw-text-unix raw-text-dos raw-text)) (core-benchmark-raw-region m c)))"
```

### Validating binary decompression before replacement

`zlib-decompress-region` reads logical runs, including across a split
inside a DEFLATE block. It releases the borrowed input before each
quit check. A private chain of 64 KiB blocks owns the output until
the normal range replacement code records undo, adjusts markers and
updates the text revision once. A changed target invalidates the
pending replacement. The decoder and its blocks unwind together.
Binary destinations still require contiguous storage. Peak live
storage can include both the complete decompressed output and its
destination. Large expansions need a future paged binary writer.

Elisp callers still use a unibyte buffer and the same return values.
Without ALLOW-PARTIAL a corrupt stream now returns nil without marking
the buffer modified, recording undo or running either change hook.
Callers tracking failed attempts should check the return value.
Explicit partial recovery still installs the decoded prefix and
returns the unconsumed input length. The built-in zlib fallback for
Auto Compression mode signals `compression-error` on rejection. Custom
decoders keep their previous return conventions. No Scheme interface changed.

On ARM64 macOS Terminal, compare e7ab66975c5 and this revision in
old/new/new/old order, five fresh undo-enabled buffers per invocation.
Median time for a 32 MiB repeating payload fell from 20.50 to 7.11 ms.
Flipping the final gzip size byte took 22.10 and 5.33 ms respectively.
These measurements cover the primitive only, excluding file reads and
fixture checks. The previous failure path left three undo entries.

```sh
fixture=$(mktemp)
python3 -c 'import gzip,sys; sys.stdout.buffer.write(gzip.compress(b"abcdefgh" * (4*1024*1024), mtime=0))' > "$fixture"
ZFILE="$fixture" out/elisp-terminal/editor/src/emacs -Q --batch \
  -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-inflate (getenv "ZFILE"))'
```

### Private raw-text decoding

A multibyte raw-text region can contain both Unicode scalars and
escaped bytes. Keep a private slice of the pinned version across
destination hooks. CRLF conversion trims or rebuilds only affected
leaves. CR substitution accepts escapes too. Strict snapshot operations
continue to reject mixed output. Unibyte strings and external process
blocks instead expand high bytes directly into private leaves, keeping
CRLF together at the 16 KiB input boundary. A nonfinal DOS block
retains a trailing CR in the decoder for the next delivery. Custom
post-read conversion, unindexed sources and unibyte destinations can
still require the work buffer. The Elisp and Scheme APIs are unchanged.

On macOS ARM64 Terminal, median ms of three fresh destinations, comparing
the a5f12343088 executable with private raw decoding. Each MiB contains
one escaped 255 and CRLF surrounded by supplementary Han in a region
or ASCII in an external byte string. These are sparse EOL workloads.

| MiB | Region before / after | String before / after |
| ---: | ---: | ---: |
| 1 | 0.655 / 0.028 | 1.293 / 0.151 |
| 16 | 13.958 / 0.353 | 23.852 / 2.859 |
| 100 | 92.460 / 2.300 | 140.659 / 17.649 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el --eval "(mapc #'core-benchmark-mixed-raw-decode '(1 16 100))"
```

### UTF-8 region decoding

For `utf-8-unix` the editor can take a detached slice of the current
Unicode root. For raw input, a synchronous byte reader fills private
C++ leaves. It unwraps Emacs byte escapes in multibyte buffers and
copies unibyte runs directly. A leaf can retain up to three trailing
bytes for the next leaf. The builder validates and indexes complete
scalars before returning a root. On invalid text it discards the
partial result and leaves the source available to the general decoder.

For plain `utf-8`, the conversion examines the entire selected range
until a standalone LF decides the result. A DOS file can contain stray
CRs. A standalone LF selects Unix even after many CRLF pairs. CR alone
selects Mac. The detector used by `detect-coding-region` keeps its
three-ending sample. Failed UTF-8 validation leaves the original coding
ID available to the general decoder.

For DOS conversion, `emacs_rope_decode_crlf` retains unchanged ranges
and rebuilds the index for changed leaves. If only the last CR of a
leaf pairs with LF in the next leaf, the result can share its shortened
prefix. A leaf consisting of that CR disappears. The immutable slice
bounds the lookahead, so an LF outside the selection cannot consume a
trailing CR. Mac conversion uses scalar substitution. Raw input handles
both conversions while filling the first set of leaves.

The same insertion operation now installs decoded regions and detached
file loads. An empty destination can acquire its first Unicode root.
An indexed destination shares the inserted leaves and retains its
prefix and suffix. An eager destination also receives the output
in its writable gap. The editor keeps the existing deletion
and insertion undo records and publishes before the after-change hook.
A nonempty unindexed destination can still require capture. Unibyte
destinations, translation tables and post-read hooks continue through
the general decoder. With `utf-8-with-signature`, the reader checks for
three external bytes, including Emacs byte escapes across the gap.
A decoded U+FEFF is a single scalar and stays in the region.

The native test covers all four alignments of a supplementary character
at a leaf boundary, truncated input and producer failure. Editor tests
cover raw byte escapes, undo, pinned source lifetime, marker endpoints
and hook errors. A separate 2,500-case differential run checked text
hashes, lengths, point, marker positions and coding results against
31.1.200 for mixed scripts, raw input and malformed sequences.

On ARM64 macOS Terminal, each trial decoded an already indexed buffer
of repeated 1 MiB blocks of 漢 followed by LF with `utf-8-unix`.
The table reports median milliseconds for in-place decoding and the
next snapshot across three fresh buffers per size, with undo enabled.
Setup and verification are outside the timer. Both builds reported zero
new snapshot payload bytes. The older build decoded and recaptured
using the previous version as a hint. The new build shares the slice
and returns the published root. These timings include the compatible
writable view and benefit from macOS page sharing.

| MiB | Previous (31.1.200) | Shared (31.1.202) |
| ---: | ---: | ---: |
| 1 | 1.314 | 0.022 |
| 16 | 20.805 | 0.277 |
| 100 | 129.563 | 1.584 |
| 500 | 625.141 | 7.913 |

A separate input contains 16 MiB of external UTF-8 inserted as byte
escapes with undo disabled. Decoding alone increased from 25.590 to
28.196 ms. The new path builds the index during conversion, bringing
the combined time with snapshot capture from 45.274 to 28.197 ms.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-decode size))" \
  --eval "(core-benchmark-decode-bytes 16)"
```

#### Sparse CRLF conversion

Run `(core-benchmark-decode size t)` from the same benchmark file.
Each indexed MiB contains 349,524 copies of 漢 followed by `ab` and CRLF.
The Terminal build on macOS arm64 detected line endings with `utf-8`
and converted in place with undo enabled. These are median milliseconds
through the next snapshot over three fresh buffers per size.

| MiB | 7e8274fa16e | Rope conversion |
| ---: | ---: | ---: |
| 1 | 2.252 | 0.098 |
| 16 | 45.385 | 2.636 |
| 100 | 288.004 | 16.863 |
| 500 | 1435.067 | 79.003 |

At 500 MiB the new published snapshot reported zero newly copied
payload bytes, down from 354,625,152. This counter excludes temporary
conversion leaves, metadata and the writable buffer view. Dense CRLF
text can require rebuilding every leaf. The native tests check backing
addresses and release the original before reading the converted text.

### Matching a replacement file

`insert-file-contents` with REPLACE compares the accessible text with
raw file blocks or decoded text. Each comparison stops at the nearest
run boundary in either input. Readers use the current full Rope where
available and otherwise borrow the two physical spans. The conversion
buffer no longer needs a gap move or a contiguous base pointer. When
detection switches to decoding, the comparison restarts at the beginning
of the restriction. The mismatch expands to whole characters.

For raw input a separate exclusive upper offset moves backward after
each block. The file descriptor itself advances during reads. The scan
stops before either input overlaps its matching prefix. File insertion
reserves space only for the unmatched byte range. With 40 distinct
32 KiB runs after a two-byte header, changing byte two previously
reported 1,277,953 inserted bytes and moved a marker from 8 to 2.
The result is now one inserted byte and the marker stays at 8. Tests
cover explicit file ranges, narrowing and a four-byte Han replacement.

Run `(core-benchmark-buffer-load $mib nil 'replace)` with the direct
UTF-8 benchmark below. After the visit, the benchmark changes one Han
character at the midpoint and reloads the file. The timed call includes
reading, decoding, matching both ends and editing the buffer. These
macOS Terminal medians compare 05f03e45039 and 286128b07f6 over three
visits per process, using separate processes for each build and size.

| MiB | Previous ms | New ms |
| ---: | ---: | ---: |
| 1 | 3.515 | 3.117 |
| 16 | 58.581 | 52.723 |
| 100 | 355.892 | 323.845 |
| 500 | 1785.774 | 1609.685 |

### Replacement callbacks and coordinates

During `insert-file-contents` with REPLACE, a temporary rooted marker
tracks the destination across deletion callbacks. Its insertion affinity
is before new text at that boundary. A hook can edit earlier text or
trigger GC without changing which bytes are selected from the decoded
source. Byte-based deletions now resolve both endpoints after preparation
even when a hook changed byte widths without changing character counts.
The UTF-8 and UTF-16 tests exercise a narrowed buffer and supplementary
characters while retaining deferred storage. Elisp and Scheme callers
keep the same arguments. Hooks should leave the replacement boundary
accessible. Losing the destination signals an error and does not roll
back prior hook edits or the deletion.

### Reloading UTF-8 into shared leaves

For a regular file with resolved `utf-8-unix` coding and a current
Unicode root, the prefix and suffix matching the root are already valid.
Before searching backward, the reader rounds the prefix down to a
character boundary. For example, inserting 𠀁 immediately before 𠀀
must leave 𠀀 in the matching suffix despite three identical leading
bytes. The reader rounds the end of the change up to a character
boundary, then seeks to the unmatched file range.

`emacs_rope_from_reader` reads that range into new immutable leaves.
Its callback handles partial reads and reports failure to C++ before
the editor processes a quit or signals a read error. A detached fragment
survives collection in modification hooks. The destination adopts its
leaves through the snapshot insertion path. The published root's copied-byte
counter excludes the initial file read and any later materialization.

An incomplete scalar at EOF, malformed input or a short read while
building the fragment falls back to ordinary decoding before the
buffer changes. Translation tables, post-read conversions and unresolved
coding detection also retain the general path. That path can stage the
whole file. Like the raw comparison, the two scans and reread do not
give an atomic view of a file being modified by a concurrent writer.

Run the same single-character replacement benchmark with the previous
build (286128b07f6) and this change. The table reports macOS Terminal
medians of three visits per process. Peak RSS from `/usr/bin/time -l`
covers fixture creation, visits, retained snapshots and reloads. RSS
can count both mappings of shared pages.

| MiB | Previous ms | New ms | Peak RSS MiB (old / new) |
| ---: | ---: | ---: | ---: |
| 1 | 3.173 | 0.137 | 29.7 / 28.6 |
| 16 | 51.933 | 2.244 | 86.5 / 69.8 |
| 100 | 321.734 | 15.358 | 411.2 / 310.2 |
| 500 | 1617.504 | 77.677 | 1957.1 / 1457.2 |

The Linux ARM64 guest measured 35.601 ms median at 100 MiB with the
new path. The scan remains linear in file size. Staging scales with the
contiguous changed range, which can be large for edits far apart.

### Reloading UTF-8 with signature or line ending conversion

A selected regular file range can change length during decoding. For
supported UTF-8 variants, decode into a detached Rope and compare both
ends in decoded byte coordinates. The reader translates the mismatched
range to scalar offsets and retains its slice across deletion callbacks.
An unchanged input needs no edit. At 5dc761e25c4 the temporary root still
stored the entire selected input, even for a one-character edit.
Verbatim UTF-8 keeps the range-only reader above.

On validation failure the general decoder starts again at the original
file offset. Its UTF-8 path carries a trailing CR across read boundaries
so even a malformed tail cannot turn a split CRLF into a Mac line ending.
An empty restriction uses ordinary insertion with either the direct
reader or the private decoder. Raw byte escapes can still require a
writable destination. Elisp and Scheme callers need no changes.

Load `test/core/transaction-benchmark.el` in Terminal with `-Q --batch`.
Run `(core-benchmark-reload-utf8 size)` for one changed ASCII scalar at
the midpoint of a UTF-8 DOS file, or pass t as the second argument to
insert "漢" and a newline into an empty restriction at the midpoint.
Each decoded MiB contains 4096 lines of 252 ASCII letters, one Han
character and a newline. Times are macOS medians of five calls to
`insert-file-contents` with REPLACE, compared with dccd46c32cc.

| Operation | Document MiB | Previous ms | New ms | Calls materializing text before / after |
| --- | ---: | ---: | ---: | ---: |
| Reload | 1 | 3.373 | 0.477 | 0 / 0 |
| Reload | 16 | 65.878 | 7.469 | 0 / 0 |
| Reload | 100 | 357.434 | 49.188 | 0 / 0 |
| Empty restriction | 1 | 0.032 | 0.037 | 5 / 0 |
| Empty restriction | 100 | 0.346 | 0.047 | 5 / 0 |
| Empty restriction | 500 | 1.448 | 0.042 | 5 / 0 |

### Sharing decoded runs during reload

The synchronous C++ reader borrows the current storage root starting
at the restriction's byte offset. It normalizes each 32 KiB block in
private scratch space and compares it across old leaf boundaries. A
match must start and end at scalar boundaries. Adjacent matches become
one retained range so the new root can reuse complete index pages.
After a mismatch the next block can realign by up to four bytes either
way. Every candidate requires full byte equality. Changed blocks become
new leaves. The reader releases its borrow before any Lisp callback.

With automatic line endings the original implementation at e44c8f1c484
discarded the draft and rewound for full detection whenever a later
block changed the interpretation of earlier blocks. See the mixed
line ending results below for the current behavior.

Run each case in a fresh macOS Terminal process with
`/usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el --eval "(core-benchmark-reload-sharing 500 'utf-8)"`.
The fixture writes one MiB at a time, loads with explicit DOS coding,
then changes one ASCII byte before each of five reloads. Median time
covers just the reload. Peak RSS includes the fixture and all trials.
The baseline is 5dc761e25c4.

| Read coding | MiB | Before ms | After ms | Before RSS MiB | After RSS MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| utf-8-dos | 100 | 54.959 | 42.029 | 240.8 | 138.8 |
| utf-8-dos | 500 | 266.231 | 203.446 | 1057.6 | 547.3 |
| utf-8 | 100 | 54.221 | 44.561 | 241.0 | 138.8 |
| utf-8 | 500 | 288.034 | 222.765 | 1058.5 | 547.3 |
| utf-8 | 1024 | 549.838 | 450.708 | 2136.4 | 1091.2 |

### Reloading over escaped bytes

A mixed document can supply matching runs to the UTF-8 and UTF-16
readers. Matching bytes alone cannot establish validity. For example,
C1 BF represents a single internal byte escape but is invalid UTF-8 on
disk. The strict reader validates clipped edges and checks the escape
summary of retained leaves, including whole shared pages. A failure
discards the draft and the ordinary decoder starts at the original
file offset. The range-only verbatim shortcut still requires a strict
Unicode root. Both ends of the decoded comparison use storage readers
so even an escape outside the accessible range needs no writable view.

The following macOS Terminal benchmark repairs one escape halfway
through 100 MiB of decoded text. Each cell is the median of three fresh
processes. Times cover the median of five reloads per process. Maximum
RSS includes setup. Use the current benchmark file with each executable.

```sh
for trial in 1 2 3; do
  for codec in utf-8-unix utf-8-dos utf-16le-dos; do
    /usr/bin/time -l "$EMACS" -Q --batch -l test/core/transaction-benchmark.el \
      --eval "(core-benchmark-reload-sharing 100 '$codec 'escaped)"
  done
done
```

| Codec | db67786ede0 ms | Shared ms | Before RSS MiB | Shared RSS MiB |
|---|---:|---:|---:|---:|
| UTF-8 LF | 406.298 | 12.203 | 340.3 | 139.1 |
| UTF-8 CRLF | 504.914 | 42.150 | 340.6 | 139.5 |
| UTF-16LE CRLF | 696.963 | 172.939 | 347.3 | 155.3 |

Reload still reads the file synchronously. Widespread mismatches and
large shifts can require new leaves throughout the decoded version.
Malformed files may require a full temporary conversion buffer.

### Sharing a displaced UTF-8 suffix

After a mismatch, the reader used to probe only the next four bytes
in either direction. A longer local edit could force new allocations
for the entire remaining file. UTF-8 reloads now also predict the
corresponding block in the previous accessible range by its distance
from the end. This uses the size from stat, the selected file offsets,
the signature actually stripped and, for CRLF, the old number of line
feeds. The last value is computed once on demand. Each candidate must
match in full. The reader retains the old root as a source even after
a long insertion exhausts the old forward position.

The portable test checks both signs of a 125-byte shift with a BOM,
automatic CRLF detection and a nonzero start. It verifies pointer
sharing at the final byte, deliberately supplies incorrect estimates,
and checks reuse after inserting more than the old file length.
The editor fixture also checks narrowing, undo, suffix marker positions
and the absence of a writable destination view.

Run the updated driver on both builds. At the midpoint of 100 MiB it
replaces a Han character with 64 byte escapes in the editor and then
reloads the original file. The internal suffix moves by 125 bytes.
Each process reports the median of five reloads. Peak RSS includes setup.

```sh
for trial in 1 2 3; do
  /usr/bin/time -l "$EMACS" -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-reload-sharing 100 'utf-8-unix 'shifted)"
done
```

| ARM64 macOS Terminal | Reload ms, three processes | Median peak RSS MiB |
| --- | --- | ---: |
| 0143a700362 | 17.819, 16.835, 16.052 | 189.9 |
| End alignment | 10.960, 10.494, 10.505 | 139.1 |

The file is still read synchronously. Concurrent changes in length,
changes to the CRLF count and multiple disjoint edits can reduce
sharing.

### Sharing a displaced UTF-16 suffix

The UTF-16 reader now uses the same check in code units. Its output
index already counts supplementary characters twice. Subtract the
units emitted before the current block, one for a stripped signature
and one per estimated CRLF pair from the file size in units. The
remaining distance is relative to the old accessible end. Convert
through the Rope's UTF-16 and character indexes to get the internal
byte offset. Decoder read-ahead and partial UTF-8 output never enter
the calculation. An odd estimate or an offset inside a surrogate pair
disables that probe. Every candidate still requires an exact comparison.

The portable test uses both byte orders, a clipped old range, a signature,
CRLF and a supplementary character at the start of the first reusable
block. It checks pointer identity in the suffix, a one-block copy bound
and correct output with estimates short by one and two bytes. The
editor test covers mixed private storage, undo and a suffix marker.

Repeat the preceding command with `utf-16le-dos` in place of `utf-8-unix`.
The 100 MiB fixture still shifts 125 internal bytes. The complete file
is transcoded even when the suffix is shared.

| ARM64 macOS Terminal | Reload ms, three processes | Median peak RSS MiB |
| --- | --- | ---: |
| 3d33566f2a1 | 175.295, 172.658, 171.261 | 197.3 |
| UTF-16 end alignment | 167.049, 168.378, 167.781 | 146.2 |

### Batched UTF-16 input

The AArch64 decoder separates high and low bytes for 16 complete
code units in the input cache. Zero high bytes and seven-bit low bytes
produce 16 output bytes. For the 48-byte path every high byte must be
at least 08 hex and outside D8 through DF hex. Interleaving the 4, 6
and 6 payload bits emits three bytes per scalar. Neither path reads
past the cache or splits its stores across leaves. The scalar loop
retains responsibility for surrogate pairs, short tails and refills.
It probes a given group at most once, including in mixed text.

Run the following on ARM64 macOS with each Terminal build. Each process
checks the decoded result and reports medians of five operations.
The first fixture contains 100 MiB of decoded text, mostly ASCII with
one Han character per line. The second uses 16 MiB of UTF-16LE on
disk, entirely Han. The latter checks both insertion between delimiters
and replacing one interior character in an existing Rope.

```sh
for trial in 1 2 3; do
  "$EMACS" -Q --batch -l test/core/transaction-benchmark.el \
    --eval "(core-benchmark-reload-sharing 100 'utf-16le-dos 'shifted)"
  "$EMACS" -Q --batch -l test/core/transaction-benchmark.el \
    --eval '(progn (core-benchmark-utf16-file 16 nil) (core-benchmark-utf16-file 16 t))'
done
```

| Workload | e12a198460a ms | Batched ms |
| --- | --- | --- |
| 100 MiB displaced suffix | 167.049, 168.378, 167.781 | 76.198, 77.964, 77.020 |
| 16 MiB Han insertion | 24.481, 24.720, 24.477 | 9.052, 9.281, 8.866 |
| 16 MiB Han reload | 20.301, 20.262, 19.987 | 4.897, 4.619, 4.377 |

The snapshot suite compares every non-surrogate BMP scalar against a
separate scalar reference in both byte orders. It places isolated
surrogates in every lane of otherwise three-byte groups. Existing
cases split valid pairs at an input refill and split supplementary
output at each internal byte boundary. Highly mixed scripts can still
spend most of their time in the scalar loop. Reload remains synchronous.

### Mixed line endings during reload

Automatic UTF-8 detection can encounter CR, then CRLF, then a bare LF.
The last case preserves every original CR. When the first ambiguous
ending is still present in the old root at the same position, the
reader tentatively preserves CR bytes. A nearby edit in that block
does not affect the probe. Sharing still requires a full byte match.
The reader checks the actual line endings independently and publishes
the draft only if the conversion agrees with the final detection.

On disagreement the C++ reader drops the draft and returns the new
prediction. C seeks back to the selected range and resets its byte
count. Even a retry must verify the new prediction. After three failed
attempts the ordinary reader detects endings over the complete input.
A concurrent rewrite can affect these reads. A wrong prediction,
a large shift or the final fallback can still require temporary space
proportional to input size. The scan remains synchronous. Elisp and
Scheme callers need no changes.

Run the preceding benchmark with
`(core-benchmark-reload-sharing 500 'utf-8 t)`. Each line contains 251
ASCII letters, a Han character and CRLF. Only the last line replaces
CR with an exclamation mark, so the final LF settles detection.
The table compares e44c8f1c484 with this change on macOS using five
reloads per process and one process per size and version.

| MiB | Before ms | After ms | Before RSS MiB | After RSS MiB |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 71.485 | 14.125 | 240.3 | 138.4 |
| 500 | 347.825 | 74.583 | 1054.3 | 545.3 |
| 1024 | 713.898 | 147.233 | 2128.9 | 1087.9 |

### Direct UTF-8 input

The next change removes a gap-wide move for regular files whose size
fits the reserved gap. For an empty buffer with a current root and an
identity `utf-8-unix` conversion, `emacs_rope_from_utf8` validates the
input, builds the index and supplies the scalar count for insertion.
The editor publishes that same root through the regular insertion path.
A failed validation leaves the bytes for the general decoder. Streams,
coding probes that modify text, and files that shrink during a read
can still require moving bytes.

Run one process per size. The generator appends 1 MiB blocks to limit
fixture memory. These macOS Terminal results compare the preceding
eager publication build and direct input on the same mixed UTF-8 rows.
Times include the visit and first public snapshot (median of three).
Peak RSS covers the entire process including fixture preparation, three
visits and collection between visits. It includes both text stores.

```sh
for mib in 1 16 100 500; do
  /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
    -l test/core/buffer-load-benchmark.el --eval "(core-benchmark-buffer-load $mib)"
done
```

| MiB | Previous ms | Direct ms | Previous peak MiB | Direct peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 3.695 | 0.872 | 29.2 | 28.1 |
| 16 | 54.089 | 13.423 | 80.7 | 80.7 |
| 100 | 354.611 | 83.566 | 362.8 | 362.7 |
| 500 | 1777.108 | 458.676 | 1704.2 | 1705.1 |

With automatic detection (`(core-benchmark-buffer-load 16 t)`), the
16 MiB medians were 33.814 and 33.880 ms. Detection still scans the
input. The fixed-coding speedup does not generalize to that case, and
the peak measurements show no substantial memory improvement.

### Direct file input

On the default macOS and Linux builds, a seekable regular file with
resolved `utf-8` or `utf-8-with-signature` coding and no translation
table or post-read hook can use the same leaf reader as a reload.
A complete current root qualifies even on the first short read into
an empty buffer. Without a root, an empty multibyte destination still
requires an estimate of at least 1 MiB. The reader honors END or EOF
even if a before-change hook has changed the
file size. Reloads with a precomputed suffix still require an exact read.
An incomplete or invalid scalar causes a seek back to the start of the
requested range before the ordinary decoder runs. No partial version is
published. The input descriptor closes before publication.

The editor inserts the detached result through the decoded snapshot
path. The shared root preserves point, moves insertion-type markers
and is visible to after-change hooks. The new root's copy counter
excludes the initial read into owned leaves. Automatic detection still
requires staging. A frozen tail run can defer its writable view as well.
Transferring those pages avoids a second allocation during indexing.
The original decoding workspace still contributes to peak memory.

#### Small initial reads

`emacs_rope_from_sized_reader` sizes the last expected allocation from
the remaining raw byte estimate plus one byte to detect growth. Allow
at least eight bytes for a signature, a complete scalar and lookahead
unless the requested range ends sooner. Pending bytes count against
the next block. After exhausting the estimate the reader uses ordinary
32 KiB blocks. Unexpected truncation can still leave spare capacity.
Reloads with shared scratch storage retain their fixed block schedule.

Run the following with the macOS Terminal binaries before and after
this change. Each process reports the median of five batches including
fresh buffer creation and teardown. The file repeats `汉𠀀` and LF,
padding the last incomplete row with ASCII. File generation and explicit
GC run outside the timer.

```sh
"$EMACS" -Q --batch -l test/core/buffer-load-benchmark.el --eval \
  '(dolist (n (quote (8 4096 32768 131072 1048575)))
     (core-benchmark-small-file n (max 10 (min 500 (/ 4194304 n)))))'
```

Medians of three processes per build in microseconds per read, in
before/after, after/before, before/after order on warm local storage.

| Input bytes | Previous | Direct | Previous gap bytes | Direct gap bytes |
| ---: | ---: | ---: | ---: | ---: |
| 8 | 18.40 | 19.60 | 12 | 0 |
| 4096 | 19.25 | 20.90 | 2000 | 0 |
| 32768 | 27.38 | 28.80 | 2000 | 0 |
| 131072 | 54.91 | 55.06 | 2000 | 0 |
| 1048575 | 388.00 | 297.90 | 2000 | 0 |

The previous path already deferred the view after insertion. Gap size
records logical layout and does not measure RSS. The direct path avoids
initial writable staging but adds about 1–2 µs on the smallest samples.
The native reader test also compares retained allocation against the
unsized reader and checks growth across CRLF and scalar boundaries.

#### Signature and line ending conversion

File offsets and byte limits refer to the raw input. The first direct
implementation validated the selected bytes in private leaves, sliced
away a leading signature and applied DOS or Mac normalization to the
indexed version. Automatic line ending detection is separate from
choosing an encoding via an Elisp probe. Reload matching still requires
a byte-preserving encoding.

The following macOS arm64 Terminal benchmark writes a three-byte BOM
and one CRLF per MiB of supplementary Han text and ASCII. Each result
is the median of three calls to `insert-file-contents`, excluding file
generation, GC before each trial and verification of text and coding.

```sh
for mib in 1 16 100 500; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el \
    --eval "(core-benchmark-signature $mib)"
done
```

| Payload MiB | At `c190d0af357` ms | Direct ms |
| ---: | ---: | ---: |
| 1 | 2.225 | 0.834 |
| 16 | 39.574 | 16.710 |
| 100 | 249.119 | 85.918 |
| 500 | 1274.168 | 436.813 |

All twelve direct reads left the writable view deferred. The 100 MiB
median in an ARM64 Linux guest was 90.903 ms, with the writable view
deferred in all three runs. In a separate macOS 16 MiB trial with
64-byte mixed-script rows ending in CRLF, the median fell from 72.292
to 26.741 ms. That implementation could temporarily retain two payloads.

#### Private input leaves

The C++23 reader now owns writable blocks until it has chosen the line
ending convention. It carries a trailing CR or an incomplete scalar to
the next delivery. Thus CRLF pairs and scalars stay within one block.
A requested BOM is removed only at the beginning. Fixed formats can
compact and index each block immediately. Automatic detection keeps
the block owners until the first standalone LF or EOF. A standalone LF
preserves all earlier CRs. Otherwise a CRLF pair selects DOS, even in
the presence of stray CRs, and CR alone selects Mac. With no endings
the coding system stays unspecified as to line endings.

Each block becomes an immutable leaf after normalization and UTF-8
validation. Invalid input discards the entire draft without committing
the detected format. The GC estimate charges the retained block capacity,
including space left by compaction. Raw file, string and region input
use this reader. A slice of a published buffer still needs new leaves
for changed bytes because other readers can hold the original version.

Pass `t` as the second argument of `core-benchmark-signature` above for
64-byte mixed-script rows. The table compares macOS arm64 Terminal at
`2df9227820b` and the private input builder. One process per build and
size generated the file and ran three reads. Time is the median, and
peak RSS is the whole process high-water mark from `wait4` in MiB.

| MiB | Before ms | After ms | Before peak MiB | After peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 1.622 | 1.050 | 29.0 | 28.9 |
| 16 | 23.113 | 16.727 | 61.5 | 51.3 |
| 100 | 127.812 | 89.773 | 232.3 | 136.7 |
| 500 | 666.755 | 449.781 | 1056.2 | 555.4 |

The sparse 500 MiB case took 476.070 and 429.646 ms respectively,
with peaks of 580.3 and 555.6 MiB. The reader still holds the input
until it can resolve ambiguous endings. A malformed file without a
standalone LF may be read to EOF before validation triggers fallback.

#### First edit after a file visit

Run `core-benchmark-buffer-load` with `'middle` to measure the visit
plus first snapshot and a subsequent one-character insertion, excluding
cursor motion. These macOS arm64 Terminal values are medians in ms
over three visits per size and mode against 60ebce589e3.

```sh
for mib in 1 16 100 500; do
  for detect in nil t; do
    out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/buffer-load-benchmark.el \
      --eval "(core-benchmark-buffer-load $mib $detect 'middle)"
  done
done
```

| MiB | Coding | Visit before | Visit now | Edit before | Edit now |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | utf-8-unix | 0.436 | 0.333 | 0.017 | 0.005 |
| 16 | utf-8-unix | 6.052 | 5.306 | 0.082 | 0.009 |
| 100 | utf-8-unix | 35.221 | 30.117 | 0.796 | 0.015 |
| 500 | utf-8-unix | 183.410 | 182.896 | 2.728 | 0.033 |
| 1 | detected | 3.425 | 3.206 | 0.012 | 0.007 |
| 16 | detected | 53.711 | 50.368 | 0.111 | 0.013 |
| 100 | detected | 334.504 | 316.929 | 0.716 | 0.020 |
| 500 | detected | 1542.358 | 1550.031 | 2.925 | 0.029 |

The largest visits show little change in load time. In separate runs
of `(core-benchmark-buffer-load 500 nil 'file)`, inserting a 96 KiB
file range at the midpoint after a local edit took 50.485 ms before
and 0.149 ms now (median of nine insertions). Median peak RSS from
`/usr/bin/time -l` across three processes per build fell from 1,701.8
to 1,204.0 MiB. This includes file generation, three visits and
verification. A later legacy address request can still fill the view.

In one Linux arm64 VM run, automatic detection of a 64 MiB file of
Han text and LF left a deferred view. After GC, `process-attributes`
reported 99,284 KiB RSS. Switching to unibyte mode forced the full
view and raised RSS to 164,820 KiB. This measures resident memory at
two points in the same process, excluding the peak during detection.

### Switching between binary and Unicode text

For `set-buffer-multibyte` with flag `t`, the Rope builder validates
UTF-8 and constructs the byte and character index in one pass.
Eligible private mappings transfer to the new root. Smaller raw
buffers lend one range during capture. The new root supplies the document length and
the position map for point, markers, properties and overlays. An
invalid suffix leaves the original bytes available for byte escaping.
Flag `to` continues to escape every high byte individually.

Switching to binary mode can retain a deferred root. A complete
Unicode root guarantees the absence of raw byte escapes, so the editor
can skip the second scan for escapes. It uses the previous index to
map properties and each view's overlay endpoints before invalidating
the revision. Binary mode does not expose a Unicode snapshot.

For Elisp, change the mode on the base buffer. Remove any manual
remapping of indirect buffer overlays. All views now use byte positions
in binary mode. On return to Unicode, a marker or overlay boundary
inside a scalar advances to its end. The mode switch has an undo entry
when undo is enabled. No Scheme changes are required.

The ARM64 macOS Terminal benchmark toggles a buffer of supplementary
Han characters five times and places point and the split inside a
four-byte scalar before each return to Unicode. Times are medians in
milliseconds against `291c0114253`. The binary figures include creation
of a writable layout and benefit from macOS copy-on-write behavior on
repeated transfers. They do not measure the cost of touching every
writable page.

| MiB | To binary before / after | To Unicode before / after |
| ---: | ---: | ---: |
| 1 | 0.717 / 0.017 | 1.102 / 0.286 |
| 16 | 11.619 / 0.073 | 16.981 / 4.210 |
| 100 | 64.262 / 0.427 | 103.596 / 26.672 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-mode-switch '(1 16 100))"
```

### Preserving arbitrary bytes in editor storage

Use `(set-buffer-multibyte 'to)` to keep one character per input byte.
Use `t` to decode UTF-8. The byte-preserving switch builds a private
Rope from the two binary runs. Point and markers receive byte offsets
from the new index. Properties and overlays retain character coordinates.
For ASCII plus escaped bytes, switching back writes directly to binary
storage. Undo uses `to` for this escaped representation, so adjacent
bytes C3 A9 stay two characters even though they spell a valid scalar.

Mixed roots with both Unicode and escaped bytes also encode directly
into binary Rope leaves. Point, markers, property intervals and
overlays across all views query the escape counts in the old root.
Active view anchors alias the current positions and must
only move once. On undo-enabled buffers a bit per binary byte records
which bytes were escaped. This preserves the difference between an
actual é and two adjacent escaped bytes spelling é. Elisp should keep
the internal apply entry opaque and use the ordinary undo commands.
There is no public Elisp or Scheme signature change.

The inverse and normal UTF-8 promotion now build Rope leaves directly.
The strict path still adopts eligible mappings. If strict validation
fails, the lossless decoder reads the two input runs, bridging at most
four bytes across the split. Mixed undo bypasses strict validation and
supplies the saved escape bits. Both paths preserve NUL and line endings.
The decoder uses the new Rope's escape counts to round positions
inside a scalar forward. The same lookup works across binary leaves.

A scalar inherits its first byte's properties. The interval tree keeps
original byte bounds during recursion and splices out empty nodes in
order. A killed buffer also relinquishes its command position so an
allocator reusing its address cannot attach that position to a new
buffer's undo entry.

Elisp callers using `t` on ordinary editable buffers now get individual
raw bytes for UTF-8 encodings of surrogates, out-of-range codes and
legacy five-byte sequences. Use `'to` before a separate coding-system
decoder, as the iCalendar reader does after unfolding input. No Scheme
interface changed. On the default allocator these switches also apply
during startup. Unindexed multibyte input gets a temporary validated
index before demotion. Surrogates and legacy character codes beyond
Unicode, except byte escapes, now signal an error before mutation.
Convert those characters to Unicode or replace them explicitly before
switching. Only builds without deferred storage keep the in-place
conversion loops. A binary destination can share strict leaves.
A malformed suffix can still cost a second scan after strict
validation.

Use markers across mode changes. Internal byte offsets include escape
leads and can exceed the binary length. The iCalendar unfolding code
uses two markers and restores the original mode on nonlocal exit.

Run `(core-benchmark-mixed-switch 65536)` after loading
`test/core/transaction-benchmark.el` in Terminal batch mode. On ARM64
macOS the median of five conversions fell from 21.787 ms at 5eb85436428
to 1.544 ms with direct encoding. The input repeats 中, raw FF and
U+20000 with 257 live markers. The timed section excludes setup, undo
recording and verification. The regression suite separately exercises
undo, redo, indirect restrictions and 200 seeded random round trips.

With the same workload in the reverse direction, run
`(core-benchmark-mixed-promote 65536)` in the same batch environment.
The input is 512 KiB. Five-run medians in milliseconds against
1dde3f2987b on ARM64 macOS were 24.131 to 1.224 for promotion and
21.570 to 2.723 for undo of demotion. The latter includes the Lisp
undo command. Both timings exclude fixture setup and verification.

A full snapshot request can index an editor layout containing
escapes, including by taking ownership of an eligible mapping. Public
Unicode capture still returns nil for mixed text. Repeated whole-buffer
requests then check the private root in constant time. Clean restricted
ranges can be shared and deleting the last escape restores public access.
The strict mapping API continues to reject escapes without taking ownership.

Elisp code reading a byte-preserving archive can copy a member directly
with `insert-buffer-substring` into a unibyte destination. The ar reader
now does this, leaving the source revision untouched even on a failed
insert. No Scheme API changes are needed.

ARM64 macOS Terminal medians in milliseconds over three runs against
`7e43d53d214`. Binary input alternates ASCII and FF. The mixed workload
includes the initial index build and nine further requests. The clean
control copied zero text bytes in both builds.

| Operation | MiB | Before | After |
| --- | ---: | ---: | ---: |
| Escape bytes | 1 | 16.369 | 0.892 |
| Restore binary | 1 | 14.283 | 1.206 |
| Escape bytes | 16 | 253.957 | 14.200 |
| Restore binary | 16 | 232.208 | 17.683 |
| Ten mixed captures | 16 | 39.672 | 7.143 |
| First clean capture | 16 | 7.651 | 7.700 |

The ar test holds the new executable fixed and changes only the loaded
version of `arc-mode.el`. Extracting four bytes alongside a 16 MiB member
took 21.487 ms before and 0.016 ms after. The archive is already open.
Run the same benchmark file with both executables and load each reader
source explicitly for the ar comparison.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(progn (core-benchmark-raw-capture 16) (core-benchmark-mixed-recapture 16) (mapc #'core-benchmark-byte-switch '(1024 16384)))"
out/elisp-terminal/editor/src/emacs -Q --batch -l lisp/arc-mode.el \
  -l test/core/transaction-benchmark.el -f core-benchmark-ar-member
```

### Capturing a contiguous raw mapping

A full capture of at least 1 MiB in the default macOS and Linux editor
can take the private mapping of a raw multibyte buffer. This covers
conversion back from unibyte mode and the first full snapshot after
removing invalid bytes. A successful incremental splice still takes
precedence so unchanged leaves can stay shared with the previous
version. The editor can release the raw layout after that splice too.

The editor passes the logical byte length and zero offset. The file
decoder can skip an initial signature by passing a nonzero offset.
A narrowed capture leaves inaccessible bytes in the source. The split
layout used for the historical measurements below has been retired.

Run the following once per size and binary. The benchmark constructs
a raw buffer of U+20000 characters and edits its midpoint. Timing
covers only the first full snapshot. Peak RSS includes setup and all
three trials. The table compares ARM64 macOS Terminal medians with
`e8142a93755`. The Rope copy counter fell from the full text size to
zero in every row. Validation and indexing still scan the text.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-raw-capture 100)'
```

| MiB | Previous ms | Transfer ms | Previous peak MiB | Transfer peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.758 | 0.616 | 27.2 | 26.3 |
| 16 | 13.025 | 14.088 | 57.6 | 41.5 |
| 100 | 73.222 | 70.992 | 226.9 | 126.5 |
| 500 | 345.903 | 327.293 | 1034.2 | 531.9 |

On an ARM64 Linux VM, the same 100 MiB benchmark took 54.885 ms at
the median over three trials. Each reported zero copied bytes and a
deferred writable view.

### Decoder mapping ownership

On default macOS and Linux builds, a complete Unicode run of at least
1 MiB in a private input allocation can become the
first Rope even when a coding probe has modified the temporary bytes.
The decoder must have exclusive access to a private anonymous
mapping. External file mappings and shared memory never qualify.

`emacs_rope_take_mapping` validates UTF-8, checks the character count
when supplied and finishes the index before accepting ownership.
Failure leaves every byte with the caller for ordinary decoding.
On success the reader clears its writable pointer. Leaves reference the original addresses,
with one shared owner per disjoint 1 MiB window. A leaf spanning a
seam holds both owners. Window creation starts at the page containing
the first selected byte. Once validation and index allocation succeed,
the transfer releases unused whole pages at both ends, including padding
inside the final window. Each remaining window is released with its last
reference. GC charges the retained pages, window owners and index. Small runs use owned copies.

On ARM64 macOS Terminal, `(core-benchmark-buffer-load MIB t)` gave
these medians for automatic detection plus first snapshot across three
visits per process. The previous macOS implementation already shared
interior pages through Mach copy-on-write. Ordinary visits changed
little. The Linux path previously copied the whole decoded run.

| MiB | Previous ms | Transfer ms | Previous peak MiB | Transfer peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 2.735 | 2.731 | 25.8 | 25.8 |
| 16 | 40.523 | 40.395 | 41.0 | 41.0 |
| 100 | 246.881 | 248.217 | 126.2 | 126.2 |
| 500 | 1267.085 | 1266.179 | 531.6 | 531.7 |

A separate 100 MiB input repeated a 64-byte row of 𠀀漢😀, 52 ASCII
a characters and LF. The coding probe inserted one ASCII byte at the
midpoint and returned `utf-8-unix`. Over three visits with GC before
each, median load plus snapshot fell from 276.117 to 39.876 ms and
process peak RSS from 225.9 to 125.4 MiB. The root copy counter fell
from 104857601 bytes to zero. It excludes movement within the decoder.

#### Earlier macOS page sharing measurements

The direct UTF-8 benchmark above gave these macOS results on a separate
run before and after enabling page sharing. Each row reports median
visit plus snapshot time and process peak RSS across three visits. Peak
RSS includes allocator retention and can count both views of shared pages.

| MiB | Owned ms | Shared ms | Owned peak MiB | Shared peak MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 0.758 | 0.793 | 28.1 | 27.1 |
| 16 | 11.935 | 12.000 | 78.6 | 62.6 |
| 100 | 71.193 | 72.877 | 360.6 | 260.1 |
| 500 | 393.893 | 383.227 | 1703.1 | 1200.9 |

In that build, moving the gap across the input could privatize the
pages just shared. With `(core-benchmark-buffer-load 100 nil t)`
the median first append rose from 1.637 to 12.378 ms. The timer starts
after moving point to the end and includes insertion with the old root
held. The test checks both versions afterward.

### Distant edits with a live Rope

On the default malloc backend the editor builds a complete immutable
successor first. `prepare_splice` checks for quit. The old writable
view stays available through undo recording, including raw bytes that
the previous root cannot reproduce. `commit_splice` discards the
unlocked view immediately before publishing the successor. Both global endpoints
come from the Rope. No gap movement, net growth calculation or temporary
deletion occurs on this path. Insertion point affinity remains distinct
for decoded runs. Replacement notifications use the inserted character
count. A deletion rejects stale coordinates if recording the old text
invoked a fontification callback that changed it.

The old root describes the entire document until publication.
A direct edit leaves zero spare bytes. If a reader requests raw
addresses, the editor can supply a single run. Raw edits and buffers
lacking a full root still require
writable storage. Their allocations can scale with document size.

Use the following command with the elisp-cocoa and elisp-terminal presets. The
benchmark builds a Unicode buffer in 1 MiB chunks. It times 200 pairs
of widely spaced insertions and deletions with undo disabled, rejects
a full materialization and reports the median of seven samples.
These are batch measurements on macOS arm64. The change removes the
reservation requirement. The timings show little difference.

```sh
out/elisp-cocoa/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-direct-splice '(1 100 1024))"
```

| MiB | Cocoa c7c80660fdb (ms) | Cocoa direct (ms) | Terminal direct (ms) |
| ---: | ---: | ---: | ---: |
| 1 | 0.405 | 0.408 | 0.433 |
| 100 | 2.085 | 2.059 | 2.207 |
| 1024 | 6.967 | 6.915 | 6.829 |

The earlier trials below inserted U+20000 repeatedly and took the
first snapshot, leaving a populated view and the gap at EOF. The
current benchmark explicitly requests raw bytes after capture. The timer covers inserting 中 at
the midpoint. Undo is disabled. Setup, positioning and checking the
new length and adjacent characters are outside the timer.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(dolist (size '(1 16 100 500)) (core-benchmark-rooted-splice size))"
```

| MiB | b5a0cdff7fa (ms) | Logical split (ms) |
| ---: | ---: | ---: |
| 1 | 0.014 | 0.005 |
| 16 | 0.147 | 0.006 |
| 100 | 0.745 | 0.009 |
| 500 | 3.910 | 0.024 |

These are macOS arm64 medians of three trials per size, one process
per build. The first 1 MiB trials took 2.089 and 1.375 ms respectively.
All twelve new trials ended with a deferred view. The comparison
excludes later raw address requests and does not measure RSS.

`core-snapshot-deferred-splice` starts with a populated view and
exercises both directions, a split inside the deletion, local growth,
undo and forced UTF-8 recovery. `core-snapshot-file-populated-view`
checks short direct reads followed by malformed input. The older
`core-snapshot-middle-edits` test covers large mixed-width spans.

### Normalize translated output before insertion

The general UTF-8, UTF-16, raw text and CCL decoders share the C++ Rope
reader's newline conversion on unpublished bytes. For known CRLF and
CR formats this happens after translation and before each insertion.
A trailing CR in CRLF mode reserves one byte for the next batch. A final
unpaired CR is emitted once. This state is local to the decode call.
The external decoder still owns partial input across process reads.
The insertion and undo counts use the compacted bytes and characters.

This removes one buffer deletion per CRLF from these paths. The general
decoder still needs writable output staging. Unresolved EOL detection
and composition-bearing decoders can use the independent output storage
described below. No changes to Elisp or Scheme callers are required.

Run the following on macOS with the Terminal build. The fixture decodes
100,000 lines containing ASCII and Han text and translates a to b. It
checks the entire result after each trial. Times in milliseconds are
medians of three alternating process pairs with five trials per process.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/decoder-eol-benchmark.el -f core-decoder-eol-benchmark
```

| Encoding | 14cebfba339 | Batch conversion |
| --- | ---: | ---: |
| UTF-8 CRLF | 5.244 | 2.524 |
| UTF-16LE CRLF | 5.323 | 2.515 |
| UTF-8 LF | 1.710 | 1.798 |
| UTF-16LE LF | 1.818 | 1.803 |

The LF controls bypass conversion. UTF-8 LF was about 5% slower in
this run. These measurements exclude disk reads and display.

### Charset properties across decoded line breaks

For multibyte destinations without a translation table, Shift-JIS, Big5
and the generic charset decoder compact CRLF in the scalar work area.
Each charset record describes a suffix of the preceding run. Its length
counts only retained scalars inside that suffix. A CR at a batch boundary
can carry a four-integer charset record into the next batch. Reserve those
five slots separately so that later ASCII runs keep the same properties.
CR-only conversion preserves positions and can use the byte compactor.
Translated CRLF, unibyte CRLF and composition annotations can require
a final pass over private decoder output.

The test `core-snapshot-charset-endings` checks text properties against
a Unix decode followed by explicit edits, including a second batch
boundary. A separate comparison with 11f26c6ad47 on 160 mixed byte
inputs across five encodings matched text and charset values. In 15
cases printed strings differed only in adjacent intervals with identical
properties. Elisp and Scheme callers can keep their existing decoding
calls. Compare text and properties instead of serialized interval splits.

Run the following in the macOS Terminal build. Each trial decodes 50,000
lines and checks the text and initial charset. Times are milliseconds,
taking the median of five trials per process and the median across
three alternating process pairs.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/decoder-eol-benchmark.el -f core-charset-eol-benchmark
```

| Encoding | CRLF at 11f26c6ad47 | CRLF now | LF before | LF now |
| --- | ---: | ---: | ---: | ---: |
| Shift-JIS | 2.902 | 1.191 | 0.955 | 0.912 |
| Big5 | 2.869 | 1.209 | 0.956 | 0.935 |
| Latin-1 | 2.482 | 0.874 | 0.608 | 0.597 |

### Independent output for deferred newline decisions

When a general decoder still needs a newline decision or a property
remap, it now produces private bytes and saves charset and composition
records with their batch offsets. The output lifetime ends at decoder
unwind unless a Rope takes ownership first. The decoder verifies the
destination, character tick, insertion point and multibyte setting before
publication. It compacts the bytes once, inserts the block at point and
applies the remapped tags before the caller runs its after-change hook.
The old pass that addressed buffer bytes and deleted each CR separately
is gone. This does not provide rollback for arbitrary Lisp callbacks.

A sparse table holds removed CR positions when fewer than one in 128
characters is CR. Denser input uses a 64-bit mask and prefix count per
64 original characters, including the final boundary. Only annotated
CRLF input needs this index. Charset ranges can shrink. A composition
whose own sequence lost a character is discarded because its components
would describe a different sequence. Elisp and Scheme callers should
compose the final decoded text when they depend on such a cluster.
Compositions following a converted line break keep their mapped ranges.

On macOS and Linux with the deferred layout, multibyte stages at least
1 MiB use the same anonymous page allocator as buffer views. A valid
large result can transfer independently releasable page windows to the
storage Rope, including byte escapes. Other outputs use a prepared
splice. Decoding can still require a contiguous private output block,
and property records and input may coexist with it. Direct decoders
that already know their line endings retain their batch paths.

The property-map and mapped-output tests cover ISO-2022 compositions,
an exact 64-character boundary, Shift-JIS expansion through the mapping
threshold, markers, collection and undo. A separate differential run
against 42ec9422bc6 matched text and property runs in 210 cases with
mixed external bytes and translation tables.

Run these commands on macOS with the Terminal build.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/decoder-eol-benchmark.el -f core-decoder-staging-benchmark
/usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/decoder-eol-benchmark.el -f core-decoder-staging-memory
```

The first fixture translates 20,000 lines to a string. The second
decodes 32 MiB to a new buffer. Times are milliseconds, taking medians
of three alternating process pairs and five trials per process for the
string tests. The buffer test uses one decode per process.

| Input | 42ec9422bc6 | Deferred publication |
| --- | ---: | ---: |
| ISO-2022-JP CRLF | 6.436 | 5.859 |
| Emacs Mule CRLF | 12.933 | 13.417 |
| Shift-JIS CRLF | 5.393 | 4.939 |
| UTF-8 automatic EOL | 4.273 | 3.409 |
| 32 MiB Shift-JIS CRLF | 232.434 | 226.180 |

Emacs Mule was about 4% slower here. Median peak process RSS for the
32 MiB case went from 104,120,320 to 103,350,272 bytes. An intermediate
implementation copying the complete output peaked at 145,162,240 bytes.
These observations include allocator and process overhead.

### General decoder publication

All buffer results from the general decoder now use private output,
including Unix line endings and conversions normalized during translation.
The decoder never positions the destination gap or inserts partial batches.
It publishes at point once, followed by saved charset and composition
records. A separate buffer destination no longer requires a second
conversion buffer. In-place region replacement checks the original
revision before grafting any saved intervals.

A request for a Lisp string without a post-read callback builds the string
directly from staged bytes and applies zero-based property ranges. A
post-read callback still receives an editable buffer. Elisp and Scheme
callers need no argument changes. A variable watcher should no longer
expect a scratch buffer or a binding of `inhibit-modification-hooks` for
a plain string result. Use the destination's after-change hook to observe
a completed insertion. Large general conversions still need private
space proportional to the output.

The test `core-snapshot-general-decoder-output` checks the string path,
properties at a batch boundary, a single after-change notification,
collection during the callback, marker bias and undo. A differential run
matched text and property runs for 210 mixed inputs against e5e6538259e.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/decoder-eol-benchmark.el -f core-decoder-splice-benchmark -f core-decoder-eol-benchmark -f core-charset-eol-benchmark
```

The first fixture inserts translated text in the middle of a 4 MiB
document while retaining its snapshot. The other fixtures decode strings.
The macOS Terminal measurements below use the median across three
alternating process pairs in milliseconds. Each insertion process uses
seven samples per codec and each string process uses five.

| Input | e5e6538259e | Single publication |
| --- | ---: | ---: |
| Insert UTF-8 LF | 1.211 | 1.196 |
| Insert UTF-16LE LF | 1.535 | 1.489 |
| Insert Shift-JIS LF | 1.868 | 1.824 |
| Insert ISO-2022-JP LF | 2.378 | 2.341 |
| String UTF-8 CRLF | 2.459 | 2.458 |
| String UTF-16LE CRLF | 2.651 | 2.577 |
| String Shift-JIS CRLF | 1.237 | 1.259 |
| String Big5 CRLF | 1.231 | 1.265 |
| String Latin-1 CRLF | 0.885 | 0.909 |

Differences are small, including regressions of up to 3% for the charset
strings. The main change is isolation of writes during conversion.

### Native UTF-8 and SQLite ownership

The module and GTK input adapters use the Rope scalar validator to count
characters before allocating a Lisp string.  Both module size queries and
copies validate their source, which can change between calls.  The GTK
adapter retains its unibyte fallback.  The permissive display path can
still represent raw octets and extended Emacs characters.  No adapter
requests a writable gap from the deleted UTF-8 converters.

Module callers must decode legacy encodings with `decode-coding-string`
before passing text to `copy_string_contents`.  Invalid unibyte UTF-8 now
raises `wrong-type-argument`.  Use `make_unibyte_string` for binary input.
Replace the optional test primitives `internal-encode-string-utf-8` and
`internal-decode-string-utf-8` with `encode-coding-string` and
`decode-coding-string` using `utf-8-unix`, or use the corresponding
coding-region operations for buffers.  Scheme service offsets are unchanged.

SQLite takes its own copy of text and blob bindings at bind time.  Normal
UTF-8 needs no temporary Lisp copy.  Escaped raw bytes are converted back
to octets first.  For opaque blobs set the unibyte string's `coding-system`
property to `binary`.  The ownership regression changes both source strings
and collects garbage before stepping the statement.  On c46188e34e4 the
query returned the modified text and blob.  The new test expects both
originals, including the embedded zero.

Run `make -C out/elisp-terminal/editor/test check-module-roots` to build the
fixture, then run each Terminal binary with
`-Q --batch -l test/core/utf8-boundary-benchmark.el -f core-utf8-boundary-benchmark`.
On arm64 macOS, medians of three alternating runs with seven samples per
run in milliseconds for 1 MiB inputs were

| Operation | c46188e34e4 | Shared validator and owned bindings |
| --- | ---: | ---: |
| Module round trip, ASCII | 0.661 | 0.346 |
| Module round trip, repeated 界😀x | 1.809 | 0.872 |
| SQLite byte length, ASCII | 0.003 | 0.015 |
| SQLite byte length, repeated 界😀x | 0.312 | 0.049 |

The ASCII SQLite case pays for the mandatory copy.  These are in-memory
measurements.  GTK input still needs live Linux testing.  This removes
the legacy converter's insertion path while the editor still maintains
a gap mirror for other readers and writers.

### Independent file decoder input

The file reader owns raw bytes from the first read through coding
detection. Regular files use the size estimate as a hint. Short reads,
growth and nonregular streams use the same bounded read loop. A quit
on a stream retains its prefix. The input allocation has an unwind
record and can grow without moving the document. On macOS and Linux,
allocations of at least 1 MiB use private anonymous mappings. Validated
UTF-8 can transfer the mapping directly, including an offset for a BOM
or normalized CRLF. The separate streaming Unicode path still builds
leaves directly. A rejected UTF-8 candidate leaves input intact.

A Lisp coding probe on an empty destination can still inspect, edit
and narrow a temporary unibyte sample. On macOS the sample can share
complete mapping pages until a write. Capture probe edits before
discarding the sample, including same-length changes. Unwinding no
longer moves the gap to recover contiguous input. A file has a fixed
extent when detection starts. Only process input may defer selection
for a split UTF-8 signature.

General conversion writes privately and commits directly to the target,
including charset and composition intervals. The previous intermediate
conversion buffer, negative source offsets and tail insertion API have
been removed. The decoder checks the destination, point and text revision
across callbacks. A watcher moving point during the final mark update
or editing during decoder binding now aborts publication. Lisp code
should use before-change or post-read hooks for intentional edits.
Watchers of `inhibit-modification-hooks` can see the actual target.
The ordinary file APIs and Scheme service offsets are unchanged.

Load `test/core/transaction-benchmark.el` in Terminal batch mode. These
are arm64 macOS medians of three alternating process medians against
1c91116c59c, with seven samples for empty targets and five for insertions.

| Call | Before ms | After ms |
|---|---:|---:|
| `(core-benchmark-decoder-input 4096)` | 1.212 | 1.248 |
| `(core-benchmark-decoder-input 4096 t)` | 11.851 | 11.458 |
| `(core-benchmark-probe-read 4096)` | 1.207 | 1.261 |
| `(core-benchmark-file-decode 4 'device)` | 0.170 | 0.168 |
| `(core-benchmark-file-decode 4 nil 'japanese-shift-jis)` | 0.042 | 0.046 |

Both insertion benchmarks recorded zero destination materializations.
The probe and direct UTF-8 samples slowed slightly. Peak space can
still include a whole input, an editable probe or converted output.
Bounded streaming conversion and reducing peak private output
allocation remain open issues. The change does not roll back arbitrary
Lisp side effects.

#### Earlier ownership measurements

Load `test/core/transaction-benchmark.el` in Terminal batch mode.
These ARM64 macOS times are medians of three process medians against
a9be2925f56. Each switch uses five trials and each file uses seven.
The file fixture uses a custom UTF-8 coding system with an identity
post-read hook. The optional `t` forces general conversion.

| Call | Before ms | After ms |
|---|---:|---:|
| `(core-benchmark-unindexed-switch 65536)` | 22.230 | 1.575 |
| `(core-benchmark-decoder-input 64)` | 0.176 | 0.041 |
| `(core-benchmark-decoder-input 4096)` | 9.796 | 1.215 |
| `(core-benchmark-decoder-input 64 t)` | 0.178 | 0.181 |
| `(core-benchmark-decoder-input 4096 t)` | 9.918 | 10.362 |

The forced 4 MiB case slowed by about 4.5%. Direct publication avoids
that cost for eligible UTF-8. The measurements above predate the removal of initial gap staging.

### Reclaiming space after deletion

Direct splices remove the reservation immediately. For remaining
large layouts, GC checks the base buffer once for all indirect views.
With a current full Unicode root, it can drop the allocation entirely.
Point, markers and the modification tick stay unchanged. A surviving
raw allocation keeps its split position.

Excess capacity must be at least 512 KiB and at least half the remaining
byte length. The default target is 10% of the end byte position clamped
to 20 through 2000 bytes. For raw documents of at least 2 MiB it is
10% of remaining text bytes capped at 1 MiB to allow repeated writes.
The threshold applies after reserving this space. GC moves the suffix
and terminator once, then releases trailing mapped pages or attempts to
shrink the malloc allocation. If realloc fails, the old allocation
still contains the complete text with a smaller logical gap.

The base buffer owns the layout. No operation temporarily changes
`current_buffer` to resize another buffer. A growing raw allocation
moves the suffix once, keeping both document lengths valid. Binary
split movement checks for quit between 1 MiB chunks. Raw multibyte
moves finish at a known scalar boundary before checking for quit, so
an exceptionally long unindexed move can delay cancellation.

Run the Terminal editor with `-Q --batch -l test/core/buffer-load-benchmark.el`
and `--eval '(core-benchmark-binary-compact 100)'`, substituting 16
for the smaller run. The benchmark deletes the middle three quarters,
forces GC and inserts 1 MiB at the split. Each figure is the median
of three process medians over five trials per process on macOS arm64,
alternating `92346d0d6c0` and the new build. Spare bytes describe the
logical reservation after GC, not process RSS.

| Original MiB | Spare bytes before / after | GC ms before / after | Insert ms before / after |
| ---: | ---: | ---: | ---: |
| 16 | 12,584,910 / 419,430 | 2.837 / 2.979 | 0.048 / 0.227 |
| 100 | 78,834,270 / 1,048,576 | 3.036 / 3.888 | 0.053 / 0.044 |

The smaller buffer must grow again for the 1 MiB insert. Retaining
only 2000 bytes in the larger one also forced growth, costing 1.582 ms
in a separate run. Moving the suffix during GC can still take time
proportional to the remaining text. Indexed Unicode splices do not
perform this raw compaction.

The following historical comparison predates logical split movement.
It used page-aligned suffix restoration on macOS.

Run `(core-benchmark-buffer-load $mib nil 'compact)` with the direct
UTF-8 benchmark. It holds the original snapshot, deletes the middle
three quarters, forces one GC, samples process RSS and undoes the edit.
The macOS Terminal table compares 4591d0cc093 with this change. Values
are medians over three visits per process, one process per build and
size. RSS is sampled **after GC and before undo**. It includes shared
mappings, retained versions and allocator caches. It does not measure
peak memory or unique physical pages.

| MiB | RSS MiB (old / new) | GC ms (old / new) | Undo ms (old / new) |
| ---: | ---: | ---: | ---: |
| 1 | 27.4 / 27.5 | 3.004 / 2.836 | 0.044 / 0.026 |
| 16 | 62.8 / 45.9 | 2.826 / 2.862 | 0.056 / 0.039 |
| 100 | 248.3 / 160.0 | 3.288 / 3.270 | 0.395 / 0.216 |
| 500 | 1140.7 / 702.3 | 3.225 / 4.355 | 1.511 / 0.913 |

At 500 MiB the gap fell from 393,232,384 bytes to 16,384 bytes.
GC took an extra 1.13 ms. In a separate 500 MiB growth benchmark the
96 KiB midpoint paste took 2.324 / 2.352 ms. In the Linux ARM64 guest
the new 100 MiB compaction run retained a 2000-byte gap and measured
166.1 MiB RSS, 6.477 ms GC and 11.145 ms undo. Undo can require
reallocating space immediately after GC.

## Baseline

Run `cmake --preset core` and `cmake --build --preset core --target benchmark-buffer`
on Unix. Each process creates a temporary file of 64-byte rows containing
an emoji, a CJK character, ASCII and LF. Load timing includes mapping,
validation, copying into indexed leaves and closing the file. Input
creation is excluded. The file was just written, so its data can be
cached. Peak process RSS includes the mapped input during capture.

The table gives medians of three macOS Release runs per size. Each run
averaged 100,000 snapshot acquisitions and 100 single-character insertions
at distributed positions, each followed by undo. Undo times cover root
restoration while the edited snapshot is still held. The two peak columns
compare allocating the control block with each leaf and separately.
Both runs used the new API.

| MiB | Load ms | Snapshot ns | Insert µs | Undo µs | Peak before MiB | Peak after MiB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 0.98 | 3.35 | 24.21 | 0.030 | 4.5 | 4.0 |
| 16 | 13.91 | 3.55 | 26.43 | 0.029 | 42.3 | 34.3 |
| 100 | 80.05 | 3.24 | 24.59 | 0.021 | 253.8 | 203.8 |
| 500 | 383.92 | 3.10 | 29.31 | 0.020 | 1260.9 | 1010.4 |

Mean copied payload per insertion was 32,443 bytes at each size. The
measurements exclude editor hooks, markers, redisplay and filesystem
publication. Allocation size classes and RSS accounting vary by host.

A separate ARM64 Alpine Linux guest run with GCC 14.2 completed all four
sizes. Its 500 MiB case took 902 ms to load and averaged 62 µs per insert
with 1,081 MiB peak RSS. Guest scheduling and filesystem caching differ
from the macOS runs.

## Marker measurements

Three further macOS Release runs with marker support enabled and no live
markers gave these medians under the same protocol. Copied payload stayed
at 32,443 bytes per insert. Undo now also discards the inverse edit log.

| MiB | Load ms | Snapshot ns | Insert µs | Undo µs | Peak MiB |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 1.01 | 3.45 | 24.72 | 0.040 | 4.0 |
| 16 | 13.04 | 3.44 | 24.56 | 0.041 | 34.3 |
| 100 | 83.27 | 3.44 | 26.48 | 0.037 | 203.8 |
| 500 | 392.46 | 3.19 | 28.97 | 0.036 | 1010.4 |

After building the benchmark, run `out/core/buffer_bench 16 10000` to
retain 10,000 evenly spaced AFTER markers. At 100, 1,000 and 10,000
markers, median insert/undo times in µs were 24.56/0.226, 29.08/2.140
and 53.13/23.307. Scanning for collapsed positions even on pure inserts
had cost 76.76 µs per insert at 10,000 markers. These are core timings.
### Shared marker chain

On macOS arm64 Terminal, `(core-benchmark-marker-detach count)` in
`test/core/transaction-benchmark.el` detaches markers in creation order.
This exercises the old chain's worst case. Times are medians over five
fresh buffers, excluding creation and verification.

| Markers | 4c4f0f35b3d ms | Shared chain ms |
| ---: | ---: | ---: |
| 100 | 0.019 | 0.015 |
| 1,000 | 0.535 | 0.145 |
| 10,000 | 52.601 | 1.422 |

Each node now stores a predecessor pointer, making arbitrary removal
constant time. In a separate 16 MiB Release comparison with 10,000
live markers, standalone insert/undo fell from 41.85/26.092 µs to
31.01/20.150 µs (three process medians). Without markers the same
measurements were 9.95/0.032 µs and 10.03/0.034 µs. These figures
exclude editor hooks. Edits still walk the chain.

### Writing view transaction cost

On macOS arm64 Terminal, `core-benchmark-transactions` compared
`ca3c343f036` with shared writing view updates. Median times across
six samples in two processes per build were 0.281 and 0.283 ms for
100 alternating replacements in a 16 MiB buffer. A detached 16 MiB
insertion into a preallocated gap took 0.259 and 0.257 ms. These
measurements include undo recording and show little timing difference.
They exclude file loading and redisplay.

## Chez reads from private branches

The v2 pipe uses the same detached snapshot, character offsets and
revision checks as local Elisp peers. The editor handles UTF-16 queries
against the requested version. A move or edit makes earlier views stale.
The Scheme client keeps the sequence counter in the connection closure,
checks reply order and limits both directions to 65536 bytes per frame.
Incoming strings use a JSON decoder with UTF-8 validation. The child
receives only the requested text. The host verifies the source again
before preparing a review. Slots have independent review lifetimes.

Elisp and v2 share `cf-emacs-peer--query`. All reads check the branch
revision. Reads from source, file, process output and line prefixes share
8192 characters per round. Each slot captures only its host-supplied
resources. Window geometry stays fixed. Edits project window start
with left affinity and point with right affinity. Moving the virtual
cursor leaves both alone. A process contributes status and an optional
detached output root. The file reader freezes verified blocks without
visiting a buffer. Closing a peer drops its references to these captures.

Auxiliary data describes one observation. It can go stale independently
of the source. Review and commit validate the source only. There is no
live process stream, automatic disk write or cross-resource transaction.
See EVOLUTION.md for grants and migration.

From the checkout with Chez on PATH, run

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-chez-peer '(0 16 100))"
```

Each trial trims two spaces on a single line of supplementary Han text
ending in 末 and LF. The zero case has only 末, two spaces and LF. The
benchmark checks the preview suffix, length and deferred source. Median
milliseconds of five alternating trials on macOS arm64 Terminal with
Chez 10.4.1 include process startup, transfer and review creation.

| Han prefix MiB | Whole line via trim.ss | Tail via trim-cursor.ss |
| ---: | ---: | ---: |
| 0 | 26.953 | 31.484 |
| 16 | 59.299 | 29.962 |
| 100 | 243.869 | 32.805 |

Short lines pay extra for protocol setup and round trips. These long
lines need one suffix read. A line consisting entirely of spaces still
requires reading the full line across many rounds. The scripts differ
on embedded CR. The peer follows LF line boundaries, while the streaming
whitespace checker also treats a standalone CR as a break.

## Fixed-width writes outside the Unicode index

Case conversion no longer includes the private layout header. The
unindexed path prepares storage before invalidating the original tick,
reads scalars through the logical reader and sends same-width changes
to `overwrite_unindexed_bytes`. The storage layer splits a write at the
physical boundary. Resizing still uses the ordinary mapped splice.
Single-scalar translation uses the same fixed-width writer.

Binary conversions process 1 KiB at a time. At 2048 bytes and above,
the current buffer's case and syntax tables supply the transitions
for each byte and incoming word state. Word state follows the text
across blocks. This workspace excludes undo and any buffer-access
hooks, which can still request the entire selection.

Run the same probe on the Terminal build at dec6c8b3c06 and the rebuilt
editor with the new benchmark file.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  -f core-benchmark-unibyte-case
```

Nine trials per operation on a split 4 MiB unibyte buffer containing
ASCII, NUL and byte 255 gave median times in milliseconds of 37.008
to 2.410 for uppercasing, 27.927 to 2.450 for lowercasing and 29.965
to 16.539 for capitalization. These figures exclude undo and buffer
construction. Unicode buffers continue to use the indexed mapper.
Elisp and Scheme interfaces are unchanged.

## Logical editing and private storage

The editor
resolves versions, restrictions and change history before asking the
storage layer for an initial capture. A capture borrows up to two
read-only runs. A complete capture can adopt a private mapping.
Publication installs the owner, resets the change journal and releases
the raw view when the root covers the document. The private mixed root
still preserves the prior strict Unicode baseline.

For unindexed substitutions the writer resolves each physical run once.
For unindexed transpositions it prepares storage before modifying
properties. Matching byte and character extents can leave the split
in the middle. Otherwise the split moves outside the operation first.
A trailing empty region exactly at that boundary must use the address
just before the reserved bytes. The C++ exchange swaps equal ends and
rotates the residual range using at most 4096 bytes of scratch, including
for a multi-megabyte selection. Block cycles handle large common strides.
Undo, property handling and marker updates remain in the editor.
Rope transposition still shares unchanged leaves.

Run the following with Terminal builds from 237647e2149 and this revision
using the same benchmark file. Repeat in reverse order.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  -f core-benchmark-unindexed-transpose -f core-benchmark-unindexed-fill \
  --eval '(core-benchmark-raw-capture 64)'
```

Each transposition row shows the two seven-trial medians in milliseconds.
Sizes are the first range, intervening text and second range in MiB.
Each trial compares every output byte after timing.

| Range sizes | Previous | Bounded scratch |
| --- | --- | --- |
| 1 / 32 / 1 | 0.387, 0.412 | 0.105, 0.098 |
| 8 / 16 / 8 | 1.266, 1.374 | 0.784, 0.723 |
| 3 / 16 / 13 | 1.360, 1.340 | 1.787, 1.764 |
| 13 / 16 / 3 | 2.373, 2.532 | 2.088, 1.960 |

The 3 / 16 / 13 case costs about 0.43 ms more and removes a 13 MiB
temporary allocation. Rotation still moves the middle of unequal runs.
The 4 MiB binary fill took 15.301 and 15.510 ms before, 9.231 and
9.145 ms after, over nine trials per run. Initial 64 MiB mapped captures
copied zero payload bytes in both versions. Three-trial medians were
20.650 and 20.622 ms before, 21.088 and 20.569 ms after. Initial indexing
still scales with input size.

## Publishing a logical splice

`insdel.c` passes the original character and byte bounds and the new
character and byte counts in a `buffer_splice`. A complete indexed
successor publishes its root directly. For binary and unindexed
text, storage reserves capacity while the old offsets are valid.
Replacement writers stage bytes after undo recording. Publication
applies the net size change once. The editor retains responsibility
for modification hooks, intervals, marker affinity, undo and revision
accounting. Only `buffer.c` includes the private layout header. Its
address and capacity helpers now have internal linkage.

For a shared source and destination the two physical input runs are
resolved after reservation. On a rightward move, consume the right
run first. Otherwise consume the left run first. Each move permits
overlap. The operation still saves text properties separately, and
undo can retain deleted text. No input-sized Lisp string is needed
for the source. Public Elisp and Scheme interfaces are unchanged.

Use the same benchmark file with Terminal builds from 10f153b4620
and this revision.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-indexed-local-splices 7)' \
  --eval '(core-benchmark-indexed-local-splices 10)' \
  --eval '(core-benchmark-overlapping-replacement 32)'
```

Seven-trial medians for a 32 MiB binary replacement within one buffer
went from 2.031 to 1.542 ms moving left and from 2.222 to 1.751 ms
moving right. The string character counter fell from 33,554,432 to
zero in both directions. The probe checks the full output after timing.

The Unicode probe doubles a shared 1 MiB block, retains the original
snapshot and makes 21 midpoint insert, replace and delete cycles with
undo enabled. Both 128 MiB and 1 GiB versions stayed deferred with
at most 47 new payload bytes per root in both builds. The 1 GiB P95
was 3.713 and 3.651 ms with two collections each. This probe measures
logical document size and does not model a cold file read or count
index allocations in the payload statistic.

### Repeated interior edits

In `9f8aad46005` a short edit that fit in one small interior leaf of a
multi-page directory could keep the directory and replace one entry. The first
change to the leaf's dimensions builds summaries of both sides.
Later versions share those summaries and hold one replacement leaf,
without a chain of previous handles. The delta is always relative to
the sealed directory. Byte and scalar lookups map suffix positions
back to that directory before binary search. The UTF-16 and LF searches
adjust page origins. Copies, leaf views and line starts apply the same
shift within a page and across later pages.

This path packs at most 1024 bytes, including unchanged text in that
leaf. Emptying the leaf, crossing its bounds, changing escape membership
or moving to another leaf can rebuild the directory. The first split
of a large leaf and the first summary scan still depend on the number
of pages. The general splice, EOF append and joined transaction paths
remain available.

Repeat the two indexed probes above in ABBA order using d9a2fc4f134
and the rebuilt Terminal executable. Each sample times insertion,
replacement, deletion and the corresponding snapshot captures with
undo enabled. Times below are milliseconds for 21 samples per run.

| Shared document | Previous P50 | New P50 | Previous P95 | New P95 |
| --- | --- | --- | --- | --- |
| 128 MiB | 0.012, 0.012 | 0.002, 0.002 | 0.026, 0.027 | 0.006, 0.010 |
| 1 GiB | 0.056, 0.051 | 0.002, 0.002 | 3.933, 3.786 | 0.003, 0.003 |

Each 1 GiB run went from two collections to zero. Payload allocation
still peaked at 47 bytes per version. P95 excludes the slowest cycle,
which can include the initial split. These measurements cover repeated
edits at the same position in batch mode and exclude redisplay. No
Elisp or Scheme migration is needed.

### Alternating interior edits

A version now shares the sealed directory across up to eight modified
leaf slots. Its sorted array holds the replacement entries and shared
summaries of the intervening text. Each entry owns the summary to its
left and the last one supplies the suffix. Adding a slot splits a gap.
Once those summaries exist, revisiting a slot only copies the bounded
array and combines its line summaries. No older version is needed.
Saved undo identities include the override array as well as the directory.

All replacement origins refer to the sealed text. Byte and scalar
searches undo earlier shifts in slot order before binary search.
Line and UTF-16 queries translate page origins and inspect at most
one page of leaves. Whole-page reuse excludes every overridden slot.
Short insertions inside a large leaf can keep one preceding scalar
with the inserted text. Deleting the insertion leaves that scalar
available for the next edit at the same position.

Run the same driver with Terminal from `6d55d0f3e59` and this build in
ABBA order. Each probe cycles through roughly evenly spaced positions
in a shared 1 GiB Unicode document. It checks retained snapshots and
deferred storage. Timing includes 21 insert, replace and delete cycles
with undo and snapshot capture. Moving point and redisplay are excluded.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(dolist (n (quote (1 2 4 8))) (core-benchmark-indexed-local-splices 10 n))'
```

| Positions | Previous P95 ms | New P95 ms | Previous / new GC per run |
| ---: | ---: | ---: | ---: |
| 1 | 0.005, 0.004 | 0.004, 0.005 | 0 / 0 |
| 2 | 3.327, 3.230 | 0.021, 0.024 | 2 / 0 |
| 4 | 3.292, 3.140 | 0.019, 0.017 | 2 / 0 |
| 8 | 3.257, 3.145 | 0.022, 0.023 | 2 / 0 |

The extra scalar increased peak copied payload from 7 to 11 bytes
in the alternating runs. The midpoint case stayed at 47 bytes. The
first split and initial gap scan can still scale with directory size.
A ninth distinct slot, edits across leaf boundaries and changes to
byte escape membership can still repack pages. The cap bounds both
lookup work and the metadata copied on each edit. Elisp and Scheme
callers require no changes.

The native differential test covers nine sites, mixed-width scalars,
line ranges and folding the overrides back into ordinary pages. Two
concurrent branches edit the same pair of slots in opposite orders.
The editor test checks markers, overlays, undo and retained snapshots
inside a narrowed buffer.

## Undo of short deletions

For a deletion below 32 KiB with undo enabled, the editor still stores
the removed string and its properties. The remaining Rope also records
weak references to the two indexes using the same replay record as a
typing group. Reinsert at the original offset with identical character
count, byte length and contents to reuse the original index. A matching
redo can reuse the shortened index. Neither record owns the text.
Expired indexes, a divergent insertion, joined indexes and replacement
of the entire buffer can use ordinary splice construction. The editor
continues to run modification hooks and update markers, properties,
restrictions and revision counters. No Elisp or Scheme changes are needed.

Run the updated driver on Terminal at `c82850888a7` and with this change.
Each process measures 101 positions with both snapshots retained, GC
deferred and point movement outside the timed section. Values are the
median of three process medians in microseconds on macOS arm64. The
clock rounds short samples to microseconds.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(dolist (n (quote (1 4096 24000))) (core-benchmark-deletion-history 32 n))'
```

| Characters removed | Previous delete / undo / redo | Current delete / undo / redo |
| ---: | ---: | ---: |
| 1 | 6 / 2 / 1 | 6 / 1 / 1 |
| 4096 | 6 / 3 / 1 | 6 / 1 / 1 |
| 24000 | 8 / 7 / 2 | 8 / 1 / 2 |

The string copy on deletion and byte comparison on undo remain linear
in the removed range. Each eligible deletion adds two small metadata
allocations. The native test checks page sharing in both directions,
same-length divergent bytes and loss of the original root. The editor
test exercises a narrowed deletion with text properties and a marker.

## Transaction undo by splice

Each native snapshot replacement with two nonempty sides now records
one inverse splice using the same primitive as an expanding case map.
Undo and redo each publish the replacement once. Previously hooks saw
both the restored text and its outgoing replacement before the second
operation removed the latter. Pure insertions record only the inserted
range. Pure deletions record the old text with marker adjustments,
including markers inside the deleted range. Clearing properties inherited
by newly inserted text belongs to the splice. Recording this cleanup
separately exposed transient formatting to hooks and could leave explicit
nil properties on redo. Independent property edits still record undo.

Selective undo maps both copies of the range in the apply entry and
requires a whole replacement. See EVOLUTION.md for the Elisp record
change. Tests exercise restricted mixed operations, exact hook snapshots,
marker restoration, property round trips, partial selections, GC and
rollback. A multi-range transaction still publishes one inverse per
range to preserve these observation points.

Run on Terminal at `97d7692387a` and the updated build with the same driver
on macOS arm64. Eight adjacent replacements retain eight detached slices
and zero string bytes in both builds. Three trials in milliseconds follow.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-batch-undo 100)'
```

| 100 MiB | Previous | Current |
| --- | --- | --- |
| Commit | 0.039, 0.027, 0.030 | 0.037, 0.017, 0.019 |
| Undo | 0.041, 0.035, 0.033 | 0.020, 0.015, 0.020 |

## Restoring retained transaction versions

For a full indexed Unicode document, including a narrowed view of one,
`emacs_rope_transaction` builds the same bounded result as the standalone
writer. A batch with at least two effective edits shares a table of
deltas and weak index identities for the two endpoints. Each published
version carries its own immutable count of undone edits. A count of zero
selects the result and a count equal to the table length selects the
original. Both endpoints reuse the complete directory and overrides
through a fresh handle so old Lisp snapshots keep their own revisions.

For intermediate count K, join the original prefix before edit K to
the result suffix starting at the output offset of K (zero-based).
This also works for adjacent edits and unchanged gaps. Each intermediate
owns its two component indexes. A reader retaining that intermediate
can outlive the editor. Undo and redo use the same joins as the original
descending commit. The table stores clipped mixed-text checkpoints for
at most 1024 edits per batch. Larger batches recompute them. The cache
holds no text. Uniform single-line clips already share their checkpoints
directly. Rebuilding mixed edges on every step took 0.329–0.355 ms for
the 64-position undo below and prompted the bounded cache.

Check source state, direction, range and lengths before replay. Compare
string bytes at the expected endpoint. Immutable undo fragments carry
the identity of their batch, side and edit to avoid reading large ranges
again. A substituted string, unrelated fragment, missing endpoint or
unmatched step falls back to normal splice construction. Detached edits,
private mixed roots and transactions starting on a joined index retain
the ordinary bounded writer. Elisp and Scheme require no changes.

Use the updated driver with Terminal at `2a3f3f4d655` and with this change
on macOS arm64. Three processes per build ran the following command.
The eight adjacent replacements retained eight slices and zero string
bytes. Their times are medians across nine trials. The distributed test
keeps both versions live and reports the median of 31 cycles per process.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-batch-undo 100) (core-benchmark-retained-history 100 64))'
```

| 100 MiB, milliseconds | Previous | Current |
| --- | --- | --- |
| Eight adjacent, commit | 0.029 | 0.033 |
| Eight adjacent, undo | 0.020 | 0.010 |
| Distributed, undo | 0.175, 0.176, 0.180 | 0.138, 0.138, 0.138 |
| Distributed, redo | 0.178, 0.174, 0.175 | 0.154, 0.154, 0.153 |

The table adds commit work and O(edit count) metadata. Concurrent readers
exercise rewritten pages and swapped fragments. Editor tests retain the
intermediates across forced collections and replace an inverse string
with a different scalar of equal width.

## Dispatching replacement history at d373c3ef977

`primitive-undo` hands a consecutive run of native replacement entries
to `internal--undo-replacements`. One pair of boundary markers covers
the run and detaches on unwind. Before each splice the reader validates
the declared change in length and the accessible range. Afterward it
checks the buffer and actual marker positions. Hooks can run and collect
between entries. The reader roots the popped tail before invoking them
and returns that tail if the hook severs the old list.

Stop at a boundary, a different kind of entry or a redefinition of the
single replacement function. Lisp retains control of custom apply
functions, selective undo, branch selection and change group rollback.
The record format and Elisp and Scheme APIs are unchanged. Each range
still has its own notification and publication. Tests count native calls
in both directions, redefine the function in a hook, collect after
truncation and roll back a bad second range or length delta.

To isolate dispatch costs, run the old and new bytecode in one updated
Terminal process on macOS arm64. Each sample is the median of 31 cycles
over 64 replacements in 100 MiB with both versions retained.

```sh
prior=$(mktemp)
{
  echo ';;; -*- lexical-binding: t; -*-'
  git show 337ad6884b9:lisp/simple.el | sed -n '/^(defun primitive-undo /,/^;; Deep copy/p'
} > "$prior"
PRIOR="$prior" out/elisp-terminal/editor/src/emacs -Q --batch \
  -l test/core/transaction-benchmark.el --eval '
  (let ((current (symbol-function (quote primitive-undo))))
    (load (getenv "PRIOR") nil t t)
    (let ((prior (byte-compile (symbol-function (quote primitive-undo)))))
      (dolist (fn (list prior current current prior prior current current prior))
        (fset (quote primitive-undo) fn)
        (princ (if (eq fn current) "current " "prior "))
        (core-benchmark-retained-history 100 64))))'
```

| Milliseconds | Previous | Native run |
| --- | --- | --- |
| Undo | 0.136, 0.126, 0.131, 0.127 | 0.117, 0.121, 0.120, 0.117 |
| Redo | 0.153, 0.141, 0.145, 0.141 | 0.133, 0.134, 0.131, 0.135 |

Separate process runs overlapped (undo 0.122–0.130 versus 0.126–0.132 ms).
The reliable structural change is one native call and two temporary
markers per run instead of per replacement.

## Mixed undo and redo

The editor now consumes a consecutive run of inserted ranges, deleted
strings or detached fragments, their marker adjustments and replacement
records in one native call. Point and property records, undo boundaries,
custom calls and advised replacements return control to Lisp. Keep the
signed insertion position to restore point on the correct side of the
text. Reject point-motion hooks that invalidate that position or change
the target document. See EVOLUTION.md for the private Elisp helper change.

The reader collects only markers at the insertion point in views of the
same text and keeps each original view rooted across callbacks. Recheck
the view before applying its saved adjustment. Detach temporary validation
markers before a deletion can add them to history. Each splice retains
the normal modification hooks and revision checks. A narrowed transaction
with a styled 36,000-byte deletion checks both marker biases across two
views, forces collections and counts one call each for undo and redo.
Sixty deterministic mixed Unicode batches compare the editor and both
retained snapshots with an independent string model.

Run the updated driver in three Terminal processes per build on macOS
arm64. Each measures 31 cycles on 100 MiB. Mixed batches repeat one
replacement, one insertion and one deletion. The timings overlap.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(progn (core-benchmark-retained-history 100 96 t) (core-benchmark-retained-history 100 96))'
```

| Median milliseconds | d373c3ef977 | Mixed dispatcher |
| --- | --- | --- |
| Mixed undo | 0.162, 0.184, 0.167 | 0.164, 0.167, 0.166 |
| Mixed redo | 0.175, 0.198, 0.177 | 0.178, 0.177, 0.176 |
| Replacement undo | 0.166, 0.167, 0.172 | 0.165, 0.165, 0.165 |
| Replacement redo | 0.189, 0.191, 0.196 | 0.189, 0.188, 0.185 |

## Persistent page directory

The previous directory assigned an absolute origin to every page.
Splitting a leaf near the beginning could therefore rebuild thousands
of directory entries. Sealed pages now hold at most 32 leaf entries with
relative ends. An immutable AVL tree over these pages aggregates bytes,
characters, UTF-16 units, line statistics, escaped octets and slot counts.
Descent accumulates skipped left subtrees to recover the requested page's
origins. Lookups take logarithmic tree depth plus bounded page work.
Sequential copies visit successor pages in order after the first seek.

Retention passes through a fully covered, unchanged subtree by reference.
Partial pages and pages containing overrides are repacked. The builder
collects those pieces in document order, then concatenates by height and
copies rotation paths. Reserve hints are capped at 32 subtree references.
Initial indexing and large edit scripts can grow that temporary vector.
The ninth distinct cursor still folds the bounded override array, but
the fold can now reuse entire subtrees. Gap summaries for a new cursor
also consume subtree totals. Old snapshots and concurrent branches keep
their own root identities. No Elisp or Scheme migration is needed.

Use the same updated benchmark source with Core at `fa61b0f6ba1` and
this build, in ABBA order on macOS arm64. Each process inserts a newline
and two mixed-width scalars at 201 positions, starting from the same
original root each time. The document repeats one MiB of ASCII backing
storage. This isolates a fresh split from file loading and repeated
cursor edits. Allocation is the builder's charge per version, including
index work, not RSS. Times exclude destruction of the edited version.

```sh
cmake --build out/core --target buffer_bench
for size in 128 1024 8192 16384; do out/core/buffer_bench "$size" split; done
out/core/buffer_bench 16 index
```

| Logical MiB | Previous P95 µs | AVL P95 µs | Previous / AVL median bytes |
| ---: | ---: | ---: | ---: |
| 128 | 4.334, 2.250 | 4.625, 1.958 | 14457 / 6569 |
| 1024 | 18.750, 8.083 | 7.208, 2.250 | 93305 / 7865 |
| 8192 | 106.958, 64.000 | 6.250, 2.291 | 724089 / 9017 |
| 16384 | 149.625, 116.084 | 5.625, 2.584 | 1444985 / 9881 |

The 128 MiB timings overlap. A full 16 MiB mixed-code read took
0.203/0.204 ms previously and 0.212/0.208 ms with the tree. Internal
nodes add per-page metadata and pointer traversal. The split benchmark
does not measure initial indexing or interactive redisplay.

As a separate check, run `out/core/buffer_bench 1024` in the same order.
This writes one GiB of generated mixed Unicode text to a temporary file
and times constructing the standalone buffer from the mapping. Initial
construction took 229.41/234.80 ms previously and 242.69/241.77 ms with
the tree. Peak process RSS including the input mapping was 2062.1 versus
2062.3 MiB. Average transaction time over 100 positions fell from
17.80/16.34 to 8.57/8.44 µs at 43 payload bytes copied per edit.
These numbers exclude disk setup, editor hooks and redisplay.

The concurrent differential test doubles a shared one MiB seed to
four GiB. Two branches each attempt 400 random changes across 63 sites,
checking a sparse string model, coordinate conversions, line ranges,
longest lines, local copies and a per-edit allocation bound. The
unchanged seed version stays live throughout.

## UTF-8 promotion and writable views

Strict UTF-8 promotion publishes the Rope before converting point,
markers, interval boundaries and overlays. Each position uses a single
leaf lookup. An offset inside a scalar rounds forward to its end.
The marker chain remains attached throughout. The lossless decoder
subtracts escape counts to recover the input byte coordinates.
Elisp callers keep using `set-buffer-multibyte`. Neither Elisp nor
Scheme needs a coordinate or API change.

Private writable addresses now require an existing layout. Only an
explicit call to `materialize_buffer_view` can restore a discarded
layout from the Rope. Converting back to a writable binary buffer can
still require the entire byte sequence.

Run `out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el -f core-benchmark-marker-promotion`.
For 4.5 MiB of mixed UTF-8 and 32,768 markers spaced 143 bytes apart,
three fresh processes reported medians of 2.821, 2.947 and 2.897 ms
at 384076f66f4 with the same driver, then 2.512, 2.587 and 2.597 ms.
Each process timed eleven promotions and verified every marker outside
the timed section.

## Mixed text to binary

The C++ writer exports a mixed root into a binary Rope. It shares
unchanged runs of strict UTF-8 leaves and emits each escaped octet
once. The original implementation recorded zero-based output offsets
every 256 characters for point, markers, overlays and properties.
The current implementation queries the index. If undo is enabled, one bit
per output byte identifies escaped octets, even when adjacent escapes
would form valid UTF-8. The editor adds its one-based origin only
when looking up a position. Elisp and Scheme calls are unchanged.

Use the same benchmark file with both Terminal builds. Run
`-Q --batch -l test/core/transaction-benchmark.el --eval '(core-benchmark-mixed-switch 262144 t)'`
and repeat with nil. Each process times five conversions with 1,025
live markers. The undo case verifies restored text and markers outside
the timer. These are medians in ms on macOS arm64, in ABBA order
within each row.

| Undo recording | c7e68fffb3f | Combined export |
| --- | --- | --- |
| Off | 2.211, 2.774 | 1.273, 1.342 |
| On | 2.955, 2.783 | 1.387, 1.388 |

The combined export in this earlier comparison used a contiguous
binary destination. The measurements below cover its replacement.

### Sharing strict leaves during a mixed switch

The private C API `emacs_rope_storage_export_binary` now returns an
owned root and reports allocation through its final argument. Release
the root with `emacs_rope_release` or transfer it to a snapshot. The
editor publishes it with the same splice operation used by binary edits.
The position map refers to the old root until markers have moved.
The new root keeps its own references to shared pages. Dropping the
source before reading back the output is covered by `core.snapshot`.

Run the current benchmark driver on Terminal builds at `a75bf026ea7`
and this revision. The order on macOS arm64 was ABBAAB. Each cell is
the median of three process medians in milliseconds.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-sparse-switch 64)' \
  --eval '(core-benchmark-mixed-switch 131072 t)'
```

| Input | Contiguous | Rope |
| --- | ---: | ---: |
| 64 MiB ASCII with one escaped FF, seven switches | 0.936 | 0.028 |
| 131,072 mixed records with markers and undo, five switches | 0.714 | 0.778 |

All 21 sparse conversions kept the binary text in Rope storage, up
from zero. Dense input regressed by about 9% in that revision. The
editor tests check the binary root after conversion and redo across
200 randomized inputs.

### Indexed escape counts

Validation counts C0 and C1 escape heads in both scalar and NEON code.
Each 1,024-byte checkpoint gains a two-byte count. Leaves, directory
nodes and transaction seams aggregate exact counts. A position query
descends the directory and counts the remaining escapes from one
checkpoint. Subtracting this count from the internal byte position
gives the binary offset. UTF-16 output with an astral replacement
adds one code unit per escape. Both queries handle clipped leaves.

The exporter shares entire unchanged subtrees that contain no escapes.
Each mixed leaf allocates its exact output size and writes once. The
private C function `emacs_rope_storage_export_binary` no longer takes
prefix storage or its capacity. Use `emacs_rope_storage_encoded_size`
with LF and no signature for binary positions. Public Elisp and Scheme
interfaces are unchanged.

Repeat the preceding commands against `c9d8ac57508` and this revision.
For the 256 MiB row run only `(core-benchmark-sparse-switch 256)`.
Both comparisons used ABBAAB on macOS arm64. Times are medians of
three process medians in milliseconds and exclude input construction.

| Input | Temporary position table | Indexed counts |
| --- | ---: | ---: |
| 64 MiB with one escaped FF | 0.029 | 0.005 |
| 256 MiB with one escaped FF | 0.123 | 0.007 |
| 131,072 mixed records with markers and undo | 0.804 | 0.452 |

The 256 MiB switch avoids an 8 MiB scratch table on a 64-bit host.
The optional undo mask still needs one bit per output byte.
The `core.snapshot` test checks 8,192 ranges across a 2.4 MB document,
both sides of transaction seams and all offsets in a smaller example.

### Promoting mixed binary data without a position table

Both directions of `set-buffer-multibyte` use the text index. During
promotion a binary offset selects a subtree by subtracting its escape
count from its internal byte count. A search within the page and the
leaf checkpoints bounds the remaining scan to one checkpoint interval.
An offset inside a valid scalar advances to its end. Every malformed
octet consumes exactly one input byte. Transaction seams use the
binary lengths of the retained sides.

The binary decoder reuses strict leaves, including their indexes, when
the undo mask permits. An opaque leaf has only a byte length. If its
payload validates in place, the decoder attaches a new index to the
same bytes. Otherwise it decodes into new leaves and bridges up to four
bytes across input boundaries. A mask bit on any byte of a candidate
scalar prevents that scalar from being joined. These rules preserve
the distinction between adjacent escaped bytes and real Unicode.

The private C functions `emacs_rope_storage_decode_binary` and
`emacs_rope_storage_decode_view` drop the rank array and capacity.
Pass the returned root to `emacs_decode_position`. Invalid offsets
and opaque binary roots return `SIZE_MAX`. Elisp and Scheme calls
are unchanged.

Run the current driver on Terminal builds at `319654c319a` and this
revision on macOS arm64. Use the second command in a separate process.
Each row reports the median of three process medians in ms, with five
samples per process in ABBAAB build order.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-sparse-promote 16)' \
  --eval '(core-benchmark-mixed-promote 131072)'
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-sparse-promote 64)'
```

| Input | Temporary ranks | Indexed promotion |
| --- | ---: | ---: |
| 16 MiB ASCII around one FF | 34.586 | 0.409 |
| 64 MiB ASCII around one FF | 142.333 | 1.814 |
| 131,072 mixed records with markers | 2.501 | 2.206 |
| Undo demotion of those records | 2.718 | 2.476 |

The 64 MiB sample avoids about 16 MiB of temporary rank storage.
These times exclude initial buffer construction. Opaque bytes still
require validation and dense malformed input still requires rewriting.
Position queries now pay for an index lookup per marker. The tests
cover every split of a malformed 128-byte sample, all 16 forced-escape
masks across a four-leaf scalar, and reads after releasing the source.

## Shared transaction payloads

The standalone writer and the editor both call `emacs_rope_transaction`.
A batch can interleave UTF-8 strings and immutable Unicode roots.
The builder validates lengths, original coordinates, overlap and byte
budgets before constructing a successor. A full editor commit requests
weak checkpoints for observable intermediate versions. Detached branches
and the standalone writer publish only the final root. C callers pass
a parallel fragment array (or NULL) and a checkpoint flag before the
edit count. Borrowed pointers expire when the builder returns.

C++ callers pass a `TextStorage` to `Transaction::replace`. The transaction
owns a shared handle even after the donor buffer dies. In Elisp, an
existing string edit needs no change. To reuse an accessible range,
capture it while narrowed and obtain a detached replacement.

```elisp
(let ((part (cf-emacs-snapshot-fragment donor)))
  (cf-emacs-apply-edits target
                        (vector (vector 0 1 part) [1 2 "字"] (vector 2 3 part))))
```

Here donor and target are snapshots and target contains at least three
characters. The same edit vector works for branches, worker results
and edit reviews. Queued requests freeze mutable strings and retain
fragment handles. Review overviews read only the sampled ends of long
fields. The explicit detail command still renders the whole field.
No change to the external Scheme protocol is required. Native handles
stay in the editor process.

For a comparison use the same driver with both Terminal executables
and the rebuilt service Lisp on the load path. Run
`-Q --batch -l test/core/transaction-benchmark.el --eval '(core-benchmark-fragment-batch 16 nil)'`
at 5e83d0e7715 and replace nil with t for shared fragments. In ABBA
order the two string medians were 19.438 and 19.478 ms. The two shared
medians were 0.006 and 0.006 ms on macOS arm64. Each process ran seven
trials, obtaining one replacement from an existing 16 MiB snapshot,
reusing it twice and replacing the middle scalar in one transaction.
The timer excludes initial capture, verification, undo and redisplay.
The standalone test also checks that both inserted ranges point at
the same payload after destroying the donor.

### Editing while the parser retires cancelled revisions

The editor.newline suite runs 16 rounds with a JSON grammar. Each round
invalidates a pending or ready request by deleting a space and a second
request by undoing a transaction. Redo submits the version to install.
The test waits for cancelled workers to retire, runs GC every eighth
round, and checks the final node type and position against a marker in a
narrowed buffer. It also checks the old snapshot, byte coordinates,
deferred view and materialization events.

For a longer run set `EMACS_TEST_JSON_GRAMMAR` to the absolute path of
the JSON grammar library. Run from the repository root on macOS with
the Terminal build from 2891446186d and this test file.

```sh
for rounds in 128 4096; do
  /usr/bin/time -l out/elisp-terminal/editor/src/emacs -Q --batch \
    -L out/elisp-terminal/editor/service-lisp -l test/core/newline-tests.el \
    --eval "(core-treesit-edit-session $rounds 4194304)"
done
```

With 16 MiB of supplementary characters, peak RSS was 63,094,784 and
63,684,608 bytes in separate processes. Both runs passed without a
recorded materialization. The longer run took 7.18 seconds including
worker waits and 512 explicit collections. This exercises one hot
location and a single parser. Peak RSS alone cannot rule out leaks.

### Draining snapshot process fixtures

A Terminal run observed point at 3 instead of 6 after the split
raw-text-dos input. The child had exited while its output pipe could
still contain bytes. The shared test helper now tries to read before
checking liveness, including after exit. It retains the five-second
deadline and the existing point, marker, snapshot and text assertions.
The decoded process test passed 100 consecutive runs in one batch
editor. No production process API changed.

## Next boundaries

1. Version ownership, transaction construction and position publication
   are shared. The editor still advances its own tick at each observable
   splice. Keep intermediate versions visible to hooks, preserve labeled
   restrictions and check write permission in the originating view.
   Extend the single-parser session to distributed edits across buffers
   and measure retained memory after closing them.
2. Investigate the initial construction cost on varied file contents.
   Extend the binary conversion memory probe to fragmented input and Linux.
   Keep byte-preserving binary edits and narrowed views covered.
3. Keep Elisp and Chez adapters on the same character offsets and edit
   contract. The current Chez worker is external. Before switching engines,
   test startup, command dispatch, hooks, errors and object lifetime in
   addition to the existing snapshot, cancellation and undo tests.

## Byte positions in raw storage

A raw allocation holds text, one zero terminator and unused tail capacity.
Reservation can relocate the allocation while preserving the original
text for undo. Staging a growing replacement moves the suffix right,
including the terminator. With an aliased source, copy the overlapping
prefix before reading the relocated suffix. Shrinking replacements move
the suffix left at publication, after consuming the old source. Deletion
uses the same publication step. No callback can run mid-move.

An interior size change in unindexed storage costs linear time in the
remaining suffix. Ordinary indexed edits do not use this path. The
portable Rope APIs still accept disjoint input chunks from other callers.

## Raw allocation lifetime

The shared text owns a single `buffer_raw_view`. Its pointer, mapping size
and spare capacity are cleared together on release or transfer to a Rope.
A full nonempty capture drops the allocation. Partial captures preserve
inaccessible text. Empty buffers can still hold staged decoder input.

Rebuild the editor and dump together. The private diagnostic
`internal--buffer-raw-layout` returns the unrestricted end and spare
bytes. Use point or change hook positions to locate edits. A deferred
view reports zero spare bytes. Use `internal--buffer-view-deferred-p`
to distinguish it from an exact-size allocation.

Run the same benchmark script against both Terminal binaries.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-raw-capture 16)'
```

On macOS arm64, three 16 MiB captures after a midpoint edit copied zero
payload bytes. Median capture took 9.176 ms and explicit restoration
took 0.057 ms. The benchmark verifies the full restored text outside the
timed interval.

## Coordinate lookup in published versions

The directory returns the page origin with the leaf slot in one descent.
Scalar reads, leaf borrows, byte and character offsets, encoding and line
lookup reuse that origin. Joined versions clip the two boundary leaves
in source coordinates. Cursor overrides still use the sealed page's
origin and apply earlier edits once.

For leaves proven to contain only one-, three- or four-byte scalars,
integer division gives the containing character. Marker promotion rounds
up to the following boundary for an interior byte. An average width of
two bytes does not prove uniformity, so it retains the prefix search.
Elisp byte positions and substring bounds also use private indexed roots
containing escaped octets. The public Unicode snapshot still excludes
escapes. No Elisp or Scheme migration is needed.

Run both Terminal builds with the same script from this revision.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/marker-benchmark.el
```

The following times in milliseconds are medians of three process medians
on macOS ARM64, each with seven timed iterations. Run order was old, new,
new, old, old, new. Each pair converts a character position to bytes and
a byte position back to characters.

| Input | Pairs | df4fa168b93 | Single descent and width calculation |
| --- | ---: | ---: | ---: |
| 64 MiB of supplementary characters | 100000 | 74.698 | 65.722 |
| Same with one trailing escaped octet | 100000 | 85.686 | 65.427 |
| Small mixed-script Rope | 20000 | 14.785 | 15.197 |
| Small unindexed fixture | 2000 | 4.519 | 4.578 |

The large tests verify every sampled position and check that storage
stays deferred. The small mixed-script case was 2.8% slower. The large
results describe predominantly uniform leaves and do not establish a
speedup for general editing. The unindexed fixture still uses the
marker-based scan. Core snapshot readers, buffer and snapshot tests
also ran with ThreadSanitizer and separately with AddressSanitizer
plus UndefinedBehaviorSanitizer.

## Inspecting Unicode storage as bytes

When a full strict Unicode root has no raw layout, `set-buffer-multibyte`
with nil retains that root on the base buffer as a byte source. Readers
borrow a leaf or copy a range by byte offset. One byte now counts as
one character, so the old scalar index remains private. Indirect views
share the byte source. Swapping text transfers a detached reference
without keeping the original buffer alive. A dump stores the bytes.

Switching back with t before writing retains the same Rope under a
fresh snapshot. Transactions from before the switch remain stale.
The first raw writer creates a full writable layout, placing spare
space at the edit when possible. The next section describes edits
that now avoid this step. Elisp and Scheme callers need no changes.

Use the same benchmark file with Terminal editors from `737239fc411`
and `0ebf8bbcb58`. Run each memory probe in a fresh process.

```sh
editor=out/elisp-terminal/editor/src/emacs
driver=test/core/transaction-benchmark.el
"$editor" -Q --batch -l "$driver" \
  --eval "(mapc #'core-benchmark-binary-inspection '(1 16 128))"
for write in nil t; do
  /usr/bin/time -l "$editor" -Q --batch -l "$driver" \
    --eval "(core-benchmark-binary-memory $write)"
done
```

On macOS arm64 the median of seven switches to bytes, four-byte reads
across a midpoint and switches back changed as follows. Each old trial
recorded a materialization. No new trial did. New timings are near the
clock resolution. The probe excludes initial construction and display.

| Size | Old ms | New ms |
| --- | ---: | ---: |
| 1 MiB | 0.305 | 0.001 |
| 16 MiB | 7.262 | 0.001 |
| 128 MiB | 38.798 | 0.001 |

The memory probe doubles a shared one MiB seed nine times and retains
the original version. In two alternating runs per build, read-only peak
RSS was 27.7–27.9 MiB for both. With a one-byte midpoint insertion it
was 291.75 MiB before and 27.75–27.79 MiB after. The old writer moved
the suffix from an end split. The new writer restores both sides into
their final locations. Aligned runs can use Mach page copies. RSS here
does not predict costs for fragmented input or other operating systems.

## Editing binary views

After a deferred Unicode buffer switches to unibyte mode, ordinary
byte insertions, deletions, byte string replacements and copies between
binary views retain whole directory pages and borrow partial leaves.
An overlapping copy reads the original version. Positions and markers
use byte counts, including when an edit cuts through a UTF-8 scalar.
The base buffer traces the private version across GC and indirect edits.

A directory with an invalid or split scalar is marked byte-only.
Only byte lengths and byte ranges are meaningful in that directory.
No public Unicode snapshot is available in unibyte mode. On returning
to multibyte mode, a fully validated index can be reused immediately.
Otherwise the decoder walks the leaves and bridges up to four bytes
at a time. It allocates decoded output and a position map proportional
to the input size. Invalid octets survive as individual escaped bytes.
The `to` option and copies into Unicode buffers escape all high octets
directly from source leaves. Elisp and Scheme interfaces are unchanged.

For a comparison with `0ebf8bbcb58`, run this driver in both Terminal builds.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-binary-edits '(0 4 7 10))"
```

Each process doubles a shared one MiB seed, retains a snapshot and
switches to binary mode. At 21 distant positions it inserts FF 00 C1,
checks the last byte and deletes the three bytes. The table gives the
median of three alternating runs per build on macOS arm64. Timings in
milliseconds exclude construction, point movement, undo and redisplay.
The one GiB runs were collected separately during GUI testing.

| Logical size | Old P50 | New P50 | Old P95 | New P95 |
| --- | ---: | ---: | ---: | ---: |
| 1 MiB | 0.012 | 0.002 | 0.088 | 0.006 |
| 16 MiB | 0.168 | 0.003 | 0.242 | 0.005 |
| 128 MiB | 1.197 | 0.004 | 1.543 | 0.005 |
| 1 GiB | 8.451 | 0.005 | 11.355 | 0.010 |

Every old run recorded materialization. No new run did. The core
test compares every byte after 1,024 deterministic splices, then
decodes and exports the result. Editor tests cover undo, GC, self
copies, multi-leaf conversion and positions inside a split scalar.

## Fresh binary buffers and repeated appends

An empty buffer switched to unibyte mode keeps its empty root. A new
buffer created directly in unibyte mode also gets a private empty version.
Staged decoder input keeps its existing layout. Normal byte insertions
and literal file reads now build leaves directly. Bulk writes move a
leaf boundary back by at most three bytes to keep valid UTF-8 eligible
for promotion. Invalid octets still enter byte-only storage unchanged.

Small writes at EOF can claim space after the published end of an
8 KiB append block. The first claim copies a short tail into the block.
An atomic reservation gives competing branches disjoint ownership.
Only the winning branch extends the block. Other branches start a
separate leaf. Each version retains its own length and checkpoints.
The concurrent reader test appends 20,000 bytes independently on each
of two branches, checks every byte, bounds each branch to four leaves
and rechecks the shared original. One branch writes ASCII and the other
writes FF. The editor tests also read a file containing all 256 byte
values, edit across a leaf boundary, verify the saved bytes and undo.

Run the same driver with the Terminal build at `8bbd0435668` and this
revision. The figures below are medians of three alternating runs on
macOS arm64 in milliseconds.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-binary-append 20000)' \
  --eval '(core-benchmark-binary-edits 7 t)'
```

| Operation | Before | After |
| --- | ---: | ---: |
| Fresh buffer, 20,000 single-byte appends | 4.183 | 17.289 |
| Fresh buffer, ten full reads | 0.012 | 0.015 |
| Converted buffer, 20,000 single-byte appends | 73.515 | 17.042 |
| Converted buffer, ten full reads | 2.151 | 0.006 |
| Fresh 128 MiB buffer, distant edits P50 | 0.877 | 0.004 |
| Fresh 128 MiB buffer, distant edits P95 | 0.894 | 0.007 |

The fresh append loop previously used raw storage with zero collections.
The converted buffer previously created a leaf per byte and collected
20 times. Both now collect four times. Fresh sequential writes regressed
by about 0.66 microseconds per call. Measure the cost of allocating a
new version for each byte before further tuning. The distant edit probe
doubles a one MiB string of FF bytes seven times with self-insertion.
Rope versions can share the payload. Timings exclude construction.

Some encoding conversions and inserts from raw buffers can still
request writable storage. Use `core-test-use-raw-binary` to exercise
the unindexed writer.

### Interior binary typing

A literal insertion of up to 1 KiB records its end in the new binary
version. A second insertion there can promote the short leaf to an
8 KiB append block. Later writes reserve unused bytes atomically and
update the leaf entry and directory summaries. A competing writer
that loses the reservation takes the ordinary splice path. Moving
to EOF cannot extend an interior block of the same length. Each
published root retains its own suffix positions and UTF-8 checkpoints.

The tradeoff is spare space for short runs. Two consecutive one-byte
writes can reserve a full block. Scattered edits and inserts from
other versions can still fragment leaves. Elisp, Scheme and native
callers need no changes.

Build `buffer_bench` with the same driver on both revisions. Each
process inserts 20,000 single bytes at a moving cursor 17 bytes past
the midpoint, keeping the initial and latest versions. It then reads
the inserted range and both adjacent bytes 20 times. Input construction
and verification are outside the timed sections.

```sh
cmake --build --preset core --target buffer_bench
for mib in 1 100 1024; do
  out/core/buffer_bench "$mib" binary-typing
done
```

macOS arm64, three processes per build in old/new, new/old, old/new
order. The baseline is `292bd2df51c`. Times are medians. Charged bytes
sum the builders' allocation estimates across versions.

| Input | All writes, ms | One range read, µs | Cumulative charge, bytes |
| --- | ---: | ---: | ---: |
| 1 MiB | 20.738 → 1.543 | 68.358 → 0.325 | 96,573,606 → 8,364,585 |
| 100 MiB | 25.472 → 1.603 | 63.812 → 0.315 | 122,754,630 → 8,376,777 |
| 1 GiB | 29.740 → 1.519 | 61.969 → 0.340 | 136,811,990 → 8,390,249 |

At all sizes the inserted range occupied three leaves instead of
20,000. Payload copies increased from 20,000 to 20,003 bytes. A separate
1 MiB run with `/usr/bin/time -l` in the same order measured median
whole-process peak RSS of 7.02 MiB before and 4.11 MiB after. This
includes input generation. Neither measurement isolates live undo memory.

The concurrent reader test races Unicode and opaque byte insertions
from a shared interior cursor. A separate check keeps 19 versions
across two block rollovers and verifies their bytes, lines, scalar
and UTF-16 coordinates in reverse order.

## Scattered binary edits

An interior literal insertion of at most one checkpoint keeps a shared
copy of the original directory and its text validity flag. Consecutive
writes and partial backspaces at the new cursor share that same record.
Deleting the rest of the run restores the directory directly, even if
the insertion split a UTF-8 scalar. Moving the edit elsewhere discards
the record. No predecessor handle or chain of records is retained.
The extra shared pointer replaces a cursor word in each root. A live
run also retains the original directory paths touched by the insertion.

Run `out/core/buffer_bench 100 binary-backspace` and repeat with
`binary-overwrite`. Each uses 20,000 dispersed byte positions, drops
the previous handle after each edit and checks every final byte outside
the timer. The backspace case includes both insertion and deletion.
These are medians in ms from three runs each with the same driver
against 7409f10f9d9 and the new core, in ABBAAB order.

| Size | Insert and delete | Final leaves | Permanent overwrite | Final leaves |
| --- | ---: | ---: | ---: | ---: |
| 1 MiB | 79.194 → 18.554 | 20,032 → 32 | 48.810 → 46.243 | 40,031 → 40,031 |
| 100 MiB | 89.637 → 32.129 | 23,200 → 3,200 | 55.428 → 49.918 | 43,199 → 43,199 |

All cases copied 20,000 payload bytes. The 100 MiB backspace case
reduced cumulative allocation charges from 292,733,724 to 136,474,512
bytes. Permanent edits still fragment the tree. Their charges increased
from 158,445,250 to 158,565,360 bytes. These counters do not measure
RSS or retained undo memory.

## Bounded binary overwrites

For a one-byte literal replacement, strict ASCII-to-ASCII edits reuse
the scalar writer's 256-byte window. A possible scalar split still goes
through the general splice. On an opaque root a short leaf is replaced
as a unit. A hit within 1,024 bytes of either edge of a long leaf copies
that edge window so subsequent nearby edits can reuse its boundaries.
A distant hit shares both sides and copies one byte. Larger replacements
and shared Rope ranges use the existing splice.

Run `out/core/buffer_bench 1 binary-sequential` for 20,000 consecutive
overwrites starting halfway through the buffer. The dispersed cases use
`binary-overwrite` as above. The same driver was linked against
11acd7acf4b and the bounded writer in ABBAAB order. Each run checks the
entire result. Times are medians of three processes per version.

| Workload | Time (ms) | Final leaves | Cumulative allocation charges (bytes) |
| --- | ---: | ---: | ---: |
| 1 MiB sequential | 19.856 → 1.863 | 20,032 → 55 | 96,792,576 → 28,814,018 |
| 1 MiB dispersed | 45.358 → 24.398 | 40,031 → 1,238 | 154,577,920 → 103,658,812 |
| 16 MiB dispersed | 45.245 → 36.274 | 40,511 → 7,687 | 154,061,584 → 130,750,537 |
| 100 MiB dispersed | 48.530 → 46.325 | 43,199 → 41,937 | 158,565,360 → 160,021,892 |

The tradeoff is more payload copying. The sequential run copied
20,266,754 bytes instead of 20,000. At 100 MiB the dispersed timings
overlap and cumulative charges rose by about 0.9%. These measurements
drop old roots immediately.

For a separate retention test, run `/usr/bin/time -l out/core/buffer_bench
1 binary-sequential-history` and repeat with `binary-overwrite-history`.
The driver retains all 20,000 predecessor roots, checks the old byte
at every edited position and verifies the entire final buffer. On macOS
in the same ABBAAB order, median whole-process peak RSS fell from
90.47 to 39.64 MiB sequentially and from 135.14 to 116.28 MiB for
dispersed edits. This measures persistent core versions, excluding
Lisp undo records and editor state.

## Binary transposition and substitution

For a unibyte Rope, `transpose-regions` joins five byte ranges from
the original version. It retains whole pages and aliases boundary
leaf data, even when an endpoint splits a UTF-8 scalar. The original
version stays live through preparation. If a before-change hook edits
the buffer, the editor checks the affected range against the original
before exchanging it. Hooks may temporarily change and restore text.
Hooks that leave a different range should defer their edits until
after the transposition or run them before calling the command.

`subst-char-in-region` matches arbitrary octets, including NUL and
continuation bytes. It copies only leaves containing matches. The
editor records the exact matching runs for undo and publishes the
whole new version before the after-change hook. The binary directory
remains private. Any newly invalid UTF-8 requires decoding on promotion.
An explicitly unindexed buffer retains the raw algorithms.

Use the same driver in Terminal editors at `29218eade49` and this
revision. The optional t selects the normal binary path. Omitting it
still benchmarks the explicit raw fixture.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-unindexed-fill t)' \
  --eval '(core-benchmark-unindexed-transpose t)'
```

The table shows the median of three alternating process medians in
milliseconds on macOS arm64. Each process measures nine fills and
seven exchanges per size, checking the complete output outside timing.
Undo is disabled and exchanges keep markers fixed. The shortest times
are close to clock resolution.

| Operation in MiB | Before | After |
| --- | ---: | ---: |
| Replace 4 MiB of ASCII a with NUL | 8.589 | 1.054 |
| Exchange 1 and 1 across 32 | 1.887 | 0.004 |
| Exchange 8 and 8 across 16 | 2.057 | 0.002 |
| Exchange 3 and 13 across 16 | 2.855 | 0.002 |
| Exchange 13 and 3 across 16 | 2.838 | 0.002 |

After 1,024 byte splices the core test runs 128 rounds of unequal
or empty range exchanges and substitutions against a flat byte array.
It checks both versions and verifies zero payload copies for exchanges.
Editor tests cover narrowing, properties, both marker policies, undo,
reentrant hooks, and literal file output after splitting a scalar.
Many isolated matches can still require many undo records. A single
replacement can copy a full leaf. The previous small append regression
remains open.

## Encoding and decompression into binary Rope buffers

A separate unibyte destination can retain both sides of the insertion
even if point splits a UTF-8 scalar. The encoder reads the source version
pinned before destination hooks. For strict UTF-8 with unchanged line
endings it shares the selected payload and copies only an optional BOM.
Other direct conversions fill new leaves with bounded output, finishing
each scalar before starting another leaf. The measured length must match
the assembled version before publication.

For in-place binary conversion and zlib output the producer still owns
temporary bytes. A single block uses a byte splice. Multiple blocks are
copied into leaves while the producer is alive. Both routes preserve the
surrounding bytes by reference. Explicit raw staging still uses a writable
reservation. General codecs can allocate contiguous output. Neither path
addresses repeated small appends.

Run the current driver against the Terminal binaries at `618787460de`
and this revision on macOS arm64.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-encoded-binary 64)' \
  --eval '(core-benchmark-binary-replace 64)'
```

Each cell gives the median of three process medians in milliseconds,
alternating builds with seven fresh targets per process. Each operation
has 32 MiB of FF on either side. Insertion reads 1 MiB of Unicode input.
Replacement encodes abc or inflates a zlib stream containing abc, so the
last two rows measure the cost of preserving surrounding text. Setup,
GC before each sample and result checks are outside the timer. Undo and
redisplay are disabled. The profiler recorded full materialization in
105 of 105 baseline operations and zero of 105 after the change.

| Operation | Before | After |
| --- | ---: | ---: |
| Insert UTF-8 LF | 3.497 | 0.004 |
| Insert UTF-8 BOM CRLF | 3.715 | 0.040 |
| Insert UTF-16LE BOM LF | 4.112 | 0.438 |
| Encode in place to UTF-16LE | 3.893 | 0.009 |
| Inflate in place | 3.868 | 0.009 |

Core tests release the source before reading the shared output, check
payload copy counts, reject split scalars and inconsistent lengths, and
overwrite borrowed blocks. Editor tests cover source deletion and GC
during change hooks, mixed input, marker motion, undo and a 150,000-byte
inflate across producer blocks.

## Retiring private binary versions during insertion

Each insertion still constructs a new immutable Rope. After the first
ordinary binary insertion the base buffer owns a private Lisp wrapper.
Subsequent byte and string insertions can replace its handle at commit.
Preparation hooks run before choosing the owner. A pending handle has
an unwind cleanup until the quit check and undo recording finish. At
publication the editor resets the cached leaf, updates both lengths and
drops its reference to the previous version. GC accounting charges new
storage less the retired handle and its exclusive index overrides, down
to a minimum of zero. Shared payloads and directory pages receive no
credit. An independently retained version stays fully charged.

A Unicode wrapper borrowed on conversion is ineligible. Code holding
a binary wrapper across callbacks must freeze it first, as in
`transpose-regions`. An independent C++ reader retains the immutable
handle in the usual way. Tests cover an insert inside a transposition
hook, indirect views with cached leaves, a quit followed by another
append, undo across append blocks, and retirement with a live reader.

Compare the Terminal build at `2658912ebc0` with this revision. Run the
two commands in one process, alternating builds three times on macOS
arm64. The driver checks ten reads against the expected bytes after
each write loop. Undo is disabled. The collection count includes reads.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-binary-append 20000)' \
  --eval '(core-benchmark-binary-append 200000)'
```

| Buffer | Appends | Median write ms before / after | Ten reads ms before / after | GC before / after |
| --- | ---: | ---: | ---: | ---: |
| Fresh | 20,000 | 18.829 / 5.401 | 0.017 / 0.017 | 4 / 0 |
| Converted | 20,000 | 18.067 / 5.456 | 0.006 / 0.006 | 4 / 0 |
| Fresh | 200,000 | 186.142 / 63.998 | 3.304 / 3.280 | 43 / 4 |
| Converted | 200,000 | 192.758 / 64.884 | 3.187 / 3.320 | 43 / 4 |

The fresh case is still slower than the historical 4.183 ms measurement
for 20,000 writes into a raw layout. Each byte still creates a C++
version. The 200,000-byte read timings include collections and do not
show a consistent improvement. Interior fragmentation remains open.

## Copying characters into binary Rope buffers

`insert-buffer-substring`, string insertion and region replacement now
preserve a binary destination's prefix and suffix by reference. A strict
Unicode selection with one byte per character is ASCII and can share
its byte range. For all other multibyte input the editor writes the low
eight bits of each character into new leaves, following the existing
`copy_text` rule. This includes Emacs byte escapes and characters above
the Unicode range. Raw buffer sources use the same bounded reader over
the two runs. Explicit raw destinations still use the writable layout.

The C++ builder calls a synchronous reader with up to 32 KiB of space
per leaf. A short read, an error or extra input after the expected
byte count rejects the whole candidate. No borrowed pointer survives
the call. Readers may neither invoke Lisp nor unwind through the builder.
The same interface streams linked decoder and inflate blocks directly,
removing the temporary array of block descriptors. A byte boundary can
split a UTF-8 scalar, which may require reindexing on later promotion.

Compare the current driver on the Terminal builds at `c791f911fa1` and
this revision, alternating three times on macOS arm64.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval '(core-benchmark-binary-projection 64)' \
  --eval '(core-benchmark-binary-replace 64)'
```

Each cell is the median of three process medians in milliseconds. Each
process uses seven fresh 64 MiB destinations per case. The first four
rows insert 262,144 characters at the midpoint, with one extra escaped
FF in the mixed case. Setup and verification are outside the timer.
Those four rows gave 84 full materializations before and zero after.
The two small replacement controls recorded zero in both builds.

| Input | Before | After |
| --- | ---: | ---: |
| ASCII buffer | 4.123 | 0.005 |
| Supplementary Han buffer | 4.217 | 0.275 |
| Han with escaped FF | 4.130 | 0.277 |
| Supplementary Han string | 4.056 | 0.263 |
| In-place UTF-16LE encoding | 0.009 | 0.006 |
| In-place zlib inflate | 0.012 | 0.010 |

Run the following check on the new build. Self-insertion shares a
1 MiB payload. Each size gets 21 distant three-character insertions and
undo, with profiling and byte checks. Only insertion is timed. One run
gave P50/P95 of 1/2, 2/4 and 2/5 microseconds respectively. These short
measurements are near timer resolution and exclude file loading.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  --eval "(mapc #'core-benchmark-projection-scale '(0 7 10))"
```

Editor tests compare 64 seeded selections with both a raw destination
and independently masked character values. Separate tests cover
narrowing, undo, properties, markers, raw splits and output leaf seams.

## Binary case conversion and translation

Binary versions now map byte intervals directly, including intervals
inside a UTF-8 sequence. A two-row table carries word state between
leaves for capitalization. Stateless mappings try 64 ASCII bytes at
a time. Other input uses the byte table, including NUL and high bytes.
Only changed leaves get new payloads. ASCII edits that preserve line
breaks reuse the leaf's position summaries.

The editor prepares the case and syntax tables before entering the
native mapper. Translation batches literal replacements and records
per-byte undo against the original root. Observable hooks, properties
and variable-length rules keep incremental translation. A single-byte
write there also publishes a binary splice. Dense incremental translation
can still create many versions. Explicitly unindexed buffers keep their
raw writer. No Elisp or Scheme migration is required.

Run the same driver with each Terminal executable, alternating old and
new in ABBAAB order. Each process reports the median of nine fresh
buffers per operation, excluding setup and verification.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  -f core-benchmark-binary-map
```

Median of three process medians in ms on arm64, starting at bd0b480c5be.

| Operation | Before | After |
| --- | ---: | ---: |
| Uppercase two bytes in 4 MiB | 0.225 | 0.009 |
| Uppercase 4 MiB of lowercase ASCII ending in NUL | 2.952 | 0.653 |
| Uppercase 4 MiB with one lowercase letter | 2.527 | 0.216 |
| Translate 64 KiB with a byte string table | 5.971 | 0.011 |

The deferred view survived 108 of 108 operations, up from zero. These
timings exclude undo and hooks. An initial scalar implementation took
7.614 ms for dense uppercase. The ASCII block path removed that regression.
Native tests check copy bounds, unchanged slices, state at leaf boundaries
and preservation of the original root. Editor tests cover restrictions,
custom word and case tables, hooks, undo, redo and embedded binary data.
