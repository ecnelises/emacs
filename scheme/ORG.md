# Org in Rev Emacs

Open a UTF-8 `.org` or `.org_archive` file. Use `M-g i` to find a
heading, `C-c C-t` to change task state, and `C-c C-c` to toggle a
checkbox. Structural edits work on the whole buffer. Widen first with
`C-x n w` if necessary. Save your edits with `C-x C-s`.

See [Workbench](WORKBENCH.md#notes-tasks-and-navigation) for profile
settings, capture templates and archive behavior.

## Syntax and faces

Headlines use eight colors, starting again at level nine. Tags, task
states, priorities, checkboxes, table rows, progress cookies, dates and
planning labels have separate faces. Property drawers distinguish their
boundaries, keys and values. Directives such as `#+TITLE:` are
case-insensitive. The title text has its own face.

Use `*bold*`, `/italic/`, `_underline_`, `+strike+`, `~code~` and
`=verbatim=` on one line. Text can touch Chinese characters on either
side of the markup. Links stay visible and underlined. Emphasis nests
up to six levels. Code and verbatim text suppress nested markup. The
terminal needs support for the corresponding ANSI styles.

Completed source blocks within a 65,536-character scan, including the
closing marker, reuse the syntax scanner for common languages including
Scheme, C++, Python, Rust and shell. Both delimiters can be offscreen.
Highlighting never executes code. Longer blocks, unrecognized languages
and unfinished blocks use a single face. An incomplete drawer does not
disable highlighting on the rest of the file.

Press `C-c ; s` to toggle syntax in this buffer. Customize built-in
faces with `M-:` or put the following before `profile-serve` in
`init.scm`, then press `C-c , R`.

```scheme
(import (cf extensions))
(define-face! 'org-level-2 'indigo 'bold)
(define-face! 'org-tag 'teal 'italic)
(define-face! 'org-property 'purple 'bold)
(define-face! 'org-document-title 'blue 'underline 'bold)
```

The extra colors are blue, teal, purple, ochre, magenta, green,
indigo and red. Faces can combine bold, italic, underline, strike and
background. See [the Scheme face definitions](cf/org-font-lock.scm)
for all names. Highlighting changes only the display.

The scanner caches lines with their incoming block state. Above 32,768
characters, it colors groups of 96 lines in each visible pane, with
two extra groups on either side. A first jump into unseen text scans
the intervening block delimiters. The editor remembers the open block
at regular intervals and reuses the unchanged prefix after edits.
In Cocoa, scrolling keeps fonts on previously visited headings. This
avoids laying out the whole document again to color the next screen.
Buffers and narrowed regions have independent checkpoints. Narrowing
starts a new parse at the first accessible line. Single lines longer
than 262,144 characters are left plain.

## Outline visibility

Open an Org file or use `M-x org-mode` in any editable buffer. The initial
view shows the text beneath each heading. Press `TAB` on a heading to
fold its subtree. Press it again to show the parent's own text and its
direct child headings, then once more to reveal the full subtree.
Headings with no children alternate between folded and expanded.
`S-TAB` cycles the document through a top-level overview, all
headings and all text. `M-x org-show-all` reveals everything directly.
Inside a table, `TAB` and `S-TAB` move forward and backward by field.
Editing inside a folded title keeps its subtree folded. Editing at its
end reveals the section. Removing the heading prefix exposes the body.
Saving under a different major mode clears folds. In all cases the
document retains its text.

`C-c C-n` and `C-c C-p` move between visible headings. `C-c C-f`
and `C-c C-b` move between siblings, and `C-c C-u` moves to the parent.
`C-c @` marks the subtree, with point at the start. Searching inside a
fold reveals the path to the match. Cancelling restores the old outline.
On a folded heading, `C-k` includes hidden text in the kill ring.
`C-d` at the start of a fold reveals text before a subsequent deletion.

`M-RET` splits a heading or inserts a list item at point. At a folded
heading's ellipsis it keeps the children folded. Use `M-x org-insert-heading`
there to reveal the inherited body. Numbered lists renumber following
siblings at the same depth. `M-S-RET` inserts
a TODO heading or an unchecked item. `RET` continues body indentation,
including the space occupied by the list marker. Use `C-RET` or `C-S-RET`
in Cocoa to insert a heading or TODO after the subtree. The corresponding
commands are `org-insert-heading-respect-content` and
`org-insert-todo-heading-respect-content`. `C-c C-t` cycles through
TODO, DONE and no keyword.

`org-promote-subtree` promotes in place. `C-c C-x l` keeps the previous
placement after the parent's other children under the name
`org-promote-subtree-after-siblings`. `C-c C-x c` runs
`org-append-todo-subheading`. Use `M-x org-insert-todo-subheading`
to insert at point instead.

## Links

Use `C-c C-l` (`org-insert-link`) to enter a target and an optional
description. Leave the description empty to use the single-line selection
or omit the label. Insertion and replacement undo as one change. Use
`C-c C-o` (`org-open-at-point`) inside or just after a link to follow it.

| Example | Destination |
| --- | --- |
| `[[*Inbox][Tasks]]` | A heading called Inbox, ignoring TODO state and trailing tags. |
| `[[#home]]` or `[[id:1234]]` | A heading with that CUSTOM_ID or ID in the current document. |
| `[[file:../notes.org::*Project]]` | A heading in a file relative to the current document. |
| `[[file:~/notes.org::12]]` | Line 12, counting from 1. Omit `::12` to open the file normally. |
| `[[https://example.org/][Example]]` | An HTTP or HTTPS page, after explicit confirmation. |

Files must already exist. A heading or line lookup uses the live buffer
when open and checks the file revision when visiting from disk. Duplicate
heading names open a picker. Only internal jumps are available from SSH
buffers. Links in literal blocks are inactive. Nested brackets, multiline
links, executable link types and cross-file ID databases are unsupported.

The default URL opener is `/usr/bin/open` on macOS and `/usr/bin/xdg-open`
elsewhere. To override it, set `CHEZ_EDITOR_ORG_BROWSER` to an absolute
program path before launch. After confirmation, the program receives the
URL as its sole argument. HTTP hosts use ASCII names without user info.

## Tables

Start a row with `|` and delimit fields with `|`. Put point on the table and
use these commands. They leave the surrounding text and line endings alone.
When a command changes the table, `C-x u` undoes it as a single edit.

| Keys | Command | Effect |
| --- | --- | --- |
| `C-c C-c` | `org-table-align` | Align this table and keep point in the current field. |
| `RET` in a field | `org-return` | Move down in the same column. Insert a row before a rule or at the table end. |
| `M-RET` in a field | `org-meta-return` | Split at point and prepend the remainder to the field below. |
| `C-c C-x f` | `org-table-next-field` | Align, skip separator lines and append a row if necessary. |
| `C-c C-x b` | `org-table-previous-field` | Return to the previous field. |
| `M-x org-table-insert-row` | `org-table-insert-row` | Insert a row above point. |
| `C-c C-x i` | `org-table-insert-row-below` | Insert a row below point. |
| `C-c -` | `org-table-insert-hline` | Insert a separator below point. |

Numeric columns align to the right. Alignment uses terminal display widths for CJK text, combining marks and
emoji. Proportional fonts in Cocoa can have different pixel widths. Use
`\vert{}` to write a literal vertical bar. Embedded tabs inside fields are
rejected. Lines inside source blocks, examples or drawers are protected.
Formulas, automatic number formatting and spreadsheet recalculation are
outside this command set.

## Properties and priority

From a heading or its body, press `C-c C-x p` (`org-set-property`).
Choose a local property or type a new name, press Return, then enter
its value. For example, `owner RET Ada RET` sets `:OWNER: Ada`. The
literal name appears first. If you type `ID`, use the down arrow to
choose a partial match such as `CUSTOM_ID`. Values must be nonempty
and fit on one line.

`C-c C-x P` (`org-delete-property`) lists local properties and asks
for confirmation. Removing the final property also removes its drawer.
Each change takes one undo. Drawers belong immediately after the heading
and its planning lines. Duplicate keys and malformed drawers stop the
edit. Additive entries such as `:header-args+:` stay intact and are
omitted from the picker. Property inheritance is unsupported.

Use `C-c C-x a` (`org-priority`) with `A`, `B`, `C` or `-` to set or
clear the priority. A heading such as `* TODO [#A] Read :work:` still
matches the link `[[*Read]]`. These commands are included in the Scheme
`(org-commands)` registry. Existing profiles already using it need no
new bindings. `C-c C-x d` continues to move a subtree down.

## Planning and recurring tasks

Use `C-c C-s` for a schedule and `C-c C-d` for a deadline. Enter a date,
`today`, or a relative number of days such as `+2` or `-1`. A lone `-`
clears the field. A date by itself retains the previous time, repeater and
warning. You can include a 24-hour time and a repeater.

| Input | When you complete the task |
| --- | --- |
| `today 08:30 +1d` | Advance the previous date by one day, even if it remains overdue. |
| `2027-01-01 ++1w` | Advance by whole weeks to the first later occurrence after today. |
| `+2 .+1m` | Start the next month-long interval on the actual completion day. |
| `today once` | Remove the repeater. The next completion changes TODO to DONE. |

Supported intervals are 1 to 9999 days (`d`), weeks (`w`), months (`m`)
or years (`y`). An invalid day at month end moves to that month's last day.
A scheduled TODO with a repeating timestamp stays TODO on `C-c C-t`.
That command advances each repeating schedule or deadline and updates
`:LAST_REPEAT:` in the entry's property drawer. These changes share one
undo step. Unsupported or ambiguous repeaters stop completion before
editing. Hourly intervals and habit ranges are unsupported.

## Agenda

Use `C-c a` for open TODOs, `C-c A` for today and `C-c C-a` for today
plus the next six days. The calendar includes outstanding tasks today
and projects fixed intervals into the week. A restart interval (`.+`)
has no further dates until completion. A schedule and deadline on the
same day produce a single row for that heading.

A heading with no planning line can supply a calendar appointment through
an active timestamp on the heading or at the start of a body line. The
calendar uses the first such timestamp before any child headings. It
ignores inactive dates, DONE entries, examples and drawers. Only planning
lines trigger repetition on task completion.

Filter by terms in any order, including the ISO day in the week view.
Return jumps to the original heading, even for a future occurrence.
Completing a repeated task there always advances the date stored in the
file. Projections do not create extra tasks. Each agenda scan reads open
buffers and configured files again, so edits appear before saving.

## Capture and refile

`C-c o` uses the capture templates from your profile. To put a task
straight on today's agenda, use `C-c C-x t` (`org-capture-today`) and
enter its title. The shortcut uses the same configured destination with
a fixed scheduled task template. With no configured destination, run it
from an Org buffer. The new entry stays editable until you save.

To move a task out of your inbox, place point in its subtree, press
`C-c C-w` (`org-refile`), and select a heading in the current buffer by
title or line number. The subtree becomes its last child. The list omits
the subtree itself and all of its descendants. Heading depths adjust
together. Code blocks, metadata and internal line endings stay intact.
Refile does not write any files. Use `C-x u` to undo the move in one step.
