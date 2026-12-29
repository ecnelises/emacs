# Rev Emacs roadmap

Rev Emacs is an independently maintained GNU Emacs fork for daily
editing on macOS, Linux and Windows. The default branch is `rev`.
[README.org](README.org) covers getting started. See the
[changelog](CHANGELOG.md) for releases and [INSTALL](INSTALL) for builds.

## Available today

- **Writing and planning.** [Org](scheme/ORG.md) includes agenda,
  folding, tables and archiving. [Capture](scheme/ORG.md#capture-and-refile)
  opens a narrowed indirect buffer below the source when space permits
  and restores your windows on finish or abort. Org shows one star per
  heading and indents body text by default without changing the file.
  Browse XML elements in Imenu. The optional [nxml-tools](scheme/DAILY.md#xml-elements)
  package wraps selections, renames paired tags and expands selections
  from attribute values to enclosing elements.
- **Project work.** The project picker merges sorted Git paths, favors
  filename and word starts, narrows earlier results and restores recent
  matches on backspace.
  Type ahead or press `C-g` while local project files are being read.
  Win32 and GTK request labels as rows become visible and show the
  match count without limiting how far you can scroll.
  [Project settings](scheme/DAILY.md#project-settings-for-c-c-and-other-modes)
  cover indentation, build and test commands and clangd arguments.
  Use `C-c l G` for [local range formatting](scheme/DAILY.md#format-selected-c-and-c-lines).
  The optional [imenu-list](scheme/EXTENSIONS.md#imenu-indexes) package
  shows a file outline with source preview in a neighboring pane.
  `M-x indent-bars-mode` draws guides using the buffer's indentation.
  Local builds and tests can run in parallel in one project. The mode
  line shows progress. Use `C-x p B` to select a live or recent log.
  Interleaved Make output prompts for a source when several files match.
  Error navigation follows Make, Ninja and CMake build directories,
  even after the log drops older directory messages.
  The selected log marks errors and warnings beside source line numbers.
- **Files and Git.** Dired can create, copy, move and trash local files.
  Wdired records a recovery plan for interrupted renames. Reopen a
  local draft with `M-x recover-file` or save it with `recover-file-as`.
  Press `h` on a modified file in Magit status to review and stage hunks.
  Review both paths of a staged rename and resolve conflicts in a
  linked worktree without touching the primary checkout's index.
  Hunk review rechecks the branch and commit. Magit can stage a
  resolved file or confirm an existing deletion in a modify/delete
  conflict.
  Term buffers share the pane layout with source files.
  Save named layouts with `M-x desktop-save-as` and return to one with
  `desktop-switch` without closing other buffers.
- **Remote development.** [SSH projects](scheme/REMOTE.md) support
  browsing, editing, search, builds and language servers through a
  matching helper. Single-file SSH access remains available separately.
  Compare with the server in Ediff (`C-x p =`), keep a local copy
  (`C-x p W`) or verify an interrupted save (`C-x p R`).
- **Customization.** [Chez Scheme](scheme/EXTENSIONS.md) drives commands,
  modes and profiles. See [Workbench](scheme/WORKBENCH.md) for migration
  from Elisp. Use `M-x list-packages` to load bundled packages and
  inspect missing dependencies. `M-x check-health` reports tools
  for the current project. Extensions own their process sessions.
  Cross-project tests cover delayed results, local keys, annotations
  and page links during package reloads.

## Development priorities

Start with data loss, invisible edits and incorrect focus. Run the
cross-system SSH checks before extending the remote protocol. Use the
[verification plan](scheme/AGENT-PLAN.md) for reproducible fixtures.

### 1. Reliable saves and desktop editing

- Exhaust native user quotas on macOS and Windows in disposable volumes.
  Fail writes before replacement and during publication. Verify original
  bytes, dirty state, recovery data and a successful retry after freeing
  space. Keep full-volume and quota failures separate in reports.
- On Cocoa, Win32 and GTK, mix Org and term panes, toggle line numbers,
  zoom and resize during composition. Check candidate placement against
  the caret, drag selection across lines and verify the focused pane
  receives the next key.
- Verify Cocoa capture with the entire scroll view visible. Check header,
  text, selection and caret together in split and reused panes. Retire
  the AppKit live-resize fallback only after checking intermediate frames
  and the first frame after resize at both backing scales.

### 2. Terminal protocols and rendering

- Exercise [DEC 2026 and Kitty keyboard mode](scheme/DAILY.md#terminal-protocols)
  with real terminals, multiplexers and attached sessions. Check balanced
  frame boundaries, cancellation, shell handoff and restoration on exit.
- Prototype Kitty graphics and Sixel independently. Bound image memory,
  clear stale cells on scroll or resize and retain a text fallback.
- Measure native Metal overlays against current image presentation.
  Record long-session input latency, layout, GPU time and skipped frames
  by workload before choosing which source of jank to address.

### 3. Large projects, builds and review

- Measure cold and warm time to the first selectable result over 100,000
  paths. Compare order against a complete traversal and measure how long
  cancellation takes while scanning and filtering.
- Interleave Make, Ninja and CMake jobs under parallel Make. Track the
  owning job and directory for each diagnostic. Ask on ambiguous paths.
- Exercise competing renames and rename/delete conflicts in linked Git
  worktrees. Show both paths and recheck the selected worktree's index
  before applying a resolution.

### 4. Remote development

- Run the [real OpenSSH checks](scheme/REMOTE.md#real-openssh-checks)
  from macOS to Linux. Interrupt slow links before and after publication.
  Check reconnect, verification and preservation of unsaved edits.
- Measure on-demand reads of large files and multiplexed requests.
  Evaluate server change notifications and offline reconciliation with
  divergent local and remote edits. Track Windows client gaps against
  the same browse, edit, save, build and reconnect scenarios.

### 5. Concurrent editing and document design

- Extend MCP, editor RPC and proposals with a shared revision baseline.
  Replay a human edit and two tool edits in different orders. Preserve
  independent changes and review overlapping regions separately, with
  author, base and proposed text visible. Recheck revisions on acceptance.
- Explore live documents with native components and a canonical text or
  S-expression projection. Test round trips, undo and stable references.
  Keep richer Org export and formulas as concrete use cases.
- Prototype copy-on-write workspaces with atomic rollback across buffers.
  Inject a failure between edits and verify that no partial transaction
  becomes visible. Define the multi-machine collaboration requirements
  before choosing a distributed model. See the [design notes](scheme/VISION.md).

## Evidence and history

Use the [Metal measurements](scheme/METAL.md) and
[remote benchmark](scheme/REMOTE-BENCH.md) within their documented
environments. A local SSH stand-in cannot measure a wide-area network.
Report the platform, renderer and workload alongside performance claims.

[EVOLUTION.md](EVOLUTION.md) and [BUFFER.md](BUFFER.md) preserve earlier
engineering notes. To read the retired Elisp host's roadmap and test
results, run `git show 1c21a07:ROADMAP.md`.
