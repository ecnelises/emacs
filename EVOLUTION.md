# Emacs 31 fork development

> **Historical engineering notes.** The Elisp application described below
> was retired after `ebf0fa2e4ea`. See [README](README.org) for active builds,
> [Scheme editing](scheme/DAILY.md) for extension APIs and
> [Workbench](scheme/WORKBENCH.md) for personal package migration.


The [README](README.org) gives the shortest path to a running editor.
This guide covers the build stages, [extension changes](#extension-migration)
and [remaining work](#remaining-stages) on `qcf/evolution-31`.

## Current editor

The `daily` preset builds `emacs` with an embedded Chez heap and the
C++ text core. `terminal` and `cocoa` also use this entry point.
The [daily guide](tools/chez/DAILY.md) covers the new shortcuts, project
terminal, file safety, `init.ss` and running existing Lisp configurations.
See [measurements](tools/chez/EDITING-NOTES.md) for the embedded path.

The sections below describe the optional Lisp host and historical work
on shared engine components. Select `elisp-terminal` or `elisp-cocoa`
to reproduce commands involving dumps, service libraries or ERT. The
aggregate target for that editor is `emacs-elisp`. Reconfigure in a new
build directory when switching editors. Historical timings retain the
conditions of the original runs.

### Interactive editing defaults

Both Terminal and Cocoa apply the interactive settings in
`command-line` before site, early and regular init files. This also
covers interactive `-Q` sessions. Batch processes skip this step.
To restore individual previous settings, put the desired lines in
your init file.

```elisp
(delete-selection-mode -1)
(electric-pair-mode -1)
(column-number-mode -1)
(setq undo-no-redo nil
      scroll-conservatively 0
      sentence-end-double-space t)
(setq-default indent-tabs-mode t)
```

The new scroll limit is eight lines, so distant jumps still recenter.
Makefile mode keeps literal tabs. Existing files are not reindented.
Backup policy, autosave and file confirmation prompts are unchanged.

Replace calls to the removed `pending-delete-mode` alias with
`delete-selection-mode`. Commands should set the `delete-selection`
symbol property. CC and VHDL modes now use only this property.
Remove calls to `delete-selection-pre-hook` and `delete-selection-helper`.
Use `(put 'my-inserter 'delete-selection t)` and invoke it through
`command-execute` for the same behavior as an interactive key.
Direct `call-interactively` bypasses replacement.
See [selection replacement](BUFFER.md#selection-replacement) for rollback limits.

The command loop closes the previous undo group before running
`pre-command-hook`. Extensions that delete a selection there can let
the insertion share its undo group. Call `undo-boundary` explicitly
if two separate history entries are required.

Interactive undo skips redo records even after motion or across multiple
forks. Redo stops at the first ordinary edit. Cocoa binds Command-Shift-Z
to `undo-redo`. The Edit menu exposes `undo-redo-branch` on both hosts.
The [editor history](BUFFER.md#local-redo-branches) describes token lifetime.

Pairing checks both syntax tables and both configured pair lists before
requesting syntax state. A regexp opener still requires a full check.
The following probe runs inside an interactive terminal.

```sh
out/elisp-terminal/editor/src/emacs -Q -nw --no-splash \
  -l test/core/editing-defaults.el -f core-editing-defaults-benchmark
```

Each process times seven keyboard macros of 2,000 ordinary characters
in Emacs Lisp mode. On macOS arm64 the median of three process medians
was 18.540 ms at c7bc506bab1, 45.909 ms after enabling the modes with
unconditional pairing queries and 18.381 ms after filtering candidates.
Turning off pairing alone in the intermediate build took 18.085 ms.
Turning off selection replacement alone took 44.600 ms. The probe
excludes startup and screen presentation. It does not establish the
cost of pairing delimiters in large syntax-aware buffers.

Run `check-tty-keyboard` and `check-cocoa-gui` to exercise the same
interactive settings and one-step replacement in both command loops.

### One editor storage configuration

Build editor targets through CMake. The editor requires the C++23
snapshot implementation for buffer edits, file input and text
primitives. The old relocating allocator, the separate Windows and
Unix buffer mapping allocators and the byte-combining debug mode are
gone. Remove `REL_ALLOC`, `USE_MMAP_FOR_BUFFERS` and
`BYTE_COMBINING_DEBUG` from custom build flags. Large raw views on
macOS and Linux still use private mappings. This does not change
the portable core preset or provide a native Windows editor build.

Reconfigure existing builds and rebuild the dump. The editor presets
now regenerate configure when configure.ac changes. No new Lisp or
Scheme migration is needed for this storage change. A native extension
must reacquire raw addresses after edits. See [storage ownership](BUFFER.md#ownership-and-coordinates).

### Logical buffer sizes

Rebuild the executable and dump together and recompile Lisp. Remove
calls to `gap-position` and `gap-size`. Use change hook arguments to
locate edits, `buffer-size` for characters and `(buffer-byte-size BUFFER)`
for all internal text bytes including hidden ranges. Omit BUFFER for
the current buffer. For narrowed text use
`(- (position-bytes (point-max)) (position-bytes (point-min)))`.
Scheme offsets have not changed.

Memory reports now count logical text bytes without widening. Shared
pages may contribute to several buffers and spare raw capacity is
excluded. This remains an estimate of ownership. Only storage tests
and benchmarks use `internal--buffer-raw-layout`. Its first value now
always gives the unrestricted end, including under narrowing. Its second
value counts spare bytes at the tail. Use `point` or change hooks for
edit positions. Rebuild the editor and dump together. The physical split
field and `buffer-layout.h` have been removed. See [raw storage](BUFFER.md#byte-positions-in-raw-storage).

### Retiring the MS-DOS host

The editor no longer builds for DJGPP. The direct VGA terminal, DOS
keyboard and selection code, short-name rewriting and DOS bootstrap
are gone. All hosts build the process implementation. The Windows
backend still uses `WINDOWSNT`. Windows path handling, CRLF coding
systems and remote DOS file formats remain available. SMB argument
quoting now lives in TRAMP and does not rebind the host identity.

Rebuild the executable and dump together because the terminal enum
changed. Regenerate autoloads and recompile Lisp when reusing a build
tree. Remove stale bytecode for `dos-fns`, `dos-vars`, `term/internal`
and `term/pc-win`. Packages should drop requires for those libraries
and remove branches for `system-type` value `ms-dos` and window system
`pc`. Use `windows-nt` for Windows behavior and `display-graphic-p`
for display capabilities. Remove calls to `msdos-long-file-names` and
`gnus-long-file-names`. Native code can drop `subprocesses` guards
and replace Windows uses of `DOS_NT` with `WINDOWSNT`. No Scheme API
changed. Native Windows builds still need separate validation.

### Editing escaped bytes without expanding the document

String insertion, replacement, scalar translation and decoded bytes
use [one storage builder](BUFFER.md#indexing-inserted-strings-once).
A late escaped byte no longer causes a second indexing pass. Converted
input for raw destinations still needs writable storage. No Elisp or
Scheme API changes are required.

Inserting `(byte-to-string 255)` into a rooted multibyte buffer now
shares unchanged Rope pages. Search, composition, display and marker
queries can use that same private version. The public snapshot API
still returns nil for text containing byte escapes and can capture a
Unicode-only restriction. A later edit removing the last escape can
publish a full Unicode version immediately. Elisp and Scheme callers
need no signature changes. Use logical positions and test the returned
snapshot directly. Neither gap size nor the last published root proves
that current text is Unicode. Rebuild the editor and portable dump
together after the buffer layout change. See
[private storage and measurements](BUFFER.md#private-storage-for-escaped-bytes).

A [transaction inside a Unicode restriction](BUFFER.md#unicode-transactions-inside-mixed-storage)
now keeps hidden escaped bytes in the complete private Rope, including
through an indirect buffer. Multiple edits [share both complete versions](BUFFER.md#sharing-private-versions-in-descending-batches)
while callbacks observe each intermediate change. GC keeps both versions
alive until the transaction unwinds. Elisp and Scheme use the same zero-based
character offsets relative to the captured view. Recapture after changing
the restriction. The full document remains unavailable to Unicode-only
readers until its last escape is removed. Internal Elisp callers checking
the identity of a restricted commit in mixed storage should compare
the result with `internal--buffer-snapshot`. The diagnostic
`internal--snapshot-root` can still refer to an older Unicode baseline.

Regular file replacement with `insert-file-contents` can now share
unchanged Unicode runs even when the buffer contains escaped bytes.
The REPLACE argument, hook order and Scheme interface are unchanged.
See [reload measurements](BUFFER.md#reloading-over-escaped-bytes).

`transpose-regions` and `subst-char-in-region` now operate directly on
private storage, including replacements between an escaped byte and
a two-byte Unicode character. Elisp arguments and Scheme bindings are
unchanged. A public snapshot becomes available once the accessible text
is Unicode. Pinned mixed layouts can still need a writable view. See
[exchange and substitution measurements](BUFFER.md#exchanging-and-substituting-text-with-escaped-bytes).

Unibyte Rope buffers use byte coordinates for these commands, including
inside valid UTF-8. A before-change hook that leaves different bytes
in a transposition range now aborts the exchange. Run such edits before
the command or defer them to an after-change hook. Elisp signatures
and Scheme bindings are unchanged. See
[binary measurements](BUFFER.md#binary-transposition-and-substitution).

`translate-region-internal` can now map escaped bytes and Unicode
characters in the same buffer, including width changes. Elisp callers
can use `unibyte-char-to-multibyte` for a raw byte in a translation
table. Scheme and public UTF-8 snapshots retain their existing contracts.
See [translation timings](BUFFER.md#translating-text-containing-byte-escapes).

Case commands also work on mixed Rope storage. The existing Elisp and
Scheme interfaces are unchanged. A case expansion such as ß to SS can
still move saved points and restrictions in other views. See
[case conversion measurements](BUFFER.md#case-conversion-with-byte-escapes).

### Live indirect views

`make-indirect-buffer` now copies the current coordinates of the base
even if another view edited the text since the base was last selected.
For example, inserting 𠀀 before a narrowed region advances both bounds
and point by one character and four UTF-8 bytes. A new view used to
inherit obsolete byte positions, which could land inside that character.
Packages can remove workarounds that switch to the base before creating
a view. A transposition inside a sibling's accessible range keeps that
range open. When endpoints cross, the core orders them and clips point.

Ordinary insertions, deletions and replacements now update point and
the upper bound together through the same C++ function as a view
transaction. Inserting into an empty restriction keeps the lower bound
in place and opens the range around the inserted text. Decoder output
can keep point at the insertion start. Properties and Tree-sitter
notifications use the original insertion location.

Elisp positions remain one-based. Scheme snapshot offsets are unchanged.
Rebuild the portable dump together with the editor. The C++ API uses
absolute zero-based document positions for writes through a view.
See [view ownership and examples](BUFFER.md#live-views).

## Platform and feature status

| Preset | Output | Verification |
| --- | --- | --- |
| `core` | C++23 library, hexl and standalone tests | Tested on macOS with Clang and GCC |
| `terminal` | Terminal Emacs with portable dump | Built and tested on macOS and ARM64 Alpine Linux |
| `cocoa` | Development Emacs.app | Built and tested on macOS, including graphical frames |

The standalone helper and eleven core tests ran in an ARM64 Linux
guest after a [static cross-build](#static-linux-helper). The full
terminal editor also built natively in an ARM64 Linux guest with GCC
14.2, musl and CMake 3.31.7. On Windows only the portable preset is
offered and it has not been verified there.
The full editor depends on Unix host configuration. The current
editor uses Rope storage, contiguous raw staging, Elisp and conservative
GC. The C++ handle tests simulate relocation. The collector does not
relocate objects.

For an Autotools comparison use a separate upstream checkout. The
fork uses Autoconf to detect host facilities and CMake to link the
editor with its core. Do not reuse generated objects across builds.

## Build and test

Use CMake 3.25 or later, Ninja, a C compiler and a C++23 compiler.
The Elisp presets also need GNU Make and the platform dependencies in
INSTALL.REPO and INSTALL. The first editor configure in a Git checkout
runs `./autogen.sh autoconf` if the generated configuration files are missing.
It writes generated files in the checkout. Separate CMake editor presets
coordinate shared generation as described below.

```sh
cmake --preset elisp-terminal
cmake --build --preset elisp-terminal
ctest --preset elisp-terminal
out/elisp-terminal/editor/src/emacs -Q -nw
```

On Alpine 3.22 the following packages were used in a disposable guest.
Include `linux-headers` for gnulib's copy-file-range implementation.
Use an ordinary user for the build and tests after installing packages.

```sh
apk add build-base linux-headers cmake ninja autoconf automake texinfo \
  ncurses ncurses-dev gnutls-dev zlib-dev jansson-dev python3 bash \
  findutils coreutils diffutils grep sed gawk perl gzip tar pkgconf util-linux-misc
```

The Linux 6.12.28 guest passed all 37 terminal CTest targets on tmpfs
with Chez Scheme 10.4.1 in a clean source build. Six individual ERT cases
requiring a GUI, kqueue or clangd skipped. Without Chez, `editor.chez`
skips. The five extra terminal
targets for keyboard input, layout, colors, RGB and synchronized output
also passed. The macOS Clang plugin checks run separately from this GCC
configuration. No Linux graphical build was tested.

To reproduce the Chez checks on Alpine, build the 10.4.1 release
archive as an ordinary user. From its extracted source directory run

```sh
./configure --threads --disable-x11 --installprefix="$HOME/.local/chez" --installschemename=chez
make -j3
make install
```

Then in the Emacs checkout select that executable explicitly. This
also makes a missing runtime an error during the integration test.

```sh
cmake --preset elisp-terminal -DEMACS_CHEZ_EXECUTABLE="$HOME/.local/chez/bin/chez"
cmake --build --preset elisp-terminal
ctest --preset elisp-terminal -R '^editor\.chez$'
```

For the macOS GUI, use the application bundle so the Cocoa runtime can
locate the Lisp libraries, DOC and helper programs even when launched
outside the checkout.

```sh
cmake --preset elisp-cocoa
cmake --build --preset elisp-cocoa
ctest --preset elisp-cocoa
cmake --build --preset elisp-cocoa --target check-cocoa-gui
out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q
```

The optional check-cocoa-gui target requires a graphical login. It starts
one isolated Emacs and exits after checking line spacing, mode-line
formatting, window restoration, switching to a minibuffer-only frame,
deleting a popup's frame and hiding a tooltip during timer cancellation.
The development bundle uses symbolic links to the checkout and build
tree. Keep it in place. Rebuild it if the checkout moves. Do not distribute
it or use it as an installation directory.
Both presets disable native Elisp compilation. Nothing is installed.

For the portable targets, run the following from a shell with the compiler
environment loaded. Plain `cmake -S . -B out/custom` selects the same targets.

```sh
cmake --preset core
cmake --build --preset core
ctest --preset core
```

Use `cmake --build --preset elisp-terminal -j 8` for the native compile and
`-DEMACS_MAKE_JOBS=8` at configure time for nested Make parallelism.
For the C and Objective-C editor objects the host flags come after the
CMake build-type flags. To disable optimization for debugging, configure
a separate build directory and pass e.g.
`'-DEMACS_CONFIGURE_ARGS=--with-ns;--without-x;--without-native-compilation;CFLAGS=-O0 -g'`.
Keep each host configuration in its own directory.

### Build ownership

1. During CMake configuration the editor presets run the host configure
   script. cmake/Editor.mk reads its source selection and compiler flags.
   Native Unix hosts and single-configuration generators are supported
   by this bridge. The Windows editor still needs native host probes.
2. The gnulib_headers target runs the configured gnulib rules to generate
   replacement system headers. CMake compiles the selected sources and
   archives editor/lib/libgnu.a in the editor_gnulib target. The source
   list includes the replacements selected by configure. Both the editor
   and its host programs link this target. Host programs use the settings
   exported by cmake/HostTools.mk.
   The editor_headers target generates globals.h and buildobj.h. With
   `--enable-checking=yes,structs` it also generates dmpstruct.h with
   the configured awk and make-fingerprint. The editor_doc target runs
   make-docfile on all platform sources before the configured sources
   to preserve DOC offsets. The editor_objects target compiles
   the selected C and Objective-C sources directly under CMake. Their
   invocations are available in the preset's compile_commands.json.
3. CMake links the undumped temacs executable with the C++ core and
   gnulib. For portable dumping it runs make-fingerprint and then ad hoc
   codesign where configured. Build just this stage with
   `cmake --build --preset elisp-terminal --target temacs`.
4. For the editor presets, editor_bootstrap copies the signed executable,
   runs loadup.el in pbootstrap mode and prepares the first compiler
   files. The editor_lisp target asks GNU Make to check the Unicode,
   autoload and bytecode rules. The generated cmake-lisp.stamp records
   changes to the preload list and its inputs.
5. The editor_dump target publishes the executable and runs loadup.el in pdump
   mode with the configured destination paths. CMake copies the final
   dump to the bootstrap location. The editor.data test checks the loaded
   dump, build-files and variable and function documentation against the
   active build tree.
6. The editor_services target uses the dumped editor to byte-compile
   Eglot, the xterm driver family and the fork's Lisp services. The emacs-elisp target
   includes the dump and services and assembles the macOS development
   bundle. The editor.bytecode test checks coverage of the cf-emacs
   sources and verifies that normal feature loading finds the generated
   bytecode and its corresponding sources. On macOS editor.cocoa-bytecode
   runs the same checks through Emacs.app. The Eglot tests use the same
   load path as the editor.

### Building editor presets concurrently

The elisp-terminal and elisp-cocoa presets can be started together in one checkout.
Use separate binary directories and a local filesystem with advisory file
locking. Each preset can compile its own native objects while the other
is building. During host configuration, charset and preload generation,
dump loading and service byte compilation, CMake acquires a checkout-wide
lock at `out/editor-generation.lock`. These commands can wait for another
preset. Nested Make jobs still use `EMACS_MAKE_JOBS` within their step.

The empty file can remain after a build. A running process holds the
lock. Do not remove it during a build. This coordination does not cover
two builds of the same binary directory, direct Make or Autotools runs,
manual changes to the checkout or other tools writing generated files.
Keep the source tree stable until both builds finish.

The `editor.generation-lock` test runs in an isolated directory. It checks
that a child cannot take the lock while a generator is running, arguments
survive the wrapper and failed commands propagate errors and release the
lock. On macOS both presets configured and built concurrently from a
single fresh source archive with six Ninja jobs per preset. The terminal
and Cocoa CTest runs passed 38 and 40 targets respectively without the
optional Clang audit. The development app passed 72 graphical checks.

### Rebuilding individual stages

Use CMake as the entry point for rebuilds. Running Make directly inside
a preset directory bypasses native dependency tracking. Native Elisp
compilation and configurations with special platform dump rules still
use the GNU Make bootstrap path.

To inspect the stages independently, build these targets in order.

```sh
cmake --build --preset elisp-terminal --target editor_bootstrap
cmake --build --preset elisp-terminal --target editor_lisp
cmake --build --preset elisp-terminal --target editor_dump
cmake --build --preset elisp-terminal --target editor_services
cmake --build --preset elisp-terminal --target emacs-elisp
ctest --preset elisp-terminal -R '^editor\.(data|bytecode)$'
```

An unchanged rebuild still checks generated Lisp dependencies. A change
to a preloaded library such as lisp/simple.el should recompile that
library and regenerate the final dump without relinking temacs or
regenerating the bootstrap dump.

Register each new service and its required providers in
`cmake/ServiceLisp.cmake`. CMake orders the byte compiler invocations by
these dependencies. Each preset owns an `editor/service-lisp` directory
containing compiled libraries and symbolic links to their sources.
Use the library name as looked up on load-path. For example,
`editor_service(eglot SOURCE progmodes/eglot)` exposes Eglot at the
root, while `editor_service(term/tmux term/xterm)` preserves the
`term/` prefix used by terminal startup. The development editor
searches that directory before the checkout's Lisp tree. Emacs.app
uses a link in Contents/Resources to the elisp-cocoa preset's directory. The
dump process keeps its original search path. Explicit EMACSLOADPATH
entries still take precedence when placed before the default path.

The preloaded palette stays in the dump. A change to xterm.el rebuilds
the driver and its six dependents without changing the dump. A change
to tmux.el rebuilds just that driver. With tic and PTY access, build
`check-tty-drivers` to check the origin of the initialization functions
in seven interactive editors. The test fixes terminal capabilities to
xterm-256color and varies TERM to isolate driver selection.

Run the build for each preset after editing a service library. The
compiler uses `load-prefer-newer` during compilation only. Restart an
editor that already loaded the previous definitions. Preloaded Lisp
and charset generation still write shared files in the checkout.

In an incremental terminal build, updating the timestamp on
`cf-emacs-check.el` rebuilt that file and seven dependents. Neither temacs
nor the portable dump changed. The next build compiled no service files.
Moving cf-emacs-eglot.elc out of the elisp-terminal preset and rebuilding
regenerated just that library and cf-emacs-rename.elc. The elisp-cocoa preset
and existing bytecode in the checkout kept their inode numbers and
modification times. The bytecode load test passed again.

A separate Autotools build still compiles and links its own editor.
Presets use no pre-existing build/ objects. Generated Lisp and charset
files may be shared by builds of the same checkout.

## Host utilities

Build the configured helpers with
`cmake --build --preset elisp-terminal --target editor_tools`. On Unix this
includes make-docfile, make-fingerprint, etags, ebrowse, emacsclient and
hexl, plus movemail and update-game-score when configured. Other
platform-specific tools remain with Make. The executables go directly
to editor/lib-src. No helper needs the editor executable to build.
CTest compares make-fingerprint output with CMake SHA-256, checks
multiple in-place replacements and verifies that a second attempt fails
without changing the file.

CMake builds hexl as a standalone C11 executable. Its command
line and dump format are unchanged. If a file cannot be opened, hexl now
continues to the next argument and exits with failure. Tests cover all
four grouping widths, binary round trips, error recovery, and invocation
through hexlify-buffer and dehexlify-buffer. No Elisp settings need edits.

## Current boundary

Line motion uses the full Rope's LF index when available. For other
buffers, search.c now uses one loop over cached and unknown intervals
in either direction. It clips cache boundaries to the requested range,
including when an indirect view shares its base buffer's cache. The
reader supplies one contiguous raw range or successive Rope leaves.
The forward C++ scanner in src/core/newline.h returns byte and LF counts.
Reverse scans use memrchr. Both discard borrowed bytes before updating
the cache or checking for quit.

Single-character reads in syntax parsing, cursor motion, display,
bidirectional layout, `get-byte` and Elisp input streams now use the
same version-owned leaf cache. Reading backward at a boundary selects
the leaf containing the previous byte. A syntax property callback may
run Lisp, so the parser keeps only the width and syntax flags of the
current character across that callback. It resolves the next character
against the current root. See [scalar reads](BUFFER.md#scalar-reads).

Native callers should use `FETCH_BYTE` only for reading. It no longer
returns an assignable location. The native `BYTE_POS_ADDR` macro has been removed.
Use a versioned splice for indexed text. A fixed-width fallback on
unindexed text calls `prepare_unindexed_write` before advancing the tick
and `overwrite_unindexed_bytes` with independent data. The caller remains
responsible for change hooks and undo. For a
read-only copy use `buffer_copy_bytes` with an explicit buffer and
one-based byte positions. This replaces the separate gap-copy loops in
Cocoa, text conversion and ordinary substring extraction. Rebuild native
components together. Elisp and Chez callers need no changes.

The four skip-chars and skip-syntax commands use the same reader.
They borrow text again after syntax propertization, which can invoke
Lisp, publish a new snapshot and collect the previous root. Character
sets still use the buffer syntax table for POSIX classes. Syntax sets
honor syntax-table properties. No Elisp or Chez call changes are needed.

The standalone C test checks each LF distribution up to ten bytes at every
split point. The editor tests exercise narrowing, NULs, multibyte text,
consecutive LFs, oversized counts and cache invalidation after edits.
Run the integration tests against an independent legacy executable with

```sh
/path/to/emacs -Q --batch -l test/core/newline-tests.el -f ert-run-tests-batch-and-exit
```

### Redisplay and line numbers

Redisplay and bidi probes now check the current published version.
The last borrowed leaf belongs to its snapshot. A copied iterator
carries no pointer to that leaf across Lisp calls. Wrapping uses the
underlying Unicode character for category checks on composed text.
Message deduplication also works when a repeated line or its count
suffix crosses a leaf boundary.

Line counts use absolute byte bounds without widening. This fixes a
hang when `line-number-at-pos` was asked for an absolute position past
a narrowed end. Selective display still counts CR as well as LF.
Tree-sitter uses only LF and measures the column in bytes. Its line
tracking no longer changes `selective-display` or restrictions, or
iterates through every intervening line. No Elisp or Scheme signature
changes are required. See BUFFER.md for the benchmark and limits.

### Automatic file coding callbacks

When inserting into existing text, `set-auto-coding-function` receives
a private unibyte sample. Use the current buffer during the callback.
Copy any bytes needed later. The temporary buffer is killed on return
or unwind. Recursive reads no longer replace the outer sample.

Keep the destination text, encoding and restriction unchanged during
detection, including in `file-coding-system-alist` functions. Move edits
to after the read. If a before-change hook inserts text into an empty
destination, bind `coding-system-for-read` explicitly or defer the edit.
An empty destination still exposes editable input to its coding callback.
Scheme entry points are unchanged.

### Storage during syntax lookup and decoding

A syntax property callback can capture a full snapshot and let GC run
during a regexp search. Keep the text and restriction unchanged.
`buffer-swap-text` signals an error if either buffer holds unpublished
decoder input. Defer swaps until the read returns. A watcher on
`inhibit-modification-hooks` must preserve the decoder's destination,
text and point. Exiting the binding with `throw` now restores undo
and releases temporary storage reservations. No Scheme changes.

### Post-read conversion callbacks

`decode-coding-string` now runs a coding system's `:post-read-conversion`
even on ASCII input with NOCOPY. Remove any manual second pass for
ASCII. Limit edits to the converted region and return its final character
count. Switching buffers inside the callback no longer changes which
text the decoder returns. A callback used for terminal input can receive
incomplete input with zero decoded characters. Leave those calls empty.
Elisp signatures and Scheme bindings are unchanged.

### Decoding a byte string into a buffer

`(decode-coding-string bytes 'utf-8-unix nil target)` now uses the same
Rope builder as region decoding for nonempty, valid unibyte UTF-8 input
and a multibyte destination. The caller can also request automatic,
DOS or Mac line endings. The decoder reads the byte string after the
destination's before-change hooks. Edits to that string after insertion
cannot change the published text. The after-change hook sees the new
version in an indexed destination. Point, the return value, Elisp call
signature and Scheme protocol are unchanged.
See [string decoding measurements](BUFFER.md#decoding-strings-into-live-buffers).

### UTF-8 signatures

Use `utf-8-with-signature` to consume one optional leading EF BB BF
sequence from external bytes. For example,
`(decode-coding-string bytes 'utf-8-with-signature nil target)` also
detects line endings. Use `utf-8-with-signature-unix` to keep the
original line endings. Plain `utf-8` keeps a leading U+FEFF. A second
signature remains part of the text. For a selected file range, the
first byte of that range is the start of input.

An existing Unicode character in a multibyte region is already decoded.
Even at the start of the selection, U+FEFF stays in that text.
Elisp and Scheme callers need no offset or API changes. Keep using
the returned character count to locate the end of the insertion.

The C++23 reader now removes signatures and normalizes line endings
in private input leaves before indexing. This avoids building a second
version of dense CRLF files. A late bare LF still selects Unix for the
entire input. The same reader handles raw strings and unindexed regions.
Published regions keep their immutable slice path. Elisp and Chez
interfaces are unchanged. Native users of `emacs_rope_from_reader`
pass a format pointer before the allocation output, or `NULL` to
preserve input bytes. See [memory measurements](BUFFER.md#private-input-leaves).

### Encoding a region to a string

`(encode-coding-region start end coding t)` returns the same unibyte
string. UTF-8 and UTF-16 conversions can now write directly into it
from a Unicode root. No Elisp or Scheme migration is needed. See the
[size calculation and measurements](BUFFER.md#encoding-a-region-to-a-string).

For [mixed selections](BUFFER.md#encoding-a-selection-containing-escaped-bytes),
UTF-8 and raw text emit escaped bytes verbatim. UTF-16 uses the coding
system's replacement character. The direct paths preserve the existing
Elisp and Scheme interfaces, including the external byte count for
buffer destinations. A UTF-8 result can contain invalid bytes.

### Encoding directly into buffers

`encode-coding-region` can share unchanged ASCII in a multibyte target
or write UTF-8, UTF-16 and raw bytes directly into a separate unibyte
target. Destination hooks still see the original target and can change
or kill the source without changing the selected input. Elisp and Scheme
callers need no changes. See [buffer measurements](BUFFER.md#encoding-directly-into-buffers).

Binary Rope destinations now retain the surrounding text during insertion,
in-place encoding and zlib decompression. Unchanged UTF-8 ranges can share
the pinned source even if a hook kills its buffer. See the
[binary output measurements](BUFFER.md#encoding-and-decompression-into-binary-rope-buffers).

UTF-8, UTF-16 and raw text can also write byte escapes into a multibyte
target, including in place, without an intermediate conversion buffer.
The encoder builds the complete fragment before destination hooks. A
seven-bit UTF-16 result keeps Unicode storage. Indexed multibyte targets
can keep escaped output in private Rope leaves, sharing untouched text
even when the destination already contains byte escapes. Binary and
unindexed targets and staged legacy conversions
still use contiguous storage. Whole-selection peak RSS and mixed UTF-16
throughput remain costs to address. The return value counts external bytes.
Elisp and Scheme interfaces are unchanged. See
[escape handling and measurements](BUFFER.md#multibyte-targets-with-byte-escapes).

Native callers of `emacs_rope_encode_byte8`, `emacs_rope_encode_splice`
or `emacs_rope_encode_ascii_utf16` should switch to
`emacs_rope_storage_encode_fragment` with **byte** offsets. Use
`emacs_rope_end` for both lengths and `emacs_rope_storage_replace_range`
with **character** offsets to splice the result. Keep escaped output
private and release both handles independently. Elisp and Scheme callers
continue to use `encode-coding-region`. See the
[single-pass comparison](BUFFER.md#single-pass-multibyte-encoding).

### Encoding into a separate buffer

`encode-coding-region` and `encode-coding-string` now fix the version of
ordinary input before calling the destination's before-change functions.
To include a source edit in the output, make it before calling the encoder.
A destination hook that changes the target's multibyte mode now signals
an error. Select the destination mode before conversion. Elisp and Scheme
signatures are unchanged. See the [target benchmark](BUFFER.md#encoding-into-a-separate-buffer).

### In-place region encoding

`encode-coding-region` on a rooted Unicode selection now stages output
before changing the source. A before-change hook that edits the source
can invalidate the selection and signal an error. Move such edits before
the call and recompute both bounds. Marker bias, undo and the position
observed by after-change hooks are covered by differential tests.
No Scheme signature changes are needed. See the
[encoding benchmark](BUFFER.md#in-place-region-encoding).

### In-place region decoding

With a full Unicode root, all region decoders can publish the decoded selection in one
replacement. For example, calling `(decode-coding-region 2 10 'iso-2022-jp)`
on `"前\e$B4A\e(B後"` produces `"前漢後"` and returns 1. The middle
character retains its Japanese charset property. The after-change hook
can read the new Unicode root immediately. Markers inside the selection
still follow their insertion bias and undo restores their positions.
Elisp and Scheme callers need no changes. See the
[in-place benchmark](BUFFER.md#in-place-region-decoding).

### Decoding across Rope leaves

For an explicit Shift JIS, Big5, ISO-2022, charset-based or fixed-endian
UTF-16 decoder, `decode-coding-region` now pins a complete Unicode source
for a string result or a different destination at any selection size.
Destination hooks see the same behavior as for short reads below.
The selection size is measured in internal bytes. A Unicode root can
contain a seven-bit ISO-2022 escape sequence. Private mixed roots
also support detection and decoding across leaves. A valid Unicode
result shares the destination's unaffected ranges even when other
byte escapes remain. A mixed version stays private until its last
escape disappears. Unindexed and unibyte buffers can still require
a selection copy. Elisp and Scheme calls are unchanged. See
[measurements and limitations](BUFFER.md#decoding-selections-with-escaped-bytes).

DOS conversion in these decoders now preserves characters following
a lone CR. For example, decoding `"a\r漢\r\n"` with `shift_jis-dos`
returns `"a\r漢\n"`. Remove any workaround that reinserts the missing
character. Elisp and Scheme signatures are unchanged. Rebuild native
clients of `coding.h`. The internal decoder callback takes a second
argument of type `struct detection_input *` for its current input.
See [multi-leaf decoding](BUFFER.md#decoding-across-rope-leaves).

### Region reads

With a full Unicode root, `decode-coding-region` now fixes the source
version before preparing a separate destination for general decoders
regardless of selection size. A destination
hook may replace the source and run GC. Decoding still uses the original
selection. To include a source edit in the result, make that edit before
calling the decoder and recompute the bounds. String results also avoid
moving the source gap. Emacs Mule and CCL now read across leaves too.
A movable source without an indexed root still requires a private copy.
Remove workarounds that reinsert a character after a lone CR when using
`emacs-mule-dos`. Elisp and Scheme signatures are unchanged.
When only line endings change, eligible decoders now reuse Unicode
leaves after detection. Character translation and charset annotations
still take the general path. See [eligibility and timings](BUFFER.md#sharing-decoded-unicode-regions).
See [Mule and CCL measurements](BUFFER.md#emacs-mule-and-ccl-region-input).
See [selection measurements](BUFFER.md#region-reads).

### Decoding UTF-8 regions

The four arguments to `decode-coding-region` are unchanged. Eligible
`utf-8`, `utf-8-unix`, `utf-8-dos` and `utf-8-mac` conversions freeze
their result before editing the destination. An explicit `utf-8-dos`
conversion of already decoded `文\r字` used to lose 字. It now preserves
all three characters. Use `utf-8-mac` to turn each CR into LF, or
`utf-8-unix` to retain the original line endings.

The general UTF-8 DOS decoder now holds a final CR only when another
input block may follow. It used to read one character past CR and
could lose a second trailing CR or a malformed byte. For example,
`(decode-coding-string "x\r\r" 'utf-8-dos)` now preserves both CRs.
Elisp and Scheme clients should remove workarounds that reinsert the
missing byte. Only CR immediately followed by LF is removed.

A before-change hook in a separate destination can edit the source
without changing the frozen input.
In-place conversion still runs change hooks, records undo and relocates
markers even if the selected Unicode text already has the requested
encoding. A hook that edits the same source while preparing in-place
decoding now signals an error before deletion. Move such edits outside
the hook, then recompute the region before retrying.

For a string result pass `t` as the destination. To insert into another
buffer pass that buffer as before. Scheme snapshots keep the same
character coordinates. Invalid input continues through the ordinary
decoder. See [the storage and benchmark notes](BUFFER.md#utf-8-region-decoding).

### Detecting a region’s encoding

`detect-coding-region` reads from the current Rope or from separate
buffer runs. A byte order mark, a Shift JIS pair or a CRLF can straddle
a run boundary. Detection leaves the gap in place. The list of candidate
encodings and the optional highest-priority result use the same rules as
`detect-coding-string`.

UTF-16LE detection previously tested the wrong byte for CR and LF.
For example, the candidates for little-endian text with a BOM and CRLF
can now include `utf-16le-with-signature-dos` where they previously
included the unsuffixed symbol. Elisp callers interested only in the
encoding should compare `coding-system-base` values. Use
`coding-system-eol-type` to distinguish line endings. No Scheme API
changes are required. See [the measurements](BUFFER.md#encoding-detection).

### Writing mixed text

`write-region` and stream `process-send-region` can encode a version
containing byte escapes without materializing the buffer. UTF-8 and
raw text preserve escaped bytes, so the output may contain invalid
UTF-8. UTF-16 uses the coding system's default character. Queued writes
keep the chosen replacement and original text through recursive sends.
Datagrams and conversions with Lisp hooks still need separate storage.
The general character encoder can also read mixed leaves directly.

Elisp and Scheme interfaces are unchanged. Internal C clients using
`coding.h` should switch the streaming pair to
`coding_take_storage_output` and `coding_encode_storage_block`, passing
the captured default character before the destination argument.
See [file and pipe results](BUFFER.md#streaming-mixed-storage-to-files-and-processes).

### Sending a region to a process

Existing Elisp callers can keep using `process-send-region`. On a stream
with plain `utf-8-unix` output and a full Unicode root, the send holds the
selected version even when a filter edits the source and sends more text.
The process receives the rest of the first selection before that later
write. No Scheme protocol or coordinate changes are required.

Connection setup can run Lisp. If that changes the source text, kills
the buffer or moves the range outside its restriction before the send
starts, select the range again before retrying. The operation remains
synchronous. For asynchronous jobs that own the child's stdin, keep
using the snapshot input API described below.

See [synchronous process input](BUFFER.md#synchronous-process-input)
for the encoding paths and measurements.

### Character translation

With a current full Unicode root, `translate-region-internal` publishes
one-to-one scalar mappings directly from Rope runs, including changes
in UTF-8 width. Marker and point character positions survive a width
change. After-change callbacks can still change the table between
characters and retain each intermediate snapshot. Treat modification
ticks as version identifiers. A batch can publish many changes together.
As with region casing, keep fontification callbacks limited to properties.
Editing text while recording an in-place change aborts the
outer translation. No Elisp signature or Scheme offset changes are needed.

Each contiguous run of at least 128 changed characters in a batch
records one `(apply 0 BEG END internal--undo-translation BEG END
FRAGMENT OFFSET)` entry. Shorter runs retain the individual records.
One command can mix both forms. Unchanged separators stay outside the
fragments, including during selective undo. OFFSET is a zero-based
character offset into the original text. Packages reading `buffer-undo-list` should preserve
the entire entry and delegate regional clipping to
`undo-make-selective-list`. Use `undo-text-string` for an explicit copy
of the fragment. Undo hooks can now observe one replacement for the
range. See [dense translation undo](BUFFER.md#undo-for-dense-translations).

String tables are indexed by character count. To map character N, supply
at least N + 1 characters or use a translation char-table. Empty source
vectors are ignored because they would consume no input. An empty
destination vector still deletes the matched sequence. Sequence matching
respects narrowing and reads high bytes individually in unibyte buffers.

The snapshot and Cocoa suites exercise mixed Chinese, Japanese and
Korean text, including a decomposed kana crossing a leaf boundary,
an indirect view ending inside a sequence, and callbacks that trigger GC.
See [the translation measurements](BUFFER.md#character-translation).

### Region case conversion

With a current full Unicode root, region uppercasing, lowercasing,
capitalization and initials now publish one successor before notifying
after-change hooks. The Tree-sitter change is registered before these
hooks as well. A fontification callback that edits text during undo
recording aborts the outer conversion. Keep such callbacks limited to
property changes, or schedule text edits after the current command.

Converting ß to SS through an indirect buffer previously left the base
buffer's visible end one character short. Other views now track the
original boundaries of their point and narrowing through expansions.
Markers and overlay endpoints now follow the original character
boundaries too. For example, a marker immediately after ß moves past
both letters of SS. Code that needs the original numeric offset can
save it with `marker-position` before converting.

One-to-one case changes can now produce multiple
`(apply 0 BEG END internal--undo-translation BEG END FRAGMENT OFFSET)`
entries within one undo boundary. Undo hooks may run once per span.
Use `undo-text-string` on FRAGMENT and take END minus BEG characters
starting at the zero-based character OFFSET when inspecting an entry.
Use `undo-make-selective-list` to clip history. An expanding run uses
`(apply DELTA BEG END internal--undo-replacement BEG END TEXT)`. Preserve
the whole record and inspect TEXT with `undo-text-length` or
`undo-text-string`. Selecting only part of an expansion stops replay
at that record. Access fontifiers and the scalar fallback still use
whole-region deletion and insertion records. Ordinary callers and
Scheme bindings need no changes.

Native snapshot transactions now use this same record for every
nonempty-to-nonempty replacement. Elisp that inspects history should
replace `internal--undo-case` with `internal--undo-replacement` and
read TEXT at index seven. Do not pair adjacent deletion and insertion
entries to infer a replacement. Recompile consumers of the old private
symbol. Pure insertions and deletions keep their ordinary records.
Hooks observing undo now receive one change per replacement. Selective
undo requires the entire replacement to be selected. The public edit
vector format and Scheme API are unchanged.

Mixed insertion, deletion and replacement history now runs through
`internal--undo-splices`. Keep using `primitive-undo` for a complete
undo group. Code instrumenting the private `internal--undo-replacements`
helper should move to `internal--undo-splices` and recompile. It returns
nil when no entry was handled, otherwise a pair of the remaining history
and a flag indicating whether an apply entry ran. A successful call can
consume marker adjustments as well as text records. Use change hooks
for per-range observation. Scheme bindings require no changes.

Large upper- and lowercase conversions now map eligible ASCII blocks
using tables derived from the buffer. Sparse expansions reuse a bounded
position log for marker, overlay and property updates. Elisp and Scheme
callers retain their existing interfaces. See the [block mapper measurements](BUFFER.md#block-mapping-for-upper-and-lower-case).
Capitalization, initials and dense Unicode expansions still require
scalar work, and dense expansions can require another metadata pass.

The regression suite checks sigma across leaf boundaries, CJK mixed
with Latin expansions, multiple narrowed views, sticky properties,
reentrant fontification and shared undo followed by redo. The Turkish
locale test accepts both `tr_TR.utf8` and `tr_TR.UTF-8`. See BUFFER.md
for the costs of scanning and publishing.

### JSON and protocol buffers

`json-parse-buffer` consumes bounded text runs at point, including in
the JSON-RPC reader used by Eglot. It stops at the accessible end, leaves
point unchanged on error and counts diagnostic positions from the start
of the parse. Unibyte transport buffers retain their UTF-8 byte offsets.
No Scheme framing or JSON argument changes are required.

`json-insert` now advances point before notifying after-change hooks,
as ordinary insertion does. Hooks that assumed point was the beginning
should use their `beg` argument. A hook moving point is no longer followed
by another point advance. On a current Unicode buffer the new root is
already available during the callback. JSON insertion and unibyte file
input no longer retract and recommit a temporary insertion.

### Redisplay without gap coordinates

Insertion, replacement and deletion record changed character ranges
before changing the document length. The same range feeds line reuse,
selective display and scrolling on Cocoa and terminals. A view whose
last display predates the shared baseline falls back to a full update.
Gap motion and allocation no longer affect these decisions. This also
covers raw bytes and buffers without a current Rope. Elisp and Scheme
callers need no changes. See BUFFER.md for pixel checks and timings.

### Bidirectional paragraph layout

The default paragraph rules read scalar-aligned runs directly. The
backward search reuses one reader across short lines. It inspects up
to 128 bytes in the current leaf before falling back to the newline
index for longer lines or a leaf boundary. Tracking character heads
keeps byte and character positions paired across supplementary text
and escaped bytes. A narrowed view stops at its own beginning.

The default start rule accepts spaces and tabs or a lone form feed.
The separator also accepts combinations of all three. Setting either
`bidi-paragraph-start-re` or `bidi-paragraph-separate-re` to a string
still selects the regexp engine for that rule. A reader never crosses
a custom match. `current-bidi-paragraph-direction` scans trailing
whitespace through the same runs without compiling a regexp.
Elisp and Scheme callers need no changes.

ARM64 macOS Terminal, median elapsed milliseconds for each batch over
five trials, compared with `de77c4836a3`. The benchmark disables the
long-scan cache and checks the direction after every query. These are
layout queries. Measuring visible scrolling still requires frame and
presentation timestamps on the target display.

| Text following Hebrew | Queries | Before | After |
| --- | ---: | ---: | ---: |
| 200 short lines | 1000 | 49.671 | 1.488 |
| 1 MiB spaces followed by LF | 10 | 51.927 | 4.003 |
| 1 MiB line feeds | 10 | 18.988 | 2.911 |

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/transaction-benchmark.el \
  -f core-benchmark-bidi-paragraphs
```

### Character substitution

`subst-char-in-region` uses a full current Rope root, including
through a narrowed indirect buffer. It finds the first match before
running modification hooks, repeats the search on the resulting text
and publishes the result before the after-change notification. An absent
character leaves the tick and root alone. Packages should compare
modification ticks for equality and avoid relying on an increment
per occurrence. The function still requires equal encoded byte widths.

`NOUNDO` now preserves a clean buffer even for multi-character ranges,
where the modification counter can advance by more than one.
When NOUNDO is nil, `buffer-access-fontify-functions` receives
each contiguous matching range before any replacement. Fontifiers
should process the entire half-open range and limit edits to
properties. A recursive text edit cancels the pending substitutions
and leaves the callback's own change intact. Use
`after-change-functions` to inspect the completed text.

Packages reading `buffer-undo-list` should accept long-form `apply`
records for both `subst-char-in-region` and `internal--undo-translation`.
Dense groups of short runs share an original Rope slice and an
expected result. Preserve the optional fifth argument to
`internal--undo-translation` when copying an entry. Use
`undo-make-selective-list` for regional undo. A conflicting unrecorded
edit stops replay of that entry before any of its text is replaced. See [the undo measurements](BUFFER.md#undo-for-contiguous-substitutions).
No Elisp signature or Scheme coordinate changes.

### Elisp deletion records

The car of a deletion record can now hold a detached Rope fragment.
This affects packages inspecting `buffer-undo-list`, including selective
undo. Keep the signed position and check the payload separately.

```elisp
(when (and (undo-text-p (car-safe entry)) (integerp (cdr entry)))
  (cons (abs (cdr entry)) (undo-text-length (car entry))))
```

Replace `stringp` on the payload with `undo-text-p`. For string operations
or serialization, use `(undo-text-string (car entry))` and treat the result
as read-only. CUA, ERC and rcirc use these helpers. Ordinary undo,
substring extraction and Scheme calls need no changes.

Large deletions from a multibyte buffer containing escaped bytes can
now return an opaque `undo-fragment`, even when the deleted range itself
is Unicode. The other payloads are strings and `snapshot-storage`.
Do not pass private undo fragments to Unicode snapshot APIs. Use
`undo-text-length` for positions and `undo-text-string` for explicit
copies. Rebuild the editor and dump together after the pseudovector
type change.

`delete-and-extract-region` still returns a string. Editing that string
or changing its text properties no longer changes the undo record.
Property values such as nested lists can still be shared. Copy them
before destructive updates. Code inspecting `buffer-undo-list` after
extraction should use the same helpers as for `delete-region`.

Each eligible deletion in a snapshot batch now yields a fragment,
including in a narrowed Unicode region with raw bytes outside it.
A single undo group can mix fragments and strings. Large styled or
fontified deletions also use fragments. To inspect a saved property,
call `(get-text-property offset key (undo-text-string (car entry)))`.
This creates a string for a shared fragment. Prefer `undo-text-length`
when only the length is needed. Buffer access fontifiers can set text
properties. A recursive edit of the target text invalidates the pending
deletion. Ordinary user snapshots and Scheme coordinates are unchanged.

The 32 KiB threshold counts bytes. For example, 8,192 copies of U+20000
qualify even though they occupy only 8,192 editor positions. Tests cover
both sides of this threshold, mixed Chinese, Japanese and Korean text,
marker movement in indirect views, narrowing, GC after source buffer
death, selective undo, rollback and redo. See BUFFER.md for timing and
memory measurements.

### Interior undo and redo

Large partial deletions can now share live index directories across
undo and redo. Matching requires the same position, fragment and
remaining text version, including any overridden leaf. Branches and
expired versions use ordinary insertion. Fresh revisions still invalidate
old proposals. Elisp undo helpers and Scheme offsets are unchanged.
See [interior deletion and restoration](BUFFER.md#interior-deletion-and-restoration)
for the benchmark, including the extra cost of first-time mixed cuts.

Small consecutive insertions can also reuse the index from before a
[typing group](BUFFER.md#typing-groups). The undo list supplies a grouping
hint. The immutable version proves contiguity and exact inverse bounds.
Weak links let consecutive inverses restore earlier live indexes.
Redo compares the inserted bytes with the candidate version before
reusing it. Collection of an intermediate version can require ordinary
page rebuilding again. No undo format or Scheme API change is needed.

### Whole-document restore

A full-range slice, replacement of the entire destination with another
complete document, and loading one detached fragment into an empty
buffer share the sealed directory of index pages. A fresh handle keeps
its own edit provenance and byte-copy statistics. Revision checks still
reject a proposal from before undo, even when the restored text shares
the same directory. Later edits create their own directories. The
source buffer and undo record may be collected independently.

Elisp and Scheme APIs are unchanged. Rebuild native components together.
The [restore benchmark](BUFFER.md#whole-document-restoration) isolates
the cost of retaining versions from the cost of filling the editor gap.

### Deferred writable text

The base buffer and its indirect views can release the entire writable
allocation, including a private mapping. Direct Unicode insertions,
deletions, replacements and decoded fragments publish the new Rope
without reserving space in a gap. Its indexes determine both buffer
lengths. A raw address request may still allocate and fill a complete
view on demand and can fail under memory pressure.

[Publishing a complete edit](BUFFER.md#publishing-a-complete-edit)
also drops the old split, including after a transposition or a change
of case. The diagnostic `internal--buffer-raw-layout` reports the full
end and zero spare bytes after these edits. Elisp callers should use `buffer-size`
for character counts, `position-bytes` for byte coordinates and change
hook arguments for edit lengths. Scheme offsets are unchanged. Buffer
access fontification that modifies text while preparing a deletion
invalidates the pending deletion. Keep these hooks property-only.

During a descending snapshot batch on a full root, intermediate versions
share the original prefix and the frozen result suffix. Change hooks
can inspect or retain each version, including after the buffer dies.
A retained intermediate can keep both input directories alive. Public
Elisp and Scheme coordinates and change notifications are unchanged.
See [intermediate snapshots](BUFFER.md#intermediate-transaction-snapshots)
for lookup costs, memory measurements and fallback paths.
The final effective edit publishes
the complete result before notifying readers, even when the plan
contains trailing no-ops. The transaction still uses the existing
change group for rollback. A hook requesting raw bytes may end deferral.

`char-before`, `char-after`, `preceding-char`, `following-char`, `bolp` and
`eolp` now read immutable runs when available. A supplementary Han
character still counts as one character and a combining kana mark
still has its own position. No Elisp or Scheme changes are needed.
Rebuild native code that includes `buffer.h`. Obtain text addresses
through the buffer accessors. Native callers should prefer scalar,
range or leaf readers. Direct access to `text->beg` can now encounter
NULL in a live buffer. Do not keep borrowed pointers across an edit.
The internal probe `internal--buffer-view-deferred-p` reports whether
a current Unicode root has no writable allocation, even for empty text.
Pass t to include private mixed storage in this check. This does not
grant access to that storage through Unicode snapshot APIs.
[File insertion](BUFFER.md#file-insertion-into-mixed-storage) uses the
same Elisp and Scheme interfaces as before.
Use `buffer-size` to check for content. A new runtime buffer on the
default backend starts with zero gap capacity. See
[empty runtime buffers](BUFFER.md#empty-runtime-buffers).

See [editor timings and remaining copies](BUFFER.md#deferred-writable-view).

### Swapping buffer text

`buffer-swap-text` now gives each receiving buffer a new snapshot handle
sharing the incoming full Rope. The handle carries the receiving owner
and the new character tick. A narrowed buffer keeps its full text and
moves its accessible range with the text. Old snapshots retain their
original owner, tick and contents. A raw or partially indexed incoming
buffer clears the receiving owner's cached root. A complete version
with escaped bytes stays private across a swap. Request a Unicode
snapshot of a clean restriction or decode the bytes before requesting
a full Unicode snapshot.

Elisp and Scheme edit APIs are unchanged. After a swap, take a fresh
snapshot and recompute edits against that version. Swapping back does
not revive an outstanding Chez request. Indirect buffers and bases
with live indirect buffers remain ineligible. See the
[swap benchmark](BUFFER.md#swapping-buffer-text).

### Transposition and live positions

`Transaction::transpose(a, b, c, d)` exchanges two ordered half-open
scalar ranges in one commit. The C++ writer and `transpose-regions`
use the same Rope operation and position transform. The C++ undo record
retains the previous root and inverse permutation. Editor undo now
records `(apply transpose-regions A B C D FIXED)`. The four one-based
character boundaries describe the inverse exchange in the resulting
buffer. Packages reading history should preserve this record intact.
Use `undo-make-selective-list` to adjust for intervening edits. Select
the entire exchange to undo it. A partial overlap stops traversal of
older entries. Live markers follow the text during undo and redo unless
FIXED is non-nil. The command signature and Scheme offsets are unchanged.
Before-change hooks may insert and remove temporary text. Preserve the
buffer length and the original contents of the indexed exchange range
when returning from the hook.

Access fontifiers run before the exchange marks the buffer modified.
A fontifier that needs to inspect the original text can still do so.
Limit changes to properties. A recursive text edit cancels the exchange
and retains its own undo history. A failure in the second range leaves
no undo record for the first range.

The editor now computes the gap's byte offset in the new root without
requesting the old byte array. The same publication
rule applies to exchanges, translations, substitutions, case conversions
and splices. A complete nonempty version replaces any writable
layout regardless of edit size. Native code must also reacquire raw
addresses after a full snapshot capture, even if the modification tick
stays unchanged. Elisp and Scheme calls are unchanged. See the
[release measurements](BUFFER.md#publishing-after-a-raw-read).

Keeping markers fixed also keeps point at a valid character boundary.
For example, after transposing the first two characters of `a中b` with
point at 2 and LEAVE-MARKERS enabled, point stays at 2 and its byte
position becomes 4. The next character is `a`. No Elisp or Scheme
signature changes are required.

### Tree-sitter input

A synchronous parse now reads a leaf at a time from the parser's
buffer. Switching the current buffer before requesting a reparse
could previously send the line scanner past the end of unrelated
text. The scanner now takes an explicit buffer. The JSON regression
covers narrowing across a newline, supplementary Han characters,
kana and Hangul, an edit, GC and a retained pre-edit snapshot.
Mixed storage also supplies leaves directly. Raw bytes keep their
internal representation and offsets during incremental parses.
A parser can still report syntax errors for malformed text.
Existing Elisp and Scheme callers need no changes.

### Background Tree-sitter parsing

The Unix CMake editor with Tree-sitter language ABI 15 headers or newer
can prepare the next tree on a C++23 worker. Rebuild the editor and
dump together, and recompile `lisp/treesit.el` if using bytecode.
The default value of `treesit-background-parse-minimum-size` is now
`auto`. Elisp that performs arithmetic on the option must check
`natnump` first. Scheme callers need no change. Set nil before mode
setup to disable automatic requests. To request work after commands
for any grammar, set a character threshold before enabling the mode.

```elisp
(setq treesit-background-parse-minimum-size 65536)
```

With an integer threshold, mode setup and a buffer-local post-command
hook request work for the primary parser. With `auto`, the interactive
pre-redisplay hook requests work only when the accessible text spans
1 MiB through `treesit-max-buffer-size` bytes and the primary grammar
is in `treesit--background-languages`. This avoids a worker per hidden
file during bulk mode setup. Batch jobs use on-demand parsing by default.
Explicit requests work independently of this option.
For explicit scheduling, `(treesit-parser-prefetch parser)` returns
`pending`, `ready` or nil. Pass t as the second argument to check for
existing work without starting a parse. An optional third argument
requests a distinct `busy` result while a cancelled job still occupies
the slot. Existing one- and two-argument callers still receive nil
in that case. Rebuild the editor and recompile `lisp/treesit.el`
together for the new automatic retry. Scheme APIs are unchanged.
No polling is necessary for normal syntax consumers. An ordinary node or changed-region request
adopts a ready match, computes affected ranges and calls notifiers
on the editor thread. If the worker has not finished, that request
cancels it and parses synchronously. Raw layouts and older runtimes
continue to use synchronous input.

Each Lisp parser owns at most one job. Before launch the editor shares
a native Rope handle, copies the previous syntax tree with
`ts_tree_copy` when available, and prepares a separate parser with the
same language and included ranges. The worker reads bounded spans,
including internal byte escapes, without touching a Lisp object.
The editor checks parser liveness, text revision and both visible
byte bounds before adoption. Edits, included-range changes, visible
range synchronization and parser deletion cancel obsolete work.
Worker completion publishes the tree with release/acquire ordering.
Finalization cancels and joins before destroying job storage.

Worker-enabled builds keep Tree-sitter's default libc allocator for
both foreground and background operations. Native allocation failure
can abort the process. External scanners must tolerate concurrent
independent parser instances. Cancellation is cooperative, so a long
scanner call can delay a GC join. A foreground request can repeat work
already in progress. There is no shared thread pool or per-language
scheduling policy yet. Measure concurrent visible buffers and daily
reuse before expanding the automatic language list.

For the comparison, run the current benchmark file with the Terminal
editor at `296052a3bba` and the worker build. Set `GRAMMARS` to the
directory containing the JSON grammar and `EMACS_TEST_JSON_GRAMMAR`
to the full path of its shared library for the native lifetime test.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch \
  --eval '(setq treesit-extra-load-path (list (getenv "GRAMMARS")))' \
  -l test/core/line-motion-benchmark.el --eval '(core-benchmark-parser-prefetch)'
ctest --test-dir out/elisp-terminal -R editor.treesit-worker --output-on-failure
```

On macOS arm64 with Tree-sitter 0.26.9, a 4 MiB quoted JSON string took
7.127 ms synchronously versus 0.013 ms to submit and consume a prepared
tree, medians of seven fresh parsers. The elapsed median increased from
7.127 to 7.580 ms including one-millisecond polling. The foreground
measure excludes polling and assumes the result is ready before demand.
This measures a chance to overlap useful work, with no demonstrated
reduction in end-to-end interactive latency.

#### Measuring parser work and reuse

After loading `cf-emacs-refactoring`, call
`(jank-profiler-treesit-session)` or open `M-x cf-emacs-jank-report`.
No Elisp or Scheme migration is required. The session reports all
recorded decisions since reset, including those evicted from the ring.

The synchronous phases `treesit-submit`, `treesit-sync` and
`treesit-dispose` cover launch, foreground parsing and job collection.
Their cumulative self time excludes notifier execution. Each submission
gets one terminal decision when observed with profiling enabled on the
main thread. The decision's duration starts at submission and includes
any time a ready result waited for a consumer.

| Detached event | Decision |
| --- | --- |
| `treesit-used` | The editor took the prepared tree. |
| `treesit-late` | Demand arrived before completion and triggered a synchronous parse. |
| `treesit-stale` | A revision, restriction or range change invalidated the request. |
| `treesit-failed` | Launch failed or the worker finished without a tree. |
| `treesit-abandoned` | The parser was deleted or finalized before use. |

The first cancellation consumes the outcome ticket. Collection joins
the worker and reports its actual parse interval as `treesit-worker`,
including partial work on cancellations. Workers read only the clock
and write timestamps in their own job. The editor publishes the detached
events with the submitting input ID and zero main-thread self time.
Reset invalidates older tickets. Worker counts can lag decisions until
collection. Disabling profiling before a decision, or retiring the job
outside the main thread, can leave a recorded submission unresolved.
Reuse is the percentage used among resolved submissions.

Run the first two probes on `00c856bff78` and this build with the same
benchmark source. Run the demand probe on the instrumented build.
Set `GRAMMARS` to the JSON grammar directory as above.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch \
  --eval '(setq treesit-extra-load-path (list (getenv "GRAMMARS")))' \
  -l test/core/line-motion-benchmark.el \
  -f core-benchmark-parser-recording -f core-benchmark-parser-prefetch
out/elisp-terminal/editor/src/emacs -Q --batch \
  --eval '(setq treesit-extra-load-path (list (getenv "GRAMMARS")))' \
  -l test/core/line-motion-benchmark.el -f core-benchmark-parser-demand
```

On macOS arm64, four batches per setting of 2,000 edits plus synchronous
parses took median 4.469/4.460 ms (recording off/on) before and
4.566/4.572 ms afterward. The separate seven-parse probe took median
0.014/0.015 ms of foreground time before/after, with elapsed medians
7.589/7.587 ms. These short trials cannot establish daily overhead.

The demand probe uses 20 fresh 4 MiB JSON parses per delay. In one run
immediate and 4 ms demand both produced 20 late results and 20 synchronous
parses, costing 147.409 and 141.232 ms of cumulative main-thread work.
With a 12 ms delay all 20 results were used and main-thread work totaled
0.328 ms. This synthetic delay predates display-driven scheduling.

#### Redisplay during a background parse

With `treesit-background-parse-minimum-size` set before major mode
setup, Tree-sitter modes can show a frame with incomplete highlighting.
The pre-redisplay hook checks the primary parser's current request.
While it is pending, a buffer-local flag suppresses on-demand JIT work
without marking text as fontified. Each waiting buffer owns one dormant
timer. The parser job atomically exchanges its borrowed notification
descriptor for a finished state when publishing its result. Registration
either sees completion immediately or arranges a byte on the shared
nonblocking thread wakeup pipe. The native thread holds no Lisp objects.

The main loop checks registered parsers after draining the pipe. It
follows a replacement job if necessary and transfers completed calls
from the main thread's GC roots to `pending_funcalls`. Only the main
loop arms timers. Buffer death and major mode changes cancel the wait.
A hidden buffer releases its hold without requesting display. Hosts
without a selectable pipe retain the 8 ms retry. Rebuild the editor,
dump and `treesit.elc` together. Public Elisp and Scheme calls are unchanged.

Run the command below with `-f core-benchmark-parser-notification` to
measure submission through JIT hold release. The batch driver services
events in 1 ms sleeps, then checks the adopted root. Each run covers 21
fresh buffers per size. With the rebuilt Terminal executable, load
byte-compiled `treesit.el` from 6fa67445b3c and this revision in ABBA
order before loading the benchmark. The two runs per version gave
these ranges in milliseconds.

| JSON | Polling P50 | Wakeup P50 | Polling P95 | Wakeup P95 |
| --- | --- | --- | --- | --- |
| 1 MiB | 8.130–8.136 | 1.747–1.966 | 8.144–8.248 | 1.960–2.119 |
| 4 MiB | 8.129–8.137 | 7.256–7.288 | 8.134–16.253 | 7.849–7.905 |
| 8 MiB | 16.267–16.278 | 14.818–15.342 | 16.289–16.312 | 15.484–15.828 |

All 252 results were adopted without synchronous parsing. Large inputs
still spend most of this time parsing. The measurement ends before
fontification, drawing and presentation.

The editor thread still applies changed ranges and runs notifiers.
Explicit fontification, syntax queries and indentation can still force
a synchronous parse. Lisp callers that need faces immediately should
call `font-lock-ensure` on the required range. No change is required
for modes that leave speculative parsing disabled.

Use the JSON grammar directory and editor from the demand probe above.
Run the same benchmark file against the old and rebuilt editor dumps.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch \
  --eval '(setq treesit-extra-load-path (list (getenv "GRAMMARS")))' \
  -l test/core/line-motion-benchmark.el -f core-benchmark-parser-redisplay
```

Across 20 fresh 4 MiB JSON buffers on macOS arm64, median time for
submission, the first pre-redisplay hook and one JIT request fell from
7.096 to 0.012 ms. All 20 late parses became worker hits. Median time
to the correct first constant face rose from 7.111 to 7.633 ms.
The batch probe retries display every millisecond and excludes layout,
drawing and presentation. The separate `core-treesit-display` ERT test
also runs interactively in Cocoa to verify that a timer restores
highlighting after the first frame without another edit. Actual
key-to-frame latency and the cost of temporary stale highlighting
still need measurement in daily editing.

#### Rapid edits during cancellation

A second command can invalidate the first parse while the worker is
still releasing its private parser and snapshot. The primary parser
records the latest requested text tick and retries submission from
the next command, display pass or existing fontification timer. There
is no queue of captured buffers. The old worker must finish before a
new worker starts. The retry captures current bounds and ranges. The
editor still checks the revision and visible bounds before adoption.
A hidden buffer stops polling and can resume on its next display.
An explicit syntax query can still demand a synchronous tree.

Use the JSON setup above and the same benchmark file on both builds,
with each editor's own `treesit.el` or matching bytecode.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch \
  --eval '(setq treesit-extra-load-path (list (getenv "GRAMMARS")))' \
  -l test/core/line-motion-benchmark.el \
  --eval '(core-benchmark-parser-redisplay t)'
```

Each run submits 20 fresh 4 MiB JSON strings and edits each before
the first display hook. The probe requests JIT fontification and
polls at 1 ms intervals. On macOS ARM64 two processes per build ran
in old/new/new/old order. Both builds discarded all 20 stale requests.

| Build | First hook and JIT median ms | Highlight ready median ms | Synchronous parses per run |
|---|---|---|---|
| f9be2d710f7 | 7.832, 8.287 | 7.846, 8.301 | 20 |
| Retry latest | 0.044, 0.044 | 10.117, 10.124 | 0 |

Each retry run adopted all 20 replacements. This trades later
highlighting for less foreground work. The probe excludes visible
presentation latency. Terminal and Cocoa tests use the grammar
directory from `EMACS_TEST_JSON_GRAMMAR` for both Lisp and native
checks. The display tests also pass in an interactive Cocoa window.

#### Interactive defaults and scanner coverage

The automatic list covers Bash, CSS, Elixir, HTML, JavaScript, JSDoc,
JSON and Python. To run the multi-language CTest, point
`EMACS_TEST_GRAMMAR_DIR` at a directory containing all eight
`libtree-sitter-LANGUAGE` libraries with the platform extension.
For the separate JSON lifetime and editor tests also export
`EMACS_TEST_JSON_GRAMMAR` with the JSON library's full path.

```sh
ctest --test-dir out/elisp-terminal -R 'editor.treesit|editor.newline' --output-on-failure
ctest --test-dir out/elisp-cocoa -R 'editor.treesit|editor.newline' --output-on-failure
```

Each grammar undergoes twelve incremental edits of a multi-leaf token
alternating ASCII and Han plus emoji. Four workers share a revision.
One is cancelled, while the other three must match a fresh foreground
parse in node symbols, field IDs, missing nodes, byte ranges and points.
All eight passed with the worker and Rope instrumented under ASan plus
UBSan and separately under TSan. The installed grammar libraries and
Tree-sitter runtime were prebuilt, so sanitizer visibility inside them
is limited. Other grammar revisions may behave differently.

For the interactive probe run an isolated Cocoa editor with the
grammar search path set, each build's own treesit.el and the same
`test/core/line-motion-benchmark.el`, then evaluate
`(core-benchmark-parser-auto)`. It edits the middle of a 4 MiB token,
calls the display hook and polls for the adopted tree. These macOS
ARM64 medians cover eleven new buffers per mode. No frame presentation
or glyph painting is timed.

| Mode | First hook acdafda3db5 ms | First hook auto ms | Tree ready auto ms |
|---|---|---|---|
| JSON | 8.014 | 0.029 | 8.209 |
| Python | 6.409 | 0.032 | 7.054 |
| JavaScript | 7.633 | 0.031 | 8.197 |

All 33 post-edit requests were adopted. In that build Python and
JavaScript also parsed synchronously at mode setup in every trial.
The workload stresses long tokens. Typical project files, external
scanner versions and simultaneous windows still need daily-use measurements.

#### Avoiding a parse during mode setup

JavaScript, TypeScript, TSX, CMake, Java and C# now check grammar
features by compiling a query eagerly. Use `treesit-query-valid-p`
for a boolean test or `treesit-query-compile` with a non-nil third
argument when a handler needs the query error. Capturing matches
requires parsing the open document and is unnecessary for these checks.

Python Tree-sitter setup uses the Python lexical syntax table in a
temporary buffer to guess indentation from the first 16384 characters.
The original syntax properties and parser are untouched. With a longer
preamble, set `python-indent-offset` in project settings or run
`M-x python-indent-guess-indent-offset` for a full search. Setting
`python-indent-guess-indent-offset` to nil still disables guessing.

With the grammar path above run the Terminal editor in batch mode
with `-Q -l test/core/line-motion-benchmark.el -f core-benchmark-parser-setup`.
Across 21 new buffers per mode with a 4 MiB token on macOS ARM64,
median Python setup fell from 8.919 to 1.967 ms and JavaScript from
11.190 to 4.104 ms relative to 61dbb0358bd. Synchronous parses fell
from 21 to zero per mode. No workers were submitted in batch. The
first explicit query still parses. Only Python and JavaScript were
exercised here with installed grammars. The other probes were byte-compiled.

### Local literal searches

`search-forward`, `search-backward` and literal patterns recognized
by the regexp dispatcher use the same read path as
`compare-buffer-substrings`. With a current Unicode root, the reader
borrows one complete leaf at a time. Other buffers use the physical
spans on either side of the gap. Forward and backward Boyer-Moore
search share one candidate check, including matches across leaves.

The scalar search now bounds the input by character count. A custom
case table can map a short input to a wider pattern. Such a match at
the search bound could previously fail. Elisp callers should use
`match-beginning` and `match-end` for the actual range. No Scheme
offset changes are required. Remote file search has its own implementation.

### Local regular expressions

The regexp engine uses the same reader for buffer input. It can scan
a current full Unicode root without moving the gap or flattening text.
The engine retains the root during syntax callbacks. String matches
continue to read the string. Captures, backtracking and POSIX longest
matches use offsets relative to the accessible text.

Case-insensitive backreferences now consume the actual input width
when a custom case table equates characters of different widths.
POSIX loop analysis stops at the end of the compiled pattern, fixing
an abort observed with a trailing repeated syntax class. No Elisp or
Scheme signature changes are needed. In-tree C callers now use
`re_search_buffer` and `re_match_input` in place of the two-span
`re_search_2` and `re_match_2` entry points. See BUFFER.md for costs.

### Reusing captures in replacement text

Buffer-mode `replace-match` now freezes the selected captures before
modification hooks run. The C++ core composes an immutable fragment
from those ranges and the literal runs between them. A hook may edit
the buffer or trigger GC without changing the already selected text.
Case adjustment still runs after insertion. The old path that moved
the gap to read captures and grew a temporary expansion is gone.

No Elisp or Chez signature changes are required. In unibyte buffers,
only an actual backslash introduces a directive. For example, the low
byte of the Hangul syllable 한 (U+D55C) is 0x5C. It no longer starts a
directive during conversion. Use a multibyte buffer to preserve the
syllable itself. String-mode replacements keep their existing behavior.

### Snapshot storage and transport

The CMake editor uses a persistent rope with a paged index for snapshots.
With an exact edit history, the editor tries a splice first. On macOS
and Linux, a full capture of at least 1 MiB can transfer a private
mapping to C++. A partial capture borrows the accessible range for
the duration of the call. See [mapping ownership](BUFFER.md#decoder-mapping-ownership).

Native callers of `emacs_rope_capture`, `emacs_rope_recapture` and
`emacs_rope_splice` pass one data pointer and byte count. Remove the
second pointer and count. Pass a single `emacs_utf8_chunk` to
`emacs_rope_storage_copy` and `emacs_rope_storage_decode_binary`.
Use `emacs_rope_from_chunks` for disjoint UTF-8 input. Rebuild native
clients against `src/core/snapshot.h` and relink the editor. Elisp and
Scheme calls are unchanged.

A root indexes immutable UTF-8 leaves by their
cumulative byte and character counts. Each leaf holds up to 32 KiB and
records its scalar and LF counts. New leaves are validated before publishing
the root. The page directory records the preceding LF count. Each leaf
shares a sparse index with its future versions. Every internal KiB boundary
has an eight-byte entry for byte, character, LF and UTF-16 offsets at
or immediately before that boundary, aligned to a complete scalar. A 32 KiB
leaf has 31 entries (248 bytes before allocation and ownership overhead).
The page directory also stores UTF-16 start offsets and page totals,
so a shared page can move when an earlier edit changes the unit count.

`TextStorage::line_statistics()` returns the number of lines, maximum
byte length and total bytes excluding LF. Each shared page contributes
its own summary when a new root is built. Elisp `buffer-line-statistics`
reads the root in constant time, including for `so-long`. Previously a
line split by the gap could cause the scanner to skip bytes of the next
line. Unindexed and unibyte buffers now carry the unfinished line across
runs using absolute byte positions. The mean is calculated by one division,
so the last floating-point digits may differ. `buffer-hash` still computes
the same raw SHA-1 over all runs. Elisp and Scheme calls are unchanged.
See [whole-buffer statistics](BUFFER.md#whole-buffer-statistics).

Line statistics, hashing, Base64, JSON and the libxml2 parsers also
read buffers containing escaped bytes directly. A byte outside the
selected range no longer forces a full writable copy. JSON still raises
`json-utf8-decode-error` on an escaped byte in a string. Decode the
input first if it represents text in another encoding. No Elisp or
Scheme API changes are required.

Base64 strings and regions share the codec. A region consumes the
current Rope or the two physical spans before invoking edit hooks.
A rejected conversion leaves the gap in place. Elisp and Scheme
signatures are unchanged. See [Base64 regions](BUFFER.md#base64-regions).

The libxml2 region parsers pull UTF-8 through the same text reader.
They preserve the gap position even when parsing a narrowed document.
Existing Elisp calls and DOM results are unchanged. See
[XML and HTML regions](BUFFER.md#xml-and-html-regions).

Ordinary multibyte buffers publish an empty root before the first
buffer-list callback. The startup buffer acquires its root after dump
restore. Inhibiting buffer hooks, including via `with-temp-buffer`,
now affects callbacks only. Temporary Unicode buffers also publish
their first edit immediately. Switching to unibyte mode can borrow a
complete Unicode root as a byte view. Returning to multibyte mode checks
for a reusable UTF-8 index before
remapping markers and overlays across all views. Previously held
snapshots stay readable.

Elisp and Chez callers keep the same coordinate and transaction APIs.
Use unibyte buffers for binary data. A sequence of small inserts in a
temporary buffer now builds intermediate versions, so prefer one
insertion of a prepared string when intermediate changes are unneeded.
Repeated appends within a tail block now reuse the sealed page directory.
Each snapshot keeps its own final leaf length, LF count and UTF-16
offsets. For example, an ideographic variation selector adds one scalar
and two UTF-16 units even when it adds no display columns. Consumers
should continue to use the coordinate system specified by each API.
See the [temporary buffer timings](BUFFER.md#temporary-buffers).

Binary insertions can now retire the previous private handle as soon
as the next version commits. Readers retaining the old version still
see its original bytes. Elisp and Scheme callers need no changes. See
[ownership and GC measurements](BUFFER.md#retiring-private-binary-versions-during-insertion).

For eligible `insert-file-contents` calls the reader now builds an
immutable version before reserving any writable text. A regular file
must be seekable, use resolved `utf-8` or `utf-8-with-signature`
with automatic or fixed line endings and no translation or post-read
conversion. A current full Unicode root qualifies at any size, including
the initial empty root. An empty multibyte buffer without a root still
qualifies at an estimated 1 MiB or more. The C reader accepts a size
hint to avoid retaining a whole block for a few bytes. Elisp inspecting
the old gap after file input should use `buffer-size` for text length.
Byte ranges can start at nonzero offsets. Invalid UTF-8 causes a rewind
to the original offset and normal decoding. REPLACE retains its
separate prefix and suffix matching. No Elisp or Chez API changes
are required. See [direct file input](BUFFER.md#direct-file-input).

Automatic coding probes can inspect and edit their temporary unibyte
view. The decoder therefore keeps staging those bytes and accounts for
early EOF and changes made by probes. On the default macOS and
Linux builds, a complete Unicode run of at least 1 MiB in an empty
multibyte buffer can transfer its unpinned private mapping to the Rope.
This also works when the probe invalidates the previous empty root.
Snapshots retain their bytes across edits, undo, growth and buffer death.

Native users of `emacs_rope_from_staging` should use `emacs_rope_from_utf8`
to keep ownership, or `emacs_rope_take_mapping` to transfer an exclusive
anonymous mapping on success. Both `emacs_rope_take_mapping`
and `emacs_rope_storage_take_mapping` now take `offset, bytes` after
the mapping size. Replace `0, offset, bytes` with `offset, bytes` and
`bytes, 0, 0` with `0, bytes`. Only pages intersecting that range stay
mapped on success. On failure the caller retains the entire mapping.
See [decoder ownership and benchmarks](BUFFER.md#decoder-mapping-ownership).

Ordinary synchronous saves now read from the same version as redisplay.
For UTF-8 with Unix line endings, a current full root can supply the
output bytes directly when no BOM, translation, selective display or
pre-write conversion is needed. Annotations split the write into
separate intervals. The encoder for other formats can cross a leaf or
gap boundary even in the middle of a translation key. Unibyte input
can also split a multibyte sequence at the gap. Neither case needs to
move the gap. No Elisp or Scheme migration is required. See BUFFER.md
for measurements and the distinction from asynchronous saves.

The encoding checks used before saving share a reader for strings
and buffer runs. They keep character positions separate from byte
offsets, so a supplementary Han character counts as one position.
The Elisp return values and indexing conventions are unchanged.
`check-coding-systems-region` and `unencodable-char-position` report
one-based positions in buffers and zero-based indices in strings.

On the default macOS and Linux builds, edits to nonempty text with a
full current root now invalidate the writable layout even for a single
insertion. Indexed edits publish a new version without growing the
raw allocation. The old
16 KiB reserve and the routines for shifting the allocation base and
restoring crossed ranges have been removed. Staged decoder input and
pinned raw readers still need real bytes. See the
[midpoint insertion comparison](BUFFER.md#distant-edits-with-a-live-rope).

Rebuild the editor and portable dump together. Elisp packages should
use buffer positions and avoid depending on raw storage capacity
after file input, growth or GC. Scheme coordinates are unchanged.
If a fontification hook changes the target text or restriction while
recording undo, even a string replacement now signals an error.
Keep these hooks limited to text properties and defer text changes
until the replacement has finished.

When a file needs staging, the editor reserves space before reading.
Subsequent raw growth preserves all staged input.

With REPLACE, `insert-file-contents` now compares text runs in both
directions. A backward scan previously re-read the same block and could
replace much of an unchanged suffix. The returned insertion count can
therefore be smaller and markers in that suffix keep their positions
relative to the text. Elisp callers needing the total accessible length
can use `(- (point-max) (point-min))` after the call. Scheme coordinates
are unchanged.

For a regular file with resolved `utf-8-unix` coding and a current full
Rope, the matching ranges are already valid Unicode. The editor validates
the changed middle directly into immutable leaves before any deletion.
It shares those leaves through the same insertion code as snapshot undo.
The prefix ends on a character boundary before the backward scan starts,
including when adjacent Han characters share three leading bytes. No
Elisp or Scheme call changes are required. Automatic detection still
pending at comparison time, malformed input, translation tables and
other conversions can require a full conversion buffer. See the
[reload benchmark](BUFFER.md#reloading-utf-8-into-shared-leaves).

For decoded reloads, `emacs_rope_reload_range` and
`emacs_rope_reload_utf16_range` take the end of the accessible range
and an estimate of the file bytes to read.
After a changed block it can resume sharing from a displaced suffix.
The C++ reader checks complete candidate blocks, scalar boundaries and
the retained leaves' escape flags. Only the read limit and actual EOF
bound the input. A stale estimate affects sharing only. Existing
`emacs_rope_reload`, `emacs_rope_reload_utf16`, Elisp and Scheme callers
need no changes. See the displaced suffix measurements for
[UTF-8](BUFFER.md#sharing-a-displaced-utf-8-suffix) and
[UTF-16](BUFFER.md#sharing-a-displaced-utf-16-suffix).

On little-endian ARM64 with NEON, the UTF-16 stream decoder checks
groups of 16 code units after a refill. It writes ASCII groups or
uniform three-byte UTF-8 groups directly to the current leaf. A group
containing a surrogate, mixed widths or too little output space uses
the scalar decoder. Both paths support either file byte order. Other
targets retain the scalar decoder. No Elisp or Scheme migration is
required. See [UTF-16 decoding measurements](BUFFER.md#batched-utf-16-input).

GC can discard a large layout using the full Rope. For unindexed or
binary buffers it can trim spare tail capacity without moving a suffix.
Compaction takes the owner explicitly and never changes the current
buffer. Native readers use `text_reader` or `buffer_copy_bytes`.
The functions `move_buffer_split`, `make_gap` and `make_gap_1` are gone. On macOS and Linux,
raw views reaching 1 MiB switch to anonymous mappings. Their allocation
size follows shared text across buffer swaps and is cleared in the dump.
Rebuild the editor and its dump together. Elisp code should compute
text lengths from buffer positions and treat raw capacity as transient
even when the modification tick stays constant. Scheme snapshot
coordinates and transaction APIs are unchanged. See [the compaction
benchmark](BUFFER.md#reclaiming-space-after-deletion) for the GC cost
and the memory still retained by older versions.

Line lookup binary searches the page directory, skips whole leaves by
count and searches the sparse index. Only the boundary spans need scalar
scans, at most 1027 bytes each. A line spanning many pages requires copying
its bytes only when text is requested. No index references escape to Lisp.

In a local Release terminal build, 262144 copies of a 64-byte row (😀,
中, 56 ASCII letters and LF) produced a 16 MiB snapshot. Across three
fresh processes, the median time to copy the last nonempty line 1000 times
was 1.00 ms and the reverse lookup of its start took 0.55 ms per 1000.
Ten uncached captures took 114 ms with GC deferred. The initial page-only
implementation took 22.4 ms for 1000 line reads in one local run. These
are repeated lookups on one input, not random-access latency guarantees.

With `(cf-emacs-capability-p 'shared-snapshot)`, each base buffer owns
one GC-traced reference to its last published root. Matching text ownership, character tick,
accessible start, character count and byte count allow immediate reuse.
Both direct callers and `cf-emacs-buffer-snapshot` now rely on
`internal--buffer-snapshot` to select the enclosing version, including
when an indirect view requests a snapshot with no baseline argument.
After narrowing, `internal--snapshot-restrict` checks that the cached
root belongs to the same base and tick and covers the requested region.
It calls the same rope slice operation as C++ TextStorage. The slice
retains the original leaf bytes, including both partial edges. Its
sparse indexes describe only accessible characters. Lisp snapshots
keep the originating view for user-facing operations. Killing that view
prevents pending edits, even when the underlying text remains live.

Reading a view leaves the wider root and its edit history in place.
A narrowed snapshot retains the leaves it uses. The base retains the
published root across GC even if no Lisp client holds a snapshot. A
clone does not copy that reference. The next publication replaces it,
and killing the base clears it. Portable dumps omit this runtime state.
An untracked rewrite or an edit without a current complete root
can leave a stale baseline resident until the next capture. Line motion checks the character tick, multibyte
mode, origin and both lengths before using the shared LF index.
String extraction uses the same check, including when recording a
deletion for undo. Text properties still come from editor intervals.
The public substring functions retain their existing signatures and
one-based buffer positions. No Scheme offset conversion changes.

When a current whole-buffer root exists, keyboard and string insertion,
buffer insertion, deletion and same-encoding string replacement publish
a successor before after-change hooks. A later save can use that root.
Old snapshots held by extensions remain immutable and fail the current
tick check. The public Elisp and Scheme edit protocols are unchanged.
Without an enclosing current version, capture can still replay recorded
changes.

With indexed text, `insert-buffer-substring` retains the
source range directly, including when the source is an indirect view
or the destination itself. A before-change hook can alter the source.
The editor now resolves byte positions after that hook and signals an
error if the source died or the requested characters no longer exist.
Hooks that edit the source should leave the selected range valid.
The Elisp signature and Scheme protocol are unchanged.

`insert-buffer-substring` and `replace-region-contents` can copy byte
escapes between private Rope versions. Binary sources expand high bytes
into escaped characters in bounded blocks. Overlapping insertions now
preserve each character's original properties, including through an
indirect buffer. Remove any workaround that reapplies those properties.
Elisp and Scheme signatures are unchanged. Pinned or unindexed targets
may still need writable storage. See [mixed copies](BUFFER.md#copying-mixed-text-between-buffers).

When a destination lacks a full root, insertion and region replacement
read the selected source leaves directly. A unibyte destination still
receives only the low eight bits of each character, including zero for
`𠀀`. For lossless UTF-8, insert the result of
`(encode-coding-string text 'utf-8-unix)` into the unibyte buffer.
Binary Rope targets now share eligible ASCII selections and convert
other input directly into leaves. Elisp and Scheme callers keep the
same byte semantics. See the [raw destination](BUFFER.md#copying-into-a-buffer-without-a-root)
and [binary Rope measurements](BUFFER.md#copying-characters-into-binary-rope-buffers).

`replace-buffer-contents` and `replace-region-contents` can now compare
live Unicode and escaped-byte versions directly. They skip equal
prefixes and suffixes before allocating the diff workspace, including
when either input is unibyte or lacks an index. A unibyte 255 matches
an escaped byte 255. Decode Latin-1 first to match Unicode ÿ. If a timed
comparison expires, a vector source now contributes only its specified
range. Pass the buffer itself to request all accessible text. See
[diff timings and memory](BUFFER.md#comparing-and-replacing-live-ranges).
Each changed range publishes a new root before after-change hooks.
The source gap stays put when reading a different buffer. Replacement
can signal an error if the source dies, its range becomes invalid or
text changes during undo preparation.
Keep fontification hooks from changing either buffer's text during
that step. Existing Elisp positions and Scheme offsets still apply.

A before-change hook that edits either compared buffer or hides part
of the compared range now aborts the diff before the first edit.
Defer those changes to an after-change hook, or restart the comparison
with fresh bounds after the hook finishes. A hook may still update
properties. Indirect sources now retain the compared source text while
applying multiple changes. No Scheme signature changed.

A narrowed transaction selects the current full root when available.
It checks every range against the view before translating offsets to the
full root. Buffer writes and hooks stay inside the original restriction.
Without a matching whole-buffer root it builds the accessible version.
Public offsets and undo grouping are unchanged. The real Chez suite
compares a narrowed whitespace edit with the same Elisp batch, verifies
the whole published text and one-step undo, and rejects an intervening
edit. Rebuild the service libraries together after the private snapshot
record layout change. No public Elisp or Scheme migration is needed.

A save can reuse the published root directly. If preparation adds a
final newline, the next capture can replay that extra change. In six
iterations on a 16 MiB ASCII buffer, each inserting one three-byte
character through a batch in the middle 8 MiB, the next full capture
previously copied about 8 MiB per iteration. It now reuses the batch
result without copying any additional leaves. Building that result
copied 16,388 to 32,771 bytes per iteration in the macOS terminal build.

In a macOS terminal build, a 16 MiB ASCII buffer was captured once.
Each of six iterations captured the middle 8 MiB, widened, inserted one
three-byte character and captured the whole buffer again with GC deferred.
The full capture copied 8,388,611 to 8,421,379 bytes before this change
and 16,388 to 32,771 bytes after it. This measures new leaf payloads,
excluding directory allocation, hooks and disk I/O.

Changed versions can share leaves even when an insertion shifts the suffix.
Each root owns a directory of pages with up to 32 leaves per page. Byte
and character offsets within a page are relative to its start. When
an edit shifts a whole page, its new directory entry carries the offset
change. Roots share the page and its leaves. Partial pages and pages
with fewer than eight leaves are repacked during an update to limit
fragmentation. Capture still runs on the editor thread.

For captures larger than 32 KiB, the shared buffer text can keep up to
64 recent edits for fallback capture. Publishing a live successor resets
the log immediately. The insertion, replacement and deletion paths record
the byte position and both lengths alongside the character tick, even
with modification hooks inhibited. An equal-length `replace-match` can
change the text and character count, so it also gets a record.
Consecutive edits touching either end of the last replacement coalesce.
This covers typing, backspace, forward deletion and adjacent matches in
either direction. Indirect buffers share the history. It stores no text
and keeps no roots alive. Closing the base buffer releases it.

When ordinary inserts, deletes and `replace_range` calls account for
every character tick and the accessible start is unchanged,
`emacs_rope_splice` maps surviving source ranges through the changes
in chronological order.
Each edit uses the coordinates in effect at that step. This handles
distant changes, edits inside inserted text and deletions that cross
earlier changes. The builder locates each surviving range by binary
search, shares its whole interior leaves without reading their bytes
and validates UTF-8 at the seams and in all new text. It checks the
byte deltas and resulting character count. The directory is rebuilt
for each version. Mapping can take quadratic time in the number of
recorded edits, bounded by the 64-entry history.

A narrowed region can use the same path. The shared history must match
the previous view's start and byte length. Every edit must fit the
accessible range as it evolves, and the final length must match the
current restriction. A different start, an out-of-range edit, a gap
in the tick history, an untracked rewrite or an unclassified edit
selects full verification. The records then only predict where
interior leaves moved. Every reused leaf must match the actual bytes.
If the history overflows, capture still checks aligned leaves and the
two ends. It rebuilds unmatched regions.

The opaque `snapshot-storage` object traces the source buffer and owns one
native root. Capture charges the new text and estimated index bytes to
the GC threshold. Sweeping the handle releases the root. Earlier readers
keep their content even after the source is killed. Calling
`cf-emacs-snapshot-text` flattens the rope into a fresh mutable string.
Rebuild the executable and dump together after changing the handle layout.

The same core plans edits from right to left with `emacs_plan_edit`.
It checks range order, Unicode scalar counts and intermediate character
limits before the first mutation. Insertions at the same offset retain
their input order. The C adapter freezes the replacement strings and
vectors. The editor still enforces the byte limit at insertion.
Builds without the core use the Elisp range and text validator.

For Elisp and Chez snapshot batches, `emacs_rope_edit` reads the frozen
edits in ascending source order. Its cursor decodes partial leaves once,
skips large deletions using the character index, retains whole interior
leaves and packs adjacent fragments together. The original root remains
readable. The result also shares complete index pages where possible.

The builder emits a shared `emacs_rope_delta` for each replacement.
The internal C interface to `emacs_rope_edit` now takes an optional
array of these records in place of the old `size_t` output array.
Recompile native callers and read `.offset` for the candidate byte
position. The record also carries original character and byte bounds
and replacement lengths. It contains no borrowed text. The native
transaction holds that candidate across GC and applies its spans to the
destination in descending source order. A hook can change the original list,
vectors or strings without changing the candidate. Tick and restriction
checks guard the hooks. Publication checks the character and byte counts
and installs the exact root used as the source. The previous post-edit
leaf comparison and the Lisp loop translating narrowed batches are gone.
The atomic change group still rolls back failed edits. Undo replays
the existing Lisp records. Its ordinary insertions and deletions also
update a current complete root. Raw writers are confined to the
[private layout boundary](BUFFER.md#raw-address-boundary).
`core-snapshot-mixed-batches` checks 8,000 mixed edits against a separate
flat-string implementation.

Run `ctest --test-dir out/elisp-terminal -R '^editor[.]snapshot'` to include
all three snapshot groups. `editor.snapshot-edits` runs substitution,
transposition and undo cases. `editor.snapshot-io` selects file, decode
and encode tests. `editor.snapshot` runs the complement from the same
file. Each group retains its 20-second deadline under ASan.

`core.snapshot` tests every gap position of a mixed-width string and
invalid sequences. `editor.snapshot` moves the actual buffer gap, exercises
process input across GC and checks cancellation and broken pipes. The
asynchronous writer uses the existing descriptor loop. The process holds
the snapshot handle in a GC-scanned slot and tracks partial writes by byte
offset. Each dispatch writes at most one leaf or 64 KiB of a plain string.
Cleanup removes the callback before closing the descriptor. Batch mode
protects the writer from SIGPIPE without changing the process-wide
signal disposition.

## Dynamic roots

The thread collector passes mark_objects to visit_specpdl_roots. This
enumerates actual Lisp_Object slots for dynamic bindings, unwind records,
saved excursions, backtraces, module environments and sort scratch space.
The visitor borrows a contiguous range for one call. A zero-length range
is legal. Do not allocate Lisp objects, run Lisp, retain the address or
unwind in a visitor. A single field is a range of length one. Adjacent
fields or values in separate structs do not form a C array.

Internal C users of record_unwind_protect_ptr_mark should switch to
record_unwind_protect_ptr_roots. The callback now accepts an extra
gc_slot_visitor argument. Call it with the slot address and count instead
of calling mark_object on a copy. Cleanup still uses the original unwind
stack, including on signal and throw. Public module ABI is unchanged.

CTest exercises sort callbacks during GC, nested module calls holding
1,537 strings per environment, and a throw through the module boundary.
These tests check liveness with the current collector. They do not prove
that relocation is safe. Native C stacks remain conservatively scanned.
Bytecode frames use [explicit ranges](#segmented-bytecode-stacks-and-precise-roots). Static roots include read-only and synthesized
values. Interior pointers, overlapping root ranges, global module
references and heap edges need separate treatment before relocation.

### Heap edges and write barriers

The nonmoving collector reads cons pairs, symbol fields and tagged
vector prefixes through typed views. Redirected symbol bindings and
weak tables retain their specialized traversal. Strong tables track an
exclusive upper bound on occupied slots. Inserting a key raises the
bound even when reusing a high free slot. Marking trims trailing holes
and still visits interior holes. Clearing resets the bound and thawing a
compact dump restores it from the count. Rebuild the editor and its dump
together because the internal hash table layout changed. Existing Elisp
and Scheme code needs no changes.

Use the setters in lisp.h for mutations. A bulk store with no safepoint
can call gc_note_write once on its owner after the last write. In-place
vector sorting borrows a raw array across callbacks, so it publishes the
owner at each root visit and on normal or exceptional unwind. Allocation
initialization before publication needs no notification.

The optional process-wide verifier records a baseline at installation.
After weak closure and before sweep, it retires dead owners, compares
surviving slots and establishes the next baseline. Its C storage roots
neither owners nor old targets. It takes up to 1,024 inputs and shares
65,536 snapshot words among distinct owners. Hash snapshots include the
whole backing array independently of the optimized mark bound.

```elisp
(let ((p (cons nil nil)) (v (vector nil)))
  (unwind-protect
      (progn
        (gc-barrier-watch (vector p v))
        (setcar p v)
        (aset v 0 p)
        (garbage-collect)
        (list (gc-barrier-stats) (eq (aref v 0) p)))
    (gc-barrier-watch nil)))
```

Expect two dirty and changed owners with zero misses and overflow.
A miss means a changed owner received no notification. A second write
to a dirty owner or a change undone before GC can escape detection.
Overflow counts owners without a baseline. Records, overlay plists,
char-table top-level slots, variable aliases and buffer-local binding
slots are also supported. An old watch now survives a switch to an
alias or local binding. Forwarded symbols retire. Weak tables cannot
be watched. For changes inside a plist or a value cell, watch the
cons itself. The audit is off by default. The production cons write
barrier runs independently during incremental marking. CTest
`editor.gc-barrier` covers bytecode, callbacks, throws, cycles, growth, free-list reuse and
weak lifetimes.

To compare sparse and full tables with the same 1,024 live cycles, run

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/gc-benchmark.el \
  --eval '(core-benchmark-gc-hash 100)'
```

Local terminal builds before (c4538cfc5fb) and after, audit disabled.
Each cell gives the median of three process percentiles in milliseconds
after five warmups per capacity. Process order was ABBAAB.

| Table capacity | Mark P50 before / after | Pause P95 before / after |
|---:|---:|---:|
| 1,024 | 2.737 / 2.585 | 2.992 / 2.750 |
| 1,048,576 | 3.465 / 2.683 | 3.758 / 2.895 |

This isolates unused trailing capacity. Scattered high entries can
still require a long scan. These numbers do not predict interactive
latency or the cost of enabling the verifier.

### Incremental collection

Interactive sessions enable incremental tracing by default. Batch
sessions retain synchronous automatic collections. No Elisp or Scheme
migration is required. Use `(setq gc-incremental-enabled nil)` to
select synchronous automatic GC. An active cycle finishes at the next
eligible safepoint after disabling automatic incremental tracing.
`garbage-collect` always finishes synchronously unless GC is inhibited.

The collector is nonmoving and runs under the interpreter lock. It
returns to Lisp between mark slices. The first slice samples up to
256 units of the youngest live bytecode frames. It borrows slots only
during the visitor call. Subsequent work follows cons edges, static
roots and bindings in the current obarray. The obarray cursor looks
up the bucket array again after every yield. A rehash can change what
the cursor sees. The final pause visits all roots again, including the
native stacks, parked threads and all live VM frames.

Conses and immutable floats use their actual out-of-line GC marks
throughout the cycle. The collector marks a pair when it queues it.
A write to a marked pair remembers the owner for a rescan of both
current fields. Explicit recycling of a queued cell waits for sweep.
Edges to other heap types are copied into a separate work array.
No vector or string header is marked while Lisp can run. Old targets
that lose their last reference during a cycle may survive until the
next collection. This can delay weak entry removal and finalizers.

The final pause traces deferred values, unfinished pairs and changed
owners. Ordinary marking skips pairs already processed. It then closes
the remaining graph, processes weak tables and finalizers, and sweeps.
One cycle increments `gcs-done` and runs the post-GC hook once.
`gc-elapsed` includes the slices. There is no hard time bound on the
final pause. The collector does not run concurrently on another core.

The incremental phase uses `gc-mark-step-budget` (1 to 65,536 work
units per slice). Automatic cycles advance at interpreter safepoints
and recheck input and timers between idle slices. They finish early
under memory pressure, after 256 slices or when allocation exceeds
the threshold by more than 8 MiB. Limits are checked at safepoints.
The reusable workspace reserves about 6 MiB on 64-bit builds on first
use. If allocation fails, collection runs synchronously. At most
524,288 pairs and 262,144 deferred edges fit. Approaching either
limit triggers early closure. Overflow of the 4,096-entry write log
triggers a rescan of every marked pair. Builds with native compilation
always use this conservative rescan because existing compiled code
can write cons fields directly.

Use `XSETCAR` and `XSETCDR` for published pairs in C. Raw initialization
is safe before publication. Never save an operand slot, hash storage,
glyph pointer or text interval across a slice. A forced collection
must close the active queue before any storage can be reused.

```elisp
(let ((gc-cons-threshold most-positive-fixnum)
      (gc-mark-step-budget 4096))
  (unwind-protect
      (progn
        (while (gc-incremental-step)
          ;; Ordinary Lisp runs here between slices.
          (ignore (buffer-size)))
        (gc-incremental-stats))
    (when (plist-get (gc-incremental-stats) :active)
      (garbage-collect))))
```

The manual step API shares one cycle across threads. Allocation
pressure or an explicit collection can finish a manual cycle. The
stats report the active or last incremental cycle. `:marked` and
`:scanned` count pairs, `:floats` counts float marks, `:revisited`
counts closure visits and `:limited` and `:rescan` expose fallbacks.
`M-x cf-emacs-jank-report` separates main-thread `gc-slice` samples
from `gc-pause` (the synchronous finish). `gc-mark-stats` describes
the internal work of final marking.

CTest `editor.gc-incremental` covers automatic bytecode scheduling,
VM unwind, cross-thread stores, quit, forced completion, obarray
replacement, weak references and all three workspace limits.

Compare pause cost and total traced time on a globally rooted
300,000-pair chain with one mutation per collection. Run from the
repository root with no other builds or tests running.

```sh
for mode in nil t t nil nil t; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/gc-benchmark.el \
    --eval "(core-benchmark-gc-incremental 50 $mode 300000)"
done
```

Local terminal results in ms, median of three processes per mode after
five warmups per process. This exercises the manual step API with the
default budget and disabled audit. Total time sums GC slice and final
pause samples, excluding Lisp work between them.

| Mode | Final pause P95 | Slice P95 | Mean total per cycle |
|---|---:|---:|---:|
| Synchronous | 3.383 | — | 3.196 |
| Incremental | 2.282 | 0.117 | 4.267 |

The shorter final pause costs additional total collector time on this
workload. Results depend on how much of the reachable graph consists
of pairs. A vector-heavy heap, frequent writes or reaching the queue
limits can erase the gain. These timings do not measure input latency.

### Budgeted mark steps

The nonmoving collector drains an explicit stack in steps. A nested
object scan enqueues more work instead of recursively draining the
stack. Each outer root visit still completes synchronously. This keeps
borrowed root ranges valid and preserves the fixed point for weak
tables. The step budget carries across short root visits.

```elisp
(let ((gc-mark-step-budget 31))
  (garbage-collect)
  (gc-mark-stats))
```

The default budget is 16,384 work units. Values below one select one
unit. A work unit covers a scanned slot, a direct list or symbol hop,
a native tree node, a glyph or a trailing hash key check. Scalar and
duplicate runs stop at the boundary. Only bit-identical values share a
mark because distinct positioned symbols can compare equal in Lisp.
Char-tables use tagged ranges that skip native subtable metadata. Text
intervals, overlays and glyph runs use native continuation entries.
The mark stack may grow during a push. Copy the current entry before
enqueuing its children.

The last completed mark reports its effective `:budget`, total `:work`,
full and partial `:steps`, boundaries with pending work (`:resumes`)
and maximum pending entries (`:peak-stack`). No clock reads occur in
the inner loop. Cache enumeration, the weak-table pass and sweep still
have unbounded work outside individual steps. Lisp stays paused while
this final mark stack holds borrowed ranges. The incremental phase
uses a separate queue of stable objects.

The GC tests exercise a 20,000-level string property graph, distinct
positioned symbols, large trailing holes, overlay trees, callbacks
that throw, signal or quit, and budgets as small as one. To stress
the VM and heap tests together, run

```sh
out/elisp-terminal/editor/src/emacs -Q --batch --eval '(setq gc-mark-step-budget 1)' \
  -l test/core/vm-roots-tests.el -l test/core/gc-barrier-tests.el \
  -f ert-run-tests-batch-and-exit
```

The local terminal comparison with abf6ce88e29 used the default
budget and disabled write audit. Run `(core-benchmark-gc 100)` from
test/core/gc-benchmark.el. The table shows medians of three process
percentiles in milliseconds, in ABBAAB order with five warmups.

| Extra slots | Mark P50 before / after | Pause P95 before / after |
|---:|---:|---:|
| 0 | 2.740 / 2.549 | 3.000 / 2.767 |
| 1,000,000 | 4.034 / 3.763 | 4.315 / 4.259 |

The million-slot pause P95 ranges overlap (4.176–4.904 and
3.997–4.557 ms). This run does not establish a tail latency improvement.

### Segmented bytecode stacks and precise roots

Each interpreter thread starts with no bytecode storage. The first
activation allocates at least 2,048 words. A frame always fits within
one segment, so growing the stack preserves addresses held in backtraces,
handlers and callbacks. Returning or unwinding releases nested segments
and oversized initial segments. An idle thread retains at most one
ordinary segment (16,408 allocated bytes on this arm64 build). The
previous allocation requested 4 MiB for each thread. These numbers
describe allocator requests. Physical page residency can differ.

The logical overflow budget still counts 512 Ki words, including the
original four-word charge per frame and bottom sentinel. Check the
depth before computing addresses. One segment can have unused space
and the new frame metadata takes six words on arm64. Total storage
can therefore exceed the logical budget. Signal and throw run cleanup
with the old frames in place before restoring the target activation.

Both dispatch loops publish the initialized operand range at each
`CASE` entry. Keep a new instruction in this category unless it cannot
collect, signal, call Lisp or release the interpreter lock. `LEAF` skips
publication. Branches publish at the loop poll before GC and QUIT.
The entry boundary protects outgoing argument arrays even when the
instruction has already decremented the execution stack pointer.
`visit_bytecode_roots` presents the function and operand slots separately
to the same range visitor used for dynamic bindings. No unused bytecode
capacity is conservatively scanned. Raw C stack and register roots,
interior pointers and overlapping backtrace ranges still preclude moving
objects safely.

After `(garbage-collect)`, evaluate `(gc-thread-root-stats)` for the
last collection across interpreter threads. The plist reports visits
rather than unique objects. `:vm-live-slots` excludes function objects,
which are counted by `:vm-frames`. `:vm-capacity` excludes headers.
`:c-stack-bytes` measures the main native stack span of each thread.
Neither individual object addresses nor values are recorded.
Rebuild editors and dumps together. Existing Elisp, bytecode files,
module ABI and Scheme scripts need no changes.

`editor.vm-roots` covers parked threads, rest arguments, reentry,
condition handlers, throws, GC during cleanup and loop polls, weak
references and recovery from logical overflow. With 128 temporary
weak keys passed to a call, the previous interpreter kept 128 alive
after the call and two collections. The new one retained zero in the
same Terminal probe. The test allows incidental native stack references.

Run the same benchmark file with the editor at `0400b8fa48f` and the
new editor. Each process warms each stack shape with five collections,
then records 80 pauses. The table gives medians of three process
percentiles per version in ABBAAB order on macOS arm64.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/gc-benchmark.el \
  --eval '(core-benchmark-gc-vm 80)'
```

| Slots per recursive frame | Thread mark P50 ms | Thread mark P95 ms | GC pause P50 ms | GC pause P95 ms |
| ---: | ---: | ---: | ---: | ---: |
| 16 | 0.027 → 0.011 | 0.035 → 0.014 | 2.803 → 2.773 | 3.042 → 2.880 |
| 4,096 | 1.049 → 0.013 | 1.095 → 0.017 | 3.935 → 2.757 | 4.219 → 2.864 |

Both shapes had 114 frames and 581 initialized operand slots. The
sparse case declared 454,706 slots across all frames. It deliberately
exaggerates unused space. A five-million-iteration arithmetic loop
took 18.329 → 18.176 ms (median of seven warmed runs per process).
These samples do not establish a general dispatch speedup or a change
in everyday editing latency.

### Borrowed C roots

Save SPECPDL_INDEX, initialize each slot, then use record_gc_roots with
its address and count. Return via unbind_to before the slots leave scope.
Signal and throw use the existing unwind machinery. Unlike
record_unwind_protect_array this entry never frees the storage.
Never leave a borrowed entry for SAFE_FREE to pop. Register before
USE_SAFE_ALLOCA or unbind it before SAFE_FREE.

kill-buffer registers its target and indirect-buffer iteration state
and reacquires raw buffers after callbacks. Query callbacks that already
killed the buffer now stop further modification checks. A rejected query
still returns nil. No changes to hook signatures or user configuration.

Window restoration and minibuffer transfers also register tagged
references. Window restoration reloads the saved vector when
record-window-buffer returns. Tests force both GC and a nonlocal
exit during that callback. Other raw pointers in redisplay still need
review before a moving collector can be enabled.

Frame switching and minibuffer resizing reacquire pointers after Lisp
calls. Menu code abandons a popup if a hook deletes its frame. Cocoa
detaches the tooltip timer before calling cancel-timer so a recursive
hide cannot cancel it twice. TLS setup reacquires the process after
nsm-verify-connection before checking the descriptor or running its
sentinel. No hook or process callback signatures have changed.

## Optional Clang audit

The plugin needs a matching Clang executable, LLVM and clang-cpp shared
libraries, headers and CMake packages. Tested with LLVM 21 on macOS.

```sh
cmake --preset elisp-terminal -DEMACS_GC_AUDIT=ON -DEMACS_AUDIT_STRICT=ON \
  -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/llvm@21
cmake --build --preset elisp-terminal
cmake --build --preset elisp-terminal --target audit-editor
ctest --preset elisp-terminal
```

Set EMACS_AUDIT_FILES to a semicolon-separated list of .c or .m files
relative to src. The target uses configured editor flags for syntax
checking. By default it covers every configured editor C and Objective-C
source. Use the audit-editor-OBJC target to scan just Cocoa. The plugin
checks C functions and Objective-C methods, including category methods.
It does not treat Objective-C message sends as safepoints. The scan
excludes gnulib and helper programs.
Strict mode promotes only GC diagnostics to errors. Unrelated compiler
warnings stay visible. To reset a cached list use
`cmake --preset elisp-terminal -UEMACS_AUDIT_FILES`.
It does not modify source files. Disable EMACS_GC_AUDIT for ordinary
builds without LLVM development packages.

The checker follows local pointers obtained by direct XBUFFER, XSTRING,
XCONS, XVECTOR, XWINDOW, XPROCESS and XFRAME calls, including simple assignment aliases.
It joins paths at branches and iterates loops to a fixed point. After a
listed potential safepoint it reports arrow, subscript and unary star
uses until reassignment. See tools/gc-audit/audit.cpp for the direct
call list. The analysis does not model arbitrary casts, macro-expanded
pointer arithmetic, indirect calls, escaped aliases, implicit GC in
callees or the rooting of the source Lisp value. A clean run only
covers the recognized patterns. Review findings before changing code.

## C++ handle prototype

src/core/handles.hpp gives each execution context an explicit
`emacs::gc::HandleScope<Value>`. Stack-local `Rooted<Value>` objects register
intrusively and must unwind in reverse order. Pass the root by reference
and call get again after a safepoint. The visitor receives writable ranges
and must be noexcept. The owner must be stopped during a visit.

The core.handles test copies live leaf cells twice, preserves aliases,
checks null slots and isolates two contexts. It also throws through a
nested C++ call to verify cleanup. This is a standalone prototype.
Never let a legacy longjmp bypass a C++ destructor. Integration requires
trapping nonlocal exits inside the C boundary and returning an explicit
result before unwinding C++ frames. There is no binary assumption that
Lisp_Object has the same representation as a native pointer.

## Extension migration

Rebuild both editors, dumps and `lisp/composite.elc` together for
[prepared glyph strings](#reusing-prepared-glyph-strings).
`auto-compose-chars` and `compose-gstring-for-terminal` are now built-in
functions with their existing signatures. Keep calling or advising the
public names. Use `functionp` instead of assuming their definitions
are byte-code objects. For a custom dispatcher, set the buffer-local
`auto-composition-function` to a six-argument function. Scheme bindings
are unchanged.

Indexed multibyte buffers reject lone surrogates and extended Emacs
characters outside Unicode except raw byte escapes. `characterp` alone
does not guarantee insertability. Decode valid UTF-16 pairs together.
For arbitrary octets use a unibyte buffer or insert
`(decode-coding-string bytes 'no-conversion)`. Keep private identifiers
as integers or escaped Lisp literals such as `"\x110000"`. Use `prin1`
to serialize those strings, since literal insertion can fail.
The internal `utf-8-emacs` string codec still handles extended codes.
Use Unicode text for public snapshots and Chez edits. The Scheme wire
format and character offsets are unchanged.

Remove bindings to `indian-2-column-to-ucs-region` and references to
its private conversion tables. Convert old two-column Emacs data to
Unicode with the old editor before upgrading. For actual ISCII
Devanagari bytes use `(decode-coding-string bytes 'devanagari)` and
`(encode-coding-string text 'devanagari)`. Rebuild each preset so
changes to `ldefs-boot.el` refresh the generated autoloads and dump.


The public module ABI and existing hook signatures are unchanged.
Rebuild the editor, portable dump and bundled Lisp together after the
buffer layout change. Private `cf-emacs--snapshot-cache` and the private
snapshot parent field are gone. Use `cf-emacs-buffer-snapshot` and
`cf-emacs-snapshot-text` to read the accessible range. Scheme callers
keep the same protocol. The private `internal--snapshot-after-edits`
primitive has been removed. Extensions should submit the original
snapshot and ascending edit vector to `cf-emacs-apply-edits` before
modifying text. Applying edits first would invalidate the snapshot.
Rebuild the editor with its preloaded Lisp to pick up the change to
`primitive-undo`. Undoing a deletion now restores markers in sibling
views of the same text. A hook that detaches a marker or moves it to
another buffer during reinsertion keeps that change. Remove any manual
compensation for missed cross-view restoration. Scheme calls are unchanged.

Marker creation, insertion affinity, detachment and undo keep their
Elisp interfaces. Scheme snapshot offsets are unchanged. C++ callers
can query zero-based UTF-8 offsets with `Marker::byte_position()`.
Keep live handles on the writer thread, including final release.
Pass immutable snapshots to readers. Rebuild the editor and portable
dump together because markers now contain native links in both
directions. See [live positions](BUFFER.md#live-positions).

Check Elisp code that uses markers as input streams. Passing a detached
marker to `read` now signals an error before accessing its buffer.
If a detached marker means there is nothing to read, guard the call.

```elisp
(when (marker-buffer m)
  (read m))
```

If the intended input is the current buffer, attach the marker first
with `(set-marker m (point-min) (current-buffer))`. An attached marker
at the end of input still signals `end-of-file`.

The internal C function
`find_newline1` is now `find_newline_uncached` and requires a positive count.

On kqueue hosts, treat the result of `kqueue-add-watch` as an opaque
integer. Save it for `kqueue-valid-p` and `kqueue-rm-watch` and compare
it with the first element of callback events. It no longer equals the
OS file descriptor. Removing a watch permanently invalidates that ID.
Users of `file-notify-add-watch` need no changes.

## Desktop toolbars

Desktop graphical frames start without a toolbar. Set `(tool-bar-mode 1)`
in the init file to show it globally, or specify `(tool-bar-lines . 1)`
for an individual frame. Android retains its touch toolbar. Terminal
display and the separate window tool bar are unchanged. X resources
can explicitly enable the toolbar with `toolBar: on`.

A tool bar menu item can supply a literal `:ns-symbol` name. On macOS
11 and later AppKit looks it up with the label or caption as the
accessibility description. Keep the ordinary image for missing
symbols, older systems and other backends. Existing third-party icons
remain unchanged unless the item opts in.

```elisp
(tool-bar-add-item "search" #'isearch-forward 'my-search
                   :label "Search" :ns-symbol "magnifyingglass")
```

The shared command map still supplies ordinary files to Windows and
non-GTK X11. GTK and PGTK try the theme's symbolic names first, then
regular theme names and legacy names before using a file. Rebuild the
editor, Lisp bytecode and dump together for the Cocoa item layout.
Cocoa tests check default visibility, native symbols, accessible names,
fallback images and per-frame toggles. Other desktop backends and Android
still need native visual checks. No Scheme interface has changed.

## Cocoa toolbar

The native identifier combines the visible slot with the image source
(system symbol or ordinary image). Two commands may share a label and
icon. The command tag separately indexes the frame's published vector,
which can also contain separators and entries without a usable image.
Each rebuild refreshes the tag, enabled state, image, label and tooltip.
AppKit inserts and removes items through the public toolbar methods.
The presenter releases retired items after reconciliation. The click
handler ignores detached, disabled and out-of-range items.

On `5033125732c` the Cocoa GUI suite aborted during the new duplicate
button case. Run `cmake --build out/elisp-cocoa --target check-cocoa-gui` to
exercise two identical buttons through SF Symbols and file images.
The test switches the enabled command, changes help and dispatches
the native action. It checks both the toolbar prefix and the command
key received by Elisp. This covers action routing without physical
mouse input. Manual checks of overflow menus and GNUstep remain.
No Elisp or Scheme migration is required for duplicate items.

`(ns-toggle-toolbar frame)` now toggles only that frame, even when
`tool-bar-mode` is disabled. Omit the argument for the selected frame.
If your init previously relied on the global side effect, call
`(tool-bar-mode 1)` or `(tool-bar-mode -1)` explicitly instead.

Full-height and maximized windows keep their outer bounds when the
toolbar changes. To keep ordinary windows fixed as well, include
`tool-bar-lines` in the list `frame-inhibit-implied-resize`, or set
that option to t to inhibit all implicit resizes. The text area then
absorbs the toolbar's height. The default still allows ordinary windows
to grow to accommodate the toolbar.

### Toolbar allocation during scroll

Updating the window start also requests a mode-line update. The
toolbar can contain dynamic keymap properties and keyboard shortcuts,
so it must still be evaluated. Sampling allocations in C during
mixed-script scrolling identified temporary lists in image lookup
and a copy of the published toolbar vector on each rebuild.

Image lookup and eviction now combine the property hashes in order,
skipping the same three mutable animation properties. A bucket hit
still requires an equal specification and the original scale and
face checks. The Cocoa image test edits animation properties in place,
flushes via an equal copy and reloads. For 2000 warm image-size
queries (median of seven, same script on b98c18a69e9 and the hash
change), conses fell from 18024 to 6024 including the loop and size
pairs, and time from 0.875 to 0.641 ms.

Each synchronous toolbar build owns its item slots, count and output.
The unwind stack roots the pending item, output and list of active
maps across Lisp evaluation. A frame lends its cleared work vector to
one build at a time. A changed result is published under blocked input.
Only an unpublished result can be cleared and returned as scratch space.
This avoids modifying a vector still in use by a native toolkit.
Rebuild the editor and dump together for the new frame layout.
Elisp menu properties and Scheme APIs are unchanged. The Cocoa test
alternates visible and hidden items and forces GC while evaluating
the enable property.

Using the flat-reader atlas scroll driver, run b98c18a69e9 and this
build in AB BA AB BA order. With the default toolbar visible in the
frame configuration, medians over four 120-step trials were as follows.
Memory counters include the driver. The trial starts after an explicit
collection and counts automatic collections only.

| Hz | Conses | Vector slots | Collections | Main P50 / P95 / P99 (ms) |
|---|---|---|---|---|
| 60 before | 55836 | 72476 | 2 | 1.116 / 1.619 / 12.335 |
| 60 after | 46306.5 | 46648 | 1 | 1.060 / 1.454 / 2.183 |
| 120 before | 55688.5 | 72292 | 2 | 0.871 / 1.386 / 8.744 |
| 120 after | 46158.5 | 46464 | 1 | 0.967 / 1.409 / 2.424 |

The vector slot decrease corresponds closely to removing one
216-element copy per update. P99 improved at both rates in this run.
At 120 Hz the median and P95 rose slightly. GC timing can shift between
an explicit redisplay and event handling. Windows were occluded, so
visible frame pacing and interactive key-to-display latency remain
unverified. No frame offers were outstanding and no compatibility
views were materialized. Key binding lookup and help text assembly
still allocate on rebuild.

## Cocoa window zoom

The zoom button cycles from a normal frame to full height, maximized
and back to the original rectangle. A frame already near full height
can skip the first step. Explicit `fullscreen` requests for `fullwidth`,
`fullheight`, `maximized` or nil use the same saved rectangle. Native
full screen (`fullboth`) is separate.

Zoom uses the current screen's AppKit visible frame. This respects even
small reserved areas along the edges, including space for a hidden Dock.
Emacs still accounts for an explicitly auto-hidden menu bar. No init
changes are needed. The GUI suite compares native window coordinates
with the screen's visible frame and verifies restoration by both routes.

## Cocoa appearance

After loading `cf-emacs-refactoring`, check
`(cf-emacs-capability-p 'cocoa-appearance)`. The application follows
macOS. Cocoa initializes `toolkit-theme` when opening the display and
queues changes for the normal Emacs event loop. The hook runs after the
variable changes. A frame with `ns-appearance` set to `dark` or `light`
keeps its override. Query `(ns-effective-appearance frame)` to include
the override, or set the parameter to nil to resume following the app.

No configuration change is required. Emacs leaves custom themes alone.
For example, to report the initial appearance and future changes in a
graphical session, use the existing cross-platform hook.

```elisp
(defun my-report-appearance (appearance)
  (message "Native appearance is %s" appearance))
(add-hook 'toolkit-theme-set-functions #'my-report-appearance)
(when toolkit-theme (my-report-appearance toolkit-theme))
```

The isolated GUI test changes only the test application's appearance.
It checks hook delivery and frame overrides without editing macOS settings.

## Cocoa text ranges

After loading `cf-emacs-refactoring`, check
`(cf-emacs-capability-p 'cocoa-text-ranges)` on the selected frame.
`(ns-text-input-range)` returns zero-based (location . length) in UTF-16
units from the accessible start. Continue using ordinary character positions
for Elisp editing and Chez proposals. A supplementary character takes two
units in Cocoa and one character in the editor.

`(ns-accessibility-text)` returns the accessible text for the frame's
selected window, even when another buffer is current. Use
`(ns-accessibility-text nil t)` for just the selection. Both reads skip
the gap and respect narrowing. The GUI tests cover both selection directions,
combining characters, emoji, detached marks and a gap within the selection.

The Cocoa view exposes a read-only AX text area for the selected window.
Both the AppKit protocol and named attributes report committed text, its
UTF-16 length, selected text and ranges, and the insertion point's line.
These queries use the narrowed document even during input composition.
Password prompts and buffers with `inhibit--record-char` expose empty text,
zero length, no selection and no line information through this interface.

AX string queries require exact UTF-16 boundaries. A range splitting a
surrogate pair or extending past the accessible end returns nil. Line
numbers start at zero. Each logical line includes its terminating LF,
and a trailing LF creates an empty final line. An index at the accessible
end identifies the last line. Display wrapping does not create new lines.
Line lookup uses the editor's byte-based LF index through
`scan_buffer_lines`. The fallback reads bounded spans from the requested
buffer. AppKit no longer needs to know the gap position or convert
byte bounds to character positions before each scan.

Run `cmake --build --preset elisp-cocoa --target check-cocoa-gui` with the
same probe against each editor. On ARM64 macOS the median of five
batches of 4,096 AX line-to-range and index-to-line pairs dropped from
14.791 ms at `c1f0a2573d0` to 11.237 ms. The narrowed fixture contains
32,768 lines of `文𠀀` followed by LF. Each pair checks the full line
and an index inside a surrogate pair while another buffer is current.
The test also checks the last empty line and deferred storage. The
short selection test covers both the indexed and raw fallback paths.

The Cocoa test module checks the protocol and named attributes in the
AppKit event loop. External VoiceOver navigation, notifications and
on-screen bounds for arbitrary ranges remain unverified. Existing Elisp
and Chez code can keep using character positions.

Check `(cf-emacs-capability-p 'cocoa-input-context)` before calling
`(ns-text-input-substring location length)`. This queries the same virtual
text as Cocoa input methods. Marked text replaces the active selection in
the query without changing buffer contents. Results have the form
`(actual-location actual-length text)`, with both numbers in UTF-16 units.
The range expands to include complete surrogate pairs and clips at the
accessible end. Empty or out-of-range requests return nil. For example,
requesting `(ns-text-input-substring 1 1)` in a buffer starting with
an emoji such as 😀 returns `(0 2 "😀")`.

Input context excludes minibuffers. Normal minibuffer prompts remain
readable through accessibility. Both text interfaces suppress password
input and buffers that inhibit input recording. For a sensitive custom
prompt, set `(setq-local text-conversion-style 'password)` in its buffer.
This also suppresses explicit Cocoa range edits. It does not conceal
text on screen or disable ordinary key events.

Composition tracks the selection inside marked text. The candidate window
anchor uses the physical cursor row height and returns the insertion
position as a zero-length range. With module support, `check-cocoa-gui`
loads a test-only Objective-C module that exercises the AppKit input
protocol during the event loop. It checks composition, surrogate boundaries,
caret geometry, explicit replacements and unmarking. Actual candidate
panels with a live input source still need visual verification.

### Trackpad scrolling

Interactive sessions starting in Cocoa enable
`pixel-scroll-precision-mode` before site and user initialization.
The mode is global in that session. It disables wheel coalescing and
sets the default `make-cursor-line-fully-visible` to nil. AppKit supplies
momentum. Keep Lisp kinetic scrolling disabled to avoid a second
animation. Opening a later GUI frame from a terminal or daemon does
not enable this mode automatically. Other initial backends and batch
jobs keep their defaults. CMake builds pixel-scroll.el on the service
load path to prevent stale local bytecode from overriding it.

To restore line scrolling put `(pixel-scroll-precision-mode -1)`
in init.el. Use an explicit 1 to opt in from a daemon. An unconditional
argument-free mode call in an existing configuration can be removed.
Code customizing the vertical wheel bindings should check the mode map.
No Scheme API changes are required.

Run `cmake --build out/elisp-cocoa --target check-cocoa-gui` and
`MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal`.
The probe sends four half-pixel finger samples and four half-pixel
momentum samples with separate end phases through an EmacsView.
At c59d7b77d3f the first gesture produced zero wheel events and no
movement. With precision enabled it produces four events and a
four-pixel displacement. The graphical test invokes the active binding,
checks an anchor in mixed Unicode text after each gesture, crosses a
line and reverses to the original viewport. A separate test checks
that a zero or one pixel text area cannot loop on a nonpositive step.
These synthetic tests do not establish physical trackpad latency.

Cocoa keeps the two fractional axes in each EmacsView. A new gesture,
cancellation, discrete wheel input or a change of scale, line height or
precision mode clears the previous remainder. Lifting a finger preserves
the remainder for the following momentum phase. With
`ns-use-mwheel-momentum` nil, the first momentum sample emits one
`touch-end` instead. Cocoa then suppresses the remaining momentum samples.

With `mwheel-coalesce-scroll-events` enabled, reaching one line exactly
emits an event. Set `ns-mwheel-line-height` to a positive integer up to
INT_MAX or use nil for the default line height. In
`pixel-scroll-precision-mode`, scaling by `ns-scroll-event-delta-factor`
happens before whole pixels are extracted. Both modes send only the
dominant axis and retain its fractional remainder. A tie favors vertical
motion. Discrete wheel clicks still use the frame's cell dimensions.

Elisp wheel handlers can keep reading the line count in `(nth 3 event)`
and the signed pixel pair in `(nth 4 event)`. A line event reports only
the distance consumed by complete lines, scaled by the delta factor.
Do not count events as device samples or add a second fractional
accumulator. Pixel events may have a zero line count. Chez scripts are
unaffected.

The C++23 core test checks independent views, signed distance conservation,
mode changes and gesture boundaries. The graphical suite sends synthetic
samples through a real Cocoa view and checks events with `read-event`.
Physical trackpad feel and momentum at buffer limits remain unverified.

### CJK charset queries

`find-charset-region` and `find-charset-string` now apply a supplied
translation table to every multibyte character, including ASCII.
Previously an ASCII span on one side of the gap could bypass translation.
For example, mapping `a` to `漢` in `a字` no longer reports a spurious
`ascii` charset. Elisp callers that want the original charsets should
omit the optional table. Unibyte queries still report only `ascii` and
`eight-bit`. No Scheme interface changes are required. See
[Buffer architecture](BUFFER.md#charset-queries) for measurements.

### CJK display defaults

The editor preloads `kinsoku` and enables `word-wrap-by-category`.
With `word-wrap` active (for example in `visual-line-mode`), a Han
character can end a visual line without a space. The display engine
prefers to keep closing punctuation on the preceding line and opening
punctuation with the next character. These are break preferences. Very
narrow windows can still force a break. This change does not enable
visual wrapping in buffers that previously truncated lines.

To restore the previous wrapping policy in Elisp, use
`(setq word-wrap-by-category nil)`. Category rules can also affect
ASCII punctuation on wrapped lines. No Scheme API changes are needed.

The width table treats combining kana voicing marks (U+3099–U+309A),
ideographic tone marks (U+302A–U+302D) and U+16FE4 as zero additional
columns. U+309B and U+309C remain spacing marks. The Chinese, Japanese
and Korean width tables preserve zero-width entries when applying
locale overrides, including combining accents in Latin text. This
does not change the choice of wide or narrow ambiguous spacing symbols.
For example, `が` and `か\u3099` both occupy two columns, while the
latter still contains two scalars. Width is independent of the byte
and UTF-16 offsets described below. Glyph availability depends on
installed fonts and terminal rendering.

Column and indentation scans now read the same published text as
search. The composition iterator keeps byte and character positions
when it looks behind or retries a rule. It acquires a fresh run after
a Lisp callback. A column scan pins its input version while a shaping
callback can publish another root and trigger GC.

On graphical frames, `compute-motion` can still take geometry and a
display table from a window showing another buffer. It skips automatic
font shaping in that case because the character offsets belong to the
current buffer. Pass a window displaying that buffer for font-specific
shaping. No Elisp or Chez signature changes are required.

Run `ctest --preset elisp-terminal -R editor.cjk` for locale and category
checks. An interactive Emacs session can load `test/core/cjk-tests.el`
and run `M-x ert RET core-cjk-visual-breaks RET` to check actual screen
lines. The Cocoa GUI suite includes this check.

### UTF-16 buffer positions

Cocoa and Eglot share the same conversion routines. Both terminal and
graphical builds provide these primitives. After loading
`cf-emacs-refactoring`, test for `(cf-emacs-capability-p 'buffer-utf16)`.

- `(buffer-utf16-offset position &optional start)` counts code units
  between two accessible character positions. Start defaults to point-min.
- `(buffer-utf16-position offset &optional start limit)` returns a character
  position or nil for a split surrogate pair or an out-of-range offset.
  Limit defaults to point-max. Neither operation moves point.
- For example, in a buffer containing only `a😺中`, offset 2 splits the
  emoji and offset 3 maps to position 3. Raw bytes and characters above
  U+10FFFF each occupy one unit.

No init changes are needed. Eglot still advances past a split pair and
clips excessive columns to line end. Its UTF-16 path now requires this
fork's primitives. The editor presets now rebuild Eglot bytecode.
Chez snapshot edits still use character positions.

With a current complete root, these primitives use the Rope's UTF-16
index. This works across narrowed and indirect views. A supplementary
Han character such as 𠀀 takes two UTF-16 units and one scalar. A
combining mark or variation selector keeps its own scalar position.
Cocoa can read input context and accessibility text from the selected
buffer's root even when a filter has made a different buffer current.

Without a complete root, the first lookup can scan the whole multibyte
prefix. The fallback shares a cached prefix across indirect buffers, keyed by
the accessible start. It leaves 128 characters near the query uncached
so nearby backspaces can reuse the count. Earlier edits and changes to
multibyte mode invalidate it. Distant jumps can require another scan.

To reproduce the warm Cocoa measurement, evaluate in an empty, visible
scratch buffer with the Cocoa editor built by CMake. This measures
repeated reads at one location, excluding the initial scan.

```elisp
(require 'benchmark)
(insert (apply #'concat (make-list 250000 "中😺ae")))
(let ((end (car (ns-text-input-range))))
  (benchmark-run 20 (ns-text-input-substring (- end 10) 10)))
```

### Cocoa replacement events

No init change is required. Use `(cf-emacs-capability-p 'cocoa-replacement)`
to check the native backend and special-event binding. If your init
replaces `special-event-map`, preserve the `[ns-text-edit]` binding to
`ns-text-edit`. An explicit replacement is a single edit, so extensions
that need to see every text change should use `after-change-functions`.
Plain typing without a replacement target continues through key bindings.

The native callback maps UTF-16 ranges to editor character positions.
The preview is a window-specific overlay. The commit replaces the original
span as one undo step when undo is enabled. A partial replacement inside
marked text keeps the rest of that text. A range disjoint from an active
composition, a write that splits a surrogate pair or a write outside the
accessible bounds is rejected. Unlike substring queries, writes never clip.
Queued events are discarded if the selected window, displayed buffer,
character modification tick or narrowing no longer matches the target.

## Command latency and optional Chez scripts

No init file changes are required. Completed commands taking at least
50 ms appear in `(command-jank-samples)` as up to 64 newest-first
`(command . milliseconds)` pairs. Pass t to read and clear. Set
`command-jank-threshold` to zero to disable. Times include pre/post hooks,
nested commands and waits for user input. They exclude the next redisplay.
A slow sample alone does not establish a rendering stall.

After loading `cf-emacs-refactoring`, use `M-x cf-emacs-jank-report`
and refresh with `g`. The Pre and Post columns measure command hooks.
Body includes dispatch and bookkeeping. GCs counts collections across
all phases, which can overlap those timings. For programmatic access,
`(command-jank-samples nil t)` returns vectors of the form
`[command total pre body post gcs]` without clearing the history.

### Continuous latency events (CMake editor)

The legacy slow-command report needs no migration. The independent
`jank-profiler-enabled` switch defaults to t. Disable it with
`(setq jank-profiler-enabled nil)`. It does not change the 64-command
report. No automatic export, command names, key values, buffer data,
paths or arguments enter the new ring.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'jank-profiler)
  (jank-profiler-reset))
;; Edit normally, then evaluate these separately.
(jank-profiler-summary)
(jank-profiler-session)
(jank-profiler-input-summary)
(jank-profiler-display-summary)
(jank-profiler-frame)
(jank-profiler-events)
(jank-profiler-export)                  ; NDJSON string
;; (jank-profiler-export "/tmp/my-trace.ndjson") ; explicit write
```

The main thread owns 4096 completed events and 128 open spans. New
completions replace the oldest. Above the nesting limit time stays
with the innermost tracked ancestor. Each vector contains
`[ID PARENT INPUT KIND START TOTAL SELF FRAME]`. Times use monotonic
nanoseconds. SELF excludes direct children even if they have rolled
out of the ring. Missing links can also indicate an unfinished parent.
Reset invalidates open spans and queued Metal callbacks. The C++ core
holds numeric values only. Lisp calls close via specpdl on normal and
nonlocal exits. No C++ frame stays live across Lisp execution.

Use `M-x cf-emacs-jank-report` during normal editing. The session
section ranks up to ten phases by cumulative main-thread self time.
It reports inclusive duration percentiles and peak for those phases,
plus cumulative threshold counts for any phase reaching 8 ms. A wait
can include idle time. High cumulative time alone does not establish
that a phase delayed typing. Detached frame and RPC measurements
contribute no main-thread self time.

`(jank-profiler-session)` returns a fresh plist. Its `:by-kind` alist
includes every observed event kind. For example, inspect command stalls
after a long session with the following expression.

```elisp
(require 'cf-emacs-refactoring)
(alist-get 'command (plist-get (jank-profiler-session) :by-kind))
```

For a breakdown of whole-buffer copies, run `M-x cf-emacs-jank-report`
or inspect the session directly.

```elisp
(plist-get (alist-get 'rope-materialize
                      (plist-get (jank-profiler-session) :by-kind))
           :copies)
```

Each entry gives `(REASON COUNT TOTAL-BYTES LARGEST-BYTES)`. A copy
includes the full document even under narrowing. Spare capacity, empty
allocations, reuse of an existing view and range reads are excluded.
Only recorded copies contribute. No text, buffer names or paths are
stored. The eight-slot event format and Scheme API are unchanged.
Rebuild the editor and recompile `cf-emacs-refactoring.el` together.
Private callers matching `internal--jank-session` vectors must accept
a fourth field for the copy list. Public callers can ignore `:copies`.

The session lasts from startup or `jank-profiler-reset` to the next
reset or process exit. Only enabled periods contribute. Counts, peaks,
main-thread self totals and the six inclusive thresholds are exact for
completed events. `:completed` equals `:retained` plus `:evicted`. The latter
counts overwritten details still represented in the totals. `:depth-drops`
counts attempts to open scopes beyond the nesting limit. `:peak-id` and
`:peak-input` identify the first maximum even after its details expire.
The event reader, cursor and NDJSON export still cover retained details.
No history file, background timer or per-event allocation is required
by the accumulator. Elisp and Scheme consumers can keep their current
interfaces.

The C++ recorder adds one fixed histogram per kind. Durations below
32 ns have exact bins. Each succeeding power of two has 16 subdivisions,
for 976 unsigned 64-bit counters plus 14 summary fields per kind.
Readout scans the bins once, reporting the high end of each nearest-rank
bin capped at the observed maximum. `:p50-upper`, `:p95-upper` and
`:p99-upper` are in milliseconds with less than 6.25% relative error
for positive durations. Zero stays exact. For exact retained percentiles
use `jank-profiler-summary`.

Elisp can read the additional `:ge8330us` and `:ge16670us` counts from
each session row. For a nonempty row, nearest-rank P95 is strictly
below the corresponding target if the count at or above it is at most
`(floor count 20)`. This works even when the histogram bucket straddles
the target. The cutoffs use the stated decimal budgets. A missing
phase has no evidence for either target. Rebuild the bundled Elisp
along with the editor because the private session vector grew.

Terminal on ARM64 macOS, median paired overhead across three fresh
processes for each workload. Use the same commands on both revisions.

```sh
for i in 1 2 3; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/jank-bench.el
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/jank-rpc-bench.el
done
```

| Workload | 01fd7c57b48 | With session totals | New range |
| --- | ---: | ---: | ---: |
| Keyboard macro, 20 pairs of 20,000 commands | 0.258% | 0.703% | −0.604 to 1.105% |
| In-memory RPC, 21 pairs of 10,000 requests | 1.46% | 2.07% | 1.82 to 2.29% |

Both workloads show noise and the RPC result remains above target.
The tests use synthetic traffic. A representative editing session
is still needed to measure daily overhead and prioritize actual stalls.

For continuous in-process monitoring, use `(jank-profiler-read)` to get
`[NEXT LOST EVENTS]`. Keep NEXT per reader and pass it to the next call
as `(jank-profiler-read next)`. The cursor counts completions. An event
ID for a synchronous span is assigned at entry, so filtering by ID
can miss a parent that finishes later. LOST counts unread completions evicted by wrap or reset.
Start a fresh cursor after restarting Emacs. No background polling or
disk output is enabled by this interface. Existing Elisp and Scheme
readers need no changes.

Run `core-benchmark-profiler-read` from
`test/core/transaction-benchmark.el` with a full ring. For 100 batches
of 20 service spans, the ARM64 macOS Terminal median over five trials
went from 7.338 ms with full reads at `b900dec9a3b` to 0.354 ms with
a cursor. Both include recording and converting the selected spans
to Lisp values. This measures polling cost separately from idle overhead.

Frequent readers can reuse a caller-owned flat vector. Allocate
`(make-vector (* 4096 8) nil)` once per reader and call
`(jank-profiler-read-into cursor storage)` with a nil cursor initially.
The result is `[NEXT LOST COUNT]`. Event i occupies slots 8i through
8i+7 in the same field order as the list reader. An optional offset
in events lets callers append to a larger vector. The primitive checks
capacity before writing. It leaves unused slots intact, so inspect
only COUNT records and copy any data needed beyond the next overwrite.
Existing Elisp and Scheme readers need no migration.

Run `core-benchmark-profiler-storage` from the same benchmark file.
For 25 reads of the same 4096 completions, alternating reader order
across ten trials, Terminal median elapsed time fell from 1.199 to
0.305 ms. Counters for conses and vector slots including the measurement
itself fell from 102477 and 819277 to 77 and 77. Storage was preallocated.
The original list reader still took 0.347 ms per 100 incremental reads.

The scroll driver reads every six steps and processes both formats
after timing. It runs GC once before each trial and leaves automatic
collection enabled. Run the atlas command with that driver on ba0b0e2c0f2
and this build in AB BA AB BA order. Median vector slots during 120
requests fell from 106844 to 72384 at 60 Hz and 102632 to 72200 at
120 Hz. Both readers still saw two collections per trial. Occluded
main-thread P95 went from 1.853 to 1.931 ms and 1.524 to 1.598 ms
respectively. This only establishes lower reader allocation. Investigate
the remaining redisplay allocations and repeat visible presentation tests.

Summary reports nearest-rank P50/P95/P99 in milliseconds and cumulative
counts at 8, 16, 33 and 100 ms. INPUT is the latest dequeued key or a
synthetic sequence dispatch. It can include unrelated work, especially
during idle time and recursive commands. Metal captures INPUT and FRAME
by value when offered, including coalesced updates. The render queue
only reads clocks. The main queue publishes queue delay, drawable
acquisition, encoding, commit, GPU execution, display and callback
spans. Each `metal-offer` starts a frame. A replaced pending frame
records `metal-coalesced`. A presentation handler with zero host time
records `metal-skipped`. A positive host time records `metal-present`.
An encoding or command failure records `metal-failed` if the offer is
still pending. Detach, fallback of other offers, unavailable feedback
and eviction from the eight-entry per-presenter tracker record
`metal-abandoned`. This means tracking ended without a known outcome.
It makes no claim about pixels reaching the screen. The main thread
consumes each tracked ID once, even when a late drawable callback
arrives after teardown. Reset invalidates older tickets. GPU completion
can still be measured independently.

Elisp consumers with an exhaustive list of terminal events should add
`metal-failed` and `metal-abandoned` or use `jank-profiler-display-summary`.
The eight event fields and Scheme interface are unchanged. The summary
joins by frame ID outside the measured path. Retained offers with no
outcome are unresolved. Outcomes missing their offer (e.g. after ring
wrap) and duplicate outcomes are counted separately. Only timed
presentations contribute to offer-to-display and display-to-callback
percentiles. `check-cocoa-metal` forces a detach and a drawable size
mismatch. One validation run accounted for 37 offers with 27 coalesced,
4 skipped, 1 failed and 5 abandoned, with no duplicates or missing pairs.

GPU and display use the command buffer's GPU times and the drawable's positive
`presentedTime`, anchored to the recorder clock when the editor offers
the surface. Missing host timestamps yield no event. The optional
`:metal-ms` alist holds the retained measurements for one frame.
Overlapping phases must not be added together. Existing Elisp and Scheme
callers can keep using `:presentation-ms` for callback latency. `jank-profiler-frame` ranks
main-thread self times for the latest retained presentation or a given
frame ID. Presentation includes queueing and callback delivery delay.
It is an upper bound on visible latency. Cocoa update completion alone
cannot establish when pixels reached the screen.

Each Metal layer timestamps the first request for a fresh drawing context
before surface acquisition. It passes that scalar to the presenter with
the frozen scene. `metal-draw-offer` includes drawing, repairs, damage
tracking and time waiting for AppKit to flush. Earlier layout is outside
this interval. Multiple edits may share a context. A reset invalidates
any outstanding start time. Only a valid drawable timestamp between
offer and callback yields `metal-draw-display` (when the start is known)
and `metal-callback-delay`. The latter ends on the callback thread before
dispatch to main. These detached spans never increase main-thread self
time. The session report retains their distributions across ring wrap.
Use `jank-profiler-frame` for the corresponding retained frame and
`jank-profiler-input-summary` for keyboard latency. None of these spans
measures spacing between successive displayed frames.

`M-x cf-emacs-jank-report` shows the first retained display per keyboard
ID and the five largest completed main-thread phases for the slowest
such frame. Pass the same event list to `jank-profiler-input-summary` and
`jank-profiler-frame` with the resulting `:slowest-frame` for details.
The optional `:display-latency-ms` ends at host display time. Existing
`:latency-ms` ends at callback delivery. In `cf-jank-first-display`, the
callback takes 21 ms from input, including a 4 ms timer after the 8 ms
display. The new phase ranking excludes that timer. No change to
recording or existing Elisp or Scheme consumers is required.

`cmake --build --preset elisp-cocoa --target bench-cocoa-input` dispatches 60
mixed-script synthetic keys at least 50 ms apart in a fresh atlas window.
It checks the inserted text, incremental reads and deferred storage.
On ARM64 macOS, 60 inputs matched 60 displays with P50/P95/P99 of
22.055/26.452/859.237 ms. Key three (U+20000) spent 835.933 ms in
layout and 16.760 ms from offer to display.
Occlusion may leave every key unmatched. Keys without a redraw, missing
timestamps, ring eviction and pending frames limit coverage. These
synthetic runs cannot measure daily use or prove pixel changes.

#### First display across a session

Use `(jank-profiler-input-session)` or the since-reset input section
of `M-x cf-emacs-jank-report` for runs longer than the event ring.
The existing input summary still computes exact percentiles from the
supplied events. The new session rows give upper bounds for P50, P95
and P99 using the session histogram, exact threshold counts and peak
frame and input IDs. Dispatch time starts at keyboard processing.
Native time includes queueing and requires a usable Cocoa timestamp.
These are associations by input ID. A redraw for another reason can
share that ID. Neither row establishes that the key changed pixels.

The recorder keeps the latest 256 distinct inputs with Metal offers
in a fixed array. Each frame carries a slot number and its input ID
by value. An earlier display can replace the current sample even if
the callback arrives after later inputs. On retirement, an unfinished
group moves to `:expired` and contributes no sample, even if a provisional
display was visible. A late completion cannot overwrite a reused slot.
Completed groups feed two histograms. Reading folds in recent groups
on a copy without changing the ring or its cursors. Reset invalidates
all in-flight offers. The recorder stores only numbers in memory.

Inputs split into timed displays, no offer, pending without a timed
display, expired, coalesced only, skipped only and other outcomes.
The last group includes mixed outcomes, failures and presentations
without a timestamp. A skipped or coalesced offer never supplies a
display estimate. No Elisp or Scheme migration is needed. Rebuild
the editor and native renderer together for the changed frame struct.

For the standalone recorder comparison, use the same benchmark source
against each checkout's jank.cpp and jank.h.

```sh
c++ -std=c++23 -O3 -Isrc/core src/core/jank.cpp test/core/jank-input-bench.cpp -o /tmp/jank-input-bench
/tmp/jank-input-bench
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/jank-bench.el
cmake --build out/elisp-cocoa --target bench-cocoa-input bench-cocoa-replace
```

On macOS arm64, 200,000 simulated key and frame pairs per trial,
11 trials per process and three alternating process pairs gave
69.05 ns per pair at 9200d67617e and 71.00 ns with session tracking.
The Terminal keyboard macro measured 0.751% and 0.878% paired overhead
respectively in one process per build, each with 20 pairs of 20,000
commands. This does not measure daily use. Both Cocoa workloads compare
the session rows with the complete incremental trace. The window was
invisible for all 60 macro keys and 24 native test keys, yielding 84
skipped-only inputs and no display timings. The C++ test injects
out-of-order callbacks, a delayed completion after slot reuse and
5,000 timed inputs across multiple wraps. Visible-screen validation
remains outstanding.

#### Investigating the supplementary Han key

Sampling the U+20000 pause above pointed to repeated Core Text registry calls in
`macfont_list`. The existing Cocoa family cache now retains one ordered
descriptor array per family for unrestricted wildcard scans. Font change
notifications release both names and descriptors. Explicit families and
trait queries still go to Core Text. Script coverage, language, spacing
and synthesis are applied per request. A single bulk font collection
changed family ordering and Han candidate counts, so it was discarded.

Run `bench-cocoa-input` three times per revision in fresh processes with
the same fonts and visible window. On ARM64 macOS the median third-key
layout self time fell from 817.960 ms at `72513b272d9` to 45.309 ms,
and fourth-key layout fell from 46.179 to 1.024 ms. The median of the
three 60-display P99 values fell from 841.431 to 74.757 ms. Layout
samples include keys without display feedback. First lookup still
exceeds a frame budget and a missing glyph (U+20000 here) stays missing.
Ordered family, weight, width and slant lists matched the baseline for
unrestricted, Han, Hangul, kana, emoji, Chinese language, bold and italic
queries. `core-cocoa-font-catalog` repeats script queries in reverse
order after a simulated font change. Live font installation and memory
cost across different font collections remain unmeasured. No Elisp or
Scheme changes are required.

Coverage includes redisplay/window layout, Cocoa draw and shape calls,
GC mark/sweep, heap requests through lisp_malloc of at least 64 KiB,
timers, filter delivery, sentinels, accept-process-output, local file
insert/write, region codecs and full deferred view materialization.
Loading cf-emacs-refactoring instruments synchronous Eglot/JSON-RPC
requests, Magit refresh and peer request dispatch when available.
Wrap other service boundaries with
`(jank-profiler-call 'remote-rpc FUNCTION ARG...)`. The service name
can be lsp, eglot, magit, remote-rpc or jsonrpc-dispatch. Small
allocations and individual blocking syscalls still have partial coverage.

#### Native keyboard queue time

Cocoa measures the age of a key-down event using AppKit uptime and
translates that age to the profiler clock. The input queue carries a
numeric timestamp by value. Direct keys and synchronous text input
callbacks inherit it. Nested calls restore the previous view-local
timestamp. Several characters from one commit can share an origin.
A later independent IME callback, a macro and a terminal key have no
Cocoa origin. Events with missing, future or pre-reset times contribute
only their normal dispatch records. No text or key code enters the trace.

The detached `input-queue` interval ends at the `keyboard` record and
shares its input ID. It overlaps earlier work and has zero exclusive
time. `jank-profiler-input-summary` and `jank-profiler-frame` retain
their original dispatch-based measurements. Optional `:queue-ms` and
`:native-display-ms` fields give distributions in the summary and
individual durations for a frame. The summary includes queue times
even when there is no presentation. Only positive display feedback
can contribute to native display time. `:slowest-native-frame` can
differ from `:slowest-frame`. The report shows both rankings. Existing
Elisp and Scheme callers can ignore these additions. Readers that
enumerate event names should accept `input-queue`.

Run these CMake targets in an isolated graphical session.

```sh
cmake --build --preset elisp-cocoa --target bench-cocoa-key-cost
cmake --build --preset elisp-cocoa --target bench-cocoa-replace
```

The first test posts 200 synthetic events per sample to the test
application and reads them through the native event loop. Each process
warms up both states and alternates their order over 20 pairs. Three
ARM64 macOS runs had paired P50 changes of -0.39%, +0.37% and -0.35%.
P95 changes ranged from +4.16% to +11.64%. These noisy event delivery
measurements exclude editing and cannot establish whole-session cost.

The second test posts a local key immediately before replacing one
character in a hidden 100 MiB DOS UTF-8 document. It consumes the
key in another buffer, runs self-insertion, requests redisplay and
checks the resulting text in both buffers. Each mode runs twelve
trials. Wall time includes polling the worker and draining profiler
events up to completion. The asynchronous operation took longer overall
while returning control to the event loop earlier.

| Mode | Queue P50 ms | Queue P95 ms | Wall P50 ms | Matched displays |
| --- | ---: | ---: | ---: | ---: |
| Synchronous | 44.557 | 56.082 | 44.893 | 0/12 |
| Asynchronous | 0.814 | 0.915 | 980.338 | 0/12 |

The window was occluded. All 24 Metal offers had skipped outcomes.
A second attempt with the window ordered forward was also occluded.
The queue comparison covers the delay to dispatch only. A visible
session is still required for native key-to-display percentiles.
The benchmark samples launch time. It does not capture every possible
stall during delivery or apply the full command loop to the test key.

#### Asynchronous JSON-RPC

The CMake editor builds jsonrpc.el alongside Eglot. A request sent by
`jsonrpc-async-request` carries a pair of numbers, the input origin and
monotonic start. A reset reserves a serial as a lower bound for valid
origins. Until the first key, tickets use that serial and completed
events report input zero. The recorder drops earlier origins even after
multiple resets. Timing starts immediately before
send, after deferral. An unsent request has no ticket. Synchronous
`jsonrpc-request` calls retain their existing wait instrumentation.

Look up `jsonrpc-reply`, `jsonrpc-error`, `jsonrpc-timeout`,
`jsonrpc-cancel` and `jsonrpc-disconnect` in `jank-profiler-summary`.
TOTAL includes transport and the delay until local response dispatch or
cleanup. It ends before user continuations run. SELF, PARENT and FRAME
are zero. Each ticket completes once, even after late replies. Reset
discards outstanding measurements. No connection ID, method, error text
or payload is retained by the recorder. The connection's own event log
has separate settings.

`jsonrpc-dispatch` measures synchronous receive processing, including
immediate callbacks, on the current input. Async elapsed times are
excluded from frame self-time rankings. A delayed continuation run by a
later timer is still attributed to that timer. The recorder does not
separate network delay from server work. Other RPC transports need
their own integration.

`M-x cf-emacs-jank-report` shows the local dispatch distribution and
each observed asynchronous outcome separately, even in a terminal.
The slowest outer dispatch lists up to five phases by exclusive time
and reports any missing descendants. Its input ID is the one current
on receipt. A reply records the input at send time, which can be earlier.
Do not add asynchronous elapsed time to local dispatch or treat two
events with the same input as a unique request pair. The report works
from the existing ring on refresh and records no additional fields.

Each connection now indexes pending calls by numeric request ID in an
`eql` hash table. A call owns its callbacks, timer, input origin and
start time. The last two fields are cleared before recording an outcome.
Failed sends leave no entry. Replies and disconnects detach calls before
invoking callbacks. Forgetting sent asynchronous requests in JSON-RPC
or Eglot cancels their timers. A blocking synchronous caller keeps its
continuation so that a reply or timeout can still release the wait.
Unsent deferred actions have a separate lifecycle.

Rebuild the executable, dump and bundled Lisp together and restart active
connections. Public request signatures and Scheme adapters are unchanged.
Use `jsonrpc-continuation-count` for the number of outstanding calls.
Replace private `assq` searches in `jsonrpc--continuations` with `gethash`
and use `jsonrpc--pending-method` and the other struct accessors in place
of `nth`. The private start and end primitives now take the pending vector
instead of returning and consuming a separate cons. Event kinds and the
profiler switch use built-in symbols,
so binding a private `obarray` neither breaks service dispatch nor
interns event names in that table. Use quoted symbols for service kinds.

##### Receive boundary and recording cost

Core builds create the seven-slot pending vector and stamp asynchronous
calls in the same native operation. Taking a call removes its table
entry and consumes the ticket before timer cleanup or callbacks. Lisp
retains control of deferral, synchronous requests, callback order and
message conversion. The public receive function delegates to a native
entry point that registers the dispatch scope on the Lisp unwind stack.
Builds without the recorder use the ordinary Lisp implementation.

Reply and error durations now end at the start of the innermost
matching dispatch, before endpoint conversion and logging. Earlier
versions included part of that local processing in the elapsed time.
If no dispatch is active or it predates the request, completion uses
the current clock. Timeouts, cancellations and disconnects continue to
use cleanup time. Open synchronous scopes store their ID, input, start,
child duration and kind. Closing a scope obtains its parent from the
stack and constructs the public event once. The eight event fields,
session counters and export format are unchanged.

Rebuild the dump and service bytecode together. Call the public
`jsonrpc-connection-receive` in Elisp. Private code constructing timed
calls should use `jsonrpc--new-pending` with the synchronous flag as its
fifth argument. Do not start its ticket twice. Scheme needs no changes.
The `editor.jsonrpc-process` test uses a local Python pipe server to check
successful replies, synchronous calls and connection loss.

Run `test/core/jank-bench.el` and `test/core/jank-rpc-bench.el` with
`-Q --batch -l` on Terminal from `6b62dba7f1e` and the new build, each
with its matching compiled service libraries. Order was AB BA AB on
ARM64 macOS. Each row reports medians across three fresh processes.
The paired ratio is computed within each process before taking its
median. Keyboard times are milliseconds per 20,000 commands and RPC
times are microseconds per immediate in-memory request and reply.

| Workload | Off before / after | On before / after | Paired overhead before / after |
| --- | ---: | ---: | ---: |
| Keyboard macro | 165.627 / 165.923 | 166.164 / 167.666 | 0.209% / 0.580% |
| JSON-RPC | 3.818 / 3.773 | 3.905 / 3.828 | 2.37% / 1.33% |

Keyboard results overlap substantially across builds. New RPC paired
overheads ranged from 0.99% to 1.35%. The median remains above 1%.
The synthetic runs cannot establish the overhead of recording a full
day of editing, including rendering, process output and garbage collection.

##### Indexed continuation measurements

Run the current `test/core/jank-rpc-bench.el` script with each build's
matching executable, dump and compiled jsonrpc.el. The burst test sends
all requests before returning replies in send order. It times both phases
with recording on, taking the median of seven trials. The immediate reply
case uses 21 alternating pairs of 10,000 requests with and without
recording. Ratios use paired times. The table gives medians across three
processes on macOS arm64 in old/new, new/old, new/old order.

| Workload | 19dde4c4737 | Indexed calls |
| --- | ---: | ---: |
| 128 pending, ms | 0.620 | 0.489 |
| 1,024 pending, ms | 7.915 | 3.994 |
| 4,096 pending, ms | 103.739 | 15.981 |
| Immediate reply, recording off, µs | 4.349 | 3.850 |
| Immediate reply, recording on, µs | 4.491 | 3.884 |
| Paired overhead | 2.56% | 2.11% |
| Paired overhead after a keyboard macro | 2.26% | 2.25% |

The allocation probe for 100,000 starts went from 100,007 to seven
conses including counter overhead, with zero additional vector cells.
It reuses existing request storage and excludes creating the call itself.
The test excludes transport, serialization and GC. Large bursts benefit
from avoiding a list scan for each response. Recording overhead still
exceeds 1% in this synthetic test. Daily overhead remains unverified.

Run `out/elisp-terminal/editor/src/emacs -Q --batch -l test/lisp/jsonrpc-tests.el -f ert-run-tests-batch-and-exit`
with Python 3 for process, timeout, disconnect and nested request tests.

##### Earlier JSON-RPC measurements

Run `out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/jank-rpc-bench.el`
to measure local overhead. For 21 alternating pairs of 10,000 requests
on ARM64 macOS Terminal, medians were 4.434 µs disabled and 4.537 µs
enabled. Median paired overhead was 2.61%, above the 1% goal for this
workload. This uses an immediate in-memory reply and excludes transport,
serialization and GC. The command benchmark below measured −0.353%
in the same build, within noise. Neither establishes daily overhead.

Repeating the same benchmark in three fresh Terminal processes per build
gave median paired overhead of 2.18% at `222b0cbcf94` and 2.04% with
the compact ticket. The ranges overlap (1.72–2.29% and 1.22–2.23%).
There is no clear timing win. The allocation probe in the current script
uses `memory-use-counts` around 100,000 ticket starts. In Cocoa batch
the old implementation allocated 300,000 vector cells and seven conses.
The new representation uses one cons per ticket and no vector cells.
The probe includes the counters' own list allocation.

The next run inlined continuation registration and completion and
checked native nonnegative fixnums before general integer conversion.
Clearing the ticket field precedes the recorder call. The same test
also ran after an insertion and deletion to associate replies with a
real input ID in the recorder. These are synthetic keys. Each cell is
the median across three processes, each with 21 alternating pairs.
Off and on columns are microseconds per request. The overhead column
uses paired ratios, so it can differ from the ratio of the two medians.

| Input | Build | Off | On | Paired overhead | Range |
| --- | --- | ---: | ---: | ---: | ---: |
| None | e62209ebba3 | 4.252 | 4.360 | 2.03% | 2.02–2.28% |
| None | Inline | 4.249 | 4.327 | 1.70% | 0.97–2.08% |
| Macro | e62209ebba3 | 4.236 | 4.323 | 2.03% | 1.43–2.88% |
| Macro | Inline | 4.272 | 4.329 | 1.51% | 0.96–2.01% |

```sh
for i in 1 2 3; do
  out/elisp-terminal/editor/src/emacs -Q --batch --eval '(execute-kbd-macro "a\177")' \
    -l test/core/jank-rpc-bench.el
done
```

Omit the `--eval` argument for the no-input case. The ranges overlap,
and the macro case shows no absolute speedup with recording enabled.
Both medians remain above 1%. The continuation still owns one cons per
ticket. A trial with 64 reusable native slots needed cleanup on send
failure and measured 4.425 µs enabled with the macro. It was discarded.

Run `out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/jank-bench.el`
on an idle machine. On this Mac, 20 alternating pairs of 20,000 commands
showed 1.89% median paired overhead with separate clocks, then 0.34%
after sharing command timestamps and an unwind slot. A subsequent run
measured -0.18% (noise). This compares enabled and disabled in each
build. Daily sessions, GUI frame percentiles and the overall 1% target
remain unverified. Keep Cocoa as default pending representative data.

### Async JSON-RPC dispatch

When the synchronous control stack is empty, a reply can run its
callback directly. Nested requests retain the existing ordering and
timer path. Event hooks still run before delivery, including local
hooks when the log size is zero. The built-in logger now checks the
limit before unpacking event fields.

With the same terminal executable, load either the 7409f10f9d9 or
updated `jsonrpc.elc` before `test/core/jank-rpc-bench.el`. In ABBAAB
order the three process medians were 3.881 → 3.374 µs per request
with recording off and 3.945 → 3.408 µs with recording on. A burst
of 4,096 pending requests and replies took 16.107 → 14.220 ms.
This benchmark disables log output and stubs transport. It excludes
network latency, JSON parsing, garbage collection and GUI redisplay.

### Shared snapshot API

After loading `cf-emacs-refactoring`, the capability `buffer-snapshot`
is independent of Chez. Use `cf-emacs-buffer-snapshot` on the current
buffer or pass a live buffer explicitly. It captures accessible Unicode
text without properties. The returned object is opaque. The string from
`cf-emacs-snapshot-text` is a copy, safe to change or keep after the source
is killed. Read-only buffers support capture. Writes require undo and an
editable target.

```elisp
(require 'cf-emacs-snapshot)
(with-temp-buffer
  (buffer-enable-undo)
  (insert "A😀B")
  (let ((snapshot (cf-emacs-buffer-snapshot)))
    (cf-emacs-apply-edits snapshot [[1 2 "中"] [3 3 "!"]])
    (list (cf-emacs-snapshot-text snapshot) (buffer-string)
          (cf-emacs-snapshot-current-p snapshot))))
;; => ("A😀B" "A中B!" nil)
```

### Main-thread edits from snapshot workers

`buffer-thread-error` signals an attempted live text edit from a Lisp
worker. This includes temporary buffers, indirect views, text properties,
ordinary undo boundaries and direct snapshot commits. The check uses the
runtime thread identity even if Lisp binds `main-thread`. Timer and
deferred callbacks now run on the main thread. Waiting for process
output in a worker no longer dispatches timers. Do not block the main
thread in `thread-join` while a worker waits for a timer.

Require `cf-emacs-refactoring` and check
`(cf-emacs-capability-p 'snapshot-worker)`. Replace an editing
`make-thread` body with a function that computes ranges on a detached
snapshot. Start the following on the main thread in a writable Unicode
buffer with undo enabled. It inserts a heading at the accessible start.

```elisp
(require 'cf-emacs-refactoring)
(cf-emacs-edit-async
 (cf-emacs-buffer-snapshot)
 (lambda (input)
   (vector (vector 0 0 (format "Lines %d\n"
                               (cf-emacs-snapshot-line-count input)))))
 (lambda (count failure)
   (if failure
       (message "Edit failed (%s)" (error-message-string failure))
     (message "Applied %d edits" count))))
```

The function returns a timer. Use `cancel-timer` before delivery to
discard a pending edit and callback. The worker finishes independently.
On hosts with selectable pipes, thread exit wakes the main loop and
activates a single delivery. Windows and systems unable to allocate a
selectable pipe retain the 10 ms check. No Elisp or Scheme migration
is required for this scheduling change. See [worker delivery measurements](BUFFER.md#live-editor-writer-ownership).
The completion receives a count or a condition, including errors from
validation and stale revisions. It runs in the event loop's current
buffer, so explicitly select the target if the callback needs it.
Elisp threads share a cooperative runtime. Yield during long Lisp
computations. Scheme workers keep their existing process protocol.

### UTF-16 snapshot positions

Check `(cf-emacs-capability-p 'snapshot-utf16)` before using these
functions. Coordinates are zero-based relative to the captured accessible
text. They stay valid for that snapshot after source edits or buffer
death, and also work on detached branches.

- `cf-emacs-snapshot-utf16-offset` maps a character offset to an absolute
  UTF-16 unit offset. `cf-emacs-snapshot-utf16-character` reverses it.
  EOF is valid. Both return nil beyond EOF.
- `cf-emacs-snapshot-utf16-position` maps a valid character offset to
  `(line . column)`. Only LF starts another line. A literal CR occupies
  one unit. Normalize line endings first if the sender uses different
  line boundaries.
- `cf-emacs-snapshot-utf16-at` converts a line and UTF-16 column to an
  absolute character offset, returning nil past the line or document.
  Both reverse conversions reject split surrogate pairs with nil.
  Pass nonnegative integers. Check both endpoints before submitting edits.

```elisp
(require 'cf-emacs-refactoring)
(with-temp-buffer
  (buffer-enable-undo)
  (insert "中\na😀b")
  (let* ((s (cf-emacs-buffer-snapshot))
         (start (cf-emacs-snapshot-utf16-at s 1 1))
         (end (cf-emacs-snapshot-utf16-at s 1 3)))
    (when (and start end)
      (cf-emacs-apply-edits s (vector (vector start end "ok"))))
    (list (cf-emacs-snapshot-utf16-position s 4)
          (cf-emacs-snapshot-utf16-at s 1 2) (buffer-string))))
;; => ((1 . 3) nil "中\naokb")
```

The index counts supplementary characters during UTF-8 validation.
Queries skip complete pages and leaves and scan at most one sparse
interval per absolute lookup. If all characters fit in one unit, absolute
conversion is constant time. The live Eglot and Cocoa buffer APIs retain
their existing behavior. Chez still sends character offsets.

On macOS terminal builds, seven fresh captures of 16 MiB gave median
times of 10.3 ms before and 11.3 ms after indexing for ASCII, and
12.9 ms before and 13.5 ms after for U+1F600. On an existing snapshot,
10,000 character-to-unit-to-character round trips with a stride of
1,753,469 characters modulo length took 5.3 ms and 11.1 ms respectively,
including the Elisp loop.

### Reviewing Eglot formatting

In a managed buffer choose **Eglot → Review formatting** or run
`M-x eglot-format-review`. An active region requests range formatting.
Otherwise the server must support document formatting. Both use the
same options as `eglot-format`. From Lisp, use `(eglot-format-review beg end)`
for a range. Rebuild `editor_services` if reusing an older build tree.

The command captures the entire Unicode document, flushes pending changes
to the connected server and sends an asynchronous request. The server can
see unsaved changes even for a range request. Widen first and decode CR
line endings to LF. A range formatter may return edits outside the selected
region. Inspect them with **d** or preview the combined result with **v**.
Use **SPC** to toggle individual edits, **a** to apply the selection across
all pages in one undo step or **q** to discard it.

Replies are checked against the originating buffer, server, document
identifier, version and snapshot. UTF-16 positions use the snapshot index.
UTF-32 columns count scalars and UTF-8 columns use exact byte boundaries
in the still-current source. Invalid positions, split characters and
overlapping edits reject the proposal. Independent edits are sorted by
start offset, preserving insertion order at the same position. Applying
an open review rechecks the source snapshot. Direct formatting, on-type
edits, rename and multi-file workspace edits keep their existing behavior.

The `editor.eglot-review` CTest covers coordinate conversion and late
responses. With clangd on PATH it also formats an unsaved C buffer in
a temporary project, applies the reply and checks undo. Apple clangd 21
was separately exercised with each of UTF-8, UTF-16 and UTF-32 advertised
alone for document and range requests.

### Reviewing symbol renames

Use **Eglot → Review rename** or `M-x eglot-rename-review` on a symbol.
The interactive prompt uses Eglot's existing prepare-rename support.
The rename request itself runs asynchronously. The command synchronizes
pending changes for open documents managed by that server. It records
document identifiers, versions and modification ticks before requesting
the rename. Only documents in the reply need text snapshots.

The summary lists paths and edit counts. Press **RET** on a document to
inspect its paged edits. Use **d** for full details, **v** for the proposed
document and **q** to return. Individual toggles and single-document
application are disabled. In the summary **a** commits all listed edits
and **q** discards the proposal. Save each file separately.

To reverse the last reviewed rename, run `M-x eglot-rename-undo` or
choose **Eglot → Undo reviewed rename** from any participating buffer.
This applies inverse text edits as a new change group. It does not
restore text properties, prior modified flags or disk contents. Ordinary
undo still operates per buffer. Either a local undo or a subsequent text
edit in any participant invalidates the whole group. Closing a target,
disconnecting it or applying another rename that touches it also drops
the record. Unrelated groups in disjoint buffers remain independent.

The [workspace undo record](#chez-buffer-transactions) retains post-edit
snapshots, reverse ranges, original text and document identities.
`M-x cf-emacs-workspace-undo` runs the same Eglot identity checks.
Ranges account for length changes, adjacent deletions and multiple
insertions at a single position. The command rechecks every
document's identity, character tick and version before reversing anything.
If a buffer is temporarily read-only or narrowed, restore write access or
widen it and retry. After rollback the editor discards pending incremental
LSP changes and requests full synchronization at the next flush. Undo
can be retried if all texts, bounds and document identities survived.

The server determines the set of references. Check the summary before
applying. In a two-file C project Apple clangd 21 reported two edits in
the source and one in the header with a compilation database and background
indexing. Without the database and with background indexing disabled, only
the source appeared. An absent reference cannot be detected by the client.

Both `changes` and versioned `documentChanges` text replies are supported.
An unknown URI, duplicate target, stale version, narrowed or closed target,
annotated change or file operation rejects the entire proposal. Open missing
documents under the same server and retry. The existing `eglot-rename`
command remains available for other workspace operations.

Before committing, the editor rechecks the originating document and each
target. It reserves all base buffers against nested snapshot commits and
uses one multi-buffer change group. If an edit fails, cancellation replays
undo records with modification hooks inhibited. Eglot then queues a full
text sync in place of partial incremental changes. Rollback covers buffer
text, assuming buffers and undo records survive. It cannot reverse external
effects of arbitrary Lisp hooks. Tests cover a failing hook in the second
buffer, stale and read-only targets, and a nested transaction.

### Indexed snapshot lines

With `(cf-emacs-capability-p 'snapshot-lines)`, use zero-based logical lines
and Unicode character offsets relative to the captured accessible start.
An LF belongs to the preceding line. CR is ordinary text. An empty document
has one empty line and a trailing LF adds an empty line at EOF. Offsets
through EOF are valid. Out-of-range lines and offsets signal errors.

```elisp
(require 'cf-emacs-refactoring)
(with-temp-buffer
  (buffer-enable-undo)
  (insert "😀\nold\n")
  (let* ((s (cf-emacs-buffer-snapshot))
         (line (cf-emacs-snapshot-line-at s 2))
         (span (cf-emacs-snapshot-line-range s line)))
    (cf-emacs-apply-edits s (vector (vector (car span) (cdr span) "new\n")))
    (list (cf-emacs-snapshot-line-count s) span
          (cf-emacs-snapshot-line-text s line) (buffer-string))))
;; => (3 (2 . 6) "old\n" "😀\nnew\n")
```

The end of a range is exclusive. Line reads return property-free copies
and remain valid after edits or buffer deletion. The original version
checks still apply to writes. Rebuild the CMake editor and load the matching
Lisp files for these functions. The Chez wire format remains unchanged.

### Applying snapshot edits

`cf-emacs-apply-edits` targets the captured buffer even when another is
current. It checks the character tick and accessible bounds, validates
all edits and applies the batch from the end in one undo group.
Immediate native commits and detached branches consume the ascending
vector directly and ignore text properties. Queued proposals still
freeze private copies. Keep the two-argument form of
`internal--snapshot-prepare-edits` for deferred use. Its optional
third argument permits borrowing the original vector for synchronous
native construction only. Public Elisp and Scheme calls are unchanged.
See [bounded transactions](BUFFER.md#bounded-transaction-construction)
for byte limits, allocation measurements and remaining differences.

A second transaction cannot enter the same buffer through a modification
hook, including via indirect buffers.
A text swap or multibyte mode change advances the character tick even
when the buffer length is unchanged. Property-only changes leave it alone.
In-place translations, substitutions, case changes and transpositions
invalidate snapshots taken during undo recording. Elisp hooks should
compare ticks for equality. A single command can expose several versions
as it runs, including one per translated character.
Check `cf-emacs-snapshot-current-p` to discard obsolete work early. The
commit checks again. Offsets count Unicode characters from zero.

Rebuild the editor before loading the updated Lisp files. Snapshot commits
and Cocoa `ns-text-edit` commits share the native replacement primitive.
For each nonempty operation, expect one before/after pair under normal
hook settings. An `after-change-functions` callback receives the start,
the new end and the old length. Handle a replacement directly instead of
waiting for separate deletion and insertion events.

Hooks can still adjust properties. Defer character edits or narrowing
until after the command. If a hook changes the character tick or leaves
different accessible bounds, the group aborts and rolls back text with
modification hooks inhibited. Hook side effects such as external writes
or private cache updates are outside the group. Check the character tick
before reusing cached results. The Scheme protocol is unchanged.

### Paged UTF-8 file access

Use `M-x cf-emacs-view-large-file` for a local file or
`M-x cf-emacs-remote-view` for a configured SSH host alias and an
absolute path. Both commands are available after loading
`cf-emacs-refactoring`. Use **w** to select a width of 1 to 8 pages.
The range starts at the current page and stops at EOF if needed. Use
**n** and **p** to move by the selected width, **g**
for a zero-based page number and **q** to close the process and buffer.
Press **r** to reopen at the current page after a change or disconnect.
Use **C-u r** to reopen at page zero if the file has shrunk. Reopening
creates a new helper process and, for SSH, a new SSH invocation. The
previous text stays visible until the new range arrives. The selected
width survives jumps and refreshes. From Elisp, after the first response,
`(cf-emacs-remote-goto 10 3)` requests pages 10 through 12 in one read.
Calling `(cf-emacs-remote-width 1)` restores single-page navigation.
The buffer is a read-only view with no visited file or undo history.
To start directly at a known page from Elisp, use

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'paged-file)
  (pop-to-buffer (cf-emacs-view-large-file (read-file-name "File: ") 0)))
```

`(cf-emacs-remote-view host path page)` likewise returns a buffer while
the first request is pending. The `ssh-page-client` capability checks
local support only. Build the helper for the **target** Unix platform
from a checkout there, then make `out/core/emacs-remote` available as
`emacs-remote` on the noninteractive SSH command path.

```sh
cmake --preset core
cmake --build --preset core --target emacs-remote remote-live
ctest --preset core -R tools.remote
```

The editor build places its local helper under `editor/lib-src`.
The executable links the C++23 core statically. On macOS it still
uses the system C++ and C libraries. No automatic upload, Windows
helper or remote shell prompt handling is implemented.
SSH uses batch mode, strict host key checking, no PTY and disables
agent, X11 and port forwarding. Set up the host key and authentication
separately. The remote command is `emacs-remote --stdio` by default
or `emacs-remote --edit` for explicitly save-enabled sessions.
File names travel in the input pipe, including spaces and quotes.
The helper opens a single regular file for reading and listens on no
network port. Remote permissions are those of the SSH account.

#### Static Linux helper

For a cross-build, put Zig, Ninja, `llvm-ar` and `llvm-ranlib` on PATH.
Use a fresh build directory for each architecture. The toolchain
selects musl and LLVM archive tools so a Mach-O host can assemble
the ELF objects. The example targets ARM64. Use `x86_64` for AMD64.

```sh
cmake -S . -B out/linux-arm64 -G Ninja --toolchain cmake/zig-linux.cmake \
  -DEMACS_LINUX_ARCH=aarch64 -DCMAKE_BUILD_TYPE=Release
cmake --build out/linux-arm64 --target emacs-remote remote-live
```

Copy both executables to a test directory on the target and run
`./remote-live ./emacs-remote` there. It needs a writable local
temporary directory supporting file locks and atomic rename. Only
`emacs-remote` is needed for deployment. This toolchain covers the
portable core and helper. Building a native editor still requires
host configuration and bootstrap tools.

Both architectures linked statically using Zig 0.16.0. The ARM64
executables ran under QEMU with Linux 6.12.28, including the eleven
`core.*` test programs. The guest used temporary filesystems and had
no network. The x86-64 binaries have only been cross-compiled.

#### Session capabilities and compatibility

The editor sends `ER2 length`, LF, exactly that many UTF-8 bytes of
absolute path (1 to 16,384 bytes, no NUL) and the first page request
together. The helper prefixes the first response with one capability
line, for example `CAPS 2 batch find reverse delta shift save` followed by LF.
This adds no round trip or revision. ER2 guarantees single and
multiple page reads, conditional cache validation and single edits.
Optional flags enable batched edits, forward search, reverse search,
per-page validation, shifted page reuse and reviewed saves. Without
`batch` the editor sends one replacement.
Unknown flags are ignored. A save still requires an explicit prefix
when opening the file and approval of the reviewed replacement.

Call `(cf-emacs-remote-capabilities)` in the viewer after loading.
The result contains symbols such as `page`, `range`, `cache`, `edit`,
`batch`, `find`, `reverse`, `delta`, `shift` and `save`. This describes
the current connection. The global `cf-emacs-capability-p` checks local
support.

Older clients may still open with `ER1 length` and receive the original
responses without the capability line. If an ER2 opening exits with
protocol status 1 before sending any response bytes, the editor retries
a single-page opening once with ER1 and `--stdio`. In this mode only
`page` is available. Local drafts and visible matches still work.
The editor never retries a multi-page opening, partial response, edit,
search or save. Upgrade the helper on the file host and press **r**
to negotiate again. Refresh detaches drafts. Use **C-c C-r** in a
detached draft to recover its changes.

#### Page frames

Each `P number` line requests one page. `W width number` requests a range
with a single-digit width (1 to 8). The response header is
`ER1 number fileSize start payloadSize` followed by LF and the exact
payload bytes. All numbers are decimal. Only one request can be pending.
The process retains the descriptor until the session closes. File size,
device, inode, modification time and status-change time are checked on
both the descriptor and path before and after each read. A mismatch
stops the session and leaves the previous page visible.

#### Find text outside the current range

Use **/** (`cf-emacs-remote-find`) to search forward from point or
**?** (`cf-emacs-remote-find-backward`) for the last match ending at
or before point. **C-u /** starts at byte zero and **C-u ?** starts
at EOF. Use **.** for the next match and **,** for the previous one,
including overlaps. Matching is literal and case-sensitive, without
wrap or normalization. Search covers file contents, excluding edits
to the in-memory draft.

When the starting offset and the complete match lie in the displayed
range, the editor moves point and highlights the result locally.
This requires no request, leaves the draft attached and preserves its
revision. It uses the displayed file version until a change notification
arrives. Otherwise SSH sends the query to the original file host.
Loading a matching range detaches any draft. The viewer widens a
one-page range to two pages for a match crossing the page boundary.
A miss preserves the current range and draft revision. During a scan
**C-c C-k** closes the reader, detaching any draft. Use **r** to reopen.
A blocked read or delayed SSH disconnect may delay helper exit.

The request is `F width from length` or `R width from length` plus LF
and exactly 1 to 4,096 UTF-8 query bytes. The absolute byte offset
`from` is the inclusive lower bound for F or exclusive upper bound for R.
The helper runs a linear prefix-table search across 256 KiB reads,
checking file identity between reads. Reverse search scans blocks from
the end, reversing both the byte pattern and each block. Skipped regions
are scanned as bytes. The returned range undergoes normal UTF-8 validation.
A miss returns `MISS` and LF only. A hit returns `HIT offset` and LF
followed immediately by the usual
`ER1` page header and bytes. It advances the revision once. The editor
checks the offset, range and literal match before replacing the display.
No intermediate pages or per-block requests travel over the connection.
Off-page searches require the corresponding session flag.

#### File watches and cached reads

While waiting for a request the helper watches the open file with
`EVFILT_VNODE` on macOS and inotify on Linux. A write, rename, deletion
or metadata event ends the session with exit status 4, which the editor
reports even when no request is pending. Losing a watch can also stop
the session conservatively. Refresh explicitly with **r**. The helper
checks the file descriptor and the path again after two seconds of
idle time. This covers retargeted symlinks and serves as a fallback
when a native watch cannot be installed. All checks run on the file's
host, with no periodic SSH requests. A stalled output pipe or filesystem
can delay detection. The watch covers one open file, not a directory tree.

The viewer caches up to eight distinct raw pages per buffer (at most
262,168 bytes plus object overhead). It splits each verified range
at the same UTF-8 boundaries as the helper. Overlapping views share
pages. A view clipped at EOF occupies only the pages it contains.
An empty file has one empty page. Changing width can combine pages
fetched separately or select part of a larger cached view.

For a fully cached range on a live session, a single cached page on
refresh or a cached range on an older ER2 helper, the viewer sends
`C digest number` or `C digest width number` with the 64-digit lowercase
BLAKE3-256 hex digest of the exact cached range. The helper reads and
validates the requested range as usual. A match replaces the
normal reply with `SAME number fileSize start payloadSize` and LF only.
The viewer checks the range and cached length before redisplaying the
bytes. A digest miss on `C` transfers the whole range. A legacy
connection always requests one full page with `P`.

With `delta`, a partially cached view or a multi-page refresh with
cached pages can send `D width number` plus LF and exactly 64 bytes per
requested page (width 2 to 8). Each slot is a lowercase BLAKE3 digest
or 64 hyphens for a missing page. Refresh uses the previous capability
as a hint so no extra round trip is needed. If the helper was downgraded
and no longer advertises it, the viewer stops. Press **r** again for
a fresh whole-range request. No Elisp or Scheme API changes are needed.

The helper clips to the current EOF, validates the file and establishes
one editable base as usual. With no hits it returns the full ER1 frame.
Otherwise it sends the following header, LF and the changed pages in order.

    PART number fileSize start payloadSize digest signedLength ...

The digest covers the entire reconstructed range. Each actual page
has one nonzero length. A negative value refers to that cached page,
a positive value consumes that many bytes from the body. The viewer
checks the count, UTF-8 boundary bounds, cached lengths, total size,
digest and decoded text before publication. The header is limited to
192 bytes before LF. A fully reused range has no body. A malformed
reply stops the session without replacing the displayed text.

In two conflict recovery cases over independent SSH connections to an
ARM64 Linux guest, combining two already cached pages for editing took
a 21-byte `SAME` reply. With only the first page cached, the equivalent
32,837-byte view took a 96-byte `PART` header including LF and 69 body
bytes. These are decrypted response sizes, excluding request and SSH
overhead. Saving the range invalidated the idle reader without another
request in both cases.

#### Reuse after insertion or deletion

When the previous helper advertised both `delta` and `shift`, a
multi-page refresh can send `J width previousSize number` plus LF and
the same digest slots as `D`. The old file size is a hint. The helper
also tries each page at its original position plus the file size change,
rounding boundaries down to UTF-8 scalar starts. All reads remain inside
the ordinary view and its boundary lookahead. At most eight additional
hashes are needed. The helper compares fixed prefixes with displaced
suffixes and chooses a nonoverlapping set. It keeps the ordinary
`PART` or `ER1` response unless shifting saves more body bytes.

    MOVE number fileSize start payloadSize digest offset ...

Each requested slot has one offset in bytes from the returned range
start, or -1 if unused. The body contains just the gaps in order.
The editor rejects missing cache entries, overlaps, out-of-range spans
and an incorrect combined BLAKE3 digest before replacing the view.
The full range remains one editable revision. On a helper downgrade
press **r** again to negotiate the available format. Public Elisp and
Scheme APIs are unchanged.

A local test offered eight original hashes for 32 KiB each of ASCII
a through h. The fourth-page edits were 128 bytes into that page.
Every reconstructed view matched the first 256 KiB of the new file.
Counts exclude request and response headers.

| Change | Fixed positions (D) | Shift enabled (J) |
| --- | ---: | ---: |
| None | 0 | 0 |
| Overwrite one byte on page four | 32 KiB | 32 KiB |
| Insert one byte on page four | 160 KiB | 64 KiB |
| Insert one byte at the beginning | 256 KiB | 32 KiB |

Over SSH to the ARM64 Linux guest, adding 3 or 35 bytes before a cached
32 KiB page and editing the following text produced 163 and 196 byte
responses respectively, including headers. Both reused the first page.
The size hint cannot locate arbitrary moves, offsetting edits with no
net size change or fragments of an old page outside the new viewport.

This saves transfer on unchanged pages. It still costs a round trip and
a disk read per request. The digest compares content within a trusted
session and provides no authentication. There is no whole-file hash
or automatic disk synchronization.
The C++ core implements one-shot unkeyed BLAKE3 without a runtime LLVM
dependency. `core.blake3` tests against independently generated LLVM
digests at compression, chunk and page boundaries.

Page boundaries are at multiples of 32,768 bytes rounded down to a
UTF-8 scalar boundary. A read needs at most three preceding bytes and
one lookahead byte. BOM, CR, LF and NUL are preserved. Only requested
pages are validated. Lines, CRLF pairs and grapheme clusters can span
pages. An empty file has page zero. Paging limits transfer and display
memory. The viewer has no global line numbers or whole-file snapshot.

`tools.remote` exercises the standalone framing and range checks.
`editor.remote-pages` checks out-of-order reads, a direct jump to the
last four bytes of a 512 MiB sparse fixture, file replacement, interrupted
requests, malformed replies, cache eviction, revalidation after file
replacement, truncation recovery and UTF-8 boundaries. It also checks
idle invalidation after writes, deletion, path retargeting and a partial
request. The macOS watch has run locally. In the ARM64 Linux guest,
`tools.remote-live` exercised idle changes and partial edit frames
over pipes. The guest's `/proc` fdinfo showed an active inotify watch.
The automated SSH tests use a stand-in. Separate OpenSSH loopback
runs on macOS covered current and legacy helper connections. A macOS
editor also exercised [concurrent recovery](#concurrent-ssh-recovery)
against the Linux helper in a guest.

### Versioned page drafts

To edit across a page boundary, start on the earlier page and use **w**
to include the following page. Once the range loads, **e**
(`cf-emacs-remote-edit`) opens a separate
Unicode buffer with normal local undo. In that buffer use **C-c C-c**
(`cf-emacs-remote-sync`) to send the current changes to the helper.
This is an explicit transfer of draft text to the selected host, even
when the page was opened over SSH. The helper uses a private C++ `Buffer` for
the range. It checks the revision and digest before applying one
transaction, hashes the resulting snapshot and streams its leaves
during an approved save. No flat draft copy survives alongside the rope.
Synchronization leaves the source file unchanged, keeps the original
range in the viewer and preserves the modified flag.

Each reader has one attached draft for the whole range. **e** returns that
buffer, or recreates it from the latest acknowledged text if it was
killed. A fresh page read (including the same page), refresh, file
change or disconnect drops the helper branch. The existing local draft
remains editable but detached. Use the recovery review below to compare
it with a new version. For a durable copy, write the draft to a separate
file. It holds
only the selected range and its edits.

Each helper connection starts at revision zero. Every successful page
request, including a cache hit, sets the base to that range and increments
the revision. An edit increments it again. The request is
`E digest revision start end length` followed by LF and exactly
`length` UTF-8 bytes. The BLAKE3 digest identifies the acknowledged
base. The half-open range uses zero-based Unicode scalar offsets within
that base. The client removes the common prefix and suffix. When the
remaining replacement spans at least 256 bytes and replaces nonempty
text, the client also tries a bounded comparison (50 ms target and
512 runs). It sends a batch only when smaller. A comparison that
exceeds its budget falls back to the single replacement.

A batch begins with `E digest revision B count length` and LF. Exactly
`length` bytes follow, comprising 2 to 512 records. Each record has
`start end bytes`, LF and exactly that many raw UTF-8 bytes, including
any embedded NUL or LF. Ranges are ascending and nonoverlapping in
the same original text. One rope operation validates the entire batch
and builds a new root. The helper replies once and advances one
revision. Malformed records or invalid edits terminate the session
without a partial acknowledgement. The eight-page regression changes
two characters separated by 262,140 ASCII characters. The request
occupies 105 bytes including the digest and headers, before SSH framing.

Both the request body and the resulting draft must fit in 294,912
bytes (288 KiB). The dedicated
`internal--process-send-page-edit` accepts the full edit plus up to 128
header bytes. It shares the existing nonblocking pipe slot and writes
at most 64 KiB per dispatch. Ordinary peer frames retain their 64 KiB
limit. The helper checks the file version, revision, digest,
UTF-8 and range before acknowledging the new rope. Exit status 8 means
a stale base and 9 means an invalid edit.

The response is `EDIT revision digest` followed by LF. Only an exact
match for the proposed result advances the client base. Typing can
continue while waiting. The next synchronization compares the new text
to the last acknowledged proposal. Edits can span any boundaries inside
the selected range. Expanding an existing draft in place, automatic
retries and shared drafts remain unsupported.
Check for `edit` in the session capabilities before synchronizing.

`tools.remote` checks stale replay even after restoring identical bytes,
invalid ranges, incomplete bodies and disk preservation.
`editor.remote-pages` covers concurrent typing, undo, detachment, cache
hits, split CRLF edits, eight-page replacement, fragmented responses,
size limits and SSH argument handling through the local stand-in.

### Run peers on page drafts

In an attached draft, **C-c C-p** starts a trusted local v1 program.
**C-u C-c C-p** supplies two independent branches to a v2 program.
Try the `clean_line.py` examples in the peer sections below. The child
runs locally with your account permissions even when the draft came
from SSH. It may read the entire draft, including unsynchronized text.
It receives no file helper connection through the peer protocol.

Elisp can check `(cf-emacs-capability-p 'page-peer)` and call
`(cf-emacs-remote-peer command drafts callback)`. Omit drafts or pass
nil for a single current draft. A vector supplies 1 to 16 complete
attached drafts, possibly from different readers, with the callback
and slot semantics of `cf-emacs-peer-run-many`. A draft that closes,
detaches or becomes narrowed before submission fails its own slot.

The child works against the text at launch. On clean submission the
editor compares concurrent typing with that base, using the peer's
recorded edit positions even in repeated text. The comparison has the
same limits as recovery below, with at most 512 net peer changes when
merging. Inspect the preview if local typing could align in several
places. Overlapping or touching changes start unchecked. Applying a
review edits only the local draft in one undo step. Subsequent typing
invalidates open reviews. Synchronization still enforces the UTF-8
byte limit. Ordinary peer commands retain their stale-source checks.

### SSH peer sessions

Use **C-c C-j** in an attached SSH draft to run `emacs-peer --v1`
on the original host. **C-u C-c C-j** runs `emacs-peer --v2` with
two alternatives. Confirming grants read access to the whole draft at
launch, including new text that has never been synchronized. The peer
runs with your remote account's permissions. Use only a trusted program
and host. The command opens a separate SSH session with the file
reader's SSH options. Neither the path nor draft contents are command
arguments. The only remote commands for this feature are the two above.

Install a peer on the noninteractive SSH PATH separately from
`emacs-remote`. For example, on a host with Python 3, place
`tools/peer/clean_line.py` in `$HOME/.local/lib/emacs-peer/` and make
the following script executable as `emacs-peer` on that PATH.

```sh
#!/bin/sh
exec python3 -I "$HOME/.local/lib/emacs-peer/clean_line.py" "$@"
```

The example's v2 mode expects exactly two slots. Other implementations
can use up to 16. The Elisp call
`(cf-emacs-ssh-peer host drafts callback)` explicitly grants access
without a prompt. Supply the exact original SSH alias, including any
user prefix. Local drafts and mixed aliases are rejected before launch.
The alias is retained through recovery and resolved by SSH on each
connection. Keep its configuration stable. The `ssh-page-peer` capability
checks local support only. The callback, review and conflict rules match
those for local page peers. Approving edits changes only the local draft.

The automated suite substitutes a local transport. A separate macOS
loopback run used the OpenSSH client, temporary keys and a test SSH
server with fixed commands. It exercised conditional refresh, both
protocols, typing during review preparation, synchronization, reviewed
save and local reader invalidation.

A separate integration run connected the macOS terminal build to
an ARM64 Linux 6.12.28 QEMU guest using a temporary OpenSSH master
connection. A fixed test program in the guest ran the v2 protocol on
two independent page drafts. It requested two small ranges per round
for 20 rounds, then edited and submitted both branches. Both proposals
applied locally, retaining text typed during the exchange. The median
interval between consecutive read requests at the editor was 0.633 ms
over 19 intervals. This includes processing on both ends of the local
virtual link and excludes SSH startup. The Linux editor also tested
the Python example locally through `editor.peer-pipe`. Physical hosts
and WAN latency remain untested.

### Recover a detached draft

Each open draft retains its original range bytes, page coordinates and
helper command after the reader is closed. A confirmed save updates
that base to the saved bytes, including when more typing arrives during
the save. Recovery is in memory only. Closing the draft loses this state.

1. Press **C-c C-r** (`cf-emacs-remote-recover`) in the detached draft.
   This starts a separate reader with the same path, width, starting page
   and save permission. For SSH it starts a new session, which can
   reuse an existing OpenSSH master connection. The helper
   receives the page request only.
2. After loading, press **m** (`cf-emacs-remote-merge`) in that viewer.
   The editor compares the base to the current local draft and the fresh
   file range. It creates a separate draft from disk and a review of
   proposed local changes. Identical changes are skipped. The old draft
   stays intact. If there are no changes to recover, only the new draft
   opens.
3. The review starts with independent local changes checked. Touching or
   overlapping changes on both sides form a single conflict. These start
   unchecked, including competing insertions at the same offset. Each
   conflict shows the original text, the current version on the minus
   line and the proposed local version on the plus line. **SPC** toggles
   inclusion, **v** previews and **a** applies the selection to the new
   draft in one undo step. **q** leaves the file version in that draft.
   The review freezes local changes when created. Changing its destination
   draft invalidates the proposal.
4. Inspect the result. Synchronization and reviewed saves remain separate
   commands. No recovery action uploads draft text or replaces the file.

This uses the native comparison behind `replace-region-contents` without
modifying either input. Each comparison has a 50 ms target and a maximum
of 512 change runs. The time check is periodic. Ambiguous repeated text
may align in more than one way, so inspect the preview. By default a
partial range requires unchanged byte start, length and total file size.
A file that fits entirely in both views may grow or shrink.

For a shifted range, use **C-u C-c C-r** or
`(cf-emacs-remote-recover t)`, then **m**. This adds one page before
the original range when possible and one after it, subject to the same
eight-page total limit. The first and last 32 Unicode characters of
the saved base must each occur exactly once in the loaded window,
in order and without overlap. Missing, changed or repeated boundaries
and originals shorter than 64 characters can prevent recovery. Copies
outside the window cannot be detected. Inspect **v** to verify the match.

Only the text between and including these boundaries enters comparison.
The destination draft and any later reviewed save cover the wider window.
Neighboring text comes from the fresh read. If matching or comparison
fails, the original draft remains available for manual comparison.

Elisp can test `(cf-emacs-capability-p 'page-recovery)`. The optional
third argument to `cf-emacs-review-edits` is a vector parallel to the
edits. A string gives the original text for a conflict, while nil keeps
the usual checked state. Existing two-argument calls are unchanged.

#### Concurrent SSH recovery

The `cf-page-ssh-recovery` regression runs two readers on one disposable
file. One holds a synchronized draft and pending save review. The other
inserts a multibyte prefix and changes text within the first draft's
range, then saves. The first reader must detect the change and refuse
the stale approval. Recovery locates the shifted text and leaves the
overlapping edit unchecked. A fresh reader verifies the saved result.
A second case duplicates the leading boundary. It must refuse recovery
and preserve both the other writer's file and the original local draft.

Both cases also ran from macOS against a Linux guest over SSH. Each
session launched a separate helper on the guest. The test server
accepted only temporary keys and fixed commands. Two runs with fresh
TCP connections saw a reset during SSH setup for the second case.
Both cases passed together over a shared OpenSSH connection.

Direct OpenSSH launches without the editor reproduced four resets in
24 simultaneous connection attempts and none in 24 attempts staggered
by 25 ms. The guest interface saw 44 initial SYNs and no resets. This
points to a problem before the guest in this loopback forwarding setup.
The exact cause is unknown. These counts do not predict WAN reliability.

For affected aliases, set `cf-emacs-remote-serial-hosts` to a list of
exact SSH destinations. Each alias has its own FIFO. A valid ER2
capability reply releases the next reader. A fallback to ER1 retains
the slot until the first page arrives. Failure or cancellation also
advances the queue. Use **q** on a stalled reader or configure an SSH
ConnectTimeout for that alias. Established readers and peer commands
run independently. The editor adds no fixed delay, creates no master
socket and never retries a failed save.

With queuing enabled and connection sharing disabled, both recovery
cases passed on each of five fresh Linux guest boots (40 separate SSH
sessions). The default remains parallel startup. Existing Elisp and
Scheme callers need no changes.

### Reviewed range saves

Use **C-u M-x cf-emacs-view-large-file** or **C-u M-x cf-emacs-remote-view**
to enable replacement on the selected file host. Elisp callers can pass
`t` as the last argument of `(cf-emacs-view-large-file file page t)`
or `(cf-emacs-remote-view host path page t)`. Existing calls keep their
read-only helper. No Scheme change is required.

1. Choose the range, press **e**, edit and synchronize with **C-c C-c**.
2. In the draft, **C-c C-s** (`cf-emacs-remote-review-save`) opens a
   read-only review of the target, original byte interval, helper revision
   and changed text. The review shows the replacement relative to the
   initial file contents, including all synchronized changes.
3. Press **q** to cancel or **C-c C-c** (`cf-emacs-remote-approve-save`)
   in the review to **replace the file without a backup**. A changed
   review, mismatched draft, refreshed session or newer revision requires
   another review. The helper does not run Emacs save hooks or coding
   conversion. The exact UTF-8 bytes in the draft replace the range.
4. After acknowledgment the session ends. The viewer retains its previous
   text until **r** reloads it. The detached draft becomes clean only if
   it still contains the saved text. Later input stays local. A missing
   reply may mean the rename already happened. Check the file before
   retrying. Closing the viewer after approval cannot revoke the write.

Only `--edit` accepts `S digest revision` followed by LF after an edit.
The helper checks the acknowledged BLAKE3 digest and revision, takes a
nonblocking advisory lock on the source and checks its identity and
timestamps. It creates an exclusive sibling file and streams the unchanged
prefix and suffix locally in 64 KiB blocks around the replacement.
Temporary space and host I/O may approach the entire file size. It syncs
the staged file, verifies its identity, size, ownership and mode, checks
the original descriptor and path again and publishes with `renameat`.
The final reply is `SAVED revision digest` followed by LF. Status 4
indicates a conflict or unavailable lock, 10 a refused target or mode
and 11 a staging or publication failure.

This path is for trusted directories and regular files owned and writable
by the helper account. It rejects final symlinks, multiple hard links,
special mode bits and group/world-writable parent directories without
the sticky bit. Metadata handling is shared with the local staging tool.
macOS copies metadata with `fcopyfile`. Linux rejects extended attributes
including ACLs it cannot preserve. The rename is atomic on a supporting
filesystem. A writer ignoring the advisory lock can still race the last
check and rename. Directory sync is best effort. Abrupt termination may
leave a sibling named `.emacs-range-*`.

Tests use disposable files. Coverage includes cancellation, stale approvals,
post-approval typing, missed acknowledgment, metadata checks, unchanged
surrounding bytes and both SSH command modes via a local stand-in.
The ARM64 Linux guest passed conditional reads, batched edits, lock
conflicts and reviewed saves on tmpfs and a temporary disk mounted
with the ext4 driver. The latter also verified that a failed save
preserved user extended attributes and the original file. This check
is conditional on filesystem support. The native Linux terminal editor
passed all 54 page tests, including draft recovery and ambiguous boundary
rejection with the local SSH stand-in. Separate machines remain untested.

### Asynchronous file insertion

Build the terminal or Cocoa editor with CMake. In an editable multibyte
text buffer with undo enabled, run `M-x cf-emacs-insert-file-async` after
loading `cf-emacs-refactoring`. To try the Elisp API from the checkout root:

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'async-file-insert)
  (cf-emacs-insert-file-async
   "README"
   (lambda (result)
     (if (integerp result)
         (message "Inserted %d characters" result)
       (message "%s" (error-message-string result))))))
```

The call returns a process. Use `M-x cf-emacs-cancel-file-read` from
any buffer to cancel a pending insertion, replacement or visit. The command lists
the operation, path and process name when several reads are active.
Elisp can pass the process to `(cf-emacs-cancel-file-read process)`
or keep using `delete-process`. Explicit cancellation discards queued
text and snapshot fragments before delivering one error to the callback.
Only the selected read is affected.

Setup errors signal immediately. The callback receives the character count
or an error object on completion. Moving point or switching buffers leaves
the destination fixed. Changes to the character tick, accessible bounds
or visited file name invalidate the result. Each delivery checks the
character tick and buffer liveness before indexing the payload. A stale
target or malformed stream stops the worker immediately and preserves
the failure reason. Temporary restrictions during delivery are allowed.
The editor checks the accessible bounds and visited name at commit time.
The target must still be live,
writable and undoable. A successful nonempty insertion takes one undo step.

The C++ helper `cf-read-file` reads regular local files in 64 KiB chunks.
For insertion it validates UTF-8 and keeps BOM, NUL, CR and LF. Emacs checks the
byte count and exit status before applying the edit. The worker compares
file identity, size and modification and status-change times at open and
after streaming, including a final lookup by path. This can detect a
replacement during the read. It cannot detect changes after the last check.

For both inserts and visits, the process filter receives raw bytes.
It passes a vector of unibyte strings to the C++ rope builder. The
builder copies from those strings directly into immutable leaves and
validates UTF-8 while indexing them on the editor thread. It retains
no pointers into Lisp strings after returning. The filter freezes at
most 1 MiB per fragment and flushes early at 1,024 pending strings
to bound the descriptor array for tiny reads. It reserves one byte of
lookahead until the declared end of the payload. A cut inside a scalar
moves back up to three bytes. Only the tail of a split delivery needs
a new string. A truncated final scalar fails the read.

On success the editor joins the fragments and shares the inserted
leaves with the new snapshot. The transaction locates the inserted
span inside that immutable result.
After the before-change hook, the editor checks that the destination
still accepts a multibyte insertion with undo. It grows the gap once
if needed. `emacs_rope_copy` seeks to the first leaf and walks consecutive
pages directly into the gap without allocating a file-sized Lisp string.
The normal replacement path handles markers, text properties, tree-sitter
updates and undo. Hooks see one insertion.

The gap write, hooks and root publication remain synchronous. Peak memory
still grows with file size because both the snapshot and buffer hold
the text. In three fresh macOS terminal processes per build using the
16 MiB mixed UTF-8 benchmark below, median peak resident memory fell
from 88.3 to 73.0 MiB (child ru_maxrss). Median completion sentinel time
fell from 5.47 to 1.34 ms. Total times varied, including a 352 ms outlier
on the first run after rebuilding. These measurements describe the
memory and final copy costs, not an end-to-end speed guarantee.

In a separate five-run comparison on macOS with the same 16 MiB input,
switching from decoded process strings to raw UTF-8 fragments reduced
median total insertion time from 75.9 to 64.8 ms and visit time from
83.0 to 59.0 ms. Median longest filter calls went from 4.50 to 4.09 ms
for insertion and 5.25 to 3.63 ms for visits. The insertion sentinel
rose from 1.20 to 1.37 ms. Smaller 128 KiB fragments triggered more
garbage collections and took longer overall on this machine.

A follow-up comparison removed the per-fragment Lisp string concatenation.
Across five fresh processes per operation and build, median peak resident
memory for insertion fell from 70.6 to 68.3 MiB and total time from 58.5
to 51.1 ms. For visits these figures went from 70.7 to 68.4 MiB and
66.7 to 51.5 ms. Process-wide GC counts fell from 13 to 10. The longest
insertion filter call did not improve (median 3.65 to 3.74 ms). An
earlier trial immediately after a rebuild took 418 ms overall. The
benchmark below now reports GC counts and time during the operation
separately from startup.

Rebuild the editor with the Lisp files. The capability requires both the
reader executable and native UTF-8 fragment support. Existing Elisp commands
and Chez scripts need no changes. Code using the private
`internal--snapshot-utf8-fragment` primitive should pass a vector of
unibyte strings and a byte limit to `internal--snapshot-utf8-chunks`.
It returns `[bytes-consumed character-count storage]`. Retain any
unconsumed bytes for the next call. Use the standard file commands for
new files, coding detection, remote paths and file name handlers.

### Cocoa file selection

On Cocoa, Command-O and Shift-Command-S start Open and Save As sheets.
The File menu follows these commands when `use-dialog-box` and
`use-file-dialog` are enabled. These commands return before selection.
Use `find-file` or `write-file` with an explicit path in scripts that
need the result immediately. The standard visit and write still run
synchronously after selection, including coding detection and hooks.
If the selected window or its buffer changes, Open visits the file
without selecting it. Save As writes the original buffer and cancels
if that buffer dies, changes its visited file or advances its modification
tick while the panel is open.

After loading `cf-emacs-refactoring`, use `M-x cf-emacs-open-file-panel`
on a visible top-level Cocoa frame. It starts a single-file sheet in
the local default directory, then uses the UTF-8 visit described below.
Switching to a different buffer or window during either step prevents the
command from selecting the result. The original frame is unavailable
for editing while its sheet is attached. Other frames remain usable.

Elisp callers that only need a path can supply a callback and an optional
local directory. Pass a basename as the optional third argument to
`cf-emacs-read-file-panel-async` for Save As. A canceled selection or
a deleted frame delivers nil.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'async-file-panel)
  (cf-emacs-read-file-panel-async
   (lambda (path) (when path (message "Selected %s" path)))
   "~/"))
```

Only one request can be outstanding per editor. Use
`cf-emacs-cancel-file-panel` to discard it. The AppKit completion
block copies the path without calling Lisp or keeping a Lisp pointer.
While the request is pending, an Elisp timer checks every 50 ms and
clears the request before calling the user callback. A busy editor can
delay delivery. Once the file read starts, panel cancellation no longer
affects it. The panel capability covers selection alone. The visit
command also needs `async-file-visit`.

The graphical suite uses real sheets for timer progress, duplicate
requests, dismissal and frame deletion. It supplies a temporary path
in place of an accepted selection to exercise the reader and window
policy. Manual confirmation of a file in the system picker remains
untested. The tests check the suggested Unicode name in a real Save As
sheet and simulate selection to verify the destination, save hooks and
stale buffer handling. The synchronous `ns-read-file-name` primitive
and the Chez protocol are unchanged.

### Asynchronous replacement from a file

Use `M-x cf-emacs-replace-from-file-async` to replace the accessible text
of a writable Unicode buffer with undo enabled. This command makes one
ordinary edit, retaining the visited name, saved version and output
coding. A narrowed buffer keeps the surrounding text. Supply an
existing regular local UTF-8 file. The reader uses the signature and
line ending rules of asynchronous visits below. Cancel through
`M-x cf-emacs-cancel-file-read` or the returned process.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'async-file-replace)
  (cf-emacs-replace-from-file-async
   "README"
   (lambda (result)
     (if (integerp result)
         (message "Inserted %d characters in the changed range" result)
       (message "%s" (error-message-string result))))))
```

Zero inserted characters covers a pure deletion or identical input.
An identical read leaves the modification tick and undo history alone.
Existing Elisp and Scheme code requires no migration. The synchronous
`insert-file-contents` API and standard revert behavior are unchanged.

The worker verifies and decodes the file outside the editor. The
process filter freezes at most one MiB per fragment on the editor
thread. C++ compares each fragment against the immutable source at
the same byte distances from the start and end. This end alignment
uses the worker's decoded size and handles shifted suffixes. Both
counts exclude incomplete scalars. The filter drops matching prefix
blocks and remembers only source coordinates for complete suffix
matches. A later mismatch can put those runs inside the changed
range. At EOF the reader clips overlapping matches and shares those
runs through detached slices. A single snapshot transaction splices
the changed text and preserves markers outside the change.

Delivery stops on a changed character tick or a killed target. Before
commit the reader checks the worker's file version against the path,
the accessible range, visited name and captured revision. The ordinary
transaction checks the revision again and rolls back on hook failure.
As with visits, changes after the final file check can race publication.
Two widely separated edits still replace their entire intervening
range. Pipe traffic and indexing scale with input size. The final stat,
fragment assembly, edit hooks and publication run on the editor thread.

Load `test/core/file-async-benchmark.el` in a fresh Terminal process
with `-Q --batch`. Run `(core-benchmark-file-replace 100 nil)` for
synchronous REPLACE and `(core-benchmark-file-replace 100 t)` for the
asynchronous command. Each run changes one ASCII character at the
midpoint of a UTF-8 DOS file with one Han character per line. These
macOS results show median wall time over three trials and the largest
interval between 1 ms timer samples including launch and completion.
They measure event loop availability during a batch read. Interactive
key-to-display latency and GPU presentation require separate tests.

| Decoded MiB | Sync total ms | Async total ms | Sync worst interval ms | Async worst interval ms |
| ---: | ---: | ---: | ---: | ---: |
| 16 | 6.831 | 35.963 | 7.296 | 4.095 |
| 100 | 38.647 | 209.471 | 38.901 | 4.571 |

#### Comparing pipe output before allocating strings

After the version header the private replacement filter can ask the
process to compare its next binary delivery with the immutable base
snapshot. The process owns a traced Lisp reference and two byte counts.
Changing filters, closing the process or consuming a read clears that
request. The C++ matcher borrows bytes only during comparison. It checks
every byte across leaf boundaries at both possible offsets, aligned
with the beginning and end of the decoded stream.

When an entire delivery of at least 4096 bytes matches on Unicode scalar
boundaries, the private filter receives the length, scalar count, source
offset and matching sides. It can advance the prefix or extend a shared
suffix without allocating a payload string or indexing a duplicate
fragment. A change between matching sides still needs an exact partial
comparison. Any earlier pending bytes must decode completely before the
matched run. Adjacent references to the same source range are coalesced.
Short reads, split scalars and changed data follow the ordinary string
and fragment path. A wrapper installed with `set-process-filter` keeps
receiving strings. No public Elisp or Scheme interface changes.

The following comparison uses the same executable for both runs. Load
`test/core/file-async-benchmark.el` with `-Q`, using batch mode for
Terminal and a fresh window for Cocoa. Each benchmark performs three
replacements in a 100 MiB document. Collection counts and GC time are
medians inside the timed region, excluding the explicit collection
before each trial. No GC settings are changed.

```elisp
(let ((standard-output 'external-debugging-output))
  (cl-letf (((symbol-function 'internal--process-match-next-output) #'ignore))
    (core-benchmark-file-replace 100 t))
  (core-benchmark-file-replace 100 t))
```

| Editor | Delivery | Median ms | Worst timer interval ms | Collections | GC ms |
| --- | --- | ---: | ---: | ---: | ---: |
| Terminal | Strings | 191.269 | 4.399 | 33 | 92.775 |
| Terminal | Matched runs | 81.298 | 1.394 | 0 | 0.000 |
| Cocoa | Strings | 960.617 | 5.575 | 200 | 829.630 |
| Cocoa | Matched runs | 98.423 | 1.388 | 0 | 0.000 |

The separate `bench-cocoa-replace` workload measured 104.728 ms median
asynchronous wall time and 0.710 ms median key queue time, compared
with 980.338 ms and 0.814 ms at 0da2cd8cccd. All 24 presentations were
skipped in the occluded session. The full file still crosses the pipe.
Results depend on delivery boundaries and how much text matches.
Heavy edits and fragmented reads can still generate significant GC work.

### Asynchronous file visits

Run `M-x cf-emacs-find-file-async` to open an existing local UTF-8 file
or a UTF-16 file with a byte order mark.
The command selects the result only if the original window is still
selected and shows the same buffer. Elisp callers can handle completion
without selecting a window:

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'async-file-visit)
  (cf-emacs-find-file-async
   "README"
   (lambda (result)
     (if (bufferp result)
         (message "Opened %s" (buffer-name result))
       (message "%s" (error-message-string result))))))
```

The return value is a process cancellable with `cf-emacs-cancel-file-read`
or `delete-process`, except when a visiting buffer already exists. In that case the callback runs
immediately and the function returns the buffer. If another visit wins
the race during a successful read, the callback receives that buffer
with its edits intact. Neither path reloads a visiting buffer.

For a new visit, the editor loads the detached Rope into an empty
buffer and shares its leaves with the first snapshot. The load
leaves no undo record. Before running file hooks it compares the size,
inode, device and nanosecond modification and status-change times with
the worker's header. This also checks for replacement after worker exit.
A failed check discards the unpublished buffer. Changes after that check
remain subject to ordinary visited-file modification checks.

UTF-8 visits recognize one leading signature and use LF in the
buffer for uniform CRLF or CR files. A second U+FEFF remains text.
Mixed endings stay literal under Unix coding, including a final lone CR.
Files without line endings default to Unix coding. The worker checks
the whole file for consistency before converting CRLF or CR. A bare LF
or a combination of a lone CR and a CRLF pair lets it stop inspecting
early. A CR at the end of a block remains undecided until the next byte
or EOF. The worker reuses its first read (up to 64 KiB) as the start of
the payload. Further probes use pread, leaving the sequential offset
intact. Uniform CRLF and CR files can still require two passes beyond
that first block. Every payload goes through UTF-8 and version checks.
The header reports both disk and decoded sizes.

In a macOS comparison of the worker alone, seven timed runs per build
after a warmup used 32 MiB inputs with output redirected to /dev/null.
Median time for repeated `a\r\nb\r` fell from 39.3 to 21.8 ms. For
80-byte lines the CRLF case went from 51.0 to 40.9 ms, CR from 45.4
to 31.0 ms and LF from 22.0 to 21.0 ms. These numbers exclude pipe
backpressure, snapshot construction and buffer publication.

Elisp that inspects the first character or counts CRs after an async
visit should read `buffer-file-coding-system` instead. Use
`coding-system-eol-type` for the line ending and `coding-system-base`
for the signature variant. To work with the original UTF-8 characters,
use `cf-emacs-insert-file-async` in a scratch buffer. Snapshot offsets
and Scheme scripts see the decoded buffer text.

Visits bypass format decoding and `after-insert-file-functions`. Major mode selection,
read-only handling, local variables and `find-file-hook` use the normal
visit path. If a hook signals an error, the callback receives the error
and the buffer stays available to preserve any edits. Path lookups,
buffer publication and mode hooks still run on the editor thread.
Rebuild the editor and reader together for the new header format.
The callback signature and the Scheme protocol are unchanged.

### UTF-16 visits, snapshots and replacements

The reader recognizes an initial FF FE or FE FF on visits, detached
snapshot reads and replacements. It skips exactly one signature. A
second U+FEFF is text. An odd byte count or unpaired surrogate fails
the read before publication. Literal `cf-emacs-insert-file-async` keeps
its UTF-8 contract. Use ordinary file reading with an explicit coding
system for BOM-less UTF-16. No heuristic distinguishes it from UTF-8.

The worker decodes the same open descriptor twice using the streaming
decoder in `src/core/unicode-stream.hpp`. The first pass computes the
exact UTF-8 payload length and counts CR, LF and pairs across blocks.
Only uniform CR or CRLF becomes LF. The replay delivers bounded blocks
through the existing UTF-8 snapshot channel. Reads can therefore take an
extra scan before the first text arrives. Both passes run outside the
editor. The worker checks the decoded size, EOF, file identity and version.
The header still records the original disk length for conflict checks.
The decoded byte count can exceed the disk size for Han text. The editor
bounds it by three bytes per UTF-16 unit after the signature.

Rebuild both helpers, the editor and service Lisp together. Existing
Elisp callbacks and Scheme snapshot coordinates are unchanged. Elisp
code that assumes every successful async visit uses UTF-8 should inspect
`buffer-file-coding-system` for the actual encoding and byte order.

### Asynchronous local saves

After rebuilding the editor and its helpers, load `cf-emacs-refactoring`
and run `M-x cf-emacs-save-buffer-async` in a modified buffer visiting
an existing local Unicode file. The command saves the entire buffer even
when narrowed. The normal `C-x C-s` binding is unchanged.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'async-file-save)
  (cf-emacs-save-buffer-async
   (lambda (result)
     (if (eq result t)
         (message "Save committed")
       (message "%s" (error-message-string result))))))
```

Setup errors signal immediately. The return value is a process. Cancel a
pending write with `M-x cf-emacs-cancel-file-save` in the source buffer
or one of its indirect views. Elisp callers can still use `delete-process`
on the returned worker. A second request on the same buffer is refused
until completion. The callback receives t on success or a
condition on failure. Capture the source buffer yourself if the callback
needs it. A successful save can already have new unsaved changes from
`after-save-hook`.

The editor runs newline handling, `before-save-hook`, VC preparation,
backup naming and retention prompts synchronously. Preparation edits
survive cancellation. The native nonblocking pipe sends immutable UTF-8
leaves to `cf-stage-file`. Before each write, the editor checks the
source buffer's lifetime and character tick. An edit or killed buffer
closes the pipe on the next writable event, even when modification
hooks are inhibited. The worker requires `--bytes=N` after the staging
paths and version arguments and before any `--coding` option. It checks
the input length before sealing or starting a backup. The count covers
the entire widened buffer before signature and line-ending conversion.
Short or excess input produces exit status 6. If all bytes have already
been delivered, the final version checks still prevent a stale commit.

Rebuild the editor, Lisp and helper together. Ordinary snapshot pipes
for Chez and other consumers still deliver the captured version after
a source edit. The save-specific primitive is
`internal--process-send-current-snapshot`. In three macOS pipe trials
a child echoed the first bytes of a 16 MiB snapshot while the editor
changed the source on the first reply. The child received 80 KiB on
the save path and the full 16 MiB on the ordinary path. The exact
cutoff depends on pipe capacity and scheduling.

The worker writes the new text and any backup in private directories
beside their respective destinations. It preserves
metadata and calls fsync on each file. Only the editor publishes files.

Backup naming uses `find-backup-file-name`, including numbered versions
and `backup-directory-alist`. The worker reads the original through the
descriptor checked at startup. On macOS it first tries a same-volume
copy-on-write clone with ACLs. Otherwise it copies at most 64 KiB per
read, bounded by the original size. The editor checks the full snapshot,
path, permissions, identity, size and nanosecond modification and status
change times. A new backup name must still be free. An existing backup
must be an unchanged, owned, singly linked regular file. If a required
backup cannot be installed, the save fails without falling back to a
different backup location.

The editor installs the backup first and rechecks both the installed
backup and the original before replacing the visited file. These are
separate renames. A late conflict can leave a completed backup beside
the unchanged original. Only after the main rename does the editor update
the visited file identity, mark the buffer saved and backed up, prune
approved versions that still match their recorded metadata, and run VC
and post-save hooks. Post-save hook errors are reported separately.

Editing during a save, killing the buffer, changing the visited path,
or a detected conflict prevents publication. Even a permissions change
can require revisiting the file. The final checks and rename are separate
system calls. An unrelated writer can still race the last check. A change
detected just after rename reports an error and leaves the buffer dirty.
The containing directory is not synced for crash durability. An abrupt
editor exit can leave a private `.cf-save-*` directory beside either file.

Use `save-buffer` for new files, links, remote paths, indirect buffers,
custom writers, annotations or format conversion. This command supports
owned, writable, singly linked regular files. It accepts `utf-8`,
`utf-16le` and `utf-16be`, each with an optional `-with-signature` and
an explicit `-unix`, `-dos` or `-mac` suffix.
The `undecided` variants are written as UTF-8 without a BOM.
A conflicting `save-buffer-coding-system` override requires ordinary
saving. Changing the effective encoding during a save aborts publication.

The editor sends the immutable text unchanged. The worker emits the
signature once, even for empty buffers, and converts LF to the selected
ending. Backup bytes stay unchanged. The rope caches LF totals per leaf,
page and root. The editor can verify the encoded size, including every
extra CR in DOS output, without scanning the full snapshot again.

The low two coding bits select LF, CRLF or CR. Bit 2 enables the
signature. Bits 3 and 4 select little- and big-endian UTF-16 exclusively.
Both clear means UTF-8. The UTF-16 writer validates pipe blocks before
passing complete scalars to the same encoder used for synchronous saves.
It holds at most four trailing bytes between reads. Before rename the
editor derives the disk length from the Rope's UTF-16 offset at the end
of the snapshot, adding a unit for the signature and one per LF for DOS,
then accounting for two bytes per unit. The backup retains its original
encoding even when the buffer changes coding before the save starts.

Special permission bits are rejected. macOS uses copyfile metadata
copying. Linux refuses extended attributes. On Linux 6.12 tmpfs an
equal-length rewrite with restored mtime could also retain ctime within
a single coarse clock tick. This let the original, a staged file or a
backup change undetected. Linux CMake builds now watch fresh local
versions with inotify until the tick advances. The editor checks the
queue directly before saving. Events invalidate the guard even after
its descriptor closes. Setup failures prevent async replacement or
pruning of the affected file. A timer normally retires the watch after
100 ms. The worker waits for a fresh stage's tick to pass before
reporting its version, with a bounded wait and a watch on the private
staging directory. The editor does not sleep for this check.

These checks complement the metadata comparisons. They cannot detect
changes before watch registration or protect against every filesystem's
timestamp granularity. Existing public Elisp and Chez calls require no
signature changes. Advice on the internal `find-file-noselect-1`
should accept and forward its new optional trailing ctime argument.

### Measuring backup and read latency

To isolate backup costs, this command replaces a temporary 32 MiB file
with four bytes, checks both resulting sizes and cleans up. Launch time
ends when the save returns a process. Total time ends at callback delivery.
The file creation and initial visit are outside the measurement.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/file-async-benchmark.el \
  -f core-benchmark-file-backup
```

To measure a 16 MiB mixed UTF-8 read from the checkout root:

```sh
(
  input=$(mktemp) || exit 1
  trap 'rm -f "$input"' EXIT
  python3 -c 'import sys; sys.stdout.buffer.write(("aaaaaaaa中😀\n".encode()) * 1048576)' > "$input"
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/file-async-benchmark.el \
    -f core-benchmark-file-read "$input"
)
```

Replace `core-benchmark-file-read` with `core-benchmark-file-visit` to
measure a visit including mode initialization in a fresh process.
Compare several fresh runs. The longest filter call measures a single
delivery, the sentinel includes the final edit, and total time includes
launch, I/O, decoding and garbage collection. These timings do not measure
frame presentation or all delays between event loop iterations.

### Chez scripts

Run the following from the checkout root in an editable text buffer
with undo enabled. Set `cf-emacs-chez-program` to the absolute executable
path if Chez is installed under a name other than chez or chezscheme.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'chez-snapshot)
  (cf-emacs-chez-edit (expand-file-name "tools/chez/trim.ss")))
```

Only run trusted local scripts. They execute with your account permissions.
`cf-emacs-chez-edit` sends the entire accessible region, including unsaved
text. The host streams plain text to stdin as UTF-8 without newline
conversion. CR, LF,
NUL and a leading U+FEFF count as ordinary characters. The library
`tools/chez/cf/snapshot.sls` preserves that leading character and writes
escaped JSON. Keep the `cf` directory beside the example scripts when
copying them. Existing standalone scripts can keep their wire format.
Raw bytes, surrogates and characters outside Unicode are rejected.
One process
per request binds the reply to the original buffer, character modification
tick and narrowing. Stdout must contain one JSON array of edits in ascending
order, for example `[[0,1,"A"],[3,4,""]]`. Each triple gives a zero-based
start, exclusive end and replacement string. Count Unicode characters from
the accessible start, including combining marks separately. Empty ranges
insert text. Overlap, stale replies, invalid ranges and process failures
reject the batch. The optional callback receives an edit count or error object.
Stdout is parsed as strict UTF-8 JSON. Diagnostics on stderr are separate.
When waiting for an exited child with `accept-process-output`, Emacs
drains its remaining output and dispatches pending exit notifications
even if another descriptor is readable. This avoids starving a completion
callback when stderr is still pending. The extra notification pass does
not run for waits restricted with `JUST-THIS-ONE`.
Concurrent callbacks can arrive in either order.

Check `(cf-emacs-capability-p 'async-snapshot-input)` for nonblocking
input delivery. When available, the command returns with the input queued.
Let the event loop run and use the callback for completion. The returned
process owns its stdin until EOF.
Replies from a child that exits before all bytes reach the pipe are
discarded. A successful write only confirms that the pipe accepted the
data. The host cannot tell how much the script actually read.

Use **M-x cf-emacs-chez-cancel** in the source buffer to stop a pending
edit, line edit or review. Choose one when several are running. From
Elisp, pass the process returned by the command to
`(cf-emacs-chez-cancel process)` in the same buffer. Omitting the process
requires exactly one matching request. The callback receives
`(error "Chez request cancelled")` once, even if valid JSON had already
arrived before cancellation. A finished request cannot be cancelled.
This does not roll back external effects of the script. Peer requests
remain independently managed by `cf-emacs-peer-close`. Existing callers
can keep using `delete-process`. No Scheme protocol changes are required.

The macOS and Linux terminal builds passed the Chez integration tests.
On ARM64 Linux, `core-snapshot-pipe-broken` kept the child alive with
stdin closed to exercise the SIGPIPE handling path. A separate test
cancelled a blocked four-million-byte line request and ran another
line edit successfully. Other builds fall back to
`process-send-string` if the native writer is unavailable. Snapshot
capture, JSON parsing and edit application still run on the editor thread.
The native writer streams leaves without flattening the rope. Plain string
inputs still require a defensive copy.
The `cf-chez-backpressure` integration test gates a four-million-byte
reader on an Emacs timer. With a live snapshot it checks that starting
the script allocates fewer string characters than a full text copy.

### Reviewing proposals

After loading `cf-emacs-refactoring`, run `M-x cf-emacs-chez-review` on
a trusted local script such as `tools/chez/trim.ss`. A prefix argument
selects the same lines as `cf-emacs-chez-edit-lines`. The script sees
unsaved text and retains normal process permissions, including file
access. Review controls only the edits returned through stdout.

Each nonempty reply opens its own read-only review without selecting
the window. In that window, move with **n** and **p**, toggle an edit
with **SPC**, apply checked edits with **a**, or discard with **q**.
Large proposals show 100 edits per page. **n** and **p** cross page
boundaries. Use **[** and **]** for the previous and next page, **j**
for a one-based edit number and **C** for the next conflict, wrapping
at the end. Ordinary text search covers only visible text on the rendered
page, excluding omitted characters. The header
shows the visible range and total number selected for a paged proposal.

**Preview, check and apply use the selection across all pages**, including
edits on pages you have not visited. Conflicts start unchecked, other
edits checked. Changing pages preserves the selection and check result.
Changing a checkbox invalidates a running or completed check.

Each pair of rows shows the original and proposed text in JSON quotes
with up to 24 nearby characters on each side within the starting line.
For removed, added or conflict text longer than 256 characters, the
overview quotes the first and last 128 separately. The count between
quotes gives the number of omitted characters. Press **d** for the full
quoted comparison of this edit, even if unchecked, and **q** to return.
The detail buffer freezes the checkbox at opening. Opening details
preserves check results. Preview, check and apply always use complete text.

Line numbers start at one. The half-open character offsets start at
zero relative to the accessible snapshot. Each row pair describes an
independent change against that snapshot, even on a shared line.
Check dependencies between edits before accepting only a subset.

The callback in `(cf-emacs-chez-review script lines callback)` receives
a review buffer instead of displaying it, 0 for no changes, or an error
object. Existing direct edit commands and the Scheme protocol are unchanged.
Elisp callers can create a proposal without launching a process.

```elisp
(require 'cf-emacs-review)
;; In a writable text buffer with undo enabled.
(let* ((snapshot (cf-emacs-buffer-snapshot))
       (review (cf-emacs-review-edits snapshot [[0 0 "Proposed heading\\n"]])))
  (when (bufferp review) (pop-to-buffer review)))
```

Use `(cf-emacs-capability-p 'edit-review)` to check native support.
`(cf-emacs-snapshot-text snapshot start end)` copies just the requested
character range from the rope. Omit both offsets for a full copy. Review
creation validates the full proposal and retains its base snapshot, edits,
conflict labels and a selection bit per edit. Only the visible page has
formatted text and a position index. Opening details formats the complete
edit on the editor thread and can still be expensive for large edits.
Source changes invalidate outstanding replies
and open proposals. Applying a selection checks the source again and
creates one undo step. Concurrent proposals do not rebase automatically.
This is local review with independent selections, without remote sessions
or isolation for script side effects.

For 10,000 lines of `"x \n"` with one space deletion per line, three
macOS terminal runs gave a median 70.0 ms to open the original full
review versus 0.49 ms for the first page. The review buffer went from
461,490 to 4,020 characters. These times include building the selection
and formatting text, excluding JSON parsing, edit validation, redisplay
and committing the selection.

For one replacement of 4 MiB of ASCII `a` with 4 MiB of ASCII `b`,
the overview shrank from 8,388,643 to 643 characters. With the same
timing boundaries, three runs gave median opening times of 9.8 ms
before abbreviation and 0.024 ms after it. This measures overview
creation only. The proposal still holds all 4 MiB of replacement text.

### Detached snapshot branches

Use **v** in a review to inspect the full accessible text with all
checked changes applied together. Point follows the start of the
current edit, adjusted for earlier checked edits. **q** closes the
read-only preview and returns to the review. Each preview freezes its
selection. Reopen it to inspect a different selection. Even a stale
proposal can be inspected, but applying it still requires a current
source snapshot.

Elisp can use `(cf-emacs-review-snapshot)` in the review buffer to
obtain the candidate without displaying it. With the `snapshot-branch`
capability, derive additional versions directly from any captured root.

```elisp
(require 'cf-emacs-snapshot)
(let* ((base (with-temp-buffer
               (insert "a中b")
               (cf-emacs-buffer-snapshot)))
       (one (cf-emacs-snapshot-branch base [[1 2 "😀"]]))
       (two (cf-emacs-snapshot-branch one [[3 3 "!"]])))
  (mapcar #'cf-emacs-snapshot-text (list base one two)))
;; => ("a中b" "a😀b" "a😀b!")
```

Offsets refer to the parent version. The branch has no live source,
so `cf-emacs-snapshot-current-p` returns nil and `cf-emacs-apply-edits`
rejects it. Use the original review to commit. Existing Scheme scripts
and direct edit commands require no changes.

The C++ builder retains unchanged leaves and reads the resulting byte
and character counts from the index. It leaves pending source edit
history intact. In one local test replacing the middle ASCII character
of a million-character buffer with an emoji allocated 32,771 new rope
text bytes. This excludes index data, temporary storage and Lisp objects.
Opening **v** also copies the entire candidate into a separate gap buffer.
The branch itself needs no preview buffer, file or undo history.

### Local editing sessions

With `(cf-emacs-capability-p 'local-peer)`, one editor can host multiple
independent local sessions on a buffer. Each session captures the
accessible region at open time and starts at point relative to that
region. Its cursor, revision, detached text and pending Chez processes
belong to that session. Opening and editing do not move the user's
point or record source undo entries.

Evaluate the following in a writable text buffer with undo enabled.
It inserts a heading on a private branch, revises part of that heading
and displays one combined proposal.

```elisp
(require 'cf-emacs-peer)
(let ((peer (cf-emacs-peer-open "heading")))
  (unwind-protect
      (progn
        (cf-emacs-peer-move peer 0 0)
        (cf-emacs-peer-edit peer 1 [[0 0 "Draft title\n"]])
        (cf-emacs-peer-edit peer 2 [[0 5 "New"]])
        (pop-to-buffer (cf-emacs-peer-review peer 3)))
    (cf-emacs-peer-close peer)))
```

Use `cf-emacs-peer-revision`, `cf-emacs-peer-cursor` and
`cf-emacs-peer-snapshot` to inspect a session. Pass the revision you
read when submitting a move or edit. Each successful operation returns
the next revision, including an empty edit batch. Edits are ascending
character ranges relative to that revision. The cursor follows inserted
text at its position and moves to the end of a replacement covering it.
Failed validation leaves the entire previous state intact.

`(cf-emacs-peer-chez peer revision script callback t)` sends the virtual
cursor's logical line to a trusted local Chez script. Omit the final
argument to send all branch text. Existing scripts need no protocol
changes. The returned process runs asynchronously. The callback receives
a new revision or an error object. If another operation advanced that
session before the response arrived, the old response is rejected.
Closing a session cancels its pending processes.

Each revision tracks the runs of original text still present alongside
the rope. Review copies the changed ranges between these runs, combining
adjacent changes and changes inside prior insertions. This preserves
separate review choices for distant edits. The map is scanned once per
batch and can grow with the number of disjoint edits. A frozen review
remains usable after the session advances or closes. Changes to the live
source prevent review or application against the old base. Applying one
proposal therefore invalidates its siblings on the same base.

These sessions run inside the editor. Trusted Elisp and local Chez
programs retain their normal process permissions. Network transport,
remote execution and automatic conflict resolution remain open work.

### Local peer pipe protocol v1

The `peer-pipe` capability connects a trusted local child to a private
session. After loading `cf-emacs-refactoring`, use `M-x cf-emacs-peer-run`
or evaluate the following from a local buffer in the repository root.

```elisp
(cf-emacs-peer-run '("python3" "-I" "tools/peer/clean_line.py"))
```

The example uses only the Python standard library. It reads the line at
the virtual cursor in chunks, trims trailing spaces and tabs, then
normalizes the body to NFC. A replacement must fit in one request.
Existing Chez scripts and the local Elisp session API are unchanged.

The editor launches the argument list directly. It opens no listening
socket. Each process gets one session over its stdin and stdout. The
process runs with the user's permissions and can request the entire
accessible region including unsaved text. The protocol exposes no
command to execute Lisp, start a checker or apply edits to the source.
This limits the protocol surface only. It does not sandbox the program.

The child writes one UTF-8 JSON array followed by LF to stdout, flushes,
then reads one reply from stdin before writing again. Each frame,
including LF, is at most 65,536 bytes. Write diagnostics to stderr.
Sequence numbers start at 0 and increase by one per request. After the
handshake use the revision returned by the last reply. Character offsets
are zero-based relative to the current branch, with exclusive ends.

| Child request | Result value |
| --- | --- |
| `[0,"hello",1]` | `null`, initial revision 0 |
| `[id,"line",rev]` | `[start,end]` of the cursor line, including any LF |
| `[id,"read",rev,start,end]` | Text, up to 8,192 characters |
| `[id,"move",rev,offset]` | `null`, cursor and revision updated |
| `[id,"edit",rev,[[start,end,text],...]]` | `null`, ascending batch staged, revision advanced |
| `[id,"submit",rev]` | `null`, final reply |

Replies have the form `[id,revision,cursor,characterCount,value]`.
Read the last reply and exit successfully. A clean exit after submission
and delivery to the pipe lets the host create a frozen review against
the original source. A stale revision, invalid frame, unfinished session,
nonzero exit or changed source discards the proposal. No partial batch
is written to the source. The nonblocking writer holds one reply per
child and keeps stdin open between replies. Existing one-shot snapshot
writers still close stdin at EOF.

The optional second argument to `cf-emacs-peer-run` receives a review
buffer, 0 for no proposed edits or an error object. Without a callback
the editor displays the result. Cancel using `delete-process` on the
returned process or the process list. There is no automatic timeout.
The CMake test `editor.peer-pipe` exercises two concurrent clients,
fragmented UTF-8, backpressure, cancellation, bad frames and stale
versions. It skips when Python 3 or native pipe support is absent.

### Multiplexed peer pipe protocol v2

The `peer-multiplex` capability lets a trusted child interleave work
on several host-selected sessions. Each session has a private cursor,
revision and branch. The existing v1 command, Elisp session API and
Chez scripts keep their original behavior.

Use `M-x cf-emacs-peer-run-many` to compare two alternatives on the
current buffer. From the repository root enter

```sh
python3 -I tools/peer/clean_line.py --compare
```

The example trims trailing whitespace in session 0. Session 1 also
normalizes the line to NFC, unless that would duplicate session 0's
result. Select a proposal with **RET** in `*Peer proposals*`. Applying
one alternative invalidates outstanding proposals on the same source.
The example assumes both sessions started on the same line.

For an explicit set of buffers, call
`(cf-emacs-peer-run-many command buffers callback)`. Supply a vector
of 1 to 16 live buffers. A repeated buffer gives independent alternatives.
Each slot grants access to that buffer's accessible text, including
unsaved changes. Only supply buffers the program may read. The protocol
does not enumerate other buffers or accept a path to open. As with v1,
the child itself runs with the user's local permissions.

Use the same UTF-8 JSON framing, 65,536-byte limit and sequential
round trips as v1. Send `[0,"hello",2]`. The reply is
`[0,[[slot,revision,cursor,characterCount,null],...]]` in host order.
Slots start at zero. Send `[id,"batch",requests]` with consecutive
round IDs starting at 1. Each nonempty round can address a subset of
slots, at most once per slot. Use v1 operations with the slot in place
of the request ID. Successful reads share a limit of 8,192 characters
per round. Two optional v2 forms reduce round trips.

- `[slot,"line",rev,limit]` returns `[start,end,prefix]` for the cursor
  line. The limit is 1 to 8,192 characters. The full line bounds include
  any LF. The prefix starts at `start` and only the returned characters
  count toward the round limit. Use `read` for any remainder.
- `[slot,"submit",rev,edits]` applies one validated edit batch to the
  private branch and seals it at the new revision. Invalid edits leave
  that slot open at its prior revision. The editor still requires a
  clean exit and manual review before changes reach the source.

For example, after hello, read both cursor lines with up to 4,096
characters each. Assuming slot 0 starts with the character to replace,
submit one edited branch and discard the other.

```json
[1,"batch",[[0,"line",0,4096],[1,"line",0,4096]]]
[2,"batch",[[0,"submit",0,[[0,1,"A"]]],[1,"discard",0]]]
```

The Python example falls back to separate operations if an older v2
host rejects both line prefixes. That probe adds one round on old hosts.
If a combined submission exceeds the frame limit, it sends trims
separately before normalization. Each replacement must still fit a
single frame. Existing v1, Elisp and Scheme clients need no changes.

#### Chez peer client

Use `M-x cf-emacs-chez-peer` with a trusted local script such as
`tools/chez/trim-cursor.ss`. It asks for logical line bounds and reads
backwards from the end in pages of at most 8192 characters. It proposes
trimming spaces and tabs before the line ending. The branch is private
until you accept its review. To grant access to more buffers, pass them
explicitly. The executable is selected by `cf-emacs-chez-program` or PATH.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'chez-peer)
  (cf-emacs-chez-peer (expand-file-name "tools/chez/trim-cursor.ss")
                      (vector (current-buffer) (get-buffer "notes"))))
```

Use a live buffer for each slot. With a third argument, the callback
receives the same result as `cf-emacs-peer-run-many`. Cancel with
`delete-process`. A script runs with the user's local permissions and
can read unsaved accessible text. Review each submitted slot separately.
Existing snapshot scripts using `(cf snapshot)` still use
`cf-emacs-chez-edit` or `cf-emacs-chez-review` unchanged.

The library `tools/chez/cf/peer.sls` uses only the v2 pipe. Put the
script beside `trim-cursor.ss` or add `tools/chez` to Chez's library
directories. Call `peer-connect` once. It returns a vector of immutable
views. Each argument of `peer-round` is a vector containing a view,
an operation symbol and its arguments. Results are views in request
order. Use the returned view after a move or edit. Reusing the old
view sends its original revision. Check `peer-error` before using
`peer-value`. A stale or invalid operation can coexist with successful
operations on other slots.

This one-slot example reads the virtual cursor's position and submits
an insertion for review. Reserve stdout for protocol traffic.

```scheme
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer))
(define (one request)
  (let ((view (vector-ref (peer-round request) 0)))
    (when (peer-error view) (error 'peer (peer-error view)))
    view))
(define base (vector-ref (peer-connect) 0))
(define at (peer-cursor base))
(define position (one (vector base 'utf16-position at)))
(write (peer-value position) (current-error-port))
(one (vector position 'submit (vector (vector at at "中"))))
```

The v2 operations `utf16-position` and `utf16-at` use the same Rope
index as Elisp. The first takes a character offset and returns
`[line,column]`. The second takes a line and UTF-16 column and returns a
character offset. All coordinates start at zero in the current branch.
LF ends the line and CR counts as one unit. A split surrogate pair or
out-of-range coordinate yields the slot error `invalid`. These queries
consume no text budget. Older v2 servers reject these operations.
`peer-slot`, `peer-revision`, `peer-cursor` and `peer-size` expose the
remaining reply fields. The service has no operations for enumerating
windows, launching arbitrary editor processes or opening paths.

#### Resident Chez commands

A trusted script can load its libraries once and handle repeated
commands in one external Chez process. Load `cf-emacs-refactoring`,
run **M-x cf-emacs-chez-start** on `tools/chez/editor.ss`, then use
**M-x cf-emacs-chez-call** in the source buffer. Choose `trim-line`
or `duplicate-line`. Press `a` in the review to accept it. Run
**M-x cf-emacs-chez-stop** to cancel a command or end the session.
Each worker handles one command at a time. With several workers the
interactive commands prompt for the process. See
[Scheme editor operations](#scheme-editor-operations) for window
navigation, file insertion and process output.

To bind a key in an init file, replace the script path below. Set
`cf-emacs-chez-program` to the local executable if needed. CMake's
`EMACS_CHEZ_EXECUTABLE` selects the interpreter for tests only.

```elisp
(require 'cf-emacs-refactoring)
(defvar my-chez-worker nil)
(when (cf-emacs-capability-p 'chez-worker)
  (setq my-chez-worker
        (cf-emacs-chez-start (expand-file-name "tools/chez/editor.ss" "~/src/emacs/")))
  (keymap-global-set "C-c t"
                     (lambda () (interactive)
                       (cf-emacs-chez-call my-chez-worker "trim-line"))))
```

Startup is asynchronous. `(cf-emacs-chez-commands process)` returns
nil during startup and a vector of command names afterwards. The
optional startup callback receives `(process names-or-error)`. It can
dispatch immediately. Pass the intended buffer explicitly when calling
from a callback. The current buffer may have changed.

`(cf-emacs-chez-call process name buffers callback resources)` uses
the same optional arguments and result vector as `cf-emacs-chez-peer`.
Busy workers and unknown names signal a user error before dispatch.
Each call captures fresh snapshots, virtual cursors and optional
[read-only resources](#read-only-peer-resources). A command can read
unsaved accessible text in all its slots. The script runs with your
account permissions and can remember anything it has already read.
Use a separate process for each trust boundary. No code runs in Chez
unless the host launches a script.

A worker script imports `(cf peer)` and registers named handlers.
Here is a two-command subset of `tools/chez/editor.ss`. Keep the
entire `cf` directory next to the script, including `editor.sls`.

```scheme
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf peer) (cf lines))

(peer-serve (cons "trim-line" trim-lines)
            (cons "duplicate-line" duplicate-lines))
```

A handler receives a vector of views with the same operations as
[the v2 client](#chez-peer-client). Seal every slot and
return normally. The return value is ignored. Old views expire when
the handler returns. `trim-line` pages backwards across long suffixes.
`duplicate-line` uses indexed line bounds and a host-side copy, so the
8192-character read limit no longer limits line length. It preserves
LF or CRLF and inserts LF before a copy of an unterminated last line.
Existing `peer-connect` and snapshot scripts need no changes. Restart
a resident worker after updating its Scheme libraries.

The startup and command deadlines are each `cf-emacs-chez-timeout`
seconds (default 15), enforced by the editor event loop. Idle workers
have no deadline. A Scheme exception between rounds discards all pending
proposals for the call and reports one error. The worker can serve the
next call. Scheme state and external effects are not rolled back.
Cancellation, exit before completion, a deadline or a protocol error
closes the worker and releases its pending branches. No call is replayed.
Reviews completed earlier remain available. Ordinary calls check each
submitted slot separately. [Transactions](#chez-buffer-transactions)
check all source versions together.

The worker uses LF-terminated UTF-8 JSON arrays up to 65536 bytes
including LF. Keep stdout for the protocol. The worker announces
`[0,"ready",1,names]` with 1 to 128 distinct names of 1 to 64 ASCII
letters, digits, underscores or hyphens. Scripts declaring interactive
commands announce `[0,"ready",2,specs]`. Each specification is a plain
name or a pair `[name,"buffer"]` or `[name,"buffers"]`. The host sends
`[id,name,views]` with the initial v2 rows. The first id is 1. Each
`[id,"batch",requests]` receives a v2 `[id,rows]` response and advances
the id. A terminal `[id,"done"]` or `[id,"error",message]` consumes
one more id without a reply. The next call continues the sequence.
A submission only seals its slot. Only `done` publishes reviews or commits.

CTest `editor.chez` runs both single-use and resident scripts. To compare
the same trim handler through both transports, run from the checkout
root with Chez on PATH or set the executable as below.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/chez-benchmark.el \
  --eval '(setq cf-emacs-chez-program (expand-file-name "out/local/chezscheme/10.4.1/bin/chez"))' \
  --eval '(cf-chez-benchmark 50)'
```

On macOS with Chez 10.4.1, one terminal run measured 47.312 ms to
start the worker. After one warmup per mode, 50 alternating pairs
of calls on a short line containing CJK, emoji, spaces and CRLF gave
the following dispatch-to-callback times. They include construction
of the review. Each proposal was checked and closed outside the timed
interval. This does not measure redisplay or user input latency.

| Invocation | P50 (ms) | P95 (ms) |
|---|---:|---:|
| Fresh process per call | 40.831 | 42.563 |
| Resident worker | 0.185 | 0.272 |

#### Chez buffer transactions

Open this fork and run **M-x load-file** on `tools/chez/load.el`, or
pass `-l tools/chez/load.el` from the checkout. This starts the trusted
`editor.ss` worker using `cf-emacs-chez-program`, the checkout's local
Chez 10.4.1 if present, or interpreter discovery on PATH. The worker
can see unsaved accessible text and retain it between calls. Use
**M-x cf-emacs-chez-stop** to unload its commands and end the session.

| Command | Effect |
| --- | --- |
| `chez-trim-line` | Remove trailing tabs and spaces on the current line |
| `chez-duplicate-line` | Copy the line at point, preserving LF or CRLF |
| `chez-trim-buffers` | Clean trailing tabs and spaces throughout each selected accessible range |
| `chez-rotate-lines` | Move each line's content to the next buffer's point line, with the last going to the first |

The current buffer comes first. For multi-buffer commands add buffers
one at a time and finish with an empty RET. Select up to 16 distinct
text stores. Rotation needs at least two and preserves destination
line endings. Commands apply immediately. **C-u** requests a summary
first. Use **RET** to inspect a changed buffer, **v** to preview, **q**
to return, then **a** in the summary to apply all or **q** to discard.
No individual hunk can be accepted independently. No files are saved.

To publish commands from another trusted worker, use
**M-x cf-emacs-chez-load** on its script. Replace plain command entries
with declarations like these after importing `(cf peer)` and `(cf lines)`.

```scheme
(peer-serve (editor-command "duplicate-line" 'buffer duplicate-lines)
            (editor-command "trim-buffers" 'buffers trim-buffers)
            (editor-command "rotate-lines" 'buffers rotate-lines))
```

The loader installs `chez-NAME` symbols after a successful handshake.
For instance, `(keymap-global-set "C-c z" #'chez-trim-buffers)` binds
a command. Reloading the same script replaces its idle worker only
after checking every name. An unrelated binding is never overwritten.
Plain `(cons name handler)` entries remain callable by name. Starting
a worker with `cf-emacs-chez-start` alone installs no commands.

From Elisp, `(cf-emacs-chez-transaction worker "trim-buffers"
(vector first second) callback)` asks for one review. Pass a final
non-nil argument to apply directly. The callback receives a review
buffer, a changed-buffer count (zero for no net changes), or a failure
condition. Interactive **M-x cf-emacs-chez-transaction** defaults to
review and takes **C-u** for direct application. This interface grants
no file, process or window operations. Existing per-slot callers of
`cf-emacs-chez-call` keep their original result vectors.

Every slot must submit, even unchanged sources. A discarded slot,
a failed operation even if ignored by Scheme, or a missing final
acknowledgement cancels all proposals. Use
`(buffer-replace-from! target a b source start end)` from `(cf editor)`
to replace a range in a private branch with a slice of another input.
The transaction-only row is
`[slot,"replace-from",revision,sourceSlot,start,end,a,b]`. The source
is the original revision-zero view from this invocation, even after
its own branch changes. Ranges are zero-based half-open character
offsets. Large text stays in the editor. For streaming transforms,
`(buffer-fold-chunks view step seed)` calls `step` with state, offset
and up to 8192 characters. The trim handler sends rightmost edits
first in batches of at most 512 ranges.

Elisp can also call `cf-emacs-workspace-edit` with a list of
`(snapshot . edits)` pairs using ascending edit vectors. An empty
vector registers a read dependency. Review is the default, a non-nil
second argument commits immediately. The editor checks character ticks
and accessible bounds of every input before writing, reserves their
base buffers against nested transactions and checks the resulting
versions before accepting the combined change group. A changed target
requires writable text and enabled undo. Ordinary errors and quits
roll back text changes in the group. Hooks may observe intermediate
edits. This does not roll back external effects, buffer destruction or
hooks that replace undo history.

Run **M-x cf-emacs-workspace-undo** in any changed buffer to reverse
the group. Unchanged inputs do not join the inverse. Only the latest
group per changed buffer is retained. Editing, local undo, changing
major mode, closing a participant or a successful overlapping commit
invalidates that group. Disjoint groups coexist. An inverse is itself
an atomic text edit. After failure, retry requires exact text and
bounds checks against the committed snapshots. The same mechanism
backs [reviewed Eglot renames](#reviewing-symbol-renames).

#### Scheme editor operations

With `tools/chez/editor.ss` running, choose the command according to
the data you want to share. A grant applies to one call only.

| Invocation | Command | Effect |
| --- | --- | --- |
| `M-x cf-emacs-chez-call` | `trim-line` or `duplicate-line` | Review edits to the line at point |
| `C-u M-x cf-emacs-chez-call` | `page-forward` or `page-backward` | Allow point and start changes in the selected window |
| `M-x cf-emacs-chez-call-with-resource` | `insert-file`, then choose `file` | Review insertion of a local file at the original point |
| `M-x cf-emacs-chez-call-with-resource` | `insert-output`, then choose `process` | Review insertion of the accessible output buffer |

For paging, the Scheme handler uses the captured window point and
body height. It advances by at least one logical line with two lines
of overlap where possible and places point at the target line's start.
Wrapping and variable line heights can change how many rows fit.
Redisplay may adjust the requested start to keep point visible.

The file reader runs asynchronously. The branch and insertion point
are captured before the read. The command deadline includes reading.
A changed source rejects the result before dispatch. A failed read or
`cf-emacs-cancel-file-read` leaves the worker available. Stopping the
worker also cancels its pending reader. The process option captures
the accessible text once, including any earlier commands in the buffer.
In either case the trusted script may retain data it reads.

From Elisp, these calls illustrate separate invocations on an idle
worker. Use the callback argument to chain commands.

```elisp
(cf-emacs-chez-call
 my-chez-worker "page-forward" nil nil
 (vector (cf-emacs-peer-resources :window (selected-window) :navigate t)))

(cf-emacs-chez-call-with-resource my-chez-worker "insert-file" "~/notes.txt")
```

The `(cf editor)` library builds on `(cf peer)`. `editor-request` raises
on a slot error and returns the next view. Use that view for subsequent
operations. `editor-query` returns the value of a read-only request.
The following handler copies the current line before itself within the
private branch. The host sends only metadata for the line and the copy.

```scheme
(import (cf peer) (cf editor))
(define (copy-before view)
  (let-values (((line count start end) (buffer-line-at view (peer-cursor view))))
    (editor-request (buffer-copy! view 'buffer start end start) 'submit)))
(peer-serve (cons "copy-before" (lambda (views) (vector-for-each copy-before views))))
```

| Operation after slot and revision routing | Scheme call | Result |
| --- | --- | --- |
| `line-at` with offset | `(buffer-line-at view offset)` | Four values for line number, line count, start and end |
| `line-range` with line number | `(buffer-line-range view line)` | Start and exclusive end |
| `copy-range` with source, start, end and destination | `(buffer-copy! view 'buffer a b at)` | New branch view |
| `navigate` with point and optional start | `(window-navigate! view point start)` | Sealed slot pending completion |

All four operations use zero-based character offsets or line numbers
and consume no text budget. The line queries return JSON arrays.
LF belongs to the preceding line. EOF is valid. A trailing LF leaves
a final empty line. `copy-range` uses the current branch (`"buffer"`)
or an explicitly granted `"file"` or `"process"` snapshot. The source
range is frozen before insertion even when the destination overlaps it.
`(insert-resource! view 'file)` and `(insert-resource! view 'process)`
copy the whole granted text to the virtual cursor. These operations
still require submission and manual review. Elisp can use
`(cf-emacs-peer-copy-range peer revision source a b at)` with the
wire source name. Large net edits stay as Rope fragments in reviews.

`:window` alone grants a snapshot. Add `:navigate t` to authorize one
live movement. A given window can have at most one such grant per
invocation. A private edit revokes navigation on that branch. The
optional start must begin a logical line at or before point.
`navigate` seals a slot without changing the live window until
`done` or a clean one-shot exit. At completion the source text,
restriction, selected window, target buffer, point, start, scroll
offsets and body dimensions must still match. Success returns
`:navigated` for that slot. Stale slots report errors independently.
The direct Elisp operation
`(cf-emacs-peer-navigate peer revision offset start)` checks and
consumes its grant immediately. Neither path selects another window.

`cf-chez-worker-million-character-line` measures both directions after
startup. Duplicating a line of 1,000,000 Han characters and CRLF
used 136 bytes to Chez and 132 bytes back in a local terminal run.
These are protocol bytes only. The test accepts and undoes the edit.

#### Read-only peer resources

Load `(require 'cf-emacs-peer)`. Pass a `cf-emacs-peer-resources` object
as the third argument of `cf-emacs-peer-open`, or a parallel vector of
such objects and nil entries as the fourth argument of
`cf-emacs-chez-peer` or `cf-emacs-peer-run-many`. Omission grants no
extra data. Existing scripts and v1 calls need no changes.

```elisp
(let* ((grants (cf-emacs-peer-resources :window (selected-window)))
       (peer (cf-emacs-peer-open "example" (window-buffer) grants)))
  (unwind-protect
      (cf-emacs-peer-query peer 0 "window")
    (cf-emacs-peer-close peer)))
```

In Chez use `(peer-value (one (vector base 'services)))` with the helper
above. Elisp takes a string operation and the same positional arguments
as Scheme. The result shapes below use wire notation.

| Operation | Result |
| --- | --- |
| `services` | Array of granted names in window, process, file, navigate order |
| `window` | `[start,point,bodyWidth,bodyHeight,hscroll]` in branch offsets, columns and rows |
| `process` | `[status,exitOrSignal,outputSize]` with null for missing fields |
| `file` | `[characters,logicalLines]` counting a final empty line |
| `process-read` or `file-read` | Text from start to exclusive end in zero-based characters |

Supply a window displaying the source via `:window`. Its captured start
and point are clamped to accessible text. Supply a process object via
`:process` only when the **entire accessible text** of its output buffer
can be shared. This can include earlier commands and unrelated text.
For `:file`, call `(cf-emacs-file-snapshot-async path callback)` and pass
the returned snapshot from the callback after checking for errors.
The reader accepts local UTF-8 and BOM-marked UTF-16 files with visit-style
newline detection. Cancel the reader with `cf-emacs-cancel-file-read`.

These grants limit editor requests. A trusted child retains its normal
OS permissions and can combine results from all slots it owns.

#### Round-trip measurements

The macOS terminal build ran the two-slot example on a short line with
decomposed Unicode, an emoji, trailing spaces and CRLF. Both proposals
were checked against expected text. These are median elapsed times
for five runs per cell, including Python startup and review creation.
The child slept for half the requested delay before and after each
exchange. Scheduler delays are included. No network or SSH startup
was involved.

| Added delay per round | Original client (6 rounds) | Combined client (3 rounds) |
| --- | ---: | ---: |
| 0 ms | 84 ms | 85 ms |
| 50 ms | 500 ms | 311 ms |
| 250 ms | 1,696 ms | 901 ms |

To reproduce a single run, load `test/core/peer-rpc-tests.el` and
evaluate `(cf-rpc-test-rounds "" nil 0.25)` for the current client.
Pass the path to `tools/peer/clean_line.py` from commit `7179c0510f5`
instead of nil for the original client. The result contains the number
of rounds including hello and the elapsed milliseconds.

#### Replies and completion

Replies are `[id,[[slot,revision,cursor,characterCount,value],...]]`
in request order. The value follows v1 on success. An operation error
returns `["error","stale"]` for a revision mismatch or
`["error","invalid"]` for an invalid operation, leaving that slot
unchanged. Other slots can advance in the same round. After `submit`,
`navigate` or `discard` the slot is sealed. Further operations on it report
`["error","closed"]` with null metadata while other slots remain open.

Seal every slot, read the final reply and exit zero. Invalid framing,
a duplicate or unknown slot, an unfinished round of submissions or a
failed process discards all results. On clean completion, freshness is
checked separately for each source. The callback receives a vector in
host order containing review buffers, 0 for no changes, `:discarded`,
`:navigated` or per-source errors. A transport failure yields one error object.
Without a callback the host displays a summary. Each review requires
its own application. For atomic application use a resident
[Chez buffer transaction](#chez-buffer-transactions). Neither interface
opens a network listener.

### Checking a candidate before applying it

In the review window press **c** and enter a trusted executable and its
arguments. Double-quote arguments containing spaces. Emacs runs the
program directly in the source buffer's local default directory. There
is no shell expansion, temporary source file or automatic project command.
The program runs with your account permissions and can have side effects.
Use tools that read stdin to EOF and exit zero on success. For example,
with Chez on PATH and the repository root as the working directory, run

```sh
chez --script tools/chez/check-whitespace.ss
```

The checker receives the **entire accessible candidate**, including
unsaved text, even if the earlier edit script received only selected
lines. It sees the proposed result on stdin. Opening the original file
from disk would still read its saved contents.

**l** shows the first 8,192 characters of combined stdout and stderr.
**k** stops the checker. Toggling an edit or closing the review cancels
any pending check. A new check replaces the previous one. Stale reviews
cannot be applied. **C-u a** requires a passing result for the current
selection. Plain **a** retains manual application without that requirement.
Neither action runs a checker automatically.

With `(cf-emacs-capability-p 'snapshot-check)`, Elisp can use the same
nonblocking pipe on a captured or detached snapshot without opening a
review. No changes to existing Chez edit scripts are required.

```elisp
(require 'cf-emacs-check)
(cf-emacs-snapshot-check
 (cf-emacs-buffer-snapshot)
 '("chez" "--script" "tools/chez/check-whitespace.ss")
 (lambda (_process result)
   (message "%s %s" (plist-get result :status) (plist-get result :output))))
```

The callback reports `passed`, `failed`, `signal` or `incomplete`, the
exit code or signal number in `:exit`, and a `:truncated` flag. A zero
exit before all bytes reach the pipe is incomplete. Full delivery to
the pipe cannot prove the tool consumed or validated every byte. API
callers outside review mode must check source freshness themselves.

### Sending selected lines to Chez

Use `M-x cf-emacs-chez-edit-lines` with `tools/chez/trim.ss` or
`tools/chez/normalize.ss`. An active region expands to the logical lines
it touches, including their terminating LF when present. Ending the region
at the start of another line excludes that line. Without a region the
command uses the current line. Explicit Elisp line numbers are zero-based
relative to the accessible start and the upper limit is exclusive.

```elisp
(require 'cf-emacs-refactoring)
(when (cf-emacs-capability-p 'chez-lines)
  ;; Process the second and third lines of a buffer with at least three.
  (cf-emacs-chez-edit-lines (expand-file-name "tools/chez/trim.ss") 1 3))
```

Pass a callback as the fourth argument, using nil for both line numbers
to follow the interactive selection. As with the whole-buffer command,
the return value is a process. Existing Scheme scripts count characters
from zero in the input they receive. They need no offset adjustment.
A script that depends on surrounding context should use the whole-buffer
command. Limiting stdin does not sandbox the script.

The editor resolves both endpoints on one immutable snapshot. The C++
index maps scalar offsets to UTF-8 byte boundaries. The nonblocking writer
caps each borrowed leaf span at the requested end, including when the end
is inside a leaf. The empty final line sends immediate EOF. A missing
native range writer disables this command. It never falls back to sending
the entire document. The editor validates edits against the transmitted
length before adding the starting offset. Insertion at either boundary
is allowed. Out-of-range edits reject the entire reply. Edits anywhere
in the source or a change of accessible bounds can invalidate the reply.

The editor still captures the full accessible snapshot and builds a
candidate from the translated edits. In a local macOS terminal run with a live 16 MiB
snapshot, a test script counted stdin bytes and proposed inserting the
count. Three alternating runs gave median launch-to-callback times of
35.9 ms for 16777216 bytes and 26.3 ms for the last nonempty 64-byte
line. These times include process startup and one edit. They exclude
initial snapshot capture and undo.

### Writing a Chez script

For a Scheme extension, put a script beside `trim.ss` and use the following
pattern. This example inserts a prefix only when the snapshot is nonempty.

```scheme
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot))
(define text (read-snapshot))
(write-edits (if (zero? (string-length text)) '() (list (vector 0 0 "> "))))
```

For large inputs, choose one streaming fold instead of `read-snapshot`.
All three operations consume stdin. This script prefixes each nonempty
logical line with its one-based number, leaving empty lines alone.

```scheme
(import (chezscheme))
(library-directories (cons (path-parent (car (command-line))) (library-directories)))
(import (cf snapshot))

(define (number-line edits line start text)
  (if (or (string=? text "") (string=? text "\n"))
      edits
      (cons (vector start start (format "~a. " (+ line 1))) edits)))

(write-edits (reverse (fold-snapshot-lines number-line '())))
```

- `(fold-snapshot-lines step seed)` calls `(step state line start text)`
  with zero-based line and character offsets. LF ends a logical line
  and remains in its text. A trailing LF yields a final empty line.
  Empty input yields one empty line. CR counts as ordinary text.
- `(fold-snapshot-chunks step seed)` calls `(step state start text)` for
  each nonempty block of at most 16,384 Unicode scalars. Chunks may
  split a line, a CRLF pair or a combining sequence. The next call gets
  the previous return value as its state. Both folds return the final
  state. Offsets start at zero even for selected-line requests.

The editor uses the rope index to select the input range. The child
receives UTF-8 and counts offsets within that range. A private ASCII
prefix consumed by the decoder protects an initial U+FEFF. Malformed
UTF-8 raises an exception. The trim and check scripts share
`(cf whitespace)`, which tracks unfinished whitespace runs across chunks
and counts CRLF as one break for diagnostics. The checker remembers
the first violation and drains stdin. The line fold needs space for
the longest logical line.

For dense changes, `call-with-edit-writer` supplies a procedure that
writes one edit at a time. The same numbering example can avoid holding
a list of proposals in the child.

```scheme
(call-with-edit-writer
 (lambda (emit)
   (fold-snapshot-lines
    (lambda (state line start text)
      (unless (or (string=? text "") (string=? text "\n"))
        (emit start start (format "~a. " (+ line 1)))))
    #f)))
```

Call `(emit start end replacement)` in ascending order, using offsets
in the original input. Repeated insertions at the same offset retain
their order. The writer checks ranges and escapes strings using the
same rules as `write-edits`. Only a normal return closes the JSON array.
The editor drains stdout while sending input, then checks delivery and
exit status. It parses one JSON value directly in the unibyte response
buffer, rejects trailing non-whitespace and releases the buffer before
preparing edits. A late failure or cancellation discards the entire
proposal. The host still holds the response until parsing finishes and
allocates edit objects for validation, review and undo.

With 500,000 copies of `"x \n"` for trim and `"e\u0301\n"` for NFC,
the old and new writers produced byte-identical replies. Across three
fresh macOS processes per case with Chez 10.4.1, median child peak RSS
fell from 78.4 to 50.0 MiB for trim and 88.1 to 50.0 MiB for NFC.
Median script times fell from 171.9 to 103.0 ms and 204.5 to 157.2 ms
respectively. Parsing the 9,759,266-byte trim reply in Emacs eliminated
a response-sized string copy, measured with `memory-use-counts`.
These measurements exclude applying the proposed edits.

On macOS with Chez 10.4.1, three fresh processes per script read the
16 MiB mixed UTF-8 benchmark file above from stdin. Median peak resident
memory for each fell from 400.4 to 50.0 MiB. Median elapsed time for
trim fell from 98.9 to 81.7 ms, normalization from 298.6 to 295.0 ms,
and checking from 97.1 to 81.2 ms. This input needed no edits. These
figures include Scheme startup and exclude editor work and pipe delays.

`normalize.ss` uses NFC on each changed line, preserving line separators.
It replaces whole changed lines, so text properties in those lines can
be lost. Use it on plain text where canonical normalization is wanted.

`(cf-emacs-capability-p 'command-jank)` checks for the native sampler.
Unknown capabilities return nil. CTest's `editor.services` covers Elisp
validation, rollback and command sampling. `editor.chez` runs the actual
process tests or reports a skip if Chez is absent from PATH. To select
an executable at configure time, pass `-DEMACS_CHEZ_EXECUTABLE=/path/to/chez`.
This CMake setting affects tests only. An invalid explicit path fails the test.

### Native terminal mode

Run `M-x native-terminal` from a local directory in either CMake
editor. Each invocation opens a new buffer running `shell-file-name`
on its own PTY. Use `C-u M-x native-terminal` to choose a local
executable. The existing TTY backend, `term` and EAT are unchanged.
No Elisp or Scheme migration is required.

`M-x native-terminal-project` returns to the most recently used live
shell for the current project root. Outside a project the current
directory is the key. A prefix argument opens another session.
Buffers named `*terminal: NAME*` follow `display-buffer-alist`.
Projects with the same basename are distinguished by canonical path.
One optional binding for builds with the native screen is

```elisp
(when (and (fboundp 'internal--vt-size) (commandp 'native-terminal-project))
  (global-set-key (kbd "C-c T") #'native-terminal-project))
```

| Keys | Action |
| --- | --- |
| Text, RET, TAB, arrows, DEL | Send input to the foreground program |
| C-c C-c | Send Ctrl-C |
| C-c ESC | Send Escape, including in Vim |
| C-c C-y | Paste the current kill, using bracketed paste when requested |
| C-c C-j | Freeze a searchable copy with recent primary history |
| C-c C-k | Resume live output from copy mode |
| C-x b, C-x 2, M-x | Keep using Emacs commands |

The native screen consumes raw bytes synchronously. A buffer-local
timer coalesces updates for 10 ms. The C bridge copies changed rows
and the cursor row into Lisp strings with style runs. Copy mode pins
the displayed text while the native state continues to advance.
Only the owning window drives PTY size. If it disappears, another
visible window takes over. The last screen remains after exit.

The initial profile sets `TERM=vt100` and implements a subset of VT
controls plus 16 colors, DEC line drawing, application cursor keys,
alternate screen and bracketed paste. It answers primary device
attributes, device status and cursor position queries even during
copy mode. A 1 KiB reply buffer drops excess replies whole within
each delivery. OSC clipboard and title requests remain ignored.
Applications can request ordinary mouse buttons and vertical wheel
events with DEC mode 1000, held-button drags with 1002, and SGR
coordinates with 1006. Legacy coordinates above 223 are omitted.
Unbuttoned motion, pixel reports and modifier encoding are still
pending. The terminal keeps `TERM=vt100`, so programs that rely on
terminfo alone may not enable these extensions.

Tracking overrides precision wheel scrolling only for the requesting
terminal. Use `C-c C-j` to select and search locally while the program
owns the mouse. Copy mode, disabling tracking and process exit release
the override. The mouse handler uses buffer positions and the painted
row's cell map to account for combining marks and wide glyphs. When
the event provides pixel offsets, the right half of a wide glyph
selects its second column.

The grid is limited to 512 × 256, ten scalars per cell and at most
512 history rows or 65,536 history cells. Resizing reflows retained
primary rows together with scrollback. Soft wraps carry their used
column count so wide characters move intact without padding the
preceding line. Copy mode joins these rows for search and preserves
explicit spaces and hard line breaks. The alternate screen stays
on a fixed grid and clips on resize. The cursor takes priority if
content below it no longer fits. The [graphical grid](#native-terminal-grid)
uses fixed columns. Prefer a monospaced frame font to keep ink within
those columns.

**Checks.** Run `core.vt` and `editor.native-terminal` with CTest.
The replay covers every byte split in a mixed stream and 20,000
deterministic screen operations. The PTY tests cover a local shell,
exit status and styled UTF-8. The graphical test checks keyboard
dispatch, split-window resizing and copy mode during process exit.
A local Vim smoke test inserted mixed Latin and Han text, quit without
saving and executed a command in the original shell. A local PTY
returned the expected cursor position in raw mode. In a separate
20,000-line shell run the last line and exit marker survived while
another buffer received 41 insertions between process reads. This
checks completion and isolation, not visible input latency.

**Synthetic replay.** Load `test/core/native-terminal-benchmark.el`
in a Terminal batch build with EAT on the load path. Run the following
form in three fresh processes.

```elisp
(mapc #'core-native-terminal-replay '(native eat eat native native eat))
```

On macOS arm64 the median across nine trials per backend was 1.244 ms
native and 25.686 ms EAT for 1,000 short colored lines in ten batches
on an 80 × 24 grid. The first native run in each process took
7.5–8.1 ms. Native history holds 512 physical rows here. EAT uses a
12,800-character limit approximating the same workload. EAT receives
decoded text, the native parser receives UTF-8. These times include
buffer updates and exclude PTY transport and actual frame presentation.

### Native terminal scrolling

Whole-screen scrolling advances a circular row index. The primary
screen exchanges a departing row with the history ring. Dirty flags
travel with the rows. The display buffer applies the net shift since
the last snapshot before inserting changed rows and the cursor row.
Partial scroll regions stay local. Switching screens invalidates the
whole grid. Copy mode takes a full snapshot without acknowledging
live changes.

Compare the Terminal batch build at `aa0224c8434` with this change
using the same updated `test/core/native-terminal-benchmark.el` and
each build's matching `native-terminal.el`. Run both forms in order
in each fresh process.

```elisp
(core-native-terminal-scroll 24 500)
(core-native-terminal-scroll 96 500)
```

Median of three processes per version in ABBAAB order on macOS arm64.
Each step appends one colored UTF-8 line and updates the buffer once.

| Grid | 500 steps, ms | Collections | Conses |
| --- | ---: | ---: | ---: |
| 80 × 24 | 239.445 → 43.517 | 70 → 13 | 354,251 → 85,194 |
| 80 × 96 | 715.140 → 51.774 | 200 → 14 | 1,391,721 → 222,535 |

This measures parsing and buffer updates. It excludes PTY transport,
timer coalescing, redisplay and presentation. The graphical checks use
synthetic mouse events and a real PTY. A separate Cocoa check used
the actual glyph position following Han text and a combining accent
with precision scrolling enabled. No user keymap migration is needed.

### Native terminal grid

The live graphical view uses the frame font's space and line advances
for both PTY capacity and redisplay. Display Scene computes each span
from its absolute column edges, retaining the subpixel phase for ink.
A fallback font can change the ink without moving later columns.
The view preserves PTY order and disables extra line spacing. Copy mode
restores ordinary text layout and bidirectional ordering.

Changed rows carry owned scalar-to-column boundaries when they contain
wide or multi-scalar cells. The base consumes the cell and subsequent
marks have equal end boundaries. Plain rows use the identity mapping.
Drawing and mouse hits use the same published row even when output has
already advanced. Enabling mouse reports no longer dirties clean rows.
The private snapshot slot 11 now contains optional per-row boundary
vectors instead of lists of exceptional spans. Internal consumers should
read column `i` with `(aref edges i)` for scalar offset `i`, using `i` when
the row has no vector. Public commands and key bindings are unchanged.

The graphical test compares mixed Han, combining, emoji, bold and
proportional runs to an ASCII reference row. It checks hit testing,
pending output across GC, incremental versus full redraw pixels and
resuming from copy mode. Separate runs checked the default font and
Menlo at 12.5 and 17. Ink can overhang a cell and the child's
emoji width policy can differ. TTY rendering uses the host terminal.

**Earlier buffer-backed baseline at `68e0467d69d`.** Load `test/core/native-terminal-benchmark.el` in
a fresh graphical editor with `-Q`. Run `(core-native-terminal-flood)`
five times per backend. The lower window runs a local shell printing
100,000 mixed UTF-8 lines. The upper window warms up with one edit,
then schedules an insertion every 8 ms. A missed slot is counted and
skipped. Time runs from the scheduled deadline through redisplay return.
Read remaining PTY output after child exit before checking the last line.
A separate regression checks all 10,000 consecutive numbered lines at
the filter and the last row published by the sentinel.

| macOS arm64 | Median run P50 | Median run P95 | Worst sample | Missed slots across five runs |
| --- | ---: | ---: | ---: | ---: |
| Cocoa | 1.79 ms | 7.08 ms | 10.24 ms | 5 |
| Metal requested (`EMACS_COCOA_METAL=1`) | 1.55 ms | 6.16 ms | 9.81 ms | 2 |

Each run sampled 30–43 edits. An earlier cold Metal run reached 269 ms.
The warm-up excludes first use. These short samples do not establish backend rankings,
physical input latency, visible presentation time or sustained 120 Hz.

**Direct row presentation.** A graphical PTY publishes an owned vector
of row strings. Redisplay resolves each stable anchor to its current
string and shapes it through the existing glyph matrix. Scrolling
reuses unchanged strings. Moving the cursor refreshes the cursor
property without changing an older matrix's text. The live buffer
contains one space per row and separating newlines. Its modification
tick stays constant through output and scrolling at the same height.
This still uses Lisp strings and requests a window update on publication.
The compositor can reuse pixels through ordinary glyph damage.

Use `(native-terminal-screen-string)` instead of `(buffer-string)` to
read the published screen from Lisp. Point now identifies the anchor
of the cursor row in a live graphical session. Mouse events supply the
scalar index through `posn-string`. Use `C-c C-j` for text selection,
search and scrollback, then `C-c C-k` to resume. Copy mode, exited
sessions and TTY sessions still expose ordinary buffer text. Exiting
while copying keeps the frozen snapshot until resume.

**Cold runs.** In separate fresh graphical processes with `-Q`, load
`test/core/native-terminal-benchmark.el` and run
`(core-native-terminal-first-paint)` or `(core-native-terminal-flood t)`.
The first test displays an empty grid, then times UTF-8 feed through
redisplay return. The second skips the mixed-script warm-up. Before
the font change a separate ordinary-buffer probe took 245–271 ms on
the first 中 in four processes. The same probe took 6.77 and 6.99 ms
with native fallback. The table shows one direct-grid probe and three
separate 100,000-line floods per backend on macOS arm64.

| Backend | First 中 | First 👋 | Median run P95 for edits | Worst edit | Missed slots |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cocoa | 7.67 ms | 5.09 ms | 7.52 ms | 10.82 ms | 4 |
| Metal requested | 7.52 ms | 4.74 ms | 5.99 ms | 8.07 ms | 1 |

Timed `accept-process-output` calls for a specific process now retain
their deadline when polling for leftover bytes. A busy PTY could
previously keep this loop running after the first read until the pipe
went idle. Subsequent calls can read the remaining data. A filter
already executing can still exceed the deadline. Exit handling drains
the final bytes before invoking the sentinel. The measurements exclude
physical input, display presentation and startup of the application.

### Native terminal design and remaining work

**Session ownership.** Reuse PTY creation, resizing and process
lifecycle in `src/process.c`. Deliver raw byte chunks in order to a
per-session C++23 parser. Preserve partial UTF-8 and escape sequences
across reads. Bound control strings, scrollback and queued input.
Apply backpressure when the parser falls behind. Coalesce paints
without losing input bytes. Keep Lisp callbacks outside C++ scopes
that own resources. Treat output as untrusted and leave clipboard
writes and external actions disabled by default.

**Screen and history.** The session owns cursor state, attributes,
tab stops, scroll regions, primary and alternate grids and a bounded
history of logical lines with soft-wrap metadata. A wide glyph owns
its continuation cell. Overwriting either half repairs the pair.
Only the controlling view resizes the PTY. Other views can inspect
history without changing the child's dimensions. Copy mode pins a
read-only snapshot for Emacs search and selection while output
continues. Materialize requested text ranges on demand.

**Drawing.** Publish immutable changed rows, scroll operations and
cursor damage. For column `c`, logical cell width `w` and backing scale
`s`, compute the boundary from the shared row origin as
`round((origin + c * w) * s) / s`. Use adjacent boundaries for drawing,
selection and mouse hit testing. At 17 pt IBM Plex Mono, 80 cells span
816 pt. A two-column fallback glyph gets two cells regardless of its
font advance. Check box drawing, combining marks and emoji against
the child program's width conventions. Preserve ordinary proportional
layout elsewhere in the same frame.

**Interaction.** Elisp owns commands, keymaps, session selection and
the escape into copy mode. Encode committed IME text, keys, paste
and mouse events according to the child's active modes. The existing
`ttykey` decoder handles the opposite direction. Advertise only tested
capabilities. Keep process replies, mode changes and input ordered.

**Acceptance.** Replay identical synthetic streams in one chunk and
at every split point. Compare screen contents, cursor, history and
replies. Exercise shell prompts, progress updates, Vim, nested tmux,
resize and process exit. Compare against EAT with the same font, grid,
history budget and workload. Report throughput, peak memory, GC pauses,
input-to-display P50/P95/P99 and redraw area, including typing in a
second editor window during a flood. Keep benchmarks free of private
session content. No EAT hooks or bindings change in this phase.

### Terminal cell layout

The terminal and GUI iterators share the logical tab origin, including
continuations and wrap prefixes. In CMake builds the C++ tab calculation
uses integer remainders for unit cells. A tab at a stop advances a full
tab width. The 64-bit origin keeps long lines from overflowing when adding
the widths of previous screen lines.

The inline planner in `src/core/scene.h` clips each terminal run to its
glyph area and leaves room for a window separator where needed. A wide
character or composition has padding cells, and stretch
spaces and glyphless labels have individually addressable cells. Tabs
and stretches now prepend a whole run with at most one move of the
existing right-to-left row. Separate runs can still trigger separate
moves. Output encoding and terminal escape sequences remain in the
terminal backend. Elisp and Chez configurations need no migration.

Run `ctest --preset core -R core.scene` for the bounds and tab arithmetic.
For an interactive check with either editor build, run

```sh
cmake --build --preset elisp-terminal --target check-tty-layout
cmake --build --preset elisp-cocoa --target check-tty-layout
```

Each target launches its own editor with `-Q -nw` on an 80 by 24 PTY.
It compares text extents and cursor positions with the pre-refactor
layout for CJK, combining accents, Hebrew, stretch spaces and tabs,
including a tab split across two rows. It also checks split windows,
colored margins and the fill-column indicator in terminal output.
This requires PTY access, xterm-256color and the en_US.UTF-8 locale.
A terminal emulator may render specific fonts differently.

End-of-line and margin fills dispatch one space normally to establish
the iterator state and emit the rest together. The fill-column indicator
splits the blanks into at most two runs. For reversed rows the number
of moves per blank run is now bounded by two regardless of window width.
Actual text can still require one move per character.

A local macOS measurement used a 320 by 24 PTY with 20 rows of repeated
Hebrew aleph, no mode line and no fill-column indicator. After an initial
redisplay, each sample alternated the buffer's face between bold and
italic 150 times, forcing redisplay after each change. Median elapsed
milliseconds over three samples per length were

| Characters per row | 9337f126200 | Batched fills |
| ---: | ---: | ---: |
| 3 | 114 | 26 |
| 120 | 178 | 97 |
| 260 | 246 | 222 |

These times include changing text properties and writing to the PTY.
They exclude the terminal emulator and display. Short rows leave more
blank cells to batch. In a separate 80-column split-window comparison
with colored margins and an indicator, all 14,740 output bytes matched.

### Sparse terminal writes

On terminals with character insertion and deletion, replacements of
equal length used to send the entire interval between the first and
last change. For ordinary character rows with aligned leading spaces,
the C adapter now passes one byte per column to the C++ scene planner.
A padding slot in either matrix joins the preceding cell. The planner
merges changes across gaps of up to eight columns (an estimate of cursor
motion cost) and folds overflow into the sixteenth write. It retains
no matrix pointers. Sampling every ninth column rules out dense updates
without comparing every glyph. The adapter scans in 128-column chunks.
The plan carries the last cluster across chunk boundaries and can extend
a write back to its first column when a continuation changes. No output
is sent until the entire interval has been checked.

When row lengths differ and no matching suffix needs to move, the
planner treats new columns as dirty and lets the existing line eraser
clear any old tail. If a suffix is worth moving, plan only the aligned
overlap before it. Advance the matched prefix past that overlap and
let the terminal insert or delete the remaining columns once. Reject
a split through a wide character before issuing the first write.

Positive-width compositions use the same damage plan. Static compositions
initialize their slice bounds so that recycled matrix slots compare
consistently. Zero-width composition payloads,
menu updates and bottom-right wrap still use the previous writer.
Elisp and Scheme callers need no changes.

Run this command from each checkout with a PTY available.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/tty-damage-benchmark.el -f core-tty-damage-benchmark
```

On macOS with an 80 by 24 xterm-256color PTY, each frame edits 18
rows of 70 columns. Bytes cover 20 frames. Times are milliseconds for
100 edits and redisplays, taking the median of five samples in each
process and then the median across three alternating process pairs.

| Edit | Bytes at 8d13c2b262f | Bytes now | ms before | ms now |
| --- | ---: | ---: | ---: | ---: |
| Both ends, ASCII middle | 26500 | 4740 | 20.707 | 21.734 |
| Both ends, Han middle | 38740 | 4740 | 16.946 | 17.735 |
| Entire row | 26500 | 26500 | 20.321 | 21.244 |
| First column | 1660 | 1660 | 19.798 | 20.985 |

Output volume fell for sparse updates. Local elapsed time rose by
roughly 5% across all four cases, including the single-column control
which skips the planner. Remote latency and emulator painting remain
unmeasured. The layout test also checks actual UTF-8 output for edits
to two wide glyphs separated by unchanged ASCII.

### Vertical terminal updates

The C++ scene planner reads row hashes and draw costs from borrowed
arrays during a single call. It tests translations of one through
eight lines in both directions. At least half the region must match
under the shift (rounded down). Up to two changing rows at either
edge, such as a header or mode line, can stay outside the move. A
512-byte membership filter can also rule out any reusable rows for
large unrelated updates. Collisions can force extra work. They cannot
make the editor skip the final glyph comparisons.

On a terminal with scroll regions, enabled rows and sufficient estimated
savings, the editor performs one insert or delete, rotates the frame and
window matrix storage together and marks newly exposed rows empty.
The short-scroll path uses linear time and scratch space in the number
of rows. A disabled row, insufficient savings or an uncertain match
passes control to the multi-region planner below.

Run `core.scene` with CTest for direction, edge labels, incomplete
matches and disjoint sets. `check-tty-layout` and `check-tty-sync`
also check the precise row numbers emitted on each move of one, four
and eight lines, then edit a retained row after reversing direction.
In macOS kitty both editors running with `-nw` passed
`core-tty-scroll-output` in a fresh buffer. This checks output bytes,
not display latency. No public Elisp or Scheme API changed.

For timing use `cmake --build --preset elisp-terminal --target bench-tty-scroll`.
Use the same new test files for the old executable at 57886c0aedd
with `-Q --batch -l test/core/tty-scroll-benchmark.el -f core-tty-scroll-benchmark`.
Each 80-column xterm-256color PTY alternates direction over mixed
CJK and emoji text with a changing mode line. Heights exclude the
menu bar. Values below are medians of five 100-frame trials per process
in old/new/new/old order. Output was measured separately for 20 frames.

| Frame rows | Lines per move | Before (ms) | After (ms) | Bytes in both builds |
| ---: | ---: | --- | --- | ---: |
| 23 | 1 | 15.077, 14.393 | 14.480, 14.608 | 3290 |
| 23 | 4 | 14.144, 14.637 | 15.034, 14.587 | 7370 |
| 95 | 1 | 53.287, 50.817 | 48.976, 48.621 | 3290 |
| 95 | 4 | 52.713, 51.486 | 48.671, 48.419 | 7370 |
| 255 | 1 | 152.494, 149.691 | 137.403, 135.835 | 3360 |
| 255 | 4 | 149.430, 150.033 | 133.915, 131.133 | 7440 |

The short-window timings overlap.

### Independent terminal scroll regions

In CMake editors, termcap frames with scroll regions now handle
multiple moves in linear time and space for the planning step. Each
prefix stores its best estimated saving and a predecessor. A candidate
includes both the source and destination rows, so following predecessors
backwards gives disjoint regions. A disabled row ends all runs that
would cross it. Costs include the newly exposed rows, scroll region
setup and line insertion or deletion. Both directions test the eight
nearest offsets, a previous row selected by hash and a continuing
longer move. Hash collisions and repeated rows can hide opportunities.
Every enabled row still goes through the normal glyph comparison.

The C++ planner uses caller-owned storage and returns before the first
terminal operation. The editor sends the selected moves from bottom to
top and mirrors one combined permutation into the window tree. This
also preserves the rows between moves. For 255 changed rows the old
direct planner alone allocated 256 × 256 × 24 = 1,572,864 bytes for
the cost matrix. The replacement uses 256 × 56 = 14,336 bytes for its
planning records on arm64. These figures exclude the row hashes, glyph
storage and permutation. Terminals without scroll regions and builds
without the C++ core retain a general insert/delete fallback, which can
still allocate a quadratic matrix. No Elisp or Scheme changes are needed.

Run `cmake --build --preset elisp-terminal --target bench-tty-split-scroll`
or run both executables with the same new test files and
`-Q --batch -l test/core/tty-scroll-benchmark.el -f core-tty-split-benchmark`.
The two vertically stacked windows show different portions of a shared
mixed-script buffer and scroll in opposite directions. Mode lines
update on every move. The PTY sizes, sample counts and old/new/new/old
order are the same as in the single-window benchmark above.

| Frame rows | Lines per window | d894c098fb6 (ms) | Multi-region (ms) | Bytes in both builds |
| ---: | ---: | --- | --- | ---: |
| 23 | 1 | 15.742, 15.401 | 15.206, 15.118 | 5780 |
| 23 | 4 | 15.598, 14.946 | 15.322, 15.214 | 13930 |
| 95 | 1 | 55.709, 54.124 | 51.075, 50.240 | 5700 |
| 95 | 4 | 55.942, 55.415 | 50.647, 51.136 | 14000 |
| 255 | 1 | 152.628, 147.223 | 139.143, 133.611 | 5840 |
| 255 | 4 | 149.052, 153.261 | 135.807, 134.477 | 14020 |

`core.scene` independently replays the planned moves, validates the
reported savings and checks protected rows across 4,096 generated cases
and offsets through 32 rows. The standalone scene test passed ASan
and UBSan. `core-tty-split-scroll` checks the exposed line numbers,
then edits both retained regions. Both the Terminal and Cocoa executables
passed that check under macOS kitty with `-nw`. The test observes the
output stream. It does not verify screen pixels or network latency.

### Wide terminal compositions

Each displayed column of a positive-width composition now occupies
one matrix cell. The first cell emits the full static composition or
automatic slice. Continuations carry the same identity and face with
a padding flag. The encoder skips them before decoding either kind of
glyph. Row lengths, movement, wrapping and the damage planner now use
the same units. Prefix comparisons distinguish a composition ID from
a character code and compare the slice origin. A packed composition
ID equal to the space character cannot be trimmed as trailing blanks.

Use the current `tty-damage-benchmark.el` driver with `c85e6a0ecd0` and
the new build. The wide-composed case changes both ends of 18 rows,
each containing 34 unchanged two-column Han characters with an acute
accent. On an 80 × 24 xterm-256color PTY on macOS, 20 frames fell
from 63,220 to 4,740 bytes. The median of five 100-frame trials in
one process per build was 52.511 and 51.657 ms respectively. This
demonstrates a reduction in transmitted bytes. The small elapsed-time
difference needs more trials. The other seven cases retained their
output sizes.

`check-tty-layout` checks sparse updates in 80 and 1200 columns and
the UTF-8 bytes of full and incremental writes. It switches between
accented Han characters and a composed woman technologist emoji. Other
cases cover tab stops, Hebrew, wrapping and scroll margins. The PTY
cannot verify how a particular emulator shapes the bytes. Zero-width
compositions still occupy one payload slot. Elisp and Scheme APIs are
unchanged.

### Emoji cell layout on UTF-8 terminals

The CMake build derives 2,924 distinct multi-scalar emoji sequences
from the bundled Unicode sequence, ZWJ and variation files. A read-only
C++23 index groups sorted sequences by base and bounds lookahead by
the longest suffix for that base. The matcher keeps the longest complete
prefix within a substring. Its ten-scalar limit and fast rejection
ranges are checked at build time. Regenerate with an ordinary CMake
build after changing Unicode data.

On UTF-8 terminals a matching automatic composition keeps all its glyph
characters for encoding. The first glyph advances two cells and all
others share its source range with zero advance. The existing scene
and matrix therefore reserve two cells. Column motion uses terminal
glyph metrics for automatic multi-character clusters. Static compositions
keep their own metrics. Graphic frames continue to use their font shaper.
The string width path can match a bounded prefix without a displayed
buffer and skips property lookup when the string has no intervals.

Elisp code aligning columns should use `string-width` on intact clusters
instead of summing `char-width`. Avoid inserting manual compensation
spaces after emoji. A matching terminal sequence can now be shaped
before a custom auto-composition callback runs. No Scheme API changed.
A terminal with older Unicode data or different width rules may disagree.
This does not address general zero-width clusters or font appearance.

Run `core.ttyemoji` with CTest and `check-tty-layout` with CMake. The
latter covers substring limits, tab stops, wrapping, and full and sparse
writes when replacing clusters without explicit composition properties.
Inside an idle kitty terminal run the following for each build. Avoid
typing during the measurement because the test reads cursor reports.

```sh
report=$(mktemp)
EMACS_TTY_OUTPUT="$report" out/elisp-terminal/editor/src/emacs -Q -nw --no-splash \
  -l test/core/tty-layout.el -f core-tty-live-layout
head "$report"
```

The test independently reads the Unicode files and adds 13 controls
including Latin, CJK, Hangul Jamo and combining accents. For each input
it writes the original bytes starting at column one and requests the
terminal's cursor location. It compares that advance against the
position of a trailing X in redisplay, `current-column` and `string-width`.
With the same test file and macOS kitty, the Terminal build at
ced20602498 had 2,493 mismatches in 2,937 samples. Both rebuilt editors
running with `-nw` had zero. This checks cells, not rasterized glyphs.

Replace the entry point with `core-tty-bench-width` for the timing
probe. Each row measures 100 calls on an unpropertized string with
2,000 repetitions of the indicated unit. Fresh Terminal processes
ran in old/new/new/old order. Values are milliseconds per 100 calls.

| Unit | ced20602498 | Indexed clusters and interval check |
| --- | --- | --- |
| 编写中文和日本語 | 13.77, 13.67 | 8.12, 9.69 |
| abcdef界 plus a space | 7.81, 7.69 | 4.14, 3.95 |
| 👩‍💻❤️👍🏽1️⃣ | 21.71, 19.96 | 17.71, 17.19 |

These are width queries only. The timings exclude output and redisplay.

### Wide rows and changing row lengths

Run the same command with the updated benchmark script for both
executables. The resize case alternates between 70 and 71 columns,
changing both ends of each of 18 rows. With the same PTY and median
method as above, process order was old/new, new/old, new/old.

| Edit | Bytes at 307ff7b0768 | Bytes after | ms before | ms after |
| --- | ---: | ---: | ---: | ---: |
| Resize | 27220 | 5460 | 35.404 | 36.144 |
| Both ends, ASCII middle | 4740 | 4740 | 20.586 | 21.475 |
| Both ends, Han middle | 4740 | 4740 | 17.142 | 17.530 |
| Entire row | 26500 | 26500 | 20.453 | 21.413 |
| First column | 1660 | 1660 | 20.375 | 20.618 |

Resize traffic fell 80%. Local times increased by 1 to 5% including
controls that bypass the planner. The PTY layout test verifies that
edits on either side of 1100 unchanged columns omit the middle in a
1200-column terminal. The core test compares every two-part split of
all seven-column dirt and continuation patterns against one full scan.

### Terminal suffix shifts and composed text

The same benchmark adds a 16-column suffix that shifts one column
in alternating directions and a separate case with 68 explicitly
composed accented letters between the two edits. Run the updated
fixture against both executables. Three processes per build gave
these medians on an 80 by 24 xterm-256color PTY.

| Edit | Bytes/20 frames at 6ce0a8ebcf6 | Bytes now | ms/100 before | ms/100 now |
| --- | ---: | ---: | ---: | ---: |
| Shift suffix | 22360 | 6360 | 38.393 | 38.584 |
| Composed middle | 75460 | 4740 | 511.377 | 506.143 |

This reduces traffic. Local timings overlap, and layout of the
composed rows remains expensive. The `check-tty-layout` and
`check-tty-sync` targets inspect the second write position, skipped
text and character insertion/deletion escapes. The layout test
also exercises 1200 columns across several planner chunks.

### Mixed-width redisplay cost

CPU sampling of the composed case above found repeated character to
byte conversions under display iteration and cursor motion. The
[leaf seek implementation](BUFFER.md#mixed-width-character-and-byte-seeks)
now skips groups of UTF-8 starts in both directions. Run the updated
`tty-damage-benchmark.el` with both executables. The total is the
median of five 100-frame trials. The separate phase probe times an
additional 100 frames, so its values need not sum to the total.

| Composed rows on macOS ARM64 | 491bbb26dd7 | With grouped seeks |
|---|---:|---:|
| Edit and redisplay, ms | 476.900 | 276.920 |
| Edit probe, ms | 14.639 | 15.008 |
| Redisplay probe, ms | 455.109 | 265.064 |
| Bytes per 20 frames | 4740 | 4740 |

These are local PTY measurements. No frame presentation or Cocoa
latency is inferred. The highest remaining sampled costs were text
property lookup and interval search. ASCII sparse rows in this pair
took 19.780 and 21.566 ms, respectively. They bypass mixed-width
seeks and showed no speedup.

### Face lookup and scroll margins

The display iterator determines where to recheck properties. Face
resolution now reads only the requested position, including for
overlay strings, font selection and mouse highlighting. All callers
discarded the second traversal that searched for a later face change.
The internal C helpers no longer accept the scan limit or return a
next position. Elisp and Scheme interfaces are unchanged.

After building a window matrix, `try_window` knows the origin and
bottom of the last row, including empty rows after the buffer ends.
If the row extends below the viewport, its origin is the lower boundary
for the scroll margin. An exact fit uses the viewport bottom. This
removes a second layout walk and keeps the existing exception for
truncated long lines. Calls without a completed layout still measure
partial rows on graphical displays. Terminal rows always fit whole
cells.

Run the same `tty-damage-benchmark.el` command as above. Two runs
per build in old/new/new/old order on an 80 by 24 macOS ARM64 PTY
gave the following five-trial medians in ms per 100 edits and
redisplays. All output sizes matched between builds.

| Case | 3e77208a270 | Single layout pass |
|---|---:|---:|
| Composed middle | 285.888, 279.952 | 113.703, 114.906 |
| Sparse ASCII | 21.048, 21.062 | 13.129, 12.997 |
| Wide middle | 17.134, 17.278 | 11.355, 10.968 |
| Dense ASCII | 21.408, 21.262 | 13.073, 12.859 |

The terminal layout tests exercise zero and two rows of margin.
The Cocoa tests check scrolling onto a partially clipped row with
mixed font heights. The Metal verification run checked 178 frames
with zero visible presentations. Visible scrolling latency and
interval searches in the remaining layout pass still need measurement.

### Terminal colors

Each Unix tty remembers its own detected color commands and its own
palette at each depth. A client can supply COLORTERM=truecolor or
COLORTERM=24bit when opening a terminal. Switching back to `auto` restores
that terminal's original capabilities. `display-planes` reports 24 for
true color regardless of how many named colors are registered.

For Elisp, replace direct access to `tty-defined-color-alist` with
`(tty-color-alist frame)`. Use `(tty-color-define "accent" 42 '(0 65535 32768) frame)`
on a 256-color terminal. Define aliases separately for each depth you use.
`(tty-color-clear frame)` clears only the active palette on that terminal.
No Scheme API changes.

```sh
cmake --build --preset elisp-terminal --target check-tty-colors
cmake --build --preset elisp-cocoa --target check-tty-colors
```

The PTY test captures foreground and background commands for RGB, ANSI
and indexed modes, disables color and restores detection. It also opens a
second terminal with a different environment and checks palette isolation
at the same depth. It cannot verify a physical terminal's rendering.

For packed RGB terminfo entries, the values #000000 through #000007
can expand to ANSI palette slots. The output path replaces the matching
SGR 30–37 and 40–47 commands with explicit RGB for those pixels.
Indexed modes and other RGB expansions keep their original commands.
With `tic` installed, run the boundary and mode-switch tests using

```sh
cmake --build --preset elisp-terminal --target check-tty-rgb
cmake --build --preset elisp-cocoa --target check-tty-rgb
```

### Kitty keyboard disambiguation

The Unix CMake editor supports the disambiguation flag of the
[Kitty keyboard protocol](https://sw.kovidgoyal.net/kitty/keyboard-protocol/).
Xterm initialization with `xterm-extra-capabilities` set to `check` now
probes by default. The keyboard probe adds four bytes (CSI ? u) to the
primary device attributes request (CSI c). The optional synchronized
output query precedes both. They share one terminal write. A numeric keyboard
response, including zero, followed by primary attributes enables flag 1.
The DA reply alone leaves the old behavior intact. Clipboard capability
52 is read only from the DA fields. When a key falls between replies the
decoder returns it to the command loop and registers the pending reply
on the terminal input map.

To opt out before terminal initialization set
`(setq xterm-detect-kitty-keyboard nil)` in early-init.el. An explicit
mode change on a running terminal takes precedence over delayed detection.
Fixed capability lists, including the dedicated screen and tmux defaults,
skip the probe. For a path known to support flag 1 end to end use
`M-x tty-kitty-keyboard-mode` or evaluate the following in that frame.

```elisp
(tty-kitty-keyboard-mode 1)
(keymap-global-set "<tab>" #'indent-for-tab-command)
(keymap-global-set "C-i" #'completion-at-point)
(keymap-global-set "C-;" #'comment-line)
(keymap-global-set "s-a" #'mark-whole-buffer)
```

The bindings are examples and affect all frames. The mode itself is
per terminal. Query it with `(tty-kitty-keyboard-mode 'status)`, disable
with `(tty-kitty-keyboard-mode -1)`, or pass a frame or terminal as
the second argument. No Chez changes are required. Elisp that relies
on raw CSI bytes should bind decoded events or opt out before startup.
Physical Tab, Return, Backspace and Escape produce named keys. Explicit
bindings for those events take precedence over Emacs function-key
fallbacks. Control-i still produces character 9. Alt and Meta both
map to Emacs Meta. Super and Hyper retain their own bits.

The parser in `src/core/ttykey.cpp` runs before the input queue so an
encoded Control-g can request a quit during Lisp execution. Incomplete
sequences use bounded per-terminal storage. Ordinary text, bracketed
paste payloads and unrecognized sequences continue through the normal
byte path. The editor pushes flag 1 on activation and pops it on
disable, suspend or terminal reset. Resume pushes it again when enabled.
Mode transitions and input discard clear partial sequences.

Manually enabling on an unsupported terminal can leave a standalone
ESC held as an incomplete prefix. Disable the mode before switching
to an incompatible path. This implementation does not request key release
events, alternate key codes, associated text or all-keys reporting. It
handles common navigation, function and keypad codes, with no dedicated
mapping for media keys. A compositor or terminal can intercept shortcuts
before Emacs sees them.

Run `ctest --preset core -R core.ttykey` for parser boundaries, invalid
inputs and all modifier values. Run `cmake --build --preset elisp-terminal
--target check-tty-keyboard` or use the `elisp-cocoa` preset for a PTY test
with synthetic input. Two fresh processes cover startup with and without
a keyboard response. They also check split and malformed answers, opt-out,
asynchronous input interleaving, explicit disable, distinct Tab and Control-i bindings,
paste, a busy Lisp loop, suspend/resume and balanced push/pop output.
The PTY test does not verify a physical keyboard or terminal emulator.

### Synchronized terminal output

On Unix a terminal with a terminfo `Sync` string that expands to
`CSI ? 2026 h` for 1 and `CSI ? 2026 l` for 0 starts with the
`tty-synchronized-output` terminal parameter enabled. Testing both
expansions requires no interactive query. With a missing or one-sided
entry, Xterm initialization in `check` mode now asks the terminal for
[DEC mode 2026](https://gist.github.com/christianparpart/d8a62cc1ab659194337d73e399004036).
The mode query adds nine bytes (`CSI ? 2026 $ p`) to the existing write.
With Kitty detection enabled the combined request is 16 bytes, up from
seven at e5e7823bf17. No additional round trip is required. With a
valid Sync entry the same request stays at seven bytes.

Only a reset, switchable mode (`CSI ? 2026 ; 2 $ y`) followed by
valid primary attributes enables synchronization. An already active
batch may belong to another writer. Unknown, permanently set, permanently
reset and missing reports leave the parameter unchanged. A reply applies
to the requesting live terminal. Check for an explicit parameter before
sending the probe and again before applying an asynchronous response,
so even an explicit nil wins. To disable probing without changing the
terminfo default, set `(setq xterm-detect-synchronized-output nil)`
in early-init.el. For a known compatible terminal, including the entire
path through any multiplexer, Elisp can override the setting immediately.

```elisp
(set-terminal-parameter nil 'tty-synchronized-output t)
(set-terminal-parameter nil 'tty-synchronized-output nil)
```

Use one of these forms on the intended terminal. No existing Elisp or
Chez code needs to change. The parameter belongs to a terminal shared by
its frames. The physical clear requested by `redraw-frame` is pending
on that specific frame until its next matrix write. The terminal enters
synchronized mode only when the matrix is ready. The update includes
the clear, matrix output and final cursor placement, including cursor
visibility adjustments for child frames. A menu matrix uses the same
boundary. Nested writes reuse the outer pair. Unwinding the update or
resetting terminal modes closes an active pair. Direct writes such as
`send-string-to-terminal` do not start an update.

With PTY access and a `tic` that supports extended capabilities, run
`cmake --build --preset elisp-terminal --target check-tty-sync` or use the
`elisp-cocoa` preset. This builds a private terminfo database under the build
directory and checks valid, one-sided and absent capabilities. PTY
startup tests replay split mode and keyboard replies, check that a valid
Sync entry suppresses the query, and verify that the payload actually
appears inside a synchronized update. Negative cases include states
0, 1, 3 and 4, a different mode number, and an explicit disable between
the request and a delayed response with interleaved keys. The
layout test switches the parameter on, off and on again and checks the
order and balance of the control sequences in a terminal transcript.
This tests output bytes. Visible flicker and latency depend on the
terminal emulator and its handling of synchronized output.

A live macOS kitty run returned `CSI ? 2026 ; 2 $ y`, `CSI ? 0 u`
and `CSI ? 62 ; 52 ; c`. The final empty attribute had caused the
parser to reject the exchange. With the private entry lacking Sync,
the first run reported nil for keyboard, sync and the redraw check.
Accepting the optional trailing separator yielded t for all three
checks on both Terminal and Cocoa executables, with both the private
entry and kitty's native xterm-kitty database. The live test exercises
a mixed-script redraw and checks the control sequence order in the
editor's output. It does not measure pixels or physical keyboard events.

After `check-tty-sync`, run this inside kitty from the repository root.
Repeat for `out/elisp-cocoa`. To use kitty's own entry keep TERM and TERMINFO
as provided by the terminal instead of setting them here.

```sh
report=$(mktemp)
TERM=xterm-cf-absent TERMINFO="$PWD/out/elisp-terminal/test-terminfo" \
  EMACS_TTY_OUTPUT="$report" out/elisp-terminal/editor/src/emacs -Q -nw --no-splash \
  -l test/core/tty-keyboard.el -f core-keyboard-live
cat "$report"
```

### Ordered Cocoa drawing

The CMake Cocoa build passes each glyph run through `emacs_plan_run`
in `src/core/scene.cpp`. The C interface takes values only. The result
fits in four commands on the stack and owns no editor, Lisp or graphics
pointers. Cocoa consumes the plan immediately while the glyph string,
font and face are live. It still handles colors, cursor inversion,
stipple masks, font drawing and the contents of images and widgets.

Boxed text paints the background and box under the original clip before
drawing the glyphs and decorations. Stretch runs draw the box after the
fill and before decorations. Overlap passes skip text backgrounds and
decorations. The planner intersects both row clips with the run when
neighboring highlights differ. The overhang prepass uses the clip and
background of each affected neighbor. Ordinary backgrounds may still
be drawn by the font driver together with the glyphs.

Run `ctest --preset core -R core.scene` to check the C ABI, paint order,
fractional coordinates and split clipping. With module support,
`check-cocoa-gui` samples a 340 by 86 point text area in the test
window's backing bitmap. It changes a face, checks that pixels changed
and compares the update with a full redraw. The fixture includes boxes,
a stretch space, combining text, CJK, emoji and decorations. Compare the
two printed SHA-256 values across builds on the same machine with the
same fonts and display settings. They are local comparison data, not
portable expected values.

The planner accepts fractional logical rectangles. Current xdisp runs
still supply integer metrics. This is a per-run plan, with no retained
frame scene or new terminal renderer. Metal can present the finished bitmap.
Non-CMake and GNUstep builds retain the previous drawing dispatch.
Elisp faces, font configuration and Chez scripts require no changes.

## Fractional CoreText sizes

The Cocoa `mac-ct` driver accepts the unrounded size of a scalable face.
For example, `:height 125` and `(font-spec :family "Menlo" :size 12.5)`
request 12.5 points at the default resolution. The open-font cache checks
the native size as well as the integer pixel size. An opened font reports
the result of `CTFontGetSize` through `(font-get font :core-text-size)`.
Use that property when inspecting the rendered size on this backend.
The existing `:size` property on the opened object reports 13 in this
example. Face height is reconstructed from the native size.

The `core-cocoa-default-size` and `core-cocoa-font-size` GUI tests cover
the default face, explicit font specs, cache reuse and separation, and
12, 12.5 and 13 point Menlo pixels after incremental and full redraws.
No Elisp or Chez migration is required.

## Fractional glyph advances

In CMake Cocoa builds the CoreText driver caches each glyph's native
advance alongside its rounded width. On a displayed character, inspect
`(font-get (font-at (point)) :core-text-name)` for the PostScript name
of the selected font, including fallback. The `:core-text-advance`
property reports the space advance used for tabs, which can differ
from the advance of the character at point. A nil value means this
font uses the integer path.

The display iterator carries the rounding remainder across ordinary
glyphs, including changes of family, size and proportional spacing.
The C++ helpers in `src/core/scene.cpp` snap cumulative boundaries and
tab stops to logical pixels. A 7.2 pixel advance occupies 576 pixels
over 80 columns. A change of color can split a drawing run without
losing the remainder. Cocoa uses the resulting glyph widths for both
drawing and overhang measurement. The glyph matrix, cursor coordinates
and line heights remain integral. Use `posn-at-point` for visible
positions and `window-text-pixel-size` to measure a buffer range.

An automatic cluster with a single unadjusted advancing glyph uses
that glyph's native advance. Marks keep their offsets within the
cluster. Explicit compositions, multiple advancing glyphs, adjusted
base glyphs and explicit `(space :align-to ...)` elements retain their
original metrics and end the sequence. So do jumps in X and new rows.
Screen fonts and synthetic monospace fonts use the integer path.
Frame sizing still uses nominal columns.

The C ABI test covers 10,000 cells and tab boundaries. The Cocoa
`core-cocoa-cell-advance` test checks measured width, each position
and mouse hit across 41 characters, tabs, row resets, face changes,
italic text, cursor cleanup and full versus incremental redraws.
The mixed text fixture's hashes can change when the default font has
a fractional advance. `core-cocoa-mixed-advances` reopens the selected
fonts in a separate test module, measures each glyph directly via
CoreText and checks positions, hit testing and range width across
Menlo, Chinese fallback and Helvetica. `core-cocoa-accent-advance`
compares precomposed and decomposed accented text in Menlo.

## Fractional rasterization on Cocoa

CoreText advances stay in double precision through the glyph cache and
display iterator. An ordinary `(space-width FACTOR)` display property
scales the native space advance before rounding when the result is at
least one logical pixel and below SHRT_MAX in the text area. The scaled
space contributes its remainder to the next glyph. Other widths retain
the legacy conversion. Explicit `(space :width ...)` uses a separate path.

The glyph matrix stores the signed distance from the rounded cell edge
to the ink origin, rounded to the nearest 1/256 point. The iterator keeps
the original remainder for subsequent positions. Reversed rows reflect
the end boundary. The offset affects glyph comparison and overhangs.
Default Cocoa passes it directly to Core Graphics for antialiased
outlines. Hardware and the rasterizer determine actual coverage. Only
atlas and verification recording quantize positions to 256 phases per
backing pixel. Color bitmaps and non-antialiased glyphs skip this path.

To reproduce on a graphical frame with IBM Plex installed, run this
on the previous release and the new build. Measure each line up to
the M with `window-text-pixel-size`, excluding the M.

```elisp
(with-current-buffer (get-buffer-create "*Fractional spaces*")
  (pop-to-buffer (current-buffer))
  (erase-buffer)
  (dolist (family '("IBM Plex Mono" "IBM Plex Sans"))
    (let ((start (point)))
      (insert (propertize (make-string 30 32)
                          'face (list :family family :height 170)
                          'display (list 'space-width (/ 1.0 3))))
      (insert "M\n")
      (message "%s %S" family (window-text-pixel-size nil start (+ start 30))))))
```

On macOS arm64 at 2×, the 30 spaces at 17 pt measured 90 → 102 pt
for IBM Plex Mono and 30 → 40 pt for IBM Plex Sans. Native targets
were 102 and 40.12 pt. In `core-cocoa-glyph-phases`, 16 leading
space sizes with the same snapped cell boundary produced 8 distinct
M bitmaps before and 16 after. The test compares each incremental
update with a full redraw. `core-cocoa-fractional-space-width` checks
Menlo and Helvetica hit positions, following ink and cursor cleanup.
The scene test covers 30,000 advances of 31/3 and atlas scales from
1× to 3× in steps of 0.25. Only 2× was measured on a real window.

### Shared Cocoa text boundaries

The matrix and Elisp position APIs retain integer logical coordinates.
For adjacent ordinary text glyphs, the glyph on the visual right owns
the boundary residual. Cocoa snaps the boundary to a backing pixel
and uses it for both background fills, the Metal backdrop, cursor
geometry and overhang clipping. Native mouse events map back into
the integer interval of the cell containing the point. At 2× this
distinguishes half-point edges. Glyph ink keeps its finer precision.
Row ends, stretch glyphs, boxes and stippled or specially clipped fills
retain conservative bounds. Decorations still use nominal run widths.

For fractional font sizes on ordinary Cocoa text rows, subtract adjacent
rounded baseline positions using the display iterator's row number.
Menlo 12.5 pt measures 14.55078125 pt per row here. Twelve advances
cover 175 logical points. A third of a point of additional line spacing
adds four points across those rows. Float line spacing and line-height
factors use cumulative rounding at integer sizes too. Integer-sized
fonts retain nominal ascent and descent to keep mixed-font scrolling
stable. Explicit height overrides and taller fallback glyphs can still
determine the final line box. The vertical matrix remains integral.

Run the Cocoa GUI and Metal checks. `core-cocoa-cell-boundaries` compares
the selected space pixels with both expected edges, probes native hits
on each side, moves box, hollow, bar and horizontal bar cursors, and
checks cleanup and cumulative height. `core-cocoa-cell-advance` catches
overhang clipping differences between incremental and full redraws.
The atlas retains its page limit. More phases can increase cache misses.

On the 2× arm64 Release build, with the same 30-character range as
above but using `(make-string 30 ?M)` at 17 pt, Input Mono Narrow
measured 307 pt and Input Mono Condensed measured 289 pt. The native
advances were 10.2309 and 9.6436 pt. The final local run passed 19 core
checks, 55 each for terminal and Cocoa, 217 Cocoa GUI checks and 234
Metal checks. An earlier Metal run counted full paints during local
input. Both isolated replay and the final suite saw zero full paints
for all twelve input steps. Long-session reproducibility remains open.

No Elisp or Scheme migration is needed. The optional font property
`:core-text-line-advance` reports the unrounded native distance.

Set the `variable-pitch` face family to select a proportional font
independently of the default. This does not activate variable-pitch mode.

## Experimental Metal presentation

Launch the CMake Cocoa executable with the environment variable set
for just that run. Leave it unset for the original CALayer path.

```sh
EMACS_COCOA_METAL=1 out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q
```

Core Graphics rasterizes on the editor thread. After unlocking its
BGRA IOSurface, the layer hands the surface to an ARC presenter in
`src/nsmetal.m`. A serial dispatch queue obtains CAMetalLayer drawables,
encodes a full texture copy and submits each command buffer. It receives
no editor or Lisp pointers. The normal path performs no GPU readback.
The main thread repairs reusable CPU images before incremental drawing.

After initial attachment, `ns_frame_up_to_date` offers a completed
Metal frame after mouse highlighting. This keeps split-window edits
together and gives the renderer a chance to start before the next
AppKit update. The existing layer display method leaves an active
drawing context alone, checks damage before handing off a scene, and
clears the consumed context. A later display callback with no further
drawing does nothing. AppKit still handles initial attachment, changes
outside redisplay and ordinary Cocoa. The editor never requests a
drawable or waits for GPU completion here.

Each layer keeps up to two submitted sources and one replaceable pending
source. The next edit starts from the latest CPU image, including pending
changes. No surface in that set can be selected as a writer. A change
of dimensions or backing properties detaches the presenter. Late
completions cannot publish into its replacement. If presentation setup
or submission fails, the layer displays its latest CPU surface directly.
No Elisp or Scheme migration is required.

With module support, a graphical login and macOS 10.15.4 or later,
run both paths on the same display with the same fonts.

```sh
cmake --build --preset elisp-cocoa --target check-cocoa-gui
MTL_DEBUG_LAYER=1 cmake --build --preset elisp-cocoa --target check-cocoa-metal
```

The second target uses `EMACS_COCOA_METAL=verify`. A burst of twelve
updates exercises coalescing. The test compares drawable readback
against every visible byte of the source, excluding row padding. It
also replaces a layer with work outstanding and forces a size mismatch
to check fallback. The log reports checked frames, coalesced updates,
window visibility, last presented serial and skipped drawables.
A visible window requires a positive presentation time for the burst
or a newer frame. An occluded window can receive only skipped callbacks.
A run reporting `visible=0` and `presented-serial=0` validates GPU copies
and callback delivery without establishing on-screen presentation.
The text hashes in both suites sample the CPU bitmap before presentation.
Verification also enables window glyph rendering. The test drains old
frames, inserts two lines of 12.5 point Menlo and requires new GPU
glyph draws as well as matching readback.

### Mixed-script scroll measurement

Run `cmake --build --preset elisp-cocoa --target bench-cocoa-scroll` in a
visible desktop session. Two dedicated editors scroll a line at a time
through Chinese, Japanese, Korean, supplementary Han, emoji and code.
The benchmark pumps native events against an absolute schedule. It reads
new profiler completions every six updates and rejects lost history or
a materialized source. Each tuple gives count and nearest-rank P50,
P95 and P99 in milliseconds. `visible` counts positive window visibility
samples out of 20. `achieved` measures requests per second. Display
intervals use the difference between successive Metal presentation
timestamps. They include pacing and missed refreshes. Ordinary Cocoa
has no equivalent presentation telemetry here.

The Atlas budget lines give exact exceedance counts (including equality)
for the synchronous step, drawing through offer and, when available,
drawing through display. In a 597 × 508 run with the display asleep,
before adding these probes, 120 requests per rate produced 114 and 61
offers at 60 and 120 Hz. Main P95 was 2.120 and 1.602 ms. Afterward
the same command produced 120 and 61 offers with main P95 of 1.875 and
3.246 ms. Drawing through offer took 12.353 and 16.237 ms at P95.
At 120 Hz, 58 of 61 offers took at least 8.33 ms even though all 120
synchronous steps finished below that threshold. All offers were
skipped in both builds. These data illustrate deferred work and variable
AppKit scheduling under occlusion. They establish neither a speedup
nor visible frame performance.

Repeat `bench-cocoa-scroll` at a75ee2c95bc and after handing off
completed frames inside redisplay. The same occluded 597 × 508 Atlas
window received 120 one-line requests per rate. Times are P95 ms.
The two final runs use the same presenter code.

| Build | Hz | Offers | Draw to offer | Main | Draw to offer ≥8.33 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Before | 60 | 120 | 6.574 | 1.874 | 0 |
| After 1 | 60 | 120 | 0.950 | 3.529 | 0 |
| After 2 | 60 | 120 | 0.974 | 2.072 | 0 |
| Before | 120 | 61 | 16.830 | 1.758 | 60 |
| After 1 | 120 | 120 | 0.788 | 2.851 | 0 |
| After 2 | 120 | 120 | 0.867 | 1.837 | 0 |

The renderer received all scroll steps and executed 120 scroll blits
per rate. Main-thread calls now cover damage and handoff, and their
P95 increased. Input polling also repaints the cursor after each step.
The two runs each prepared 240 surfaces per rate. At 120 Hz repairs
rose from 19,515,392 to 50,692,096 bytes. Delaying focus acquisition
until the first write did not reduce this work and was discarded.
The cursor can be partially erased even while marked on, so skipping
its repaint needs stronger evidence. The display was asleep and all
offers were skipped. Visible timing, cursor flicker and the relative
cost of Metal versus Cocoa remain open.

One ARM64 macOS run with a 597 × 508 logical pixel window yielded
the following P95s over 120 requests per case. All 20 visibility
samples were positive in each case. No source layout was populated.

| Backend | Requested Hz | Achieved Hz | Main ms | Displayed | Display interval ms | Offer to display ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Cocoa | 60 | 60.0 | 4.104 | unknown | unknown | unknown |
| Cocoa | 120 | 119.9 | 2.668 | unknown | unknown | unknown |
| Atlas | 60 | 60.0 | 3.765 | 120 | 16.671 | 23.703 |
| Atlas | 120 | 119.9 | 2.078 | 119 | 8.338 | 48.603 |

At 120 requests per second, one pending update was coalesced. The P95
queue delay was 8.094 ms and drawable acquisition took 8.631 ms.
Command encoding took 0.151 ms, commit 0.013 ms and GPU execution
0.336 ms at P95. The display interval P99 reached 16.667 ms. Investigate
queue depth before increasing atlas throughput. These synthetic results
do not establish the refresh targets or a real editing advantage over
Cocoa. Keep Cocoa as the default.

### Queue depth comparison

A second series compared the editor's two in-flight surfaces and
the default three drawable slots against smaller limits. To reproduce,
change the `busy.count` threshold in `src/nsmetal.m` from two to one
for the single-surface case and set `layer.maximumDrawableCount` to
two after assigning the device for the double-drawable case. Rebuild
Cocoa and repeat `bench-cocoa-scroll` under the same conditions.
The table covers 120 requests at 120 Hz for each combination.

| In flight | Drawable slots | Displayed | P95 offer to display ms | P95 interval ms |
| ---: | ---: | ---: | ---: | ---: |
| 2 | 3 | 120 | 31.496 | 8.334 |
| 1 | 3 | 112 | 48.072 | 16.667 |
| 2 | 2 | 118 | 40.081 | 8.334 |
| 1 | 2 | 116 | 39.242 | 8.336 |

Shortening the queue did not reliably improve display latency. All
configurations displayed 120 of 120 requests at 60 Hz. The two
baseline runs also varied substantially at 120 Hz. Keep the current
limits. The new per-frame outcome events distinguish downstream skips
from coalescing on subsequent runs. With the original limits restored,
the next visible run recorded 120 offers at 60 Hz and 119 at 120 Hz.
All 239 offers had a positive presentation outcome. The 120 Hz case
had one fewer offer than requests, which needs investigation before
the point of submission. Offer-to-display P95 was 40.160 ms there.
The separate burst test verified at least nine coalesced frames in a
12-offer burst.

### Verified Metal scroll copies

Each writer records up to eight vertical moves in backing pixels. The
damage core composes consecutive moves by intersecting the first
destination with the second source in the same horizontal interval.
Independent moves can coexist, including those in stacked windows.
At capacity a larger move replaces the smallest. After painting the
editor finds the longest run of matching rows in each move against
the same previous surface. This excludes
changed cursor and selection pixels. Pending and submitted frames retain
their own source surface until replaced or completed. The renderer
reserves disjoint destinations before encoding glyphs and fills, then
blits those rectangles and the unclaimed reference pixels. A missing
history texture falls back to the current image. Cocoa remains the default.
No Elisp or Scheme changes are required.

Before this stage the presenter issued zero previous-surface copies.
Run `check-cocoa-metal` for six bidirectional scrolls with pixel readback
(6,856,704 pixels copied). In two occluded `bench-cocoa-scroll` runs
at 120 requests/s with 61 offers each, recording just the last move
covered 3,464,064 pixels and composing moves covered 59,401,728.
The latter also covered 122,204,160 pixels over 120 offers at 60 Hz.
These measurements describe reuse only. No visible presentation was
observed. CPU scrolling still updates a complete reference image and
verification adds a row comparison pass. Visible latency and the cost
of maintaining the reference remain open.

The split-window test in `cmake --build --preset elisp-cocoa --target check-cocoa-metal`
scrolls two panes in opposite directions for six updates, draining the
renderer between steps. With the same workload on `be7a8891fa9` and this
change, the previous surface supplied 3,465,216 pixels in six copies
and 6,868,992 pixels in twelve copies respectively. The single-window
case stayed at six copies and 6,856,704 pixels. GPU readback matched the
CPU reference. The window was occluded in both runs. The probe counts
successful rectangles, so multiple copies can belong to one frame.
The CPU still moves reference pixels and checks each candidate. Reducing
those costs and measuring visible presentation remain open.

### Reusing equal pixels in the CPU scroll image

For a verified translation from row A to row B, the latest B equals
the older A. If the tile containing A did not change between those
frames, the latest A and B agree. This also proves equality for a
reverse scroll. The C++ damage core copies only the remaining horizontal
spans in overlap-safe row order. Drawing earlier in the current writer
invalidates this proof for both source and destination bands. A raw
context, changed displacement, different horizontal extent or missing
history falls back to ordinary row moves. The presenter keeps the mask
with the latest CPU frame even when that frame awaits GPU submission.
No extra pixel scan is needed. Verification saves a separate copy of
the source before moving, then compares the destination row by row.

Run `cmake --build --preset elisp-cocoa --target check-cocoa-metal` to exercise
both CPU and GPU comparisons. The six bidirectional moves wrote 7,303,680
of 28,311,552 requested CPU bytes. The GPU still copied 6,856,704 pixels.
No Elisp or Scheme changes are required.

Run `cmake --build --preset elisp-cocoa --target bench-cocoa-scroll` to compare
the mixed-script workload with `80fc8cc3814`, which moved every requested
row. One macOS run at 597 × 508 logical pixels gave the following results.
Both runs had zero visible samples, so these times measure synchronous
redisplay only. The byte counts exclude writer repair and GPU copies.

| Requested Hz | Offers | Requested bytes | Written bytes | Main P95 before ms | Main P95 after ms |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 60 | 120 | 508723200 | 61243392 | 4.287 | 3.824 |
| 120 | 61 | 508723200 | 497577984 | 4.707 | 2.856 |

Multiple scrolls per writer often yield a different verified displacement
from the next single step. The 120 Hz run saved little traffic, and the
timing variation does not establish a display latency improvement.

The portable `damage_bench` below also alternates 32-row moves up and
down. In the sparse case the first 64 bytes vary per row and the rest
repeat every 32 rows. In the dense case all columns vary. The benchmark
computes damage and verifies each move outside the timed section, then
checks final image equality. Median microseconds on the same Mac over
100 moves after ten warmups were as follows.

| Width | Sparse full | Sparse reuse | Dense full | Dense reuse |
| ---: | ---: | ---: | ---: | ---: |
| 1920 | 125.9 | 5.5 | 113.0 | 106.7 |
| 3840 | 402.9 | 30.2 | 483.2 | 440.1 |

### First scroll and independent panes

When no previous translation applies, the Metal presenter first
finishes pending repairs. The C++ writer copies the requested rows
in overlap-safe order, recording the destination tiles and all bands
touched before the move. The GPU planner can trust the translation
on rows whose source was untouched before the copy and whose destination
remained untouched afterwards. Other rows still require pixel comparison.
This proof applies to the latest matching translation only. The frame
retains a separate union of stores from every pane, including earlier
moves that no longer have a matching trace. A new cursor or selection
adds its own tiles. A change of backing scale forces full inspection.
Fractional destinations still use whole bands.

The `damage_bench` target times a first upward scroll of 32 pixels.
Only the leftmost 64 pixels vary between rows. The split case moves
the left half minus three pixels. Each trial resets the writer before
timing the copy, damage comparison and GPU rectangle verification.
The three paths rotate through all six orders. Each process checks
the masks and accepted heights and measures 102 trials after 12 warmups.
Values below are medians across three processes on this Mac, in
microseconds. The band and tile controls both use the previous row
copy. The tracked path uses the new copy and tile mask.

| Surface | Band P50 / P95 | Tile P50 / P95 | Tracked P50 / P95 |
| --- | ---: | ---: | ---: |
| 1920 × 1080 full | 457.8 / 491.7 | 458.4 / 500.2 | 300.8 / 319.6 |
| 1920 × 1080 split | 426.4 / 444.5 | 326.4 / 351.2 | 221.9 / 246.0 |
| 3840 × 2160 full | 1716.7 / 1745.8 | 1715.2 / 1735.4 | 1110.4 / 1124.5 |
| 3840 × 2160 split | 1942.1 / 2132.5 | 1340.2 / 1447.9 | 905.4 / 1000.9 |

`check-cocoa-metal` passed 212 cases and verified 98 submitted
surfaces. Six left-only scrolls selected 2,197 of 13,680 candidate
tiles. Moving both panes in opposite directions yielded 12 GPU copies.
Verification still checks the full surface independently. The window
was occluded and no visible frame rate was measured. The CPU reference
still performs the first copy. Elisp and Scheme callers need no changes.
Native callers of `emacs_surface_finish` pass the frame tile mask after
the band mask, or NULL if complete store coverage is unavailable.

### Several scroll steps per CPU frame

At higher input rates AppKit can combine several one-line scrolls into
one presentation. A verified two-line displacement cannot establish
that neighboring lines agree. When the same move repeats without a
usable frame translation, the C++ core compares adjacent strips as tall
as one step. Each of up to 128 strips has a 64-bit mask of differing
columns. Processing starts at the outgoing edge, so copying one strip
never overwrites a later source. Both sides of a compared pair move
one step together. Their mask can therefore describe the preceding
pair on the next step.

The editor tracks writes since the last step separately from all writes
in the frame. This mask survives writer changes because a repaired writer
starts with exactly the latest image. Drawing in either strip forces a
fresh comparison. The incoming edge and partial strips are rechecked.
Raw contexts invalidate every band through the end of the writer.
Changing geometry, direction or layer generation discards the cached
comparisons. The cache holds no surface addresses. At this stage GPU copies still
required an independent final comparison with the preceding frame.
The later store tracking section describes how to narrow that scan.

Run `check-cocoa-metal` for bidirectional batches of four redisplays,
CPU reference checks and GPU readback. The portable `core.damage` test
compares 320 steps against complete row copies, including intervening
writes, direction changes, padding and partial edge strips. Elisp and
Scheme need no migration.

For the Atlas part of `bench-cocoa-scroll`, run the same command with
the two Cocoa builds (A = `f13bd1e95e5`, B = this change) in order
A B B A A B. Each process makes 120 requests at each rate. The table
reports per-column medians over three processes on macOS with 597 × 508
logical pixels and 508,723,200 requested CPU scroll bytes per case.

| Requests/s | Offers | Bytes A | Bytes B | Main P95 A ms | Main P95 B ms |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 60 | 120 | 61243392 | 61243392 | 2.810 | 3.085 |
| 120 | 61 | 493766656 | 49854464 | 4.268 | 2.466 |

The 60 Hz case used the existing frame history and showed a higher
main-thread P95. The repeated-step path still has a cold comparison
cost, and dense content can require copying every column. All visibility
samples were zero. The experiment does not measure display intervals.

### Metal glyph atlas

Run the offscreen renderer independently on a Mac with Metal support.
The `check-cocoa-metal` target also runs this check before its window tests.

```sh
MTL_DEBUG_LAYER=1 cmake --build --preset elisp-cocoa --target check-cocoa-atlas
```

`src/nsglyphatlas.m` rasterizes grayscale CoreText masks on demand and
draws instanced quads with premultiplied source-over blending. A page
holds 256 fixed 64 by 64 alpha slots (1 MiB) for one retained CTFont
and backing scale. The glyph ID and 1/256-pixel phase select a slot.
Color and clipping belong to the draw, so different colors reuse masks.
The render queue retains up to four pages in least-recently-used order.
Each page has a font identity, scale and rasterization mode. A full page
can still serve hits. A miss on a full page retries the whole run on a
fresh page before emitting any geometry. Call `beginFrame` once per
command buffer. Each frame may allocate up to four new pages. Once
that budget is exhausted, resident pages can still serve draws. Earlier
commands retain their own buffers until completion, so total in-flight
memory can exceed the 4 MiB resident atlas pool. Runs longer than 256
monochrome glyphs and oversized masks use the CPU fallback.

The test compares GPU pixels with an independent full-size CoreText
alpha bitmap for Menlo at 12.5 and 15.5 points, covering 1x and 2x
backing scales, scissoring, negative origin corrections and four
distinct phases. Single-layer coverage must match exactly. Overlapping
blue and red glyphs allow one byte of rounding in blended channels.
The test fills a page, exhausts the allocation budget and returns to
an earlier font. A second command buffer exercises eviction and reuse
without waiting for the first. Only the test waits for GPU completion.

### Color glyph pages

The mac-ct driver records color glyphs at their existing CoreText
positions, including automatic compositions. It leaves the reference
draw and advances unchanged. Each color page uses the same 1 MiB
allocation as a grayscale page but fits 64 premultiplied BGRA glyphs.
The atlas holds the layer's color space for its lifetime. The color
fragment shader reads the original channels without tinting them.
Offscreen draws preserve alpha for source-over blending.

Window draws sample the cell corner for an opaque background and include
its four bytes in the slot key. CoreText draws directly on that background
to preserve the target's edge colors. The renderer trims padding and
checks every remaining pixel against the final surface. Each accepted
glyph reserves one rectangle. A conflict or mismatch rolls back every
reservation in that run before encoding. Oversized glyphs, unsupported
phases, nonopaque cells and runs exceeding 64 color glyphs use the
reference path. The CPU reference draw still runs, and individual
rectangles can exhaust the frame's region budget. Elisp and Scheme
need no migration.

With Metal validation enabled, the offscreen test above compares eight
Apple Color Emoji draws at 1× and 2× with an independent full-size
CoreText image. Before this change the first color run was rejected.
The GPU now matches all bytes, including 5,692 pixels with different red
and blue values, with four hits and four misses. A one-byte change in
the second glyph rejects the pair without disturbing earlier geometry.
The window test in `check-cocoa-metal` recorded ten color glyphs in
mixed Chinese and Latin text on two backgrounds, including the joined
woman technologist emoji. Whole-frame readback matched the CPU surface.

The mixed-script `bench-cocoa-scroll` Atlas workload was run with A =
`e6cbf67dc17` and B = this change in order A B B A A B. The table gives
medians across three processes for each statistic in milliseconds.

| Requests/s | Main P50 A | Main P50 B | Main P95 A | Main P95 B | Encode P95 A | Encode P95 B |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 60 | 2.399 | 2.251 | 3.456 | 3.620 | 0.333 | 0.333 |
| 120 | 1.774 | 1.637 | 2.601 | 4.543 | 0.349 | 0.275 |

The higher main-thread P95, particularly at 120 requests/s, needs
investigation. Encoder P95 did not show the same increase. All windows
were occluded. This measures coverage and processing costs only.

### Window glyph rendering

Use the experimental atlas without GPU readback for one session or
run its GUI regression suite.

```sh
EMACS_COCOA_METAL=atlas out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q
EMACS_COCOA_METAL=atlas cmake --build --preset elisp-cocoa --target check-cocoa-gui
```

The mac-ct driver records up to 128 ordinary text runs per update.
Each contains at most 256 glyph IDs, backing positions and phases.
The C++23 recorder in `src/core/glyph-scene.h` packs these into a
single geometry array with ordered commands carrying offsets, font
indices, scale and ink. The Objective-C++ bridge in `src/nsframescene.mm`
seals the arrays by transferring ownership to an immutable frame and
retains the matching CoreText fonts. Only the producer touches the
recorder. Failed appends leave the earlier commands intact. The frame
outlives reads of its geometry and fonts on the serial queue. No Lisp
objects enter the scene and no Lisp callbacks enter the C++ bridge.
The presenter snapshots the scene with its source surface. Coalescing
replaces the pair together. The render queue visits runs in redisplay
order and switches pages as the font changes.
It builds coverage masks with the editor's bitmap smoothing because
alpha-only CoreText contexts can produce different edges.

For each candidate the renderer checks that a single opaque BGRA
color per coverage level reproduces every pixel in the final ink
rectangle. The resulting palette accounts for display color conversion.
Overlapping ink, conflicting colors, missing full coverage or an actual
intersection with an accepted rectangle cause a fallback. Disjoint runs
can share the same rows. The mixed-font window test requires two font
switches on one baseline, from regular Menlo to bold and back.

Metal draws the background and indexed glyphs inside each accepted
scissor rectangle. The C++ planner in `src/core/regions.cpp` sweeps the
top and bottom edges to find the remaining pixels. A top edge splits
one uncovered interval. A bottom edge joins two. Unaffected intervals
continue vertically, limiting blits to at most three per accepted run
plus one. Adjacent rectangles can touch without leaving a gap. The
`core.regions` test checks that every pixel is drawn or copied exactly
once across shuffled tiles and 300 randomized layouts. Whole-frame
GPU readback checks the combined result, including scroll copies,
cursor changes and decorations.

### Glyph scene verification

`core.glyph-scene` holds a frame of 32,768 glyphs on two reader threads
while the writer seals 100 successors. It also checks rejection of
invalid phases and scales, clear and reuse. The test passed with
ASan/UBSan and separately with TSan. Cocoa and Metal verification passed
190 and 194 cases respectively. GPU readback matched 32 surfaces,
including a mixed-font run. The window was occluded for that verification
run. No visible refresh rate can be inferred from it.

```sh
ctest --preset core -R core.glyph-scene
cmake --build --preset elisp-cocoa --target benchmark-cocoa-scene
```

The standalone benchmark records and seals 80 lines of 80 glyphs, all
with the same font. It excludes shaping, rasterization and presentation.
On ARM64 macOS, median time per frame over five batches of 2,000 frames
after one warmup batch fell from 17.482 µs at `3ea46128b9a` to 14.210 µs.
To repeat the baseline, compile `test/core/scene-record.m` from `f334f05f05a`
against that revision's headers and link the Cocoa build's
`CMakeFiles/temacs.dir/src/ns*.o` and `libemacs_core.a` with the
frameworks listed for `scene_record_bench`.

### Opaque fills in the Metal scene

In atlas and verification modes the editor thread records up to 128
opaque rectangles per frame alongside glyph runs. It converts the color
to target BGRA and seals the backing-pixel bounds and role in the C++23
scene. No NSColor or graphics context crosses the queue boundary.
Candidates include cleared areas, stretch backgrounds, bar cursors,
solid underlines, overlines, strike-throughs, dotted and dashed
underlines, simple face boxes and hollow cursors.

The recorder splits outlines into disjoint strips, assigning corners to
the horizontal edges. A patterned underline uses one rectangle regardless
of length. The validation pass checks alternating runs in absolute backing
coordinates, including partial first and last runs. Each dot spans one
line thickness and each dash spans three. Gaps must share one opaque
color. When at least one pattern passes, a fragment shader selects ink
or gap by backing x and handles solid instances in the same draw. An
opaque BGRA word has its high byte set to 255, leaving small integers
available as indices into the per-batch style table. Solid-only batches
keep the original pipeline. No Elisp or Scheme migration is required.

On macOS arm64, compare `19785d7f9d4` with this change using the same
new test file and each build's matching probe. The old renderer prints
its counters before failing the new coverage assertions.

```sh
EMACS_COCOA_METAL=verify out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs \
  -Q --no-splash -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
  -l "$PWD/test/core/cocoa-smoke.el" \
  --eval "(let ((s (ert-run-tests-batch 'core-cocoa-metal-patterns))) (kill-emacs (ert-stats-completed-unexpected s)))"
EMACS_BENCH_SCROLL_LINES=3 cmake --build out/elisp-cocoa --target bench-cocoa-scroll
MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal
```

Eleven forced redraws changed from zero accepted decorations and cursor
edges to 66 decorations and 44 cursor edges. Median main-thread redraw
time excluding the wait for readback was 5.419 vs 3.238 ms in the isolated
test. The validation-layer suite checked 277 frames with no mismatches.
The display was asleep and skipped all presentations. Three-line atlas
scrolling (120 steps, 597 × 508) had mixed main-thread results. At 60 Hz
P50/P95 went from 2.091/3.442 to 2.597/3.555 ms and at 120 Hz from
1.153/2.019 to 1.094/1.412 ms. These single runs establish coverage,
with insufficient evidence for a general speedup or visible latency gain.

The renderer checks up to 262,144 pixels per frame, with at most 65,536
per candidate. Every pixel must agree with the final Cocoa raster.
Verified scroll regions reserve their destinations first. The C++23
recorder stores the number of preceding fills in each glyph command.
The Metal queue replays consecutive fills in one instanced draw before
the corresponding glyphs and drains trailing fills even on a frame
without text. Failed additions leave the recorded prefix unchanged.
The validation budget spans all batches in a frame. Each accepted
rectangle owns its pixels exclusively. The reference surface supplies
the rest, including clipped, overpainted or translucent content.

Each recorder retains one immutable color and destination color space
to reuse a matching BGRA conversion. The frozen scene holds only the
converted value and geometry for each fill. The Cocoa CTest case
`editor.scene-record` changes the target space and source color and
checks the fill boundaries. The native atlas test also exhausts one
budget across eight separate batches and checks the next frame.

With the commands below, macOS arm64 runs at `44ac12a7a7f` and with
ordered replay measured these recording times. Run the two executables
in AB BA BA order. For each process discard the first cycle, take the
median of five batches of 2000 frames and then the median across
processes. The repeated fills use one color. This excludes encoding
and presentation.

| Scene | Before µs/frame | Ordered µs/frame |
| --- | ---: | ---: |
| 80 text runs | 13.686 | 13.457 |
| With 80 fills | 18.695 | 14.171 |
| With 80 backdrops | 14.002 | 13.598 |

Cocoa, atlas and verification passed 202, 212 and 214 tests. Metal
API validation was enabled. Verification matched 254 frame readbacks.
All 254 presentations were skipped. A separate run of
`EMACS_BENCH_SCROLL_LINES=3 cmake --build out/elisp-cocoa --target bench-cocoa-scroll`
also reported zero visible frames on both builds. Atlas main-thread
P95 changed from 2.525 to 2.810 ms at a requested 60 Hz and from
3.290 to 2.316 ms at 120 Hz. Encoder P95 increased from 0.419 to
0.530 ms and 0.356 to 0.428 ms respectively. Interleaving may require
additional draws. Each rate had 120 offers and no unresolved frames.
These single runs cannot establish a visible speedup. Cocoa remains
the default. Independent rendering of overlapping layers, eliminating
redundant CPU work, incremental layout and a shared terminal consumer
remain open. Elisp and Scheme interfaces are unchanged.

```sh
cmake --build --preset elisp-cocoa --target check-cocoa-gui
EMACS_COCOA_METAL=atlas cmake --build --preset elisp-cocoa --target check-cocoa-gui
MTL_DEBUG_LAYER=1 cmake --build --preset elisp-cocoa --target check-cocoa-metal
cmake --build --preset elisp-cocoa --target benchmark-cocoa-scene
```

On ARM64 macOS the suites passed 192, 196 and 198 cases. An isolated
fill-only pass compared both edges against expected BGRA bytes and
rejected a one-pixel mismatch. The editor fixture previously had no
GPU fill path. It now drew 10 backgrounds, three decorations and one
cursor in both Metal modes. Verification matched 44 surfaces with a
visible window and one skipped presentation. A single 30.212 ms
input-to-display sample cannot establish scrolling P95. Region and
concurrent scene tests passed ASan/UBSan and TSan separately.

The recording benchmark alternates the same 6,400 glyphs with zero or
80 additional sRGB decoration commands. After a warmup pair, medians
over five batches of 2,000 frames were 13.788 and 18.759 µs per frame.
This measures additional producer cost only. Pixel validation, GPU
execution and presentation are excluded.

No application Elisp or Scheme changes are required. The private test
probe adds three counters before visibility. Use the named accessors
in `test/core/cocoa-metal.el` for that list.

### Wavy underlines and bevels

The ordered scene records a candidate across the middle of a wavy
underline, leaving two points at each end for clipping. At 1x and
2x the C++ region planner takes one four-point period from the final
Cocoa pixels, checks opacity and horizontal variation, and compares
every repetition including the partial tail. A successful draw uses
the Metal pattern shader with local coordinates. Each tile consumes
four or thirteen of the 128 four-word style slots, including its
header. An exhausted table leaves further patterns to the copy path.
Solids can still draw. No surface pointer survives validation.

Raised and pressed borders use disjoint solid strips inside the corner
joins. A thick light edge has a separate dark outer stroke. Cocoa now
draws that stroke on the right edge too, fixing a duplicate left stroke.
Existing Elisp face specs and Scheme callers need no changes.

Use the same test file and probe as the pattern test above, replacing
the final evaluation with the following expression for both builds.

```elisp
(progn (core-cocoa-measure-decorations) (kill-emacs 0))
```

Two isolated runs per version in old/new/new/old order on macOS ARM64
measured 11 forced redraws each. Times are median main-thread ms
excluding the wait for verification.

| Case | Accepted before → after | 5368b955dbd | With scene commands |
|---|---:|---:|---:|
| Waves | 0 → 22 | 6.956, 6.383 | 6.487, 7.012 |
| Raised and pressed borders | 0 → 110 | 6.367, 7.257 | 4.014, 7.023 |

Timings overlap. The Metal validation suite checked 227 frames with
zero visible presentations. The standalone atlas test reads back 1x
and 2x tiles, a full style table and a subsequent solid draw. Cocoa
still rasterizes the reference image. A future direct renderer needs
independent coverage for antialiased slopes, clipped ends and corners.

### Selection and text backgrounds

Region overlays resolve to faces before the macOS font driver runs.
For ordinary text with a non-default background, the driver passes
the full run bounds through the immutable glyph command. The render
queue receives no overlay, face or buffer reference.

The indexed atlas pass used to draw only the bounding box of the ink.
It can now extend the background quad and scissor to the run boundary
without adding a draw call. The four margins must agree with the
zero-coverage color and the expanded rectangle must remain disjoint
from earlier draws. A mismatch keeps the original ink-only path. A
run with no ink can draw a single background quad after a complete
uniformity check. Both cases share an additional 262,144-pixel scan
budget per frame. A failed scan consumes its allowance. Stippled or
overlapping text, glyphs overhanging their cells and complex shaping
can still require reference pixels.

Run the Cocoa commands above to reproduce `core-cocoa-metal-region`.
It activates a real mark, shrinks the region to spaces, clears it and
selects those spaces again. Shrinking leaves the unchanged spaces in
place. The two paths must produce identical text-area hashes and both
must restore the plain line. The new private `core-metal-backdrop-pixels`
accessor counts completed GPU background pixels outside the ink box
for **all** eligible faces. Public Elisp and Scheme APIs are unchanged.

The default, atlas and verification runs passed 192, 197 and 199 cases.
Both Metal modes drew 5,316 additional background pixels for the text
selection and 1,320 for three spaces. Previously both margins came from
the reference blit. Verification matched 53 surfaces with a visible
window and one skipped presentation. Region and concurrent scene tests
also passed under ASan/UBSan and separately under TSan.

The scene benchmark now cycles through plain glyphs, separate fills
and full text backgrounds. On ARM64 macOS, after one warmup cycle,
the median of five 2,000-frame batches was 13.609 µs for plain text
and 13.759 µs with 80 background bounds. This measures recording cost.
The renderer still consults the CPU surface and frame-time gains
remain unverified.

### Reusing text on the editor thread

In atlas mode, a repeated run can skip foreground color conversion,
font setup and Core Graphics glyph rasterization. Set
`EMACS_COCOA_RASTER_CACHE=0` to disable CPU text reuse in this mode.
Verification always enables it.

The C++23 cache in `src/core/raster.cpp` keeps at most 64 recent samples
with a combined 8 MiB limit on retained pixels per layer generation.
When all input rows are identical, it keeps one reference row. Otherwise
it stores the full input clip. Output storage spans the first through
last changed row. A geometry hash rejects misses. Hits require equality
of font identity, scale, foreground, color mode, clip dimensions, glyphs
and relative positions including phase. Every input row must also match
before replay. Bitmap row padding never enters the comparison. Relative
positions allow a whole line to move by integral backing pixels. Other
writes still see a complete CPU image, including during scrolling and
presentation fallback. Detaching the layer drops its samples.

Runs shorter than eight glyphs, overlap draws, fractional clips and
input clips larger than 512 KiB go through normal drawing. Verification
rerasterizes hits, compares all rows before replay and keeps the native
result on mismatch. The window tests exercise repeated redraws, face
color changes, scrolling and cache reset on layer replacement.

Run the following comparison from a graphical login with module support.

```sh
cmake --build --preset elisp-cocoa --target bench-cocoa-repaint
```

The benchmark loads 40 identical or individually numbered lines in three
separate processes. It reports median and 95th percentile synchronous
redraw times for the last 90 of 100 iterations, replay counts across all
100 and retained sample bytes at the end. One local Release run gave
these median times in microseconds.

| Lines | Full copy | Atlas without CPU cache | Atlas with CPU cache | Cached pixel bytes |
| --- | ---: | ---: | ---: | ---: |
| Identical | 1096 | 1126 | 1141 | 210560 |
| Numbered | 1107 | 1135 | 1136 | 3265920 |

These results show no median speedup. The benchmark includes recording,
lookups and pixel copies and excludes waiting for GPU completion and
visible display. The default Cocoa path and full-copy Metal mode remain
unchanged.

### Reusing wave strokes

Atlas mode shares the layer's bounded text raster cache with wave
underlines. Each wave uses the source color space as the retained
resource, its exact four color components, backing scale, absolute
pixel origin, dimensions and every input pixel in the three-point
band. A hit avoids the per-segment Cocoa strokes. Native drawing still
handles first use, changed backgrounds and descenders, short runs,
split or partial clips and unusual transforms. Detaching the layer
releases both kinds of resource. The existing
`EMACS_COCOA_RASTER_CACHE=0` switch also disables wave reuse in atlas
mode. No Elisp or Scheme migration is needed.

Keep the full origin in the key. An earlier experiment using only the
horizontal phase produced 42 pixel mismatches in the repeated redraw
fixture in the full verification suite. With absolute coordinates all
336 repeated strokes matched fresh Cocoa draws. The tests also change
the horizontal origin by one point, ink, background and underlying text.
Build the current probe alongside the test because the status list now
includes a separate wave replay counter.

```sh
cmake --build out/elisp-cocoa --target emacs-elisp cocoa_input_probe
EMACS_COCOA_METAL=atlas out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs \
  -Q --no-splash -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
  -l "$PWD/test/core/cocoa-smoke.el" \
  --eval '(progn (core-cocoa-measure-wave-replay) (kill-emacs 0))'
MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal
```

On macOS ARM64, two runs per build in old/new/new/old order measured
21 forced redraws of 16 long decorated rows. Main-thread medians were
10.024 and 10.307 ms at 004cfc17310 and 6.053 and 5.875 ms with reuse.
The four full-height 340-point strip hashes matched. Each run submitted
336 wave decorations. The separate verification suite checked 293
frames with no visible presentations. This workload measures repeated
drawing at fixed positions. Cold draws, scrolling to different origins
and visible presentation latency remain separate work.

### Incremental repair in the default Cocoa backend

A double-buffered Cocoa layer now remembers the IOSurface ID of the
previous front and a 512-byte union of touched tiles. When that surface
returns as a writer, the shared C++ damage code copies only these spans
from the current front. Updating the front in place accumulates further
damage until the other buffer rotates back. Surface IDs refer only to
the current generation of the layer's retained pool. Releasing the
pool invalidates the ID. A new or unknown writer, raw context access
or missing bounds requires a full copy on the next rotation. A broad
scroll can still cover most tiles. The Metal presenter keeps its own
per-surface history for multiple in-flight frames.

For the historical cursor comparison, use the probe from b6cc8d6e01d
against both editors. The current probe also requires combined scrolling.

```sh
cmake --build out/elisp-cocoa --target emacs-elisp cocoa_input_probe
env -u EMACS_COCOA_METAL -u EMACS_COCOA_VERIFY_REPAIR \
  out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q --no-splash \
  -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
  --eval '(kill-emacs (if (core-cocoa-layer-repair) 0 1))'
cmake --build out/elisp-cocoa --target check-cocoa-gui
```

The offscreen fixture holds one surface in use at a time to produce
83 rotations and 20 in-place edits per scale on a 961 × 541 point
layer. It compares every visible pixel against the preceding frame
before each change. Work includes a small cursor, a partial edge tile,
a full repaint and an unrestricted writer. The following macOS ARM64
times cover acquisition and publication of 100 frames after four warmups,
excluding painting and shadow copies. Runs alternate old/new/new/old.

| Scale | 043ec7e74aa P50/P95 µs | Tile repair P50/P95 µs |
|---|---|---|
| 1× | 25.87/76.50, 25.00/27.92 | 2.33/3.21, 2.25/2.96 |
| 2× | 104.79/112.08, 101.17/107.33 | 2.88/8.00, 2.67/4.38 |

The GUI test target also sets `EMACS_COCOA_VERIFY_REPAIR=1` to check
each partial repair against the full source and abort on divergence.
Exclude this extra scan from timing. These numbers do not measure
visible frame latency or GPU traffic. Elisp and Scheme are unchanged.

### Combining Cocoa rotation and vertical scrolling

After a vertical scroll, the next known alternate writer defers repair.
The layer retains the read-locked front until a scroll, unrestricted
access, publication or teardown. Each tracked clip first repairs its
horizontal bands. The first eligible move reads those bands from the
writer in overlap-safe order to preserve earlier drawing. It reads
untouched bands from the front. The remaining repair omits only tiles
completely overwritten by the move. A second move uses the ordinary
repaired writer. In-place updates, unknown buffers and Metal keep
their existing paths. No Elisp or Scheme changes are required.

Run `cmake --build out/core --target damage_bench` and
`out/core/damage_bench --cocoa`. The macOS ARM64 fixture alternates
two buffers, reversing a 32-pixel translation every eight iterations.
It compares the final images and times 100 steps after ten warmups.
The baseline repairs stale tiles before copying rows. With half the
width populated, the results were as follows.

| Pixels | Separate P50/P95 µs | Combined P50/P95 µs | MB written per step |
|---|---|---|---|
| 1920 × 1080 | 354.9/432.3 | 234.2/286.3 | 16.18 → 8.20 |
| 3840 × 2160 | 1309.7/1441.4 | 1052.7/1203.2 | 65.73 → 33.22 |

Comparing line endings before copying cost about 1.9 ms at 4K with
half-width content and was discarded. These timings exclude IOSurface
locks, painting and presentation. The Cocoa rotation probe also checks
24 frames per scale against an independent image, including 20 combined
moves each at 1× and 2×, split edge tiles, direction changes, earlier
ink and raw access. Run the scroll probe on the new editor only.
Visible latency at 120 Hz and lock contention still need measurement.

### Measuring CPU surface repair

Each cached Metal surface tracks up to 64 by 64 stale tiles in 512 bytes.
The Cocoa layer accumulates the union of clipped drawing rectangles
in a second 512-byte mask for each writer. It rounds the rectangle edges
outwards in backing pixels. After Core Graphics flushes, the editor
compares visible BGRA pixels in the selected tiles with the latest
image. It still repairs whole stale bands before drawing so a later
clip cannot overwrite an earlier edit. A raw context or an update
without recorded bounds requests a full scan. Each tracked scroll
adds its destination stores to the same mask before a later translation
can replace the trace. The presenter merges changed tiles into every
older surface's mask, including surfaces still in flight. Identical
updates leave any pending submission intact. A new writer gets a full
copy. A returning writer copies adjacent stale tiles in spans, ignoring
row padding. A failed comparison lock discards the masks so subsequent
writers get a full copy.

The Metal verification target repeats the comparison across all rows and
checks repaired pixels against the complete source. Its burst reports CPU
bytes copied on reuse alongside the equivalent full copies. This excludes
initial copies, comparison reads and GPU traffic.

Run the portable CPU microbenchmark separately from CTest.

```sh
cmake --preset core
cmake --build --preset core --target damage_bench
out/core/damage_bench
```

Two buffers alternate for 160 updates, with the first ten excluded from
timings. The benchmark checks final image equality. In one local Release
run at 3840 by 2160, changing one byte on each of 16 rows took a median
419 µs with a full copy and 15 µs with repair and comparison. Replacing
all pixels took 706 µs and 731 µs respectively. The scan can cost more
than it saves on large updates. These timings exclude IOSurface locks,
Core Graphics, GPU work and display scheduling.

### Horizontal clipping for small updates

The same `damage_bench` command compares band and tile scans in one
process. Each pair starts from the same pixels and must produce the
same image. The cursor changes one byte on each of 16 adjacent rows
at one horizontal position. The full control overwrites the surface.
The timer includes repair, the edit, clip tracking and comparison.
These are medians of the per-process P50 and P95 values from three
Release runs on this Mac, in microseconds.

| Surface and edit | Band P50 | Tile P50 | Band P95 | Tile P95 |
| --- | ---: | ---: | ---: | ---: |
| 1920 × 1080 cursor | 6.8 | 0.3 | 9.2 | 0.4 |
| 3840 × 2160 cursor | 13.8 | 0.9 | 23.4 | 1.2 |
| 1920 × 1080 full | 171.9 | 166.9 | 188.9 | 183.0 |
| 3840 × 2160 full | 659.1 | 663.3 | 677.9 | 681.7 |

Full repaints show no consistent gain. The 4K control was slightly
slower. This reduces comparison reads for small edits. The number of
stale tiles copied on reuse is unchanged, and a new surface still
requires a complete reference image.

`check-cocoa-metal` independently recomputes the complete mask and
checks GPU output against the CPU reference. Its twelve small writes
compared 20 of 760 candidate tiles. All 212 tests passed with 86
checked surfaces. The window was occluded, so the run provides no
visible presentation timing. The private test probe adds
`core-metal-compared-tiles` and `core-metal-band-tiles` before visibility.
Use `core-metal-visible` for visibility instead of a fixed list offset.
Editor Elisp and Scheme interfaces are unchanged.

In a separate `bench-cocoa-scroll` run at 597 × 508, the display was
asleep throughout. At 60 and 120 requests per second, Cocoa main-thread
P95 was 3.617 and 2.895 ms. Metal Atlas measured 1.753 and 3.221 ms.
All four trials recorded zero Rope materializations. Metal recorded
120 and 61 offers respectively, all skipped. Neither the main-thread
timings nor the request count establishes a displayed frame rate or a
consistent Metal advantage. Cocoa remains the default.

### Accounting for slow scroll requests

Use `(jank-profiler-call 'benchmark #'my-step)` around a synchronous
workload, then `(jank-profiler-breakdown 'benchmark)` after it finishes.
The optional second argument accepts a completion-ordered list across
successive cursor reads. Walking it backwards assigns children to their
outermost recorded call. Sum exclusive nanoseconds by kind before
converting to milliseconds. Detached frame and request durations overlap
the caller and stay separate. An overwritten child leaves a residual in
`:missing-ms`. This cannot recover an absent root or distinguish unprobed
work inside a retained span. Check cursor loss separately.

`bench-cocoa-scroll` checks all 120 calls per rate and prints the slowest
six. The new phases cover the event drain in explicit redisplay, frame
update, Cocoa focus acquisition, scroll copy and display context release.
Elisp readers with closed lists of event kinds should accept these five
kinds and `benchmark`. Event vectors are unchanged. Scheme needs no changes.

In one 597 × 508 occluded run the slowest 120 Hz requests spent 16.730
of 19.748 ms (Cocoa) and 13.108 of 16.102 ms (atlas) in GC mark. Four
of the remaining five slow atlas calls spent 1.232–2.134 ms in layout
and 0.153–0.229 ms in glyph drawing. Cursor reads allocate Lisp objects
and retain batches until reporting, so the GC results include observer
pressure. Neither this test nor offscreen GPU verification measures
visible presentation. Investigate forced window-start layout reuse and
repeat with live input before attributing a regression to color glyphs.

Run the scroll driver from efdfe575fd7 against both builds (atlas,
three runs each in AB BA AB order). Median main-thread P95 at 60 Hz
went from 4.825 to 2.602 ms and at 120 Hz from 2.545 to 2.557 ms.
The 60 Hz baseline alone ranged from 2.755 to 4.932 ms. This spread
precludes a sub-percent overhead conclusion. Core, Terminal, Cocoa,
Terminal ASan, core recorder ASan/UBSan and TSan passed, with optional
Chez skipped in editor suites. Cocoa verify passed 202 checks.

### One-line forced window starts

A forced `set-window-start` still invalidates `window-end` immediately.
A separate window bit remembers whether the previous GUI matrix was
complete and had no pending redisplay. Other invalidations clear both
fields via `invalidate_window_end`. Only the forced-start path consumes
the bit, after checking buffer and overlay ticks, composition, narrowing
and window geometry. With point at the physical start of the old second
row, locate the cursor before the normal matrix rotation. This lets
the initial implementation in e11e5967ec8 scroll during layout. The
following stage defers that pixel copy to frame update. Both limit
fresh layout to the exposed tail. Changes to text, active
regions, line numbering, scroll hooks, margins and unsupported row
layouts keep the full path. TTY behavior is unchanged.

The vertical thumb still needs the iterator position at the bottom
pixel. In 92 sampled mixed-script scrolls this was one character
before the final row end. Resume from a freshly laid out physical line
in the desired matrix, keeping the original pixel target. All 92
positions matched the original scan. Other callers still start at
the top. No Elisp or Scheme migration is required.

Run `bench-cocoa-scroll` with the same test driver on both builds.
For the comparison below, use the atlas command from that target
in AB BA AB BA order against 77c1b74644f and this change, with 120
requests per rate per process. Values are medians of four per-run
percentiles in ms in a 597 × 508 window.

| Hz | Phase | P50 before / after | P95 before / after | P99 before / after |
|---|---|---|---|---|
| 60 | Layout self | 1.325 / 0.294 | 1.928 / 0.462 | 2.418 / 0.588 |
| 60 | Glyph self | 0.138 / 0.424 | 0.224 / 0.699 | 0.288 / 0.855 |
| 60 | Main thread | 2.225 / 1.845 | 3.898 / 3.987 | 8.681 / 13.766 |
| 120 | Layout self | 1.038 / 0.197 | 1.400 / 0.342 | 1.591 / 0.446 |
| 120 | Glyph self | 0.103 / 0.337 | 0.158 / 0.442 | 0.180 / 0.549 |
| 120 | Main thread | 1.611 / 1.035 | 3.601 / 1.892 | 14.055 / 9.633 |

No unresolved offers or Rope materializations occurred. The window
was occluded throughout. Layout improved at both rates, while glyph
drawing cost rose and the 60 Hz main-thread tail worsened. Compare
copying unchanged glyph rows into the desired matrix with direct
scrolling, and measure visible frame intervals before selecting a
default Metal path. The Cocoa test compares the upper text sample,
cursor coordinates, window bounds and scrollbar thumb with full
redraw and checks the phase of the actual scroll copy.

### Keeping scroll copies in frame update

For a forced one-row advance, validate the retained rows and glyph
area capacities before copying any data. Copy metadata and the used
glyphs in each area into the desired matrix, preserving its storage
and shifting row coordinates. Clipped rows, stipples, mouse faces
and partially visible sources fall back to full layout. The copy
runs on the editor thread without callbacks. The existing frame
update chooses the scroll run, including whether to scroll at all.
The current matrix is untouched during this layout. The normal
cursor-driven scroll path still uses its existing direct update.
Readers with a fixed event vocabulary should accept `layout-reuse`
for the copy. Elisp and Scheme editing APIs are unchanged.

Repeat the atlas comparison above with e11e5967ec8 as A and this
change as B. All recorded offers resolved without Rope materialization.
The copy itself took 0.016 and 0.014 ms at P95 for 60 and 120 Hz.

| Hz | Phase | P50 before / after | P95 before / after | P99 before / after |
|---|---|---|---|---|
| 60 | Glyph self | 0.445 / 0.172 | 0.689 / 0.306 | 0.830 / 0.400 |
| 60 | Main thread | 1.447 / 1.270 | 2.315 / 1.975 | 13.286 / 14.443 |
| 120 | Glyph self | 0.347 / 0.119 | 0.494 / 0.181 | 0.608 / 0.261 |
| 120 | Main thread | 1.122 / 0.825 | 1.950 / 1.739 | 12.895 / 11.265 |

Glyph time dropped at both rates. The 60 Hz P99 increased and
individual trials varied. The 120 Hz main-thread P99 still exceeds
a frame interval. The windows were occluded. Repeat with visible
frames and separate the GC cost of the event reader from normal
editing. The Cocoa regression checks two chains of 16 advances against
full redraws across a 340-point strip including the bottom row. It
also checks that no scroll copy runs inside layout for these steps.

### Forced scrolling in both directions

The selected GUI window can reuse rows across a multi-line forced
start with point at the new physical line boundary. Forward movement
looks up the first reusable row and lays out the newly exposed tail.
Backward movement uses Rope line numbers to reject distant jumps,
lays out the prefix, and checks that both iterator offsets match the
old start before copying anything. The copy uses actual row heights
and clips the destination at the bottom pixel. The new prefix must
locate the cursor. A changed buffer, nested redisplay during prefix
layout or missing coverage forces a retry with full layout.

This extends the one-row path above. The same exclusions for active
regions, line numbers, scroll hooks and margins apply. The live matrix
and pixels remain untouched by the copy. Frame update still decides
whether to issue a scroll blit. There are no Elisp or Scheme API changes.
The private scroll benchmark accepts a signed step from 1 to 32 lines
in either direction. The default remains one line forward.

Use this revision's driver and probe with both d739cedf1d2 and the
new build. Repeat the following three times for each build.

```sh
for step in 3 -3; do
  EMACS_BENCH_SCROLL_LINES=$step EMACS_COCOA_METAL=atlas \
    "$PWD/out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs" \
    -Q --no-splash -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
    -l "$PWD/test/core/cocoa-scroll.el" -f core-cocoa-scroll-and-exit
done
```

Each rate uses 120 timed requests. The table reports the median of
the three per-process percentiles in milliseconds on ARM64 macOS.

| Lines | Hz | Layout self P95 before / after | Main P50 before / after | Main P95 before / after | Main P99 before / after |
|---:|---:|---:|---:|---:|---:|
| +3 | 60 | 2.475 / 0.507 | 2.453 / 3.204 | 3.724 / 4.182 | 4.197 / 4.592 |
| +3 | 120 | 1.418 / 0.421 | 1.844 / 1.122 | 3.905 / 1.727 | 4.444 / 1.925 |
| −3 | 60 | 2.501 / 0.477 | 2.763 / 1.404 | 4.049 / 2.170 | 4.203 / 2.618 |
| −3 | 120 | 1.329 / 0.407 | 1.890 / 1.256 | 2.599 / 4.249 | 3.606 / 4.868 |

Layout P95 fell in all four cases. Total request P95 rose for forward
60 Hz and backward 120 Hz. The forward 60 Hz runs ranged from 2.128 to
4.340 ms after the change, with damage processing inside some timed
requests and outside others. One backward request spent 18.494 ms of
21.848 ms marking objects. Measure frame scheduling and GC separately
before drawing conclusions about overall scrolling speed.

The 597 × 508 windows were occluded. All offers resolved and the
profiler recorded no Rope materializations. This measures main-thread
work and cannot establish visible presentation intervals or justify
a switch to Metal by default.

The GUI tests passed 198 cases with Cocoa, 207 with atlas and 209
with verification. Metal API validation was enabled. The renderer
verified 90 offscreen surfaces. The forced scroll regression compares
a full-height 340-point strip, cursor position, window end and scrollbar
thumb with a full redraw after chains of 16 steps in both directions
using mixed scripts, emoji and varying font sizes. It checks that
pixel copies stay outside layout and that text edits, scroll hooks
and line numbers prevent reuse.

### Tracking stores across scrolls

The CPU writer starts with the latest repaired frame. For each tracked
scroll, the C++ core records which destination tiles received stores.
After Core Graphics flushes, bands touched by other drawing still get
a full comparison. Elsewhere only spans of stored tiles can differ.
Even a stored tile can be unchanged, so compare its final pixels before
marking it stale. This preserves the exact mask used by subsequent
repairs and by the next scroll.

A scroll also establishes equality between its source before the move
and its destination afterward. For a matching GPU proposal, recheck
rows if the source was touched before the move or the destination was
touched afterward. When several steps share a writer, intersect their
translations and carry intervening writes forward to all affected
destination bands. Strip masks are relative to the window. An unaligned
column can cover two surface columns. Other proposals keep the original
row comparisons. Raw context access forces the full path.

Each layer owns one fixed-size record without surface or Lisp pointers.
It expires on writer replacement. The private C helpers for single and
repeated moves now take an optional trace. The latter also needs the
bands touched since repair. Elisp and Scheme APIs are unchanged.
Verification recomputes both the entire tile mask and the ordered GPU
copy plan without the trace. Any mismatch uses the reference result
and increments the error counter.

The portable damage test compares both paths after cursor writes,
overlapping moves, direction reversals and changes to window geometry.
It checks 400 repeated steps in five-step batches on padded surfaces,
including a 1194 × 1016 backing image. The GUI suites passed 198 Cocoa,
207 atlas and 209 verification cases with Metal API validation enabled.
Verification checked 92 offscreen surfaces. No visible presentation
was observed.

Use the three-line scroll command above with 1de77c2a59d and this build.
Each column reports the median of three per-process percentiles in ms.
Damage measures context flush, pixel comparison, scroll verification
and unlock. The profiler reports this phase separately because AppKit
can run it outside the synchronous request.

| Lines | Hz | Damage P50 before / after | Damage P95 before / after | Main P95 before / after | Main P99 before / after |
|---:|---:|---:|---:|---:|---:|
| +3 | 60 | 0.980 / 0.263 | 1.409 / 0.305 | 2.123 / 2.135 | 2.254 / 2.214 |
| +3 | 120 | 0.878 / 0.405 | 1.088 / 0.557 | 3.386 / 2.048 | 4.147 / 2.320 |
| −3 | 60 | 1.322 / 0.210 | 1.375 / 0.291 | 1.994 / 2.184 | 2.174 / 2.724 |
| −3 | 120 | 0.946 / 0.394 | 1.265 / 0.515 | 1.808 / 2.204 | 2.139 / 3.098 |

Damage P95 fell in all four cases. Main-thread P95 improved only for
forward 120 Hz. All offers resolved without Rope materialization. The
windows were occluded throughout. Test visible frames before changing
the default backend.

Run `cmake --build out/core --target damage_bench` and
`out/core/damage_bench` for the portable control. The `finish` pair
reports median and P95 microseconds for final comparison and scroll
matching, separately from moving pixels. For 3840 × 2160 sparse frames
the full scan took 1314.7 / 1333.5 µs and tracked reuse took 3.1 / 3.2 µs.
For dense frames the values were 632.6 / 684.7 and 23.2 / 25.8 µs.
The two paths also use different preceding copies, so the cache state
can differ. Dense moves themselves still wrote 32,547,840 bytes on
average and their median rose from 488.9 to 666.8 µs. This synthetic
control excludes all painting between scrolls. It does not measure
interactive latency.

### Recycling a partially repaired surface after a cursor redraw

Input polling can draw the cursor again just after a completed scroll.
The editor still paints it, since other work might have erased part of
the cursor. When the presenter holds the latest surface locked and the
new drawing has precise clips, no scroll and no pending repairs in any
touched band, it compares the painted tiles before restoring other bands.
If they match, the writer returns to the cache with a copy of its
remaining stale mask. Later edits merge damage into that mask until the
writer is acquired again. The presenter releases the read lock and keeps
the previous complete image and any pending submission. A changed clip,
untracked writer or scroll follows the complete repair path.

Verification also compares the entire writer with the previous image
and checks that every difference belongs to an outstanding tile.
The scroll test redraws a stationary cursor between forward and backward
steps and then requests raw access. In verification mode the fixture
observed 13 partial repeats and six GPU scroll copies. The private
Cocoa test probe adds `partial-repeats` before visibility. Elisp and
Scheme applications need no migration.

Run `cmake --build out/elisp-cocoa --target bench-cocoa-scroll` on 855f8fe9026
and twice with this change. Each Atlas trial requested 120 one-line
scrolls at 597 × 508 points. All trials offered 120 frames, executed
120 scroll blits and avoided buffer materialization. Repair bytes count
only stale pixels copied on reuse. Repair P95 measures individual
`cocoa-repair` spans, excluding combined repair and scroll.

| Hz | Build | Repair bytes | Repair P95 µs | Main P95 ms | Draw to offer P95 ms |
| ---: | --- | ---: | ---: | ---: | ---: |
| 60 | Before | 48,488,448 | 90.875 | 1.923 | 0.932 |
| 60 | After 1 | 16,406,528 | 7.709 | 3.685 | 0.978 |
| 60 | After 2 | 13,072,384 | 7.917 | 1.881 | 0.897 |
| 120 | Before | 50,692,096 | 93.375 | 3.237 | 0.878 |
| 120 | After 1 | 15,792,128 | 8.209 | 2.923 | 0.779 |
| 120 | After 2 | 15,136,768 | 7.375 | 3.079 | 0.827 |

Both runs recycled 119 of 120 unchanged writers at 60 Hz and all 120
at 120 Hz. Main-thread times varied, especially at 60 Hz. The display
was asleep, so these results establish lower repair traffic only.
Context acquisition, drawing and comparison still occur on each redraw.

### Combining writer repair with the first scroll

A cached Metal writer can miss exactly the pixels about to be replaced
by a scroll. In atlas and verification modes the presenter can take
ownership of the latest surface's read lock after a verified move
matching the most recent single step. No pixel pointer is retained.
Before painting a clip the layer restores all stale tiles in each
intersecting band. Raw context access, an unsupported copy and publication
require completing all remaining repairs. A verified unchanged redraw
can return to the cache with outstanding tiles. Failed context creation
and generation teardown drop the lock without publishing.

For a compatible first scroll, the C++ core omits a tile repair only
if the scroll will overwrite the entire tile on every row. A destination
band overlaps at most two source bands. The intersection of the two
store masks inside the verified range gives the columns that can skip
repair. Outside that range the scroll writes all columns. Partial edge
tiles keep their margins. A stale source band reads from the locked
previous frame. A band touched earlier in this frame reads from the
writer in overlap-safe order. Later scrolls use the complete writer.

Verification builds a separate image from the latest pixels and
previously drawn bands, applies an ordinary row move, then compares
the whole writer. The portable test compares the resulting pixels,
padding, final damage and GPU plans for sparse and dense content in
both directions. It also checks refusal when pending repairs overlap
earlier drawing. No Elisp or Scheme migration is needed.

Build and run the portable control three times on ARM64 macOS.

```sh
cmake --build out/core --target damage_bench
for run in 1 2 3; do out/core/damage_bench; done
```

The `repair-scroll` cases alternate two writers and reverse a 32-pixel
move on each iteration. Both paths use the same verified copy and damage
history. The separate path repairs the writer first. Each percentile
below is the median across three runs of 100 timed steps after 10
warmups. Times cover repair and movement, excluding final comparison
and any painting. Bytes count both repair and scroll stores per step.

| Size and content | Bytes separate / combined | P50 µs separate / combined | P95 µs separate / combined |
|---|---:|---:|---:|
| 1920 × 1080 sparse | 264128 / 133568 | 8.5 / 5.5 | 8.6 / 5.6 |
| 1920 × 1080 dense | 15847680 / 8014080 | 217.3 / 129.6 | 331.5 / 223.5 |
| 3840 × 2160 sparse | 1090816 / 551168 | 39.6 / 21.2 | 41.0 / 22.2 |
| 3840 × 2160 dense | 65448960 / 33070080 | 823.6 / 411.7 | 1155.5 / 808.7 |

The three-line Cocoa scroll command above ran once per direction on
e346552bb58 and this build. Each row covers 120 requests. Repair bytes
are totals over that run and exclude scroll stores. At 120 Hz AppKit
combined requests into roughly 60 offers. Composed translations often
could not reuse the single-step repair path.

| Lines | Hz | Repair bytes before / after | Main P95 ms before / after |
|---:|---:|---:|---:|
| +3 | 60 | 54222848 / 27824128 | 2.254 / 3.610 |
| +3 | 120 | 35602432 / 35467264 | 3.279 / 3.737 |
| −3 | 60 | 54007808 / 29452288 | 1.947 / 3.520 |
| −3 | 120 | 34816000 / 33988608 | 1.951 / 1.805 |

Main-thread P95 rose in three cases despite the lower byte counts.
These single runs cannot establish an interactive speedup. Dense
scrolls still write most of the destination once. Holding a read lock
until the first move or completion of pending repairs can also affect
scheduling. All offers resolved without Rope materialization. The
597 × 508 windows were occluded. Cocoa remains the default. With Metal
API validation the GUI tests passed 198 Cocoa, 207 atlas and 209
verification cases. Verification checked 93 offscreen surfaces.

### Repair during repeated scroll steps

When AppKit combines several steps into one presentation, the last
verified frame translation can be a multiple of the next step. The
atlas presenter can defer repair for this case when the step cache
has usable comparisons. The first matching step uses the retained,
read-locked surface until the move finishes. No pixel pointer survives
the call. The profiler charges the frame and step attempts together
as one `cocoa-repair-scroll` event.

Before copying, the C++ core intersects known stores across every strip
touching a stale band. An unaligned surface tile needs both adjacent
strip columns to be written. Edge margins, bands outside the destination
and both operands of any new comparison are repaired first. If an
omitted band is also a source, the copy reads it from the previous
image. A pending repair overlapping prior drawing rejects the operation
before any store. The fallback restores the writer and makes ordinary
comparisons. Later steps continue with the updated cache.

The `core.damage` test compares complete images, row padding, damage
and verified moves against independent row copies in both directions.
It includes partial strips, changing geometry, stale writers and paint
between steps. A dense fixture checks exact byte counts with aligned
and inset edges and rejection without a partial repair.

Run the `damage_bench` command above three times. The `paired` cases
alternate two writers with two 32-row steps per frame and replenish
the exposed rows after each step. Each timing covers repair and the
first move, excluding the second move, painting and final comparison.
The benchmark checks final image equality. These are medians of three
runs on ARM64 macOS with 100 timed frames after ten warmups. Both
paths use the same strip cache. Byte counts include repair and scroll
stores per first step.

| Width and content | Bytes separate / combined | P50 µs separate / combined | P95 µs separate / combined |
|---|---:|---:|---:|
| 1920 sparse | 272384 / 146176 | 19.4 / 15.8 | 19.9 / 16.5 |
| 1920 dense | 16343040 / 8770560 | 201.6 / 111.5 | 219.1 / 119.5 |
| 3840 sparse | 1097728 / 575488 | 65.3 / 49.9 | 71.3 / 54.8 |
| 3840 dense | 65863680 / 34529280 | 809.4 / 437.5 | 824.8 / 447.8 |

For the Cocoa measurements, run the three-line scroll command under
[forced scrolling](#forced-scrolling-in-both-directions) with both
directions, 120 requests per rate and the atlas backend. A is
`2e459410a9e` and B includes this change. First run three processes
per direction on A, then three on B. Repeat using the same executables
and their matching dumps in separate app copies in order A B B A B A.
Each row shows median repair bytes over a run and median main-thread
P95 in ms. The count of presentations can vary with AppKit batching.

| Lines | Hz | Grouped bytes A / B | Grouped P95 A / B | Interleaved bytes A / B | Interleaved P95 A / B |
|---:|---:|---:|---:|---:|---:|
| +3 | 60 | 27723776 / 27359232 | 2.106 / 2.080 | 27817984 / 27359232 | 2.441 / 2.233 |
| +3 | 120 | 35244032 / 30359552 | 2.008 / 2.252 | 35244032 / 30300160 | 1.958 / 1.961 |
| -3 | 60 | 24735744 / 24735744 | 3.262 / 2.081 | 24735744 / 24735744 | 2.123 / 2.107 |
| -3 | 120 | 34639872 / 29618176 | 1.908 / 3.652 | 34639872 / 29618176 | 2.047 / 3.370 |

The table measures the initial bidirectional policy. The reverse
120 Hz case reduced traffic but regressed on both runs. The P95
exclusive time of `frame-flush` rose from 0.126 to 1.505 ms grouped
and from 0.145 to 1.451 ms interleaved. Long flushes also occurred in
some baseline trials. Their scheduling is sensitive to AppKit delivery.
The interleaved macOS runs logged a sandbox extension warning for
temporary app copies. All scroll commands completed.

The atlas presenter therefore defers repair for composed
steps only when content moves up. A downward batch uses the original
immediate repair. The portable algorithm still checks both directions.
Verified single-step moves retain the earlier policy in both directions.

A final set of three runs per direction compares the grouped baseline
with the upward-only change, using the same fixture.

| Lines | Hz | Repair bytes before / after | Main P95 ms before / after | Offers before / after |
|---:|---:|---:|---:|---:|
| +3 | 60 | 27723776 / 27359232 | 2.106 / 2.024 | 120 / 120 |
| +3 | 120 | 35244032 / 30300160 | 2.008 / 2.029 | 61 / 61 |
| -3 | 60 | 24735744 / 24735744 | 3.262 / 2.190 | 120 / 120 |
| -3 | 120 | 34639872 / 34299904 | 1.908 / 1.880 | 61 / 61 |

The +3 case saved 14.0% of repair bytes at 120 requests per second.
Its main-thread P95 rose 0.021 ms. There is no demonstrated end-to-end
speedup. The 597 × 508 windows were occluded throughout. All offers
resolved without Rope materialization, but no visible presentation
intervals were available. Cocoa remains the default renderer.

Metal API validation passed 210 verification and 208 atlas tests.
Verification checked 91 offscreen frames. The default Cocoa run passed
199 tests. The portable damage suite passed under ASan with UBSan and
separately under TSan. The ASan editor snapshot suite reached its
20-second timeout alongside GUI tests and passed alone in 19.36 s.
No Elisp or Scheme changes are required.

### Attributing synchronous flush and writer costs

Explicit redisplay drains events before layout and calls `flush_frame`
after closing the redisplay span. On Cocoa this second call can run
the AppKit event loop and display the layer. The profiler now records
`frame-flush` with Lisp unwind protection. Its exclusive time excludes
nested layer work and includes uninstrumented native event processing.
It does not measure GPU completion.

`cocoa-prepare` times initial writer population including the source
lock, Cocoa tile or full copies and decisions to defer Metal repairs. It excludes
the destination lock. `cocoa-repair` covers nonempty band requests,
including deferred work inside a later clip. `cocoa-repair-scroll`
times attempts to combine repair and movement in the core, including
rejected attempts. `metal-handoff` covers scene freezing and the
synchronous presenter call. The detached `metal-submit` event still
times command buffer commit. Elisp consumers with event allowlists
should accept these five new symbols. They are reserved native phases.
The vector format and Scheme interfaces are unchanged.

Repeat the three-line atlas command above on 0d08cd914fd with its
original driver and twice on this build. Each row has 120 requests per
run on an occluded 597 × 508 window. All figures are P95 milliseconds.
Phase columns use per-request exclusive times, including zero when the
phase did not run. Percentiles do not add up to the total.

| Lines | Hz | Main before | Main runs 1 / 2 | Flush 1 / 2 | Combined repair 1 / 2 |
|---:|---:|---:|---:|---:|---:|
| +3 | 60 | 2.369 | 2.017 / 2.105 | 0.100 / 0.109 | 0.264 / 0.301 |
| +3 | 120 | 3.361 | 2.133 / 3.350 | 0.110 / 1.218 | 0 / 0 |
| −3 | 60 | 1.987 | 3.697 / 2.118 | 1.673 / 0.106 | 0.316 / 0.312 |
| −3 | 120 | 3.699 | 2.420 / 1.918 | 0.104 / 0.075 | 0 / 0 |

The two −3 runs at 60 Hz had similar combined copy times but very
different flush costs. At 120 Hz only two or three requests per direction
in the first run used the combined path. The largest individual stalls
in that run spent 11.908 and 11.155 ms in GC mark. The benchmark retains
samples and allocates during the run. This spread cannot establish
sub-percent recorder overhead or a visible rendering advantage.

The driver checks for a flush in every complete call, one handoff per
offer in aggregate and a terminal outcome for every offered frame ID.
Metal API validation passed 209 verification, 207 atlas and 198 Cocoa
cases, with 89 offscreen surfaces checked. Visible presentation and
daily editing still need separate measurements.

### Avoiding repeated font copies during family overrides

A native allocation trace of a warmed Cocoa redisplay showed calls
through minibuffer face inheritance to `font_clear_prop`. Each change of
family on an open font copied a 13-slot font spec and the extra property
alist, even on a subsequent face cache hit. The same pattern occurs for
explicit family properties in buffer text. Recording on and off produced
identical allocation counts in the isolated loop.

Each frame face cache now owns one GC-marked spec with the old family
removed. Both named faces and inline properties can use it during
window display. Weight, slant, and the ordered keys and values surviving
the copy are checked by identity on every hit. All other basic fields
must be nil. The original clear function handles misses. The new family
still lives in the face attributes. Subsequent overrides and font loading
copy before modifying the spec. Freeing realized faces drops the cache.
The helper does not apply when producing mutable attributes for Lisp.
Elisp and Scheme interfaces are unchanged.

Run `cmake --build out/elisp-cocoa --target bench-cocoa-face` three times. For
the baseline on 3496d8e76ef, load this revision's driver directly on
both builds using the following command.

```sh
out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q --no-splash \
  -l "$PWD/test/core/cocoa-face-bench.el" -f core-cocoa-face-and-exit
```

ARM64 macOS, Cocoa, mixed-script lines with a Menlo prefix. Each row
reports the recorded loop after an unrecorded warmup. The driver forces
GC before each loop and raises its threshold during timing. Counts
include loop overhead. Times are medians of three runs in milliseconds.

| Workload | Conses before / after | Vector slots before / after | Time before / after |
|---|---:|---:|---:|
| 10000 font lookups | 120008 / 20008 | 130000 / 0 | 2.991 / 2.217 |
| 100 unchanged redisplays | 14408 / 408 | 18200 / 0 | 4.329 / 4.394 |
| 100 three-line scrolls | 26608 / 7608 | 26600 / 1900 | 27.549 / 28.055 |

With the separate three-line atlas driver above and normal GC, each
of four 120-request trials went from one collection to zero. Conses
fell from 46564–47101 to 13257–13497 and vector slots from 46372–46740
to 3060. Main-thread P95 in ms at +3 lines was 2.105 / 3.846 at 60 Hz
and 3.350 / 1.859 at 120 Hz. At −3 lines it was 2.118 / 2.046 and
1.918 / 1.928 respectively. These occluded runs establish lower
allocation pressure, with no consistent end-to-end timing improvement.

The GUI regression alternates families, weight and half-point size,
checks hot lookup allocation after GC and compares pixels after full
cache invalidation. Metal validation passed 210 verification, 208 atlas
and 199 Cocoa cases with 88 offscreen surfaces checked. The ASan
snapshot suite reached its 20-second limit during concurrent testing
and passed alone in 18.77 seconds. The full serial ASan rerun passed
all 44 tests, including the snapshot suite in 18.29 seconds.

### Long-line point adjustment

Automatic composition used to rewind across a whole composable line
and scan forward again after each edit. For multibyte buffer point
queries at least 64 characters from the search boundary, the editor
now looks for the first possible rule trigger in the prefix. It can
stop rewinding there. The original boundary still limits lookback,
so a rule can reach into the preceding leaf. This is a linear scan.
It checks the current character table, including parent rules, on
every query. It skips groups of 64 identical scalars only after
checking their bytes within one storage run. The buffer stores no
cached rule result. Strings and directional searches are unchanged.

Use the same driver on 0b276db4da7 and the updated editor. The first
probe inserts a Han character and an emoji at the middle of a
65,536-character line and backspaces twice, 100 times. It checks the
final text, point, command count and absence of whole-view copies.
The table shows median wall time from three Terminal processes per
version in ABBAAB order on macOS arm64 with recording on.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/composition-benchmark.el \
  -f core-benchmark-composition
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/composition-benchmark.el \
  --eval '(core-benchmark-composition-typing 5)'
```

| Repeated line sample | Before, ms per 400 commands | After, ms per 400 commands |
| --- | ---: | ---: |
| Single Han character | 147.614 | 5.430 |
| Eight distinct Han characters | 137.989 | 56.930 |
| Chinese, Latin and digits | 126.807 | 46.868 |
| English text | 69.978 | 19.700 |
| English, emoji and Chinese | 194.831 | 194.153 |

A rule near the start of the last sample leaves most of the rewind
intact. The single-character case benefits especially from comparing
identical spans. These probes exclude physical input, IME and display.

The second probe enables undo and uses a 512 KiB GC threshold with
the percentage set to zero. Five alternating pairs of 20,000 commands
on the single-Han line took median 340.489 ms off and 350.891 ms on.
Each run collected 45 times. The median recorded GC P95 upper bound
was 3.932 ms. No recorded GC reached 8.33 ms. This short trial does
not establish the daily recording overhead target.

The CJK regression exercises mutable inherited triggers, cross-leaf
lookback, narrowing, a long match and GC inside the composition
callback on both raw and indexed buffers. No Elisp or Scheme changes
are required.

### Filtering unmatched composition pairs

An early 👋 used to end the prefix scan even when the next character
could never match its composition rule. The point query now recognizes
a single zero-lookback rule consisting of a non-ASCII literal and a
positive class of non-ASCII literals or ranges inside a shy group.
It checks each occurrence separately against its own successor in
the same storage run. Possible matches, run boundaries, alternatives
and unsupported patterns still go through regular expression matching
and shaping. The scan consults the live table, including parent rules.

For an aligned buffer match of at most 64 bytes in one run, count
characters locally. Terminal shaping reuses the known start byte.
Graphical font lookup can run Lisp, so resolve the position again
afterwards. Refresh the reader after shaping and advance locally for
up to eight characters only in the same unchanged buffer.

Compare 7914699c58c and this change using the updated driver on macOS
arm64 Terminal. Each column gives the median of three processes in
ABBAAB order. Each row times 100 repetitions of inserting 字 and 🙂 and
deleting both at the middle of a 65,536-character line. The driver
checks all 400 commands, final point and text, and absence of whole
Rope materialization during editing.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/composition-benchmark.el \
  -f core-benchmark-composition
```

| Repeated sample | Before ms | After ms |
| --- | ---: | ---: |
| 中 | 5.667 | 5.208 |
| 天地玄黄宇宙洪荒 | 55.870 | 56.472 |
| Chinese, Latin and digits | 43.553 | 46.094 |
| English | 19.006 | 18.917 |
| Hello 👋 中文 | 187.862 | 45.267 |
| 中文👋文字 | 373.779 | 86.525 |
| 中文👋🏽文字 | 1596.041 | 1283.202 |

Real modifier pairs remain expensive. The mixed Chinese and Latin
sample took 5.8% longer in this run. These batch results measure
editing commands and do not establish visible input latency.
The before and after executables and a checking build under ASan
agreed on 18,560 composition queries covering edits, narrowing,
inherited rules and lookback. No Elisp or Scheme migration is required.

### Long-line composition in an interactive terminal

Batch mode uses the initial frame. Even with UTF-8 terminal coding,
it can run a Lisp shaper for each pair where the interactive terminal
would use the native emoji table. Measure the two paths separately.
The second command starts an 80 × 24 xterm-256color pseudo-terminal.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/composition-benchmark.el \\
  -f core-benchmark-composition -f core-benchmark-composition-tty
cmake --build --preset elisp-terminal --target check-tty-layout
```

The prefix scan records individual ASCII misses and checks non-ASCII
pages of 128 characters for an absence of rules. Signed page tags
distinguish empty pages from mixed ones and check the full page number
on collisions. The 256 tags and 128 ASCII flags cost about 1.1 KiB of
stack during the scan. Non-ASCII tables with a parent use ordinary
lookup because the range API does not resolve inherited values.
No cached answer survives a Lisp call, edit or subsequent query.

The restricted pair matcher validates the entire class before accepting
a hit. A known hit can bypass the first regexp match while retaining
font selection, cache lookup and Lisp callbacks. Only an interactive
UTF-8 terminal can skip shaping earlier pairs during the prefix scan.
Both characters must be composable and the generated terminal table
must recognize the pair. The reader can fetch the second scalar from
the next run. Replaying the last pair preserves the preceding match
that point queries can return. Unsupported rules still stop the scan.

Compare e434ddd34b9 with this change on macOS arm64 using the same
driver. Values are median milliseconds per 400 commands from three
processes per version in ABBAAB order. The varied control interleaves
Latin letters with Han characters drawn from a 20,000-character range.
It caught a slowdown in an earlier per-character cache.

| Line sample | Batch before → after | Interactive PTY before → after |
| --- | ---: | ---: |
| 中 | 5.122 → 4.511 | 8.126 → 11.872 |
| 天地玄黄宇宙洪荒 | 56.454 → 26.889 | 62.648 → 34.823 |
| Chinese, Latin and digits | 46.574 → 25.219 | 51.462 → 29.713 |
| English | 18.508 → 17.067 | 22.831 → 20.528 |
| Hello 👋 中文 | 45.198 → 42.635 | 50.288 → 46.978 |
| 中文👋文字 | 83.252 → 70.993 | 87.320 → 75.457 |
| 中文👋🏽文字 | 1256.011 → 1172.268 | 510.664 → 38.121 |
| Varied Han and Latin | 45.285 → 24.601 | 49.937 → 28.387 |

The first PTY sample slowed down. A separate run repeating only 中
12 times per process gave a median of process medians of 8.117 → 7.277 ms
over trials 2–12. The first-trial cost remains variable. These are
command timings and do not measure visible latency. The scan remains
linear. Batch shaping of modifier pairs still spends time in Lisp.

Before and after results agreed for 18,560 batch queries, also checked
under ASan, and 4,096 interactive PTY queries comparing bounds, first
glyph and Lisp call counts. No Elisp or Scheme migration is required.

### Saving string matches during composition

Composition saves match data before calling a shaper. A single string
match with both offsets in the nonnegative signed 32-bit range now fits
in one integer unwind entry. Restoring the match clears any captures
created by the callback. Asynchronous restoration or an empty register
bank goes through `set-match-data`. Buffer matches retain moving markers.
Participating subgroups and larger offsets keep the list path. The
same unwind helper serves process callbacks, redisplay and loading.

Use the updated driver with 917e348972d and this change. For Cocoa,
run the same Lisp command in the development app without `--batch`.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/composition-benchmark.el \
  -f core-benchmark-composition-queries
```

Each line repeats one sample 320 times. The probe counts shaping
callbacks in a separate warmup query and times 100 point queries
with a live string match. It checks match data and the deferred
buffer view. For 中文é文字, both Cocoa and batch allocated 64,719 → 719
conses. Cocoa took 11.494 → 10.914 ms, the median of three macOS arm64
processes per version in ABBAAB order. For 中文👋🏽文字, Cocoa took
17.239 → 16.699 ms. The unmatched 👋 control took 0.903 → 0.960 ms.
The warmup ran one shaping callback for a matching sample on Cocoa
and 320 in batch. No Elisp or Scheme migration is required.

### Reusing prepared glyph strings

On a cache miss the editor already has a filled glyph string before
it calls the default six-argument dispatcher. The default path now
passes that object directly to the two-argument shaper. Graphical
font selection still runs per candidate. Point and match data remain
protected across Lisp calls. A custom dispatcher receives all six
arguments. Replacing or advising the dispatcher or glyph builder
restores the full dispatch path.

On a terminal, fresh glyphs with positive widths already have the
individual spans produced by both the ordinary and unsupported-charset
paths. The default shaper can leave them alone. During a point query,
the restricted pair scan can also skip earlier matches of this kind.
It checks the live width table and the terminal shaper binding before
doing so. A zero width, leading combining mark or custom terminal
shaper still needs the normal dispatch. Native UTF-8 emoji handling
keeps its existing precedence. No callback result is shared between
queries.

Compare 475be4c9933 with this change using the two drivers below.
Cocoa ran the query driver in a graphical frame. The figures are
median milliseconds from three macOS arm64 processes per version in
ABBAAB order. The callback counter wraps the dispatcher during warmup
only. Timed queries use the original binding.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/composition-benchmark.el \
  -f core-benchmark-composition-queries -f core-benchmark-composition
```

| Repeated sample | Batch, 100 queries | Cocoa, 100 queries | Batch, 400 commands |
| --- | ---: | ---: | ---: |
| 中文👋🏽文字 | 17.917 → 2.333 | 16.960 → 16.722 | 1169.602 → 37.631 |
| 中文👍🏾文字 | 16.281 → 0.583 | 15.900 → 15.769 | — |
| 中文é文字 | 16.627 → 13.168 | 10.962 → 10.849 | — |
| 中文👨‍👩‍👧文字 | 31.024 → 25.920 | 24.707 → 24.775 | — |
| 中文👋文字 | 0.989 → 0.992 | 0.928 → 0.996 | 77.259 → 77.318 |
| Chinese, Latin and digits | — | — | 27.176 → 25.982 |
| Varied Han and Latin | — | — | 26.515 → 26.826 |

Cocoa already reused shaped glyphs for these samples. Its timings
changed little. The large reduction applies to batch editing of
repeated pairs. It does not establish graphical latency or a further
speedup for the interactive terminal's native UTF-8 emoji path.

### Graphical composition during point queries

In a plain graphical buffer, one forward scan can borrow a previously
cached glyph string after a full font-range match of at most eight
characters. Each candidate must still match its own rule. Compare the
trigger, length and actual scalars, including joiners and selectors,
through a run reader. A two-character variant with the same base can
reuse the selected font only if the base participates in selection,
the driver covers the suffix and the separate glyph-cache lookup hits.
A hit also gives the next byte position. The scan drops its borrowed
result before resolving another font or calling a shaper.

No result survives the query. Strings, directional searches and
redisplay iterators use ordinary font resolution. Syntax-dependent
matching can call Lisp, so preserve match data before such a regexp.
Otherwise defer the save until font selection or shaping can run Lisp.
This avoids building markers for every hit when a buffer match is live.

Use the same updated driver on 8b6c2feb564 and this change. Run these
forms in a dedicated graphical Cocoa process with `-Q --no-splash`,
loading `test/core/composition-benchmark.el` first.

```elisp
(core-benchmark-composition-queries)
(core-benchmark-composition-queries t)
;; In a separate fresh process
(core-benchmark-composition)
```

Median milliseconds, three macOS arm64 processes per version in
ABBAAB order. The query probe repeats a sample 320 times, warms the
cache and times 100 lookups. The two columns use a live string or
buffer match. The editing macro runs 400 commands in a 65,536-character
line and checks the final text, point and absence of whole-view copies.

| Sample | String match | Buffer match | Editing |
| --- | ---: | ---: | ---: |
| 中文👋🏽文字 | 16.262 → 3.924 | 17.013 → 2.974 | 1315.035 → 423.894 |
| 👋🏽文👋🏻字 | 28.417 → 6.859 | 31.891 → 7.061 | — |
| 中文👨‍👩‍👧文字 | 24.508 → 9.868 | 25.589 → 9.988 | — |
| 中文é文字 | 10.667 → 4.745 | 12.305 → 4.782 | — |
| 中文👋文字 | 0.934 → 0.951 | 0.970 → 0.918 | 81.802 → 83.100 |
| Varied Han and Latin | — | — | 34.918 → 35.824 |

For alternating modifiers the live buffer match allocated 128,719 →
919 conses. Unmatched emoji and varied Han controls saw small editing
slowdowns. These are command and query timings. They do not establish
visible input latency. No Elisp or Scheme migration is required.

### Composition across styled runs

A graphical point query can now borrow a glyph string within a single
text property interval and a constant set of overlays. Bound reuse
from the original candidate up to the earliest interval end, overlay
change or accessible buffer end. Check the whole candidate against
both bounds because a rule can look back. If font selection changes
the buffer or overlay tick, discard the candidate. No interval pointer
survives font selection or a shaping callback. Face remapping, font
logging and potentially Lisp-calling syntax lookups still use the
ordinary path.

Repeat the preceding Cocoa query probe against `0b7a08f2da3` with
a face property over the first half and a face overlay over the middle
half. Each quarter contains 80 copies of the sample.

```elisp
(core-benchmark-composition-queries nil t)
(core-benchmark-composition-queries t t)
```

Median milliseconds per 100 warmed queries in three fresh processes
per version, ABBAAB order. Cons counts use a live buffer match.

| Sample | String match | Buffer match | Conses |
| --- | ---: | ---: | ---: |
| 中文👋🏽文字 | 24.037 → 4.129 | 23.834 → 3.260 | 432,719 → 6,119 |
| 👋🏽文👋🏻字 | 43.237 → 9.640 | 45.740 → 9.648 | 864,719 → 6,119 |
| 中文👨‍👩‍👧文字 | 31.448 → 9.829 | 32.941 → 9.907 | 432,719 → 6,119 |
| 中文é文字 | 17.809 → 4.826 | 18.892 → 4.976 | 432,719 → 6,119 |
| 中文👋文字 | 0.930 → 0.900 | 0.872 → 0.930 | 419 → 419 |

The unmatched control was slightly slower with a buffer match.
Frequent property changes limit reuse. These results cover warm
queries in long runs. No Elisp or Scheme migration is required.

### Fragmented properties and face remapping

Point queries can reuse a warm glyph string across unrelated property
changes. Only inspect the intervals touched by the next candidate,
including any inside the sequence. Compare the effective `face` and
`charset` properties by identity through `textget`, so category and
alias lookups still apply. Move both bounds when crossing a gap. Keep
the original overlay boundary and never retain an interval pointer.

Static face remapping is eligible within one scan. A function-valued
height can return a different result at each position, even for one
unchanged face. Count height calls around font resolution, including
nested calls, and decline reuse if any ran. On the previous build a
query across 40 identical pairs invoked the height function only twice.
The graphical regression requires at least one call per pair for both
text and remapped faces. No Elisp or Scheme changes are needed.

Compare with `0abff7a1df2` using the preceding Cocoa protocol and a
live buffer match. The fragmented case assigns a distinct metadata
value to every character over a single scaled face. The remapped case
scales the default face by the same factor of 1.25.

```elisp
(core-benchmark-composition-queries t 'fragmented)
(core-benchmark-composition-queries t 'remapped)
```

Median milliseconds per 100 warmed queries, three fresh macOS arm64
processes per build in ABBAAB order.

| Sample | Fragmented | Remapped |
| --- | ---: | ---: |
| 中文👋🏽文字 | 26.682 → 5.549 | 24.872 → 3.082 |
| 👋🏽文👋🏻字 | 48.330 → 10.444 | 47.911 → 7.013 |
| 中文👨‍👩‍👧文字 | 34.126 → 12.475 | 33.958 → 9.862 |
| 中文é文字 | 19.869 → 6.344 | 20.444 → 4.788 |
| 中文👋文字 | 0.969 → 0.971 | 0.983 → 0.902 |

Alternating modifiers allocated 896,719 → 2,119 conses in both
cases. Actual changes to the selected face or charset still require
font lookup. These timings do not measure visible input latency.

### Composition in fontified Lisp comments

For each regexp, check whether syntax processing has reached the
accessible buffer end. While syntax is unfinished, keep protecting
match data before a regexp can invoke Lisp and discard borrowed
glyphs. Once processing is complete, still match the regexp against
syntax properties, but defer saving match data until font selection
or shaping. A later edit can change this decision within a scan.

A graphical point query can now alternate between two warm face
results with the same trigger, length, charset and overlay coverage.
Each candidate still has to pass the scalar checks. A face switch
inside a sequence forces ordinary font selection. A dynamic height
call, face realization or fresh font search during selection prevents
reuse. Neither result survives a shaping callback or the query.

Compare with `ffb917ac35b` using the Cocoa protocol above. Fontify an
Emacs Lisp comment with `font-lock-ensure` before timing. The second
case adds a font-lock rule that scales every other sample by 1.5.
Both check the installed faces and retain a live buffer match.

```elisp
(core-benchmark-composition-queries t 'font-lock)
(core-benchmark-composition-queries t 'alternating)
```

Median milliseconds per 100 warmed queries, three fresh macOS arm64
processes per build in ABBAAB order.

| Sample | Comment | Alternating faces |
| --- | ---: | ---: |
| 中文👋🏽文字 | 3.985 → 3.867 | 24.204 → 3.975 |
| 中文👍🏾文字 | 2.921 → 2.954 | 23.972 → 4.190 |
| 中文👨‍👩‍👧文字 | 27.617 → 9.707 | 30.900 → 11.142 |
| 中文é文字 | 14.724 → 4.747 | 17.256 → 5.820 |
| 👋🏽文👋🏻字 | 6.911 → 6.918 | 27.334 → 9.159 |
| 中文👋文字 | 0.954 → 0.896 | 0.940 → 0.924 |

For the alternating faces, matched samples allocated 256,719 → 2,319
conses. Uniform comments with simple modifier pairs changed little.
These results exclude fontification, initial shaping and presentation.
No Elisp or Scheme migration is required.

### GC pause accounting and block sweeping

`M-x cf-emacs-jank-report` shows main-thread GC pause count, P95 upper
bound, peak and counts reaching 8.33 and 16.67 ms. The `gc-pause` scope
starts before undo compaction and closes on unwind before finalizers,
image pruning and post-GC hooks. A quit during compaction can therefore
produce a partial pause with no mark or sweep. The profiler never calls
Lisp to record a phase during collection.

The existing `gc-mark` and `gc-sweep` events still report inclusive
durations. Their self times now exclude child work. Use the parent IDs
in `jank-profiler-events` or `(jank-profiler-breakdown 'gc-pause)` to
attribute time without double counting. Static roots, threads, undo
lists and weak tables have separate mark events. The static phase
includes traversal of everything first reached through those roots.
Sweeping has separate cons, float and vector events. Other work remains
in the parent self times. One ordinary collection now uses ten event
slots instead of two. Session aggregates survive ring eviction.

The marker coalesces adjacent identical references within one array
entry. It commits the remaining range before following a reference
that could grow the mark stack. Cons and float blocks consume one
bitmap word at a time, mask off unallocated tail slots and link dead
slots in the original order. No Elisp or Scheme changes are required.
Consumers matching profiler event lists exactly should accept the new
nested events.

Run the same script on 06cd88ddb22 and this version. Each command
starts a fresh process. The following macOS arm64 times are medians of
three process percentiles in ABBAAB order, with five warmups per graph.

```sh
for probe in core-benchmark-gc core-benchmark-gc-blocks core-benchmark-gc-history; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/gc-benchmark.el \
    --eval "($probe 100)"
done
```

| Workload | Mark P95 ms | Sweep P50 ms | Sweep P95 ms | New pause P95 ms |
| --- | ---: | ---: | ---: | ---: |
| No extra slots | 3.248 → 3.178 | 0.023 → 0.018 | 0.030 → 0.022 | 3.199 |
| Million slots with shared cycles | 5.404 → 4.575 | 0.694 → 0.590 | 0.776 → 0.642 | 5.170 |
| All pairs live | 6.148 → 6.105 | 0.958 → 0.324 | 1.040 → 0.374 | 6.426 |
| Every second pair live | 4.541 → 4.257 | 0.699 → 0.472 | 0.762 → 0.532 | 4.723 |
| Every eighth pair live | 3.749 → 4.103 | 0.887 → 1.021 | 1.385 → 1.135 | 5.127 |
| 10,000 CJK undo groups | 3.277 → 3.319 | 0.069 → 0.034 | 0.082 → 0.042 | 3.363 |

The block probe allocates 250,003 conses and as many floats before
dropping selected references. It validates the surviving cycles and
numbers. Sparse blocks still spend time rebuilding free lists. The
one-in-eight case regressed in median sweep and P95 mark time. The undo
probe restores and checks the entire original buffer. The older binary
has no pause event. Adding independent percentiles would misstate it.

### Reusing free lists across collections

A complete cons or float block retains its previous mark bitmap and
the head, tail and length of its local free list. When every bit still
matches, the sweep reconnects the tail to the preceding list and clears
the marks. Comparing only the population count would miss changes in
which objects survived. A pop or explicit cons release invalidates the
cached links even if the next collection sees exactly the old bitmap.
A partially allocated block always takes the ordinary sweep path.

Each block reserves another bit per cell plus the three indices and
padding. This slightly reduces the number of objects per fixed-size
block. No Lisp objects are retained by these indices. The conservative
root checks, block release threshold and free-list order are unchanged.
No Elisp or Scheme migration is required.

Compare aebfdaa9b69 with this change using the same updated driver.
Each process runs both probes in order. These macOS arm64 Terminal
measurements are medians of three process percentiles in ABBAAB order.

```sh
out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/gc-benchmark.el \
  --eval '(progn (core-benchmark-gc-blocks 60) (core-benchmark-gc-churn 20))'
```

| Live pairs | Sweep P50 ms | Sweep P95 ms | GC pause P95 ms |
| --- | ---: | ---: | ---: |
| All | 0.296 → 0.025 | 0.318 → 0.041 | 5.978 → 5.982 |
| Every second | 0.423 → 0.023 | 0.463 → 0.029 | 4.073 → 3.716 |
| Every eighth | 0.950 → 0.027 | 1.115 → 0.038 | 4.667 → 3.623 |
| Refill and drop | 0.849 → 0.846 | 0.950 → 0.921 | 4.404 → 4.252 |

The last row keeps every eighth entry of a 65,539-slot vector, fills
the holes with fresh conses and floats, verifies all values and drops
the temporary references before each GC. Its median sweep time barely
changed. Even when the measured graph is fully live, other blocks in
the process can contain reusable holes. These figures include the
entire editor heap. They exclude the time spent allocating the graph.

### Reducing GC mark stack traffic

The collector skips runs of fixnums and nil in array entries while
preserving the final pop and the order of the remaining references.
A cons with a fixnum car can follow its cdr directly. Empty function
and plist slots and unbound plain values need no extra pushes because
`visit_static_gc_roots` visits nil and unbound as built-in symbols.
Keep those roots even when changing the symbol table. The sweep,
weak references and Elisp and Scheme interfaces are unchanged.

Use the same benchmark file with 4cff9186276 and the new build.

```sh
for trial in 1 2 3; do
  out/elisp-terminal/editor/src/emacs -Q --batch -l test/core/gc-benchmark.el \
    --eval '(core-benchmark-gc 100)'
done
```

Median of three process percentiles in ms after five warmups. The
million-slot vector holds 250,000 shared conses pointing back to it,
interleaved with fixnums and nil. Each process checks all cycles.

| Extra slots | Mark P50 before / after | Mark P95 before / after | Mark P99 before / after | Sweep P50 before / after |
|---:|---:|---:|---:|---:|
| 0 | 2.578 / 2.372 | 2.865 / 2.723 | 2.986 / 2.788 | 0.018 / 0.017 |
| 1,000,000 | 7.834 / 3.947 | 8.473 / 4.700 | 8.649 / 4.783 | 0.635 / 0.641 |

In the three-line atlas runs above, the six slow backward requests
that included GC spent a median 16.195 ms marking before and 11.514 ms
after. The latter ranged from 10.862 to 15.911 ms, still beyond a
120 Hz frame. Main-thread P95 rose from 2.135 to 2.244 ms for forward
60 Hz and fell from 2.204 to 2.079 ms for backward 120 Hz. Windows
were occluded and the reader itself allocated during the trials.
Visible frame latency and everyday pause distributions remain open.

### Checking display feedback during scrolling

Run `EMACS_BENCH_SCROLL_LINES=3 cmake --build out/elisp-cocoa --target bench-cocoa-scroll`
and repeat with −3 (ASCII `-3`). The probe samples window state before
timing and reports visibility during the run. Screen maximum Hz is
capacity only. An unknown sleep state is −1 and an unavailable maximum
is zero. No screen ID or window title is recorded.

On this Mac the atlas window was on the active space but occluded,
with the display asleep and a 120 Hz maximum in all 12 trials. All
1,083 offers were skipped across 1,440 requests. No offers were lost
or duplicated and no compatibility views were materialized. Compared
with cc9bf6abd32, median main-thread P95 in ms across three processes
at 60 / 120 requests per second changed from 2.024 / 2.029 to
1.351 / 1.680 forward and from 2.190 / 1.880 to 2.041 / 1.967
backward. These separate runs cannot isolate recorder cost. Repeat
on an awake, visible display before evaluating presentation latency
or enabling Metal by default.

### Visible scroll timing and GPU completion

The scroll benchmark now brings its isolated window forward before
sampling either backend. Check the active, visible and sleep fields.
For example, in a first trial the Cocoa window was occluded for both
rates and the Metal window was visible. With explicit activation all
four windows/rates reported active and visible throughout the samples.
For three-line scrolls on this Mac at 60 / 120 Hz, main-thread P95 in
ms was 1.264 / 1.204 for Cocoa and 3.791 / 2.188 for Metal in that
paired run. No compatibility views were requested. Cocoa has no
equivalent drawable feedback here. Keep Cocoa as the default.

`jank-profiler-display-summary` adds `:gpu-display-ms` to the retained
frame report. It matches GPU and display timestamps by frame, regardless
of callback order. Only work wholly between offer and visible display
contributes. This includes time waiting for the compositor and display,
without isolating the cause. It excludes the callback delay.
`M-x cf-emacs-jank-report` shows the distribution when available.
No new resident events, Elisp arguments or Scheme changes are required.

For a paired drawable-count experiment, build the probe and run from
the source root on an awake display. The override is test-only.

```sh
cmake --build out/elisp-cocoa --target emacs-elisp cocoa_input_probe
for n in 3 2 2 3 3 2; do
  EMACS_BENCH_SCROLL_LINES=3 EMACS_BENCH_DRAWABLES=$n EMACS_COCOA_METAL=atlas \
    out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q --no-splash \
    -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" -l "$PWD/test/core/cocoa-scroll.el" \
    -f core-cocoa-scroll-and-exit
done
```

Median of three per-process P95 values in ms, 597 × 508 window, 120
requests per rate per process. All 12 trials were active and unoccluded
on a 120 Hz display. Each row counts 360 offers.

| Drawables | Hz | Presented | Main | Offer to display | GPU end to display | Display interval |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 3 | 60 | 360 | 3.612 | 24.327 | 23.024 | 16.667 |
| 2 | 60 | 360 | 3.833 | 20.392 | 19.506 | 16.667 |
| 3 | 120 | 359 | 2.219 | 23.775 | 22.697 | 8.334 |
| 2 | 120 | 359 | 2.105 | 21.499 | 20.847 | 8.334 |

Both 120 Hz configurations skipped one offer. Their offer-to-display
P95 ranges overlap (19.948–27.426 and 21.170–24.673 ms). The cadence
does not establish low input latency. Keep the default drawable count
pending broader measurements including typing and larger windows.

### Reusing IOSurface textures on the render queue

Each Metal presenter owns up to eight BGRA texture views. Two in-flight
frames can each hold a writer and scroll reader, another pair can be
pending, and the editor can draw into another writer. The serial render
queue matches the retained IOSurface by identity and replaces views in
round-robin order. Encoded commands retain their resources independently.
Backing size, scale or device changes replace the presenter. A detached
generation can finish pending commands without sharing its textures with
the new one. The main thread still checks writer ownership and surface
use before drawing. This cache holds views of existing pixels and does
not change the CPU reference image or the glyph atlas.

The Cocoa probe reports texture creations and hits on successful
completion. The verification test resets the profiler generation before
the detach and failure workload. A command can finish before its display
callback arrives, so resetting the read cursor alone can leave a terminal
event whose offer predates the measurement. The test still requires
zero orphaned, duplicate and unresolved outcomes in the new generation.
No application Elisp or Scheme API changes are needed.

Run the visible scroll command above without the drawable override,
with three lines per step and the atlas backend. These are medians of
three per-process P95 values in milliseconds before and after the
change against `11c30765ce2`. Each rate had 120 offers per process.
The 597 × 508 window was active and visible throughout on a 120 Hz
display. All offers reached display with zero Rope materializations.

| Requests/s | Main before / after | GPU before / after | Offer to display before / after | Display interval before / after |
| ---: | ---: | ---: | ---: | ---: |
| 60 | 3.960 / 3.691 | 0.559 / 0.449 | 23.936 / 20.914 | 16.667 / 16.667 |
| 120 | 1.558 / 2.174 | 0.627 / 0.503 | 22.092 / 21.819 | 8.334 / 8.334 |

The previous renderer created two views per accepted scroll frame.
Across the six new timed samples, 720 frames reused all 1,440 views
after warmup. Both GPU distributions improved in this sample. At 120
requests per second the main-thread P95 increased and the display
latency ranges overlapped. The grouped runs do not establish an
end-to-end improvement. Cocoa remains the default. Larger windows,
typing and CPU reference drawing costs still need separate measurement.

### Flushing submitted Metal frames

The selected key window can satisfy one flush from an already submitted
Metal frame. The main thread checks that the latest surface is the sole
in-flight writer and the layer has no open drawing context. It consumes
the submission serial once. A second flush, a pending frame, two busy
slots, a failed presenter or live resize still enters the native event
pump. Held editor events, pending file and service requests, modal
windows and changes to the native fullscreen preference also keep the
normal path. The regular input loop still dispatches AppKit events.
This change does not disable display synchronization.

The Cocoa tests post native keys between flushes and verify delivery.
The test probe reports a window on a sleeping display as unavailable
for presentation even when AppKit reports it as unoccluded. The raw
power and occlusion flags remain separately available. A sleeping
display can validate readback, queue drainage and skipped outcomes
only. A foreground run is required to exercise the fast path.
Application Elisp and Scheme interfaces are unchanged.

Repeat the three-line atlas scroll workload and the following input
workload three times with the same driver on each binary. The input
driver brings the window forward and dispatches 60 mixed-script keys
through keyboard macros. The native-key test is separate.

```sh
cmake --build out/elisp-cocoa --target bench-cocoa-input
```

ARM64 macOS, 597 × 508 active window, awake 120 Hz display. The table
compares medians of three process P95 values in milliseconds against
`8ce0eeec16f`. Each process offers 120 frames per rate. The flush
column is exclusive main-thread time. Offer to display includes only
visible frames.

| Requests/s | Flush before / after | Main before / after | Offer to display before / after | Presented before / after |
| ---: | ---: | ---: | ---: | ---: |
| 60 | 1.533 / 0.005 | 3.691 / 2.524 | 20.914 / 21.443 | 360 / 360 |
| 120 | 0.109 / 0.003 | 2.174 / 1.434 | 21.819 / 21.985 | 360 / 358 |

All 720 new scroll requests used the asynchronous flush. Two drawable
callbacks reported skipped frames. No offers remained unresolved and
no Rope materializations occurred. All 180 keys on each build matched
a visible frame. Input to display P95 was 25.706 ms before and 25.870 ms
after. The shorter synchronous flush frees editor time. These runs do
not demonstrate a reduction in visible latency or justify switching
the default Cocoa backend. Display scheduling and the cold first-use
layout spike still need investigation.

### Selecting the newest scene after drawable acquisition

Each Metal presenter has one replaceable offer. The main thread publishes
the source, scroll reader, scene, scroll plan and timing information as
one immutable unit. The render queue takes it after `nextDrawable`
returns. The lock only protects the pointer exchange. A replacement
reuses the dispatched task and closes the older trace as coalesced.
The new trace starts paying for drawable wait at its own offer time.
Surface texture lookup is now part of encoding.

Once taken, a pair remains pinned through GPU completion. If both slots
have been taken, the main thread keeps one pending pair as before.
The verification probe pauses a drained queue while offering 12 edits.
One submission must survive, with 11 coalesced traces, a matching final
serial and successful pixel readback. Application Elisp and Scheme need
no changes.

In a sleeping-display run, the replacement layer completed both GPU
commands and matched both readbacks while the acknowledged serial
remained zero for six seconds. For an invisible window the test now
drives up to three additional bursts, stopping once the original
serial has feedback. Both the initial and replacement layer must drain,
match every submitted readback and account for every offer. A visible
window must also present through the requested serial. Skipped frames
on an asleep display provide no evidence of visible latency. The extra
draws are confined to the test.

Use this revision's scroll driver for both builds. Run the following
three times per build, alternating `9f8aad46005` and the new presenter.
The first command exercises 60 and 120 requests per second. The second
overloads the display at 240 requests per second.

```sh
EMACS_BENCH_SCROLL_LINES=3 cmake --build out/elisp-cocoa --target bench-cocoa-scroll
EMACS_BENCH_SCROLL_LINES=3 EMACS_BENCH_SCROLL_HZ=240 \
  cmake --build out/elisp-cocoa --target bench-cocoa-scroll
```

Atlas on ARM64 macOS, active 597 × 508 window on an awake 120 Hz
display. Each timing is the median of three process P95s in milliseconds.
Presented counts span all three runs. The comparison ran the atlas
command from the target directly for each app bundle.

| Requests/s | Main before / after | Display interval before / after | Offer to display before / after | Presented before / after |
| ---: | ---: | ---: | ---: | ---: |
| 60 | 0.862 / 2.041 | 16.667 / 16.672 | 23.087 / 23.825 | 360 / 360 |
| 120 | 0.835 / 1.246 | 16.667 / 8.334 | 59.060 / 30.445 | 338 / 360 |
| 240 | 1.083 / 1.019 | 8.334 / 8.334 | 49.778 / 35.003 | 191 / 187 |

At 120 requests/s the queue P95 fell from 17.277 to 0.025 ms. Visible
latency varied from 24.05 to 65.92 ms before and 22.37 to 37.57 ms
after. At 240 requests/s the new presenter coalesced four more offers
and reduced latency in every trial. All offers were presented or
coalesced. No trace was unresolved, duplicated or orphaned.

The 60 and 120 Hz main-thread medians increased, and 60 Hz visible
latency was slightly higher. Profile the cost of publishing offers
under sustained input and repeat on larger windows. The compositor
still adds substantial latency. Keep Cocoa as the default.

### Core Text fallback for supplementary ideographs

Cocoa installs a single `mac-ct` rule for U+20000 through U+2FFFF in
the default fontset. A font can cover part of this plane while lacking
U+20000, the representative used by the legacy registry. The driver
now asks Core Text for the actual scalar in the ASCII face's cascade.
A LastResort response leaves the glyph missing. Each realized fontset
records success or failure for that scalar alone. Explicit family lists,
other drivers and configurations with ignored fonts keep ordinary
selection.

To avoid a cold catalog scan, Cocoa also uses the native cascade
for U+3000–303F, U+3400–4DBF, U+4E00–9FFF and U+FF01–FF60. These
BMP groups reuse the first face where it covers the requested scalar.
Exceptions remain local to a scalar. The default emoji script now uses
Apple Color Emoji. Regional forms follow the system cascade. For a
specific preference, use e.g. `(set-fontset-font t 'han "PingFang SC")`
after frame creation. Other scripts or missing fonts can still incur
a full catalog search.

The driver cache owns the returned Core Text font until entity release.
The opened size has its own coverage and glyph cache. Name lookup can
open a different font file even when family and style look equivalent.
For example, on this Mac the public PingFang HK lacked U+2A6A5 while
the system cascade supplied glyph 46459 from a private face. Tests ask
Core Text independently for glyph IDs, repeat after cache clearing and
GC, and check an explicit family override. Live installation of new
fonts while the frame is open remains unverified.

The default regional glyph choice can change. On this machine U+20BB7
now uses PingFang TC instead of PingFang SC. Elisp configurations that
need a specific regional style can set it before displaying the text.

```elisp
(set-fontset-font "fontset-default" #x20bb7 (font-spec :family "PingFang SC"))
```

No Scheme change is required. To compare the old generic rule with
the native rule, alternate fresh processes on one build.

```sh
for trial in 1 2 3; do
  for mode in legacy native; do
    EMACS_BENCH_SIP=$mode out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs \
      -Q --no-splash -l "$PWD/test/core/cocoa-scroll.el" -f core-cocoa-sip-and-exit
  done
done
```

ARM64 macOS, median milliseconds over three processes in the fixed
order below. The timer covers insertion and synchronous redisplay.
Font inspection is outside the timer. These are CPU measurements
with no visible presentation requirement. Earlier characters warm
the caches for later ones.

| Scalar | Generic | Native | Native result |
| --- | ---: | ---: | --- |
| U+20000 | 52.080 | 6.862 | Missing in both |
| U+20BB7 | 0.872 | 0.978 | Glyph 44733 |
| U+20087 | 0.159 | 0.492 | Glyph 29120 |
| U+2A6A5 | 0.215 | 3.128 | Previously missing, glyph 46459 |
| U+2FFFF | 0.220 | 0.272 | Missing in both |
| U+20BB7 repeated | 0.177 | 0.214 | Glyph 44733 |

The old wildcard search also warmed the Korean registry. Once that
scan was removed, the first precomposed Hangul syllable became slower.
The Cocoa default now requests Apple SD Gothic Neo for U+AC00 through
U+D7A3 and retains generic fallback. Jamo composition is unchanged.
To select another family, use the same Elisp example with the target
range `'(#xac00 . #xd7a3)` and the preferred installed family.

Run `cmake --build out/elisp-cocoa --target bench-cocoa-input` in three fresh
processes per configuration. To repeat the generic comparison, restore
the default fontset rules from `e5ced0f534a` in `ns-win.el` and rebuild.
The intermediate case keeps the new plane 2 rule alone. Each run sends
60 mixed-script keys. Medians of the layout self times in milliseconds
on this Mac with the screen asleep follow. No visible latency samples
were available.

| First occurrence | Generic | Plane 2 only | Both rules |
| --- | ---: | ---: | ---: |
| Third key, U+20000 | 49.389 | 10.047 | 8.258 |
| Fourth key, 한 | 0.982 | 11.132 | 3.377 |

The fourth key still costs more than after an exhaustive font scan.
One of three final third-key measurements reached 10.326 ms. These
measurements do not establish a 120 Hz frame budget.

### Relief geometry and decoration clips

The C++ scene splits a relief into at most twelve disjoint rectangles
in logical coordinates. Open sides come from coincident edges. The
top left and bottom right joins share the adjacent side's ink. Thick
sides add a dark outer stroke and clear their shared tips to the frame
background. Cocoa supplies the resolved colors and retains the two
antialiased diagonal joins. A scalar grid oracle covers all 512
combinations of four side widths and two relief directions.

The recorder intersects decorations and cursors with the current clip
bounds before converting to backing pixels. Horizontal cropping keeps
the absolute dash phase. Vertical cropping of patterned fills falls
back to Cocoa. Final pixel checks still guard against clip holes and
later overlapping writes. Elisp and Scheme callers need no changes.

Run this fixture at cd1bf975e36 and with the new planner on macOS.

```sh
cmake --build out/elisp-cocoa --target emacs-elisp cocoa_input_probe
MTL_DEBUG_LAYER=1 EMACS_COCOA_METAL=verify \
  out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs \
  -Q --no-splash -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
  -l "$PWD/test/core/cocoa-smoke.el" \
  --eval '(unwind-protect (core-cocoa-measure-decorations) (kill-emacs 0))'
```

On macOS ARM64, eleven redraws of two buttons produced 110 accepted
Metal decoration rectangles before and 176 after. The respective
redraw medians of 6.773 and 6.727 ms do not establish a speedup.
The separate Metal validation run compared 732 frames with no visible
presentations. Keep Cocoa as the default pending visible latency data.

### Tile repair before narrow Metal writes

A recycled Metal writer with deferred repairs can now prepare two
different clips in the same horizontal band independently. The C++ core
takes only the intersection of the accumulated drawing clips and the
remaining stale tiles. Each tile is removed before drawing and cannot
be copied over new ink. An unchanged writer goes back to the pool with
its unvisited tiles still marked. Before a scroll reads from a band
containing new ink, finish that band. Raw context access and publication
of changed frames still finish every outstanding repair.

In verification mode the presenter checks stale coverage against the
locked front before drawing, compares each repaired subset, then checks
the final writer against the full reference. The damage test compares
256 deterministic random writes per size against eager repair, including
repeated clips, full-band reads, partial tiles and padded strides.

For the comparison at fbc36071859 use the same updated probe and Lisp
fixture on both builds. Run on macOS with Metal validation enabled.

```sh
cmake --build out/elisp-cocoa --target emacs-elisp cocoa_input_probe
MTL_DEBUG_LAYER=1 EMACS_COCOA_METAL=verify \
  out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs \
  -Q --no-splash -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
  -l "$PWD/test/core/cocoa-smoke.el" \
  --eval '(let ((stats (ert-run-tests-batch "core-cocoa-metal-scroll-blit")))
            (kill-emacs (ert-stats-completed-unexpected stats)))'
```

The fixture announces eighteen unchanged cursor-sized clips after each
of six scrolls. In standalone runs on macOS ARM64, the six repeat
passes copied 598,016 bytes before and 16,384 after, with a full repair
cost of 29,114,496 bytes in either run. The scroll moves themselves
wrote 6,498,816 bytes in both runs. The counters exclude verification
reads, new surfaces and GPU traffic. They do not measure display
latency. Initializing an untracked writer still requires a full base.
No Elisp or Scheme migration is needed.

With `EMACS_BENCH_SCROLL_LINES=3 cmake --build out/elisp-cocoa --target bench-cocoa-scroll`,
the 597 × 508 mixed-script window issued 120 requests per rate.
Main-thread P95 in milliseconds at 60 and 120 requests per second
was 3.188 and 2.103 for Cocoa, 2.274 and 1.898 for Metal. Both Metal
passes recorded 120 scroll blits, 120 unchanged partial repeats and
zero repair errors. All four passes recorded zero Rope materializations.
The display was asleep and the window occluded. Repeat with visible
presentations before evaluating either refresh-rate target.

### Reuse the preceding surface on scroll reversal

After a verified translation, pixels in its destination equal the
corresponding pixels in the preceding surface. When scrolling back,
the presenter prefers that exact surface if the cache still holds it
and neither the system nor an in-flight frame owns it. A busy surface
does not delay acquisition. The presenter keeps the object identity
alongside the verified translation until the next submission or detach.

The core retains a destination tile only when it still holds the
original pixels, the verified translation covers the entire tile and
its translated source has no intervening writes. Partial repairs remove
tiles from eligibility. Source reads from unrepaired bands still use
the locked front. Retained tiles participate in damage comparison and
GPU blit verification exactly like copied tiles. Drawing, unaligned
edges, changed step sizes and missing history can require ordinary
copies. The C entry point takes an explicit provenance flag. Callers
without that proof pass false. Public Elisp and Scheme APIs are unchanged.
The internal Metal test probe adds a retained tile count before visibility.

The damage test compares both directions with an independent row copy,
including a cursor write and early repairs inside the previous surface.
It checks the resulting damage mask and GPU translation against a full
scan. For aligned dense reversals it requires zero destination copies.

```sh
cmake --build out/core --target damage_bench
for run in 1 2 3; do out/core/damage_bench --reverse; done
```

The two-writer control uses identical damage history in both cases and
checks the final pixels. Each case reverses a 32-pixel translation after
each step. Times below are the median of three P95 measurements of 100
repair and move operations after ten warmups on macOS ARM64. They exclude
drawing and final damage comparison.

| Width and content | Bytes fused / retained | P95 µs fused / retained |
|---|---:|---:|
| 1920 sparse | 133568 / 3008 | 5.5 / 2.2 |
| 1920 dense | 8014080 / 180480 | 221.6 / 5.6 |
| 3840 sparse | 551168 / 11520 | 22.0 / 4.5 |
| 3840 dense | 33070080 / 691200 | 808.5 / 14.4 |

Run the standalone narrow clip fixture above at 250c924e9c6 and with
the new presenter. Across three forward steps and three backward steps
the original window wrote 6,498,816 scroll bytes. The new window retained
150 tiles and wrote 6,191,616 bytes. Both requested 23,887,872 bytes.
This workload reverses once. Cache rotation without the surface preference
retained zero tiles in an intermediate run. The opportunity depends on
GPU completion and is absent during sustained one-way scrolling.

### Unverified rows at the scroll edges

The last verified scroll can end inside a line, and a cursor can
invalidate a whole band of rows. When either would require a full
row move, compare source and destination tiles after partial repair.
Read the locked front for unrepaired sources. Keep skipped stale
destinations in the damage trace because they can differ from the
front even if they already contain the correct incoming pixels.
The scan budget is eight band heights per move. Beyond that limit
the existing copy path handles broad invalidation. No public Elisp
or Scheme interfaces change.

The damage test uses a shortened translation, two unverified edges,
a cursor and a stale tile that already contains the incoming pixel.
Only two 16-pixel spans need stores. The final damage mask must agree
with a full comparison, including that stale tile.

Build the Cocoa editor and probe at 29dd7b49031 (A) and this revision
(B). Use separate bundles with matching dumps and the same resources.
Run the following workload in B A A B B A order.

```sh
cmake --build out/elisp-cocoa --target emacs-elisp cocoa_input_probe
for n in 1 -1 3 -3; do
  EMACS_BENCH_SCROLL_LINES=$n EMACS_BENCH_SCROLL_HZ=120 EMACS_COCOA_METAL=atlas \
    out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs \
    -Q --no-splash -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
    -l "$PWD/test/core/cocoa-scroll.el" -f core-cocoa-scroll-and-exit
done
```

The 597 × 508 macOS ARM64 window issued 120 requests per process.
Each pair shows A / B. Bytes count CPU scroll stores excluding repairs
and GPU blits. Times are medians of three P95 values in milliseconds.
The repair and scroll column includes the new comparisons.

| Lines | Bytes | Repair and scroll P95 | Frame flush P95 | Main P95 |
|---:|---:|---:|---:|---:|
| 1 | 59,508,224 / 36,153,856 | 0.165 / 0.205 | 0.119 / 0.138 | 1.753 / 1.751 |
| -1 | 59,563,008 / 36,323,584 | 0.216 / 0.229 | 0.108 / 0.104 | 1.791 / 1.646 |
| 3 | 62,859,264 / 39,713,408 | 0.221 / 0.226 | 0.131 / 1.160 | 2.091 / 2.947 |
| -3 | 62,936,064 / 39,966,464 | 0.210 / 0.258 | 0.112 / 0.113 | 2.046 / 2.030 |

CPU scroll writes fell by 36–39 percent in all four cases.
The comparison costs time. Repair and scroll P95 rose by 0.005 to
0.048 ms. Main-thread P95 was mixed, with a regression at +3 lines
accompanied by a higher flush P95. The four-column grouping experiment
did not consistently reduce the comparison cost. Keep measuring frame
flush and visible latency before changing the default backend. The
display was asleep in all 24 processes. No repair errors or Rope
materializations were recorded.

### Flushing Metal submissions while inactive

A selected window can submit a Metal frame when AppKit has no key
window. Previously the subsequent flush always posted a private
event and reentered the native application loop in this state. The
selected editor now consumes the same single-use submission serial
as a key window if the application is inactive, no other window is
key, and the editor is ordered in with no attached sheet or
miniaturization. Occlusion does not change surface ownership.

The guard still requires a closed drawing context, one submitted
writer and no pending offer. A second flush without a distinct
submission runs the native pump. Live resize, editor events on hold,
pending file and service requests, modal windows and changes in
fullscreen preference also preserve the event path. The normal input
loop continues to run. No application Elisp or Scheme migration is
needed. Rebuild the Cocoa test probe for its new keyless query.

The async flush test posts keys before redisplay and between flushes,
then sends a burst without draining the render queue between edits.
It checks key delivery, consumption per submission and writer repair.

Build separate bundles with matching dumps for 2253cc6c1c1 (A) and
this revision (B). Repeat the preceding scroll command in B A A B B A
order with identical resources. Each process runs 120 three- or
single-line scroll steps in a 597 × 508 window on macOS ARM64.
The table gives the median of three P95 samples per direction, in
milliseconds. Flush measures exclusive time inside the main-thread
frame flush.

| Lines | Flush A / B | Main A / B |
|---:|---:|---:|
| 1 | 0.1128 / 0.0050 | 1.7100 / 1.6370 |
| -1 | 0.1191 / 0.0047 | 1.7040 / 1.4500 |
| 3 | 0.1087 / 0.0057 | 1.9490 / 1.9120 |
| -3 | 0.4258 / 0.0051 | 2.1750 / 1.9170 |

All 1,440 new offers used the asynchronous flush path, compared
with zero on the previous build. There were no unresolved offers,
repair errors or Rope materializations. The screen was asleep, the
application inactive and the window occluded. All presentations were
skipped. No conclusion about visible frame latency follows from this
measurement. The earlier +3 line main-thread P95 regression was not
reproduced at its previous magnitude even in the control.

### Local input and the first Metal writer

Cocoa records the four internal border rectangles separately. Line updates
clip to the two side strips. In Metal verification mode the presenter
counts conservative tile coverage for each drawing pass, including
unchanged passes, and counts actual differences using the full reference
scan. The CPU counters distinguish initializing an untracked surface from
repairing a tracked one. These are tile and byte counts, not latency.

On the first submission of a presenter generation the GPU can blit the
source into one spare IOSurface. Completion installs a clean damage mask
on the main thread only while the source and offer are still current and
the layer is attached and healthy. Later edits accumulate damage against
that mask until a cache miss consumes the spare. Verification also checks
the spare against drawable readback. No editor wait is required. This
costs up to one extra surface and a full GPU copy per generation. Resize
churn can waste that work. Early startup, rapid input before completion
and allocation failures can still require a CPU copy.

Run `MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal`.
For an isolated comparison load the same probe and cocoa-smoke.el in
verify mode and run only `core-cocoa-metal-local-input`. For the control
use 4d60cb37072 with the status counters and logging fixture alone,
omitting the new regression assertions. The fixture drains after setup
and after each of six mixed-script keys per border width.

| First key, border (pt) | Covered / available tiles before → after | Changed | CPU initialization bytes before → after | CPU repair bytes before → after |
|---|---|---:|---:|---:|
| 0 | 2946/7182 → 2946/7182 | 309 | 4781952 → 0 | 290816 → 667648 |
| 6 | 2318/2318 → 599/2318 | 112 | 4994880 → 0 | 0 → 0 |

The zero-border sample includes three passes. Setup still initialized
4,781,952 bytes on the CPU in that case. The following five keys per
width needed no new CPU initialization in either isolated build. In the
full suite the first key also produced two submissions in one trial.
Both surfaces were busy and a third required 4,781,952 bytes of CPU
initialization despite one spare hit. The test requires zero CPU
initialization for a single submission and logs it for bursts. Every
drained edit is checked for full coverage, full repair, pixel errors
and Rope materialization. Visible presentation latency and
sustained memory use during resizing remain to be measured. Rebuild the
private Cocoa probe with its Lisp status reader. Public Elisp and Scheme
interfaces are unchanged.

### Empty Metal focus cycles

A view may acquire and release a tracked context without writing any
pixels. During a local input failure, five consecutive releases had
zero dirty bands, no raw writer, no whole-band fallback and no scroll.
The old fallback converted each empty mask into a full comparison.
Together they accounted for 11,970 of the 12,166 tiles charged to one
key. The remaining 196 were covered by the actual drawing pass.

Keep the empty clip mask for a tracked writer with no scroll. The
presenter can now return it to the pool without scanning the whole
frame for changes. Deferred tiles retain their stale mask when the
previous surface is still locked. Verification still compares against
the independent pixel reference. A raw context continues to require
full coverage, even if it leaves the pixels unchanged.

Run `cmake --build --preset elisp-cocoa --target check-cocoa-metal` to rebuild
the private probe. The new `core-cocoa-metal-empty-focus` check
acquires and displays five empty tracked contexts, followed by one
raw context. It checks the unchanged count, offers, covered tiles
and pixel errors. The local input test retains its original full
paint and repair assertions. Two consecutive macOS runs passed all
236 checks each. Across both runs all 24 input steps at 0 and 6 pt
borders recorded zero full paints and zero full repairs. This does
not measure visible frame latency. No public Elisp or Scheme changes.

### Retaining the Metal spare across input bursts

The first encoded frame now creates the spare even when an earlier
offer was coalesced. Until completion the source remains in the busy
set. Its tile mask accumulates edits on the main thread. Completion
copies that mask to the spare before releasing the source, so each
writer can be repaired independently. Detach, failure or loss of the
source mask discards the copy. This keeps the one-spare limit. A burst
that exhausts all writers can still require CPU initialization.

Run `MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal`.
The new burst test checks for a ready or consumed spare after two offers
at each width and validates the subsequent drawable readbacks. The private
probe adds a spare-ready flag before visibility. Public Elisp and Scheme
interfaces are unchanged.

For the isolated comparison run from the repository root.

```sh
MTL_DEBUG_LAYER=1 EMACS_COCOA_METAL=verify \
  out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q --no-splash \
  -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" -l "$PWD/test/core/cocoa-smoke.el" \
  --eval '(progn (core-cocoa-measure-burst) (kill-emacs 0))'
```

For d2b52b505f2 copy just the measurement function and omit the new
spare-ready assertion. Each of six widths (91 through 96 columns)
has three consecutive edits after setup. Sum the logged byte deltas
across widths, excluding setup.

| Isolated run | Spare uses | CPU initialization bytes | CPU repair bytes | Pixel errors |
|---|---:|---:|---:|---:|
| d2b52b505f2 | 0 | 24,776,832 | 224,640 | 0 |
| With inherited damage | 2 | 4,874,368 | 288,000 | 0 |

Scheduling changes how many surfaces are still busy. In a separate full
suite run all six bursts reused cached surfaces without taking the spare.
The verification suite passed 226 tests. Its presentation probe reported
zero visible frames. Visible scroll P95 and the relative cost of Metal
and Cocoa remain open.

### Scanning changed tile columns

A differing pixel marks a whole tile. Later scan lines in the same
strip now skip those columns, comparing up to two remaining contiguous
ranges before narrowing differences to individual tiles. Fragmented
masks go straight to per-tile comparisons. The first difference still
requires a full-width test. This affects both scroll comparison and
publication. It changes no public Elisp or Scheme interface.

Build `cmake --build out/core --target damage_bench` in Release mode.
Run `out/core/damage_bench --diff` on 38e1f0bf091 with the new benchmark
file and on this revision in ABBA order. Each process measures 100
scans after ten warmups per case and checks every result against the
mask computed while drawing pixels. Padding differs even for equal
images. Times below are the two P95 values in microseconds on macOS
arm64, excluding fixture creation and verification.

| Width and changes | Before | After |
|---|---:|---:|
| 1919 equal | 177.8, 178.0 | 247.9, 176.1 |
| 1919 left third | 184.0, 179.6 | 176.3, 162.5 |
| 1919 center | 273.0, 286.8 | 188.9, 187.7 |
| 3839 equal | 693.2, 678.7 | 644.2, 653.9 |
| 3839 left third | 620.0, 579.8 | 525.9, 555.0 |
| 3839 center | 897.8, 963.9 | 658.0, 718.9 |
| 3839 alternating columns | 510.2, 531.7 | 511.7, 548.1 |
| 3839 full | 8.9, 9.1 | 9.0, 9.1 |
| 3839 growing edge | 590.7, 605.4 | 632.7, 628.5 |

An edge advancing one tile every row can defeat each new range check
and cost extra work. Equal 1919 scans also had a noisy first trial.
The clearest win was a fixed interior region. These are isolated
comparison costs. The screen was asleep for the baseline editor
benchmark and all 240 Metal offers were skipped. Repeat visible
60/120 Hz scrolling before drawing conclusions about frame latency.

### Pattern periods at window edges

The immutable fill command carries a horizontal period in backing
pixels. The recorder derives it before intersecting with the clip.
A dash or dot has equal ink and space lengths, anchored at global x.
A wave repeats every four points. The atlas samples one period starting
at the visible left edge and uploads only visible rows. A three-row
crop of a 2x wave still has an eight-pixel period. The recorder and
atlas reject periods inconsistent with the visible height.

Rebuild native scene producers and consumers together. Supply zero for
solids and the complete cycle for patterned fills. The private wave
region API now takes the period after the rectangle. No public Elisp
or Scheme changes are required.

Run `out/elisp-cocoa/scene_record_bench --check`. On 0751e9369dc add the
two new cropped line calls and print the candidate count before the
old crop assertion. The same clip records two candidates on that
revision and five now. The fully hidden line is excluded in both.
Run `MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal`.
The atlas test checks all bytes of the GPU target including four
synthetic crops and their untouched margins. The region test covers
every partial wave height at both scales, stride padding and bad periods.

This extends replay coverage. Cocoa still supplies the reference pixels
for gap colors and antialiasing. Irregular coverage, overdraw and waves
shorter than two periods can still fall back to the surface copy.
Visible latency and real editor clipping frequency remain unmeasured.

### Dotted and dashed underlines across mixed backgrounds

The region planner keeps up to eight visible ink runs while validating
the pattern. A uniform opaque gap still permits one patterned quad
for any line length. If the gap changes color, contains transparency,
overlaps an earlier draw, or is clipped away entirely, the planner can
reserve only the ink runs. The atlas emits those rectangles in one
instanced batch. Earlier draws and the complementary blits own the
gaps. The eight-run limit bounds fragmentation of the copy plan.
A collision in any ink run rolls back all reservations for that line.

The internal `emacs_regions_add_pattern` returns zero in the gap output
on a successful split. Consume every newly reserved rectangle with the
original ink in that case. An opaque gap still identifies a single
patterned rectangle. Public Elisp and Scheme interfaces are unchanged.

Run `MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-atlas`
with the new glyph-atlas.m fixture at b773fc1db39 and here. The old
renderer reported zero decorations and two rectangles before failing
the added coverage check. The new renderer reports three decorations
and nine rectangles including the earlier background and cursor.
The complete BGRA readback matches the expected ink, retained colors
and transparent holes. Run `ctest --test-dir out/core -R core.regions`
for the 5,166 horizontal crops, late collisions and capacity limits.
The extra rectangles may increase blit counts. These measurements
cover replay eligibility and pixels only. The source surface still
validates ink, and long mixed lines can fall back to surface copies.

### Metal underline styles and short wave crops

Each ordered group of fills now shares identical pattern styles. A
wave key includes the period, row count and every sampled BGRA value.
A dash or dot key includes its two colors and segment length. When the
128-slot inline table fills, the atlas encodes the current instances
before reusing the arrays. Reservations and the pixel budget remain
frame-wide. The 128-region limit is unchanged.

A wave shorter than two periods can reuse the last verified long tile
at the same scale in the current frame. The region planner checks every
visible pixel against a single horizontal phase and vertical offset.
It rejects transparency, mismatches and overlaps. A short crop cannot
seed another match. The crop source resets at each frame boundary.
Cocoa still supplies the reference pixels and the unclaimed surface.
Independent Metal generation of antialiased coverage remains open.

A glyph run changes the fragment buffer binding between fills. For a
single wave style the atlas keeps eight recent byte keys across draws.
On a second occurrence it can allocate an immutable shared Metal buffer,
up to two allocations per frame. Later hits rebind the exact bytes. The
command buffer retains evicted buffers until completion. A failed or
over-budget allocation uses inline bytes. The GPU resource cache never
authorizes a crop or skips validation against the current pixels.

The private test probe appends fill batch, uploaded style slot and
reused style buffer counts after glyph draws and before visibility.
Use the matching `test/core/cocoa-metal.el` accessors. Rebuild native
clients of `emacs_wave_tile` and `emacs_fill_stats` with their headers.
No public Elisp or Scheme changes are required.

Run the current fixture with Metal API validation. It compares the
complete offscreen BGRA readback including untouched pixels, changes a
single pixel per period and evicts a buffer before command submission.
The core test covers 2,688 short crops at 1x and 2x with padded strides,
including every phase, height and vertical offset. Each case also
checks a collision and a corrupted final pixel.

```sh
ctest --test-dir out/core -R '^core\.regions$'
MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-atlas
MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal
```

For the old atlas, compile the same fixture with the current core and
add only the two counters to the old draw call. The new coverage
assertion fails as expected after the old command buffer completes.

```sh
d=$(mktemp -d)
git show 1f9e7661e97:src/nsglyphatlas.m |
  sed '/setRenderPipelineState:patterns/i\
      ++stats.batches; stats.style_slots += patterns;
' > "$d/before.m"
clang -O3 -DNDEBUG -Isrc -Isrc/core -fobjc-arc "$d/before.m" test/core/glyph-atlas.m \
  out/elisp-cocoa/libemacs_core.a -lc++ -framework Cocoa -framework CoreText \
  -framework Metal -o "$d/before"
MTL_DEBUG_LAYER=1 "$d/before"
```

| Offscreen case | Accepted before / after | Uploaded 16-byte slots before / after | Draws before / after |
| --- | ---: | ---: | ---: |
| Ten identical waves and twelve dots | 20 / 22 | 128 / 14 | 1 / 1 |
| Twenty-four distinct waves | 9 / 24 | 117 / 312 | 1 / 3 |
| Thirteen-pixel crop of a 2x wave | 0 / 1 | 0 / 7 | 0 / 1 |

For the editor experiment use the [wave redraw command](#reusing-wave-strokes)
with `(message nil)` before the measurement. The full-height strip
includes the echo area, so startup messages containing different
build paths otherwise change its hash. Compare with a build that
always uses inline bytes in `encodeFills` by replacing the call to
`waveBuffer:slots:stats:` with `nil`. Both variants use the new batching.
In inline / cached / cached / inline order the main-thread medians
were 5.399 / 5.565 / 5.677 / 5.472 ms on macOS arm64. All four runs
produced the same strip hash, 336 decorations and 693 fill batches
over 21 redraws. Uploaded slots fell from 4,368 to 26 with 334 buffer
reuses. This measures payload passed to Metal, excluding allocation
padding and driver traffic. The cached runs were slightly slower on
the main thread. Visible frame latency and presentation remain unverified.

### Atlas coverage for composed text and default cells

The mac-ct producer now records automatically composed monochrome
glyphs at their existing positions. It skips main-thread raster reuse
for compositions, since base glyphs and marks may come from separate
draws. The render queue checks the resulting masks and colors against
the final surface. Synthetic styling and overlapping ink remain subject
to the existing exclusions. Normal cells also carry their background
bounds even when they use the default face color. This lets the atlas
own blank cells and solid margins within its existing pixel budget.
Public Elisp and Scheme interfaces are unchanged.

For a control at 9c28524eb3f use the same updated cocoa-metal.el,
cocoa-scroll.el and cocoa-smoke.el. Run the following in both builds.

```sh
cmake --build out/elisp-cocoa --target bench-cocoa-input
cmake --build out/elisp-cocoa --target bench-cocoa-scroll
MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal
```

The benchmarks report deltas for completed frames. A candidate is a
recorded run. Accepted glyph counts include spaces and repeated draws.

| Workload | Candidates | Accepted runs before → after | Glyphs before → after | Additional background pixels |
|---|---:|---:|---:|---:|
| 60 mixed-script keys | 272 | 78 → 181 | 81 → 184 | 55,246 |
| 120 one-line steps at 60 Hz | 1,775 | 622 → 735 | 659 → 772 | 293,582 |
| 120 one-line steps at 120 Hz | 1,775 | 622 → 735 | 659 → 772 | 293,582 |

These are coverage measurements on macOS arm64 with a 597 × 508
point window. In this single pair of runs, scroll encode P95 at 60
and 120 requests per second was 0.365/0.312 ms before and 0.426/0.284
ms after. GPU P95 was 0.312/0.334 and 0.239/0.244 ms respectively.
No visible presentation samples were available. Additional validation
can cost encode time and these runs cannot establish a frame rate win.

The composition test changes the foreground of 24 decomposed accented
letters after draining setup. In isolation the control reported two
candidate runs and zero accepted glyphs. Verification now reports 27
candidates and 25 accepted glyphs with no readback errors. The totals
can include adjacent redraws. The test requires an actual two-character
composition and at least 20 accepted glyphs. Complex shaping, multiple
overlapping marks and arbitrary ligatures still require broader testing.

### Instanced glyph backgrounds

A verified grayscale run uses the same pipeline, scissor, page and
palette for its cell and ink. The first instance now paints the opaque
cell, then the remaining instances paint the glyph masks. Empty runs
of spaces need only the cell instance. A full 256-glyph run sends the
last glyph in a second draw to keep each inline vertex upload within
4096 bytes. Color pages and independent decoration draws are unchanged.

The private Metal probe adds glyph-draws immediately before visibility.
It counts encoded cell and glyph draw calls on completed command buffers.
Load the matching cocoa-metal.el with the rebuilt editor. Public Elisp
and Scheme interfaces are unchanged.

For the control use 556a64ad423 plus the new counter and probe reader
only, retaining the separate background draw in drawMatching. Run
`cmake --build out/elisp-cocoa --target bench-cocoa-input` and
`cmake --build out/elisp-cocoa --target bench-cocoa-scroll` on each build.
Use the atlas results for a 597 × 508 point window on macOS arm64.
The two scroll samples each used 120 one-line steps.

| Workload | Draws before → after | Accepted runs | Glyphs | Background pixels |
|---|---:|---:|---:|---:|
| 60 mixed-script keys | 259 → 181 | 181 | 184 | 55,246 |
| 60 Hz scroll | 1356 → 735 | 735 | 772 | 293,582 |
| 120 Hz scroll | 1356 → 735 | 735 | 772 | 293,582 |

Coverage matched. At 60 and 120 requests per second respectively,
encode P95 in ms changed from 0.424/0.277 to 0.380/0.305 and GPU P95
from 0.237/0.240 to 0.225/0.249. The screen was asleep. These runs
demonstrate a reduction in calls, with no consistent latency improvement.

Run `MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal`.
The atlas fixture compares the whole GPU target against CoreText for
one glyph, 255 glyphs, 256 glyphs and a full blank run. Each nonblank
run places ink in the final instance. The four runs require five draws.
The test also checks that a new frame resets the counter.

### Completing a Metal drawable in the scene pass

A new drawable cannot rely on the preceding frame's contents. The
region planner excludes disjoint glyph, fill and scroll destinations
from the current writer's coverage. When that leaves several rectangles
and a scene pass is open, the atlas now draws their exact complement
using the writer's IOSurface texture. Each instance reads the texel
at the fragment's integer backing coordinate. There is no filtering,
blending or color-space transformation. The existing pass stores the
result once. Reserved scroll destinations still receive GPU blits from
the previous writer.

A 4 KiB inline vertex upload holds 256 rectangles. Even the worst
385-rectangle complement takes only two draws. Single copies, missing
render passes and unavailable surface pipelines retain the blit path.
A malformed plan fails verification or uses the full reference fallback.
The presenter skips the blit encoder when no scrolling, reference blit,
first-writer seed or verification readback needs it.

The private test probe adds five totals before visibility, in order
of reference rectangles, reference pixels, drawable pixels, reference
blits and reference draws. Use the corresponding accessors from
`test/core/cocoa-metal.el`. Scroll copies, spare initialization and
verification are separate. Public Elisp and Scheme APIs are unchanged.

Run both paths in the same offscreen benchmark on macOS arm64.

```sh
cmake --build out/elisp-cocoa --target glyph_atlas_test
EMACS_METAL_SURFACE_BENCH=1 out/elisp-cocoa/glyph_atlas_test
MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal
```

A 1200 by 1000 BGRA texture contains varying values in all four channels.
The target starts clear, with one to 128 nonoverlapping holes left clear.
For each path the first submission is read back in a separate command
and compared byte for byte, including the holes. The next 31 pairs
alternate order. CPU time covers encoding from the open pass through
the last encoder end. GPU time covers the command buffer, including the
clear. The table shows P50 / P95 microseconds without API validation.

| Rectangles | CPU blits | CPU instanced | GPU blits | GPU instanced |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 7.99 / 13.95 | 1.07 / 2.03 | 91.12 / 96.33 | 50.00 / 50.88 |
| 22 | 23.96 / 30.99 | 0.95 / 2.03 | 255.12 / 265.83 | 54.75 / 57.83 |
| 106 | 105.02 / 149.01 | 1.91 / 3.10 | 1091.87 / 1116.00 | 57.88 / 59.08 |
| 385 | 440.00 / 513.08 | 2.03 / 4.05 | 1788.12 / 4004.08 | 22.96 / 71.87 |

For an editor control use `a44b390cd03` with only the five status
counters and the matching Lisp reporting code, or leave
`surfaceBatches` at zero in the new presenter. Run
`core-cocoa-metal-local-input` in verify mode. In isolation the final
five keys at both border widths needed 17, 26, 19, 22 and 22 blits
before and one draw each after. The coverage stayed the same. For
example, the second key at zero border still sourced 1,178,234 of
1,195,488 pixels from the current writer.

The [wave redraw workload](#reusing-wave-strokes) in atlas mode used
2,247 blits before and 21 blits plus 21 draws after. The sampled
full-height pixel hashes matched. In old / new / new / old / new / old
order, 21-redraw main-thread medians were 6.051 / 5.675 / 5.362 /
5.433 / 4.745 / 4.977 ms. The small difference between groups and
variation across processes do not establish a frame latency improvement.
Ordinary input still reads most of the reference texture on the GPU.
Visible 60 and 120 Hz presentation remains unverified.

### Reusing opaque background tiles across Metal scenes

Each drawable still needs complete coverage. The atlas remembers which
tiles contain one opaque BGRA value and which contain mixed pixels. Each
offer carries the damage since its predecessor. Even a copy-only pass
invalidates changed tiles. A serial gap, missing damage or a size change
discards all old classifications. An unreadable previous surface marks
all tiles dirty.

After glyph, decoration and scroll reservations, classify up to 131,072
backing pixels per scene. Merge eligible tiles of the same color and
reserve at most 16 rectangles for solid fills. The reference surface
still supplies the complement. The private Cocoa probe adds
`background-runs`, `background-pixels` and `background-scans` before
`visible`. Public Elisp and Scheme interfaces are unchanged.

Run the randomized tile checks and verify the drawable against the
reference image with the following commands.

```sh
ctest --test-dir out/core -R '^core.damage$'
MTL_DEBUG_LAYER=1 cmake --build out/elisp-cocoa --target check-cocoa-metal
```

Compare `core-cocoa-metal-wave-replay` in isolation with the corresponding
test at `6afdd5be319` using the same window size in verify mode. Across 21
redraws, reference copies covered 32,791,080 of 50,950,368 pixels, down
from 45,433,416. The new pass filled 12,642,336 pixels in 256 runs after
classifying 493,552 pixels. Copy rectangles increased from 2,247 to
2,782. Both runs produced identical pixel hashes and 336 wave replays.
This measures copy coverage only. It does not establish a latency or
total memory bandwidth improvement.

### Sub-line pixel scrolling

When precision scrolling keeps the same window start, the selected GUI
window can retain a complete source matrix even though its recorded end
is invalid. A reverse step within that line no longer visits zero offset
first. Existing redisplay invalidations still win. No public Elisp or
Scheme changes are required.

Redisplay lays out the clipped top, the cursor and the exposed bottom.
On either side of the cursor it can copy a run of at least three complete
physical lines into the desired matrix. The iterator must agree with the
source in both bytes and characters and resume at a physical boundary.
The current matrix stays intact for damage tracking. Overlay buffers,
line numbers, scroll hooks, changed text, header rows and wrapped or
reversed runs fall back to ordinary layout. The Cocoa and Metal tests
compare text pixels, cursor coordinates, point, window start, pixel
offset and end against a forced redraw.

Run the current benchmark script with each build's own executable,
dump, input probe and compiled Lisp. Omit EMACS_BENCH_SCROLL_LINES.
The signed pixel step accepts 1 through 16 in either direction.

```sh
for step in 4 -4; do
  EMACS_BENCH_SCROLL_PIXELS=$step EMACS_BENCH_SCROLL_HZ=120 EMACS_COCOA_METAL=atlas \
    out/elisp-cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs \
    -Q --no-splash -l "$PWD/out/elisp-cocoa/libcocoa_input_probe.so" \
    -l "$PWD/test/core/cocoa-scroll.el" -f core-cocoa-scroll-and-exit
done
```

The macOS ARM64 window measured 597 × 508 pixels. Each row compares
one 120-request run at 0636347c501 with one after the change. Times
are milliseconds. Reuse counts runs of rows, up to two per request.

| Pixels | Layout self P50 | Main P50 | Main P95 | Reused runs |
| --- | --- | --- | --- | --- |
| +4 | 0.909 / 0.489 | 2.121 / 1.849 | 3.033 / 2.581 | 0 / 96 |
| −4 | 0.742 / 0.526 | 2.430 / 2.666 | 2.896 / 3.322 | 0 / 117 |

Both builds drew 2702 glyphs forward and 2808 backward. Repeated
runs varied. A separate comparison with a relocated old bundle drew
fewer glyphs there and was excluded from this table. Layout self time
fell in both directions. The reverse main-thread tail worsened, so
there is no general end-to-end speedup claim. The final build also
completed ±1 and ±16 pixel trials. All six trials had zero Rope
materializations. The display was asleep and all offers were skipped.
Visible presentation latency and sustained 120 Hz remain unverified.

### Predicting cursor visibility during precision scrolling

The selected GUI window can use a completed matrix to predict whether
a vertical move keeps the entire cursor row on screen. The private
`internal--pixel-scroll-offset` query checks the window start, point,
bounds, tick, clipping and row geometry. A stale matrix, overlay,
scroll hook or unsupported layout sends the command through the
existing hit test. A negative offset still requires measuring the
preceding rows. After measurement the command checks the point and
modification tick before trusting the prediction. The query never
changes the window. No public Elisp or Scheme changes are needed.

`core-cocoa-pixel-offset` runs the same 21 steps twice with variable
row heights and compares pixel hashes, window bounds, point and cursor
coordinates after every step. The first run disables prediction. The
second checks that both positive and negative projections were used.

For timing, build the current application and byte-compile the previous
scroll commands into a temporary directory.

```sh
tmp=$(mktemp -d)
git show bc1db4e727a:lisp/pixel-scroll.el > "$tmp/old-scroll.el"
out/elisp-terminal/editor/src/emacs -Q --batch -f batch-byte-compile "$tmp/old-scroll.el"
```

Use the pixel benchmark above with steps −4 then +4. For the old
commands add `-l "$tmp/old-scroll.elc"` after `--no-splash`. Use the
same app and probe throughout. Order was old, new, new, old, old,
new. Each number is the median of three runs of 120 requests.
Times are milliseconds. Benchmark self time excludes nested profiler
events, including redisplay.

| Pixels | Benchmark self P95 | Main P50 | Main P95 | Main P99 | Cons cells |
| --- | --- | --- | --- | --- | --- |
| −4 | 0.880 / 0.108 | 2.447 / 2.307 | 3.332 / 3.451 | 4.268 / 4.545 | 30325 / 16256 |
| +4 | 0.208 / 0.203 | 1.960 / 1.727 | 3.016 / 3.094 | 3.552 / 3.693 | 18245 / 16181 |

All twelve runs drew 2808 glyphs backward or 2702 forward and had
zero Rope materializations. The main-thread medians improved but
P95 and P99 increased in both directions. Reverse benchmark self P99
rose from 1.208 to 1.614 ms. Profile the remaining point repairs and
frame work separately before drawing conclusions about tail latency.
The display was asleep and no physical presentation was measured.

### Cursor repair at the lower edge

A reverse pixel step can move the cursor row partly below the text
area. When the old bottom hit test falls in that row, and its preceding
row is complete, adjacent and starts at a physical line boundary, the
previous matrix supplies the destination directly. The optional second
argument to `internal--pixel-scroll-offset` requests this prediction.
The one-argument form still returns only a number or nil. The two-argument
form can also return a pair of offset and buffer position. Public Elisp
and Scheme callers need no changes.

Lisp still measures any newly exposed rows above the window. It applies
the predicted point only if the buffer tick and point still match.
Larger jumps and unsupported layouts retain hit testing and visual line
motion. The Cocoa pixel comparison now moves point near the lower edge,
requires a predicted repair, and checks the resulting window, cursor
and pixels against the path with prediction disabled.

Use the preceding benchmark procedure with `6f654991e82` as the old Lisp
revision and steps −4 and −16. The optional repair result is never
requested by that revision. Both versions run in the same current app.
The benchmark matches completed request IDs in chronological order to
point changes measured after redisplay. Point-moved timings include
command self time only. Main-thread timings include redisplay.

The table gives old / new milliseconds, taking the median of three
runs per version. Each run issued 120 requests on the 120 Hz schedule.

| Step | Point moves | Point-moved self P50 | Command self P99 | Main P50 | Main P95 | Main P99 |
| --- | ---: | --- | --- | --- | --- | --- |
| −4 | 2 | 1.509 / 0.092 | 1.509 / 0.145 | 2.067 / 2.215 | 3.178 / 3.225 | 3.741 / 3.757 |
| −16 | 74 | 1.049 / 0.074 | 1.533 / 0.201 | 2.076 / 2.320 | 3.743 / 3.266 | 4.059 / 3.651 |

Point counts and glyph counts matched across builds, with 2808 glyphs
at −4 and 5675 at −16. All runs kept the Rope deferred. The −4 repair
sample is small. The −16 main-thread tail improved, while the main
median increased at both steps. This does not establish a general
frame-time improvement. The display was asleep and presentation
remains unmeasured.

## Remaining stages

[ROADMAP.md](ROADMAP.md) tracks Goals 0–6, the current validation
matrix and the next acceptance tests. See also the
[remaining storage work](BUFFER.md#next-boundaries) and
[extension migration](#extension-migration).
