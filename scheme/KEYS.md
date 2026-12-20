# Movement and editing keys

`C-` means Control. In a terminal, `M-f` means Meta-f or Escape followed
by f. Modified arrows require a terminal that sends xterm-style sequences.
In Cocoa use Option with the arrows. ⌥S and ⌥G start the `M-s` and `M-g`
prefixes. To run a named command use `M-x` (⌥X on Cocoa) or ⌘⇧P.

| Action | Terminal | Cocoa |
| --- | --- | --- |
| Move to a word start or end | M-← / M-→ or M-b / M-f | ⌥← / ⌥→ |
| Move to a paragraph start or end | M-↑ / M-↓ | ⌥↑ / ⌥↓ |
| Extend by word or paragraph | Meta + Shift + arrow | ⌥⇧ + arrow |
| Extend by character or line | Shift + arrow | ⇧ + arrow |
| Beginning or end of accessible text | M-< / M-> | ⌘↑ / ⌘↓ |
| Advance the mark by a word | M-@ | `mark-word` |
| Swap the moving end and anchor | C-x C-x | C-x C-x |
| Select sentence or paragraph | C-c , . / C-c , a | C-c , . / C-c , a |
| Cut forward or backward by word | M-d / M-Backspace | `kill-word` / `backward-kill-word` |
| Transpose neighboring words | M-t | `transpose-words` |
| Undo and redo | C-x u / C-x r | ⌘Z / ⌘⇧Z or C-x u / C-x r |

**Try it.** Start at the beginning of `one two three`. Move one word
right, extend one word right, press `C-x C-x`, then extend one word left.
Typing `X` replaces the first two words and leaves `X three`. Undo once
to restore the text and selection. Clear the mark with `C-g`. Movement
and selection alone preserve the redo history.

Word commands include letters, numbers, underscores and combining accents.
Paragraphs stop at blank lines, Markdown ATX headings and Org headings.
The sentence selector recognizes adjacent Chinese sentences and closing
quotes. Sentence and paragraph selection share the focus highlighter's
scan budget of 96 lines and 4,096 characters in each direction. On a
blank line or oversized block, use Shift + Meta + arrow to extend manually.

## [Live Scheme and Help](EXTENSIONS.md)

| Action | Terminal and Cocoa |
| --- | --- |
| Inspect a key without executing it | C-h k followed by the key |
| Inspect modes, command, variable or command keys | C-h m / f / v / w |
| Inspect the Unicode scalar at point and its Cocoa font | C-x = or M-x describe-char |
| Evaluate trusted Scheme in this editor | M-: or C-c z : |
| Last top-level form, region, accessible buffer | C-x C-e / C-c z R / C-c z B |
| Load an extension or reload the profile | C-c z L / C-c , R |
| Local line numbers, relative numbers, syntax | C-c ; n / R / s |
| Close document or quit | C-x k / C-x C-c |

## Navigation pages

| Action | Terminal | Cocoa |
| --- | --- | --- |
| Open Workbench | C-c W or C-c ; w | ⌘⇧W or C-; w |
| [Complete a filename or directory](DAILY.md#opening-files-and-directories) | C-x C-f | C-x C-f or ⌘O |
| Choose a local or native remote directory | C-x d | C-x d |
| Locate the current file in Dired | C-x C-j | ⌘⇧J |
| Find a document, page or recent file | C-c b | ⌘⇧B |

On either page use ↑/↓ or `C-p`/`C-n` to move, Return to open, `b` to
switch buffers, `g` to refresh and `q` or `C-g` to return to the document.
In a prompt `C-g` cancels just that prompt.

- **Workbench** shows the actions enabled in your profile. Press `f`
  for Find file, `d` for Dired, `p` for project files (Find file outside
  a project), `s` to reuse or create an untitled buffer, `t` for the
  terminal or `m` for Git. Use `a` for agenda, `c` for capture and `n`
  for configured notes. `/` searches actions, buffers, projects and history.
- **Dired** accepts `n`/`p` for next/previous, `^` for parent and Tab
  to expand a local directory. `/` jumps to a match, `l` limits the listing
  and `L` clears that filter. Use `s` to sort and `(` to see permissions.
  Use `m`/`u` to mark/unmark files, `M` to mark all visible files, `t`
  to invert marks, `U` to clear. `C` copies and `R` moves. File operations
  change disk immediately and cannot be undone. `?` lists
  [directory actions](WORKBENCH.md#files-and-git).

## Personal Workbench bindings

- In Terminal, `C-c c` copies and keeps the region active. The personal
  profile also keeps the region after `M-w`. The bundled default releases
  it. Use `C-c x` to cut, `C-c v` to paste and `C-c y` for recent copies.
  With a region active, either word cut removes that region in one edit.
- `C-/` and `C-_` undo. `C-M-_` redoes. Use the `C-x` alternatives above
  if the terminal intercepts a key or cannot distinguish modifiers.
- `C-x t p` and ⌘T create a project tab. `C-c w p` switches open projects.
  Use `C-; f` to toggle focus, `C-; b` for the sidebar and `C-; e` or
  `C-.` for actions. Use `C-c ;` in place of `C-;` in a basic terminal.
- Search registered bindings with `C-h B`, `C-c , h` or ⌘⇧K.
  When `stty erase` is `^H`, that byte remains Backspace. Control-h
  encoded as CSI-u still reaches help. See
  [Workbench](WORKBENCH.md) for optional commands and [the daily guide](DAILY.md)
  for recovery, multi-buffer editing and profile reload.

## Projects, Scheme and Org

| Keys | Action |
| --- | --- |
| `C-c z z` | Open or resume this project's Chez REPL |
| `C-c z e` / `C-c z i` | Evaluate trusted Scheme and display / insert the result |
| `C-c z d` / `C-c z r` / `C-c z n` | Find the lexical binding / references / review a local rename |
| `C-c l s` / `C-c l r` / `C-c l k` | Start / restart / stop the current language server |
| `C-c l /` / `C-c l .` / `C-c l n` | Completion / definition / diagnostics |
| `C-c l b` | Open a local executable in a debugger terminal |
| `C-c l f` | Format the current buffer in the background |
| `C-x p c` / `C-x p t` | Compile / test a local or native remote project |
| `M-g n` / `M-g p` or `C-x p n` / `C-x p p` | Next / previous build or test diagnostic |
| `C-x p R` | Verify or reload a remote file, with confirmation for unsaved changes |
| `C-g` | Cancel the newest background request when back in the editor |
| `C-c a` / `C-c A` / `C-c C-a` | All open tasks / today / next seven days |
| `C-c o` / `C-c C-x t` | Capture with a template / capture a task for today |
| `TAB` / `S-TAB` | Cycle an Org subtree / the whole outline, or move between table fields |
| `C-c C-c` / `C-c -` | Toggle a checkbox or align a table / insert a table separator |
| `C-c C-t` / `C-c C-w` | Change task state / refile within this document |
| `C-c C-l` / `C-c C-o` | Insert / follow an Org link |
| `C-c C-s` / `C-c C-d` / `C-c C-q` | Schedule / deadline / tags |
| `C-c C-x p` / `C-c C-x P` / `C-c C-x a` | Set a property / delete a property / change priority |
| `C-c C-x n` / `C-c C-x c` | Insert a sibling / child TODO |
| `C-c C-x u` / `C-c C-x d` | Move the subtree up / down |
| `C-c C-x l` / `C-c C-x r` | Promote / demote |
| `C-c C-v e` / `C-c C-v k` / `C-c C-v t` | Execute a trusted block / clear results / extract to a new file |

See [Org](ORG.md) and [source blocks](WORKBENCH.md#org-source-blocks)
before running code. See [remote files](DAILY.md#editing-an-ssh-file)
and [native workspaces](REMOTE.md) before saving over SSH. Cocoa defaults
to [Metal](METAL.md). Use `M-x renderer-status` to inspect the active
pane or `M-x metal-mode` to toggle the renderer.
