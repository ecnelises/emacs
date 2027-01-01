# Org in Rev Emacs

Open a UTF-8 `.org` or `.org_archive` file. Use `M-g i` to find a
heading, `C-c C-t` to change task state, and `C-c C-c` to toggle a
checkbox. Structural edits work on the whole buffer. Widen first with
`C-x n w` if necessary. Save your edits with `C-x C-s`.

See [Workbench](WORKBENCH.md#notes-tasks-and-navigation) for profile
settings, capture templates and archive behavior.

Use `C-c C-x I` for help on the element at point or the agenda.
`M-x org-info` opens the installed GNU Org manual from `INFOPATH` or
`Info-directory-list`, falling back to this bundled guide. Use
`[[info:rev-org#Tables][Tables]]` to link here or `M-x org-store-link`
from an Info node. See [Offline manuals](DAILY.md#offline-manuals).

## Syntax and faces

Headlines use eight colors, starting again at level nine. Tags, task
states, priorities, checkboxes, table rows, progress cookies, dates and
planning labels have separate faces. Property drawers distinguish their
boundaries, keys and values. Directives such as `#+TITLE:` are
case-insensitive. The title text has its own face. Rev maps the
theme's eight accents to heading levels. In Lacold Rainbow these use
the macro, type, number, parameter, keyword, function, cursor and
error colors in order.

Use `*bold*`, `/italic/`, `_underline_`, `+strike+`, `~code~` and
`=verbatim=` on one line. Text can touch Chinese characters on either
side of the markup. Links show their descriptions by default. Emphasis nests
up to six levels. Code and verbatim text suppress nested markup. The
terminal needs support for the corresponding ANSI styles.

Completed source blocks within a 65,536-character scan, including the
closing marker, reuse the syntax scanner for common languages including
Scheme, C++, Python, Rust and shell. Tokens use the same palette slots
as in standalone source files. Explicit overrides of `org-keyword`,
`org-value`, `org-comment`, `org-verbatim`, `org-block` and `red` still
take precedence for the corresponding tokens. Both delimiters can be offscreen.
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

Use `C-c /` for a sparse tree in this file. Choose `/` or `r` for a
regexp, `t` for pending tasks, `T` for keywords separated by `|`, `m` for a
tag query, or `p` for a property and its value. `C-c \` goes directly to
tag matching. Combine tags, properties and TODO states, for example
`work+LEVEL>1/!TODO`. A braced value such as `ITEM={^Release}` is a regexp.
`d` finds pending deadlines. `b`, `a` and `D` select dates before, on or
after, or within a range. Include the first day and exclude the last.
Press `c` to cycle from planning dates through all event timestamps,
scheduled, deadline, active, inactive and closed dates before selecting.

Use `C-u C-c / /` to keep earlier hits, `M-g n` and `M-g p` to step
through highlights, and `C-c C-c` to clear them. Editing also clears
the highlights. `C-c C-r` reveals surrounding headings. A single prefix
shows the ancestor entries and a double prefix opens the parent tree.
`C-c C-x v` copies only visible text in the region. The view does not
rewrite the file. Set `org-occur-case-fold-search` to `'smart` to respect
uppercase in the query. `org-fold-show-context-detail` accepts a Scheme
alist such as `'((occur-tree . lineage) (tags-tree . minimal) (default . ancestors))`.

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
(set-default! 'org-num-max-level 3)
(set-default! 'org-num-skip-tags '("draft"))
(set-default! 'org-num-skip-commented #t)
(set-default! 'org-num-skip-footnotes #t)
(set-default! 'org-num-skip-unnumbered #t)
(set-default! 'org-timestamp-custom-formats '("%Y年%-m月%d日" . "%F %I:%M%p"))
```

Org now shows only the final star of each heading by default. Each level
adds two display columns. Body text starts under the heading title, with
any spaces in the file added to that margin. The terminal, Cocoa, Windows
and GTK keep all stars in the saved text and on the clipboard.

Toggle the display with `M-x org-indent-mode`. To see literal headings
and margins in one file, use `#+STARTUP: noindent showstars`. To keep
only the last star without indenting the body, use `#+STARTUP: noindent
hidestars` or toggle `M-x org-hide-leading-stars-mode` with indent mode off.

Profiles that already set `org-startup-indented` keep their choice. To
restore the old default or use physical `org-adapt-indentation` margins,
put this in `init.scm` before `profile-serve`.

```scheme
(import (cf extensions))
(set-default! 'org-startup-indented #f)
```

### Visibility commands

Use `C-u C-u TAB` or `M-x org-cycle-set-startup-visibility` to restore
file visibility without reloading the mode. `C-u C-u C-u TAB` shows
everything. `C-u 3 S-TAB` shows three heading levels. Press `TAB` on
the opening line of a drawer or block to toggle it. Drawer and block
folds survive cycling the surrounding heading. On a plain list item
TAB cycles its nested items. Use `org-cycle-force-archived` to open an
archived subtree or `org-fold-show-entry` and `org-fold-hide-entry` to
control just the current entry.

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
`org-insert-todo-heading-respect-content`.

### Plain lists

`M-up` and `M-down` move an item with its continuation lines and
children. `M-left` and `M-right` change one level. Add Shift to carry
the whole item tree. You can select sibling items before indenting.
On the first item of the outer list, Shift moves the entire list
one column. `org-next-item` and `org-previous-item` skip descendants.
Use `org-beginning-of-item`, `org-end-of-item` and their `-list`
variants for exact bounds.

`C-c -` cycles sibling bullets or converts ordinary lines into items.
Shift-Left and Shift-Right cycle in opposite directions on an item.
`C-c *` toggles headings and `C-c C-*` turns a whole list into a
subtree, mapping checkbox states to task keywords. These contextual
keys retain the existing table operations. Use `M-x org-list-make-subtree`
in terminals that cannot send Control-asterisk.

Use `org-list-repair` after editing bullets by hand. It renumbers
siblings, observes `[@6]` resets, realigns child items and updates
checkboxes. Set `org-list-allow-alphabetical` for alphabetic numbering,
`org-list-indent-offset` for extra child indentation or
`org-list-use-circular-motion` to wrap at either end.

`C-c C-x C-r` selects a radio checkbox and clears its siblings.
For repeated use, put `#+ATTR_ORG: :radio t` above a list or enable
`org-list-checkbox-radio-mode`. `org-reset-checkbox-state-subtree`
clears all checkboxes under the current heading. On a heading,
`C-c C-x C-b` toggles the section's boxes as a group.

### Task workflows

`C-c C-t` cycles the active workflow, by default TODO, DONE and no
keyword. Define separate lines of `#+TODO:`, `#+SEQ_TODO:` and
`#+TYP_TODO:` for independent workflows. A type keyword can jump
directly to its done state. With explicit keys such as `WAIT(w)`,
`C-c C-t w` sets WAIT and Space clears the state. Duplicate keys prefer
the active workflow. To keep cycling when keys are present use
`(set-default! 'org-use-fast-todo-selection #f)`.

On a heading Shift-Left and Shift-Right traverse all keywords. Add
Control to select another workflow. Shift-Up and Shift-Down adjust
priority. In body text the shifted arrows extend the selection.
A numeric argument to `C-c C-t` selects the Nth keyword. A zero
suppresses note entry, `C-u` requests a log note, `C-u C-u` selects
the next workflow and `C-u C-u C-u` bypasses a blocker. The command
`org-todo-yesterday` uses 23:59 yesterday.

Enable `org-enforce-todo-dependencies` to check unfinished children
and earlier tasks under an `:ORDERED:` parent. Use
`org-toggle-ordered-property` to change the order requirement.
`org-enforce-todo-checkbox-dependencies` checks open boxes in the
current section. Both checks default to off. A local `:NOBLOCKING: t`
exempts a task. Completing related tasks via Agenda updates each
parent's cookie once. Nested checkboxes propagate partial and complete
states to their parents. Use `:COOKIE_DATA: todo recursive` or
`:COOKIE_DATA: checkbox` to direct the counts. Run
`org-update-statistics-cookies` to recount, with a prefix for the file.

`org-promote-subtree` promotes in place. `C-c C-x l` keeps the previous
placement after the parent's other children under the name
`org-promote-subtree-after-siblings`. Use `M-left` and `M-right` on a
heading to change only that heading. Add Shift to move the entire
subtree. `TAB` at the end of an empty heading cycles its level.
`org-convert-to-odd-levels` and `org-convert-to-oddeven-levels` ask for
confirmation and preserve example and source blocks.

`C-c C-x M-w`, `C-c C-x C-w` and `C-c C-x C-y` copy, cut and paste
subtrees, or rectangles in a table. A numeric prefix selects a count
of sibling trees for copy or cut and sets an explicit paste level.
Paste at the start of a heading to insert before it. A single `C-u`
pastes after its subtree and a double prefix inserts the first child.
`C-y` uses the ordinary kill ring. Set `org-yank-adjusted-subtrees` to
`#t` to change levels automatically there as well. An immediate `M-y`
can replace the adjusted subtree, including any added newline. Use
`C-u C-y` for a plain yank with point at the beginning. A numeric prefix
selects a kill without adjusting its heading levels.

`C-c C-x c` clones the subtree. Enter a count and a shift such as
`+1w`, `+2h` or `-3d`. A repeating entry generates dated instances and
keeps a repeater on the final sibling. With `C-u` the copies keep the
original dates. Clock lines and existing IDs stay with the first
instance. New siblings get fresh IDs even on nested headings unless
`org-clone-delete-id` is true. Literal source blocks are left untouched.

`C-c C-x d` wraps a selection in a named drawer or creates an empty one.
Use `C-u C-c C-x d` for the property drawer. `C-c C-,` (also `C-c C-x T`
in a basic terminal) inserts a structure template. Use `s` for source,
`e` for an example, `q` for a quote, or TAB for a custom type.
`org-structure-template-alist` takes key and type pairs, for example
`'(("p" . "src python") ("e" . "example"))`. `C-c C-x C-f` changes
emphasis, `C-c :` toggles fixed width, and `M-;` on a heading toggles
COMMENT. `C-c ;` remains the terminal display prefix.

### Stopwatch and countdown

`C-c C-x 0` starts a stopwatch. With `C-u` enter an offset, or accept the
time at point. `C-c C-x .` inserts the time and `C-c C-x -` adds a timed
description item. Both start a stopwatch if needed. To recalibrate a
selection, use `C-u C-u C-c C-x .` and type a signed difference. RET
makes the first timestamp zero. The entire region changes in one undo
step. Rev parses the complete signed field, including multi-digit hours.
This avoids the duplicate sign that can result from the reference's
backward search on a negative timestamp.

`C-c C-x ;` starts a countdown. It uses the entry's Effort in Org and
Agenda, or asks for minutes or `h:mm:ss`. A numeric prefix gives minutes.
Use `C-u` for the configured default when Effort is absent, a second
`C-u` to replace a running countdown, or a third to ignore Effort and
prompt. Use `M-x org-timer-show-remaining-time` to inspect it. The two
timers are mutually exclusive and separate from clocked work.

`C-c C-x ,` now pauses or resumes either timer. The terminal alternative
for structure templates moved to `C-c C-x T`. Stop with `C-c C-x _` or
`C-u C-c C-x ,`. The mode line includes the `timer` field by default.
Expiry displays an editor message on the next idle turn. No system alarm
or sound is scheduled. Timers end when the editor exits.

```scheme
(set-default! 'org-timer-default-timer "0:25:00")
(set-default! 'org-timer-format "%s ")
(set-default! 'org-timer-display 'mode-line)
```

The previous Rev shortcuts for `org-append-todo-subheading` and
`org-move-subtree-down` are now `C-c C-x C` and `C-c C-x j`.
Use `M-x org-insert-todo-subheading` to insert a child at point.

## Editing a subtree in its own window

`C-c C-x b` shows the current subtree in an indirect buffer and leaves
the original window selected. Use `C-x o` to edit it. This also works on
an agenda entry. A positive prefix selects the enclosing level and a
negative one counts levels upward. Repeating the command for the same
file can reuse its last view. Use `C-u` to keep that view. Change the
display with `(set-default! 'org-indirect-buffer-display 'current-window)`
or use `'new-frame` or the default `'other-window` in the Chez profile.

Text, undo and save are shared. The subtree starts unfolded. Toggle
tasks, edit properties, check items or align tables within the view.
Task transitions read the original workflow and update parent cookies
outside the subtree in the same transaction. Return to the full base
buffer for refile, archive and file exports. The old table shortcut
`C-c C-x b` is now `S-TAB` or `M-x org-table-previous-field`.

## Elements and navigation

`C-c C-j` selects a heading by its outline path. `C-c %` remembers a
position. Use `C-c &` after following a link or jumping to a heading to
go back. The ring keeps 16 live buffer markers and follows edits.

`M-{` and `M-}` move by Org elements. `M-h` selects the element and
extends the selection on repetition. At a list's first column this
selects the list, after the bullet it selects an item, and inside the
text it selects the paragraph. `C-c C-^` and `C-c C-_` move out and in.
Use `C-c M-f` and `C-c M-b` for blocks, `C-M-t` to transpose adjacent
elements, and `M-S-up` or `M-S-down` to drag lines outside lists and
tables. Source blocks include affiliated name, caption and attribute
lines. `C-x n s`, `C-x n b` and `C-x n e` narrow to a subtree, block
or element. `C-x n w` widens. File-wide actions still require widening.

`M-q` fills a paragraph without breaking a single-line bracket link.
`M-a` and `M-e` move by sentence or table field. `C-o` inserts a row
in a table, except at the very start of a buffer. `C-M-S-right` and
`C-M-S-left` adjust a number using the numeric table grammar.

For optional heading behavior, place these in `init.scm` before
`profile-serve`.

```scheme
(set-default! 'org-special-ctrl-a/e #t)
(set-default! 'org-special-ctrl-k #t)
(set-default! 'org-ctrl-k-protect-subtree 'error)
```

These make `C-a` and `C-e` stop at title boundaries, let `C-k` preserve
trailing tags while cutting title text, and refuse to kill hidden trees.
Use `#t` for the last setting to ask for confirmation.

## Links

Use `C-c C-l` (`org-insert-link`) to enter a target and an optional
description. Leave the description empty to use the selection
or omit the label. Insertion and replacement undo as one change. Use
`C-c C-o` (`org-open-at-point`) inside or just after a link to follow it.

| Example | Destination |
| --- | --- |
| `[[*Inbox][Tasks]]` | A heading called Inbox, ignoring TODO state and trailing tags. |
| `[[#home]]` or `[[id:1234]]` | A local CUSTOM_ID or an ID in a live, indexed, agenda or extra file. |
| `[[marker]]` | An explicit `<<marker>>`, a named object or a matching heading. |
| `[[file:notes.org::/meeting/]]` | First matching text in a local file. |
| `[[file:../notes.org::*Project]]` | A heading in a file relative to the current document. |
| `[[file:~/notes.org::12]]` | Line 12, counting from 1. Omit `::12` to open the file normally. |
| `[[https://example.org/][Example]]` | An HTTP or HTTPS page, after explicit confirmation. |

Files must already exist. A heading or line lookup uses the live buffer
when open and checks the file revision when visiting from disk. Duplicate
heading names open a picker. Only internal jumps are available from SSH
buffers. Links in literal blocks are inactive. A bracketed target and
description may span lines. Escape literal brackets with a backslash.
`org-next-link` and `org-previous-link` navigate bracketed, plain and angle
links and radio references. Define a target such as `<<<red fox>>>`,
then press `C-c C-c` to highlight matching phrases. `C-c C-o` follows
the longest match, including names embedded in Chinese prose. Use
`org-open-at-point-global` or `org-insert-link-global` outside Org.
`mailto:` accepts a single address and asks before opening a composer.
Use `org-store-link` on a heading or file position. Insert the result
with `org-insert-last-stored-link`, `org-insert-all-links` or Return at
the target prompt. Executable links are disabled.

### Citations

Add `#+bibliography: references.bib` or a quoted path with spaces.
Local BibTeX, BibLaTeX and CSL JSON are read on demand. Open buffers
take precedence. Set `org-cite-global-bibliography` to a list of
trusted filenames in Scheme for shared sources. The picker searches
keys, names, years and titles. It rejects duplicate keys.

* `C-c C-x @` inserts `[cite:@one; @two]`. Type `one,two` to cite both.
  A prefix prompts for the style. Inside a key, update it in place.
  At the @ sign insert before it. In a suffix insert after it.
* `C-u C-c C-x @` on a reference removes it. Removing the only reference
  removes the citation and cleans up surrounding whitespace.
* `C-c C-o` follows a citation to its record. `M-x org-cite-follow` also
  browses the bibliography. `C-c C-x [` inserts a LaTeX `\\cite{...}`.
* Put `#+print_bibliography:` on a separate line to list cited entries.
  Direct exports format single-line author/year citations and common
  text, author, year, numeric and full styles. Fields are escaped as
  text. This is a basic formatter with citation-order numbering.
  External CSL processors, multi-line citations and automatic citation
  resolution in bulk publishing remain outside this implementation.

### Identifiers

`org-id-get-create` inserts a UUID when needed. Before the first
heading it operates on the file property drawer. `org-id-store-link`
forces ID creation. `org-find-entry-with-id` searches the current
buffer. `org-occur-link-in-agenda-files` lists exact references to the
current stored-link target without creating an ID. `org-id-copy` copies
the ID. `org-id-goto` accepts an ID or lists available headings.

Use `M-x org-backlinks` to find the different ways a heading is
referenced. For example, with ID `stable`, CUSTOM_ID `main` and heading
`Design`, a single agenda view can show `[[id:stable]]`,
`[[file:../note.org::#main]]` and `[[file:../note.org::*Design]]`.
Local `#` and `*` anchors only match in the destination file. The command
skips ambiguous titles and custom IDs in that file. It accepts a file
link to the heading's line number. Above the first heading it finds
links to the file itself, line 1 and the file ID. ID links match by
spelling even if several files contain the ID. Resolve duplicates before
using them as unique destinations.

Each source heading appears once, with the first link as context.
Use `/` to filter, `RET` to visit, `g` to refresh the sources, and `q`
to return. Start the query again after changing the target's name or ID.
File paths are compared lexically, resolving `.`, `..` and `~/` from
the source file or home. The search never opens paths from incoming
links, follows symlinks in them, evaluates regexp anchors or writes IDs.
It includes headings in live Org buffers and agenda files. Preamble
links without an owning heading and fuzzy text links are excluded.

Each refresh rechecks the source text. The last agenda inventory can
reuse up to 65,536 scanned rows and 1,048,576 characters in memory.
Its link index is built on demand and never written to disk.

`org-id-update-id-locations` rebuilds a private JSON index of ID and
path pairs. An ID is rechecked against the actual text on every jump.
Duplicate IDs open a picker. Unsaved buffers take priority over files.
Cross-file refile, copy and archive record the destination for the
heading and its descendants. The original path remains a hint so undo
can restore the source. Rebuilding the index rechecks remembered paths,
including closed `.org_archive` files, and removes stale entries. It
never scans the entire home directory. When persistent state is disabled,
these hints last only for the current session.
For additional files set `org-id-extra-files` to a list of paths. Set
`org-id-link-to-org-use-id` to `#t` to create IDs while storing links
or to `#f` for file links. The default uses existing IDs.

Org uses the same [URL opener](DAILY.md#opening-urls) as Browse URL.
To override it only for Org, set `CHEZ_EDITOR_ORG_BROWSER` to an absolute
program path before launch. After confirmation, the program receives the
URL as its sole argument. HTTP hosts use ASCII names without user info.

### Indenting and joining lines

With Org virtual indentation enabled, Cocoa places the caret at the body
margin immediately after a final newline, even before you type the first
character. The empty row and input method preedit use the same margin.
This display adjustment adds no spaces to the file.

Use `TAB` in prose or a source body to indent the line, and
`C-M-\` to indent a selected region. `org-indent-block` and
`org-indent-drawer` work on a complete element. `org-unindent-buffer`
removes common margins in the accessible text. It preserves relative
spacing inside lists and blocks. A star bullet keeps at least one
space, so unindenting a list cannot turn an item into a heading.

`RET` splits a heading's title while retaining priority, workflow
keyword and aligned tags. `M-^` joins lines, putting new text before
any tags. A prefix joins the following line. `C-j` reverses the
normal electric indentation choice. `org-return-follows-link` is off
by default. Turning it on lets Return follow links and visit the
calendar at timestamps.

`org-adapt-indentation` accepts `#f` (default), `#t`, or
`'headline-data`. Visual indent mode, including `#+STARTUP: indent`,
suppresses automatic heading margins in the file. Explicit source
indentation still applies. Set `org-src-content-indentation` to change
the default two-space source margin. The earlier Rev setting
`org-edit-src-content-indentation` supplies the fallback.
`org-src-tab-acts-natively` controls language indentation. Scheme,
Racket, Dune, OCaml, C and C++ blocks use their source indenters.
Set, for example, `(mode-default! 'ocaml 'ocaml-indent-offset 4)` to
use four spaces per level in OCaml files and embedded code. Python
region indentation preserves relative whitespace, and `-i` suppresses
the common Org margin. Editing and indenting never execute code.

### Display and previews

`M-x org-indent-mode` and `M-x org-num-mode` toggle visual prefixes.
Use `org-entities-help` to look up any of the 414 entries from Org
9.8.13. `org-insert-entity` inserts the source name, or its Unicode
text with a prefix. An exact name like `alpha` takes precedence over
`Alpha`. `org-entities-create-table` inserts the reference as an editable
eight-column table, escaping bars in every representation.

`M-x org-toggle-link-display`, `C-c C-x \` and `C-c C-x C-t` toggle link
descriptions, named entities and custom timestamps. Inline displays
reveal the original source on the editing line. Cursor positions,
searches, copies and saves use the original characters.

`M-x org-toggle-tags-groups` controls tag-group expansion in subsequent
searches. The Scheme setting `org-group-tags` defaults to `#t`.

`C-c C-x C-v` (`org-link-preview`) previews local raster links in a
region or the current section, or toggles a single link at point.
`C-u` clears those previews. Two `C-u` prefixes display the accessible
buffer, three clear it. Numeric 1 and 11 include described images in
the local scope and whole buffer respectively. An uncaptioned
`[[file:images/chart.png]]` or a description containing only an explicit
file or attachment image link works by default. Preview boundaries
follow edits and undo. `org-link-preview-refresh` reloads the buffer.
Files must be
within the document directory, at most 16 MiB each. Up to 32 links are
tried per view. Thumbnails fit 320 by 200 points. A missing or remote
image leaves the original link visible. The terminal keeps textual links.

`C-c C-x C-l` (`org-latex-preview`) toggles text previews of `$...$`,
`$$...$$`, `\(...\)` and `\[...\]`. Common scripts, symbols, fractions
and roots use Unicode. Unsupported fragments retain their source.
Opening a document never invokes TeX. In Cocoa, explicitly enabling
previews also requests up to 32 distinct typeset formulas per buffer
with Python 3, LaTeX and dvipng. Use `C-u C-c C-x C-l` to refresh. The
rendered images are in memory. Active lines show source for editing.
Only a limited vocabulary of math commands is accepted. Arbitrary
preambles, includes and external file references are excluded.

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

Definitions may contain several paragraphs. A new heading, the next
definition or two blank lines terminate a definition. Sorting collects
definitions in reference order under `org-footnote-section`, which
defaults to `"Footnotes"`. Use `#f` or `fnlocal` to keep notes in the
referring section. `M-x org-footnote-normalize` or `C-u C-c C-x f N`
also numbers named and anonymous notes and moves inline definitions
into separate paragraphs. Each change has one undo step.

## Tables

Start a row with `|` and delimit fields with `|`. Put point on the table and
use these commands. They leave the surrounding text and line endings alone.
When a command changes the table, `C-x u` undoes it as a single edit.
After `TAB`, `S-TAB` or a table `RET`, typing replaces the selected field
once. Move point or use `C-g` to keep its contents, or set
`(set-default! 'org-table-auto-blank-field #f)`. Ordinary input uses
spare padding before the next separator. `DEL` and `C-d` restore padding
by display width, including wide characters and combining sequences.
Use `C-q` or `org-force-self-insert` for literal input. Pasting bypasses
field replacement. A table in a source or example block stays literal.
In headings, typing before the tag field respects `org-auto-align-tags`.
`M-t` transposes words while keeping Org emphasis with the word.

| Keys | Command | Effect |
| --- | --- | --- |
| `C-c C-c` | `org-table-align` | Align this table and keep point in the current field. |
| `RET` in a field | `org-return` | Move down in the same column. Insert a row before a rule or at the table end. |
| `M-RET` in a field | `org-table-wrap-region` | Split at point, join upward with a prefix, or reflow a selection in one column. |
| <code>C-c &#96;</code> | `org-table-edit-field` | Edit the cell separately. Use one prefix to reveal the column or two to toggle field tracking. |
| `C-c ~` | `org-table-create-with-table.el` | Insert a boxed table or convert between table formats. |
| `C-c {` | `org-table-toggle-formula-debugger` | Inspect each calculation before committing the result. |
| `TAB` or `C-c C-x f` | `org-table-next-field` | Align, skip separator lines and append a row if necessary. |
| `C-c *` or `C-u C-c *` | `org-table-recalculate` | Recalculate this row or the whole table. On `#+TBLFM`, use `C-c C-c` for the whole table. |
| `S-TAB` | `org-table-previous-field` | Return to the previous field. |
| `M-x org-table-insert-row` | `org-table-insert-row` | Insert a row above point. |
| `C-c C-x i` | `org-table-insert-row-below` | Insert a row below point. |
| `C-c -` | `org-table-insert-hline` | Insert a separator below point. |
| `M-left/right`, `M-up/down` | Column and row moves | Move the current column or row. |
| `M-S-left/right`, `M-S-up/down` | Column and row edits | Delete or insert a column, delete or insert a row. |
| `C-c ?`, `C-c }` | Field information, coordinate overlays | Inspect a field or show coordinates on non-editing rows. |
| `C-c =`, `C-u C-c =` | `org-table-eval-formula` | Install a column or field formula. A double prefix puts the formula into its cell. |
| `C-c '` | `org-table-edit-formulas` | Edit the active formulas, one per line. |
| `C-c #` | `org-table-rotate-recalc-marks` | Cycle a row mark or assign one to the whole region. |
| `C-c +` | `org-table-sum` | Copy the sum above point between rules, or over the selected rows. |

In the field window, use `C-c C-c` to apply or `C-c C-k` to cancel.
Newlines join with spaces. A concurrent change to the document blocks
the write. `org-table-follow-field-mode` shows a live readout above the
window and normally ends on leaving the table. To keep it enabled set
`org-table-exit-follow-field-mode-when-leaving-table` to `#f`.
`org-table-header-line-mode` pins the first data row as it scrolls out
of view. Set `org-table-header-line-p` to `#t` for new Org buffers.

When reflowing a column use a positive prefix for the line count or a
negative value to subtract lines. Expanding a region can replace values
below it, as in GNU Org. Undo restores the original table. The minimum
fitting width uses display cells. `org-table-convert` replaces Org rules
with a box border around each row. Reverse conversion strips the
borders. Use `C-c '` to edit the boxed source. Finishing checks its
shape and aligns the text. Only rectangular cells are supported. This
conversion keeps a closed border even at the beginning of a document.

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

The example produces `29.97` and `20.00`. Type `=$1*$2;%.2f` in a cell
and press `C-c C-c` to set a column formula. Use `==` for just one cell.
In the formula editor, `C-c C-c` installs, `C-u C-c C-c` also calculates and
`C-c C-q` aborts. `C-c C-r` converts A1 and @1$1 coordinates. Shifted arrows
move a numeric reference and `C-c ?` selects the referenced field in the
original window. `M-S-up/down` moves the test row, skipping rules.
`M-up/down` scrolls the table. `TAB` indents or collapses a nested quoted
expression. `C-c C-h` opens the editing menu. Finish checks the original
document revision. The table and formulas undo together.

With debugging enabled, each step shows the target, expression, result
and up to four input cells. Press space to advance, `!` to finish or
`q` to discard the pending calculation. It uses the same restricted
evaluator as normal recalculation.

Separate assignments with `::`. Targets can name a column, row, cell or
rectangular range. A field formula takes precedence over its column.
Use `C-c C-c` on a particular `#+TBLFM` line to choose among alternatives.
A total at the bottom can use `@>$2=vsum(@2$2..@-1$2)`. In a table with
two separators use `vsum(@I..@II)` for the rows between them. Relative
references, repeated `<` and `>` anchors, `@#`, `$#` and `$0` work too.
Absolute numeric references on the active line follow moved columns
and rows. Deletion marks dangling references as `INVALID`.
Transposition removes hlines and keeps the formulas as written.

A `!` row names columns, `$` defines parameters, and `^` and `_` name
fields above and below. `#` rows recalculate on TAB, RET and `C-c C-c`.
Both `#` and `*` participate in whole-table calculations.
`$PROP_RATE` reads an inherited property. For another table use
`remote(prices,@@#$2)` or `vsum(remote(prices,@2$2..@>$2))`.
A local `#+NAME:` or `#+TBLNAME:` wins, ignoring case. Otherwise use the
exact `:ID:` of a heading. The first table before the next heading is
used, skipping literal blocks.

To read a table in another file, keep both local Org buffers open and
give the source heading a unique ID such as `prices-01`. Press `C-c C-c`
on `#+TBLFM: $2=vsum(remote(prices-01,@2$2..@>$2))` in the destination.
This uses the current source text, including unsaved changes. Recalculation
does not visit files, follow ID locations, read other narrowed buffers
or cross SSH connections. It rejects ambiguous IDs. Other open sources
are limited to 16 Mi characters in total, each referenced table to 1 Mi.
Automatic calculations on TAB and RET and Babel table variables stay
in the current document.

Use
`org-table-iterate`, `org-table-recalculate-buffer-tables` or
`org-table-iterate-buffer-tables` for dependent assignments. Iteration
is bounded. A non-converging calculation leaves the document intact.

Reductions include `vmean`, `vmin`, `vmax`, `vprod`, `vmedian`, `vlen`,
`vvar` and `vsdev`. Use `if` for conditional values, `D` or `R` for angle
units, `N` to treat nonnumbers as zero and `E` to keep empty elements
in ranges. `T`, `U` and `t` turn duration cells into seconds and return
HH:MM:SS, HH:MM or decimal hours. `F` displays exact fractions. Numeric
format options include `n`, `s`, `e`, `f`, `p` and fixed printf formats such
as `%.2f`. Decimal precision is limited to 15 digits. A restricted data
parser supports quoted functions such as `'(concat $1 " " $2)` and
`org-lookup-first`, `org-lookup-last` or `org-lookup-all` with quoted
ranges. Files cannot supply callable functions.

`C-c |` creates a table or converts selected delimited text.
`org-table-import` reads a local file and `org-table-export` writes CSV
or TSV. Each record must fit on one line. `org-table-copy-region`,
`org-table-cut-region` and `org-table-paste-rectangle` use cell corners.
`org-table-copy-down` increments numeric series. Prefix zero keeps
the value unchanged. `org-table-shrink`, `org-table-expand` and
`org-table-toggle-column-width` change width cookies' display only.

Use `#+CONSTANTS: rate=1.5` to define `$rate`. File values override the
Scheme setting `(set-default! 'org-table-formula-constants '(("scale" 1 100)))`.
Each entry takes a name, an SI value and an optional CGS value. Rev
does not load constants.el. A rejected formula leaves the table unchanged.
Opening a file never evaluates its formulas.

## Properties and priority

`C-c C-q` (`org-set-tags-command`) offers `#+TAGS: home(h) work(w)` and
configured tags such as `(set-default! 'org-tag-persistent-alist '("work" "home"))`.
Choose a tag to toggle it, or choose **Edit all tags** to enter a list.
Without choices the command prompts for the list directly. A single
declared key selects its tag in the picker. Choosing a member of
`#+TAGS: { place : office(o) home(h) }` removes the other local
members. Agenda understands nested groups such as
`#+TAGS: [ work : place {project_.+} ]`, including regular expression
members. `#+FILETAGS:` and parent tags follow `org-use-tag-inheritance`
and `org-tags-exclude-from-inheritance`.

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

Use `C-c C-x P` to enter a pair such as `OWNER: Amy` in one prompt.
A prefix reuses the previous pair. `C-c C-x D` (`org-delete-property`)
lists local properties and asks
for confirmation. Removing the final property also removes its drawer.
Each change takes one undo. Drawers belong immediately after the heading
and its planning lines. Duplicate keys and malformed drawers stop the
edit. Additive entries such as `:header-args+:` stay intact and are
omitted from the picker. Set `org-use-property-inheritance` to `#t`
or a list of names, such as `'("TEAM" "OWNER")`, for selective
inheritance. Values can start in `#+PROPERTY:`, be extended by
`:TEAM+:` and be cleared by a local `:TEAM: nil`.

Use `C-c C-x !` (`org-priority`) and enter a priority or `-` to clear it.
The default scale is A to C with B as default. `#+PRIORITIES: 0 64 20`
uses 0 through 64 with a default of 20. `S-up` and `S-down` on a fresh
heading start at the default. Repeating past the end removes the
cookie, then wraps. `org-priority-show` prints the numeric score.
The Scheme options `org-priority-highest`, `org-priority-lowest` and
`org-priority-default` take either uppercase characters or integers
from 0 to 64. Set `org-priority-start-cycle-with-default` to `#f` to
start one step above or below the default.

Enable optional speed keys in `init.scm` with
`(set-default! 'org-use-speed-commands #t)`. At the first star, `n/p`
visit visible headings, `f/b` siblings, `u` the parent, `t` changes TODO
and `0/1/2/3` clear or set highest, default and lowest priority.
`?` opens a searchable list of speed commands. `C-q` quotes a literal
key. Override or remove individual bindings with
`(set-default! 'org-speed-commands '(("z" . org-todo) ("t" . #f)))`.
Explicit local bindings take precedence. `M-x org-version` identifies
the upstream reference for this implementation.

A heading such as `* TODO [#A] Read :work:` still
matches the link `[[*Read]]`. These commands are included in the Scheme
`(org-commands)` registry. Existing profiles already using it need no
new bindings.

Use `C-c C-c` in a property drawer for set, delete, global delete or
compute. On a property line, `S-left` and `S-right` cycle the allowed
values from a local or inherited `NAME_ALL`. Quote multiword values.

## Column view

`C-c C-x C-c` opens a grid for the nearest ancestor with a `COLUMNS`
property or the current subtree. Before the first heading or with
`C-u`, it covers the file. Adding this to an Org file is sufficient.

```org
#+COLUMNS: %22ITEM(Task) %TODO %Owner %Cost{+;%.2f} %Effort{:} %Vote{X/}
#+PROPERTY: Owner_ALL Amy "Betty Bee" Carl
```

The grid is a projection of live source text. Use the arrows or
`TAB` and `S-TAB` to select a field. Press `v` for its full value,
`e` to edit, `n` and `p` to cycle values or shift a planning date,
`t` to change task state, and `a` to set the allowed values.
Use `o` for top levels, `c` to see all headings again, and `C-c C-o`
to follow a link. `C-c C-c` toggles a checkbox or leaves the grid.
`RET` visits the heading, `q` returns, and `C-x C-s` saves the source.
A stale grid refuses writes until refreshed with `g`. Each source
edit can be undone after returning to the file.

Use `<` and `>` to resize columns, `s` to replace a specification,
`M-left` and `M-right` to move it and `M-S-left` and `M-S-right` to
remove and insert columns. These changes update the source format.
`M-up` and `M-down` move entire sibling subtrees. In the agenda
`C-c C-x C-c` toggles a column layout while keeping agenda actions.

The format defaults are `org-columns-default-format` and
`org-columns-default-format-for-agenda` in Scheme. Operators include
`+`, `$`, `min`, `max`, `mean`, `:`, `:min`, `:max`, `:mean`, `@min`,
`@max`, `@mean`, `est+`, `X`, `X/` and `X%`. Children supply computed
values. Viewing never writes them to the source. To refresh existing
parent properties explicitly, use `org-compute-property-at-point` or
`org-columns-compute-all`.

Use `org-columns-insert-dblock` or refresh a block with `C-c C-x C-u`.

```org
#+BEGIN: columnview :id global :maxlevel 3 :indent t :hlines 1
#+END:
```

`:id` accepts `local`, `global`, a heading ID or a `file:` reference
to a live or configured agenda source. Other options include `:format`,
`:match`, `:exclude-tags`, `:skip-empty-rows`, `:link` and `:vlines`.
The report computes totals before filtering display rows. It uses the
built-in formatter and never evaluates functions named in a file.

## Planning and recurring tasks

Use `C-c .` for an active timestamp and `C-c !` for an inactive one.
Press Return to use today, or enter a date with optional time, repeater
and warning. With point inside a timestamp the command edits that
timestamp. `C-u` includes the time. `C-u C-u` inserts the current time
directly. On a timestamp Shift-Left and Shift-Right adjust the day.
Shift-Up and Shift-Down adjust the component at point. `C-c C-y`
reports the duration of a time range or a pair of timestamps on one line.

Use `C-c C-s` for a schedule and `C-c C-d` for a deadline. Enter a date,
`today`, `tomorrow`, `yesterday` or a relative interval such as `+2`,
`-1`, `+2w` or `+1m`. A lone `-` clears the field. A date by itself
retains the previous time, repeater and warning.

### Calendar

Use `C-c >` to inspect the timestamp at point or an active date on the
line. A prefix starts at today. `M-x calendar` opens from any buffer.
The grid shows three months. Move by days or weeks with arrows, by
months with `<` and `>`, by years with Meta-Shift-Up and Down.
Use `g` for a date or a relative offset from the selected cell and
`.` for today. Set `(set-default! 'calendar-week-start-day 1)` for
Monday, or use 0 through 6 for Sunday through Saturday.

In the calendar `!` lists live Org entries for that day. `c` opens its
one-day agenda. In the agenda `c` goes back to the calendar.
Return in a browsing calendar remembers the date. In an Org buffer
`C-c <` inserts it or updates a timestamp without losing its time or
repeater. Use `C-c <` directly in a calendar opened with `C-c >` to
do both at once. `M-x org-toggle-timestamp-type` changes the delimiters.

At a timestamp, schedule or deadline prompt enter `?` and press Return
to pick a day. Return in the grid commits one undoable edit and `q`
cancels. A changed, closed or narrowed source cannot receive that edit.
The calendar uses Org events for entries. Emacs diary expressions
and holiday libraries are outside this view.

### Repeaters

| Input | When you complete the task |
| --- | --- |
| `today 08:30 +1d` | Advance the previous date by one day, even if it remains overdue. |
| `2027-01-01 ++1w` | Advance by whole weeks to the first later occurrence after today. |
| `+2 .+1m` | Start the next month-long interval on the actual completion day. |
| `today 22:15-22:45 +4h` | Move the interval across midnight, preserving its duration. |
| `today .+1d/3d --2d` | Keep the habit range and remove the initial delay on completion. |
| `today once` | Remove the repeater. The next completion changes TODO to DONE. |

Monthly and annual repeats normalize dates that fall beyond a month's
end. For example, 2024-01-31 plus one month becomes 2024-03-02.
A completion advances active repeating timestamps in the heading,
planning line and body. An ordinary one-time schedule and CLOSED are
removed on repeat. Inactive timestamps and child entries stay intact.
`:REPEAT_TO_STATE:` or `org-todo-repeat-to-state` selects the new keyword.
Use `#t` to keep the old keyword. By default the task returns to the
start of its workflow and records LAST_REPEAT and a state change.
Use `M-- 1 C-c C-t` to cancel repeaters and proceed with the transition,
or `org-cancel-repeaters` to zero the counts without changing state.
Unsupported or ambiguous repeaters stop completion before editing.

### Task history

`C-c C-z` (`org-add-note`) adds a timestamped note. With `C-u` it
opens a multiline buffer. Use `C-c C-c` to commit or `C-c C-k` to
discard. Set `org-log-note-buffer` to `#t` to use it for ordinary notes
and TODO transitions too. Cancelling a note cancels the associated
change. If the source changed while editing the note, the note stays
open and no changes are applied. `org-log-into-drawer` accepts a drawer
name or `#t` for LOGBOOK. An inherited `:LOG_INTO_DRAWER:` can specify
a name, `t` or `nil`.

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

The default agenda reads unopened files on demand. Use
`M-x org-agenda-prepare-buffers` to visit them in the background.
An indirect buffer shares its base's agenda entry. With `org-switchb`,
`C-u` limits choices to files and `C-u C-u` to open agenda files.

After updating files on disk, `M-x org-revert-all-org-buffers` asks
before reloading local Org files, including unsaved buffers. It verifies
all files and decodes them before changing any live text. A changed,
missing or narrowed input stops the group. Use `C-x u` in a changed
file to undo the whole group. `M-x org-save-all-org-buffers` writes
modified Org files.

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
| `C-c` after `C-c a` | Choose a custom agenda defined in the Scheme profile |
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
Other drawer properties follow the inheritance policy. LEVEL, ITEM, FILE, TODO, PRIORITY,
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
| `d` / `w` / `v W` / `v m` / `y` | Day, week, fortnight, month or year |
| `SPC` / `DEL` / `F` | Preview the selected entry and page forward, page back or follow the selection |
| `C` / `V` | Cycle preview depth or dispatch another agenda in the current window |
| `RET` / `TAB` / `C-c C-o` | Visit the source heading, visit its exact timestamp or open a link in the entry |
| `b` / `f` | Previous or next period. `.` returns to today and `j` jumps to a date. |
| `v t` / `D` / `v u` | Open, completed or undated tasks |
| `T` / `!` / `#` | Show tags, toggle deadlines or show blockers |
| `<` / `^` / `\` / `=` | Filter by category, top heading, tag expression or regexp |
| `[` / `]` / `{` / `}` | Require or exclude words or regular expressions in the full entry |
| `~` / `\|` | Limit results or clear all filters |
| `S-left` / `S-right` / `>` | Move this occurrence one day back, forward or to a date. Use `org-agenda-date-later-hours` or `org-agenda-date-earlier-minutes` for finer changes. |
| `K` | Toggle habits. A prefix toggles all habits today. |
| `M` / `S` | Match tags or search the entry text |
| `E` / `G` / `A` | Toggle entry previews, a time grid or archived subtrees |
| `t` / `:` / `P` | Change task state, tags or a property |
| `z` or `C-c C-z` | Add a note to the source entry |
| `C-c C-s` / `C-c C-d` | Schedule or set a deadline |
| `,` / `+` / `-` | Set, raise or lower priority |
| `a` / `$` / `e` / `k` | Confirm the archive method, archive directly, set effort or capture |
| `C-c C-w` / `W` | Refile within the source / refile in another agenda file |
| `m` / `u` / `*` / `%` / `U` | Mark and advance, unmark, mark all, mark matching a regexp or clear marks |
| `B` | Set a task keyword, schedule, deadline, tags, effort or property for marked headings |
| `C-x u` / `C-x C-w` | Undo the latest agenda edit or export the visible results |
| `I` / `O` / `X` | Clock in, clock out or remove the running clock |
| `l` / `R` | Show CLOSED and CLOCK records or a daily time report |
| `v L` / `v c` | Show only the log or check clock intervals |
| `s` or `C-x C-s` | Save modified Org buffers only |

The page refreshes after an edit. If another program changes an unopened
source, refresh with `g` before editing it. Use `C-u 3 C-c a a` for three
days, or `v SPC` to restore the default calendar.

Use `M-x org-agenda-menu` to find a local action by key or command name.
`C` cycles the inline preview through entry, children, subtree and folded.
A numeric prefix to `org-agenda-show-1` selects 0 folded, 1 entry,
2 children, 3 subtree or 4 subtree with drawers. Previews share the agenda
snapshot. They leave the source file's visibility and point unchanged.

`v c` shows clock records alone. `org-agenda-show-clocking-issues`
adds the checks to a normal calendar. Both report open clocks, gaps,
overlaps and unusually short or long intervals. A clock that crosses
midnight has one interval even when the daily report shows two rows.
Use `(set-default! 'org-agenda-start-with-log-mode 'clockcheck)`
to start in this view. For example, allow a lunch break around 13:00.

```scheme
(set-default! 'org-agenda-clock-consistency-checks
  '(:max-duration "10:00" :min-duration 0 :max-gap "0:05"
    :gap-ok-around ("4:00" "13:00")))
```

Bulk edits ask for confirmation. Note prompts identify the file and
heading. Cancelling a later note cancels the entire batch. A heading appearing on several days
counts once. Marks apply to the current results and expire when the
heading's source changes. Use `-` to clear a field. The editor checks
all revisions, keywords and edits before applying them. Nothing is
saved automatically. Use `C-x u` in the agenda to undo the whole batch
across files. A subsequent edit in a source buffer disables remote undo.
The inline preview reads the current agenda snapshot. Refresh with `g`
to reread changed files.

Filters combine. Repeat one to remove it, run `org-agenda-remove-filter`
to remove the last, or use `org-agenda-filter-by-effort` with a duration
comparison like `<=1:30`. The regexp filter matches display labels while
`{` and `}` search the underlying Org section including its body.

Agenda commands include live Org buffers and any existing `~/inbox.org`
and direct `.org` children of `~/org/`. The optional paths supplied to
`consult-commands` replace the default disk paths. A Scheme profile can
also override them and choose the calendar span and warning interval.
In a saved local Org file use `C-c [` to include it or `C-c ]` to exclude
it, even when it is open. The editor remembers changes in its private
state directory, or for this session when state is disabled. Use
`org-cycle-agenda-files` to visit the next source or `org-switchb` to
choose among open Org buffers.

Use `M-x org-edit-agenda-file-list` from a document or agenda to edit
the resolved local files. Use one path per line. `C-c C-c` or `C-x C-s`
saves, and `C-c C-k` cancels. This stores up to 300 private choices.
Relative paths in this view start at home. To keep a separate editable
list instead, set `(set-default! 'org-agenda-files "~/agenda.list")`.
The string names a text file. Its entries can be files or directories
relative to the list itself, or absolute paths including `~/`. Blank lines
and lines beginning with `#` or `;` are ignored. The editor checks for
changes on disk before saving. Live buffers and explicit `C-c [` /
`C-c ]` preferences continue to apply. To include just one Org document
as a disk source, wrap its name in a Scheme list as shown below.

```scheme
(import (cf extensions))
(set-default! 'org-agenda-files '("~/work.org" "~/notes"))
(set-default! 'org-agenda-span 7)
(set-default! 'org-deadline-warning-days 14)
```

For a custom agenda, set `org-agenda-custom-commands` before
`(profile-serve ...)` so unused keys such as `C-c a h` get a direct
binding. Use `M-x org-agenda h` or `C-c a C-c` to pick it by name after
a live settings change. The following Scheme example creates a calendar
and a task list from the same snapshot. Each block has its own settings.

```scheme
(set-default! 'org-agenda-custom-commands
  '(("h" "Focus"
     ((agenda "" ((org-agenda-span day)))
      (tags-todo "+work" ((org-agenda-overriding-header "Short tasks")
                         (org-agenda-sorting-strategy (effort-up priority-down))
                         (org-agenda-max-effort 90))))
     () ("~/focus.html" "~/focus.txt"))
    ("p" "Projects" todo "NEXT" ((org-agenda-max-entries 10)))))
```

The third field holds blocks or one view and its query. Supported views
are `agenda`, `overview`, `alltodo`, `todo`, `tags`, `tags-todo`,
`search`, `regexp`, `undated`, `done` and `stuck`. Settings are data.
A block's settings take precedence over shared settings after the block list.
The sorting keys include time, deadline, scheduled date, category, priority,
effort, TODO state, tag and alphabetical order with `-up` or `-down`.
Limits apply per task block or calendar day. Set `org-agenda-start-day`
to a date or a relative day, and `org-agenda-start-on-weekday` to 1
for Monday. By default a week starts today in this fork.

Use `org-agenda-append-agenda` to build a combined view interactively.
`org-store-agenda-views` writes configured outputs after checking the
destinations. `C-x C-w` exports the current results as text, escaped HTML
or an Org file containing the selected subtrees. An included parent
already carries its children, so they are emitted once. Use an `.ics`
path for an iCalendar snapshot of just the selected entries, including
VTODO components for open and completed tasks.

The calendar includes completed entries on the original date.
`org-agenda-skip-scheduled-if-done`, `org-agenda-skip-deadline-if-done`
and `org-agenda-skip-timestamp-if-done` hide those entries independently.
`org-agenda-show-future-repeats` accepts `#t`, `'next` or `#f`.
The TODO list honors `org-agenda-todo-ignore-with-date` and narrower
`org-agenda-todo-ignore-scheduled`, `org-agenda-todo-ignore-timestamp`
and `org-agenda-todo-ignore-deadlines` settings. For instance, use
`'future` to omit later schedules and `'near` to omit imminent deadlines.

The deadline warning (`-2d`) and schedule delay (`-2d` or `--2d` for
the first occurrence) are per timestamp. To suppress a schedule already
shown as a deadline, set `org-agenda-skip-scheduled-if-deadline-is-shown`
to `#t` or `'not-today`. For tasks with `:STYLE: habit` the compact
history marks today with `!`, the scheduled day with `+` and recorded
state changes with `*`. Adjust the window with
`org-habit-preceding-days` and `org-habit-following-days`.

### Attachments

In Org, `C-c C-a` opens the attachment menu. Use `a` for the configured
method, `c` copy, `m` move, `l` hard link, `y` symbolic link, `b` open
buffer contents, `n` new text file, `u` confirmed HTTPS download and
`z` rescan. Use `O` to visit a text attachment, `F` for Dired and
`o` or `f` for the system application. Open Dired from an Org heading
and run `org-attach-dired-to-subtree` on marked files to attach a group.
`d` and `D` move one or all files into that folder's private
`.rev-trash`. The text undo history only covers the Org document.

`s` sets the DIR property and `S` removes it. Neither moves existing
files. Lookup prefers DIR, then ATTACH_DIR, then the heading ID. By
default new links have the form `[[attachment:photo.jpg]]`. Use
`org-insert-last-stored-link` or follow with `C-c C-o`. Default ID
storage is `data/ab/cdef` beside the document for ID `abcdef`.
Timestamp folders and the short-ID fallback are recognized on lookup.
The editor rejects duplicate destinations, directory symlinks, remote
Org buffers and attachment names with path components. The URL action
accepts an explicit HTTPS URL, checks the response code, follows no
redirects and limits output to 16 MiB. Loading an Org file never
downloads an attachment.

```scheme
(set-default! 'org-attach-id-dir "data/")
(set-default! 'org-attach-method 'cp)     ; cp, mv, ln or lns
(set-default! 'org-attach-preferred-new-method 'id) ; id, dir or ask
(set-default! 'org-attach-use-inheritance 'selective)
(set-default! 'org-attach-auto-tag "ATTACH")
(set-default! 'org-attach-store-link-p 'attached)
(set-default! 'org-attach-dir-relative #t)
```

### Task clocks

Use `C-c C-x C-i` to start or switch tasks. The old and new CLOCK
lines change in one undo group, including across open files. Use
`C-c C-x C-o` to stop, `C-c C-x C-q` to cancel, `C-c C-x C-j`
to visit and `C-c C-x C-x` to resume. A single universal prefix
offers recent open tasks, starting with `org-clock-mark-default-task`.
Two prefixes on resume use the last stop time. With multiple unfinished
clocks use `C-c C-x C-z` to choose one and keep, stop, shorten or discard
it. A clock started in this session appears in the `clock` mode-line
field. Save modified buffers to keep the log.

Use `C-c C-x e` to set Effort, `C-c C-x E` for the next Effort_ALL value,
or `org-clock-modify-effort-estimate` for the running task. On a CLOCK
line `C-c C-c` recalculates the duration. `org-clock-timestamps-up`
and `org-clock-timestamps-down` move the two ends together.
`C-c C-x C-d` overlays totals for this year, with one prefix for today,
two for an explicit half-open range and three for the all-time sum in
the echo area. Editing invalidates these totals, as does
`org-clock-remove-overlays`.

Optional Scheme settings in `init.scm` include

```scheme
(set-default! 'org-clock-display-default-range 'thismonth)
(set-default! 'org-clock-report-include-clocking-task #t)
(set-default! 'org-clock-auto-clockout-timer 600)
```

Automatic clock-out is off by default. It measures editor inactivity
in seconds. Only an unambiguous clock started in this session is eligible.
Narrowed buffers and clock-out notes need manual attention. The editor
does not save the file automatically.

### Dynamic blocks

`M-x org-clock-report` inserts a clocktable or refreshes one at point.
Use `C-c C-x x` to pick a block, `C-c C-x C-u` within it or
`C-c C-c` on its opening line to refresh. With `C-u C-c C-x C-u`
all blocks update in one edit. An unknown writer aborts the update.

```org
#+BEGIN: clocktable :scope file :maxlevel 3 :block thismonth :tags t :properties ("Effort") :formula %
#+END:
```

Scopes include file, subtree, tree, treeN and the configured agenda.
Parent totals include deeper descendants. Use `:match` for tag/property
filters, `:tstart` and `:tend` for explicit local boundaries or `:block`
for a day, week, month, quarter or year. Reports clip crossing clocks to
each period. `:step day`, week, semimonth, month, quarter and year support
`:stepskip0 t`. Layout choices include compact, level, timestamp, tags,
properties, indent, link, emphasize and tcolumns. The report does not
execute document-defined formatters, formulas or file selectors. Custom
sorting, translated headers and archive scopes remain outside this subset.

### Quick pickers

Use `C-c a o` for open TODOs, `C-c A` for today and `C-c a w` for today
plus the next six days. The calendar includes outstanding tasks today
and projects fixed intervals into the week. A restart interval (`.+`)
has no further dates until completion. A schedule and deadline on the
same day produce a single row for that heading.

A heading with no planning line can supply a calendar appointment through
an active timestamp on the heading or at the start of a body line. The
calendar uses the first such timestamp before any child headings. It
ignores inactive dates, DONE entries, examples and drawers. Completing
a repeated entry also advances active stamps in its text.

Filter by terms in any order, including the ISO day in the week view.
Return jumps to the original heading, even for a future occurrence.
Completing a repeated task there always advances the date stored in the
file. Projections do not create extra tasks. Each agenda scan reads open
buffers and configured files again, so edits appear before saving.

## Capture and refile

`C-c c` or `M-x org-capture` opens built-in [templates](WORKBENCH.md).
On macOS the template menu opens in the center of the editor window.
The draft keeps the configured renderer. Its header stays above the
editable text in both split and single-pane layouts.
Type a template key, click its row or select with the arrow keys and Return.
Latin template shortcuts also work with Pinyin selected. Backspace
returns to the parent group. C-g cancels selection.
Use `t` for Task, `s` for Today, `d` for Deadline, `e` for Event, `n` for
Note, `j` for Journal or `l` for Link. For an event, enter a date and time
such as `+2 16:15` or just a time for today. Task templates use the first
active keyword if the file has no TODO keyword.
After you choose a template, type in the focused `CAPTURE-…` buffer.
In a single window at least 20 rows tall the draft opens below the
source. Smaller windows and existing splits reuse the selected pane.
`C-x o` switches between panes. Existing profiles get the split by
default. To always reuse the current pane, add this to `init.scm`.

```scheme
(import (cf extensions))
(set-default! 'org-capture-split-window #f)
```

Window placement and narrowing are independent. For example,
`C-c c t` opens just `* TODO ` with point after the space. This indirect
buffer shares the destination's text and has its own point and narrowing.
The capture header stays visible as you type. Generated parent headings
and the separator before the next heading stay outside the restriction.
`M->` goes to the end of the captured text, even in an initially empty
`plain` template. `C-x n w` widens this view.

A `plain` template containing only `%?` opens with a caret on an empty
line. For a file target, `plain`, `item` and `checkitem` now append at
the end of the file. Use `:prepend #t` to insert at the beginning.
To capture before the children of a heading, target that heading
with `file+headline` in `init.scm`.

If the destination already shows one subtree, capture still resolves
headings against the whole file. Finishing or aborting keeps the
destination's restriction. `C-u C-c c` visits a template target in the
full file. `C-u C-u C-c c` and `C-u C-c C-c` widen the destination only
if the stored entry is outside the current restriction.

Reloading `init.scm` with `C-c , R` keeps the active draft and its keys.
If you clone this view with `C-x 4 c`, both copies share edits. Return to
the original `CAPTURE-…` buffer to finish or abort.

- `C-c C-c` finishes and restores the original windows. The editor saves
  a previously clean local file. If it already had unsaved changes or
  the template uses `:no-save #t`, save it yourself with `C-x C-s`.
  A rejected write keeps the draft available. Use `C-u C-c C-c` to
  stay at the stored entry.
- `C-c C-k` aborts and returns to the original windows. Confirm before
  discarding an edited draft. If text outside the insertion changed,
  review it and undo the outside edit to retry, or use
  `org-capture-finalize` to keep all changes without saving them.
- `C-c C-w` refiles the captured entry and its descendants. Refiling
  needs an unrestricted destination buffer. Cancelling the picker
  keeps the draft. Save refiled buffers with `C-x s`.

With a terminal selection use `C-c a c` or `M-x org-capture`.
`M-x org-capture-string` prompts for initial text to use for `%i`.
Outside capture, `C-c C-k` cancels a log note or shows the current
branches with archived subtrees folded.

| Prefix | Capture action |
| --- | --- |
| `C-u C-c c` | Visit the template target without expanding the body. Missing headings can be created. |
| `C-u C-u C-c c` | Visit the last finished capture, including one refiled into another open buffer. |
| `M-0 C-c c` | Insert at point in this Org buffer at the current level. |
| `M-1 C-c c` | Prompt for a capture date. |

Capture templates can have multi-key prefixes. For example, `"wpt"`
is selected with `C-c c w p t`. Missing groups are created automatically.
Backspace returns to the preceding group. See [template examples](WORKBENCH.md).

`C-c o` quickly enters a TODO or uses your profile templates. To put a task
straight on today's agenda, use `C-c C-x t` (`org-capture-today`) and
enter its title. In a quick title buffer, use RET or `C-c C-c` to insert
the whole task as one undoable edit, `C-c C-k` to discard the title, or
`C-c C-w` to choose a new parent. Cancelling that picker leaves the
expanded draft open for editing. The today shortcut uses a fixed scheduled
task template. Quick titles still need `C-x C-s` after insertion.
By default capture uses the current Org buffer or `~/inbox.org` from
other modes.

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

Save both buffers together after a move. A read-only destination or
encoding failure then leaves the original files intact. Correct the
problem and retry the save. With recovery enabled, a failed batch
keeps drafts of both changes. After a crash, reopen both paths with
`revemacs --recover inbox.org work.org`. Publication uses separate file
replacements. Check for a copy at both ends after a late conflict or
interruption. Saving just the source with `C-x C-s` writes only that file.

Use `org-refile-copy` to keep the original or `C-c C-M-w` to insert
as the first child. Both accept a prefix for a different destination
file. `(set-default! 'org-reverse-note-order #t)` swaps first and last.
`org-refile-goto-last-stored` follows the most recent destination in
the current session while the file remains open.

## Archiving

`C-c $` and `C-c C-x C-s` now run `org-archive-subtree`. The default
`%s_archive::` places entries from `notes.org` into `notes.org_archive`.
An inherited `ARCHIVE` property overrides `#+ARCHIVE:`, which overrides
`org-archive-location`. Relative paths start at the source directory.
Use two colons to separate the path from the destination heading.

- `#+ARCHIVE: ::* Archive` moves entries under a heading in this file.
- `#+ARCHIVE: history.org::datetree/` files entries by CLOSED date,
  falling back to today. Append `* Title` to add a heading under a day.
- `C-c C-x A` moves the entry under a sibling tagged `:ARCHIVE:`.
  `C-c C-x a` toggles that tag in place. Change priority with `C-c C-x !`.
- Prefix the file or tag command to review completed child subtrees.
  File batches require a common archive destination.

An external file always requires confirmation. A closed destination
is written with a revision check. Save the source afterward. Undo in
the source leaves this disk copy intact. If the target is already open
in Org mode, save both buffers. A single undo reverses both edits.
Same-file archives are ordinary undoable edits.

An external archive refuses an ID already present in the destination
or repeated within the selected subtrees. After a partial save, follow
the ID with `M-x org-id-goto` to inspect the copies before retrying.
If an index update fails after a successful move, open the destination
and run `M-x org-id-update-id-locations`.

Set `org-archive-save-context-info` to a list of symbols drawn from
`(time file olpath olid category todo itags ltags)`. The default omits
`olid` and `ltags`. Use `org-archive-reversed-order` for newest first.
The earlier Rev monthly command is still on `C-c C-x $` and ⌘⇧A.
To make it the method for `C-c C-x C-a`, add this to your Scheme profile.

```scheme
(import (cf extensions))
(set-default! 'org-archive-default-command 'org-archive-subtree-by-month)
```

## Export

Press `C-c C-e` and choose an output. Uppercase final keys show a
read-only preview for text formats. Press `q` to return to the source.
Before choosing a backend, use `C-b` for body only, `C-v` for visible
text or `C-s` for the current subtree. An active region also limits the
input. Press `#` to insert a template at the start of this line or
`C-s #` to add missing subtree properties. The subtree exporter reads
`EXPORT_TITLE`, `EXPORT_OPTIONS`, `EXPORT_AUTHOR`, `EXPORT_DATE`,
`EXPORT_SELECT_TAGS`, `EXPORT_EXCLUDE_TAGS` and supported backend
metadata. It never selects files from these properties.

Use `&` or `M-x org-export-stack` to revisit recent files and text
previews. Use `n` and `p` to move, `RET` or `v` to view, `g` to check
for file changes, `d` to forget a row, `C` to clear history and `q` to
return. Removing rows leaves the files on disk. The stack is session
local and retains up to 24 results and 4M preview characters. Changed
files must be opened explicitly outside the stack.

| File | Preview | Command |
| --- | --- | --- |
| `h h` | `h H` | `org-html-export-to-html` |
| `m m` | `m M` | `org-md-export-to-markdown` |
| `t u` | `t U` | `org-ascii-export-to-ascii` with UTF-8 output |
| `l l` | `l L` | `org-latex-export-to-latex` |
| `l b` | `l B` | `org-beamer-export-to-latex` |
| `l p` | | `org-latex-export-to-pdf` |
| `l P` | | `org-beamer-export-to-pdf` |
| `o o` | `o O` opens the file | `org-odt-export-to-odt` |
| `c f` | | `org-icalendar-export-to-ics` |
| `c a` | | `org-icalendar-export-agenda-files` |
| `c c` | | `org-icalendar-combine-agenda-files` |

The file commands export the live document, including unsaved changes,
to a sibling `.html`, `.md`, `.txt`, `.tex`, `.odt`, `.ics` or `.pdf` file. Existing files require
confirmation. The source stays open. A remote source prompts for a
local destination. The exporter handles title, author, headings, lists,
tables, quoted text, source blocks, basic emphasis and simple links.
Use `#+OPTIONS: tags:nil todo:nil` to omit task labels and tags.
`COMMENT` and `:noexport:` subtrees, drawers and planning lines are
omitted. `#+EXCLUDE_TAGS:` replaces the default exclusion list.
With `#+SELECT_TAGS:` (default `export`), the presence of a selected
heading limits output to the selected subtrees and their ancestors.
`#+OPTIONS: arch:nil toc:nil` removes archived headings and hides the
HTML or LaTeX table of contents. Babel `:exports code`, `results`,
`both` and `none` select existing contents. Export never executes
blocks, expands includes or emits raw HTML or raw TeX directives.
OpenDocument export uses Python 3 and a local Pandoc with sandbox
support in `/opt/homebrew/bin`, `/usr/local/bin` or `/usr/bin`.
`org-create-math-formula` previews MathML for a selection or a prompted
formula. `org-odt-export-as-odf` saves one formula and
`org-odt-export-as-odf-and-open` also opens it. `org-odt-convert`
converts an on-disk ODT or DOCX document to the other format, HTML,
Markdown or plain text. Use a prefix to open the result. The conversion
retains labels in place of embedded media and local links. It drops raw
markup and custom styles. Inputs and outputs are limited to 16 MiB.
A source edit, changed input or changed output cancels publication.

The `org-*-convert-region-to-*` commands replace a selection with
a fragment in one undoable edit, including in other major modes.

Beamer uses `#+OPTIONS: H:1` as the default frame depth. It supports a
selection of built-in `#+BEAMER_THEME:` names, common `BEAMER_ENV`
blocks and `BEAMER_COL` dimensions. PDF needs Python 3, XeLaTeX, xeCJK
and Beamer for slides. The worker uses a temporary directory and runs
with shell escapes disabled. `C-g` cancels. Leaving the buffer or changing
the source while the job runs can discard its output. The destination
must still match the original bytes when the worker finishes.

### iCalendar

`C-c C-e c f` exports active timestamps and non-task deadlines.
`c a` after the export prefix writes a sibling calendar for each live
agenda source. `c c` combines the sources in `~/org.ics`. Existing files
require confirmation. Configure the calendar in the trusted Scheme profile.

```scheme
(set-default! 'org-icalendar-include-todo 'all)
(set-default! 'org-icalendar-use-scheduled '(todo-start event-if-todo-not-done))
(set-default! 'org-icalendar-use-deadline '(todo-due event-if-not-todo))
(set-default! 'org-icalendar-exclude-tags '("private"))
(set-default! 'org-icalendar-combined-agenda-file "~/work.ics")
(set-default! 'org-icalendar-alarm-time 15)
```

Use `#t` for unfinished tasks, `'all` for every TODO state, or a list of
keyword strings. Entry properties include `SUMMARY`, `DESCRIPTION`,
`LOCATION`, `CLASS`, `TIMEZONE`, `APPT_WARNTIME` and `ID`. Set an ID to
keep the UID through renaming and refiling. Without an ID the UID depends
on the file, heading path and occurrence among identically named siblings.
Generated IDs stay out of the source. Date ranges have an exclusive end
in the output. Timed appointments default to 120 minutes. A clock interval
ending earlier than it starts continues into the next day.

The default export excludes `:noexport:`. The agenda and exporter skip
timestamp examples in literal blocks and inline code. The exporter emits
floating times, UTC conversions or a named TZID, without embedding time
zone definitions. It does not evaluate diary expressions or use BBDB.
Recurrences use fixed RRULE intervals. Completion-based restart behavior
has no equivalent in the exported calendar.

### Publishing

Define a local project in `init.scm`. Use Chez symbols and booleans
when adapting an Elisp publishing configuration.

```scheme
(import (cf extensions))
(set-default! 'org-publish-project-alist
  '(("docs" :base-directory "~/notes" :publishing-directory "~/public"
            :recursive #t :exclude "^private/" :with-toc #f
            :publishing-function org-html-publish-to-html)
    ("assets" :base-directory "~/assets" :publishing-directory "~/public"
              :base-extension "css\\|png" :publishing-function org-publish-attachment)
    ("site" :components ("docs" "assets"))))
```

Use `C-c C-e P` followed by `f` for the current file, `p` for its
project, `x` to choose a project or `a` for all. Confirm the destination
before writing. Open Org buffers contribute live contents. Attachments
come from disk. The directory walk skips symlinks, hidden paths and
backup files starting with `#`. Each batch is limited to 512 files and
64 MiB. Outputs are checked before the first write. Each replacement
is independent, so a disk error can interrupt a batch partway through.
Unchanged files are skipped. Publishing never deletes obsolete pages.

## Upstream comparison

The reference is [GNU ELPA Org 9.8.13](https://elpa.gnu.org/packages/org-9.8.13.tar).
The [comparison script](../test/core/org-reference.py) lists the exact
modules used for the command inventory. The [9.8 release notes](https://orgmode.org/Changes.html)
give context for behavior changes.
The parser recognizes all 71 entries in `org-startup-options`. The
count includes aliases and negative forms. It measures keyword coverage
only. See the [reference and reproduction notes](EDITING-NOTES.md#org-reference-for-rev-emacs-december-22-2026).
The visible line fixtures in
[chez-source.scm](../test/core/chez-source.scm) use GNU Emacs 31.1
with that release loaded under `-Q`. They check each line start with
`invisible-p` after entering Org mode.

| Area | Remaining differences |
| --- | --- |
| Outline display | Independent drawer and block folds are tested across heading cycles. Custom visibility hooks and arbitrary numbering functions remain outside the fixtures. |
| Previews | Inline displays reveal the active line. Custom preview handlers, multiline TeX and arbitrary math commands remain unsupported. |
| Tables | Named remote references stay in the current document. Symbolic Calc, units, arbitrary Lisp, the external constants catalog and merged table.el cells remain unsupported. |
| Tasks | Bulk prompts and clock-out use the minibuffer. Habit history is textual and does not include every color or scoring rule. Diary expressions, astronomy, holiday providers, sticky agenda buffers and arbitrary skip functions are unavailable. |
| Capture | Templates and date hierarchies can use Scheme procedures. Interactive capture requires a local Org destination. |
| Citations | The basic exporter resolves local bibliography entries. Full CSL styles and multiline citation editing are unavailable. |
| Integration | Rev has its own document snapshots, persistence and Scheme extensions. The Elisp element cache, persistence internals, Customize and package loader have no direct equivalent. |
| Other modules | Nested export lists, complex links, backend templates, custom publishing functions and terminal-dependent Babel programs remain gaps. See [source blocks](WORKBENCH.md#org-source-blocks) for supported execution and extraction. |

File options and templates are data. Rev Emacs extensions use Chez
Scheme. The editor does not load Elisp init files or evaluate capture forms.
