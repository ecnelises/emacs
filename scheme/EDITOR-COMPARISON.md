# Rev Emacs, GNU Emacs, Zed and VS Code

Snapshot for the bundled Rev profile on 2026-12-31. Start with the
[Rev key guide](KEYS.md) to look up an action, or search the
[GNU command inventory](GNU-KEYS.md) for a specific command or key.

## What the GNU comparison covers

The [GNU Emacs 30 reference card](https://www.gnu.org/software/emacs/refcards/pdf/refcard.pdf)
covers common keys and prompt responses. The [GNU Emacs manual](https://www.gnu.org/software/emacs/manual/pdf/emacs.pdf#page=720)
has a fuller Key (Character) Index on printed pages 696–706, followed by
a Command and Function Index. It includes local bindings for modes such
as Dired and Calendar. For a reproducible global comparison, the
[audit script](../admin/rev-key-audit.py) enumerated the global map in
a clean Fundamental buffer under `-Q`. The local macOS executable reports
31.1 and comes from the earlier Elisp development branch
`qcf/evolution-31` at `ba4d70883c90`. Its platform bindings can differ
from a released GNU build on Linux or Windows. The script accepts another
GNU executable for comparison.

The snapshot has 773 keyboard bindings for 502 command names, plus 15
additional names from the card. Among those 517 names, 225 share a name
and at least one key with Rev, 26 share a name only, 46 have a related
workflow or a key handled by the host, and 220 have no identified match.
The final group includes platform commands, GNU documentation, menus and
variants of a single operation. These counts measure names and bindings.
They cannot establish a percentage of supported functionality.

The table below checks frequent workflows separately. It includes some
state-dependent keys that a global map cannot express. Use `C-h k` in
the target buffer to inspect the active profile, especially after enabling
minor modes or overriding bindings.

| GNU operation | Rev behavior and gaps |
| --- | --- |
| Files and recovery | `C-x C-f`, `C-x C-s`, `C-x C-w`, `C-x C-v` and `revert-buffer` are available. Use `recover-file` or `--recover` for Rev drafts. There is no GNU `recover-session` browser. |
| Windows | `C-x 2/3`, `C-x o`, `C-x 0/1`, `C-x 4 b` and `C-x 4 c` work. Use `C-x 4 f` or `C-x 4 r` to visit files, `C-x 4 d` or `C-x 4 C-j` for Dired and `C-x O` for the previous pane. Missing shortcuts include `C-x ^` and `C-x { / }` for resizing. On Cocoa `C-x +` scales text. Use `C-c w b` for `balance-windows`. |
| Point and view | Line, word, paragraph, sentence and sexp motions are available. Use `goto-char` (`M-g c`), page motion (`C-x [ / ]`), `mark-page`, `narrow-to-page` and `C-l` for the center/top/bottom cycle. Horizontal scrolling (`C-x < / >`) remains missing. Rev binds Home/End to line edges on all front ends. The audited GNU macOS map binds them to buffer edges. |
| Editing | Kill ring, marks, registers, rectangles, undo and redo work. `backward-kill-sentence` uses `C-x DEL`. Use `C-x TAB` for rigid shifts, `C-M-w` to append the next kill, `C-x x i` to insert a buffer and `M-(` to insert parentheses. `overwrite-mode` remains missing. |
| Search and replace | `C-s` and `C-r` repeat during search. `M-%` and `C-M-%` support individual answers, skipping, replacing the rest and stopping. GNU's `^` revisit, comma preview and recursive edit are missing. Search history keys depend on the prompt. |
| Completion and abbreviations | `M-/` uses code completion or cycles word expansions by mode. `dabbrev-expand` is available by name. Use `define-global-abbrev` and `define-mode-abbrev`. GNU's inverse definitions and `edit-abbrevs` are missing. |
| Spelling and input | No bundled `ispell-word` (`M-$`), `ispell-region`, `ispell-buffer` or `flyspell-mode`. Use the OS input source. Use `C-x 8 RET` and a hexadecimal scalar for `insert-char`. GNU input-method switching, lookup by character name and the emoji picker remain missing. Rev supports explicit file encodings. |
| Source navigation | `M-.`, `M-?` and `M-,` use `find-definition`, `find-references` and `go-back`. Project search and language servers cover common lookups. The TAGS-specific `visit-tags-table`, `tags-search` and `tags-query-replace` are missing. |
| Shell | Use `term` for an interactive shell and `C-x p &` for an asynchronous project command. `M-&` runs in the buffer directory. `M-\|` pipes the region to a shell, with `C-u` to replace it. |
| Keyboard macros | Record and replay, name the last macro and insert a definition. Missing features include the GNU macro editor, query steps and several macro ring and counter operations. |
| Help and customization | `C-h k/f/m` and the Info reader cover interactive help. Info has its own navigation map. Several GNU manual, distribution and help-history commands are absent. Use `edit-user-init-file` and the [Scheme extension API](EXTENSIONS.md) for configuration. Evaluation commands run Chez Scheme. Elisp packages and GNU Customize files do not load. |

## Main development workflows

This comparison uses the Rev [daily guide](DAILY.md), implementation and
tests alongside the official [Zed](https://zed.dev/docs/) and
[VS Code](https://code.visualstudio.com/docs) documentation. It compares
available workflows. It does not benchmark latency, stability or language
coverage. Server, debugger, extension and account requirements vary.

| Workflow | Rev Emacs | Zed | VS Code |
| --- | --- | --- | --- |
| Find a file, switch projects, edit side by side | Workbench, Dired, project picker, ripgrep, split panes, desktop restore and indirect views | Project panel, file finder, project search, tabs and panes | Explorer, Quick Open, workspace search, editor groups and multi-root workspaces |
| Edit repeated occurrences | Rectangles, macros, query replace and reviewed multi-file edits. No independent simultaneous carets in one view | [Multiple cursors, including Vim mode](https://zed.dev/docs/vim) | [Multiple selections, occurrence selection and column editing](https://code.visualstudio.com/docs/editing/codebasics) |
| Keyboard editing | Emacs bindings and an [experimental Scheme port of Evil](EVIL.md) with Visual and Replace states, text objects, jump lists, nested macros, Ex ranges and Scheme extensions | Built-in Vim mode with motions, text objects, visual selections and command line | Keymaps and Vim emulation through extensions |
| Read and refactor code | Scheme scanners, optional Tree-sitter, explicit language server connections for completion, hover, references, rename, actions, diagnostics and hints | Tree-sitter and language servers, navigation, diagnostics and refactoring | Language services and extensions, IntelliSense, navigation, diagnostics and refactoring |
| Build, test and debug | Project build/test commands, embedded terminal, navigable logs and DAP sessions. Check adapter and project setup in the daily guide | Tasks, terminal and [debugger](https://zed.dev/docs/debugger) | Tasks, integrated terminal, Testing UI and [debugger](https://code.visualstudio.com/docs/debugtest/debugging) with language adapters |
| Review changes | `C-x g` opens Git status. Stage hunks, inspect diffs, handle branches and switch worktrees | [Git panel, staging and diffs](https://zed.dev/docs/git) | [Source Control, staging, diffs and graph](https://code.visualstudio.com/docs/sourcecontrol/overview) |
| Work on remote code | [SSH files and projects](REMOTE.md). Full projects require a matching helper. No dedicated Dev Containers or WSL workspace provider | [SSH projects and Dev Containers](https://zed.dev/docs/remote-development) | [SSH, WSL and Dev Containers](https://code.visualstudio.com/docs/remote/remote-overview) via extensions |
| Assist with AI | `revemacs --mcp` exposes tools for external clients. Review and apply proposed edits. No bundled agent chat or inline prediction UI | [Zed Agent, external agents, inline edits and predictions](https://zed.dev/docs/ai/overview) | [Agent sessions and Copilot tools](https://code.visualstudio.com/docs/agents/overview) |
| Work together | Local client/server and shared document views. No built-in remote live co-editing | [Shared projects and calls](https://zed.dev/docs/collaboration/overview) | Collaboration depends on separately installed services or extensions |
| Extend the editor | Live Chez Scheme, scoped packages, hooks, keymaps and local defaults | [Extensions](https://zed.dev/docs/extensions) for languages, themes, tools and integrations | [Marketplace](https://code.visualstudio.com/docs/configure/extensions/extension-marketplace) and an extension host |
| Notes and terminal use | [Org](ORG.md) agenda, capture, tables and source blocks. Full-screen `-nw` editor shares commands with the GUI | Desktop editor with Markdown and integrated terminal | Desktop and web editors with Markdown and integrated terminal where available |

## Suggested priorities

1. For Emacs users, prioritize pane resizing, horizontal scrolling,
   search history and macro editing. Use the inventory to check collisions.
2. For users switching from Zed or VS Code, start with selecting the next
   occurrence and editing all selections in one undo step. Test overlapping
   ranges, IME composition, rectangles and shared buffers together.
3. For modal editing, expand differential tests for Replace state, marks,
   jump lists, Visual repeat and Ex ranges.
4. For remote and agent workflows, make helper setup and proposal review
   discoverable from Workbench before adding more providers.
