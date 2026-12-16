# Buffer storage migration

The first consumer of [the C++23 API](src/core/buffer.hpp) is the editable
range in `emacs-remote`. Its only published text is a persistent rope.
The local Emacs editor still owns a gap buffer. Its Lisp snapshots and
the C++ buffer use the same leaf, index and edit implementation in
[snapshot.cpp](src/core/snapshot.cpp).

## Ownership and coordinates

* A single writer owns a `Buffer`. It publishes a new immutable root and
  a monotonically increasing revision after each commit, undo or reset.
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
  rejects the entire transaction. The builder validates UTF-8, builds
  the candidate and checks the byte limit before publication. Invalid
  input leaves the current root and undo history intact.
* Each successful batch occupies one undo slot. Undo restores the exact
  old root under a fresh revision. A proposal made before the reverted edit
  stays stale. Reset starts a new document in the same revision sequence
  and clears history. The default limit is 64 roots. This bounds depth,
  not retained bytes. Readers may also hold versions outside this history.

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

## Next boundaries

1. Bind base and indirect views to shared storage with independent
   restrictions, points and marker insertion affinity. Preserve undo and
   stale checks across edits from either view.
2. Migrate local reads and writes in groups. Track remaining direct gap
   access in redisplay, search, file I/O and input methods. Remove the gap
   mirror only after editor transactions, rollback and text properties
   have equivalent coverage.
3. Keep Elisp and Chez adapters on the same character offsets and edit
   contract. The current Chez worker is external. Before switching engines,
   test startup, command dispatch, hooks, errors and object lifetime in
   addition to the existing snapshot, cancellation and undo tests.
