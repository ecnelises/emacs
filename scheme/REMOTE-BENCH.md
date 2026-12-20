# Native SSH editor benchmark

Run `EMACS_CHEZ_REMOTE_BENCH=1 ctest --preset daily -V -R '^core.remote-editor$'`
after building the daily preset. The extra timed loop reuses the existing
connection in [remote-workflow.py](../test/core/remote-workflow.py).
The complete workflow and setup instructions are in [REMOTE.md](REMOTE.md).

On 2026-12-21 the macOS arm64 Release executable and C++ helper were
held fixed. Two separately compiled Scheme libraries differed only in
when the transport made its first nonblocking read/write attempt. The
previous implementation waited for another editor turn before sending.
The updated version immediately primes the pipe but continues publishing
all replies through the normal idle-time lifecycle.

The PTY sent a single Chinese character followed by Save, then Undo and
Save. The starting UTF-8 document was 535,153 bytes, with an emoji
crossing a page boundary. Each run used a warm connection and timed 20
saves. Sample times run from the first key through receipt of the
editor's save acknowledgement, including helper validation and fsync.
After each sample the harness checked the complete file byte for byte.
Percentiles use the nearest rank.

| Run order | Transport | p50 | p95 |
| --- | --- | ---: | ---: |
| 1 | Previous | 44.39 ms | 46.83 ms |
| 2 | Primed | 23.86 ms | 26.02 ms |
| 3 | Primed | 24.74 ms | 25.48 ms |
| 4 | Previous | 41.06 ms | 47.40 ms |

All processes ran locally with a stand-in for the SSH executable. The
timing includes local disk and PTY scheduling. Network round trips,
encryption, real server load and visible frame presentation are outside
this measurement. There is no timing gate in the regression suite.
