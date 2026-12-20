# Native core sanitizer checks

Build only the native test binaries in a separate output directory.
This keeps the system Chez executable and its external kernel out of
the instrumented process.

```sh
cmake --preset core -B out/core-sanitize \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  '-DCMAKE_C_FLAGS=-fsanitize=address,undefined -fno-omit-frame-pointer' \
  '-DCMAKE_CXX_FLAGS=-fsanitize=address,undefined -fno-omit-frame-pointer'
cmake --build out/core-sanitize -j4 --target vt_test buffer_test snapshot_test regions_test handles_test
UBSAN_OPTIONS=halt_on_error=1 ctest --test-dir out/core-sanitize \
  -R '^core[.](vt|buffer|snapshot|regions|handles)$' --output-on-failure
```

Use the regular `daily` preset to test the embedded Scheme editor and
`check-emacs-gui` for the opt-in AppKit workflow on macOS. The tests above
cover the native core only. They cannot detect thread races.
