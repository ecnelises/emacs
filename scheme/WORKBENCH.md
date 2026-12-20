# Workbench in Scheme

Use [init.scm](init.scm) as the starting point for a trusted personal profile
at `$XDG_CONFIG_HOME/emacs/init.scm` or `~/.config/emacs/init.scm`. Keep any
existing profile and merge the changes you want. The editor skips `init.el`
and `user-lisp/workbench`. The command implementations live in [cf/](cf/).
Use `C-c W` for the dashboard, `M-x` to find a command, `C-c , R` to
reload the profile and `-Q` at startup to load the bundled profile.

## Notes, tasks and navigation

Replace the inner `append` that registers the five packages in `init.scm`
with the following expression. Create `~/notes` first. To disable a
package, omit its call from the list. Set `workbench-enabled?` to `#f`
to skip all five groups. Reloading a malformed template
leaves the last working commands in place.

```scheme
(append
  (org-commands "archive.org" "~/notes/work.org"
    '(("Task" . "* TODO %?\nSCHEDULED: %t")
      ("Note" . "* %?\n%U")))
  (consult-commands #t "~/notes/work.org" "~/notes/projects.org")
  (workbench-commands "~/notes/work.org")
  (action-commands)
  (service-commands))
```

| Key | Action |
| --- | --- |
| `C-c n` | Open the configured notes file. |
| `C-c o` | Choose a template and enter a title from any buffer. |
| `C-c a` | Filter TODOs by file, title, tags or the planning line. |
| `C-c C-c` | Toggle the checkbox or task at point. |
| `C-c C-t` | Toggle TODO and DONE on the enclosing heading. |
| `C-c $` | Archive a subtree under its year and month. |
| `M-s l` / `M-s L` | Filter lines in this buffer or all open buffers. |
| `M-g i` | Choose a definition or Org heading. |
| `M-s p` | Toggle context previews for lines, definitions and agenda entries. |

Without these custom arguments, capture appends a TODO to the current Org
buffer and the agenda uses open buffers. Capture produces one undoable
edit. Use `C-x C-s` to save it. The archive command writes the destination
on confirmation and leaves the source edit unsaved. A relative archive
path resolves beside the source file.

A template starts with a top-level heading. Use exactly one `%?` for
the entered title, `%u` or `%U` for an inactive date or date and time,
`%t` or `%T` for an active date or date and time, and `%%` for a percent.
Elisp expressions and shell commands in the old templates need a Scheme
command of their own. The template expander never evaluates input.

The optional first boolean in `consult-commands` controls preview at
startup and reload. It defaults to `#f`. Filter with space-separated
terms in any order, exclude a term with `!` and select with Return.
Preview shows up to three lines on each side. Return visits the match.
Choose another line to visit it, `Back to results` to search again or
`C-g` to cancel without moving point.

The agenda scans visible text in open Org buffers, including unsaved
edits. It also reads existing configured UTF-8 files up to 2 MiB each,
with a combined limit of 4M characters. Missing files are skipped.
A disk result opens only on acceptance and a changed revision requires
a fresh search. This is a TODO list with searchable planning metadata.
It does not expand recurring schedules or run Org Babel.

## GitHub and FreshRSS

`C-c G` runs `workbench-github-dispatch`. Pick issues or pull requests,
open or all, then select a result to read the body and comments. A PR
also offers `Show PR diff`. Lists fetch up to 50 items. You can enter
an item number directly or choose `Other repository` and enter
`owner/name`. Install and authenticate `gh` separately. It runs from the
active file's directory and handles repository selection and credentials.

`C-c r` runs `workbench-freshrss`. Set `CHEZ_EDITOR_FRESHRSS` to the
absolute path of a trusted executable, or give that path directly in
the profile for a GUI launched outside the shell.

```scheme
(service-commands (path-build (getenv "HOME") "bin/fresh-unread"))
```

The helper runs with no arguments in its own directory and handles
authentication and unread filtering. It must print a UTF-8 Google Reader
stream response on stdout. An offline helper can simply print this sample.

```sh
#!/bin/sh
printf '%s\n' '{"items":[{"title":"News","origin":{"title":"Local"},"summary":{"content":"<p>Hello &amp; welcome</p>"}}]}'
```

The reader displays plain text from `content.content` or `summary.content`
and the first alternate URL. It never opens links or marks articles read.
Both services start only on request. Each foreground helper call has a
10-second deadline and a 4 MiB output limit. Errors omit helper stderr.
Use `Next page` for long articles and diffs. Filter within the displayed
page, select `Back` to return or use `C-g` to leave the service.

## Local mail

`C-c m` runs `workbench-mail`. The editor has no default mail folder.
Set `CHEZ_EDITOR_MAILDIR` to the absolute path of a trusted local folder,
or pass it as the second argument. The first argument below disables the
FreshRSS helper. Replace `#f` with its path to use both services.

```scheme
(service-commands #f (path-build (getenv "HOME") "sample-mail"))
```

To try the reader offline, save this as `sample-mail/example.eml` under
your home directory, including the blank line. Press `C-c m`, type
`agenda alex` and press Return.

```text
From: Alex <alex@example.invalid>
Subject: Planning

The agenda is ready.
```

The summary searches the displayed headers and decoded text. Use
`q RET` to return from a message, then `q RET` to exit the summary.
`? RET` opens help and `C-g` exits directly. Select `Refresh mailbox`
to rebuild the in-memory list. These two views replace the Gnus summary
and article windows. Reading leaves filenames and read flags alone.
There is no mail cache, synchronization, sending or address lookup.

Only top-level `.eml` files and direct entries in `new/` and `cur/`
are candidates. The reader skips symlinks and `tmp/`. It checks metadata
for up to 4096 directory entries, then tries up to 180 recent messages by
modification time, with 512 KiB per file and 4 MiB total. `Mail (partial)`
indicates skipped or truncated input. UTF-8 plain text, HTML text previews,
quoted-printable, base64 and UTF-8 encoded header words are supported.
For mixed, alternative and related MIME messages, the first supported
inline text part wins, with up to three nested containers and 24 parts.
Other encodings and binary messages may be omitted. Attachments are
never extracted or opened.

## Files and Git

`C-c ; e` lists context actions. `copy-file` copies saved bytes,
`rename-file` moves a closed, owned, single-link file on the same
filesystem, and `make-directory` creates one
directory. Review the path before confirming. Existing destinations are
refused. `C-c g` shows local Git status and diffs. Stage and unstage
operate on files. The editor checks for changes to the selected path and
rejects file/directory conflicts where Git could include other paths. `git-commit` includes the entire reviewed index.
Use trusted repositories because Git hooks, filters and signing policy
still apply. Editor undo does not reverse filesystem or Git operations.

## Offline check

From the checkout, run `cmake --build --preset daily` followed by
`ctest --preset daily -R '^core[.]services$' --output-on-failure`.
The [PTY test](../test/core/service-workflow.py) uses a temporary home,
a stub `gh`, sample mail and a local feed. It checks navigation, cancellation, stale
results, undo, redo, helper failures and profile reload without accounts
or network access.
