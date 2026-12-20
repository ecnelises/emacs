# Checked Terminal editor

Run from the source root on macOS with Apple Clang. The host configuration
enables the Lisp representation checks. CMake instruments the editor objects
and C++ core. The bootstrap and tests use the native stack for conservative
GC scanning, so ASan's optional fake stack is disabled.

```sh
cmake --preset elisp-terminal -B out/terminal-asan \
  '-DEMACS_CONFIGURE_ARGS=--without-x;--without-ns;--without-native-compilation;--enable-checking=yes' \
  '-DCMAKE_C_FLAGS=-fsanitize=address -fno-omit-frame-pointer' \
  '-DCMAKE_CXX_FLAGS=-fsanitize=address -fno-omit-frame-pointer'
ASAN_OPTIONS=detect_stack_use_after_return=0 cmake --build out/terminal-asan -j8
ASAN_OPTIONS=detect_stack_use_after_return=0 ctest --test-dir out/terminal-asan -j3 --output-on-failure
```

Bootstrap exercises the per-buffer metadata for the snapshot root and
shrinks empty regexp cache entries during GC. The root slot has index zero
because it is internal state. Empty entries release their storage explicitly.
The snapshot suite's `core-snapshot-regexp-backtrack` exercises the last
one-based POSIX capture slot when saving a candidate match.

On 2026-12-17 this configuration passed 41 tests and skipped optional Chez.
This does not cover Cocoa or thread races. Run the separate C++ thread
sanitizer build for concurrent readers.
