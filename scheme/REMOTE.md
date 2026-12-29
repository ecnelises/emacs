# Native remote development

Press `C-x p S` (`project-open-ssh`) and enter `dev@host/work/project`.
The command opens the remote directory picker. Choose a file, then use
`C-x p f` to search that tree or `C-c l s` to connect its language server.
Set up the host alias and remote helper below before the first visit.
On Windows the client keeps remote paths in POSIX form, including
language server diagnostics and definition jumps.

Use `C-x C-f` and enter `ssh+native://dev@host/work/project/main.cpp`.
To browse first, enter `ssh+native://dev@host/work/project/` with a
trailing slash, or use `C-x d`. Filter names, press Return on a directory
to enter it, or choose `../` to move up. Return on a file opens an ordinary
editable buffer with undo, language mode and `C-x C-s`.

Existing `ssh://` URLs keep the [single-file Python transport](DAILY.md#editing-an-ssh-file).
The standalone editor runs both clients in Chez. An old Elisp remote
configuration or helper built before ER3 needs migration.
For build diagnostic navigation, update the app and the helper together.
This app also accepts the original ER3 helper for file operations, jobs
and viewing output. Earlier clients may reject the added `locate`
capability during the handshake.

## Install the helper on the host

Build from the same revision on a macOS or Linux host with CMake,
Ninja and a C++23 compiler. Saving requires `getentropy`. This target
does not require Chez. The helper uses POSIX paths on all clients.

```sh
cmake --preset core
cmake --build --preset core --target emacs-remote
install -d "$HOME/.local/bin"
install -m 755 out/core/emacs-remote "$HOME/.local/bin/emacs-remote"
```

The editor launches `emacs-remote` through noninteractive OpenSSH.
Configure authentication, host verification, port and other options
under an OpenSSH alias first. The command must work on the remote
noninteractive PATH. Shell startup must leave stdout clean. If necessary
put a literal absolute remote path in the trusted Scheme profile, then
reload with `C-c , R`.

```scheme
(import (cf hooks))
(editor-remote-helper! "/opt/editor/bin/emacs-remote")
```

Existing profiles use your normal OpenSSH configuration. To keep
editor hosts in a separate **trusted local file**, add the following
to `init.scm`. This passes the path as one `ssh -F` argument for file
access, jobs, terminals and language servers. On Windows, use a local
path such as `C:/Users/me/.ssh/rev.conf`. Paths inside the remote
project and the helper setting still start with `/`.

```scheme
(import (cf hooks))
(editor-ssh-config! (path-build (path-build (getenv "HOME") ".ssh") "rev.conf"))
```

Disconnect existing sessions and reload the profile after switching
configurations. OpenSSH options such as `ProxyCommand` can run local
programs. Keep this file under your control.

This is a single helper setting across hosts. The editor never uploads
or installs binaries automatically. For the normal file and job protocols
the only remote shell command is the helper and its fixed mode flag.
Paths, file data, queries and explicitly typed build commands travel on
stdin. The helper has the permissions of the SSH login. Use trusted
hosts and repositories.

## Working within a remote tree

In the `C-x C-f` minibuffer, type `ssh+native://dev@host/work/pr`
and press `TAB`. The editor requests the parent directory and completes
the name. Pressing `TAB` on a directory enters it and lists its children
without leaving the minibuffer. If you are already editing a native file,
press `TAB` at the empty prompt to start in that file's directory. Use
`C-x d` for the same workflow with only directories visible.

* Typing an address alone never connects. Continue typing while the
  listing is pending. Later keystrokes filter the reply without allowing
  the old prefix to replace newer input. Press `C-g` to cancel.
* Use `C-n` and `C-p` to move, `TAB` to complete and Return to open.
  Matches support space-separated terms, case folding and Unicode
  normalization. Type a leading dot to include hidden names.
* Use `C-l` or `..` followed by `TAB` to list the parent. Backspace after
  a trailing slash in a listed directory also returns to its parent.
* A partial listing may omit names. Enter a literal path
  with `C-j` if a name is missing. Completion only reads directory entries.
  Opening and saving still require an existing regular file.

Opening a file directly sets its parent as the project root. Opening a
file through the directory picker uses the directory you selected it in.
Project file search preserves that root when jumping to a nested source.
To work from a higher root, use `C-x C-j`, go up via `../` and open a
file there. A picker displays results on demand. Local Dired's bulk
actions and live sidebar are unavailable on these URLs.

| Keys | Native buffer action |
| --- | --- |
| `C-x C-j` | Browse this buffer's remote directory |
| `C-x p f` | Filter files recursively below the remote project root |
| `C-x p g` / `C-x p G` | Literal search below the project root or current file's directory |
| `M-,` | Return to a previous location |
| `C-x p c` / `C-x p t` | Enter a remote compile or test command and confirm with `yes` |
| `C-x p O` | Inspect the latest job output in this root. Return on a build location jumps to the source |
| `M-g n` / `M-g p` | Visit the next / previous build or test diagnostic |
| `C-x p n` / `C-x p P` | Alternate keys for the same actions |
| `C-x p K` | Cancel the remote job |
| `C-c g` | Choose Git status, working-tree diff or index diff and confirm with `yes` |
| `C-g` | Cancel the active request |
| `C-x p =` | Compare this buffer with a fresh read-only SSH snapshot |
| `C-x p R` | Fetch and verify the latest remote version, with undoable replacement |
| `M-x remote-disconnect` | Close idle native file and job connections |
| `C-x p W` | Save a new local copy and keep editing the SSH buffer |
| `C-x C-w` | Save as a new local file and switch to that file |

Recursive operations skip hidden entries and links. Search reads on-disk
UTF-8 files up to 2 MiB per file and 64 MiB total. It checks the file
digest and literal text before selecting a match, including in open
buffers. Each scan visits at most 20,000 entries and 24 subdirectory
levels and returns at most 2,000 rows. A partial result is labelled.
Directory and file names must be UTF-8 without control characters.

## Saves, reconnects and limits

A persistent `--workspace` channel serves **one file request at a time**.
It checks ER3 capabilities and streams consecutive groups of eight
32 KiB pages using the existing ER1 UTF-8 boundary rules. The editor
validates their order, offsets and total byte count before publishing a
complete document up to 16 MiB. There is no unbounded lazy file view.
The old ER1/ER2 single-file modes remain independently usable.

Each save sends a single difference between the saved base and the
current snapshot, using Unicode scalar offsets. The helper checks the
entire original document, applies the change in the C++ text core and
verifies the proposed digest before staging the range replacement. It
uses the shared file-version check, advisory lock, metadata checks and
same-directory rename. It refuses final symlinks, hard-linked files,
unowned files and unsafe directory permissions. Noncooperating external
writers can still race the final check. Commits made before further
typing only mark the acknowledged revision saved.

File operations have a 30-second limit. The editor refuses to reload the
profile during a pending SSH save. Retry `C-c , R` after the save finishes.
Switching hosts, reloading the profile, cancelling or losing transport
closes the channel. The next request can reconnect. Interrupted writes
are never automatically replayed. Verify the remote file before retrying.
On a conflict or lost reply, keep the buffer open and make a local copy.
These buffers are excluded from local drafts, recent-file history and
Save All. There is no crash recovery for unsaved remote edits.

### Recovering from a conflict or interrupted save

Press `C-x p W` (`M-x remote-save-copy`) to write the current buffer to a
**new local UTF-8 file** and verify the copy. This works offline and
keeps the SSH address, unsaved state, undo history and any unconfirmed
save. It refuses existing, open or symbolic-link destinations. Widen
first if narrowed. Use `C-x C-w` to switch to a new local file instead.
Both commands work in `ssh://` and `ssh+native://` buffers. Existing
profiles need no changes. For a custom key in `init.scm`, import
`(cf extensions)` and use `(global-set-key! "C-c j" 'remote-save-copy)`
on a free binding.

Use `C-x p =` (`M-x remote-diff`) to open [Ediff](DAILY.md#comparing-and-merging).
A is your live buffer. B is a read-only snapshot fetched from the server.
Use `n` and `p` to move, `=` to highlight characters, `b` to copy one change
from B into A, `u` to restore the hunk and `q` to return. `g` recalculates
against the same snapshot. Quit and run `C-x p =` again to fetch a new one.
`ediff-current-file` and `diff-buffer-with-file` use the same comparison
for both SSH transports. You can bind `'remote-diff` in `init.scm` in the
same way as `'remote-save-copy`.

Comparing never writes to the server or acknowledges a pending save.
Taking a hunk changes the live buffer and leaves the previous save
base in place. If the server has changed, a normal save still checks
against that base. Make a copy of any work you need to keep before
accepting a full reload.

Use `C-x p R` (`M-x remote-revert-buffer`) to fetch the current file
without writing anything. The native transport opens a fresh connection.
The same command works in a Python-backed `ssh://` buffer.

- Matching the current buffer acknowledges the remote contents and marks
  the current revision clean. No undo entry is created.
- The editor retains the most recent unconfirmed change in memory until
  verification, a successful save, replacement or close. If the server
  matches that write, `C-x p R` updates the save point and keeps subsequent
  typing or undo intact. `Remote save verified. Newer edits pending`
  means the local buffer is still dirty. Use `C-x C-s` to save those edits.
  Even undoing back to the previous save point cannot mark the buffer
  clean while a change is unconfirmed.
- If there are unsaved edits and the contents differ, type `yes` to
  replace them or `C-g` to keep them. Use `C-x p W` first for a durable
  local copy if needed. There is no automatic merge.
- Replacing the text clears selections, saved marks and overlays.
  Verifying a save without replacing text keeps them intact.
  `C-x u` after a replacement restores the old text as a local edit.
  A future save checks against the newly read remote version.
- Switching buffers, typing or saving while fetching can invalidate the
  reply. Cancelled or stale replies leave the buffer and its base intact.
  Widen a narrowed buffer before re-reading.

`M-x remote-disconnect` closes idle helper channels. It leaves editor
buffers, language servers and terminal sessions alone. Cancel any
in-flight helper request explicitly before disconnecting.

## Terminal and language servers

From a native buffer, C-x p s or C-c e opens an interactive SSH terminal
in the remote project directory. This is a separate login with a forced
PTY and SSH escapes disabled. It expects a POSIX login shell. Hide it with
C-] in Terminal or ⌘4 in Cocoa. The same project command resumes it.
Use exit to close the remote shell. A direct file visit never starts it.

In a trusted source tree, C-c l s starts a separate SSH connection for the
configured language server. The server runs on the host. The root and
document names sent over LSP use absolute paths on that host. Open sources
in the same remote project share their unsaved text with this server.
Local documents and other hosts use different sessions. Select a project
root before starting the server. A remote override can be placed in
init.scm after the editor defaults and before profile-serve.

~~~scheme
(import (cf hooks))
(editor-remote-server! 'cpp "clangd" "--background-index=false" "--enable-config=false")
~~~

Without an override the editor tries the same program and arguments as
for that language locally. Use C-c l / for completion, C-c l h for hover,
C-c l n for diagnostics, C-c l . for a definition in the same workspace,
C-c l r to reconnect and C-c l k to stop. Diagnostics and navigation use
UTF-16 positions. Widen before querying. The 1 Mi-character language
server limit still applies. Remote multi-file rename and remote automatic
formatting are unavailable. Start a remote debugger in the SSH terminal.

## Jobs and Git

A separate `--job` channel allows editing and saving during a build. Only
an explicit command and confirmation start a remote build or test. They
use `/bin/sh -c` in the selected directory with no terminal input, on
the saved files. Git actions use fixed read-only invocations, with
external diff, text conversion and submodule recursion disabled for
diffs. A repository may still configure filters, so confirm only for
trusted projects. There are no remote staging or commit commands.

The helper limits each job to 110 seconds and the client to 120 seconds.
The viewer retains the tail of completed output, up to 256 KiB and 1,000
lines per report for eight recent roots. A Git query replaces the visible
report and keeps the last build or test available for navigation. A new
confirmed build or test immediately invalidates earlier diagnostics for
that root, even if the new job is cancelled. Cancellation closes the SSH pipe.
The helper terminates the job's process group on pipe closure or timeout.
A network outage may delay detection and detached children can outlive
their parent. Check the remote state before starting a replacement job.

### Build, jump, fix and repeat

1. From a native buffer press `C-x p c`. Enter a command such as
   `c++ -std=c++17 -fsyntax-only src/main.cpp` and confirm with `yes`.
2. When it exits, press `M-g n` or `` C-x ` `` for the next project
   location. `M-g p` moves backward. Both wrap. From `C-x p O` use the
   arrow keys and Return to choose a diagnostic. A nested file inherits
   the same working root. Use `M-,` to return to the previous position.
3. Fix the error and save with `C-x C-s`. In `C-x p c` press Return to
   reuse the displayed command and confirm again. The same workflow
   applies to `C-x p t`. Only the last completed build or test of the
   same kind in this root offers a default, limited to one printable line
   of at most 72 UTF-8 bytes. Profile reload clears these in-memory reports.

Locations such as `src/main.cpp:12:7:`, Rust `--> src/main.rs:4:2` and
Chez reader errors are parsed from the cleaned output. Paths must be
project-relative or absolute inside the selected root. Leading `./`
is allowed. Parent traversal and symlinks below the root are refused.
Use root-relative paths when a build runs in a subdirectory. Line and
column numbers start at one. Each report retains the launching buffer's
`compilation-column-unit` setting. Direct Clang and Swift builds default
to UTF-8 bytes, other commands to Unicode scalars. For wrappers, set
`(mode-default! 'cpp 'compilation-column-unit 'utf-8)` in the profile.
See the [build instructions](DAILY.md) for other column conventions.

The helper captures the project directory identity and host time at
launch. Each jump reads the source again, checks metadata and content
against any open buffer, and refuses unsaved changes, different text or
an edit detected since launch. Switching buffers, moving point or editing
while waiting discards the reply. The checks rely on the remote clock
and filesystem timestamp resolution. Generated files and files with
newer timestamps may require another build. Reconcile the document with
`C-x p R` before retrying if another writer changed it.

## Local regression checks

Build the daily preset and run the following tests.

```sh
ctest --preset daily -R '^(core\.(remote-editor|remote-code|ssh)|tools\.remote(-live)?)$'
```

The tests use isolated temporary files, real helper processes, an
OpenSSH stand-in and PTY input. They exercise UTF-8 page boundaries,
shared connections, guarded patches, reconnects, name handling, minibuffer
completion during delayed replies, directory and literal search, Git,
job confirmation, interruption, terminal resumption, diagnostic navigation,
project replacement and,
where available, a real C++ compiler fix/rebuild and clangd navigation.

### Real OpenSSH checks

On Linux or macOS, run as an ordinary user with `ssh`, `ssh-keygen`
and `sshd` installed. Set `REV_TEST_SSHD` to an absolute server path
if it is outside `/usr/sbin`. These opt-in tests create temporary keys,
a private project and a connected loopback socket. They leave your SSH
configuration alone. The first interrupts uploads before the write
and drops acknowledgements after the helper commits. It checks the
remote bytes, unsaved text, a local copy, Ediff, undo and explicit retry.
The second uses `clangd` and `c++` for navigation, compiler diagnostics
and conflict review across a reconnect.

The test proxy waits 40 ms per transfer in each direction by default.
Set `REV_TEST_SSH_DELAY_MS=0` to remove the delay, or increase it to
exercise slower transfers. The delay applies to each read, so these
checks simulate a slow connection without measuring a network round trip.

```sh
cmake --build --preset daily --target check-emacs-openssh
cmake --build --preset daily --target check-emacs-openssh-project
```

To test the native Windows client against a Linux helper, run the
following in WSL with interoperability enabled and Windows OpenSSH on
PATH. Set `win` to the mounted Windows build directory. Run this from
the Linux source tree with the `daily` helper already built.

```sh
win=/mnt/c/src/revemacs/out/windows
python3 test/core/openssh-workflow.py --wsl-client \
  "$win/revemacs.exe" "$win/share/chez-emacs" out/daily/emacs-remote
```

The fixture runs the editor's project commands and Windows OpenSSH.
This verifies the transport and editing state on one machine. It
does not measure network latency or exercise graphical input.

The 2026-12-29 run used Debian 13 on WSL, OpenSSH, clangd 19 and a
40 ms delay per transfer. Both Linux checks passed, including lost
uploads and lost acknowledgements. The Windows x64 client also passed
the project check against the Linux helper, including navigation,
save, build diagnostics, conflict review and undo. The Windows check
does not inject both disconnect points. Both delayed loopback checks
also passed on macOS 27.3.1 arm64, including both disconnects and
clangd navigation. The macOS-to-Linux run remains open.

The [save benchmark](REMOTE-BENCH.md) also times 20 diagnostic jumps
between two open, small source files. A macOS arm64 Release run on
2026-12-21 measured 16.76 ms median and 17.90 ms P95 from PTY input to
the diagnostic message, including a fresh source check per jump. The
run used a warm connection to a local helper via the SSH stand-in.
It measures neither real network latency nor visible presentation.
