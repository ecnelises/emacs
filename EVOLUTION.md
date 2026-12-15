# Emacs 31 fork development

The [README](README) gives the shortest path to a running editor.
This guide covers the build stages, [extension changes](#extension-migration)
and [remaining work](#remaining-stages) on `qcf/evolution-31`.

## Platform and feature status

| Preset | Output | Verification |
| --- | --- | --- |
| `core` | C++23 library, hexl and standalone tests | Tested on macOS with Clang and GCC |
| `terminal` | Terminal Emacs with portable dump | Built and tested on macOS, including a clean source tree |
| `cocoa` | Development Emacs.app | Built and tested on macOS, including graphical frames |

Linux still needs an independent build and test run. On Windows only
the portable preset is offered and it has not been verified there.
The full editor depends on Unix host configuration. The current
editor uses the gap buffer, Elisp and conservative GC. The C++ handle
tests simulate relocation. Scheme and a moving collector remain future work.

Keep the original Autotools build in a separate directory as a comparison.
Do not reuse its config.status or generated objects in a CMake build.

## Build and test

Use CMake 3.25 or later, Ninja, a C compiler and a C++23 compiler.
Editor presets also need GNU Make and the platform dependencies in
INSTALL.REPO and INSTALL. The first editor configure in a Git checkout
runs `./autogen.sh autoconf` if the generated configuration files are missing.
It writes generated files in the checkout. Bootstrap one preset at a time.

```sh
cmake --preset terminal
cmake --build --preset terminal
ctest --preset terminal
out/terminal/editor/src/emacs -Q -nw
```

For the macOS GUI, use the application bundle so the Cocoa runtime can
locate the Lisp libraries, DOC and helper programs even when launched
outside the checkout.

```sh
cmake --preset cocoa
cmake --build --preset cocoa
ctest --preset cocoa
cmake --build --preset cocoa --target check-cocoa-gui
out/cocoa/editor/nextstep/Emacs.app/Contents/MacOS/Emacs -Q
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

Use `cmake --build --preset terminal -j 8` for the native compile and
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
   `cmake --build --preset terminal --target temacs`.
4. For the editor presets, editor_bootstrap copies the signed executable,
   runs loadup.el in pbootstrap mode and prepares the first compiler
   files. The editor_lisp target asks GNU Make to check the Unicode,
   autoload and bytecode rules. The generated cmake-lisp.stamp records
   changes to the preload list and its inputs.
5. The emacs target publishes the executable and runs loadup.el in pdump
   mode with the configured destination paths. CMake copies the final
   dump to the bootstrap location and assembles the macOS development
   bundle. The editor.data test checks the loaded dump, build-files and
   variable and function documentation against the active build tree.

Use CMake as the entry point for rebuilds. Running Make directly inside
a preset directory bypasses native dependency tracking. Native Elisp
compilation and configurations with special platform dump rules still
use the GNU Make bootstrap path.

To inspect the stages independently, build these targets in order.

```sh
cmake --build --preset terminal --target editor_bootstrap
cmake --build --preset terminal --target editor_lisp
cmake --build --preset terminal --target emacs
ctest --preset terminal -R editor.data
```

An unchanged rebuild still checks generated Lisp dependencies. A change
to a preloaded library such as lisp/simple.el should recompile that
library and regenerate the final dump without relinking temacs or
regenerating the bootstrap dump.

A separate Autotools build still compiles and links its own editor.
Presets use no pre-existing build/ objects. Generated Lisp and charset
files may be shared by builds of the same checkout.

## Host utilities

Build the configured helpers with
`cmake --build --preset terminal --target editor_tools`. On Unix this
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

The C API in src/core/newline.h borrows one contiguous range for the duration
of a call. It returns byte and LF counts. Only search.c knows about gap
positions, narrowing, byte-to-character conversion, cache invalidation and
nonlocal exits. It stops at each LF for cache updates and quit checks,
reacquiring the address after calls that could relocate text. Reverse scans
still use the existing memrchr implementation. The original build uses a
C fallback for forward scans. Both paths share the same gap traversal.

The standalone C test checks each LF distribution up to ten bytes at every
split point. The editor tests exercise narrowing, NULs, multibyte text,
consecutive LFs, oversized counts and cache invalidation after edits.
Run the integration tests against an independent legacy executable with

```sh
/path/to/emacs -Q --batch -l test/core/newline-tests.el -f ert-run-tests-batch-and-exit
```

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
that relocation is safe. C stacks and parts of bytecode frames remain
conservatively scanned. Static roots include read-only and synthesized
values. Interior pointers, overlapping root ranges, global module
references and heap edges need separate treatment before relocation.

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
cmake --preset terminal -DEMACS_GC_AUDIT=ON -DEMACS_AUDIT_STRICT=ON \
  -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/llvm@21
cmake --build --preset terminal
cmake --build --preset terminal --target audit-editor
ctest --preset terminal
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
`cmake --preset terminal -UEMACS_AUDIT_FILES`.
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

The public module ABI and existing hook signatures are unchanged.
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
No Scheme host is available yet. Document each future public API change
here with the old call and its replacement.

## Remaining stages

1. Move the remaining platform probes, gnulib header generation,
   platform-specific helpers and Lisp generation into CMake. Verify
   native compilation and each platform before retiring its old build.
2. Introduce precise roots and audit safepoints, including nonlocal exits,
   before enabling relocation. The current GC remains conservative.
3. Move text storage and process I/O behind language-independent interfaces.
4. Introduce the scripting host and exercise Elisp and Chez on shared buffers.
5. Split session ownership from clients and add remote and agent sessions.
6. Preserve fractional metrics through layout and drawing on GUI clients,
   and keep terminal layout in cells.
7. Retire legacy code only after its replacement covers everyday workflows.
