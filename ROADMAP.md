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
  Cocoa also checks for cancellation while ranking large result sets.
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
  Interleaved Make, Ninja and CMake output prompts for a source when
  several files match.
  Error navigation follows Make, Ninja and CMake build directories,
  even after the log drops older directory messages.
  The selected log marks errors and warnings beside source line numbers.
- **Files and Git.** Dired can create, copy, move and trash local files.
  Wdired records a recovery plan for interrupted renames. Reopen a
  local draft with `M-x recover-file` or save it with `recover-file-as`.
  Press `h` on a modified file in Magit status to review and stage hunks.
  Review both paths of a staged rename and resolve conflicts in a
  linked worktree without touching the primary checkout's index.
  Magit shows both outcomes of competing renames and rename/delete
  conflicts when Git can establish the original path.
  Hunk review rechecks the branch and commit. Magit can stage a
  resolved file or confirm an existing deletion in a modify/delete
  conflict.
  In [shared proposal reviews](scheme/DAILY.md#local-clients), press
  `A` to add a batch or `g` after another writer changes the source.
  Tools can send later batches to the same review with `proposal/append`.
  Rev keeps choices for unchanged hunks and leaves changed suggestions
  unchecked.
  Term buffers share the pane layout with source files.
  Save named layouts with `M-x desktop-save-as` and return to one with
  `desktop-switch` without closing other buffers.
- **Remote development.** [SSH projects](scheme/REMOTE.md) support
  browsing, editing, search, builds and language servers through a
  matching helper. Single-file SSH access remains available separately.
  Compare with the server in Ediff (`C-x p =`), keep a local copy
  (`C-x p W`) or verify an interrupted save (`C-x p R`).
- **Browser.** The experimental [Web edition](scheme/WEB.md) runs Chez
  portable bytecode and the C++ buffer in a worker. It includes private
  files, offline startup, Scheme customization, Org tasks and optional
  desktop proposal review with Git HEAD comparison.
- **Learning and customization.** Press `C-h t` to practice editing in
  the [interactive tutorial](scheme/WORKBENCH.md#editing-tutorial).
  [Chez Scheme](scheme/EXTENSIONS.md) drives commands,
  modes and profiles. Open the editable lesson with `C-c W l`, preview
  with `C-c z p` and restore the last working text with `C-c z u`.
  The Workbench and lesson default to English and offer Simplified
  Chinese. See [Workbench](scheme/WORKBENCH.md) for migration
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

- [APFS checks](scheme/AGENT-PLAN.md) cover a full container and an
  exhausted volume quota, restart and retry. Exercise per-user quotas,
  Windows volumes and failures during publication separately.
- Cocoa tests mix Org and term panes, line numbers, zoom, composition,
  minibuffer selection recovery, PTY input and focus. Repeat on Win32 and GTK.
  [Apple Shuangpin](scheme/METAL.md#chinese-input-on-macos) can leave
  the panel behind while moving a window or scrolling despite geometry
  notifications. Rev refreshes its position on the next letter. Check
  continuous tracking and repeat with other input sources.
- Repeat the [Cocoa capture and resize checks](scheme/METAL.md) on
  Sonoma and on physical 1× and 2× displays. Check the candidate
  window during cross-screen drags and the first frame after release.

### 2. Terminal protocols and rendering

- [DEC 2026 and Kitty keyboard mode](scheme/DAILY.md#terminal-protocols)
  have PTY and tmux checks for redraws, shell handoff and restoration.
  Check physical presentation and terminal switching with attached clients.
- Kitty and Latterm (Sixel) on macOS displayed an eight-color BMP and
  cleared it on entering the link line. Kitty restored it after scrolling
  and changing font size. Latterm restored it after resizing both
  directly and through an attached tmux 3.8a client.
- [Metal](scheme/METAL.md) draws Org image textures directly. The
  scrolling replay includes 32 thumbnails. Collect daily session data
  alongside scripted input, layout, GC and GPU measurements. Compare
  AppKit and Metal P95/P99 latency and dropped frames over long sessions.
  Recheck Home/End on 3,500 Org lines, emoji text and `scheme/DAILY.md`
  alongside the [incremental Org editing replay](scheme/METAL.md).

### 3. Large projects, builds and review

- [Cocoa and terminal measurements](scheme/AGENT-PLAN.md) cover 100,000
  paths. Cocoa reports scan and filter cancellation separately. Repeat
  the desktop measurements on Win32 and GTK.
- Keep the parallel Make, Ninja and CMake regression and the linked
  worktree rename tests passing. Extend coverage to silent recipes and
  merges with multiple bases. Avoid guessing a source without evidence.

### 4. Remote development

- Repeat the [real OpenSSH checks](scheme/REMOTE.md#real-openssh-checks)
  from macOS to Linux. Delayed loopback covers lost uploads and replies
  on macOS and Linux and project operations from the Windows client.
  A separate Mac and Linux host are still needed for cross-host evidence.
- Measure on-demand reads of large files and multiplexed requests.
  Evaluate server change notifications and offline reconciliation with
  divergent local and remote edits. Track Windows client gaps against
  the same browse, edit, save, build and reconnect scenarios.

### 5. Concurrent editing and document design

- [Proposal review](scheme/DAILY.md#local-clients) requires the same base
  for batches targeting one file. Explore reviewing suggestions based
  on different revisions without silently overwriting intervening edits.
- Explore live documents with native components and a canonical text or
  S-expression projection. Test round trips, undo and stable references.
  Keep richer Org export and formulas as concrete use cases.
- Verify copy-on-write rollback with larger workspace histories. The
  three-buffer test injects failures between edits and checks that
  partial transactions stay private. Exercise the
  [multi-machine requirements](scheme/VISION.md) before choosing a
  distributed model.

### 6. Browser and language support

- Test Safari and Firefox alongside Chromium. Check offline upgrades,
  storage eviction, export and recovery after interrupted writes.
  Verify real file pickers, permission changes and competing saves.
- Exercise system IMEs with split panes, zoom and keyboard shortcuts.
  Measure startup, typing and cancellation on large files and folders.
  Expand Org folding and scheduling using the shared Scheme libraries.
- Keep desktop access opt-in. Design scoped interfaces for terminals,
  language servers and builds before extending the review bridge.
- Extend the English and Simplified Chinese catalogs to the remaining
  native dialogs, help, diagnostics and browser messages. Keep English
  as the fallback. Check narrow terminal widths, translated prompts
  and screen reader labels without translating user text or commands.

## Evidence and history

Use the [Metal measurements](scheme/METAL.md) and
[remote benchmark](scheme/REMOTE-BENCH.md) within their documented
environments. A local SSH stand-in cannot measure a wide-area network.
Report the platform, renderer and workload alongside performance claims.

[EVOLUTION.md](EVOLUTION.md) and [BUFFER.md](BUFFER.md) preserve earlier
engineering notes. To read the retired Elisp host's roadmap and test
results, run `git show 1c21a07:ROADMAP.md`.
