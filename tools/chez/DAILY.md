# Daily Scheme editing v1

Run this fork and use `M-x load-file` on the checkout's `tools/chez/daily.el`.
It loads trusted local code, starts one shared worker, and enables shortcuts
in text and programming modes. The mode line shows **Chez**. A trusted
worker has the same OS permissions as the editor. Pick a checkout you own.

For persistent use load it **after** Workbench sets up its macOS keys.

```elisp
(load-file (expand-file-name
            "~/Developer/oss/editor/emacs/tools/chez/daily.el"))
```

The loader tries the checkout's local Chez 10.4.1 before PATH. Set
`cf-emacs-chez-program` to an absolute executable path before loading if
needed. Older fork builds missing the service libraries can use the
checkout's Lisp sources through this loader. Native snapshot and process
primitives are still required.

Use `M-x chez-edit-mode` for one buffer or `M-x global-chez-edit-mode`
to toggle across buffers. Disabling restores the underlying bindings.
`M-x chez-edit-stop` releases the worker. Explicit commands can start it
again. To remove the setup, delete the load form and restart.

## Keyboard workflow

| Both front ends | Cocoa | What happens |
| --- | --- | --- |
| C-c e d | ⌘D | Duplicate the active selection or logical line and follow the copy. A numeric prefix chooses 1–100 copies. |
| C-c e / | ⌘/ | Toggle the line prefix on nonblank lines touched by the selection or on this line. |
| C-c e g | ⌘L | Read a one-based logical line number or use a numeric prefix. |
| C-c e l | | Select this line including its terminator. |
| C-c e u / C-c e c | | Uppercase / lowercase the selection or this line. |
| C-c e t | | Trim trailing whitespace throughout the accessible buffer. |
| C-c e r | | Review a case-sensitive literal replacement. C-u applies immediately. |
| C-c e z | | Reverse the last unchanged workspace group from a changed buffer. |
| C-c e R | | Start a fresh worker and check its command names before switching. |

Try two text buffers containing `alpha`. In the first press **C-c e t**
then **C-c e d**. Press **C-c e r**, enter `alpha`, enter `beta`, choose
the second buffer, then press RET at the empty buffer prompt. The current
buffer always participates. Choose up to 15 more distinct text stores.
An active selection supplies the default search string. Search covers all
accessible text in each buffer, respecting narrowing. Matches do not overlap.
An empty replacement deletes matches.

The summary shows total matches and net edit spans per buffer. Adjacent
matches can merge. Use RET on a changed row to inspect, **a** in the
summary to apply all, or **q** to discard. Modified source versions
invalidate the review. No file is saved. Try **C-c e z** before any
further edits. Ordinary undo remains per buffer, and editing a member
invalidates the shared inverse. Save normally with C-x C-s or ⌘S.

## Migration and limits

Workbench's `duplicate-line`, `comment-line` and `workbench-goto-line`
keep their original definitions. ⌘L jumps within narrowing without
Consult's live preview. Keep Consult on that key if desired. For example,
after loading the mode use the following forms.

```elisp
(keymap-unset chez-edit-mode-map "s-l" t)
(add-hook 'emacs-lisp-mode-hook
          (lambda () (setq-local chez-edit-line-prefix ";;")))
```

The default prefix comes from `comment-start` for line-comment modes.
Block comments, syntax-aware commenting, IME composition, ordinary typing,
clipboard, project navigation and saving stay with Emacs. Case conversion
accepts up to 8192 characters per selection or line. The transport caps
frames at 65536 bytes. Replacement scans 8192 characters at a time and
keeps matching ranges in memory. Large or dense edits may take time.
Commands wait for completion so subsequent keys see the committed text.
C-g during the wait cancels the worker. The next command starts fresh.
`cf-emacs-chez-timeout` defaults to 15 seconds. Failed commands are never
replayed. A failed reload retains the previous worker. Reload checks
command names only, so run tests after changing handler semantics.

Existing one-argument `peer-serve` handlers and the separate
`tools/chez/load.el` command installer still work. Daily commands use
two-argument handlers in `daily.ss`. Views carry zero-based character
offsets from the accessible start. Argument zero is the active mark or
#f. Remaining arguments come from the Lisp interactive wrapper. Submit
each private branch once. Return `#(point mark 0)` using final offsets
and `#()` for an inactive mark, an empty vector for normal marker behavior,
or `#(matches)` for replacement. Add a wrapper, required command name
and binding in `cf-emacs-chez-edit.el` for a new shortcut. Reload Lisp
for wrapper changes. C-c e R reloads Scheme and resets its state.

## Verification on Apple Silicon

The Terminal and Release Cocoa builds each passed CTest groups
`editor.bytecode`, `editor.snapshot`, `editor.snapshot-edits`,
`editor.snapshot-io`, `editor.peer`, `editor.peer-pipe`, `editor.workspace`,
`editor.services` and `editor.chez`. Set `EMACS_TEST_CHEZ` to the executable
when running CTest without a configured Chez. The daily ERT workflow
uses real minibuffer input via keyboard macros, applies a two-buffer
review, and reverses it.

For keyboard smoke tests start an isolated build with `-Q --no-splash`
and absolute paths. On the terminal load `tools/chez/daily.el` and
`test/core/chez-keys.el`, then type C-c e d, C-c e /, C-c e g 1 RET within
ten seconds. On Cocoa also load `libcocoa_input_probe.so` first. It queues
local AppKit key events automatically. The test checks text and point
after each command and exits zero on success. Verified with PTY input
and with Workbench's macOS key mode enabled in Cocoa. These tests do
not measure physical keyboard latency or subjective responsiveness.

Run the following from the checkout, substituting either build directory.

```sh
out/terminal/editor/src/emacs -Q --batch -l tools/chez/daily.el \
  -l test/core/chez-daily-bench.el -f chez-daily-bench
```

Local batch measurements in milliseconds, p50 / p95. Timings include
dispatch and commit, excluding buffer setup, prompts and redisplay.

| Workload | Samples | Terminal | Release Cocoa |
| --- | ---: | ---: | ---: |
| Reload | 10 | 41.658 / 44.848 | 46.547 / 50.810 |
| Duplicate a short Unicode line | 200 | 0.123 / 0.167 | 0.142 / 0.177 |
| Replace one match after 100,000 characters | 30 | 1.186 / 4.291 | 1.157 / 1.235 |
