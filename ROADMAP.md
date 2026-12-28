# Rev Emacs roadmap

Rev Emacs is an independently maintained GNU Emacs fork for daily
editing on macOS, Linux and Windows. The default branch is `rev`.
[README.org](README.org) covers getting started. See the
[changelog](CHANGELOG.md) for releases and [INSTALL](INSTALL) for builds.

## Available today

- **Writing and planning.** [Org](scheme/ORG.md) includes agenda,
  folding, tables and archiving. [Capture](scheme/ORG.md#capture-and-refile)
  opens a narrowed indirect buffer below the source when space permits
  and restores your windows on finish or abort. Hide leading stars or
  align headings and body text without changing the file.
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

## Next priorities

| Priority | Work | How to check it |
| --- | --- | --- |
| 1 | Protect edits during failures | [Save checks](scheme/AGENT-PLAN.md) cover interrupted replacement, competing writers, file limits and full Linux volumes. Check quota exhaustion on native Windows and macOS. |
| 1 | Keep panes stable | Win32 and GTK tests cover switching tabs and panes during composition. Check native candidate placement and mouse selection with zoom, line numbers, Org and term on each desktop. |
| 1 | Exercise SSH across systems | Repeat the [OpenSSH project checks](scheme/REMOTE.md#real-openssh-checks) from macOS to Linux. Compare real network failures with the delayed loopback checks before and after remote publication. |
| 2 | Keep large projects responsive | [Measure first results and cancellation](scheme/AGENT-PLAN.md) with 100,000 paths. Reduce time to the first usable results while preserving traversal order and cancellation. |
| 2 | Improve build and review workflows | Check diagnostics from multiple build tools running under parallel Make. Review conflicts involving renames across worktrees. |

## Longer term

Explore offline remote editing, conflict review across multiple writers,
and richer Org export and formula support. The
[design notes](scheme/VISION.md) describe the architectural questions.
The [verification plan](scheme/AGENT-PLAN.md) lists practical scenarios.

## Evidence and history

Use the [Metal measurements](scheme/METAL.md) and
[remote benchmark](scheme/REMOTE-BENCH.md) within their documented
environments. A local SSH stand-in cannot measure a wide-area network.
Report the platform, renderer and workload alongside performance claims.

[EVOLUTION.md](EVOLUTION.md) and [BUFFER.md](BUFFER.md) preserve earlier
engineering notes. To read the retired Elisp host's roadmap and test
results, run `git show 1c21a07:ROADMAP.md`.
