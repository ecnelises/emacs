# Rev Emacs

## 0.1.4

- Browse themes with `M-x load-theme`. Press Return to keep the preview
  or `C-g` to restore the previous theme, including automatic switching.
  Try GitHub, Xcode, Catppuccin, Gruvbox, Nord, Dracula or Monokai.

- Lacold Rainbow now uses the colors from Lacold 0.3.2. Org source
  blocks share their language's palette. C and C++ distinguish member
  calls, types, parameters and macros.

- On macOS, drag the scrollbar across large source files without
  waiting for every intervening paragraph to be laid out. Large C++
  files also retain syntax colors when jumping to distant lines.

- Dired highlights the entry that commands act on when nothing is
  marked. Use `M-x restart-emacs` in a standalone macOS or Linux
  session after saving changes and finishing pending commands.

## 0.1.3

- Run `M-x agent-ask` and type a question in the minibuffer. Rev
  attaches the selection or the accessible buffer, including unsaved
  edits. [Choose when to confirm](scheme/EXTENSIONS.md#confirming-source-text)
  before sending text to your configured model.

- Use `M-x agent` to resume a conversation. Switch between Ask, Plan
  and Agent with `1`, `2` and `3`. Review changes to editor settings,
  register your own capabilities or inspect a Scheme draft before
  running it. Approved Scheme runs with your editor's permissions.

- Configure [model endpoints](scheme/EXTENSIONS.md#model-connections)
  for OpenAI Chat Completions, Responses or Anthropic Messages.
  With `agent-mode`, use separate planners and executors to suggest
  edits to a selection and review the diff before applying it.

- Open [Codex](scheme/DAILY.md#talk-to-codex) in an editor buffer with
  `M-x codex`. Check for an existing app-server with
  `M-x codex-server-status`. Rev starts a private server when needed.

- Paste several Scheme forms into `M-:` and evaluate them together.
  On macOS and GTK, press Shift-Return to insert a line break.

- Try [Evil and mixed editing](scheme/EVIL.md) or keep the default
  Emacs bindings. Home and End now move within a line on macOS.
  Workbench can run session commands and infer modes for new buffers.

- Try the new Lacold Rainbow themes, follow system appearance and
  switch back to a previous theme. Terminal sessions also work better
  in split windows.

## 0.1.2

- Press `C-h t` to practice editing in a temporary buffer. Check your
  work with `C-c C-c`, retry with `C-c C-r` or switch between English
  and Simplified Chinese with `C-h T`.

- Review suggestions from multiple tools in one `*Proposal*` buffer.
  Press `A` to add a batch or send `proposal/append` with the review ID.
  Batches for the same file must share a base revision.

- Cycle through pending decisions with `TAB` and `S-TAB`. Press `k` to
  keep your text or `SPC` to choose an alternative. Refresh with `g`
  after editing the source. Unchanged choices survive, and you can
  undo the applied changes across files in one step.

- Try Scheme settings in Workbench with `C-c z p`. Restore the last
  working text with `C-c z u`. Workbench and the Scheme lesson now
  default to English.

- Use the experimental [browser editor](scheme/WEB.md) to edit local
  drafts, evaluate Scheme and send proposals to the desktop editor.

- Org now uses visual indentation by default. Preview local images in
  terminals with Kitty graphics or Sixel support.

- Keep input method composition visible in Org and terminal panes on
  macOS. Cancel large Cocoa project searches with `C-g`.

- See competing rename paths in Magit conflict review. Windows also
  checks for incomplete writes before replacing a file on save.

## 0.1.1

- Open Org capture below the source when space permits. Keep the
  insertion point visible in empty Mac templates and save the final
  line of a narrowed draft. To reuse the current pane, see the
  [capture settings](scheme/ORG.md#capture-and-refile).

- Show indentation guides with `M-x indent-bars-mode`. They follow
  the editing mode and project settings or an explicit spacing.

- Load `imenu-list` from `M-x list-packages` to browse a source outline.
  Use `o` to see a definition alongside the list and Return to jump.

- Review a rename with both paths from Magit status or the Git picker.
  Conflict rows now identify the sides and stay out of staged counts.

- Visit nested Windows files in linked Git worktrees. Switching
  branches now checks unsaved and narrowed buffers opened by relative
  path as well.

- If a relative diagnostic could come from several parallel Make jobs,
  select the matching source before jumping to the reported line.

- Review an SSH snapshot in Ediff with `C-x p =`. Quitting a comparison
  now restores point and selection in unchanged panes.

- Use `C-x p W` to keep a verified local copy of an SSH buffer, even
  offline, without changing its remote address or save point.

- Type ahead in the local project file and directory pickers or press
  `C-g` to cancel while Git or a directory scan is still running.

- Format selected C-family lines locally with `C-c l G`. Review the
  diff first if clang-format also changes surrounding lines.

- See errors and warnings from the selected local build beside line
  numbers. Changing the source hides the old diagnostics.

- Follow Make and Ninja directory changes in local build logs. Jump to
  relative compiler locations from separate CMake build directories.

- Drop stale selections and overlays when a local or remote reload
  replaces text. Keep them when verification fails or nothing changed.

- Run `M-x check-health` in a project file to find missing local
  programs, grammar modules and Scheme package dependencies.

- Windows builds can load Tree-sitter grammars from a configured
  directory. `M-x describe-build` reports whether the runtime is linked.

- Find `clang-format` and `clangd` in installed LLVM and Visual Studio
  directories when launching on Windows without a developer shell.

- Press `h` on a modified file in Magit status to stage or unstage a
  hunk. Toggle context with `C` to separate nearby edits.

- Preserve the line number margin when zooming a terminal buffer.
  Windows and GTK honor `display-line-numbers-width`. In a terminal,
  the shell now sees the space left by the sidebar and line numbers.

- Keep process sessions separate when two extensions use the same
  name. Failed reloads preserve outstanding requests.

- Select a separate OpenSSH client configuration in `init.scm` with
  `editor-ssh-config!`. Windows clients accept POSIX helper paths.
- Merge sorted Git paths when listing project files and reuse recent
  matches on backspace. Matching and ranking stay the same.
- Run several local builds and tests in one project. Use `C-x p B` to
  select a log and `C-x p K` to stop one process.
- Recover unsaved local drafts with `M-x recover-file`. Use
  `recover-file-as` to compare with a newer disk version.
- Find the original names of files left in staging after an interrupted
  Wdired rename or trash operation in `RECOVER.txt`.
- Load bundled review and TODO commands from `M-x list-packages`.
  Diagnose missing local sources and dependencies before loading them.
  Code notes also work on machines without `awk`.
- Resize the Windows picker and navigate with Ctrl+N and Ctrl+P.
  Large result lists now load text on demand. Windows and GTK keep
  the current results when moving the selection.
- Toggle leading stars and body indentation in Org. Keep the cursor
  visible and the text area steady when switching to a terminal buffer.
- Create, copy, move and trash files in local Dired with aligned size
  columns. Review patches from the grouped Magit status buffer.
- Narrow project file matches incrementally. Open SSH projects with
  `C-x p S` and list running local builds with `C-x p B`.
- Highlight C++ preprocessor directives and configure indentation,
  clangd, build and test commands by directory. Existing profiles
  still work. For directory-local settings, see the
  [Scheme examples](scheme/DAILY.md#project-settings-for-c-c-and-other-modes).
  Add `build` to a custom `mode-line-format` to see job progress.

## 0.1.0

- Give Rev Emacs its own version, independent of the GNU Emacs 31 development tree.
- Inspect a build with `revemacs --version [--verbose | --json]`,
  `M-x emacs-version` or `M-x describe-build`.
- Query Scheme API level 1 and compiled interfaces from profiles and extensions.
  Existing Scheme profiles need no changes.

## Building releases

Set VERSION to X.Y.Z-dev, X.Y.Z-alpha.N, X.Y.Z-beta.N, X.Y.Z-rc.N or X.Y.Z.
Use rev-vX.Y.Z tags for stable releases. CMake refreshes the revision at build
time. The default build number is the reachable commit count (1 without Git).
For releases pass -DREV_BUILD_NUMBER=N with a strictly increasing integer,
especially for shallow checkouts and repeated builds of one commit.
The macOS build encodes N in base 100 with a leading offset of 32 to
sort above legacy 31.1.1. The short version is numeric. Inspect the full
version for prerelease status. Windows file versions use major.minor.high.low
with the build split into two 16-bit words, and product versions use X.Y.Z.0.
