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
side of the markup. Links show their descriptions by default. Emphasis nests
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

### File settings

For a two-level outline on open, put this in the Org file.

```org
#+STARTUP: show2levels
```

Open the file, run `M-x org-mode-restart` or press `C-c C-c` on a
STARTUP line to apply the settings. Switching buffers and redrawing
preserve manual folds. Keywords ignore case. The last setting in each
group wins across lines. Unknown options and directives inside literal
blocks are ignored. An unfinished block or drawer can prevent initial
folding. The file still opens.

| File option | Effect |
| --- | --- |
| `fold`, `overview` | Show top-level headings and the preamble. |
| `content` | Show headings without their bodies. |
| `show2levels`, `show3levels`, `show4levels`, `show5levels` | Limit visible headings by star count. |
| `nofold`, `showall` | Show bodies and apply drawer, block, archive and property rules. |
| `showeverything` | Show all text, bypassing those rules. This is the default. |
| `hidedrawers`, `nohidedrawers` | Collapse or show drawers. The default is to collapse. |
| `hideblocks`, `nohideblocks` | Collapse or show blocks. The default is to show. |
| `odd`, `oddeven` | Use a two-star or one-star step for children, subtree moves, capture and archive. Existing descendants retain their relative star counts. |
| `indent`, `noindent` | Indent headings and body text visually. Indent mode hides leading stars. |
| `hidestars`, `showstars` | Mask or show the leading stars outside indent mode. |
| `num`, `nonum` | Add or remove hierarchical heading numbers. |
| `descriptivelinks`, `literallinks` | Show descriptions or full bracketed links. |
| `entitiespretty`, `entitiesplain` | Display named entities such as `\alpha` as Unicode or source. |
| `customtime` | Show dates as `MM/DD/YY Ddd` and preserve time and repeater text. |
| `inlineimages`, `linkpreviews`, `noinlineimages`, `nolinkpreviews` | Toggle local image previews in Cocoa. These are one option group. |
| `latexpreview`, `nolatexpreview` | Toggle Unicode previews of simple single-line math. |
| `align`, `noalign` | Align all tables on an ordinary file visit, or leave their source alone. |
| `shrink` | Clip table columns with width cookies such as `<4>` or `<r6>`. |
| `constSI`, `constcgs` | Select the SI or CGS value of a configured table constant. |
| `noptag` | Omit persistent tags from the picker. Keep the file's `#+TAGS` choices. |
| `beamer` | Enable the Beamer environment picker on `C-c C-b`. |

For example, `#+STARTUP: showall hideblocks` folds blocks while keeping
body text visible. The `:VISIBILITY:` property accepts `folded`,
`children`, `content`, `all` and `showall`. Archived subtrees stay
folded unless the mode is `showeverything`.

No profile change is required. For defaults in files without their own
settings, use Scheme in `init.scm` before `profile-serve`.

```scheme
(import (cf extensions))
(set-default! 'org-startup-folded 'show2levels)
(set-default! 'org-hide-drawer-startup #t)
(set-default! 'org-hide-block-startup #f)
(set-default! 'org-startup-indented #t)
(set-default! 'org-startup-numerated #t)
(set-default! 'org-indent-indentation-per-level 2)
(set-default! 'org-link-descriptive #t)
(set-default! 'org-pretty-entities #t)
```

### Visibility commands

Use `C-u C-u TAB` or `M-x org-cycle-set-startup-visibility` to restore
file visibility without reloading the mode. `C-u C-u C-u TAB` shows
everything. `C-u 3 S-TAB` shows three heading levels. Press `TAB` on
the opening line of a drawer or block to toggle it.

Press `TAB` on a heading to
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

### Display and previews

`M-x org-indent-mode` and `M-x org-num-mode` toggle visual prefixes.
`M-x org-toggle-link-display`, `C-c C-x \` and `C-c C-x C-t` toggle link
descriptions, named entities and custom timestamps. Inline displays
reveal the original source on the editing line. Cursor positions,
searches, copies and saves use the original characters.

`C-c C-x C-v` (`org-link-preview`) toggles Cocoa previews of uncaptioned
local raster links such as `[[file:images/chart.png]]`. Files must be
within the document directory, at most 16 MiB each. Up to 32 links are
tried per view. Thumbnails fit 320 by 200 points. A missing or remote
image leaves the original link visible. The terminal keeps textual links.

`C-c C-x C-l` (`org-latex-preview`) toggles text previews of `$...$`,
`$$...$$`, `\(...\)` and `\[...\]`. Common scripts, symbols, fractions
and roots use Unicode. Unsupported fragments retain their source. This
does not run TeX or generate a PDF.

## Footnotes

Press `C-c C-x f` to insert a footnote, visit its definition or return to
its reference. In a table this key retains the shortcut for the next
field. Use `C-u C-c C-x f` followed by `n`, `d`, `r` or `s` for a new
note, deletion, renumbering or sorting. `C-c C-c` on a definition also
returns to its reference.

| File option | Effect |
| --- | --- |
| `fninline`, `nofninline` | Put the definition inside the reference or in a separate paragraph. |
| `fnlocal` | Put a separate definition in this section instead of the Footnotes heading. |
| `fnauto`, `fnconfirm` | Pick the next unused number, or offer it as an editable suggestion. |
| `fnplain`, `fnprompt`, `fnanon` | Ask for a label, or use an anonymous inline note with `fnanon`. |
| `fnadjust`, `nofnadjust` | Enable or disable numeric renumbering and local sorting on insertion and deletion. |

The scanner handles single-line definitions. Sorting reorders adjacent
definitions. Avoid automated deletion or sorting for multi-paragraph notes.

## Tables

Start a row with `|` and delimit fields with `|`. Put point on the table and
use these commands. They leave the surrounding text and line endings alone.
When a command changes the table, `C-x u` undoes it as a single edit.

| Keys | Command | Effect |
| --- | --- | --- |
| `C-c C-c` | `org-table-align` | Align this table and keep point in the current field. |
| `RET` in a field | `org-return` | Move down in the same column. Insert a row before a rule or at the table end. |
| `M-RET` in a field | `org-meta-return` | Split at point and prepend the remainder to the field below. |
| `TAB` or `C-c C-x f` | `org-table-next-field` | Align, skip separator lines and append a row if necessary. |
| `C-c *` or `C-u C-c *` | `org-table-recalculate` | Recalculate this row or the whole table. On `#+TBLFM`, use `C-c C-c` for the whole table. |
| `C-c C-x b` | `org-table-previous-field` | Return to the previous field. |
| `M-x org-table-insert-row` | `org-table-insert-row` | Insert a row above point. |
| `C-c C-x i` | `org-table-insert-row-below` | Insert a row below point. |
| `C-c -` | `org-table-insert-hline` | Insert a separator below point. |

Numeric columns align to the right. Alignment uses terminal display widths for CJK text, combining marks and
emoji. Proportional fonts in Cocoa can have different pixel widths. Use
`\vert{}` to write a literal vertical bar. Embedded tabs inside fields are
rejected. Lines inside source blocks, examples or drawers are protected.

`#+STARTUP: align` changes the buffer in one undoable edit. The on-disk
file changes only on save. Read-only files, restored drafts and exact
revision visits for other commands skip automatic alignment. `shrink`
is display-only.

```org
| n | price | amount |
|---+-------+--------|
| 3 |  9.99 |        |
| 5 |     4 |        |
#+TBLFM: $3=$1*$2;%.2f
```

The example produces `29.97` and `20.00`. A single formula line supports
`::` assignments, column and field targets, arithmetic and fixed decimal
formatting. A total at the bottom can use `@>$2=vsum(@2$2..@-1$2)`.
Other range functions include `vmean`, `vmin`, `vmax` and `vprod`.
Use `#+CONSTANTS: rate=1.5` to define `$rate`. File values override the
Scheme setting `(set-default! 'org-table-formula-constants '(("scale" 1 100)))`.
Each entry takes a name, an SI value and an optional CGS value. Rev
does not load constants.el. A rejected formula leaves the table unchanged.
Opening a file never evaluates its formulas.

## Properties and priority

`C-c C-q` (`org-set-tags-command`) offers `#+TAGS: home(h) work(w)` and
configured tags such as `(set-default! 'org-tag-persistent-alist '("work" "home"))`.
Choose a tag to toggle it, or choose **Edit all tags** to enter a list.
Without choices the command prompts for the list directly.

`M-x org-beamer-mode` temporarily changes `C-c C-b` to
`org-beamer-select-environment`. Choosing an environment updates the
`B_` tag and `BEAMER_ENV` property together. Choose it again to clear.
Column width and againframe prompts collect the additional properties
before editing. Turning off Beamer mode restores sibling navigation.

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
That command advances each repeating schedule or deadline. By default
it also updates `:LAST_REPEAT:` and adds a state history line. These changes share one
undo step. Unsupported or ambiguous repeaters stop completion before
editing. Hourly intervals and habit ranges are unsupported.

### Task history

`C-c C-z` (`org-add-note`) adds a timestamped note. Notes use a single
minibuffer line. Cancelling a note cancels the associated change.

In `#+TODO: TODO(t) WAIT(w@/!) | DONE(d!)` the `@` requests a note
when entering WAIT. The `/!` records the time when leaving it. An
explicit destination rule takes precedence. A state record replaces
the usual closing note while preserving CLOSED. An inherited
`:LOGGING: nil` disables state, completion and repeat logging for the
subtree. A value such as `logdone WAIT(@)` replaces those policies.

| File option | Effect |
| --- | --- |
| `logdone`, `lognotedone`, `nologdone` | Record CLOSED on completion, also prompt for a closing note, or skip logging. |
| `logrepeat`, `lognoterepeat`, `nologrepeat` | Log repeat completion, request a note as well, or advance dates without the state record and LAST_REPEAT update. |
| `logdrawer`, `nologdrawer` | Write task history in LOGBOOK or below entry metadata. |
| `logstatesreversed`, `nologstatesreversed` | Put newer state records first or append to existing records. |
| `logreschedule`, `lognotereschedule`, `nologreschedule` | Log a schedule change with a timestamp, a note or neither. |
| `logredeadline`, `lognoteredeadline`, `nologredeadline` | Apply those choices to deadline changes. |
| `logrefile`, `lognoterefile`, `nologrefile` | Apply the destination's policy to a moved entry. |
| `lognoteclock-out`, `nolognoteclock-out` | Ask for a note on clock-out or skip the prompt. |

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
| `z` or `C-c C-z` | Add a note to the source entry |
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

Bulk edits ask for confirmation. Note prompts identify the file and
heading. Cancelling a later note cancels the entire batch. A heading appearing on several days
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

## Export

Press `C-c C-e` and choose an output. Uppercase final keys show a
read-only preview. Press `q` to return to the source.

| File | Preview | Command |
| --- | --- | --- |
| `h h` | `h H` | `org-html-export-to-html` |
| `m m` | `m M` | `org-md-export-to-markdown` |
| `t u` | `t U` | `org-ascii-export-to-ascii` with UTF-8 output |

The file commands export the live document, including unsaved changes,
to a sibling `.html`, `.md` or `.txt` file. Existing files require
confirmation. The source stays open. A remote source prompts for a
local destination. The exporter handles title, author, headings, lists,
tables, quoted text, source blocks, basic emphasis and simple links.
Use `#+OPTIONS: tags:nil todo:nil` to omit task labels and tags.
`COMMENT` and `:noexport:` subtrees, drawers and planning lines are
omitted. `#+EXCLUDE_TAGS:` replaces the default exclusion list.
Export never executes blocks, expands includes or emits raw HTML directives.
Nested list formatting, complex links, tables of contents and backend
templates are incomplete.

## Upstream comparison

The reference is [GNU ELPA Org 9.8.13](https://elpa.gnu.org/packages/org-9.8.13.tar).
The comparison uses org.el, org-cycle.el, org-fold.el, org-capture.el,
org-datetree.el and the [9.8 release notes](https://orgmode.org/Changes.html).
The parser recognizes all 71 entries in `org-startup-options`. The
count includes aliases and negative forms. It measures keyword coverage
only. See the [reference and reproduction notes](EDITING-NOTES.md#org-reference-for-rev-emacs-december-22-2026).
The visible line fixtures in
[chez-source.scm](../test/core/chez-source.scm) use GNU Emacs 31.1
with that release loaded under `-Q`. They check each line start with
`invisible-p` after entering Org mode.

| Area | Remaining differences |
| --- | --- |
| Outline display | Parent cycling can lose nested fold states. Numbering does not yet implement every exclusion or restart property. |
| Previews | Inline displays reveal the active line. Multiline links, arbitrary preview handlers, typeset TeX and custom date formats are missing. |
| Tables | Numeric formulas cover a subset of Calc. Remote references, full format modes, Lisp formulas and the external constants catalog are unavailable. |
| Tasks | Notes are single-line. Multiple TODO workflows still cycle as one sequence. Custom log drawers and full scheduling policy are incomplete. |
| Capture | Function-valued targets and custom tree generators are unsupported. Missing paths append in capture order. |
| Other modules | Multiline footnotes, tag groups, Beamer export, publishing, full export backends and extended Babel sessions remain gaps. See [source blocks](WORKBENCH.md#org-source-blocks) for supported execution and extraction. |

File options and templates are data. Rev Emacs extensions use Chez
Scheme. The editor does not load Elisp init files or evaluate capture forms.
