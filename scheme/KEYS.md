# Movement and editing keys

`C-` means Control. In a terminal, `M-f` means Meta-f or Escape followed
by f. Modified arrows require a terminal that sends xterm-style sequences.
In Cocoa use Option with the arrows. Keep Option-letter combinations for
native text entry. To run a named command use `M-x` or ⌘⇧P.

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
