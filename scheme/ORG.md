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
the file's task keywords and no keyword. The defaults are TODO and DONE.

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

## Sorting

Use `C-c ^` on a parent to sort its children with their whole subtrees,
on a list item to sort its siblings or in a table to sort by the current
column between rules. A region limits the sort. Use `a` for titles, `n`
for numbers and `t` for timestamps. Headings support `p` for priority,
`o` for keyword order, `s` for scheduled, `d` for deadline, `c` for
CREATED and `r` for a property. Uppercase reverses the sort. Use `C-u`
for case-sensitive titles. Ties are stable. One undo restores the order.

## Agenda

`M-x org-agenda` opens a dispatcher. With the bundled profile the
same choices are available after `C-c a`.

| Key | View |
| --- | --- |
| `a` | Calendar with appointments, overdue tasks and deadline warnings |
| `n` | Calendar followed by all open tasks, including undated tasks |
| `#` | Level-two projects with no TODO, NEXT or NEXTACTION in their tree |
| `t` / `u` / `d` | Active / unscheduled / completed tasks |
| `T` / `M` | Active tasks matching a keyword / a tag expression |
| `m` | Tags, including inherited tags and `#+FILETAGS:` |
| `s` | Words in the file name, heading or section body |
| `/` | Regular expression in a heading or body, with a preview of the first matching line |
| `c` | Capture a note or task, including an active selection |
| `o` | Quick TODO picker |
| `<` / `< <` | Use this file / the active region or subtree for one view |

For example, use `C-c a < t` for this buffer's tasks, or `C-c a < < a`
to show dates in the region or subtree at point. Ancestor tags and
categories still apply. `C-c C-x <` keeps the restriction across views.
Use `C-u C-c C-x <` to lock the whole file. Repeat at the same heading
to toggle the lock or use `C-c C-x >` to clear it. If the buffer closes
or earlier edits invalidate the heading location, set the lock again.

The calendar reads active timestamps throughout each section, including
date ranges and multiple appointments alongside planning dates. It skips
drawers, examples and comments. Archived and commented subtrees are
hidden. File keyword declarations such as `#+TODO: NEXT WAITING | DONE`
set the task order and completion boundary. A tag expression such as
`+work-home|team/NEXT` selects NEXT entries with work but no home tag,
or NEXT entries with team.

The tags prompt also accepts property tests. Combine them with tags or
use them alone. `+work+LEVEL=2+OWNER="Ada Lovelace"/-WAITING-DONE`
finds second-level work headings with that owner except WAITING and
DONE. `CATEGORY="Team"+PRIORITY="A"+DEADLINE<="<+7d>"` finds high
priority tasks due within a week or overdue. CATEGORY comes from the
nearest category property, `#+CATEGORY:` or the file's base name.
Other drawer properties are local. LEVEL, ITEM, FILE, TODO, PRIORITY,
SCHEDULED, DEADLINE and CLOSED are available without a drawer.

Use `=`, `<>`, `<`, `>`, `<=` or `>=`. An unquoted number compares
numerically. A quoted string compares without regard to case. Append
`*` to require the property, as in `POINTS<*5`. Date comparisons use
whole days. Acceptable dates include `"<2027-01-01>"`, `"<today>"`,
`"<tomorrow>"` and relative days, weeks, months or years such as
`"<-1m>"`. Press `C-g` to cancel a query.

In `*Org Agenda*` use `n` and `p` to move, RET to visit, `g` to refresh,
`/` to filter and `?` for help. Use `q` to return to the document.

| Agenda keys | Action |
| --- | --- |
| `d` / `w` / `m` / `y` | Day, week, month or year. `v` offers view options. |
| `b` / `f` or `<` / `>` | Previous or next period. `.` returns to today and `j` jumps to a date. |
| `T` / `D` / `u` | Open, completed or undated tasks |
| `M` / `S` | Match tags or search the entry text |
| `E` / `G` / `A` | Toggle entry previews, a time grid or archived subtrees |
| `t` / `:` / `P` | Change task state, tags or a property |
| `C-c C-s` / `C-c C-d` | Schedule or set a deadline |
| `,` / `+` / `-` | Set, raise or lower priority |
| `a` | Archive the selected subtree after confirmation |
| `C-c C-w` / `W` | Refile within the source / refile in another agenda file |
| `*` / `%` / `U` | Toggle a heading's mark, mark all results or clear marks |
| `B` | Set a task keyword, schedule, deadline or tags for marked headings |
| `I` / `O` / `X` | Clock in, clock out or remove the running clock |
| `l` / `R` | Show CLOSED and CLOCK records or a daily time report |
| `s` or `C-x C-s` | Save modified Org buffers only |

The page refreshes after an edit. If another program changes an unopened
source, refresh with `g` before editing it. Use `C-u 3 C-c a a` for three
days, or `v SPC` to restore the default calendar.

Bulk edits ask for confirmation. A heading appearing on several days
counts once. Marks apply to the current results and expire when the
heading's source changes. Use `-` to clear a field. The editor checks
all revisions, keywords and edits before applying them. Nothing is
saved automatically. Leave the agenda and use `C-x u` to undo the
whole batch across files.

Agenda commands include live Org buffers and any existing `~/inbox.org`
and direct `.org` children of `~/org/`. The optional paths supplied to
`consult-commands` replace the default disk paths. A Scheme profile can
also override them and choose the calendar span and warning interval.
In a saved local Org file use `C-c [` to include it or `C-c ]` to exclude
it, even when it is open. The editor remembers changes in its private
state directory, or for this session when state is disabled. Use
`org-cycle-agenda-files` to visit the next source or `org-switchb` to
choose among open Org buffers.

```scheme
(import (cf extensions))
(set-default! 'org-agenda-files '("~/work.org" "~/notes"))
(set-default! 'org-agenda-span 7)
(set-default! 'org-deadline-warning-days 14)
```

### Task clocks

Start a clock on a heading with `C-c C-x C-i` and stop it there with
`C-c C-x C-o`. Use `C-c C-x C-j` to find a running clock in an open
buffer. `C-c C-x C-q` cancels the current heading's running clock.
The editor uses ordinary CLOCK lines in the LOGBOOK drawer. Cancelling
the only clock removes the empty drawer. Save the
buffer to keep the timestamp. Reports use the wall times recorded in
the document, splitting overnight work at midnight.

### Quick pickers

Use `C-c a o` for open TODOs, `C-c A` for today and `C-c C-a` for today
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

`C-c c` or `M-x org-capture` opens built-in [templates](WORKBENCH.md).
Use `t` for Task, `s` for Today, `d` for Deadline, `e` for Event, `n` for
Note, `j` for Journal or `l` for Link. For an event, enter a date and time
such as `+2 16:15` or just a time for today. Task templates use the first
active keyword if the file has no TODO keyword.
Edit at point and press `C-c C-c` to finish or
`C-c C-k` to abort. With an active terminal selection use `C-c a c` or
`M-x org-capture`.

`C-c o` quickly enters a TODO or uses your profile templates. To put a task
straight on today's agenda, use `C-c C-x t` (`org-capture-today`) and
enter its title. The shortcut uses the same configured destination with
a fixed scheduled task template. By default capture uses the current Org
buffer or `~/inbox.org` from other modes. Save with `C-x C-s`.

To move a task out of your inbox, place point in its subtree, press
`C-c C-w` (`org-refile`), and select a heading in the current buffer by
title or line number. The subtree becomes its last child. The list omits
the subtree itself and all of its descendants. Heading depths adjust
together. Code blocks, metadata and internal line endings stay intact.
Refile does not write any files. Use `C-x u` to undo the move in one step.

For a different file, use `C-u C-c C-w` or `M-x org-refile-to-file`
on a heading, or `W` on an agenda entry. Pick an open Org buffer or
another agenda file. Choose its top level or a destination heading.
The editor checks both revisions before moving the subtree, adjusts
the heading depths and uses the target's line endings. `C-x u` in the
source undoes both edits. Save with `M-x org-save-all-org-buffers` or
`s` in the agenda.
