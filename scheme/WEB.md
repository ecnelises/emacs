# Rev Emacs Web

This experimental front end runs the Rev C++ buffer and Chez Scheme 10.4.1
inside a WebAssembly worker. The page supplies the text controls, menus,
file access and asynchronous browser operations. The standalone editor
needs only the static files in `out/web`.

## First session

On a Mac with a build, double-click [Start.command](../web/Start.command).
Alternatively run `python3 web/serve.py --open` from the checkout. Keep
the same origin (`http://127.0.0.1:8787/` by default) to reach the same
private files.

The interface starts in English regardless of browser locale. Use the
language selector at the bottom of the sidebar for Simplified Chinese.
The browser remembers the choice for this origin when storage is
available. Each language has its own editable lesson. Switching leaves
your open files, unsaved text and key bindings in place.

1. In Workbench, click **Eval**, press `M-:` or use `C-c z :`. With an
   empty scratch buffer the prompt offers
   `(insert! "Hello from Chez Scheme in the browser!")`. Press Return to run
   it or type your own expression. Workbench opens `scratch.org`.
2. Press `C-x u` to undo. Use the redo arrow or `Ctrl-Shift-z`.
   Save with `C-x C-s`. Wait for **Offline ready** on the first visit.
3. Disconnect, reload the same address and open `scratch.org` under
   **Continue**. The service worker caches the editor, both boot images
   and the Scheme libraries. It excludes user files and network replies.
4. Open **Learn Scheme** (`C-c W l`). Click **Preview** or use `C-c z p`,
   type `yes` and press Return. Select `hello`, then press `C-c j`.
   Change the delimiters and preview again.
5. Use **Edit init.scm** (`C-c W i`) to keep commands. Preview edits,
   then save. Enabling startup evaluation is a separate decision.
   `C-c z u` recovers the last working source, `C-c , R` loads the
   saved settings and [safe mode](http://127.0.0.1:8787/#safe) starts
   with the profile skipped. Reload after appending `#safe`.

`C-` means Ctrl and `M-` means Alt or Option. Use the toolbar and
`M-x` command list when the browser or OS takes a key. Click a pane to
make it active. The browser's native text control handles preedit and
candidate placement. A committed composition becomes one core edit.

| Action | Key or command |
| --- | --- |
| Workbench, switch buffer, find file or URL | `C-c W`, `C-x b`, `C-x C-f` |
| Split below, split right, other pane, keep current pane | `C-x 2`, `C-x 3`, `C-x o`, `C-x 1` |
| Search, line start/end, previous/next character | `C-s`, `C-a` / `C-e`, `C-b` / `C-f` |
| Select buffer, kill line, yank | `C-x h`, `C-k`, `C-y` |
| Project file, search an authorized directory, cancel | `C-x p f`, `C-x p g`, `C-g` |
| Capture to `inbox.org`, show open tasks, cycle a heading | `C-c c`, `C-c a`, `C-c C-t` |
| Run a command, evaluate a selection, download a copy | `M-x`, `M-x eval-region`, `M-x export` |

The agenda scans open Org buffers with the desktop outline parser,
including custom TODO sequences and literal blocks. Capture adds an
editable TODO. Save the inbox to keep it. Date scheduling, folding,
Babel and the full desktop command set are outside this edition.

## Scheme

The browser has its own `private:/config/init.scm`. It never loads the
Mac's startup file. Start with the example below or copy the short
[desktop lesson](EXTENSIONS.md#learn-scheme). A desktop `profile-serve`
form and native packages require their desktop host.

~~~scheme
(import (cf web))
(editor-theme! 'solarized-light)
(set-default! 'display-line-numbers #t)
(set-default! 'tab-width 2)
(define-interactive (my-wrap ctx) "Wrap selected text"
  (insert! "[" (region-string) "]"))
(global-set-key! "C-c j" 'my-wrap)
~~~

The other themes are `default` and `solarized-dark`. The browser accepts
`indent-tabs-mode` as a boolean. The tutorial and profile each preview
a fresh environment. A failing preview locates the failing form and
keeps the previous commands and bindings. Use the saved profile to
restore a customized session after trying the tutorial.

An asynchronous command can ask the browser for text. Use a URL you
trust. Every fetch prompts for permission, omits credentials, rejects
redirects and follows browser cross-origin rules. The callback receives
text once. A cancelled request skips the callback. Reloading the profile
invalidates old callbacks. The example reads the build's license file
when served locally.

~~~scheme
(define-interactive (read-license ctx) "Read the bundled license"
  (web-fetch! "./COPYING.txt"
    (lambda (text) (open-buffer! "license.txt" text))))
(global-set-key! "C-c n" 'read-license)
~~~

`(web-storage-set! "key" "value")` and `(web-storage-ref "key")` use a
separate IndexedDB store. `(web-notify! "Break" "Rest your eyes")`
writes to the status line and uses a system notification if permission
is already granted. Treat evaluated Scheme as trusted. A Chez engine
budget limits runaway computation. It cannot roll back external effects
or prevent arbitrary memory use.

## Files and recovery

- **Private files** use immutable OPFS revisions and an IndexedDB
  index. Browsers without writable OPFS use IndexedDB for both.
  Drafts are debounced for 160 ms. The next visit reopens pending text.
  Undo once to return to the saved version. The index checks versions
  inside the transaction so a stale tab cannot silently replace the
  winner. Export the stale tab's text before reloading.
- **Open file / Open folder** use a user-selected handle when available.
  The editor checks the current bytes before writing a local file.
  There is still a race if another program writes between the check
  and publication. Handles live only in the current page. External
  drafts reopen as private recovery copies. Import and export are
  available where native handles are missing. Only UTF-8 text up to
  16 MiB with consistent line endings is accepted. A BOM and uniform
  line endings survive a round trip.
- **Project search** reads the selected directory on demand. It skips
  `.git`, binary files and unopened files over 2 MiB, returns at most
  500 lines and uses the current buffer text for open files.
- **HTTP(S)** files open through `C-x C-f`. Saving asks before PUT and
  sends the last strong ETag as `If-Match`. The server must expose that
  header to the browser and allow the write. A 412 response keeps the
  local edit and opens a separate incoming copy at the first difference.
  Review and edit the original before retrying. Without a strong ETag,
  export instead. A save acknowledges only the submitted text.
- Site data can be cleared or evicted. Export important work. Neither
  the HTTP server nor the service worker backs up private documents.

## Optional desktop review

Start a dedicated desktop or terminal instance. In a second shell,
share individual files explicitly. Use the same checkout in both shells.

~~~sh
out/daily/revemacs -nw --server=web-review -Q notes.org
~~~

~~~sh
python3 web/serve.py --socket web-review --share notes.org --open
~~~

Use `M-x connect-editor` to open a private working copy, then
`M-x git-show-head` for a side-by-side comparison with the tracked
blob. Use `M-x propose-edits` in the working copy to send a change
for review. Accept and save in the native editor. The server checks
the buffer revision and rejects a stale proposal. Reconnect to get
a fresh copy.

The optional loopback bridge uses `revemacs --rpc-stdio` and
`rev-emacs/1`. It admits only explicitly shared regular files of up to
1 MiB. It does not expose arbitrary RPC, shell commands, PTYs, direct
desktop saves, SSH, builds or a language server. Use a trusted local
machine. The default server has desktop access disabled.

## Build and test

Use Python 3.9+ and an activated Emscripten SDK. The tested SDK was
4.0.22. Use the Chez release archive with its dependencies. See
[Chez's Emscripten build instructions](https://github.com/cisco/ChezScheme/blob/v10.4.1/BUILDING#L444-L487).
The first build may fetch the Emscripten zlib port.

~~~sh
mkdir -p out/web-chez
curl -fL https://github.com/cisco/ChezScheme/releases/download/v10.4.1/csv10.4.1.tar.gz -o out/csv10.4.1.tar.gz
echo '2e74952db7bc177f0c3602e2217a341ba677d733eec4cd7726418c3a4e1ef308  out/csv10.4.1.tar.gz' | shasum -a 256 -c -
tar -xzf out/csv10.4.1.tar.gz -C out/web-chez --strip-components=1
(cd out/web-chez && ./configure --emscripten --pb && make -j 3)
python3 web/build.py --chez out/web-chez --archive out/RevEmacs-Web.zip
python3 web/serve.py
~~~

The ZIP contains a static site. Serve the extracted directory over
HTTPS or loopback HTTP with `.wasm` as `application/wasm` and `.mjs`
as JavaScript. Opening `index.html` directly from disk will not start
the worker. Keep the editor on a dedicated origin. Close all tabs to
allow a waiting service worker to activate after an update.

Use Node with ES modules for the core test. The browser tests need
Python Playwright and Chromium. Pass `--chrome /path/to/chrome` to
use an installed browser. The desktop check uses a local PTY, the
`daily` executable and a temporary Git repository.

~~~sh
node test/core/web-engine.mjs out/web
python3 test/core/web-browser.py out/web
python3 test/core/web-desktop.py
~~~

[engine.cpp](../web/engine.cpp) converts DOM UTF-16 boundaries to
scalar offsets and commits edits through `emacs::text::Buffer`.
[web.scm](web.scm) owns evaluation, command definitions, key bindings,
Org operations and browser effects. The worker calls a fixed Chez
entry point. It uses no native editor shared library or JavaScript
Scheme interpreter.
