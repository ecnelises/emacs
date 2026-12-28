# Working on Rev Emacs

Rev Emacs is an independently maintained fork of GNU Emacs in daily
use on macOS, Linux and Windows. The default branch is `rev`. Changes
here target Rev Emacs. Upstream submission procedures do not apply.

## Where to start

- Read [README.org](README.org) for the user experience and
  [ROADMAP.md](ROADMAP.md) for current priorities. The old Elisp host
  in EVOLUTION.md and BUFFER.md is historical.
- Most commands, modes, keymaps and user settings live in `scheme/cf`.
  The C++23 text core and platform integrations live in `src/core`.
  Keep shared editing behavior consistent across GUI and terminal.
- Rev Emacs uses Chez Scheme. Elisp compatibility is not required.
  When changing a command, setting or extension API, explain the
  effect on existing profiles and show how to adapt Elisp or Scheme
  settings in `init.scm`. Document user-visible changes in the relevant
  guides under `scheme/`.

## Checking a change

Follow [INSTALL](INSTALL). Use the `daily` preset on macOS and Linux
and `windows` in an x64 Visual Studio developer shell. Run focused
tests while iterating, then the relevant CTest suite. Use temporary
files and repositories for tests that modify user data. Report the
platforms and tests actually exercised, including any gaps.

Keep commits focused. Use a short subject, a blank line before the
body and wrap prose at 72 columns. Explain the user-visible problem
and the reason for the change.
