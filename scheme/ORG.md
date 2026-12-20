# Org in Chez Emacs

Open a UTF-8 `.org` or `.org_archive` file. Use `M-g i` to find a
heading, `C-c C-t` to change task state, and `C-c C-c` to toggle a
checkbox. Structural edits work on the whole buffer. Widen first with
`C-x n w` if necessary. Save your edits with `C-x C-s`.

See [Workbench](WORKBENCH.md#notes-tasks-and-navigation) for profile
settings, capture templates and archive behavior.

## Tables

Start a row with `|` and delimit fields with `|`. Put point on the table and
use these commands. They leave the surrounding text and line endings alone.
When a command changes the table, `C-x u` undoes it as a single edit.

| Keys | Command | Effect |
| --- | --- | --- |
| `C-c C-c` | `org-table-align` | Align this table and keep point in the current field. |
| `C-c C-x f` | `org-table-next-field` | Align, skip separator lines and append a row if necessary. |
| `C-c C-x b` | `org-table-previous-field` | Return to the previous field. |
| `C-c C-x i` | `org-table-insert-row` | Insert a row below point. |
| `C-c -` | `org-table-insert-hline` | Insert a separator below point. |

Alignment uses terminal display widths for CJK text, combining marks and
emoji. Proportional fonts in Cocoa can have different pixel widths. Use
`\vert{}` to write a literal vertical bar. Embedded tabs inside fields are
rejected. Lines inside source blocks, examples or drawers are protected.
Formulas, automatic number formatting and spreadsheet recalculation are
outside this command set.
