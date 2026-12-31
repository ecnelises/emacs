# Evil in Rev Emacs

This experimental Scheme port follows [emacs-evil/evil 1.15.0, commit
76e0943](https://github.com/emacs-evil/evil/tree/76e094309f615594ced89afa7b32c2051715b402).
The upstream authors are credited in [evil.el](https://github.com/emacs-evil/evil/blob/76e094309f615594ced89afa7b32c2051715b402/evil.el)
and the upstream history. The port uses GPL-3.0-or-later. It runs in Chez
Scheme and requires neither Elisp nor an external Vim process.

## Enabling Evil

Existing profiles start with Emacs keys. Use `M-x evil-mode` for the session
or `M-x evil-local-mode` in one editable document. A positive prefix enables
the mode and zero disables it. The session toggle resets local overrides.
Read-only pages, Dired and terminal sessions keep their own input maps.
Use `M-x evil-local-mode` in place of the earlier Rev buffer-only toggle.

To migrate an Elisp `(evil-mode 1)` setting, put this in `init.scm` between
`(editor-defaults!)` and `profile-serve`.

```scheme
(import (only (cf extensions) set-default! mode-default!))
(set-default! 'evil-mode #t)
```

For a hybrid keyboard, try `M-x evil-mixed-mode`. This toggles Evil
with ordinary Emacs bindings during Insert. For instance, `C-a` moves
to the beginning of the line and `C-y` yanks. Normal, Visual, and
Replace keep their Evil maps. To make this persistent, add the following
after enabling Evil above. The last line is optional for Org users.

```scheme
(set-default! 'evil-disable-insert-state-bindings #t)
(mode-default! 'org 'evil-initial-state 'emacs)
```

Use `C-z` to enter Emacs state (`[E]`) in one buffer. Another `C-z`
resumes editing, including a suspended Insert or Replace state. For
buffers starting in Emacs state, `C-z` enters Normal. Explicit bindings
from `evil-define-key!` still take priority. If your profile loads
`custom.scm` after `editor-defaults!`, put these forms and the import
there and reload with `C-c , R`. To restore the standard Evil Insert
map set `evil-disable-insert-state-bindings` to `#f`.

For just Markdown, replace `(set-default! 'evil-mode #t)` with
`(mode-default! 'markdown 'evil-mode #t)`. Mode and project defaults take
precedence over the session default. `C-x` and `M-x` remain available.
Escape or `C-g` cancels an active prompt first, then leaves Insert, Replace, Visual,
Operator-Pending or a custom state. A terminal may delay Escape to decode Meta.

## Keys in the port

| Purpose | Keys |
| --- | --- |
| Character and line motion | `h j k l` or arrows, `RET` for the next nonblank start, `0 ^ $ _ g_`, `+ -`, `gg G`, a line number followed by `G`, `%` on a paired delimiter |
| Prose | `( )` for sentences and `{ }` for paragraphs. Use `is as ip ap` with an operator or selection. |
| Viewport | `H M L` jump to a window line. `zt zz zb` place the line at the top, center or bottom. `C-d` scrolls by half a window or the last given count. `C-f C-b` move a page. |
| Panes | `C-w s` and `C-w v` split, `C-w h/j/k/l` or `C-w` and an arrow move by direction, `C-w w` and `C-w W` cycle, `C-w c` closes a pane, `C-w o` keeps one and `C-w =` balances them. |
| Word motion | `w b e ge` and `W B E gE` |
| Find a character on this line | `f F t T` followed by a character, `;` to repeat, `,` to reverse |
| Search | `/` forward, `?` backward, `n N` to repeat, `gn gN` to select the next or previous match, `* #` for whole words, `g* g#` for substrings |
| Insert and open lines | `i a I A`, counted `o O` with automatic indentation, `gi` to resume at the last insertion. The mode line changes from `[N]` to `[I]`. |
| Replace | `R` enters `[R]`. Overwrite up to EOL and extend the line. DEL restores overwritten characters. A count repeats the input on exit. |
| Insert and Replace | `C-o` runs one Normal command. `C-r` reads a text register. `C-w` cuts the previous word. `C-t C-d` shift right or left. Type `0 C-d` to remove all indentation. `C-y` / `C-e` copy from the row above / below. `C-a` inserts the previous insertion, `C-SPC` also leaves Insert. |
| Jumps | `C-o` backward, `C-i` (TAB) forward. Counts work in both directions. `:ju` or `:jumps` selects an entry, `:clearjumps` resets this pane. |
| Marks | `ma` sets a mark. Use `'a` for the first nonblank and <code>&#96;a</code> for the exact point. Uppercase names work across live buffers. <code>]&#96;</code> and <code>[&#96;</code> find the next and previous lowercase mark. ` ]' ` and ` [' ` move by marked line. |
| Operators | `d c y`, `> <`, `=` to reindent supported source modes, `gu gU g~` and ROT13 via `g?`. Supply a motion or text object. Double the operator for lines, e.g. `dd` or `gUU`. |
| Text objects | Inner `i` or around `a` with `w W`, parentheses, brackets, braces, angle brackets, single or double quotes and backticks |
| Counts | Counts before and after an operator multiply, e.g. `2d3w`. The mode line shows `[O]` while a command is pending. |
| Visual | `v` for characters, `V` for lines, `C-v` for blocks. Move to extend, `o` exchanges ends. `gv` restores the previous selection. Use `I A` on lines or blocks and `c C` on blocks. Escape replicates the input. Blocks also support `d x y r u U ~` and pasting via `p P`. |
| Other changes | `x X s S D C Y r ~ J gJ`, `p P`, `u` for undo, `C-r` for redo and `.` to repeat a Normal or Visual change at point |
| Registers | Prefix a command with `"a` through `"z`. Uppercase appends text. Use `"_` to discard, `"0` for yanks, `"1` through `"9` for line deletes and `"-` for small deletes. |
| Macros | Record with `qa`, stop with `q`, replay with `@a` or `3@a`, repeat the last macro with `@@`. Append with `qA`. An outer recording can call another register. |
| Ex | `:w`, `:q`, `:wq`, `:x`, `:e [file]`, `:sp [file]`, `:vs [file]`, `:only`, `:b [name]`, `:bd`, `:join`, `:join!`, `:ls`, `:bn`, `:bp`, `:u`, `:redo`, `:$`, `:42`, `:s/old/new/` and `:%s/old/new/g` |

For example, `ciw` changes the word under point. Type replacement text,
press Escape, move with `w` and press `.`. `u` undoes a change including
its following typing and backspaces. To replace occurrences individually,
search with `/foo RET`, type `cgnbar` and press Escape. Use `.` to replace
the next match or `n` to move on. In Normal and Visual states the arrow
keys follow Evil motions, including after an operator like `d`. In Insert,
ordinary cursor movement remains available.

Use `:vs notes.txt` to open a file beside the current one. The file
argument is literal, relative to the current buffer directory, and may
contain spaces. Absolute paths and `~/` also work. With multiple panes,
`:q`, `C-w q` and `ZQ` close the selected pane and keep the buffer live.
In the last pane these commands close the buffer with the usual unsaved
change check. Use `:bd` to explicitly close the buffer or `:b notes.txt`
to select a live buffer by name. `ZZ`, `:x` and `:wq` first save a modified
local file. A save conflict leaves it open. Save untitled and remote
documents separately before closing.

`==`, `=G` and Visual `=` use the same indenter as `M-x indent-region`.
`o` and `O` honor `electric-indent-mode`. Shifts default to multiples of four
columns. To migrate an Elisp `(setq evil-shift-width 2)` setting, use
`(set-default! 'evil-shift-width 2)` in `init.scm`. To always shift by
that number of columns, add `(set-default! 'evil-shift-round #f)`.

## Ranges and state

A split inherits a snapshot of its source pane’s jumps. Searches, `gg`,
`G`, delimiter jumps, marks, undo and file switches record origins.
Moving back and starting a new jump drops the forward branch. Jumps
track edits and can reopen files during this session. The default limit
is 100 entries per pane. To keep navigation within a single buffer and
start line jumps at indentation, add these settings after importing
`(cf extensions)` in `init.scm`.

```scheme
(set-default! 'evil-jumps-cross-buffers #f)
(set-default! 'evil-jumps-max-length 50)
(set-default! 'evil-start-of-line #t)
```

Ex recognizes one-based lines, `.`, `^`, `$`, repeated signed offsets,
line marks, character mark pairs, forward and backward searches, `%`
and the previous Visual selection (`*`). A bare address moves point.
Ranges apply to `d`, `y`, `c`, `>`, `<`, substitutions and user commands.
On line 1, `:2,.+1d` deletes only line 2. With `:2;.+1d`, the second
address starts at line 2 and the command deletes lines 2 and 3.
Try `:/start/+1,/end/-1s#old#new#g` to change the intervening lines.
`:mark a` marks column zero, `:delm a-c` removes three marks. Use
<code>:`a,`bd</code> to delete through the character at mark b.
Visual Ex defaults to whole lines. For character ranges set
`(set-default! 'evil-ex-visual-char-range #t)`. The endpoint is inclusive
unless `evil-visual-char` is set to `'exclusive`.

Search accepts line offsets (`/word/+2`), character offsets (`/word/e-1`),
chained searches (`/foo/;/bar`) and case overrides `\c` and `\C`.
Substitution uses the first match per line unless `g` is present.
Flags include `i I` for case, `n` to count, `e` to suppress a missing
match, `r` to reuse the search pattern and `c` to confirm with `y n a q l`.
Use `&` in replacement text for the match, `\1` through `\9` for captures,
`\u \l \U \L \e` to change case and `\=@a` to insert register a.
Use `&` in Normal or `:s` to repeat on this line, `:&&` to keep flags,
`g&` for all lines, `:~` to use the latest search, and `@:` or `:3@:`
to run the last Ex operation again at point or on a new range.

`:g/pattern/d` deletes matching lines and `:v/pattern/d` deletes the
others. These default to the whole buffer. Restrict them with a range,
for example `:2,8g/TODO/s/old/new/g`. Supported operations are deletion
(including a relative line offset or count), shifts and substitution.
`u` undoes the whole batch. Set `evil-ex-search-case` to `'smart`
(the default), `'sensitive` or `'insensitive` for searches.
`:sort!` reverses the order. Use `:sort iu` to fold case and deduplicate,
`:sort /[^,]*,/ n` to order by numbers after the first comma, or `r`
to sort on the match. Numeric keys support `b o n x` for binary, octal,
decimal and hexadecimal.

Macro calls keep register references, including forward references during
recording. Playback has a shared 100,000-event limit and a nesting limit
of 32. An unsuccessful motion can stop playback. Use `u` to roll back the
adjacent changes in the same document. `C-u @a` repeats to a boundary.
Ordinary Emacs keyboard macros retain their own ring and nesting rules.

## Scheme extension API

Translate an Elisp state binding such as
`(evil-define-key 'normal 'global "H" 'evil-backward-char)` to
`(evil-define-key! 'normal "H" 'evil-backward-char)`. This also accepts
a list of states. Here is a complete extension for `init.scm`.

```scheme
(import (cf extensions))
(define-extension! 'sample-evil
  (lambda ()
    (evil-define-motion! 'two-step "Q" 'exclusive
      (lambda (v p n) (min (v 'size) (+ p (* 2 n)))))
    (evil-define-operator! 'upper-case "Z"
      (lambda (s type) (string-upcase s)))
    (evil-define-text-object! 'pair "z"
      (lambda (v p n around?) (cons p (min (v 'size) (+ p (* n (if around? 3 2)))))))
    (evil-define-state! 'review "T")
    (evil-define-key! 'normal "K" 'evil-review-state)
    (evil-define-key! 'review "J" 'evil-forward-char)
    (evil-ex-define-cmd! "up[per]"
      (lambda (ctx a b type arg)
        (let ((s (ctx 'view 'read a b)))
          (ctx 'apply (vector (vector a b (string-upcase s))) a #f))))))
```

Try `2dQ`, `Ziw`, `diz`, `KJ` then Escape, or `:1,2up`. Use
`(unload-extension! 'sample-evil)` to remove the extension.
Motions, operators and objects use single printable non-digit keys.
Choose unused keys to avoid prefix conflicts. A motion returns a scalar
endpoint and declares `exclusive`, `inclusive` or `line`. Objects return
zero-based half-open pairs. They may take a fourth argument for around
versus inner and a fifth for the current Visual selection (type, anchor,
active end, or `#f`). Operators receive selected text and type and return
replacement text. Ex callbacks receive context, start, exclusive end,
range type and the remaining argument string.

`evil-define-command!` follows `editor-command!`. Within a command,
`(evil-state)` returns the current state symbol or `#f` and
`(evil-set-jump!)` records point. Register zero-argument callbacks with
`evil-jump-hook!` and `'evil-jumps-pre-jump-hook` or
`'evil-jumps-post-jump-hook`. State-specific maps precede the built-in
Evil map. Existing Evil profiles should check the Insert bindings above
and use `evil-define-key!` for overrides.

## Scope and verification

| Upstream behavior | Scheme implementation |
| --- | --- |
| State maps and key precedence from evil-states.el and evil-maps.el | [runtime.scm](cf/runtime.scm), [evil.scm](cf/evil.scm) and [lifecycle.scm](cf/lifecycle.scm) |
| Motions, objects and exclusive, inclusive and linewise ranges from evil-commands.el and evil-types.el | [evil-motion.scm](cf/evil-motion.scm) translates to half-open, zero-based accessible ranges. |
| Operators, registers, Visual state and repeat | [evil.scm](cf/evil.scm) and [evil-visual.scm](cf/evil-visual.scm) use the editor's transactions, kill ring and rectangle support. |
| Search and a subset of Ex | [evil-search.scm](cf/evil-search.scm) uses Rev regular expressions. Ex routes supported operations to session commands. |
| Replace from evil-states.el | [evil-replace.scm](cf/evil-replace.scm) tracks overwritten glyphs and restores them on backspace. |
| Markers and jumps from evil-common.el and evil-jumps.el | [evil-jumps.scm](cf/evil-jumps.scm) uses tracked positions per pane. |
| Addresses from evil-ex.el | [evil-ex.scm](cf/evil-ex.scm) parses the command before editing. |
| Register playback and definitions | [kmacro.scm](cf/kmacro.scm) and [extensions.scm](cf/extensions.scm) adapt the command and extension model. |

This is a partial source port. Elisp macro expansion, arbitrary Elisp in
substitutions, savehist persistence, the full window map, interactive
search previews and some block operations remain outside the port.
Block Insert replicates a single input line. `gj` and `gk` currently
move by logical lines. The regexp dialect, text objects in complex syntax and indentation
can differ from GNU Emacs. Rev keeps
grapheme clusters and CRLF pairs intact for character movement. The
differential tests cover specific sequences, not all combinations.

The POSIX test `core.evil` runs offline. Its [fixtures](../test/core/evil-upstream.json)
contain 832 assertions from 679 literal buffer scenarios across 64 named
ERT tests. Each assertion runs from the original buffer through the entire
prefix of keys. These include 432 CJK word-motion and text-object cases.
Visual object checks compare the text, selection endpoints and active point.
The [workflow](../test/core/evil-workflow.py) also translates
file, macro, range and extension setup by hand. These numbers count specific
assertions, not complete ERT tests. Window internals, overlays, Lisp macro
expansion and other Emacs-only fixtures are not imported.

To regenerate the fixtures, use a clean checkout at the pinned revision.
The importer checks the file digest and uses the GNU reader without
executing the test forms. Review the ordinals and setup when upgrading.

```sh
python3 admin/evil-test-import.py /path/to/gnu-emacs /path/to/evil/evil-tests.el
ctest --preset daily -R '^core[.]evil$' --output-on-failure
```

Run the optional differential test with a trusted local checkout of the
pinned revision and a GNU Emacs executable. It needs a POSIX PTY.

```sh
python3 test/core/evil-differential.py --embedded out/daily/revemacs \
  out/daily/share/chez-emacs /path/to/gnu-emacs /path/to/evil
```

The [driver](../test/core/evil-differential.py) starts GNU Emacs with `-Q`,
loads Evil with external integrations disabled and obtains the text, point
and final state of each case. Cases end in Normal state. It replays the
same input in isolated Rev terminal sessions, substituting `C-g` for
Escape to avoid ambiguity with Meta, and inserts a sentinel at point
before comparing the saved bytes. For register macros the GNU harness runs
the recorded body once and sets the register before replay, since GNU
cannot begin another recording within a keyboard macro. Rev records and
replays the entire sequence. The ordinary `core.editing` test also
checks a literal Escape, mode toggles, cancellation, search prompts,
substitution and CRLF editing without a GNU installation.
