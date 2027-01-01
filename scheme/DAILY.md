# Scheme editing and migration

Start with [live Scheme extensions](EXTENSIONS.md) for M-:, C-h k,
buffer-local settings, minor modes, display ranges and async commands.
See [Org](ORG.md) for task and outline editing, [Metal](METAL.md)
for renderer selection and [Remote](REMOTE.md) for SSH workspaces.

On macOS the default renderer is direct Metal. Inspect the current
pane with `M-x renderer-status`. Toggle with `M-x metal-mode`. The
mode line, cursor and proportional family use [Scheme display settings](EXTENSIONS.md#type-and-mode-line).
The bundled profile uses IBM Plex Mono at 17 points for text and the
editor interface, with PingFang SC for Han characters when installed.
The editor reads `init.scm` and its imports. Migrate settings from Elisp
faces into these Scheme settings and keep the existing `editor-display!`
call. No external theme package is needed.

## Daily editor

From the checkout, build the native editor with CMake 3.25+, Ninja,
C and C++23 compilers, zlib, iconv and a matching Chez development installation.
The preset uses `out/local/chezscheme/10.4.1/bin/chez` if present,
then looks for `chez`, `chezscheme` or a Chez source installation
named `scheme` on PATH. To select another
installation add `-DEMACS_CHEZ_EXECUTABLE=/path/to/chez`. Set
`-DEMACS_CHEZ_MACHINE=/path/to/machine` if the resolved executable
does not sit beside its `scheme.h`, `libkernel.a`, `liblz4.a`,
`libz.a`, `petite.boot` and `chez.boot` (or `scheme.boot`). Use Python 3 for tests
and packaging. No dependency download is part of this build.
When a split installation omits Chez's `LICENSE` and `NOTICE`, configure
with `-DEMACS_CHEZ_NOTICES=/path/to/chez-source` to include the files
from the matching release in the application or archive.

```sh
cmake --preset daily
cmake --build --preset daily
ctest --preset daily
out/daily/revemacs notes.txt second.txt
out/daily/revemacs -nw notes.txt second.txt
```

One editor supports both windowed and terminal sessions. The default
is a native window on macOS and Windows. On Linux and other Unix
systems, CMake looks for GTK 3.24 or newer in the GTK 3 series via
pkg-config. Install the GTK development package before configuring.
The executable uses a terminal if GTK support is absent or no display
can be opened. Set `-DEMACS_CHEZ_GTK=OFF` to avoid a GTK dependency.

* `-nw`, `--no-window-system` and `--tty` always select the terminal.
* `--gui` explicitly requests a window. It reports an error if the build
  or display cannot provide one.
* `--batch`, `--script` and `--mcp` run without a window. On Unix,
  `--daemon` defaults to a detached terminal session even on a desktop.
* Use `--` before a file name starting with a dash.

Use the `daily` preset in place of the old `terminal` and `cocoa` presets.
On Windows use the `windows` preset and run
`out/windows/revemacs.exe`. Point old `revemacs-gui.exe` shortcuts
at `revemacs.exe` and add `-nw` where a terminal is intended.
Keep your `init.scm` for both interfaces. To migrate an Elisp setup,
start with `scheme/init.scm` and follow [Workbench](WORKBENCH.md).

On Windows 11 24H2 and Windows Server 2025 or later, Explorer opens
the window without allocating a console. The executable embeds the
[Windows console allocation policy](https://learn.microsoft.com/en-us/windows/console/console-allocation-policy).
Older systems may briefly show a console before the editor releases it.
In Command Prompt or PowerShell, `revemacs.exe -nw notes.txt` uses
the current terminal and returns to the prompt on exit. A desktop
shortcut with `-nw` opens its own terminal. In a classic console the
editor reads key repeats and mouse drags directly. Windows Terminal
and other ConPTY hosts can send VT key and mouse sequences. Both paths
support Ctrl+Space for setting the mark and UTF-16 surrogate pairs.

On a resource-constrained Linux host, configure with
`-DEMACS_CHEZ_SLOW_TEST_HOST=ON`, build with `--parallel 1` and run
`ctest --preset daily -j1`. The option allows more time for repeated
process launches, especially when Chez compiles the source libraries
at each invocation. Normal interactive keystroke deadlines still apply.

The executable embeds Chez, its native editor primitives and the
platform's window support. It loads Scheme sources and two boot images from
`share/chez-emacs`. No Lisp tree, dump, worker, native module or separate
Chez executable is needed at runtime. Rebuild after editing the bundled
Scheme files. `make` and `make check` in an unconfigured source tree
use this preset. To install in a private prefix, run
`cmake --install out/daily --prefix "$HOME/.local/chez-editor"`
and keep `bin` and `share` together when moving it.
On non-Apple Unix, `cmake --build --preset daily --target package`
creates a tar archive. A GTK install includes `share/applications/revemacs.desktop`
and its icon. The desktop looks up `revemacs` on PATH. The Windows
equivalent, `cmake --build --preset windows --target package`, creates
a ZIP. Extract into a fresh folder to avoid obsolete launchers.

`scheme/run [-nw] [FILE ...]` forwards arguments to the daily editor.
The aliases `scheme/run terminal` and `tty` select `-nw`. `cocoa` and `gui`
select `--gui`. `native` selects the [batch protocol](#line-oriented-host).
They use `out/daily/revemacs` when present and otherwise try the module build.

With a matching native Chez compiler the build produces `editor.fasl`
and compiles the terminal and window scripts against the same libraries.
Rebuild with CMake after changing a library under `scheme/cf`. Keep the
compiled files together when moving an installation. A newer entry script
loads from source. Explicit `--script` paths and profiles such as `init.scm`
still load directly. Profile reload replaces definitions and settings in
the profile. Configure with `-DEMACS_CHEZ_PRECOMPILE=OFF` for source only.

### Terminal protocols

With `-nw`, Rev Emacs groups screen updates with DEC mode 2026 for
`TERM=xterm-kitty`, `xterm-ghostty`, `foot` and `foot-extra`. Set
`REV_EMACS_SYNC_OUTPUT=1` to opt in elsewhere or `0` to disable it.

Direct Unix sessions with `TERM=xterm-kitty` request Kitty keyboard
disambiguation (flag 1). Shifted ASCII letters reported as CSI-u work
like uppercase text, including the `W` in `C-c W`. Existing bindings
need no changes. The editor restores the previous keyboard mode
on exit and while handing input to the full-screen shell. Set
`REV_EMACS_KITTY_KEYBOARD=1` for another compatible terminal or `0` for
legacy input. These are launch environment variables. No changes to
`init.scm` are needed. Windows console input and detached daemons do
not request keyboard mode.

To try one-row Org previews on a directly connected Unix terminal,
launch with `REV_EMACS_TTY_GRAPHICS=kitty` or `REV_EMACS_TTY_GRAPHICS=sixel`.
Choose the protocol your terminal supports. Both are off by default.
Put `#+STARTUP: inlineimages` and `[[file:pixel.bmp]]` on separate lines,
or enable `M-x org-toggle-inline-images`. Move point off the image line.
The preview appears at the right when there is space. The link remains
readable. The prototype samples up to 16 uncompressed 24-bit BMP files
beside the document, each at most 1 MiB. It sends 24 × 6 pixels per
sample. Sixel uses eight colors. Resizing the terminal redraws the
sample. Moving onto the link clears it for editing and moving away
restores it. In a Sixel-capable tmux session, Rev sends the image
after synchronized text so that the text refresh leaves the picture
visible. Both tmux and the attached terminal need Sixel support.
No changes to `init.scm` are needed.

### macOS application

With Python 3 and the Chez license and notice files, the daily build
includes Rev Emacs (`com.ecnelises.emacs`). The app embeds
`nextstep/Cocoa/RevEmacs.icns`. The macOS package also uses the Apple Swift
toolchain to render document icons offline from the bundled Seti font and
the [document catalog](../nextstep/Cocoa/documents/README.md). No font
installation is required. Finder may show an existing type icon or a
content thumbnail even when Rev Emacs opens the file.
To build just the package or check it separately, use the targets below.

```sh
cmake --build --preset daily --target package-emacs
cmake --build --preset daily --target check-emacs-package
cmake --build --preset daily --target check-emacs-gui
open "out/daily/Rev Emacs.app"
```

`out/daily/RevEmacs.zip` contains the complete application for the
build architecture. It is locally ad hoc signed and unnotarized. Move the
whole app and customize a separate profile to keep its signature valid.
The package check rebuilds from a subset without `lisp/`, moves the
source and build directories away, verifies the extracted signature,
then runs the installed CLI and packaged editor with a fresh HOME.
The GUI test requires a logged-in desktop.

### Personal startup and migration

The editor reads `$XDG_CONFIG_HOME/revemacs/init.scm`, falling back to the
file `$HOME/.config/revemacs/init.scm` when XDG is unset or relative.
Move your Scheme profile and its relative imports from the old `emacs`
directory into `revemacs`. Update launchers and `$EDITOR` to use
`revemacs`. The companion binaries remain `emacsclient` and `emacs-remote`.
Use a copy of [init.scm](init.scm) for a first profile. In that same
directory the editor tries `init.ss` only if `init.scm` is absent. An
error in `init.scm` never executes an older profile. Both names work
with `--scheme-init`. Personal profiles can import `.scm` libraries.
Use the following before importing a checkout library in a separate
Chez script run from the repository root.

```scheme
(import (chezscheme))
(library-extensions (cons '(".scm" . ".fasl") (library-extensions)))
(library-directories (cons "scheme" (library-directories)))
(import (cf orderless))
```

The checkout contains `scheme/cf/*.scm` libraries. `scheme/tty.scm`
starts the terminal, `scheme/gui.scm` starts AppKit, `scheme/desktop-gui.scm`
starts Win32 or GTK, and `scheme/native.scm` handles batch commands.
The shared desktop host replaces `scheme/windows-gui.scm`. Extensions
that called private `cf_win_gui_*` symbols should use the Scheme commands
or check the new `cf_desktop_*` signatures in the shared host.
Installed builds keep the relevant files under `share/chez-emacs`
or `Rev Emacs.app/Contents/Resources`. Edit your profile outside the
build tree so a rebuild cannot replace it. Preserve an existing
personal file. With no file it uses the bundled profile. Only load trusted
Scheme. An explicit `--scheme-init=FILE` takes precedence over
`CHEZ_EDITOR_PROFILE` and automatic discovery. `-Q` selects the bundled
profile. An automatic profile load error at interactive startup displays
a warning and uses the defaults so you can repair the file. Explicit
profiles and `--batch` report load errors. If a hook rejects opening a file,
restart with `-Q`. A failed [reload](#reloading-standalone-commands)
preserves the previous profile.

No `early-init.el`, `init.el` or `.elc` is read. Existing personal files
are left in place. Port commands as declarations in `profile-serve`,
file associations with `editor-mode!` and behavior with `command-hook!`
and `file-hook!`. The embedded editor ignores the legacy settings and
host bindings vectors. It uses the keys on each command and its own
frontend shortcuts. Workbench line editing, comment prefixes, go to
line, saved places, project lookup and project shell have direct
equivalents. Selected [Workbench packages](#workbench-packages-in-scheme)
also run in Scheme. See [Workbench](WORKBENCH.md) for configuration,
file actions, services and limits. This branch has no Elisp loader or VM.
For the former implementation and its build instructions, use revision
`ebf0fa2e4ea` in a separate worktree. The `elisp-terminal` and
`elisp-cocoa` presets and `tools/chez/run` were retired. Use
`scheme/run terminal` or `scheme/run cocoa`.

### Project settings for C, C++ and other modes

Translate directory-local Elisp settings into calls to `project-default!`
in your personal Scheme profile before `profile-serve`. Use an existing
absolute directory. This editor does not load a repository's
`.dir-locals.el` or evaluate project Scheme files on visit.

```scheme
(import (cf extensions))
(define app-root "/home/me/src/app")
(project-default! app-root #f 'display-line-numbers 'relative)
(project-default! app-root 'cpp 'c-basic-offset 4)
(project-default! app-root #f 'compile-command "ninja -C build")
(project-default! app-root #f 'test-command "ctest --test-dir build")
(for-each
  (lambda (mode)
    (project-default! app-root mode 'eglot-server-program
      '("clangd" "--compile-commands-dir=build" "--background-index"
        "--enable-config=false")))
  '(c cpp))
```

Use `#f` for all modes, or a mode symbol such as `cpp` for both
`c++-mode` and `c++-ts-mode`. More specific directories win, then
mode-specific settings. Explicit buffer and file settings take priority.
Directory settings apply on mode activation. Reload the profile and
revisit a file or run `normal-mode` after changing them.

Build prompts and server arguments apply only at the exact project
root. Generate `build/compile_commands.json` with CMake's
`-DCMAKE_EXPORT_COMPILE_COMMANDS=ON` for the example. C and C++ share
a connection when their argument lists match. Use `M-x eglot-ensure`
to start a missing server without cancelling an existing request.
In C, C++, Objective-C and Objective-C++, `C-c C-k` compiles, `C-c C-t`
tests and `C-c C-f` previews server formatting of the region or buffer.

### Editing an SSH file

For a [native project](REMOTE.md), install the matching emacs-remote on
the server, then visit ssh+native://user@host/path/ with a trailing slash.
Use the following single-file route when the helper is unavailable.

Press `C-x C-f` or ⌘O and enter `ssh://user@alias/absolute/path`.
You can also launch `out/daily/revemacs -nw ssh://alias/home/me/notes.org`.
Use a previously configured OpenSSH host or alias with non-interactive
login, a known host key and remote Python 3. Spaces and Unicode in the
path are literal. The user and host support letters, digits, underscores,
dots and dashes. Configure nonstandard ports in the SSH host entry.

The helper runs for one request over SSH and exits. It needs no server
installation. The editor supports existing regular UTF-8 files up to
4 MiB. `C-x C-s` or ⌘S sends a snapshot. Write access requires an
owner-writable, singly linked ordinary file owned by the remote account.
Symlinks and special modes are refused for writes. The helper compares
the original bytes, prepares a sibling temporary file, checks identity
and content again, then replaces the path. It preserves ordinary mode
and group. ACLs and extended attributes can be lost. A concurrent writer
can still race the final check and rename. Avoid shared or sensitive files.

Wait for `Saved SSH file`. Typing during a write keeps newer edits dirty.
A timeout, cancellation, lost connection or missing acknowledgment can
leave the final state uncertain. Use `C-x p =` to compare your edits
with the server and `C-x p R` to verify a save before retrying.
`C-x p W` saves a **new local copy** while
keeping the SSH buffer and its pending edits. `C-x C-w` visits the new
local file instead. Save All refuses dirty SSH buffers. Remote buffers
stay in memory, outside draft recovery and local history. Visiting a
single file starts no remote shell, Git or language server.

### One editing session

Start without arguments under the bundled profile for a recoverable
untitled buffer. From Workbench, press `s` to reach scratch. Open two
UTF-8 files with `C-x C-f` or ⌘O. Select a word with `C-s word C-j` or ⌘F.
Replace it throughout the open buffers with `C-c , r` or ⌘R, then
confirm. Inspect both using `C-x b RET` or ⌘]. A single `C-x u` or ⌘Z
undoes the group. Redo with `C-M-_` or ⌘⇧Z and save all. The workspace
grows as files open. See [window history](#workspaces-and-window-history)
for layouts, project switching and the limits on visible panes.

| Action | Terminal | Cocoa |
| --- | --- | --- |
| New untitled buffer | C-x N | ⌘N |
| Switch or create by name | C-x b | C-x b or ⌘B |
| Next or previous buffer | C-x → or C-x ← | C-x → or C-x ← |
| Save, prompting for an untitled path | C-x C-s | ⌘S |
| Save as a new file | C-x C-w | ⌘⇧S |
| Choose which changed files to save | C-x s | C-x s |
| Save all changed named files | C-u C-x s | ⌘⌥S |
| Insert a local file at point | C-x i | C-x i |
| Run a registered command | ESC x | ⌥X or ⌘⇧P |
| Complete an identifier | ESC / or ESC Tab | `⌘\` |
| Project shell | C-x p s or C-c t, C-c T, C-c e | ⌘4 |
| Hide the shell | C-] | ⌘4 |
| Reload personal Scheme | C-c , R | ⌘⇧R |

Use `C-x s` to review unsaved local files. Answer `y` to include a file, `n`
to skip it, `d` to display the first differing line, `!` to include all
remaining files, `.` to include this one and stop or `q` to stop choosing.
`C-g` cancels the selection. Writes begin after the selection is complete.
A missing original or a change on disk can still stop the write. Use
`C-x C-s` for a new buffer or an SSH visit.

Type `C-x b notes RET` to switch to `notes` or create an empty buffer
in Fundamental mode. The name belongs to this session. No file is
visited, even for a name such as `notes.org`. Use `C-x C-s` to choose
a file on first save. Press `C-x b RET` to go back to the last buffer.
Use `C-x C-b` for a list of live buffers. In profiles binding
`consult-buffer` to `C-x b`, `RET` accepts the selected match and
`C-j` uses the typed name even when there are partial matches.

Files with the same basename get the shortest distinct directory suffix.
For example, `one/src/main.ml` and `two/src/main.ml` appear as
`main.ml<one/src>` and `main.ml<two/src>`. Closing one shortens the
other name. A name chosen with `M-x rename-buffer` stays fixed.
See [Uniquify](EXTENSIONS.md#uniquify) for other styles.

`C-x C-b` opens or refreshes `*Ibuffer*`. It includes its own buffer,
`*Workbench*` once opened with `C-c W`, and other auxiliary buffers.
Both `*Ibuffer*` and `*Workbench*` stay available through `C-x b` after
`q`. For example, `C-x b workbench RET` selects a live `*Workbench*`
unless a buffer named `workbench` already exists. Use `C-j` to accept a
literal name and `C-x k` to kill the current buffer. Batch saves skip auxiliary
buffers and bulk marking skips Ibuffer itself.

In Ibuffer, move with `n` and `p`, visit with
`RET` or `o`, or press `q` to return. Use `G` for major mode groups, `s`
to cycle sort order and `g` to refresh. Filter names with `/`, modes with
`%`, paths with `M-x ibuffer-filter-by-filename`. Filters use regular
expressions. Save or reload a filter with `F` or `L` and clear it with
`.`. Mark with `m`, unmark with `u`, invert with `t`, clear with `U` and
mark modified buffers with `*`. Use `S` to save or `D` to close the marked
buffers. Use `d` and then `x` to close flagged buffers. A dirty close needs
confirmation. `C-c w l` retains the simple document picker.

`C-x C-v` replaces the visited file. `C-x x g` or `M-x revert-buffer` reloads a
local file as an undoable edit. When the text changes, each pane keeps
its point and drops its old selection. The buffer and its indirect views
also drop saved marks and overlays. A failed reload or a check that finds
identical text leaves them intact.

Use `M-x auto-revert-mode` for the current buffer or
`M-x global-auto-revert-mode` to watch clean local files during
idle time. Dirty or narrowed buffers keep their contents. A conflicting
save still checks the original bytes. To read an explicit encoding, use
`C-x RET C-f` for a new visit or `C-x RET r` to reread the current file.
`C-x RET f` sets the encoding of the next save. Choose UTF-8, UTF-16LE,
UTF-16BE, GBK, GB18030, Big5, Shift_JIS, EUC-JP, Latin-1 or CP1252.
The editor rejects conversions that lose information.

`C-x b RET` offers `*scratch*` when the current file is the only
buffer. Killing the final document also leaves a fresh scratch buffer.
Scratch starts in Scheme mode by default. `M-x scratch-mode` opens or
reuses the untitled `*scratch*` without clearing its contents and switches
it to Lisp Interaction. Type `(+ 19 23)` and press `C-j` to insert
`;; => 42`. This runs trusted Chez Scheme inside the editor. The dashboard
scratch shortcut still honors `initial-major-mode`.

Try `C-x b notes.org RET` or `C-x 4 b demo.py RET`. A new buffer inherits
the local directory and uses the profile's filename and suffix rules
without creating a file. Unmatched names use `default-major-mode`
(Fundamental by default). `M-x generate-new-buffer` matches the requested
name before adding a unique suffix such as `<2>`. Renaming alone keeps
the mode. Use `M-x normal-mode` to detect it again.

Existing profiles inherit this behavior. To port a Lisp Interaction
`initial-major-mode` setting and a YAML entry from Elisp's `auto-mode-alist`,
put the following after `(editor-defaults!)` and before `profile-serve` in
`init.scm`. The bundled profile already imports `(cf hooks)`.

```scheme
(import (only (cf extensions) set-default!))
(set-default! 'initial-major-mode 'lisp-interaction)
(editor-mode! 'yaml '(".pipeline") "#" 2)
```

YAML highlights mapping keys, including quoted keys, nested mappings
and keys in sequences. The built-in scanner works without a grammar.
Both display paths use the Scheme key scanner, including when a
Tree-sitter grammar is available.

`C-x 4 c` opens an indirect buffer in the other window. Supply a prefix
to name it. Use `M-x clone-indirect-buffer` in the current window.
Each view has its own point, narrowing, local options and mode. Text,
undo and redo are shared, including edits made before the clone existed.
`C-x C-s` saves the complete base document. Only the base owns a file
lock or writes a recovery draft. Read-only protection on the base also
blocks edits through its clones. Close clones with `C-x k` before
closing the base, or return with `M-x switch-to-buffer-base`. An edit
batch that tries to write two views of one file is rejected. Cloning is
limited to local and scratch buffers. Desktop restore omits clones.

`C-x C-+`, `C-x C--` and `C-x C-0` adjust or reset the Cocoa type size.
`M-x text-scale-adjust` accepts a signed point count, with zero for reset.
The size is shared across the Cocoa editor and its embedded terminal.
When running with `-nw`, set the font in your terminal application.

Type part of a command name to filter as you go. An exact name ranks
first. Press Return on an empty prompt to browse commands or enter
`2 duplicate` to pass a count. The names omit `chez-edit-`.
For a `"selection"` argument an empty response uses the active region.
`M-/` in a source buffer takes a prefix of up to 128 scalars at the end of an identifier
in a source buffer. It adds Chez exports to Scheme project definitions,
deduplicates names and inserts the chosen suffix as one undoable edit.
This is lexical completion. Imports and local scope are not resolved.

In text and Org, `M-/` runs `dabbrev-expand`. Repeating it searches earlier
words nearest first, then later words and other small open files in the
same mode. When there are no more choices the original prefix returns.
Each change takes one undo. A different motion ends the cycle. Searches
read at most 262,144 characters on each side and another 262,144 across
eligible peers. Use `(set-default! 'dabbrev-check-other-buffers #f)` to
stay in the current buffer. Matching follows `case-fold-search` by default.
Set `dabbrev-case-fold-search` to `#f` for exact matching, or set
`dabbrev-case-replace` to `#f` to keep each match's original spelling.

`C-x z` repeats the last command or insertion. Press `z` again to repeat
with the same count. Another key, including `C-g`, ends the sequence.
If a character or line motion reaches a buffer edge and cannot move,
repeat stops and the next `z` inserts text. Pasted text stays literal.

Save As requires a new destination. It retains point, history and
navigation identity. Save All checks for unnamed edits, changed disk
content and failing before-save hooks before writing. For several files it
checkpoints their drafts when recovery is enabled, encodes and flushes all
replacements to sibling temporary files, then rechecks each destination
before publishing. An unwritable target or an encoding failure leaves all
originals intact. Growing files go first so an ordinary refile writes the
destination before removing the source. Each rename is separate. A late
conflict or interruption can leave a partially published batch. The error
reports the number saved. Check both files before repeating a move.
Retry Save All to write only outstanding changes. Launch `revemacs --recover`
without paths to recover an available untitled draft. See
[draft storage](#recovering-standalone-sessions) for privacy and timing.

The interactive shell starts in the current project using `$SHELL`
or `/bin/sh`. The two front ends use a PTY and the native VT grid.
Hide the session to resume editing and reopen it with the same shortcut.
Each project keeps its own shell and working directory until `exit`
or editor shutdown. Hidden PTYs continue to drain. A shell can keep a
process running while a second project uses a different shell. Shift-PageUp and
Shift-PageDown browse bounded history. The Cocoa terminal also accepts
the scroll wheel. Typing returns to the live viewport. Alternate-screen
programs receive the shifted page keys directly. Use the separate [build commands](#compile-test-and-run-without-compileel)
for retained logs and jumping to errors.

Live shells, REPLs and debuggers appear in `C-x b`, `C-c b`, Ibuffer
(`C-x C-b`) and the project's buffer lists. Select a terminal and press
Return to resume its process, even from another project. Bulk save and
close commands apply to documents. Use `exit` to end a shell.

In Cocoa, drag to select terminal output, double-click a word or
triple-click a row. ⌘A selects the screen and scrollback, ⌘C copies,
and ⌘V pastes. Control-C still interrupts the running program. ⌘B
opens the buffer picker. The terminal uses the focused editor's theme
and cursor shape. With `-nw`, use the host terminal's mouse selection.

## Codex and region proposals

### Talk to Codex

From a local project, run `M-x codex` or `M-x codex-other-window`.
Rev opens a searchable, read-only `*Codex: project*` buffer using
the server's login and model settings. Wait for **Ready**. The same
commands work in a window and in `-nw`. Run `M-x codex-server-status`
to check for a shared server without starting one or opening a thread.

On macOS and Linux, Rev first tries the existing Codex control socket
under `CODEX_HOME` (default `~/.codex`) using Python 3. If unavailable,
Rev starts a private `codex app-server --stdio` from PATH. Windows starts
the private server directly. The heading shows the model and `shared`,
`private` or `custom`. Other clients' stdio pipes are private to them.

Windows on the same project reuse one conversation. Killing the chat,
reloading the profile or quitting Rev releases its connection and stops
its private child. An existing shared server manages its own lifetime.
Interrupt an active turn before disconnecting to request cancellation.

| In the conversation | Action |
| --- | --- |
| `RET` | Ask a question in the minibuffer |
| `c` | Compose several lines in a draft. `C-c C-c` sends it and `C-c C-k` discards it |
| `C-c C-k` | Interrupt the current turn |
| `p`, `n` | Visit earlier or later questions |
| `w` | Copy the last completed reply or plan without display wrapping. Yank with `C-y` |
| `W` | Copy the last complete fenced code block from that reply |
| `G` | Go to the latest reply and follow new output |
| `?` | Show the project path, connection and keys. Return with `q` |
| `q` | Return to source and keep the chat open |
| `g` | After disconnection, start a fresh thread. Previous messages stay local |
| `C-x k` | Close the conversation and release the connection |

To include unsaved text, select it in the source and run
`M-x codex-compose-region`. Edit the draft before sending. Opening
the conversation sends the working directory to the local server.
Rev does not attach buffer contents automatically. Codex can read files
from disk and contact its configured services. Review project instructions,
plugins and MCP settings before using it with sensitive data.

This client uses app-server v2 with one ephemeral
thread per local project, up to four connected chats. It checks for
a read-only sandbox with escalation disabled and declines server requests
for additional permissions. It supports one turn at a time, streaming
answers, plan items, command summaries and interruption. It has no login
UI, saved thread browser or approval UI.
The transcript keeps up to 512 entries and 262144 characters of message
text. Moving away from the end pauses following. An active region defers
refresh until you clear it with `C-g`.

### Chat directly with a model

[Configure a chat model](EXTENSIONS.md#model-connections), reload the
profile with `C-c , R`, then run `M-x agent-chat` or
`M-x agent-chat-other-window`. Use the same keys as above. To include
a selection, run `M-x agent-chat-region` from source and edit the draft.
The separate `*Agent: project*` buffer uses the configured endpoint
directly. Each send includes your draft and up to eight complete exchanges
from this conversation (131072 history characters). Rev excludes the
source file, project path and interrupted or failed turns. Kill the
chat buffer to start over with an empty history.

### Ask about the running editor

Use `M-x agent` to open the project conversation beside the source.
From Workbench press `j` to use the document that opened the dashboard.
The first visit opens Ask. Rev remembers the project's last Ask, Plan
or Agent role until you quit, even if you kill the conversation buffer.

For a direct question, run `M-x agent-ask` in the source, type “What
does this function do?” in the minibuffer and press `RET`. The prompt
shows the scope, character count, source and model. An active selection
provides the text. Otherwise Rev uses the whole accessible buffer,
including unsaved edits. Clear a selection with `C-g` before asking to
include the whole buffer. By default, type `yes` and press `RET` to
confirm. The answer appears beside the source. Cancelling the prompt
leaves the chat untouched.

To skip the extra question, evaluate
`(set-default! 'agent-confirm-send #f)` with `M-:`. Use `'buffer`
instead of `#f` to confirm only when no selection is active.
[Save this preference in your profile](EXTENSIONS.md#confirming-source-text).
To preview the text first, open `M-x agent`, press `1` for Ask, then
`v` to preview and `q` to return.

Try `2` and ask “Plan how to show relative
line numbers and indentation guides here.” To try the plan, press `d`,
edit the draft and send it with `C-c C-c`. Check the source name and
the values in the review before pressing `y`. Press `u` to restore them.

| Key in the Agent buffer | Command | Effect |
| --- | --- | --- |
| `1` | `agent-select-ask` | Switch to Ask without prompting. Read-only |
| `2` | `agent-plan` | Request a written plan. Read-only |
| `3` | `agent-act` | Request a runtime change for review |
| `TAB` | `agent-cycle` | Cycle roles in the same transcript |
| `i` | `agent-inspect` | Show the source settings locally |
| `v` | `agent-preview-text` | Preview source text locally |
| `t` | `agent-toggle-text` | Include or omit source text for chat messages and drafts |
| `d` | `agent-handoff` | Copy the last Ask or Plan reply to an unsent Agent draft |
| `s` | `agent-scheme` | Request a Scheme draft from the Agent model |
| `e` | `agent-review-scheme` | Open an editable copy of the pending Scheme proposal |
| `y`, `r` | `agent-apply`, `agent-reject` | Apply the displayed changes together or discard them |
| `u` | `agent-undo` | Undo the last applied runtime change |

The selected role is in brackets. Switching roles sends nothing and
discards a pending proposal. Interrupt a running turn first with
`C-c C-k`. To change the target, return to source with `q`, select another
buffer and run `M-x agent` there. `M-x agent-chat` resumes plain chat.
You can also enter the three roles from plain chat with `1`, `2` or `3`.

Ask offers to attach the current selection, or the accessible buffer
when there is no selection. This includes unsaved edits and respects
narrowing. Select a smaller region above 65536 characters. Declining
confirmation cancels the entire request. For a state-only question use
`t` in the chat until the footer reads “State only”, then press `RET`.
The direct `M-x agent-ask` command always includes text, independently
of this toggle. Avoid sending buffers containing credentials.
Plan and Agent start with state only. Use `3 t s` if the Scheme writer
needs to read the source. Source-bearing turns and Scheme drafts stay
out of automatic conversation history. A reply can quote source text.
Review what you hand off with `d` before sending it to a second model.

Each role sends a fresh snapshot with your prompt. It includes major
mode, point, selection length, visible character count, modified,
read-only and narrowing flags, window count, registered capability names,
types and descriptions and the settings below including which are
buffer-local. The snapshot excludes file names and paths. Source text
is a separate attachment. Anything you type or copy into a message draft
is included when you send it. History resets on a change of source or
model registration and when entering or leaving plain chat. Earlier
turns remain visible locally.

Agent can set buffer-local `display-line-numbers`,
`display-line-numbers-width`, `fill-column`, `indent-tabs-mode`,
`electric-indent-mode`, `electric-pair-mode`, `syntax-highlighting`,
`show-paren-mode`, `indent-bars-mode`, `whitespace-mode`,
`which-function-mode` and `auto-fill-mode`. A separate proposal can
split the source window to the right or below, or balance the windows.
For a hidden source the split shows it beside the conversation.
The built-in settings and window actions have no file writes or shell access.
Rev checks the source and layout again on approval. After a change,
ask for a fresh proposal. Undo restores the previous local bindings
or inheritance and refuses to overwrite subsequent manual changes.

### Review Scheme or invoke a registered capability

For frequent actions, [register a Scheme handler](EXTENSIONS.md#agent-capabilities)
in your trusted profile. In Agent, request it with `RET`, check the name,
argument and description, then press `y` to call the handler in the source
buffer or `r` to reject it. A changed registration expires the proposal.

For a one-off action press `s` in the conversation. Try “Draft Scheme
that sets my local fill column to 83.” Press `e` to inspect and edit the
entire draft. Use `C-c C-k` to discard it. To run it, press `C-c C-c` and
type `yes`. Rev evaluates the reviewed text with the source buffer current.
Ordinary replies cannot propose executable Scheme. The `y` key never
evaluates a Scheme draft.

**Read every form before confirming.** Scheme runs with the same access
as `M-:`, including files, processes and the network. Registered handlers
are trusted profile code too. Neither has general rollback through `u`.
Results are local and are not automatically sent back to the model.

### Try an agent on a selection

1. In a writable local file, run `M-x agent-mode`. The mode line adds
   `Agent` and the source keeps its major mode. No tool starts.
2. Select up to 65536 characters in the widened buffer. Use
   `M-x agent-plan-region` and write an instruction or a plan.
   `C-c C-v` previews the region and metadata. Press `q` to return.
3. Optionally press `C-c C-p` to request a plan. Edit the result or
   use `C-y` to bring in a plan from elsewhere, including a Codex reply.
4. Press `C-c C-c` to request a replacement. Each stage asks before
   sending the selected text, metadata and current draft to its configured
   program. Stay in the plan until the response arrives. `C-g` cancels a
   pending process. `C-c C-k` discards the plan.
5. In `*Proposal*`, inspect the diff. Press `q` to reject it or
   `C-c C-c` to apply it as one unsaved edit. `C-x u` undoes that edit.

Both programs are optional and off by default. See the
[adapter example and permission boundaries](EXTENSIONS.md#region-proposal-adapters).

## Offline manuals

Use `C-h i` to browse the bundled Rev guides or `C-h r` for the editor
manual. The directory also lists installed UTF-8 `.info` and `.info.gz`
manuals, including manuals with numbered parts. Search paths come from
`Info-directory-list`, then `INFOPATH`, then standard installation
directories. Use absolute paths in your profile, for example

```scheme
(import (cf extensions))
(set-default! 'Info-directory-list '("/opt/local/share/info"))
```

Use `m` for menu items, `TAB` or `S-TAB` to visit references and `RET`
to follow a reference. Use `n`, `p`, `u`, `t` and `d` for next, previous,
up, top and directory. Jump with `g` and a node such as `(rev-org)Agenda`.
Use `s` and `}` to find text in this manual, `i` to filter nodes and
index terms, `l` and `r` for history and `q` to return to your document.
The reader supports single-line references, with 16 MiB available for
one expanded manual. It displays files as text and never evaluates them.

## Local clients

For external AI agents, `out/daily/revemacs --mcp [WORKSPACE_ROOT]` starts an
MCP JSON-RPC 2.0 server over stdio with revision-checked reads, symbol listing,
project search, atomic multi-file edits (`apply_edits`), one-step workspace undo
(`undo_transaction`), and budgeted read-only Scheme evaluation (`eval_scheme`).
All paths are confined to `WORKSPACE_ROOT` and `.git` metadata is refused.

For MCP `read_document` and editor `buffer/read`, `start_line` and
`end_line` count from one and include both endpoints. Providing just
`end_line` reads from the beginning through that line. A start below
one or an end before the start is an error. Omit both to read the
whole document. The revision describes the entire document.

To review edits from several tools, give MCP `prepare_proposal` the
`path`, the `expected_revision` returned by `read_document` and an
`edits` array. Each edit has an `author`, zero-based Unicode scalar
`start`, exclusive `end` and replacement `text`. Give the returned JSON
object to editor RPC `proposal/open` or save it for
`M-x review-proposal-file`. It includes the file's full base text.
Keep it as private as the document. Preparing it makes no edits.

For separate batches, open the first JSON file and press `A`
(`proposal-add-file`) in `*Proposal*` to add the next file. Tools
using the editor RPC can share the `review_id` returned by
`proposal/open`. For example, given two MCP results and a client that
returns each RPC result object, send both to the same editor session.

~~~python
review = rpc("proposal/open", first)
rpc("proposal/append", {"review_id": review["review_id"], "files": second["files"]})
~~~

Each `proposal/open` starts a separate review. Appending updates the
specified review even while you edit another buffer. Its ID expires
when the review closes. Later batches can add files. For a file already
in the review, use the same `base_text` and revision. Use a distinct
`author` for each tool. Replaying the same edits has no effect. Different
overlapping edits from the same author or a mismatched base reject
the entire batch. The previous preview stays available.

In `*Proposal*`, independent changes start selected. If you have also
edited a range, the preview shows its base, current text and each
tool's suggestion. Leave all alternatives unchecked to keep your text.
Use `n` and `p` to move, `SPC` to select one version, `a` to select
independent changes and `u` to reject all suggestions. `C-c C-c` checks
the reviewed revisions and applies only the checked rows to the buffers
in one undo step, even if some choices are pending. Save separately to
write the changes to disk.

For proposals with `base_text`, the header counts pending decisions.
Three alternatives for the same word count as one. Use `TAB` and
`S-TAB` to cycle through pending ranges across files. Within a range,
compare alternatives with `n` and `p`. Press `SPC` on the version you
want, or `k` to mark the range `Kept` and jump to the next pending
decision. You can still revisit it with `n` or `p`. The bulk command
`a` reselects all independent changes and leaves conflicts alone.

Appended suggestions start unchecked. Identical results share one row
with all contributors. If a second tool challenges an independent
change, both alternatives start unchecked. Unaffected choices survive.
A new alternative makes a range pending again, even if you previously
kept your text. Replaying the same batch preserves your decision.

If someone edits the document during review, press `g`
(`proposal-refresh`). Rev compares the original suggestions with the
current buffers and reads unopened files from disk. It keeps your
choices when only the offsets moved. For example, adding a line above
a conflict preserves your choice. Editing the disputed word clears it.
Check the rows marked `Changed` with `SPC`. Point moves to the first new
choice. Suggestions already present disappear. Press `C-c C-c` to apply
or `q` to cancel. Refresh alone makes no edits.

Refresh uses the proposal you opened, even if its JSON file changes.
If another program changed the copy on disk since Rev last read or
saved an open file, resolve that difference first. Closing or renaming
the target buffer requires reopening the proposal. Only entries with
`base_text` can follow source edits. If a plain entry changes, request
a fresh proposal.

Start a service with `M-x server-start` or an interactive launch such as
`revemacs --gui --server=work`. The bundle includes its client beside the
editor in `Contents/MacOS`. The installed prefix includes both in `bin`.
For a standalone terminal service, use the following commands.

~~~sh
out/daily/revemacs -nw --daemon=work
out/daily/emacsclient -s work --ping
out/daily/emacsclient -s work -t +12:3 notes.org
out/daily/emacsclient -s work --shutdown
~~~

Use `--fg-daemon` to stay in the foreground under a supervisor. A Cocoa
daemon starts hidden. A file visit or `-c` presents a window. A terminal
daemon accepts one attached `-t` client at a time. `C-x C-c` detaches it
and leaves open buffers in memory. A later attachment can resume them.
POSIX terminal hosts wait on the server and keyboard together between
commands. A file prompt, partial key sequence or composition keeps the
keyboard until it completes or is cancelled. Pipelined requests on one
connection keep their order and yield to other ready clients.

For JSON-RPC, allow up to 16 MiB per encoded response including its
newline. Split a large `buffer/read` into line or character ranges and
check that each part still has the same revision. A slow connection
retains one response in progress. The editor disconnects it after two
seconds without write progress. `session/changed` reports current state,
so intermediate snapshots can coalesce while a response is blocked.
An inactive subscriber is removed when the connection closes. Reconnect,
subscribe again and read the current state before resuming edits.

GUI and terminal hosts are separate. Both handle file visits from the
command line, including `-n` to return after opening, `-c` for a new frame
and `+LINE[:COLUMN]` before each file. Both coordinates start at one.
Use `C-x #` to finish each waiting file. Confirm saving if prompted.
Killing a visited buffer releases its waiting clients. Daemon shutdown
refuses to discard changed documents.

`M-x server-status` shows the socket and waiter count. The default
socket is `/tmp/rev-emacs-UID/server`. Pick another local name with
`REV_EMACS_SOCKET_NAME` or `-s NAME` on the client. GNU emacsclient can
also send file requests with `-s` and the absolute socket path. Remote
connections, arbitrary environment settings and `--eval` are unsupported.
`M-x server-stop` stops a service started in an interactive editor.

## Workspaces and window history

Use the Workbench `C-c w` prefix or the Cocoa Window menu. Press
`C-c w ?` to filter the available suffixes and run the selected command.

| Operation | Terminal | Cocoa |
| --- | --- | --- |
| New / next frame | C-x 5 2 / C-x 5 o | New / Other Frame |
| File / buffer in another frame | C-x 5 f / C-x 5 b | C-x 5 f / C-x 5 b |
| Close frame / close other frames | C-x 5 0 / C-x 5 1 | Close Frame / Close Other Frames |
| Mirror the active pane below | C-x 2 or C-c w s | ⌘2 |
| Show the next buffer on the first split | C-c w 2 | C-c w 2 |
| Mirror the active pane on the right | C-c w v or C-x 3 | ⌘3 |
| Focus next pane in tree order | C-c w w or C-x o | ⌘⇧E or click |
| Close a pane and leave the buffer open | C-c w d or C-x 0 | Close Pane |
| Keep only this pane | C-c w o or C-x 1 | ⌘1 |
| Balance child sizes at each split | C-c w b | Balance Panes |
| Undo / redo a layout change | C-c w u / C-c w r | ⌘[ / Redo Layout |
| Switch between projects with open files | C-c w p or C-x t p | Switch Open Project |
| Save / restore the current project's layout | C-c w S / C-c w R | Save / Restore Project Layout |

`C-x 2` always mirrors the current buffer. Further splits nest under the
active pane. Each live pane has its own point, mark and scroll position.
Selecting a visible buffer focuses its view. Text edits and undo update
the markers of other views. Replacement, save, recovery and undo count
each buffer once. Closing a buffer removes all its views. A history
frame predating a split initializes the new view from the recorded
cursor. Layout history remembers up to 32 split trees and their focused
pane. Restoring a removed view can initialize its cursor from the
buffer. Restored layouts start with equal divider proportions.

Frames are separate Cocoa windows or switchable terminal layouts. Up
to 32 frames share a workspace, with independent tabs, split trees and
selections. Hidden tabs keep their own point and mark as edits move
text in a shared buffer. `M-x desktop-save` records local file paths,
encodings, empty named buffers, frames, tabs, splits and point and mark
in every tab. Win32 and GTK also record adjusted divider proportions.
`desktop-read` restores them in this session and skips unavailable
files. `desktop-remove` forgets the saved layout. `desktop-save-mode`
enables saving on exit. To restore automatically when starting with no
files, enable it in your profile. The desktop contains no document text
or undo history. Recover unsaved edits separately with `M-x recover-file`
or `--recover`.

For several layouts, run `M-x desktop-save-as` and enter a name such
as `Review` or `写作`. Use `desktop-switch` to pick one, even after a
restart. A named layout records only documents shown in its frames
and tabs. Switching leaves other buffers open, including their unsaved
edits and undo history. If all its files are missing, the current layout
stays in place. Saving the same name again or using `desktop-delete`
asks for confirmation. Names stay inside the editor state file.

Existing profiles keep their automatic desktop and key bindings.
`desktop-save-mode` continues to write the separate startup layout.
Each state file can hold up to 2 MiB of UTF-8 metadata. With
`CHEZ_EDITOR_STATE=off`, layouts last for this session only. To bind
a desktop picker in `init.scm`, import `(cf extensions)` and add
`(global-set-key! "C-c w D" 'desktop-switch)` after your defaults.

There is no fixed buffer count. Available memory, file handles and
draft locks still constrain a session. Split commands allow 128 visible
panes. If a terminal cannot fit the tree it shows the focused view alone.
Project switching remembers the departing layout in memory and leaves
other buffers open. Use Git roots or `.chez-project` markers to group files.

Saving a layout is explicit. Under `CHEZ_EDITOR_STATE` the private
`layout-*/windows` file stores absolute paths in plaintext, the split
directions, adjusted proportions and the focused pane. Scratch buffers and files without a
saved path cannot be recorded. Save files first. A saved layout omits
text and selections. It does not replace draft
recovery. Restoring from a file in that project reuses open buffers and
rejects missing files. With `CHEZ_EDITOR_STATE=off` use in-memory history.

## Language tools

### Major modes

`M-x` lists every major mode registered by the active profile. Try
`org-mode`, `text-mode`, `fundamental-mode`, `scheme-mode`, `emacs-lisp-mode`,
`sh-mode`, `python-mode`, `js-mode`, `makefile-mode` or `markdown-mode`.
Selecting a mode changes editing behavior and highlighting for the
current buffer without changing its text or file name. `normal-mode`
or `set-auto-mode` restores automatic selection. A profile reload keeps an
explicit mode while its declaration exists. Save As applies the new
path's rules. See [custom modes](EXTENSIONS.md#major-modes).

Markdown files (`.md`, `.markdown`, `.mdown`, `.mkd`, `.mkdn`) use
`markdown-mode`. `M-x gfm-mode` selects the same built-in mode.
With electric indentation enabled, `RET` continues a list or blockquote,
increments ordered markers and clears the new checkbox. Press it on an
empty marker to leave the list. `M-RET` starts a list or splits an item.
The editor and highlighter track the width and nesting of code fences
so examples in a quoted code block stay literal. Use `M-g i` to jump to
an ATX or Setext heading.

At the start of the file, a YAML mapping between `---` lines or TOML
assignments between `+++` lines receive their own syntax colors.
YAML can also end with `...`. Use a blank line after a leading horizontal
rule to separate it from a paragraph that looks like metadata. Markdown
commands skip this metadata, HTML comment blocks, raw `pre`, `script`,
`style` and `textarea` blocks, and math between standalone `$$` lines.

`M-q` (`markdown-fill-paragraph`) reflows a paragraph or selected
prose at the display width set by `C-x f`. It keeps adjacent list
items separate and aligns continuation text under the first word,
including inside nested quotes and tasks. Links, inline code and hard
breaks keep their spelling. Headings, reference definitions, tables
and fenced blocks stay in place. Use `M-x fill-region` for a selection
and `C-x u` to undo all its changes together.

For automatic wrapping as you type, add these mode defaults after
`(editor-defaults!)` in `init.scm`. Automatic filling skips lines with
potential table cells or incomplete links and code spans.

```scheme
(import (cf extensions))
(mode-default! 'markdown 'fill-column 76)
(mode-default! 'markdown 'auto-fill-mode #t)
```

In Markdown and [Scribble](#scribble), press `TAB` on a heading to fold
its section, reveal the immediate children and expand the section.
`S-TAB` cycles between top-level headings, all headings and all text.
In Markdown tables these keys still move between cells. `C-c C-a`
reveals everything. `C-c C-n` and `C-c C-p` skip hidden headings.
From inside a section, use `M-x outline-hide-subtree`,
`outline-show-children` or `outline-show-subtree`. These commands
change the display without changing the document or its undo history.

Fences tagged `scheme`, `racket`, `ocaml`, `python`, `cpp` and other
recognized source languages use the same syntax colors as the editor.
Definitions in examples stay out of the heading index. Quoted and
unrecognized blocks use a single code face in Markdown.

Place point anywhere in a closed fence and use `C-c '` to edit its
contents in a separate buffer. Tags such as `racket`, `scm`, `ocaml`
and `{.ocaml}` choose a built-in source mode. An unknown tag selects
Fundamental mode. No language tag starts a program. Use `C-x C-s` to
apply the current edits to the Markdown buffer and continue editing.
Finish with `C-c '` or `C-c C-c`. Use `C-c C-k` to discard unapplied
changes. Save the parent separately to write its file.

Each apply is one undo step. The editor preserves quote prefixes and
line endings, and lengthens the fence if your code could close it.
If the parent changed while you were editing, the source buffer stays
open so you can copy the code out. See the
[Markdown keys](KEYS.md#markdown-and-gfm) for formatting and tasks.

Use `C-c |` on a blank line to insert a table. Enter `3x2` for three
columns and two body rows. With complete tab-separated lines selected,
the same key converts them to a table using the first row as the header.
Use `C-c C-c` to align an existing table. A matching header and delimiter
row are required. Escaped pipes and pipes inside code spans stay in
their cells. Alignment adds outer pipes, keeps quote prefixes and
accounts for wide characters.

Use `TAB` and `S-TAB` to visit cells. `RET` moves down one row in
the same column. Both forward motions add a row at the end. `M-RET`
inserts a row below point. Use `C-c C-t` followed by an arrow to move
the row or column, or `a` to change column alignment.

`M-n` and `M-p` visit links outside code, including inline images,
references and web addresses. `C-c C-j` jumps between a reference
and its definition. Labels ignore case and runs of spaces. Use
`C-c C-o` to follow a link and `M-,` to return. A link to an existing
local file resolves relative to the document, including file names
with escaped parentheses and percent-encoded UTF-8. A fragment such
as `#quick-start` jumps to a heading. Repeated headings use `-1`,
`-2` and so on. Use `#L42` for a line number. An open file's unsaved
edits participate in lookup. Web links ask for confirmation through
[Browse URL](#opening-urls). Remote files can only jump within the
same buffer.

On visit, a recognized `#!` interpreter takes precedence over the file
name. This works with direct paths, versioned Python names and forms
such as `#!/usr/bin/env -S python3 -u`. The editor only reads the first
line. It never runs the interpreter. After editing that line use
`M-x normal-mode` to check it again.

`.toml` files use the built-in `toml-mode`. Use `M-g i` to jump to a
table or array of tables. Quoted keys, multiline strings, comments
and numbers have built-in highlighting. `M-x toml-ts-mode` requests
the optional grammar and reports when the Scheme scanner is in use.

Use `M-x cc-mode` for a C family picker or run `c-mode`, `c++-mode`,
`objc-mode`, `objc++-mode`, `java-mode`, `csharp-mode`, `awk-mode`,
`idl-mode` or `pike-mode` directly. For a `.h` file the default profile
checks the first 65,536 characters for C++ declarations or includes,
excluding comments and strings. Run `c-or-c++-mode` to repeat this
check on accessible text. `c-ts-mode`
and `c++-ts-mode` use the same configured parser as their ordinary
counterparts. Check the active backend with `C-c l i`.

In C family modes, `TAB` reindents the current line or the selected
lines. `C-M-\` also reindents a region. The scanner tracks nested
delimiters, unbraced conditionals and switch labels. C++ rules also
cover member initializer lists, lambdas, chained calls and stream
operators. The scanner masks quoted strings and comments and looks back up to
32,768 characters for context. For project-specific formatting use
`C-c l f` with a configured formatter. See [comment commands](#comment-commands)
for `M-;` and `C-c C-c`.

`M-x` includes every major mode registered by the active profile.
`diff-mode` binds `M-n` / `M-p` to hunk navigation and `M-N` / `M-P`
to file navigation. `outline-mode` supports heading navigation and
folding. `special-mode` makes the current buffer read-only and binds
`q` to return to another buffer. `C-x C-q` toggles read-only status.
`M-x normal-mode` restores file-based mode selection. Language modes
provide editing rules and syntax support independently of external
language servers and compilers. `lisp-interaction-mode` edits Lisp
source. The extension and evaluation language is Chez Scheme.

### XML elements

In `nxml-mode`, use `M-g i` to jump to an element. The index shows
nesting and ignores tag-like text inside comments, CDATA, processing
instructions and declarations. Load **imenu-list** from `M-x list-packages`
for an outline with source preview.

Load **nxml-tools** on the same page for these commands.

| Command | Action |
| --- | --- |
| `nxml-insert-element` | Insert a tag pair and place point inside it. |
| `nxml-wrap-region` | Wrap selected text or complete siblings and keep the content selected. |
| `nxml-rename-element` | Rename both tags of the enclosing element, or the name of an empty element. |
| `nxml-finish-element` | Insert a closing tag for the innermost open element. |
| `nxml-mark-element` | Select the enclosing element. Repeat to select its parent. |
| `nxml-expand-region` | Grow a selection from attribute value to quoted value, attribute, tag and enclosing elements. |

For example, select `one <b/> two` in `<p>one <b/> two</p>` and run
`M-x nxml-wrap-region` with `em`. The result is
`<p><em>one <b/> two</em></p>`. One undo removes both new tags.
The commands check nesting and refuse to split a tag or a character
reference. For an unfinished pair, use `nxml-finish-element` first.
Names may include a namespace prefix. Supply any needed namespace
declarations yourself. The scanner skips DTD contents and does not
expand entities, validate against a schema or infer required attributes.

Custom Imenu providers and key bindings keep precedence. Existing
profiles need no changes. For persistent commands, add the following
after `(editor-defaults!)` in `init.scm`. Choose unused keys if you
already have XML bindings.

~~~scheme
(import (cf extensions))
(register-bundled-package! 'nxml-tools)
(mode-set-key! 'xml "C-c x w" 'nxml-wrap-region)
(mode-set-key! 'xml "C-c x r" 'nxml-rename-element)
~~~

### Comment commands

With a selection, `M-;` toggles comments on the selected text. Use
`M-2 M-;` to add two layers, or `M-- 2 M-;` to remove up to two.
OCaml wraps a block in one pair of `(* … *)` delimiters. Markdown,
HTML, SGML and XML use `<!-- … -->`, and CSS uses `/* … */`. The
editor rejects nested delimiters in formats that cannot nest them.

`C-x C-;` toggles complete lines. In a terminal that cannot send
Control-semicolon, use `M-x comment-line`. Without a selection,
`M-3 C-x C-;` starts on this line and changes three lines. A negative
argument changes preceding lines and keeps subsequent repetitions
moving backwards.

Use `comment-region` (`C-c C-c` in C family modes), `uncomment-region`
and `comment-or-uncomment-region` to add, remove or toggle delimiters.
They also accept an inactive mark. Use `C-SPC`, move point and press
`C-g` to leave a mark without selecting text.

Without a selection, `M-;` creates or aligns a comment and moves point
inside it. To port Elisp's `(setq-local comment-column 48)` to a Scheme
mode default, put `(mode-default! 'racket 'comment-column 48)` in your
profile after importing `(cf extensions)`. The default is 40 display
columns for Scheme and Racket, 32 for other modes.

`C-u M-;` or `M-x comment-kill` cuts a comment and the spaces or tabs
before it. Use `C-e C-y M-;` to place it on another line and realign
it. A numeric argument visits that many lines and collects the first
complete comment on each line into one kill ring entry. Partial
multi-line comments stay in place.

### Indentation and electric pairs

In Scheme and Racket, `TAB` aligns the current line or selection.
`C-M-\` indents the region and `C-M-q` indents the enclosing form.
Each command makes one undoable edit. Indentation tracks the first
argument of a call, the body of a binding or loop and the matching
opening delimiter. It preserves the contents of multiline strings,
here strings and block comments. `RET` and `TAB` reuse the parser state
of unchanged lines. Other Lisp modes inspect a bounded prefix.

Python mode infers the indentation step from block headers and bodies
in the first 65,536 characters. It skips comment lines and alignment
inside parentheses. `RET`, `TAB` and indentation shifts use that
buffer's step, including literal tabs for tab-indented suites. Without
evidence the default is four spaces. To override it from Scheme use
`(set-local! 'python-indent-offset 2)` in the Python buffer. To keep a
fixed default, use `(mode-default! 'python 'python-indent-offset 4)`.
The default pair mode inserts matching delimiters, surrounds selections
and skips an existing closer. In Scheme, Racket and OCaml, typing and
backspacing inside a comment or string affects one character at a time.
You can still type over a closing quote or the end of an OCaml comment
or tagged string. Press `C-q` before a literal character.
Toggle these behaviors in the current buffer with `M-x electric-pair-mode`
and `M-x electric-indent-mode`. `M-x indent-tabs-mode` switches plain
text Tab between spaces and a literal tab. See [keys](KEYS.md).

### Whitespace

Use `M-x indent-bars-mode` to show a vertical guide at the start of
each complete indentation level. Tabs advance to the next eight-column
stop. A terminal tab arrow takes precedence if it shares a cell with
a guide. Text, selection and indentation commands are unchanged.
[Choose a spacing or enable guides for a language](EXTENSIONS.md#indentation-guides).

`M-x whitespace-mode` shows tabs, spaces before tabs, trailing space,
text beyond column 80 and a missing final newline. Use
`M-x whitespace-toggle-options` to change a style in this buffer.
`global-whitespace-mode` and `global-whitespace-toggle-options` change
the defaults. Buffer and major mode overrides still take precedence.

Use `M-x whitespace-newline-mode` for return marks alone, or
`global-whitespace-newline-mode` to enable them by default. CRLF
gets one mark. An unterminated last line gets none. The `tab-mark`
style draws an arrow inside each tab. Add `space-mark` to see
ordinary and nonbreaking spaces as a dot and a small circle.

To see only trailing spaces and tabs use `M-x toggle-trailing-whitespace`.
This leaves the end of the line unmarked while you type there. The
`trailing` style of Whitespace mode also marks the line at point.
Neither display option edits or saves text. See the
[Scheme settings](EXTENSIONS.md#whitespace-mode) for style names and
the equivalent of Elisp's `show-trailing-whitespace`.

Run `M-x tabify` or `M-x untabify` on a region or the accessible buffer.
Both count display columns from the start of each line, with stops every
eight columns. `M-x whitespace-cleanup` normalizes leading indentation
according to `indent-tabs-mode` and removes trailing spaces and tabs.
It leaves Makefile and Markdown indentation alone and preserves two
spaces for Markdown hard breaks.

`M-x delete-trailing-whitespace` trims line ends, including hard breaks.
With no region, both cleanup commands also remove extra blank lines at
the end unless `delete-trailing-lines` is false. Neither command adds a
final newline. Press `C-x u` to undo the entire change.

To trim on save, enable `M-x delete-trailing-whitespace-mode` in the
current buffer. This runs after any configured formatter and before
`before-save` hooks. Widen a narrowed buffer first. Save All groups
the changes to all affected buffers into one undo step.

### Syntax and indexing

`M-x which-function` reports the current definition or heading.
`M-x which-function-mode` toggles this label globally. Each pane
uses its own point and restriction. Choose `mode`, `header` or
`mode-and-header` for [which-func-display](EXTENSIONS.md#which-function).
The Win32 and GTK header follows the active pane. On Terminal and
Cocoa, a two-line Org table guide takes priority over this header.

The project index, references, completion and `M-g i` use the current
source language. Scheme retains its form scanner. C, C++ and their
Objective-C counterparts share a
lookup domain. Project-wide diagnostics and the definition list can
include multiple languages. The fallback scanner recognizes common
declarations, strings, comments and delimiter errors. Lexical matches
can be ambiguous and the scanner cannot model every language construct.

CMake detects an installed static Tree-sitter library and headers. Set
`EMACS_CHEZ_TREESITTER=OFF` at configure time to omit this integration.
To opt into trusted grammar modules, start the editor with an absolute
`CHEZ_EDITOR_GRAMMARS` directory. For example, put a compatible
`libtree-sitter-python.dylib` there on macOS, `libtree-sitter-python.so`
on Linux or `libtree-sitter-python.dll` on Windows. A Windows build
can link a static MSVC runtime as described in [INSTALL](../INSTALL).
Check `(rev-feature? 'tree-sitter)` after importing `(cf extensions)`
to see whether the editor was built with the runtime. Existing profiles
keep their built-in syntax support. Choose `M-x c++-ts-mode` to check
which backend can load the configured C++ grammar.
Grammars execute native code. The editor never searches a
visited project for them. The last tree per language supports incremental
reparsing within the configured directory. Switching to an empty or
invalid directory cannot select an earlier directory's parser. Restart
after replacing a module in place. Changing the directory in a live
profile also updates pane highlights, Org source blocks and project
definitions on their next lookup, even if the buffer text did not change.
Missing modules, incompatible grammars,
input above 512 KiB of UTF-8
or more than 131,072 spans use the Scheme scanner. Check the backend for
the current buffer with `C-c l i`.

To exercise installed C++, Ruby and Swift modules, set
`EMACS_TEST_GRAMMAR_DIR` to a trusted absolute directory and run
`ctest --preset daily -V -R '^core\.chez-grammar$'`. The log lists each
tested module. Without that variable the test checks the fallback only.

| Action | Terminal | Cocoa Code menu |
| --- | --- | --- |
| Format unsaved text as one undo group | C-c l f | ⌘⇧Backslash |
| Format selected C-family lines locally | C-c l G | C-c l G |
| Show parser, definition count and first syntax issue | C-c l i | Syntax Information |
| Connect or synchronize open project sources | C-c l s | Connect Language Server |
| Restart / disconnect | C-c l r / C-c l k | Reconnect / Stop Server |
| Show type information | C-c l h | ⌘⇧U |
| Complete from local sources and a connected server | C-c l TAB | Complete from snippets, buffers and a connected server |
| Request server completion | C-c l / | Server Completion |
| Follow a project-local definition | C-c l . | Server Definition |
| Visit a server diagnostic | C-c l n | Server Diagnostics |
| Review a symbol rename | C-c l R | Review Server Rename |
| Choose a text change / quick fix | C-c l a / C-c l q | Review Code Actions / Quick Fix |
| Refactor a selection / fix all | C-c l e / C-c l x | Refactor Selection / Fix All |
| Organize imports | C-c l o | Organize Imports |
| Preview formatting of the buffer / region | C-c l F / C-c l g | Review Server Formatting / Review Region Formatting |
| Find declaration / implementation / type | C-c l D / C-c l I / C-c l t | Find Declaration / Find Implementation / Find Type Definition |
| Visit a reference / inspect a signature | C-c l u / C-c l ( | Server References / Signature Help |
| Search document / workspace symbols | C-c l S / C-c l w | Document Symbols / Workspace Symbols |
| Toggle inlay hints / semantic coloring | C-c l H / C-c l T | Toggle Inlay Hints / Toggle Semantic Tokens |
| Inspect incoming / outgoing calls | C-c l c / C-c l C | Incoming Calls / Outgoing Calls |
| Inspect supertypes / subtypes | C-c l y / C-c l Y | Supertypes / Subtypes |
| Check project structure without a server | C-c l d | Project → Check Sources |

### ElDoc

Pause in a call to see its signature and argument number. Scheme and
Racket understand incomplete calls, internal definitions, lambda forms
and named let. Racket also shows adjacent type annotations. OCaml
recognizes local declarations, operators and qualified names such as
`List.map`. Standard library signatures work offline. ElDoc scans the
accessible text without loading it or starting a language server.

`M-x eldoc-print-current-symbol-info` shows a summary on demand.
`M-x eldoc-doc-buffer` opens the full text in a searchable read-only
buffer, including preceding Scheme comments or OCamldoc when present.
Use `q` to return. These commands also work with automatic display off.

`M-x eldoc-mode` toggles idle display locally. `M-x global-eldoc-mode`
sets the default. Completion, command feedback and active selections
take priority. For types inferred by a running server use `C-c l (`.
See [ElDoc settings and providers](EXTENSIONS.md#eldoc).

### Completion while typing

In a code buffer, type at least two characters at the end of an
identifier and pause. In the terminal and in Windows, GTK and Cocoa
frames, press **Tab** to accept a visible suggestion or **Shift-Tab**
to cycle. Continue typing to refine the prefix. Acceptance takes one
undo. Binding `TAB`, `C-i` or `S-TAB` in a custom keymap suppresses
these suggestions. Explicit completion remains available.

The bundled profile enables idle completion. To switch it off, put
`(automatic-completion! #f)` before `profile-serve` in your personal
`init.scm` and reload with `C-c , R`.

Idle completion offers up to 24 matches from nearby text, small open
buffers and language built-ins. It collects words from up to 8,192
characters before point, 4,096 after point and four neighboring buffers
of at most 4,096 characters each in the same mode and directory.
It skips narrowed buffers and active selections. Within the first
1,048,576 characters, the Scheme, Racket, Scribble, Dune and OCaml
readers also check for comments and strings before offering a name.
Use `M-/` for a project search or `C-c l /` for an explicit server request.

In OCaml, type `List.` and use `C-c l TAB` to search the full list of
known members. `Data_store.quad` can complete to `Data_store.quadruple`
from a nearby `data_store.ml` or `data_store.mli`. Use `M-/` to include
unopened project files. Completion previews show the available
signatures of Scheme, Racket and OCaml built-ins.

Use `C-c l TAB` or `M-x completion-at-point` for an explicit picker combining
local names, [package sources](EXTENSIONS.md#completion-sources),
[profile snippets](EXTENSIONS.md#completion-snippets) and an
already connected server. It starts no language process. Search in any
word order across labels, details and documentation. Filtering covers the
whole response up to 20,000 candidates, with 200 matches shown at once.
The server's filter text is used only for matching. A text edit replaces
its specified range, including the suffix at point for an insert/replace
edit. Ranges must stay on the request line and respect UTF-16 boundaries.

Use `RET` to insert the selected candidate. With only one match the
command normally inserts it immediately. Prefix `C-c l TAB` or `C-c l /`
with `C-u` to see the picker even for one match. Press `C-j` in the list
for actions. Choose `p` to inspect the original text, replacement, source
and documentation, `w` to copy the replacement to the kill ring, `i` to
insert or `b` to return to the filtered list. Return on the first preview
row restores the query and selection. `C-g` cancels the whole completion.

Preview and copy use snippet defaults, including the first choice in a
choice field. Preview shows up to 1,024 characters on each side. Copy
keeps the entire replacement with the buffer's line endings. Neither
action applies imports or other edits. Inserting still prompts for fields
and reviews additional edits.

Additional edits to the same document, such as an import, require review.
The first choice cancels. Approve the whole group to accept up to 64
non-overlapping edits. Snippet fields are read before applying any text.
The main replacement and each additional edit preserve local CRLF endings
when a server sends a line feed by itself.
`C-g` cancels. `C-x u` undoes the completion and its extra edits together.
The editor ignores attached server commands. Unsupported snippet syntax
is skipped. The editor never evaluates template code.

### Tool configuration

Run `M-x check-health` in a project file to see the selected Eglot
server, formatter and other configured tools. It respects the
project's `eglot-server-program` and only displays the executable.
It also checks for a grammar file without loading native code.
Finding a program or grammar file does not verify its version or
compatibility. Press `g` to recheck or `l` for local Scheme packages.

Python, Ruby, Racket and Swift server discovery now happens on the
first lookup for that language. It uses the PATH from profile setup.
Reload with `C-c , R` after installing a new server. Existing
`editor-server!` overrides after `(editor-defaults!)` still win,
as do exact project settings. For an ordered list of alternatives
like an Elisp `eglot-server-programs` entry, add this to `init.scm`
after the defaults, with `(cf hooks)` imported.

```scheme
(editor-server-alternatives! 'python
  '("pyright-langserver" "--stdio") '("pylsp"))
```

The first available program is kept until the next profile reload.
If none is found, earlier rules still apply. To require a particular
program, use `(editor-server! 'python "/path/to/pylsp")`.

Import `(cf hooks)` and `(cf profile)` and call `(editor-defaults!)` for
the [default rules](cf/profile.scm). A minimal C rule is

```scheme
(editor-mode! 'c '(".c" ".h") "//" 2)
(editor-formatter! 'c "clang-format" "--assume-filename=%f")
(editor-server! 'c "clangd" "--background-index=false" "--enable-config=false")
```

The bundled formatter rules mirror Workbench's `buffer-format.el`.
Programs receive UTF-8 on stdin and arguments directly. `%f` expands
to the absolute path, `%d` to its parent and `%b` to its basename.
Explicit formatting and opt-in save rules run these tools. Use tools and projects
you trust. GUI launches inherit the application environment. Supply
an absolute program path if the tool is absent from that PATH. Missing programs, timeouts, invalid output and nonzero exit
leave edits untouched. Widen first. Formatting accepts up to 2,097,152
characters and 8 MiB output. `C-c l f` changes the buffer. The optional
[save rule](WORKBENCH.md#development-tools) also runs for Save As and Save
All. Formatting runs in the background. Wait for `Saved` before closing
or building. `C-g` cancels the newest task. A change to a target during
formatting cancels publication of the whole group. An external disk
change detected during preparation stops the save. Write operations are
guarded separately per file, including the final replacement check.

On Windows, a bare `clang-format` or `clangd` is resolved on `PATH`
first, then in `LLVMInstallDir`, `VSINSTALLDIR` and common LLVM and
Visual Studio installations under Program Files. This also works from
a desktop shortcut. Existing profiles keep their explicit paths.
To choose a specific version, add this after `(editor-defaults!)` in
`init.scm` and adjust the path for your installation.

```scheme
(editor-formatter! 'cpp "C:/LLVM/bin/clang-format.exe" "--assume-filename=%f")
(editor-server! 'cpp "C:/LLVM/bin/clangd.exe" "--enable-config=false")
```

### Format selected C and C++ lines

Select text and press `C-c l G` (`M-x clang-format-region`). This also
works in Objective-C and Objective-C++. The formatter reads the live
buffer, including unsaved text. The default profile uses the nearest
`.clang-format` and needs no server. A selection ending at the start
of a line excludes that line.

Changes within the selected lines apply as one undo step. Clang can
also reflow a surrounding statement or a whole function. In that case
inspect the diff in `*Proposal*`. Press `C-c C-c` to apply or `q` to
cancel. Neither command writes the file. An edit during formatting
or review invalidates the old result.

`C-c l f` still uses the configured whole-buffer formatter. With Clang
you can also use `M-x clang-format-buffer`. `C-c l g` still previews
a language server's range edits. Existing profiles need no changes.
For an Elisp `clang-format-executable` setting, use the
`editor-formatter!` example above in `init.scm`. The region command
recognizes `clang-format` and numbered executables like `clang-format-19`.
Custom wrappers keep their whole-buffer command.

### Debugging a local executable

Compile with debugging information, for example
`clang++ -g -std=c++20 main.cpp -o sample` in C-x p c.
For integrated source debugging, set a breakpoint with F9 on a saved
line, press F5 or `C-c l B`, select a trusted executable, and confirm
the launch. A prefix prompts for arguments as a JSON array, for example
`["--limit", "10", "file name"]`. This uses one local stdio Debug
Adapter Protocol session. Install `lldb-dap` on PATH or Xcode on macOS.
The fallback on other systems is a GDB build with a DAP interpreter.
You can select an adapter per major mode in your trusted Scheme profile.

```scheme
(editor-debug-adapter! 'cpp "/usr/bin/xcrun" "lldb-dap" "--repl-mode" "variable")
```

F10 steps over a call, F11 steps in, Shift-F11 returns to the caller,
and F5 continues. The selected execution line is highlighted. The editor
follows project sources only if you stayed in place and the source still
matches the saved version. Use `C-x C-a C-l` to return. If a saved file
changed, review its breakpoints before another launch. Use
`debug-clear-breakpoints` to reset the project's list. `debug-restart`
checks the executable again. Use `debug-start` to choose a rebuilt binary.

Under `C-x C-a`, use `l` to select a stack frame, `T` for threads, `v`
for locals, `V` for scopes, `B` for breakpoints, `W` for watches and `o`
for output. RET visits a location or expands a variable, `g` refreshes
the view, and `q` goes back. Only use expressions and breakpoint
conditions you trust. An adapter can evaluate them in the running
process. Watches repeat at each stop until removed with
`debug-remove-watch`. `C-x C-a q` terminates the program. This client
launches local programs, declines adapter-initiated commands and does
not attach to existing processes. Use the terminal route for programs
that need interactive stdin or debugger-specific commands.
Run `cmake --build --preset daily --target check-emacs-debug` to exercise
the integrated debugger with a freshly compiled local C program.

For a debugger terminal, press C-c l b (M-x project-debug), choose the
trusted executable with the file minibuffer and press Return. The
editor starts LLDB with --no-lldbinit, or GDB with -nx and auto-load
disabled if LLDB is unavailable. It loads the target and waits for
your debugger commands. Neither debugger ships in the app.

In LLDB try `breakpoint set --name main`, `run`, `next`, `frame variable`,
`continue` and `quit`. C-] hides the PTY in Terminal and ⌘4 hides it in
Cocoa. Choose the same executable from the same project to resume.

### Live language server

Open a trusted source file and press `C-c l s`. The first 256 published
diagnostics receive inline underlines. Editing invalidates old diagnostics
until the server publishes replacements. Use C-c l n for diagnostic text. One stdio connection
serves all eligible open sources under the same project root with
identical server arguments. This includes C and C++ with the bundled
profile. The nearest `.chez-project` or `.git` sets the root, falling
back to the file's directory. Untitled buffers, symlinks, narrowed
buffers, SSH files and sources over 1,048,576 characters are excluded.

The editor supports up to eight simultaneous connections, keyed by
project root and server argument list. Use `C-c l s` once per project
and server. A C++ project and a Racket project can stay connected
while you switch between them. `C-c l k` stops the connection for the
current project and language. A connection with no matching document
is reclaimed after about five seconds.

In a trusted Swift project, build the package with `C-x p c` before
asking for references. The built-in profile detects `sourcekit-lsp` on
PATH. Use `C-c l s` to start it, `C-c l .` for definitions, `C-c l u` for
references and `C-c l R` for a reviewed rename. For Xcode outside PATH,
set `(editor-server! 'swift "/absolute/path/to/sourcekit-lsp")` after
`(editor-defaults!)`. SourceKit can answer definition requests before
the project index is ready. Retry references after indexing or use
`M-?` for matching names in the project. A standalone file may have no
index. On macOS, run `cmake --build --preset daily --target check-emacs-swift`
to test a temporary Swift package and real compiler diagnostics.

With Racket and `racket-langserver` installed, the built-in profile
detects `racket` on PATH and launches `racket -l racket-langserver`
on request. For an application launched without your shell PATH, put
`(editor-server! 'racket "/absolute/path/to/racket" "-l" "racket-langserver")`
after `(editor-defaults!)`. Try `C-c l h` and `C-c l .` in a trusted
`.rkt` project. This uses the common Chez LSP client. Racket XP's
macro-expansion annotations and tail-position overlays are unavailable.

Switch buffers with `C-x b RET` or ⌘]. Unsaved changes synchronize on idle
and before requests. The editor handles UTF-16 positions and keeps
diagnostics per document. `C-c l n` needs a server that publishes
diagnostics. Hover shows the first returned text. When a query returns
several locations, filter the list and press Return. Use `M-,` to go
back. See [completion while typing](#completion-while-typing) for explicit
server edits and snippet fields.

Continue editing while waiting. A new query supersedes the previous one.
Moving point or changing the text invalidates the outstanding result.
Requests time out after about 4.5 seconds. A transport failure is
isolated to the affected connection. `C-c l r` restarts that server.
A successful profile reload disconnects all servers and cancels pending
external commands. A rejected profile keeps the active session.

### Connection list and hierarchies

`C-c l L` lists active servers and their project roots. Press Return
for synchronized document versions and capabilities, `e` for the last
160 protocol events, `r` to reconnect, `k` to shut down a server,
`g` to refresh and `q` to return. Events contain message directions,
numeric request IDs and method names. The event list omits arguments
and reply bodies. `M-x eglot-shutdown-all` disconnects every project.

For a server with call or type hierarchy support, use `C-c l c` or
`C-c l y` at a symbol. Filter by name, file or action. Choose **Visit**
to jump, **Call site** for the precise reference, **Expand** to request
one level below a result and **Back** for the previous level. Choose
**Show** to reverse direction. Use `M-,` to return after a jump.

### Inlay hints and semantic colors

After connecting, press `C-c l H` for type or parameter hints and
`C-c l T` for semantic coloring. Each toggle applies to the connected
document. The server must offer inlay hints or full semantic tokens,
respectively. Both refresh on idle. Editing invalidates the previous
revision immediately. To see hints only until the next edit, use
`M-x eglot-momentary-inlay-hints`.

Hints consume display space only. Search, selection, copy and save
continue to use source positions. On very long or horizontally scrolled
lines the terminal can hide hints to keep point visible. Diagnostics and
explicit overlays take priority over server colors.

### Review a code action

Use `C-c l a` at point or over a selection. The server sees a UTF-16
range and the current diagnostics intersecting it. If several actions
apply, filter by title or kind. A star marks the preferred fix.
The editor requests missing edits with `codeAction/resolve` when
available. `C-c l F` and `C-c l g` use the server's formatting rules
and the same review. `C-c l f` still uses the configured stdin formatter.

Read the complete line diff in `*Code Action*`. Use `n` and `p` for
changes. Press `C-c C-c` to apply one undo group or `q` to discard it.
Changes stay in buffers until saved. A closed target opens only on
approval. Changes to reviewed sources invalidate the proposal.
Only text edits in regular local files in the same project and using
the same server are supported. File operations, command-based actions,
change annotations and unsolicited workspace edits are refused.

The `eglot`, `eglot-rename`, `eglot-code-actions`,
`eglot-code-action-quickfix`, `eglot-code-action-organize-imports`
and `eglot-format` command names use this Chez client. Use
`editor-server!` in your Scheme profile to configure its executable.

### Review a rename

Place point on the identifier, press `C-c l R` and enter its new name.
Check the proposed locations and file count. The default choice is
Cancel. Select **Apply** and press Return to publish all edits in one
undo group. Closed targets open as buffers. Review unsaved changes with
`C-x b RET` or ⌘], undo with `C-x u` or ⌘Z, or save all with `C-u C-x s` or ⌘⌥S.

Coverage depends on the server's index. The default clangd rule disables
background indexing and may return just one file. For a trusted C or
C++ project with `compile_commands.json`, change the matching
`editor-server!` rules to `"--background-index=true"`, reload the profile
and reconnect. Allow time for indexing before reviewing the rename.

Only exact replacements of the selected identifier in local project
sources using the same server are accepted. A stale document version,
unexpected replacement, overlapping range or file operation rejects the
whole plan. The review limit is 128 files, 4,096 edits and 8,388,608
source characters. The editor never accepts unsolicited workspace edits.

## Modal editing

`M-x evil-mode` enables Evil. Try `M-x evil-mixed-mode` to keep Emacs
bindings in Insert. `C-z` switches a single buffer to Emacs state and
back. The [Evil guide](EVIL.md) covers startup settings, per-mode
exceptions, supported commands and current limitations.

## Display and input

The bundled `(editor-display! 'light 'code #t "IBM Plex Mono" 17 "PingFang SC")`
sets source gutters, syntax colors,
Cocoa font, size and CJK fallback. The native monospaced font is used
when the named font is absent. Use `#t` or `#f` instead of `'code` for
all or no gutters. The subsequent `editor-theme!` selects Lacold Rainbow
Light by default. Rainbow now uses the Paper background and syntax
colors from Lacold 0.3.2.
Air, Paper, Pure, Sage, Blue, Green, Orange, Pink and Purple are also
available. Legacy `light` and `dark` still select Blue.

Choose `github-light`, `github-dark` or `github-dark-dimmed` for GitHub
colors, or `xcode-light` and `xcode-dark` for Xcode Default. Use
`(editor-theme! 'github-auto)` or `(editor-theme! 'xcode-auto)` in
`init.scm` to follow the system. Dimmed is a separate fixed theme.
Existing profiles keep their chosen theme.

Try `catppuccin-latte`, `catppuccin-frappe`, `catppuccin-macchiato`,
`catppuccin-mocha`, `gruvbox-light`, `gruvbox-dark`, `nord`, `dracula`
or `monokai`. To follow the system with Latte and Mocha, add
`(editor-theme! 'catppuccin-auto)` to `init.scm`. See [user palettes](EXTENSIONS.md#user-palettes)
for defining themes, previewing and resetting them.

Use `M-x auto-theme` to follow the host's appearance with the current
Lacold, GitHub, Xcode, Solarized or Gruvbox family, or the Latte/Mocha pair.
Other themes switch to Rainbow Auto.
On macOS, Cocoa updates open windows on idle after composition ends.
The terminal uses the background index in `COLORFGBG` at startup
and falls back to light without a hint. Other graphical hosts use
the light variant. A fixed theme or manual toggle suspends automatic
switching. Run `auto-theme` to resume. System changes never rewrite
`theme.local`. To make this the default in a personal profile, use
`(editor-theme! 'lacold-rainbow-auto)` or select the pair with
`M-x load-theme RET lacold-rainbow-auto RET`. A configured preference
file stores the pair name, so it can reopen in either appearance.

Use `M-x load-theme` to browse themes. Filtering or moving the selection
previews the highlighted theme in the editor. Press `RET` to keep it
or `C-g` to restore your previous theme, including an Auto setting.
`M-x solarized-light` applies a theme directly. `C-c ; T` switches
between paired light and dark themes. The bundled
profile remembers a manual choice in `~/.chez-editor/theme.local`
or the directory set by `CHEZ_EDITOR_STATE`. Set `CHEZ_EDITOR_STATE=off`
to disable state. Launch with `CONFIG_THEME=solarized-dark` or
`CONFIG_THEME=solarized-light` to override the preference for a session.
In graphical windows, both Solarized variants use a blue selection
background to distinguish the region from the current line.
Solarized sets the terminal text, background and Org accents. It uses
RGB with `COLORTERM=truecolor` or `24bit` and indexed colors otherwise.
All color palettes set the terminal background in true color. In indexed mode,
Lacold leaves the terminal background unchanged. Fonts in a terminal are
controlled by the terminal application.

Cocoa requests regular weight for the main font and the Han fallback by default. Line numbers use the document font and size,
with a bold current line.
Use `M-x set-frame-font RET Menlo-18 RET` to try a different family
and point size in the current session. Filter installed Cocoa families
and use TAB to complete a name before appending a size from 9 to 42.
Return selects the highlighted family. Omit the size to preserve it.
An unmatched PostScript name can also be entered directly. The terminal
offers common family names and the current setting. The Cocoa title bar
and scroll margins follow the document background. Opening a document
from Finder brings the editor window forward and restores it if minimized.
`M-x set-font-weight` offers regular, medium, semibold and bold for the
main font. Set `han-font-weight` in your Scheme profile to adjust the
Han fallback. Actual weights depend on the installed family. Input methods can supply
attributed text. The editor keeps composition feedback and uses the
document font for English text committed after CJK input. File names
and command prompts also restore their font after composition. Use
`C-x =` on a letter to inspect the actual font name, point size and
whether the font reports a fixed pitch. Cocoa uses temporary attributes
for syntax. Up to 65,536 accessible characters the editor analyzes the
whole source and marks the first structural issue in the gutter. Above
that size, the shared Scheme scanner paints visible line groups with
nearby context. It remembers multiline tokens across groups. Jumping far
ahead for the first time may require scanning the intervening text.
Individual lines over 65,536 characters are left uncolored. A single line
over 262,144 characters can also interrupt multiline context.

`C-c l i` reports the full analysis backend and adds `Scheme viewport`
when incremental display is active. Window fragments contribute no
diagnostics. Above 524,288 characters, narrow first for full analysis.

C and C++ use the function color for free calls and the method color
for calls through a dot or arrow, including common template calls.
The local scanner recognizes simple type declarations, typed parameters
and macro names by their spelling and context. These are display hints
and do not change the definition index. With semantic coloring enabled,
server tokens distinguish methods from functions, identify parameter
uses and resolve types and macros. Method declarations and definitions
use the function color. See [user palettes](EXTENSIONS.md#user-palettes)
to customize these colors in `init.scm`.

Use `C-c ; t` for palette selection, `C-c ; T` to toggle, `C-c ; n` for
buffer-local numbers, C-c ; R for relative numbers and C-c ; s for
buffer-local syntax colors. Terminals sending CSI-u or modifyOtherKeys
for Control-semicolon can use `C-;` as the prefix. Cocoa exposes View
menu actions and ⌘⇧L. Session font settings reset on profile reload.

| Action | Terminal or Cocoa prefix | Cocoa shortcut |
| --- | --- | --- |
| New project tab sharing the current document | C-x t 2 | ⌘T |
| Next or previous tab | C-x t o / C-x t O | ⌘} / ⌘{ |
| Close tab and keep documents open | C-x t 0 | ⌘W in a single pane |
| Increase, decrease, restore profile font size | View menu on Cocoa | ⌘= or ⌘+, ⌘−, ⌘0 |
| Dim lines outside the active line | C-c ; f | C-; f |
| Toggle the file sidebar | C-c ; b | C-; b |
| Filter sidebar entries or refresh | C-c ; j / C-c ; r | C-; j / C-; r |
| Reveal the current file in the sidebar | C-c ; l | C-; l |
| Workbench or contextual actions | C-c ; w / C-c ; e | C-; w / C-; e |

Up to 32 tabs remember independent split layouts and window histories.
Only one AppKit window is created. Selecting a tab never reopens a closed
file. Use `C-c ; B` (`dired-sidebar-toggle-sidebar`) for the project tree
or `C-c ; b` for the current directory. In Dired either opens the listed
directory. Click a folder or choose it with `C-c ; j` to expand or collapse
it. The picker shows paths relative to the sidebar root. The active file
is highlighted when its row is visible in the tree. Use `C-c ; l`
(`dired-sidebar-reveal-current-file`) to expand its ancestors and scroll to
it. Reveal opens the current project tree when the file is outside the
displayed root, and shows hidden files if the path needs them.
`C-c ; .` toggles hidden files, `C-c ; u` moves to the parent, and `C-c ; r`
refreshes expanded directories. Reopening a collapsed branch restores its
expanded subdirectories. The tree skips links and special files. The
terminal reserves space above 60 columns.

Projectile commands use the same project roots and open buffers as
`C-x p`. Under `C-c p`, use `p` to switch projects, `f` for files, `b`
for buffers, `d` for Dired, `D` for directories, `s g` for a regexp
search, `c` to compile or `P` to run project tests.
Cocoa also recognizes registered C-c, C-x and C-; prefixes. C-g cancels
a pending prefix, a completion hint or the current language request.

## Opening files and directories

Press `C-x C-f` or ⌘O. The Find file minibuffer opens at the bottom of
the window in both front ends. The prompt shows the base directory of
the current local file or Dired page. Local path input from scratch or
a remote file uses the working directory, falling back to home when
started at `/`. Type a relative path, an absolute path or `~/`.
Enter a full `ssh://` file address for single-file remote editing.
Use Tab on an `ssh+native://` address to request [remote completion](REMOTE.md#working-within-a-remote-tree).
From a native remote file, Tab on empty input lists the remote parent.
Typing alone never starts an SSH connection.

- Type `.` at the start of a component to include dotfiles. Matches
  ignore case and rank prefixes before substrings and separate words.
  Directories come first within each rank. Move through the results
  with ↑/↓ or `C-p`/`C-n`. Up to eight rows appear at once.
- Press Tab to extend a common prefix. If it stops at an ambiguity,
  choose a row and press Tab to fill the name or descend into a directory.
- Return accepts a selected candidate. With no selection it uses the
  typed path, so a new filename opens an unsaved document. A directory
  opens Dired. Empty input opens the base directory. `C-j` always uses
  the typed path, even with a row selected.
- Use `C-l` or Meta-↑ to go up. At the end of the input, Meta-Backspace
  (⌥Delete on Cocoa) removes a component. Backspace after a trailing
  slash does the same. `C-g` cancels the prompt.

Try `out/daily/revemacs -nw .` to start in Dired. From a document,
`C-x d` prompts for a directory and `C-x C-j` locates the current local
file in Dired. See [Dired keys and file actions](WORKBENCH.md#files-and-git).

## Workbench packages in Scheme

Try `out/daily/revemacs -Q -nw tasks.org notes.scm` or replace `-nw` with
`--gui`. The bundled profile enables the following commands. Its line
and task searches cover open documents. A personal profile can add
agenda files and [Workbench history](WORKBENCH.md#startup-and-history).

| Scheme command | Terminal | Cocoa |
| --- | --- | --- |
| `workbench-open-workbench` for actions, recent files and projects | C-c W | ⌘⇧W |
| `project-find-file` and `workbench-project-find-file` for ranked paths | C-x p f or C-c f | ⌘P |
| `dired` to choose a directory | C-x d | C-x d |
| `dired-jump` at the current file | C-x C-j | ⌘⇧J |
| `workbench-directory-search` from this file's directory | C-x p G | ⌘⇧D |
| `workbench-git-status` to inspect disk changes | C-c g | ⌘⇧M |
| `workbench-open-notes` when configured | C-c n | ⌘⇧H |
| `consult-yank-pop` for session text history | M-y or C-c y | ⌘⇧V |
| `consult-line` in the current buffer | M-s l | ⌘⇧F |
| `consult-line-multi` across open buffers | M-s L | ⌘⇧G |
| `consult-imenu` for source definitions and document headings | M-g i | ⌘⇧I |
| `consult-imenu-multi` across open buffers | M-g I | |
| `consult-buffer` for documents, pages and recent files | C-c b | ⌘⇧B |
| `consult-recent-file` for closed files | C-x C-r | ⌘⇧O |
| `org-agenda-list` / `org-todo-list` | C-c a a / C-c a t | C-c a a / C-c a t |
| `consult-org-agenda` for open TODOs | C-c a o | ⌘⇧Y |
| `org-ctrl-c-ctrl-c` on a list checkbox or heading | C-c C-c | ⌘Return |
| `org-todo` on the enclosing heading | C-c C-t | ⌘⇧T |
| `org-mark-subtree` including descendants | C-c , m | Org menu |
| `org-capture` template picker | C-c c or C-c a c with a selection | ⌘⇧N |
| `org-capture-quick` for a TODO | C-c o | C-c o |
| `org-archive-subtree` | C-c $ or C-c C-x C-s | |
| `org-archive-subtree-by-month` | C-c C-x $ | ⌘⇧A |

### One Workbench for both front ends

Press `C-c W` to open Workbench in the main editing area. Select an
action, recent file or project with ↑/↓ or `C-p`/`C-n` and Return.
On Cocoa you can also click an entry. Press `g` to refresh. The page
lists configured actions and up to eight entries each for files and
projects. Choose a project to start its file picker.

Press `/` to search actions, open documents, projects and recent files
together. From a document use `M-x workbench-search` directly. For
example, search for `action project file` and press Return in a project.
In the next picker try `ctlgscm !test` for a path like `src/catalog.scm`.
An exact path comes first. Each positive term favors an exact filename,
then a filename prefix, a path prefix and a contiguous fragment. For
fragments the start of a word ranks higher. Scattered letters also
match, with smaller gaps preferred. Try `src net` to bring files like
`src/net.cpp` ahead of `src/internet.cpp`. Term order does not matter.
Exclusions stay literal. Existing profiles need no changes.
The picker scans up to 250,000 project paths with a soft three-second
budget after Git enumeration. You can scroll through all matches.
Partial listings are labelled. Reopening the picker reads the tree again.

Workbench is a read-only page over the current document. Dired is an
ordinary buffer (see [Dired](WORKBENCH.md#files-and-git)).
`C-g` cancels an inner prompt first. On the page, `q` or `C-g` returns
to the document with its selection intact. Save All, multi-buffer
replacement and recovery operate on documents. Use `C-c b` to revisit
`*Workbench*` or a Dired buffer by its directory name. See [page keys](KEYS.md#navigation-pages).

These workflows use Scheme and the editor's local file primitives.
No `fzf`, `rg`, `ls`, Dired extensions or Transient installation is needed.
Use `M-s r` for a case-sensitive literal or `C-x p g` for a regexp. With multiple
hits, type more terms to filter by relative path, location or snippet.
Selecting a result selects the original match for editing. Use `C-x p G`
to search recursively from the focused file's directory instead of the
project root. See [project limits](#navigate-a-project-from-scheme).

### Comparing and merging

`M-x ediff-files` and `ediff-buffers` compare two live documents.
Append `3` to compare a third. `ediff-current-file` compares the active
buffer (A) to a read-only snapshot of the file on disk or over SSH (B).
For [SSH comparisons](REMOTE.md#recovering-from-a-conflict-or-interrupted-save),
`C-x p =` fetches the latest contents. The top panes follow the current
difference. The bottom control buffer shows the original hunks until
you refresh. Quitting restores point and the active selection in
unchanged panes.

| Control key | Action |
| --- | --- |
| `n`, `SPC`, `p`, `j` | Next, next, previous or numbered difference |
| `a`, `b` | Copy A to B or B to A |
| `a b`, `c a` etc. | In three-way comparisons type source and destination |
| `=`, `#` | Refine a two-way hunk to characters or toggle whitespace filtering |
| `u`, `r a`, `r b`, `r c` | Restore the original hunk on every side or one side |
| `w a`, `w b`, `w c` | Save the chosen source |
| `g`, `q` | Rescan live sources or close and restore the previous layout |

Copy and restore make undoable edits. Source edits outside Ediff
require a rescan. No file is written when you leave. For very dissimilar
files a bounded search can group several edits into one larger hunk.

Use `ediff-merge-files-with-ancestor` or
`ediff-merge-buffers-with-ancestor` to select A, B and their common
ancestor. Independent and identical changes merge automatically.
`ediff-merge-files` and `ediff-merge-buffers` mark every difference
when there is no ancestor. Both paths create a new `*Merge*` draft.
Choose its destination with `C-x C-w`.

`M-x smerge-mode` provides the `C-c ^` prefix in files with conflict
markers. Merge results with conflicts enable it automatically. Follow
the prefix with `n` or `p` to navigate, `u`, `l`, `b`, `a` or `RET`
to keep upper, lower, base, all or the current side. `r` tries a clean
resolution, `C` combines adjacent conflicts and `R` highlights character
differences. `E` opens a comparison. Use `a`, `b` or `o` there to
choose upper, lower or base, or `q` to return without editing.

### Reviewing Git changes

`C-x g` (`magit-status`) opens a read-only status page for the local
repository. In Dired it follows the displayed directory. Outside a
repository it prompts for a directory. Refresh and file actions stay
with the chosen repository. Use `n` and `p` to move between changes, `d` to inspect the
selected diff, Return to visit a file, `s` to stage, `u` to unstage, and
`c` to review the index and commit. `g` refreshes the snapshot and `q`
returns to the document. For partially staged files choose the row in
the relevant section. Before staging, the editor compares the selected
file's identity and timestamps with the displayed snapshot. It checks
staged object IDs and unmerged stages before and after confirmation,
even if both Git status letters stayed the same. Refresh with `g` and
inspect the new diff after an external change. The `C-c g` picker uses
the same checks. They do not lock out other Git processes.

On a staged rename, `d` compares both names and `u` unstages both
paths together. The linked worktree keeps its own index. Unmerged
entries describe which side changed or deleted the file and count
only as conflicts until resolved. No profile changes are required.

For a two-parent merge with a single merge base, Magit asks Git which
paths were renamed on each side. A `rename/rename` or `rename/delete`
hint lists the original path and both outcomes. Resolve each unmerged
row separately. Staging one row leaves the other rows for review. If
the merge head or an index stage changes, press `g` and review again.

Press `h` on a modified file to review individual hunks directly from
status. Choose the unstaged row to stage hunks with `s`, or the staged
row to undo staging with `u`. Use `n` and `p` to move. If two nearby
edits appear together, `C` asks Git to reduce the context from three
lines to one. Press `C` again to restore it. Adjacent changes can still
share a hunk. Press `q` or apply the last hunk to refresh status.
If the branch is renamed, HEAD moves or the checkout becomes detached
during review, press `g` to review the new state before staging.
Existing profiles need no changes. The new commands are
`magit-status-hunks` and `git-diff-toggle-context`.

`C-x M-g` (`magit-dispatch`) offers log, blame, branch, merge, stash,
fetch, pull and push commands. Use `magit-stage-hunk` or
`magit-unstage-hunk` in a file to start a hunk review. These Scheme
commands share the existing Git checks and confirmations.

To edit an interactive rebase, give Git a terminal editor that waits
for you to quit. For example, use the following with the Rev binary
on your path in a trusted repository.

```sh
GIT_SEQUENCE_EDITOR='revemacs -nw -Q' git rebase -i HEAD~3
```

The file `git-rebase-todo` selects `git-rebase-mode`. On a commit line
use `p`, `r`, `e`, `s`, `f` or `d` for pick, reword, edit, squash, fixup
or drop. `M-p` and `M-n` move the instruction by one adjacent commit
line. Each change is one undo. `C-c C-c` checks a simple sequence and
saves it. Then exit with `C-x C-c` for Git to continue. To cancel, use
`C-c C-k`, confirm, save the empty file and exit. Quitting without
saving leaves Git free to run the previous plan.

The editor preserves subjects, comments and abbreviated instructions.
The checks cover hex object ID syntax, leading folds and dropping all
commits. Git resolves the IDs. Review plans containing directives such
as `exec`, `label` or `merge` manually and use `C-x C-s` for an unchecked
save. Git can run commands in saved plans. To enter the bound letters
as text, use a bracketed paste or set
`(mode-default! 'git-rebase 'bind-printable-keys #f)` in your profile.

`C-c g` runs Git in the nearest local worktree. The picker and Git
commands share executable lookup. On macOS, when Finder supplies only
the system Git shim, the editor also checks the standard Homebrew paths.
Use this on trusted repositories. It reports the branch and
the two Git status columns. Filter by a path, `modified`, `renamed`,
`deleted`, `index`, `worktree` or `untracked`. Select a file to open it,
inspect a diff or refresh. The index diff is for inspection. In the
worktree diff, filter by new text and press Return on an added or context
line to visit it. Use M-, or ⌘Y to go back.

Git sees the saved copy. A jump checks the working file, buffer and line
against the diff. Changed or divergent content blocks the jump. Deleted
files, removed lines, headers, binary files and sources over 2 MiB are
preview-only in diffs. Submodule changes are skipped. Diffs have a
two-second, 2 MiB limit. Status and file listing queries have five
seconds and 8 MiB or 16 MiB respectively. Status and diff views accept
up to 50,000 rows. Queries run independently of a
build and request no optional Git locks. Use [Git actions](WORKBENCH.md#files-and-git)
to stage or unstage paths and commit the reviewed index. Git hooks,
filters and signing settings still apply.

`C-x v =` opens the file patch. The initial hunk follows point. Use
`n`, `p` and Return to navigate, `s` to stage the current hunk, `u` to
unstage a hunk in `git-diff-staged`, `g` to refresh and `q` to return.
`C-x v D` shows the whole repository for review. Stage new paths,
renames, deletions and mode changes at file level with `C-x v v`.
On a staged file this key reviews **all** staged changes before commit.
Use `git-commit` to finish a merge whose result matches the current tree.

`C-x v l` shows file history, `C-x v L` the last 500 repository
commits. Use Return for the commit, `f` for a file revision, `w` for
the full object ID and `q` to go back. `C-x v g` annotates the live
buffer, including unsaved lines. Press `o` to visit the annotated line.
`C-x v u` replaces the buffer with HEAD as a single undoable edit.
Save separately to publish it to disk.

Create a branch with `C-x v b c`, switch with `C-x v b s`, or use
`C-x v w w` to visit the same file in another local worktree.
Branch changes require clean, widened buffers and a clean tracked
worktree. The check includes relative paths opened at startup and
nested Windows files. The worktree picker omits the current checkout
and visits the matching path in the chosen one. Existing `init.scm`
profiles need no changes.
`git-stash` saves tracked changes including the index.
`git-stash-apply` restores the selected entry and retains the stash.
`C-x v m` can fast-forward or prepare a merge for review. Resolve
conflicts with Smerge, save and use `git-mark-resolved` on each file
or `s` on its **Unmerged** row in `C-x g`. Git attributes can specify
`conflict-marker-size`, including short markers or longer ones around
literal examples. Check the saved file before confirming. The editor
refuses remaining markers, changed attributes or a changed unmerged
index. To keep a file in a modify/delete conflict, save the resolution
and stage it. To accept deletion, remove the file from the working
tree first, then refresh status with `g` and press `s` on its unmerged
row. The prompt explicitly asks to stage a deletion. If the file
reappears before confirmation, refresh and check its contents again.
Use Git in a terminal to abort a merge or to finish complex operations.

Network operations are explicit. `git-fetch` fetches branches from a
selected configured remote. `C-x v +` fetches the current upstream and
only fast-forwards a clean tree. `C-x v P` pushes the confirmed commit to
that upstream without force or additional tags. Configure tracking and
authentication in Git first. These commands run in the background.
Switching documents or editing discards a stale result and prevents a
pending fast-forward. Check Git status after cancellation, as a transfer
may already have completed.

### Opening URLs

`M-x browse-url-at-point` recognizes HTTP and HTTPS addresses and
simple `mailto:` links. `M-x browse-url` prompts for a URL. Both show
the target for confirmation before opening it from a local buffer.
Remote buffers cannot start a local browser.

Windows uses the registered application, macOS uses `/usr/bin/open`
and other Unix systems use `/usr/bin/xdg-open`. To choose another
browser set `CHEZ_EDITOR_BROWSER` to an absolute executable path before
starting the editor. It receives the URL as one argument. Org also
honors `CHEZ_EDITOR_ORG_BROWSER` as a more specific override.

### Reusing copied text

In the terminal, C-c c copies and keeps the selection. C-c x cuts,
C-c v pastes, and consecutive C-k commands collect a line and its newline
into one entry. M-w, C-w and C-y remain available. Bracketed paste also
feeds the ring. Cocoa takes the text of successful AppKit transfers in
the editor and never polls the general pasteboard.

On Win32 and GTK the Edit menu offers both clipboard and kill-ring
commands. Successful copies, cuts and pastes through the clipboard
also enter the ring. `C-k`, `C-w` with a mark and `M-w` keep their
text in the editor. Use `C-y` to yank or Ctrl+V to paste from the
system. Without a mark Ctrl+W closes the buffer unless you bind it in
Scheme. Use `C-x k` to close a buffer with an active mark.

`C-y` yanks the current entry. `C-u C-y` leaves point before the text
and the mark after it. With a numeric argument N, move N − 1 entries
toward older kills, wrapping at either end. For example, `C-u 2 C-y`
yanks the next older entry and `C-u 0 C-y` yanks the next newer one.
The next plain yank uses the chosen entry. Copying or cutting resets
the pointer. These rules apply in Org too.

Use M-y, C-c y or ⌘⇧V to filter entries by words. After a yank or paste,
selecting another entry replaces the pasted span in one undo step. After
moving point, switching buffers or editing, the picker uses the current
selection or insertion point. Cancellation leaves the buffer unchanged.
`M-x yank-pop` rotates the previous insertion without prompting. A prefix
on `M-y` does the same, with negative counts moving toward newer entries.
Both keep point on the original side of the insertion. To use rotation
by default, add `(global-set-key! "M-y" 'yank-pop)` after importing
`(cf extensions)`. `M-x yank-from-kill-ring` always prompts and inserts
at the current selection or point.
`M-x kill-ring-clear` forgets the session history and leaves the system
clipboard alone. The ring lives only in memory. The bundled limit is
60 distinct entries and 4,194,304 characters, with room for one oversized
copy. Set `(kill-ring-limit! 1)` for just the latest transfer.

### Finding a line or a task

Type ESC then s then l for M-s l. Try `beta 文档 !old` to require both
words in any order and exclude lines containing `old`. Matching ignores
case and treats terms literally. M-x applies the same rules to command
names, then searches descriptions and keys. Both filter as you type. Use ↑ or ↓ to move, Return to
jump and C-g in the terminal or Escape on Cocoa to cancel. C-p, C-n and
C-u move up, move down and clear the terminal filter. Point stays put
until you choose. M-, or ⌘Y returns to the previous location.

In `M-s l` or `M-s L`, press `C-j` for line actions. Use `p` to preview
nearby lines, `o` to visit in another window, `w` to copy the line
without its newline or `e` to export all matches to `*Occur*`. Use `b`
or select **Back to results** in a preview to resume the same query
and highlighted candidate. On GTK and Windows, Ctrl+Return also opens
actions. Confirm the action letter with Return on those hosts.

Export keeps the complete Orderless query, including exclusions and
matches on buffer names or line numbers. The picker displays at most
200 results. Occur accepts up to 10,000. In Occur use `g` to search the
same buffers again, `RET` to visit a hit or `e` to edit the text after
each prefix. Keep the prefixes and number of lines. Apply with
`C-c C-c` or cancel with `C-c C-k`. One undo reverses the whole edit,
including changes across buffers. Editing is disabled for results
from narrowed or auxiliary buffers. Save the source files explicitly.

Try `M-x s-t-b RET` for `switch-to-buffer`. `TAB` completes a common
prefix or the selected name. `M-p` and `M-n` recall previous names and
return to the draft. `M-X` narrows the list to mode commands and local
bindings. `M-x list-command-history` shows up to 100 distinct names in
this session. `repeat-complex-command` lets you select one and prompts
for its arguments again. `C-h a` searches descriptions without running
commands. M-x uses the interactive Scheme registry. Replace Elisp
`(defun ... (interactive) ...)` with `define-interactive` and use
`(commandp 'name)` or `(call-interactively 'name)` inside M-: or an
interactive definition. A delegated command runs after evaluation
succeeds. Keep it separate from edits and process launches. The
default prefix is `(current-prefix-argument)`. To supply one explicitly
use `(call-interactively 'forward-char -2)`, for example.

Pause 0.45 seconds after a prefix for a list of next keys. Press `?`
or `C-h` for the searchable list, or `C-g` to cancel. Toggle hints with
`M-x which-key-mode`. Scheme settings are `which-key-mode` and
`which-key-idle-delay` (seconds).

The line picker counts all matches and shows the first 200. The
`M-x` picker lets you browse the entire command list. The pickers search
full labels even when the display clips a long line. Line searches respect
narrowing, skip empty lines and jump to the beginning of the chosen line.
Narrow first if the total exceeds 4,194,304 characters or 100,000 nonempty
lines. Workbench aliases include `M-g g` for go to line, `M-g e` for
Scheme structural diagnostics, `M-s r` for project literal search and
`C-c d` for duplicate. Project search uses the built-in scanner.

`C-s` and `C-r` search incrementally forward and backward. A lowercase
query ignores case. An uppercase character requests an exact case match.
Press the same key again to advance, and once more after a failed repeat
to wrap. `RET` leaves point at the forward end or backward start of the
match. `C-j` keeps the match selected for a cut, narrow or replacement.
`C-g` removes a failing suffix. Cancelling a successful search restores
point, the prior selection and the original folds. After a successful
search, `C-x C-x` exchanges point with the saved starting position.

Press `C-s RET` or `C-r RET` for a separate prompt that waits for the
full query. Press `C-s C-s` or `C-r C-r` to reuse the last search
immediately. `M-x search-forward` and `M-x search-backward` perform a
case-insensitive literal search.

Use `M-%` (`query-replace`) to review literal replacements, or `M-x
replace-string` to perform them together. Both start at point and stop
at the end of accessible text. With an active region they operate on
that region only. With lowercase search text, `foo` to `bar` also
changes `Foo` to `Bar` and `FOO` to `BAR`. A capital in the search text
requests an exact match. An empty replacement deletes matches.
Answer `y` or Space to replace one, `n` or Delete to skip, `.` to
replace and stop, `!` to replace the remaining matches, or `q` to
finish. `C-g` stops the review and leaves accepted changes in place.
One undo reverts one answer, including the whole batch accepted by
`!`. For a review across open buffers use `M-x replace` instead.

`C-s`, `C-r`, ⌘F and `find-next` show `Match k/total` for literal matches in the
accessible text. Counts refresh after edits, undo, buffer switches and
narrowing. The counter stops at 10,000 matches and displays `10000+`
when more exist. It skips buffers with over 4,194,304 accessible characters.
Search still works past both limits.

### Editing and archiving Org tasks

See [Org editing](ORG.md) for sorting, templates, calendar views,
clocks and changes across files. Cocoa lists the commands in the Org menu.

Use a `.org` or `.org_archive` buffer and widen before structural edits.
Try the following text with point on a list item.

```org
* TODO Release [0/2]
- [ ] Run the tests
- [ ] Review the changes
```

Toggle a box with the keyboard or click its marker in Cocoa or the
terminal. The first fraction or percentage in the heading updates with that
edit. Counts include list items up to the next heading. Parent headings
and parent checkboxes do not roll up child counts. List markers include
`-`, `+`, indented `*`, `2)` and `a.`. The scanner skips source blocks,
dynamic blocks, property drawers and logbooks. Headings follow the
file's TODO keywords, defaulting to TODO, DONE and no keyword.
Use `C-c c t` to edit a task in a narrowed indirect buffer.
[Finish the capture](ORG.md#capture-and-refile) with `C-c C-c` to save
a previously clean target and return. Abort with `C-c C-k`.

`C-c $` now uses the [Org archive location](ORG.md#archiving). The
monthly command `C-c C-x $` confirms a copy to `archive.org` beside
the source. It groups entries under `* 2026` and `** 2026 March`, for
example, adjusts descendant depths and records the parent path in `PATH`.
The month comes from CLOSED, then DEADLINE, then another timestamped
property on that entry, then the current month. SCHEDULED is ignored.
Close the destination first. An outstanding draft, ambiguous destination,
identical entry in the month or an external edit during confirmation
blocks the operation.

**Save the source after archiving.** The editor validates the proposed
deletion and command hooks, writes the archive, then removes the subtree
in memory. Undo restores the source and leaves the archive copy on disk.
An interruption or a failing after-save hook may also leave both copies.
Inspect the destination before retrying.

### Upgrading an existing profile

Rename `init.ss` to `init.scm` when ready. Keep `.ss`, `.sls` and `.sps`
for existing projects if you prefer. They still select Scheme editing.
All shipped Scheme files now use `.scm`. Reconfigure and rebuild the
editor to refresh its manifest and the single precompiled library.
The built-in profile imports `(cf profile)`. `(editor-defaults!)` restores
the built-in language rules, and `editor-commands` combines insertion,
editing, word and paragraph motion with the optional packages.
Apply personal rules after `editor-defaults!`. See [Workbench](WORKBENCH.md)
for editor options and [Keys](KEYS.md) for selection and motion.

The bundled profile sets `(define workbench-enabled? #t)`. Set this to
`#f` in your personal copy and reload with `C-c , R` or ⌘⇧R to remove
the five optional command groups together. File editing, undo and the
Scheme command loop stay available. Set `(automatic-completion! #f)`
separately to keep Tab dedicated to indentation.

Keep your own declarations. Import `(cf org)`, `(cf consult)`, `(cf workbench)`,
`(cf actions)` and `(cf services)` alongside `(cf hooks)`. Follow [init.scm](init.scm)
for the complete profile. Enable the preferences you want before registration.

```scheme
(recent-files! 300)
(kill-ring-limit! 60)
(anzu-mode! #t)
(automatic-completion! #t)
```

Use `(profile-serve commands)`. The older three-argument form accepts
the old preferences and binding vectors but only registers commands.
Replace the `(daily-commands prefix)` expression at the end of the older
profile with the following, keeping any extra commands such as `insert-text`.

```scheme
(append (daily-commands prefix)
        (org-commands) (consult-commands) (workbench-commands)
        (action-commands) (service-commands))
```

The optional
`(workbench-commands "~/notes/work.org")` adds Open Notes and C-c n.
The path is used only on explicit request. No notes path is assumed.
An absent file remains unsaved until you save it. Removing the Workbench
command list hides the extra commands. The core project shortcuts and
basic editing continue to work.

Use `(org-commands "log.org")` to choose another monthly archive. Relative paths
resolve beside the source. Absolute paths and `~/` also work. Create the
parent directory first. Replace any package call with `'()` to disable
it. Set `(anzu-mode! #f)` to hide search counts. Reload with C-c , R or ⌘⇧R.

### Recent file privacy

Visits and saves record up to 300 absolute paths
in plaintext in `~/.chez-editor/recent/paths` or the corresponding
`CHEZ_EDITOR_STATE` directory. New files enter the list on save. Untitled
buffers, symlinks and names containing line breaks are skipped. Run
`M-x recentf-clear` and confirm to clear this editor's list. The
[optional read-only lists](WORKBENCH.md#startup-and-history) can still
show paths from the earlier editor. Use
`(recent-files! 0)` to disable recording and lookup without erasing existing
entries. Clear before disabling. `CHEZ_EDITOR_STATE=off` disables all state
storage, including drafts and positions.

### Writing an interactive package

Import `(cf registry)`, place the definition before `profile-serve`
and append `(list my-up)` to the standalone command list.

```scheme
(define-command my-up
  (title "Uppercase Here") (keys "C-c j j") (group "Tools")
  (run (ctx) (ctx 'call "upcase")))
```

This adds a nested terminal sequence, a Tools menu item and an M-x
entry. `C-c j ?` lists suffixes and `C-c , h` or ⌘⇧K searches registered
keys by name, documentation or sequence. Press Return to execute.
The project, Window, Code and View declarations live in
[cf/registry.scm](cf/registry.scm). Rebuild native modules and Scheme
files together. Existing project commands now come from that registry.
Remove duplicate registrations from personal Workbench copies. Duplicate
names, keys or conflicting prefixes abort the reload and keep the previous
commands. Basic text input and system shortcuts are handled by each host.

The original procedure form remains available.
Import `(cf interactive)` and add `(list append-marker)` alongside
`(org-commands)` inside the registration list. Define the command before
`profile-serve`.

```scheme
(define append-marker
  (session-command "append-marker" "Append a marker to the accessible text."
    '#("C-c , j")
    (lambda (ctx)
      (let ((n (ctx 'view 'size)))
        (ctx 'apply (vector (vector n n "X")) (+ n 1) #f)
        "Appended"))))
```

The context lasts for one invocation. `(ctx 'selection)` returns point and
mark as two values. Read text with `(ctx 'view 'read start end)` and ask
for input with `(ctx 'prompt "Label ")`. Use one `apply` with ordered edits,
the final point and a mark or `#f`. Offsets count Unicode scalars from the
accessible start. This enters the same validation, hook and undo path as
a text command. Keep ordinary `command` handlers for batch calls. Interactive
session actions need the Terminal or Cocoa front end.

### Asynchronous commands

Use `(ctx 'process label directory argv stdin timeout-ms max-bytes failure finish)`
as the final action in a session command. The editor launches an argument
vector, pipes UTF-8 input to the child, discards stderr and waits for
successful completion. Pass `#f` for `failure` to see the exit status.
The command returns to the event loop. Keep the time limit below two
minutes and the input and output at or below 16 MiB.

```scheme
(define count-lines
  (session-command "count-lines-async" "Count newlines in the accessible text."
    '#("C-c j l")
    (lambda (ctx)
      (ctx 'process "Count lines" (current-directory) '("wc" "-l")
           (ctx 'view 'visible) 2000 128 #f
           (lambda (fresh output)
             (format "~a newlines" (string->number
               (list->string (remp char-whitespace? (string->list output))))))))))
```

The callback receives a **fresh** context and output string. The original
context expires when its command returns. The editor checks document
identity, path, revision and narrowing before delivering the result on
an idle turn. Read the current selection again inside the callback when
mapping cursor positions. Register commands via `profile-serve`. Use `C-g`
to cancel the latest active task. Successful profile reload and exit
terminate pending tasks. Killing a process cannot roll back its external
effects.

## Using the Scheme runtime

### Optional module build

Build only the native Chez module and run the integration test. This
path requires Chez, CMake and C++23. The build reads repository Unicode
data. It does not bootstrap Emacs or load an Elisp evaluator or dump.

```sh
cmake -S . -B out/chez-only -DEMACS_BUILD_CHEZ=OFF -DCMAKE_BUILD_TYPE=Release \
  -DEMACS_CHEZ_EXECUTABLE="$PWD/out/local/chezscheme/10.4.1/bin/chez"
cmake --build out/chez-only --target chez_text
ctest --test-dir out/chez-only -R '^core.chez-'
out/local/chezscheme/10.4.1/bin/chez --script scheme/tty.scm out/chez-only/libchez_text.so notes.txt
```

### Module-based macOS archive

With the repository's local Chez distribution configured as above, run

```sh
cmake --build out/chez-only --target package-chez-editor
cmake --build out/chez-only --target check-chez-package
tar -xzf out/chez-only/ChezEditor.tar.gz -C out/chez-only
out/chez-only/ChezEditor/chez-edit tty notes.txt
out/chez-only/ChezEditor/chez-edit gui notes.txt
```

Move the whole ChezEditor directory together. Use a fresh destination when
extracting. The package includes Chez, two boot images, Scheme sources,
the native modules and launchers. It targets the build machine's platform.
Use `chez-edit` in place of `scheme/run` for tty, gui and native examples.
The default profile in the package is `scheme/init.scm`. Put customizations
in a separate copy selected with CHEZ_EDITOR_PROFILE. Neither init.el nor
installed Emacs packages run here.

The package check builds a source subset with no Lisp tree, moves aside
its source and build directories, then runs native and PTY tests under a
fresh HOME with only system tools on PATH. The graphical workflow needs
a window session and runs separately via the check-chez-gui target.

## Editing in the terminal and Cocoa

### Inferior interpreters

In a local Scheme, Racket or OCaml buffer, `C-c C-z` visits the
interpreter. Repeat it in the REPL to return to the last source buffer.
These are ordinary term buffers. Use `C-c C-j` to search the transcript,
`C-c C-k` to resume typing or `C-x k` to end the session. A prefix
argument starts another interpreter in the same directory.

| Key | Scheme | Racket | OCaml |
| --- | --- | --- | --- |
| `C-c C-z` | `run-scheme` | `racket-repl` | `ocaml-repl` |
| `C-c C-l` | `scheme-load-file` | `racket-enter` | `ocaml-load-file` |
| `C-c C-r` | `scheme-send-region` | `racket-send-region` | `ocaml-eval-region` |
| `C-c C-d` | `scheme-send-definition` | `racket-send-definition` | `ocaml-eval-phrase` |
| `C-c C-e` | `scheme-send-last-sexp` | `racket-send-last-sexp` | `ocaml-eval-phrase` |

Sending asks for confirmation and visits the REPL. It runs the current
buffer text with your account's permissions. Send trusted code at a fresh
prompt. In Racket and OCaml, `C-M-x` sends the current form and `C-x C-e`
the preceding one. Scheme retains the live extension commands on those
two keys.

Use `C-c C-l` to load the entire saved file at the prompt. Save and
widen first. This uses Chez `load`, Racket `enter!` or OCaml `#use`.
For a Racket module with `#lang`, `enter!` makes private definitions
available. Type `(enter! #f)` to leave the module. Use `C-c C-k` in
the source buffer to run the file in a separate process.

When sending a selection or a form, OCaml
inserts a missing `;;` in the input. Use a region for ambiguous phrase
boundaries. Lines longer than 4095 UTF-8 bytes and terminal control
characters other than tabs and line endings are rejected.

The defaults use the bundled Chez worker, `racket -qi` and
`ocaml -noinit`. To port an interpreter setting from Elisp, register
the program and its arguments separately in your Scheme profile.

```scheme
(editor-runner! 'ocaml 'repl "ocaml" "-noinit" "-no-version")
(editor-runner! 'racket 'repl "racket" "-qi")
```

Sessions are shared by language, directory and program arguments.
Changes to the command take effect in a separate session.

### Working on Scheme itself

Use `C-c z z` in a local project to open a persistent Chez REPL with its
own PTY. `C-]` in a terminal or ⌘4 in Cocoa hides it. `C-c z z` resumes
it in the same project. Enter `(exit)` to end the interpreter. The
ordinary project shell and REPL have separate sessions.

| Key | Operation |
| --- | --- |
| `C-c z e` | Evaluate the selection or all accessible Scheme and view the output |
| `C-c z i` | Evaluate and insert output as `;; =>` comments after the containing line |
| `C-c z d` | Jump to the lexical binding at point |
| `C-c z r` | Filter occurrences of that binding |
| `C-c z n` | Review a local rename, then apply it as one undoable edit |

Evaluation asks for confirmation, then uses a fresh Chez process beside
the source file. It can read and write files and execute commands as
your account. Use trusted code only. Unlike the REPL, each evaluation
starts with a fresh environment. The limits are 262,144 source
characters, 64 KiB of output and ten seconds. `C-g` cancels the newest
task. A delayed reply cannot apply edits to a changed document.

The lexical commands use Chez tokens and binding scopes without running
the code. They handle lambda formals, common let variants, named let and
internal definitions. Renaming parses the result a second time to detect
capture in either direction. They require a widened Scheme buffer up to
262,144 characters. Free names, unknown macros, quasiquotation and other
unsupported forms may be rejected. Use `M-.` and `M-?` for project-wide
source lookup.

### Navigate a project from Scheme

| Action | Terminal | Cocoa Project menu |
| --- | --- | --- |
| Find file by part of its path | C-x p f or C-c f | ⌘P |
| Switch projects | C-x p p | Project → Switch Project |
| Project directory / Dired at root | C-x p d / C-x p D | Project |
| Switch / list project buffers | C-x p b / C-x p C-b | Project |
| Find literal text | M-s r | ⌘G |
| Find regexp / query replace | C-x p g / C-x p r | Project |
| Check source structure | C-x p l or C-c l d | ⌘; |
| Go to definition | M-. or C-x p . | ⌘, |
| Find identifier occurrences | M-? | ⌘U |
| Review replacements of a source identifier | C-x p q | xref-find-references-and-replace |
| List definitions | C-x p i | ⌘I |
| Return to previous location | M-, or C-x p , | ⌘Y |

The built-in commands run in Scheme. The nearest `.chez-project`,
`.projectile` or version-control marker sets the project root. In their
absence, a package manifest such as `pyproject.toml`, `Cargo.toml`,
`go.mod`, `package.json`, `CMakeLists.txt`, `dune-project` or `dune-workspace`
can establish the root.
Without a root marker, the picker searches below the current directory.
At an unmarked home or filesystem root it lists only the top level.
Paste a relative path with or without `./` to rank it first.
If a local scan takes a while, start typing a file or directory name
while it runs. Return uses the filtered results when they arrive.
Press `C-g` to stop the scan, including a pending Git query. Cancelling
never starts a fallback listing. On macOS, `C-g` can also interrupt
ranking a large local list in the Cocoa picker. Earlier keystrokes
stay in order. Existing bindings work unchanged.
To add a shortcut in `init.scm`, import `(cf extensions)` and use
`(global-set-key! "C-c j" 'project-find-file)` on an available key.

In a Git repository `git ls-files` includes tracked files and non-ignored
untracked files. Elsewhere the file picker includes dotfiles and hidden
directories such as `.github`, skipping VCS metadata, `.cache` and common
build directories. Non-Git content searches and replacements still skip
hidden entries. Disk traversal skips symbolic links and nested Git
repositories. Content scans skip files over 2 MiB, NUL bytes and invalid
UTF-8. The same membership check applies to open files, which supply
their live, unsaved text. An ignored file can still be visited with
`C-x C-f`. If Git cannot supply a file list, the file and directory
pickers label their fallback listings. Project searches and replacements
stop instead of silently including ignored files.

Search, completion and diagnostics share a bounded project index. Each
scan reads the disk bytes again, even when size and modification time
are unchanged. An exact match reuses decoded text. Open buffers use
their live edit revision. Changing the major mode invalidates the cached
definitions and diagnostics. Reference positions are computed for the
current query.

In `project-switch-project` choose a project, then `f` for files, `b` for
buffers, `d` for a directory, `D` for Dired, `g` for regexp search or
`v` for Git status. RET returns to an open buffer or prompts for a file.
Use `project-remember-project`, `project-remember-projects-under` and
`project-forget-project` to manage the list. With state disabled these
choices last only for the session. `C-x p k` asks before closing a
project's buffers. `C-x p o` opens M-x with paths relative to the root.

Local regexp commands use POSIX extended regular expressions and also
accept `\(…\)`, `\|` and `\{…\}`. Lowercase patterns ignore case by
default. Set `case-fold-search` to `#f` for case-sensitive matches. In
`project-query-replace-regexp` use `\&` for the match and `\1` through
`\9` for groups. Answer `y`, `n` or `!` for all remaining matches. `q`
finishes with accepted edits, `C-g` cancels everything. The command
reviews up to 4096 edits in 128 files. It opens the selected files,
checks revisions, then applies one undoable batch. Local edits are
preserved. A change on disk since the buffer was read or during a
review cancels the batch. Compare or revert stale buffers before
retrying. This also applies to server renames and code actions. Review and save with
`C-u C-x s`. Native SSH search still uses literal text.

Use `C-x p q` to query-replace references without a server. Accept
the identifier at point with RET or enter a different one, then give
its new name. Review each file, line and excerpt with `y`, `n`, `!` or
`q`. `C-g` cancels the entire review. `C-x u` undoes all accepted changes
together, including changes in buffers that were already modified.

This uses `M-?`'s case-sensitive source index and the current language
(C, C++, Objective-C and Objective-C++ share a group). Files with a
reported syntax error are skipped. A Scheme reader comment or quoted
datum is excluded. Ruby names keep their `?`, `!`, `@`, `@@` or `$`.
An extensionless Ruby script can be recognized by its interpreter line.
Indexing is lexical. It can include unrelated bindings and miss names
in interpolations or generated code. Inspect matches before using `!`.
Use `C-c l R` when you need a language server to resolve scopes.

Use a selection or place point on an identifier. One match jumps directly.
Choose among multiple results with the arrows and Return or cancel with
C-g in the terminal. Jumping selects the match, so typing replaces it.
Go Back retains 64 locations and restores the selection on an unchanged
buffer. Widen before visiting a hidden location. Re-run a search if the
disk version changed during selection.

Use `scheme-mode` for .ss, .scm, .sls, .sps and .sld files. A leading
`#lang` selects `racket-mode` in .ss, .scm and extensionless files. In
a profile, put a more specific `editor-file-mode!` rule after
`(editor-defaults!)` to override this choice.

The index recognizes Scheme procedures, syntax definitions, multiple
values, R7RS library names and records. In Racket it also finds structures,
modules, typed bindings, methods and curried definitions. Quoted data,
`#;` comments and the contents of here strings do not introduce names.
Move across reader forms such as `#hash(...)`, `#vu8(...)` and
`#rx"..."` with `C-M-f` or `C-M-b`. References include the definition
and can include unrelated bindings with the same spelling. Diagnostics
report the first structural problem per Scheme file.

Scanning never runs the project's code. This is a lexical check without
macro expansion, type analysis or compiler diagnostics. Results stop at
10,000 hits (200 for identifier completion) or a soft 1.5 second budget
checked between entries. A plus sign,
time limit or skipped count means results may be incomplete. For large
trees, place a closer marker inside the project.

### Scribble

Open a `.scrbl` file or run `M-x scribble-mode`. The alias
`racket-scribble-mode` selects the same built-in mode. A leading
`#lang scribble/manual`, `#lang scribble/base` or another Scribble
language also selects it in Racket, Scheme and extensionless files.
An explicit `#lang racket/base` in a `.scrbl` file keeps Racket mode.
Use `'scribble` for hooks, bindings and mode defaults in `init.scm`.

`M-g i` lists section titles, Racket definitions and documented names.
For example, `@section{Using @racket[map]}` appears as **Using map**.
The reader distinguishes prose from Racket arguments and skips comments
and literal text inside custom delimiters. It doesn't load the document
or its dependencies. Use `C-c l TAB` to complete commands such as
`@defproc`. The same reader colors `scribble` blocks in Org and Markdown.

On headings, `TAB` cycles section visibility. Elsewhere it reindents
the line or region. `RET` continues the current text
body or Racket argument list. Each nesting level adds two columns.
For a different step use `(mode-default! 'scribble 'scribble-indent-offset 4)`.
Reindentation leaves multiline strings, comments and verbatim text alone.

Use the [Scribble keys](KEYS.md#scribble) to move between sections
or select a subtree. Give a heading a unique literal tag, for example
`@section[#:tag "api"]{Interface}`. Press `C-c C-o` anywhere in
`@secref["api"]` or `@seclink["api"]{See the interface}` to visit it.
Use `M-,` to return. Reference lookup stays within the accessible text
of this buffer. It skips references with `#:doc` and computed tags.

Select text before pressing an insertion key to wrap it. Without a
selection, type between the inserted delimiters. The literal commands
choose delimiters that preserve embedded braces and at-signs. For
`C-c C-s s`, select just the tag name. The command adds the quotes.

Save a local document, then use `C-c C-k` or `M-x scribble-build`.
Type `yes` only if you trust the document and its dependencies. This
runs Racket code. The default command builds HTML with `raco scribble`.
For `guide.scrbl`, look in `guide.scrbl.out/` beside the source for
`guide.html`, style sheets and scripts. Rebuilding can replace files in
that directory. `C-x p n` visits the next diagnostic.

To use another Racket installation, set the runner after
`(editor-defaults!)` in your profile. The editor appends `--dest`, the
output directory and the source path as separate arguments.

```scheme
(editor-runner! 'scribble 'run "C:/Racket/raco.exe" "scribble" "--html")
```

### OCaml

Use `ocaml-mode` for implementations and interfaces. `tuareg-mode` and
`caml-mode` select the same built-in Scheme mode. The default file rules
cover .ml, .mli, .mlt, .eliom and .eliomi. Use `'ocaml` for profile
settings, including replacements for Tuareg hooks. For example, put
`(editor-server! 'ocaml "ocamllsp")` after `(editor-defaults!)` to
select the default server explicitly.

TAB indents a line or selection. `C-M-\` reindents a region. TAB and
RET preserve whitespace inside multi-line strings and nested comments.
To use four spaces per level, replace a Tuareg indentation setting with
`(mode-default! 'ocaml 'ocaml-indent-offset 4)`. Values from 1 to 16
apply to editing and LSP formatting requests. The default is 2.

`M-;` wraps a selection in one nested comment or visits an end-of-line
comment. `C-c , /` toggles comments on complete lines. Imenu and Xref
recognize primed names, parameterized types, declarations such as
`let%bind` and operators such as `let*` and `>>|`. Nested comments,
quoted strings and extensions like `{%sql|…|}` hide their contents
from the index. It includes local bindings without resolving lexical
scope. Use `C-c l s` for ocamllsp or `C-c l f` for ocamlformat when
installed. Dune projects
offer `dune build` and `dune runtest`. Outside version control the project
walker skips `_build`. OCaml and Racket Org blocks support fontification,
source editing and tangling without starting an interpreter.

### Dune

`dune-mode` recognizes `dune`, `dune-project`, `dune-workspace`, `dune.inc`,
`dune-file` and files ending in `.dune`. Use `dune` as the language of an
Org source block or a Markdown fence. The built-in reader handles
semicolon comments, line strings and atoms such as `%{dep:main.ml}`.
Only parentheses delimit lists. `M-g i` visits names, public names and
targets. `C-c l TAB` completes keywords and names found nearby.

TAB and `C-M-\` indent lines or regions. `C-M-q` indents the enclosing
list. Replace an Elisp Dune indentation hook with
`(mode-default! 'dune 'dune-indent-offset 2)` in the Scheme profile
to use two columns per level. The default is one.

With Dune on PATH, `C-c C-f` sends the buffer to `dune format-dune-file`.
Undo restores the previous contents. Save before building. `C-c C-k`
and `C-c C-t` open the project compile and test prompts, which suggest
`dune build` and `dune runtest` in a Dune project. Use `C-x p n` to
visit the next diagnostic.

### Compile, test and run without compile.el

| Action | Terminal | Cocoa Project menu |
| --- | --- | --- |
| Compile | C-x p c | ⌘9 |
| Test | C-x p t | ⌘8 |
| Run saved Scheme script | C-x p e | ⌘5 |
| Run saved Racket or OCaml file | C-c C-k or C-x p e | M-x racket-run or ocaml-run |
| Test saved Racket file | C-c C-t | M-x racket-test |
| Build saved Scribble document | C-c C-k or C-x p e | M-x scribble-build |
| Run a shell command in the project / buffer directory | C-x p ! / M-! | Project |
| Start a project shell command in the background | C-x p & | Project |
| Show output | C-x p O | ⌘7 |
| Choose a running or recent local build | C-x p B | C-x p B |
| Next error | C-x p n or C-x followed by backtick | ⌘6 |
| Stop job | C-x p K | ⌘. |

Use `C-x p !` at the project root or `M-!` in the current buffer's
directory. The editor stays responsive and `C-g` cancels the command.
A single line is echoed. Longer output opens a read-only page with
the most recent 1,000 lines. Use `C-u` before either command to insert
standard output at point as one undoable change. The document and
selection must still match. These commands accept up to 4 MiB of UTF-8
output and run for up to two minutes. Use `C-x p &` for a background
job with a retained output log.

Compile and Test retain the Workbench keys and suggest commands for Make,
Cargo, npm, Bundler, Go, Python and Mix. Press Return to use the displayed
default or type a replacement shell command. The last command for each
action and project becomes the default for the rest of the session.
The nearest project root is the working directory. Otherwise the editor
uses the current file's directory. Shell commands run under cmd.exe on
Windows or /bin/sh on Unix with standard input closed to interaction.
They see saved files only. Save before building.
Review commands and run only trusted projects. A Makefile or test runner
can execute arbitrary code.

For a standalone .scm file, save and use Run Saved Scheme Script. Type
`yes` to run a separate process. The embedded editor invokes its own
`--script` entry directly, passing the file name as one literal argument
on every platform. This runs the whole file on disk, including its
side effects. Changed or unsaved scripts must be reconciled first.
Use Next Error, edit, save and run again. Go Back restores the previous
position. Check Scheme Sources remains available for non-executing scans.

In a local Racket or OCaml buffer, `C-c C-k` starts `racket-run` or
`ocaml-run` after the same confirmation. `C-c C-t` starts `racket-test`.
Install the interpreter on PATH or declare your own programs in a Scheme
profile after `(editor-defaults!)`. Each string is a separate argument.
The editor appends the absolute file name and starts the job in the
project root. These commands run the file once and do not start a REPL.

```scheme
(editor-runner! 'racket 'run "racket")
(editor-runner! 'racket 'test "raco" "test")
(editor-runner! 'ocaml 'run "ocaml")
```

`build-status-mode` is on by default. Local compilation, test and shell
jobs appear in the mode line. Ninja counters such as `[3/12]` and CMake
percentages such as `[ 25%]` update as the tool reports them. Plain Make
usually supplies no total, so the job label stays visible until exit.
Two jobs fit in the summary, followed by a count of additional jobs.
The number after `#` identifies a run, including two builds of the
same project. Use `M-x build-status-mode` to toggle the current
buffer, or `(set-default! 'build-status-mode #f)` for the whole profile.
Include `build` in a custom `mode-line-format`.

Run several local commands at once, even in one project. For example,
build a debug configuration while testing an existing release build.
Use separate output directories if commands could write the same files.
Existing profiles need no changes. Starting a second command now starts
another process. Each run has its own progress, output and error cursor.

Use `C-x p B` (`project-list-builds`) to search by number, command or
directory. Running jobs appear first, followed by up to 16 recent logs.
Choosing a run opens its output. Build Output and Next Error follow the
last launch or selection in the focused project. `C-x p K` stops its
only running job immediately or prompts for the one to stop when there
are several. Exiting cancels all active jobs. SSH jobs are separate.

With line numbers enabled, the selected local build also marks the
affected lines when it finishes. A red number indicates an error and
an amber number indicates a warning. The terminal adds `!` and `?`.
These marks use the same retained log as Next Error. They recognize
English error and warning prefixes, including MSVC diagnostic codes.
Starting a new job clears the previous marks in its project. Select an
older log with `C-x p B` to see its marks again. Unsaved changes and
narrowing hide the marks. Existing line number settings still apply.

The editor merges standard output and error.
Open Output for a snapshot, select a line to jump and reopen to refresh.
The newest 256 KiB, up to 1,000 lines and 1,024 characters per line, are
retained. The completed job says `(truncated)` if the byte or line
limit discarded rows. Incomplete leading rows do not become paths.
Waiting for input can delay pipe draining. Stop or normal editor exit
kills the active process group. Detached children can outlive it.
This runner does not emulate an interactive terminal.

Locations use plain `path:line:column:`, `path:line:`, MSVC's
`path(line,column):` or `path(line):`, Ruby's `ruby: path:line:`, OCaml's
`File "path", line N, characters A-B:` and Chez's `at line N, char M of PATH`
in exception messages. Windows drive letters are accepted.

Local builds track Make and Ninja directory messages as output arrives.
When parallel Make recipes run Ninja and CMake, the editor retains
earlier build directories as well as those in echoed, literal
`cmake --build DIR` recipes. It ignores Ninja progress rows that quote
diagnostic text inside a command. If multiple source paths exist, pick
the file you meant before jumping.
A diagnostic keeps its source directory even after the corresponding
message scrolls out of the retained log. If a tool omits these messages,
the editor recognizes a literal directory in `make -C`, `ninja -C`,
`cmake --build` or `ctest --test-dir`, including quoted paths with spaces.
Both the output picker and error navigation use the directory for that
line. Absolute paths still work. A jump must lead to an unchanged file
inside the project. For custom shell scripts or presets that change
directory silently, emit absolute paths. Existing profiles need no changes.

When recursive Make jobs at the same depth overlap, a relative
diagnostic can have several possible source directories. The editor
retains those directories with the log entry. `M-g n`, `M-g p` and
`C-x p O` open a unique matching file directly. When more than one file
matches, filter by path and press Return or `C-g` to cancel. Ambiguous
rows have no source gutter mark. Absolute paths or GNU Make's
`--output-sync=recurse` avoid this ambiguity.

Positions start at one. Direct clang, clang++, Swift, Dune and
OCaml compiler invocations use UTF-8 byte columns.
Simple prefixes like `xcrun` and `ccache` work too. Racket and raco count
characters from zero and expand tabs to stops eight columns apart.
Other commands default to Unicode scalars. For builds behind a shell
script or Make, set the
unit in the launching buffer's mode, for example
`(mode-default! 'cpp 'compilation-column-unit 'utf-8)`. The choices
are `auto`, `scalar`, `utf-8`, `utf-16` and `display` (terminal cells
with eight-column tabs). A build keeps its unit until the next run.
Run Saved Scheme Script always uses scalars. Chez can point just past
the offending character. The editor rejects outside-root locations,
dirty targets and files modified after launch. For visited files the
editor checks the saved text as well as the modification time. For other
files, a writer that restores the old timestamp can escape detection.
The same 2 MiB UTF-8 source limit as project search applies.

### Win32 and GTK

Launch with no files to start in `*scratch*`. Click a shortcut to open a
file, run a command, or visit Workbench, a terminal or a Scheme REPL.
You can also start typing. The shortcuts disappear on the first edit
and never become part of your text.

Drop a local file on the editor or use Ctrl+O. Ctrl+S saves, Ctrl+Tab
switches buffers and Alt+X opens the Scheme command picker. Use
`C-c W` to open Workbench. Click a tab to switch buffers, or the
arrows to reach hidden tabs. A dot
marks unsaved edits. Click × on the active tab to close it. When
closing, choose whether to save each modified buffer. Cancelling keeps
unsaved buffers open.

In the Windows picker, resize the dialog to see more entries or read
long paths. The count at the bottom shows how many results are listed
and, when the command limits the list, how many matched in total.
Use Up/Down or Ctrl+P/Ctrl+N to move one row, Page Up/Page Down to move
by a screen, Return to accept and Ctrl+G or Escape to cancel. Tab
retains the command's own completion behavior.

Alt is Meta in the editor. Alt+B and Alt+F move one word. Alt+< and
Alt+> move to the start and end of the buffer. Alt+: opens the live
Scheme prompt. F1 opens the same help prefix as Ctrl+H. F3 starts a
keyboard macro and F4 finishes and runs it. Use F10 to reach the menu
bar. During debugging, F10 steps over a call. An explicit binding or
a pending key sequence also takes precedence over the menu. In a
terminal buffer's char mode, ordinary Meta characters and function
keys go to the child while Alt+X opens commands.

Use `C-x right` and `C-x left` to switch buffers. Ctrl+/ and Ctrl+_
undo, and Ctrl+Alt+/ redoes. Ctrl+Backspace and Ctrl+Delete cut a
word. Ctrl+Up and Ctrl+Down move by paragraph. Use Ctrl+Home and
Ctrl+End for the buffer boundaries. In source modes that support it,
`C-M-\` reindents the
selection. In Org, Ctrl+Return and Ctrl+Shift+Return insert a heading
or a TODO after the subtree. Windows keeps Right Alt available for
AltGr. Desktop shortcuts depend on the active keyboard layout.

Finish an input method composition before clicking another tab or
pane. Pending text stays out of the document and undo history. A
numeric argument such as `C-u 3` repeats ordinary typing and leaves
an input method commit as a single edit. No profile change is needed.

Use `C-x 2` to split below or `C-x 3` to split right. Select a pane
with the mouse or `C-x o`. Each pane remembers its own point and
scroll position, even with the same file open in both panes. The
wheel scrolls the pane under the pointer. Use a horizontal wheel or
Shift+wheel to pan long lines. Win32 uses the system settings for
lines and columns per wheel turn. Small scrolls accumulate separately
in each pane and do not affect Ctrl+wheel zoom. The scrollbar follows
the selected pane.

Drag a divider to change pane sizes. `C-c w b` balances the panes.
`C-c w u` undoes one layout change, including an entire drag.
`C-c w r` redoes it. Proportions follow the layout through window
resizes, buffer switches and session restores. A terminal can reuse
the same splits in character cells. Cocoa retains its native sizing.
`C-x 0` removes one pane and `C-x 1` keeps only the current pane.
Both commands leave the underlying buffers open.
When the window gets too small to show the layout, the focused pane
fills the available space until the window grows again.

Use `C-c t` for the project shell and `C-c z z` for a Scheme REPL.
They run in ordinary terminal buffers. `C-c C-j` switches to read-only
line mode for selecting output, `C-c C-k` returns to character mode,
`C-c C-c` interrupts the child and `C-x k` closes the buffer.
Ctrl+Tab also works while the shell is waiting for input.

Both windows use Scheme highlighting, Org folds and the active profile's
palette. Win32 uses DirectWrite and GTK uses Pango for text layout.
`M-x set-frame-font` lists installed fonts and accepts a family followed
by an optional size such as `Consolas-16`. Use `M-x set-font-weight` to
adjust weight. Ctrl+plus, Ctrl+minus and Ctrl+0 change or reset zoom.
Holding Ctrl while scrolling the mouse wheel also changes zoom.

The Windows preset tests the window and terminal separately using the
same executable. With Xvfb, xauth and xdotool installed, the Unix test
suite also exercises GTK keyboard input and file editing in a virtual
display.

### Cocoa on macOS

Run `out/daily/revemacs` with optional local UTF-8 paths.
A missing file starts empty. For the module build, add `chez_cocoa` to
the build targets and pass `gui.scm` in place of `tty.scm`.

The editor uses one AppKit window, a tree of scrolling plain-text views
and a status line. It loads the Scheme Workbench commands.
For source files over 262,144 characters and 4,096 lines, TextKit lays
out the visible region and the end of the file on demand. Dragging the
scrollbar can skip intervening paragraphs. The estimated height can
change as you visit new regions, but idle layout no longer moves the thumb.
For other large plain-text files, the scrollbar starts with an estimate based
on line lengths and the available width. TextKit refines the height as
it lays out wrapped lines and fallback fonts in the background.
Open additional files from the File menu or with ⌘O. Prompts and
filtered lists use the bottom minibuffer. Click a candidate to accept
it or press Escape to cancel. Both front ends use the minibuffer for
confirmations. When asked to discard unsaved changes, type `yes` and
press Return to discard. Empty input, any other answer or C-g keeps
the edits.

| Key | Action |
| --- | --- |
| ⌘O or C-x C-f | Complete a path, visit a new file or open Dired |
| ⌃⌘F or Globe-F | Toggle macOS full screen, including in the project terminal |
| ⌘2 / ⌘⇧E / ⌘1 | Split above and below / focus the other pane / keep only this pane |
| ⌘B | Switch buffers or create one by typing a new name |
| ⌘] | Cycle through open buffers |
| ⌘S | Save the displayed buffer using the same guarded writer as the terminal |
| ⌘Z / ⌘⇧Z | Undo / redo one workspace group |
| ⌘D | Duplicate the selection or current line |
| ⌘/ | Toggle comments using the file mode or a prompted prefix |
| ⌘L | Go to a one-based line number |
| ⌘F | Select the next literal match, wrapping once |
| ⌘⇧R | Reload the Scheme profile and rebuild the Scheme menu |
| ⌘R | Enter literal search and replacement text, then confirm applying to every buffer |
| ⌘A / ⌘X / ⌘C / ⌘V | Select all, cut, copy or paste through AppKit |
| ⌘W / ⌘Q | Close pane, tab or buffer in that order / quit the session |

The **Scheme** menu is populated from the declarations in `init.scm`.
It also exposes moving lines, changing case, selecting a line, trimming
and inserting text. File → Reload Scheme Profile updates declarations.
For a two-buffer check, open two files containing the same word, use ⌘R
and confirm, inspect each with ⌘], then undo with ⌘Z. Use ⌘⌥S to
save all named changes. The discard prompt never saves. The standalone editor has one window,
with no live preview or syntax-aware commenting.

The Scheme loop receives completed AppKit edits and selection changes.
Marked text stays in the view during composition. A committed replacement
becomes a single workspace edit. AppKit's own undo manager is disabled.
The core translates UTF-16 ranges to scalar positions and rejects split
surrogates. Commands and undo compare snapshots, then send
the span between their unchanged prefix and suffix. Initial display, cycling to an unseen buffer,
updates to a different document in another pane and error recovery
synchronize the whole buffer. Views of the same file receive the same
incremental splice. Each NSTextView maintains a full copy for layout.

Run the opt-in test from a logged-in macOS desktop.

```sh
cmake --build --preset daily --target check-emacs-gui
cmake --build --preset daily --target check-emacs-ui
cmake --build --preset daily --target check-emacs-remote-ui
```

The second target samples the production renderer's pixels in a fixture
covering Org, text selection, file completion, Dired, the project sidebar
and Workbench. The third drives native remote editing with a local SSH
stand-in and the real helper. The first target launches a temporary
window and posts local AppKit key events.
It exercises input after emoji, simulated marked text and commit, grouped
undo and redo, duplication, selection replacement, save, live opening,
splitting, the buffer picker, profile reload, find, multi-buffer replacement,
focus after prompts, external file conflict, cancelling and confirming
a single-buffer close, completion, untitled Save As and a live shell.
It also navigates Workbench, filters Dired, checks selection after
cancelling Find file and leaving Dired, transfers text via private
AppKit pasteboards, replaces a yank and undoes both edits.
The checks include a nested three-pane layout, live theme switch,
line number and keyword attribute checks and an IME commit after splitting.
It filters lines, cancels and revisits locations, edits Org tasks
and checks checkbox clicks and undo. The mouse probe verifies the glyph
and hit view, then sends a synthetic event directly to that text view.
Events can target the test process's visible
window even when the app has no system keyboard focus. The test injects marked text directly
through NSTextInputClient. It does not operate a system IME candidate
window or measure physical keyboard latency. A local run logged an
IMKCFRunLoopWakeUpReliable port warning during the simulation. Verify
real input sources before relying on this for extended composition work.

When composing over a selection in a Cocoa document or minibuffer,
pressing Escape to cancel restores the original text and selection if
the input method removes the marked text. In a prompt the first Escape
cancels composition and the next dismisses the prompt. The document's
modified state and undo history stay intact. If the input method keeps
composing or commits a candidate, Rev respects that result.
You can scroll away from an unfinished composition. Continuing to
type brings its insertion line back into view. With Apple Shuangpin,
the system candidate strip may stay behind until the next letter
after a window move. You can still select a candidate directly with
Space or a number. Existing `init.scm` profiles need no changes.
See the [Org and input method checks](METAL.md#chinese-input-on-macos).

### Full-screen terminal

For a terminal that behaves like an ordinary buffer (split panes, `C-x o`,
`C-x b`, `C-s` scrollback search), run `M-x term` (`ansi-term` or `vterm`).
Use `C-x 4 t` (`term-other-window`) to put a terminal in another pane.
It splits a single pane or selects the existing terminal for this
directory. Press `C-c C-z` to return to the document you came from.
The shell keeps running. Use `C-u C-x 4 t` or `C-u M-x term` for a
second independent terminal in the same directory. In char mode
ordinary keys go straight to the PTY while `C-x`, `C-c` and `M-x` stay with
the editor. Use `C-c C-j` for read-only line mode, `C-c C-k` to resume char
mode, `C-c C-c` to send Ctrl-C, `C-c C-x` for Ctrl-X, `C-c C-d` for EOF,
`C-c C-l` to send Ctrl-L for a redraw, `C-c C-y` to paste from the kill
ring, and `C-x k` to close the buffer and kill its process. Cocoa
Command-V and terminal bracketed paste respect the child application's
paste mode. A shell without bracketed paste may execute pasted lines
immediately. Modified arrow keys go to the PTY in char mode.
The legacy full-screen terminal (`C-x p s` / `⌘4`) remains available.

On macOS both the `term` buffer in char mode and the full-screen
terminal accept native input methods. The preedit appears at the
terminal cursor and scrolls horizontally if it outgrows the pane.
Selecting a candidate sends the committed text to the PTY. Cancelling
with Escape sends no preedit text. In a `term` buffer the editor
prefixes `C-x`, `C-c` and `M-x` cancel unfinished input before acting.
For example, `C-x o` switches panes and `C-c C-j` enters line mode
without sending the unfinished syllable to the shell. Hiding the
full-screen terminal with `⌘4` also clears unfinished input.
Control keys, arrow keys and paste keep their terminal behavior outside composition.
Existing `init.scm` profiles need no changes. In `-nw` the host terminal
continues to handle composition.

Switching from a numbered file to `M-x term` keeps a blank margin in
that pane. Its width follows zoom and the last file's line number
width. A pane without line numbers gives all its columns to the shell.
Existing profiles need no changes. To reserve at least six digits,
import `(cf extensions)` and add
`(set-default! 'display-line-numbers-width 6)` to `init.scm`.
In a mode hook, use `set-local!` instead.

`out/daily/revemacs -nw` starts the editor on a POSIX terminal.
Give UTF-8 paths for any initial buffers, including new files.

| Keys | Operation |
| --- | --- |
| Arrows or C-b / C-f / C-p / C-n | Move by text cluster or logical line |
| C-a / C-e | Start or end of line |
| C-SPC, then move | Extend a selection from the mark |
| C-g / C-l | Cancel selection or prompt / repaint |
| C-s / C-r | Search forward or backward. Accept with RET, select with C-j |
| C-u 3 C-f / M-3 M-f | Move three characters / three words |
| C-q TAB | Insert a literal tab |
| C-x C-q | Toggle buffer read-only status |
| C-x h | Select the entire buffer |
| M-w / C-w / C-k / C-y | Copy / cut / kill to end of line / yank from the session kill ring |
| C-x C-f | Complete a path, visit a new file or open Dired |
| C-x 2 / C-x o / C-x 1 | Split above and below / focus the other pane / keep only this pane |
| C-x C-b | Ibuffer. Move with n / p, select with RET, return with q |
| C-x b | Switch or create by name. Empty RET selects the previous buffer |
| C-x → / C-x ← | Cycle forward or backward through open buffers |
| C-_ or C-x u / C-M-_ | Undo / redo in this buffer |
| C-c , z / C-c , Z | Undo / redo the latest workspace transaction |
| C-c , R | Reload the Scheme profile without losing edits |
| C-c , h | Show the editing shortcuts |
| C-c , r | Replace across all open buffers after typing yes |
| C-x C-s | Save the current buffer |
| C-x k | Close the focused buffer, except the last one |
| C-x C-c | Exit. Type yes to discard outstanding changes in any buffer. |

Both hosts accept UTF-8 paths relative to the launch directory, absolute
paths and ~/ paths. A new file is created only on save. Reopening a path
focuses the existing buffer, including its unsaved edits. Directory aliases
are resolved while the final filename is kept literal. Adding buffers
preserves undo and redo. Subsequent workspace replacements include the
new buffers. A pending draft still requires
an explicit restart with --recover. Cocoa users migrating from the first
split implementation should use ⌘⇧E for the other pane. ⌘O now opens files.

See [workspaces](#workspaces-and-window-history) for pane commands.
Closing a buffer releases its lock and asks before discarding unsaved
edits. History retains changes to surviving buffers, including the
surviving part of grouped edits. Undo never reopens a closed buffer.
On Cocoa, ⌘W quits when only one buffer, pane, tab and frame remain.
⌘Q quits the whole application. If any buffer has unsaved edits, Cancel
keeps the session open. Continue discards those edits and quits.

For example, search with C-s, type a word and press C-j. Cut with C-w,
switch buffers with C-x b RET and insert with C-y. Save both with C-u C-x s.
The asterisk marks a revision different from the last save.
Bracketed paste inserts one undoable edit, including literal control bytes.
Consecutive ordinary typing shares an undo step for up to 20 characters.
A command, a change of position or a switch to another pane starts a new
step, even when both panes show the same insertion point. Use `C-u 3 C-x u`
for three edits or `M-x undo-only` for a single step. Editing a different
buffer leaves this buffer's redo history intact.

An operation that changes several documents stays together. Undo it
from an affected buffer. If a participant has newer edits, undo those
first. An edit that invalidates a joint redo also invalidates later
redos dependent on it. The history keeps up to 64 groups per buffer
and up to 512 in total. `group-undo` and `group-redo` retain the old
chronological workspace behavior.

The viewport renders visible slices and updates changed rows. Long lines
scroll horizontally at point. Widths use the core VT scalar tables and
eight-column tabs. The Windows, GTK and Cocoa editors measure each tab
stop as eight spaces in the editor font. Mode-specific indentation
steps are independent of these tab stops.
Motion and deletion handle common combining marks and
the core emoji sequence table. Vertical movement uses display columns
with a scalar fallback beyond 8,192 columns. Unusually long clusters,
bidi and terminal-specific widths can still disagree with the display.
The `-nw` editor accepts committed IME text from the host terminal. It has
no graphical candidate window, system clipboard or review screen.
The terminal supplies one copy for duplicate and prompts for a missing comment prefix.

Save writes a temporary sibling. New paths use exclusive creation. For
existing paths the writer requires an owned, owner-writable regular file
with one link. A file deleted on disk since it was loaded is written back with exclusive
creation. It checks the previously loaded bytes and path identity
before renaming, preserves permissions and copies ACLs and extended
attributes on macOS. Linux rejects extended attributes. Concurrent writers
can still race between the final check and rename. Keep a separate backup
for important files. A failed save leaves the in-memory changes available.

With Python 3 available, `core.chez-tty` sends PTY input, verifies saved
bytes and checks terminal restoration. Set `EMACS_CHEZ_TTY_BENCH=1` and
run `ctest --test-dir out/chez-only -V -R '^core.chez-tty$'` to include
the input benchmark. On Apple Silicon, after ten warmups, 100 single-byte
appends gave these p50 / p95 timings in milliseconds.

| Standalone build | 16 characters | 1,000,000 characters |
| --- | --- | --- |
| Draft checkpoints | 0.031 / 0.038 | 0.033 / 0.047 |
| Profile reload | 0.025 / 0.035 | 0.026 / 0.036 |
| Live buffer management | 0.032 / 0.043 | 0.028 / 0.030 |
| Shared pane support, single view | 0.032 / 0.047 | 0.031 / 0.036 |
| Shared pane support, two views | unmeasured | 0.037 / 0.042 |
| Modes and narrowing, single view | 0.031 / 0.035 | 0.031 / 0.035 |
| Modes and narrowing, two views | unmeasured | 0.037 / 0.044 |
| Modes and narrowing, last 32 characters visible initially | unmeasured | 0.033 / 0.041 |

Runs vary with system load. This measures the PTY write
through receipt of the final cursor-show sequence at 90 by 12 cells.
These short bursts exclude draft writes, terminal rendering and display latency.

### Editing code without Elisp

Rebuild both native modules after updating this checkout. The text FFI now
separates visible reads from persistence. Existing personal profiles can
keep their command handlers. To adopt the mode rules, import `(cf profile)`
and call `(editor-defaults!)` before `profile-serve`. The bundled profile includes Scheme, Elisp, C-family,
Python, shell, Ruby, JavaScript, Go, Rust and Swift rules among others.
The standalone hosts use file suffixes. Language servers require an
explicit [connect command](#language-tools).

| Terminal | Cocoa | Action |
| --- | --- | --- |
| C-x n n | ⌘J | Narrow this buffer to a nonempty selection |
| C-x n w | ⌘K | Widen to the entire file |
| C-c , / | ⌘/ | Toggle line comments using the mode prefix, prompting when absent |
| C-c , e | ⌘E | Select the innermost Scheme list, repeat to expand |
| C-c , w | Scheme → wrap-form | Wrap selection in parentheses or insert an empty pair |
| C-c , S | Scheme → splice-form | Remove the enclosing Scheme list delimiters |
| C-c , > or < | Scheme → shift-right or shift-left | Shift current or selected lines one level |
| TAB | TAB | Apply the mode's indentation rules or advance to the next tab stop |
| RET | Return | Insert a line break with mode-specific indentation |

For example, in a .scm file search for a symbol in a nested expression.
Select its enclosing form, narrow, wrap it, then insert a function name
inside the new pair. Undo and redo the change. Save while narrowed, widen
and check the surrounding code. The PTY suite runs this workflow on a
copy of the editor's own hooks library and imports it in a new process.

Narrowing affects all panes of the buffer. Point, mark, line numbers,
select-all, searches and command offsets become relative to the visible
text. Each buffer contributes only its own visible portion to a workspace
replacement. Save, save hooks and recovery drafts always see the full file.
Narrowing creates no edit and does not mark a file dirty. Repeated narrowing
restricts further. Widen restores the whole file. Undo within a restriction
keeps it. Crossing its boundary on a changed document widens the buffer.
Undo in an unrelated file keeps the current restriction. Recovery starts with the entire file visible.

Scheme form selection understands `()`, `[]` and `{}`, escaped strings, vertical-bar
identifiers, character literals, line comments and nested block comments.
It starts at the visible beginning. Each `#;` skips one datum, including
ordinary quotes, vectors and nested comments. An incomplete commented
form stops structural edits. Quoting and vector prefixes outside
delimiters are excluded from `select-form`.
Splicing is a lexical edit and can change meaning. Review before saving.
Scheme indentation tracks open forms and argument alignment within a
bounded prefix. Very long forms and reader extensions can defeat that
heuristic. Paste remains literal.

### Reloading standalone commands

The embedded editor discovers a personal profile automatically. For the
module build, or to select a particular copy, run

```sh
CHEZ_EDITOR_PROFILE="$HOME/.config/revemacs/init.scm" scheme/run tty notes.txt
```

Keep insert-text and find-next with one string parameter each. The names
gui-edit, tty-erase and the built-in coding command names in
[cf/coding.scm](cf/coding.scm) are reserved. Edit the command declarations passed
to profile-serve. The hosts consume those commands and their key vectors.
Full Emacs preferences and the separate bindings vector are ignored.
The terminal reads nested suffixes under C-c, C-x, M-g and M-s.
R, h and z are built in. The [Workbench packages](#workbench-packages-in-scheme)
also have dedicated key sequences. Cocoa maps simple s- keys and s-RET
and lists commands in its menu.

Save the profile and use C-c , R or ⌘⇧R. The editor evaluates top-level
definitions in a fresh environment and checks command names, signatures
and argument declarations before replacing handlers. A load error keeps
the previous commands. Buffers, undo, drafts and panes survive reload.
Profiles run with your permissions. Side effects from trusted Scheme code
cannot be rolled back. Use `M-x restart-emacs` on macOS or Linux to
start a fresh standalone editor with the original launch arguments.
Save modified buffers and finish pending commands first. Enable
`desktop-save-mode` to restore the current layout on startup.

### Standalone mode rules and command hooks

Add declarations before profile-serve. Reload with C-c , R or ⌘⇧R.
These examples use the same (cf hooks) import as the file hooks below.

```scheme
(editor-mode! 'python '(".py" ".pyi") "#" 4)
(editor-mode! 'project '(".build") "//" 2)

(command-hook! 'before-command
  (lambda (name path point)
    (when (and (eq? (mode-name (current-edit-mode)) 'project)
               (equal? name "trim"))
      (error 'project "Keep significant trailing whitespace"))))
```

The last matching suffix wins, case-insensitively. Use #f to prompt for
the comment prefix and 0 for ordinary Return and Tab handling unless
the mode has its own key binding. The allowed width is 0–16. Reloading
applies new rules to buffers that use automatic mode selection.
Use mode-name, mode-comment and mode-indent on (current-edit-mode) inside
a command or file hook. A workspace command runs with the focused mode.

Both before-command and after-command receive a command name, the focused
file path and a zero-based point relative to the accessible range.
After-command observes the result point after validation but before
publication. Throwing from either hook cancels the whole command and
preserves redo. Hook side effects outside the editor cannot be undone.
One workspace command fires each hook once, regardless of buffer count.
These events cover dispatched Scheme commands. Direct host navigation,
narrowing, history and recovery do not dispatch them. File I/O has its
own events. Terminal typing uses insert-text, Cocoa input uses gui-edit.
Avoid slow work in hooks on this path. A failed profile reload keeps
the previous mode rules, commands, hooks and position preference together.

See [implementation experiments](EDITING-NOTES.md) for the range model,
failure cases and repeatable measurements.

### File hooks and remembered positions

The standalone profile imports `(cf hooks)`. For a personal copy of an
older profile, add that import and place the following declarations
before `profile-serve`. The first line enables the equivalent of the
Workbench `save-place-mode` preference. The optional check illustrates
how to reject a save without changing the buffer.

```scheme
(remember-positions! #t)
(file-hook! 'before-save
  (lambda (path text)
    (when (and (equal? (path-last path) "notes.txt")
               (zero? (string-length text)))
      (error 'notes "Refusing to save empty notes"))))
```

| Event | Second argument after path | When it runs |
| --- | --- | --- |
| visit | Disk text or #f for a new file | Once before adding a buffer, before draft recovery |
| mode-activated | `visit`, `change`, `reload` or `save-as` | Validate the destination mode using `(current-edit-mode)` before accepting it |
| before-save | Proposed text | Before the guarded file write |
| after-save | Saved text | After the file and saved revision are updated and draft cleanup succeeds |
| before-close | Boolean indicating unsaved edits | After any discard confirmation, before removing a buffer |

Hooks run synchronously in registration order. Paths and text are
immutable. Raise an error to stop a visit, save or close. An after-save
error leaves the file saved. Batch saves run these notifications after
publication in buffer order. One failing notification no longer skips
another buffer. Quitting checks all before-close hooks before
clearing drafts. Reopening a path that is already loaded only changes
focus. Hooks are per buffer, including when that buffer has two panes.
Reload replaces the complete hook list and position preference together
with the commands. A failed reload preserves the previous set. The full
Emacs and line-oriented hosts ignore these standalone registrations.

On clean buffer close or normal exit, the bundled profile stores the
focused scalar offset and the disk content digest in a private `point`
file beside the draft. Reopening restores point only for matching content.
Corrupt or inaccessible position records are ignored. Discarding edits
does not replace the previous position. Use `(remember-positions! #f)`
to stop reading and writing positions without disabling draft recovery.
Existing records remain on disk.

### Recovering standalone sessions

Both tty and gui write plaintext UTF-8 drafts under ~/.chez-editor by
default. Set CHEZ_EDITOR_STATE to an absolute private directory with
an existing parent, or to off to disable drafts, position storage, recent
files and session locking.
Use off before opening sensitive files if local plaintext copies are
unacceptable. Each path gets a private directory and an advisory lock.
Another standalone session using the same state root and path will refuse
to open it. Empty directories can remain after exit.

After a crash, use `M-x recover-file` in a running editor and choose
the original local path, even for a file that has never been saved.
With `C-u`, choose the original disk encoding first. The command adds
one undo step and leaves your recovered edits unsaved for review.
Existing profiles need no changes.

To recover several files at startup, use the following command or
substitute gui for tty. Starting normally with a pending draft stops
and prints its location.

```sh
scheme/run tty --recover notes.txt second.txt
```

If the disk version changed, use `M-x recover-file-as`. Choose the
original path and a new local filename. Rev Emacs moves the draft into
the new UTF-8 file, verifies the copy before removing the draft and
opens the result. Open the original alongside it to compare. The
command refuses open or existing destinations. If several drafts
exist for one path, inspect them separately in the reported directory.
Saving, returning to the saved revision at a checkpoint, or explicitly
discarding edits clears corresponding drafts.

Idle checks run at least 400 ms apart, or after about three seconds of
continuous input. Save and Save As also try to checkpoint the latest
changed revision before writing. A full state directory does not
prevent saving a single file. Save All requires every draft in a
multi-file batch when recovery is enabled. A rejected save triggers
another immediate checkpoint attempt. Existing profiles need no changes.

If the disk or quota fills, free space or use Save As to write a new
file on another volume. A `Draft write failed` message lists the
buffers whose latest changes may exist only in memory. Keep them open
until you can save. The editor still attempts the other drafts. If
someone else replaced a draft, set it aside before retrying. Save All
reports how many files reached disk before it stopped.

On Windows the editor also checks the temporary file's length after
flushing and closing it. If that length differs from the encoded text,
the save stops with `cannot write file`. The original stays in place
and the buffer remains modified. Retry after checking available space.

After an interrupted replacement, a single draft for the old disk
revision can already match the saved file. Rev Emacs checks the full
text against a second disk read before clearing that redundant copy.
Different content still requires explicit recovery. Draft writes are
synchronous and can pause input for large files. An interruption can
lose recent edits or leave a partial set of drafts and temporary
siblings. Prompts and ongoing IME composition can delay checkpoints.
Use a desktop to preserve the layout. Drafts contain neither selections
nor undo history.
The PTY test kills subprocesses and checks recovery, including an empty
replacement, a new file, competing opens and external changes.

### Line-oriented host

```sh
scheme/run native one.txt two.txt
```

Start with local UTF-8 files. Omit file arguments for one empty buffer.
The prompt shows the zero-based buffer slot, point and mark. Enter
one command per line. Example with two files containing `alpha` follows.

```scheme
(trim)
(duplicate 1)
(replace "alpha" "beta")
(show 1)
(undo)
(redo)
(switch 1)
(goto-line 1)
(insert-text "Title: ")
(show)
(write-new "two-edited.txt")
(write-new "one-edited.txt" 0)
(quit)
```

Use `(help)` for Scheme command names. Supply arguments explicitly,
including a literal prefix for `(comment "//")`. Replacement applies
to all open buffers immediately in memory. Save individual outputs
under unused names. Existing files are never overwritten. EOF and
`(quit)` discard unsaved edits. The line host has no live preview,
automatic recovery, graphical windows, keymap or input method.

[cf/native.scm](cf/native.scm) invokes the same handlers in process.
Each command forks private C++ buffers from shared snapshots. Every
slot must submit and the result must validate before publication.
The Scheme callbacks `undo` and `redo` retain chronological workspace
order. A host can call `(view 'undo-buffer)` and `(view 'redo-buffer)`
for the selected document's history. Stale views and operations
after session teardown are rejected. Run on one writer thread and use
`call-with-editor` to scope all native handles. The independent adapter
implements range reads, line queries, point, edits, copies, original
source slices and submission. Use interactive session actions for window,
file and process operations. The old external peer protocol is gone.
