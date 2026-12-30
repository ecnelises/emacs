#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise a built Rev Web in an isolated Chromium context on loopback."""
import argparse
import re
import functools
import http.server
from pathlib import Path
import threading

from playwright.sync_api import expect, sync_playwright


class Host(http.server.SimpleHTTPRequestHandler):
    document = b'* TODO server\n'
    revision = 1
    writes = 0
    committed = threading.Event()
    release = threading.Event()

    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != '/test.org':
            return super().do_GET()
        self.send_response(200)
        self.send_header('ETag', f'"{Host.revision}"')
        self.end_headers()
        self.wfile.write(Host.document)

    def do_PUT(self):
        if self.path != '/test.org':
            return self.send_error(404)
        if self.headers.get('If-Match') != f'"{Host.revision}"':
            return self.send_error(412)
        Host.writes += 1
        Host.revision += 1
        Host.document = self.rfile.read(int(self.headers['Content-Length']))
        if Host.writes == 1:
            Host.committed.set()
            Host.release.wait(5)
        self.send_response(200)
        self.send_header('ETag', f'"{Host.revision}"')
        self.end_headers()


def check(browser, url, snapshots):
    ctx = browser.new_context(locale='zh-CN', viewport={'width': 1230, 'height': 802})
    page = ctx.new_page()
    page.set_default_timeout(8000)
    errors = []
    page.on('pageerror', lambda exc: errors.append(str(exc)))
    page.on('console', lambda msg: print(msg.type, msg.text[:250]) if msg.type == 'error' else None)
    page.on('dialog', lambda d: d.accept())
    area = page.locator('.active textarea')
    notice = page.locator('#notice')
    key = page.keyboard.press

    def ready():
        page.goto(url)
        expect(page.locator('#runtime')).to_contain_text('10.4.1', timeout=20000)
        page.evaluate('navigator.serviceWorker.ready.then(() => true)')
        page.wait_for_function('navigator.serviceWorker.controller !== null')

    def snap(name):
        if snapshots:
            page.screenshot(path=snapshots / (name + '.png'))

    def ask(*keys, text):
        for chord in keys:
            key(chord)
        expect(page.locator('#answer')).to_be_focused()
        page.locator('#answer').fill(text)
        key('Enter')

    try:
        ready()
        lang = page.locator('#language')
        expect(lang).to_have_value('en')
        expect(page.locator('#crumb')).to_have_text('Workbench')
        snap('workbench')
        lang.select_option('zh-CN')
        expect(page.locator('html')).to_have_attribute('lang', 'zh-CN')
        expect(page.locator('#crumb')).to_have_text('工作台')
        page.locator('#guides [data-do=scheme-tutorial]').click()
        expect(area).to_have_value(re.compile('山海经'))
        expect(page.locator('.active .preview')).to_have_text('预览')
        lang.select_option('en')
        expect(area).to_have_value(re.compile('山海经'))
        expect(page.locator('.active .preview')).to_have_text('Preview')
        page.locator('#rail [data-do=workbench]').click()
        hello = '你好，来自浏览器中的 Chez Scheme！'
        key('Alt+Shift+;')
        expect(page.locator('#answer')).to_have_value('(insert! "Hello from Chez Scheme in the browser!")')
        page.locator('#answer').fill(f'(insert! "{hello}")')
        key('Enter')
        expect(area).to_have_value(hello)
        key('Control+x')
        key('u')
        expect(area).to_have_value('')
        key('Control+Shift+z')
        expect(area).to_have_value(hello)
        key('Control+x')
        key('Control+s')
        expect(notice).to_contain_text('Saved scratch.org')
        lang.select_option('zh-CN')
        ctx.set_offline(True)
        ready()
        expect(lang).to_have_value('zh-CN')
        expect(page.locator('#network')).to_have_text('离线')
        lang.select_option('en')
        page.locator('#files button[title="private:/scratch.org"]').click()
        expect(area).to_have_value(hello)
        key('End')
        cdp = ctx.new_cdp_session(page)
        cdp.send('Input.imeSetComposition', {'text': 'zhong', 'selectionStart': 5, 'selectionEnd': 5})
        expect(area).to_have_value(hello + 'zhong')
        cdp.send('Input.insertText', {'text': '中😀'})
        expect(area).to_have_value(hello + '中😀')
        expect(page.locator('#files button[title="private:/scratch.org"]')).to_have_class('changed current')
        key('Control+x')
        key('u')
        expect(area).to_have_value(hello)
        expect(notice).to_have_text('Undo')
        page.keyboard.insert_text('草稿')
        expect(area).to_have_value(hello + '草稿')
        page.wait_for_timeout(450)
        ready()
        expect(notice).to_contain_text('Recovered')
        page.locator('#files button[title="private:/scratch.org"]').click()
        expect(area).to_have_value(hello + '草稿')
        key('Control+x')
        key('3')
        expect(page.locator('textarea')).to_have_count(2)
        page.locator('#guides [data-do=scheme-tutorial]').click()
        ask('Control+c', 'z', 'p', text='yes')
        expect(notice).to_contain_text('Preview active')
        snap('split')
        key('Control+x')
        key('o')
        area.select_text()
        key('Control+c')
        key('j')
        expect(area).to_have_value('[' + hello + '草稿]')
        ask('Control+c', 'c', text='整理项目')
        expect(area).to_have_value('* TODO 整理项目\n')
        key('Control+c')
        key('a')
        page.locator('#tasks button').filter(has_text='整理项目').click()
        expect(area).to_have_value('* TODO 整理项目\n')
        key('Control+c')
        key('Control+t')
        expect(area).to_have_value('* DONE 整理项目\n')
        key('Control+x')
        key('u')
        expect(area).to_have_value('* TODO 整理项目\n')
        print('Offline boot, evaluation, undo, redo, composition, drafts, splits, tutorial, capture and agenda passed')
        ctx.set_offline(False)
        ask('Control+x', 'Control+f', text=url + 'test.org')
        expect(area).to_have_value('* TODO server\n')
        area.fill('new\n')
        key('Control+x')
        key('Control+s')
        assert Host.committed.wait(5)
        area.fill('later')
        Host.release.set()
        expect(notice).to_contain_text('Saved test.org · newer edits remain')
        assert Host.document == b'new\n'
        Host.document = b'concurrent\n'
        Host.revision += 1
        area.fill('local\n')
        key('Control+x')
        key('Control+s')
        expect(notice).to_contain_text('Compare')
        expect(area).to_have_value('concurrent\n')
        expect(page.locator('.pane:not(.active) textarea')).to_have_value('local\n')
        assert Host.document == b'concurrent\n' and Host.writes == 1
        print('Edits during PUT, conditional write and 412 conflict preservation passed')
        ask('Alt+Shift+;', text='(web-fetch! "/test.org" (lambda (s) (open-buffer! "News" s)))')
        expect(page.locator('#crumb')).to_have_text('private:/News')
        expect(area).to_have_value('concurrent\n')
        ask('Alt+Shift+;', text='(web-storage-set! "theme" "solarized-dark")')
        expect(notice).to_have_text('⇒ OK')
        page.locator('#guides [data-do=edit-user-init-file]').click()
        profile = """(import (cf web))
(editor-theme! (string->symbol (web-storage-ref "theme")))
(set-default! 'display-line-numbers #f)
(set-default! 'tab-width 3)
"""
        area.fill(profile)
        ask('Control+c', 'z', 'p', text='yes')
        expect(notice).to_contain_text('Preview active')
        expect(page.locator('html')).to_have_attribute('data-theme', 'solarized-dark')
        expect(page.locator('.active .gutter')).not_to_be_visible()
        key('Control+x')
        key('Control+s')
        expect(notice).to_contain_text('Saved init.scm')
        area.fill(profile + '(editor-theme! \'default)\n(error \'test "预览失败")')
        ask('Control+c', 'z', 'p', text='yes')
        expect(notice).to_contain_text('Line 6')
        expect(page.locator('html')).to_have_attribute('data-theme', 'solarized-dark')
        key('Control+c')
        key('z')
        key('u')
        expect(area).to_have_value(profile)
        page.wait_for_timeout(300)
        ready()
        expect(page.locator('html')).to_have_attribute('data-theme', 'solarized-dark')
        page.goto(url + '#safe')
        page.reload()
        expect(notice).to_contain_text('Safe mode')
        expect(page.locator('html')).not_to_have_attribute('data-theme', 'solarized-dark')
        print('Scheme fetch, storage, trusted init, preview rollback, restore and safe mode passed')
        assert not errors, errors
    except Exception:
        print('status', notice.text_content(), 'errors', errors)
        snap('failed')
        raise
    finally:
        ctx.close()


def storage_checks(browser, url, snapshots):
    with browser.new_context(viewport={'width': 390, 'height': 844}) as ctx:
        def load():
            tab = ctx.new_page()
            tab.on('dialog', lambda d: d.accept())
            tab.goto(url)
            expect(tab.locator('#runtime')).to_contain_text('10.4.1', timeout=15000)
            tab.locator('#recent button[title="private:/scratch.org"]').click()
            expect(tab.locator('textarea')).to_be_visible()
            return tab

        page, stale = load(), load()
        area = page.locator('textarea')
        notice = page.locator('#notice')
        key = page.keyboard.press
        area.fill('before 😀')
        key('Control+x')
        key('Control+s')
        expect(notice).to_contain_text('Saved')
        stale.locator('textarea').fill('stale')
        expect(stale.locator('#notice')).to_contain_text('another tab')
        stale.close()
        page.evaluate("""() => {
          const proto = FileSystemFileHandle.prototype
          window.oldWrite = proto.createWritable
          proto.createWritable = () => Promise.reject(new DOMException('Full', 'QuotaExceededError'))
        }""")
        area.fill('after 😀')
        key('Control+x')
        key('Control+s')
        expect(notice).to_contain_text('Full')
        expect(area).to_have_value('after 😀')
        page.reload()
        expect(notice).to_contain_text('Recovered', timeout=15000)
        page.locator('#recent button[title="private:/scratch.org"]').click()
        expect(area).to_have_value('after 😀')
        key('Control+x')
        key('u')
        expect(area).to_have_value('before 😀')
        key('Control+Shift+z')
        expect(area).to_have_value('after 😀')
        key('Control+x')
        key('Control+s')
        expect(notice).to_contain_text('Saved')
        key('Control+a')
        key('Control+e')
        key('Control+b')
        page.keyboard.insert_text('💡')
        expect(area).to_have_value('after 💡😀')
        if snapshots:
            page.screenshot(path=snapshots / 'mobile.png')
        print('Stale tab, injected quota failure, recovery, undo to original, retry and emoji motion passed')

    with browser.new_context() as ctx:
        page = ctx.new_page()
        page.on('dialog', lambda d: d.accept())
        page.goto(url)
        expect(page.locator('#runtime')).to_contain_text('10.4.1', timeout=15000)
        # Supply a real file handle inside the temporary browser origin.
        # Only the native OS picker itself is replaced.
        page.evaluate(r"""async () => {
          const root = await navigator.storage.getDirectory()
          const dir = await root.getDirectoryHandle('project', {create: true})
          window.showDirectoryPicker = async () => dir
          const note = await dir.getFileHandle('demo.org', {create: true})
          window.setNote = async s => {
            const w = await note.createWritable()
            await w.write(s)
            await w.close()
          }
          window.getNote = async () => [...new Uint8Array(await (await note.getFile()).arrayBuffer())]
          await setNote('\ufeff* TODO 初稿\r\n')
        }""")
        page.locator('[data-do=open-directory]').click()
        page.locator('#directory button', has_text='Search').click()
        page.locator('#answer').fill('初稿')
        page.keyboard.press('Enter')
        expect(page.locator('#label')).to_have_text('Project')
        page.keyboard.press('Enter')
        area = page.locator('.active textarea')
        expect(area).to_have_value('* TODO 初稿\n')
        area.fill('* DONE 一稿\n')
        page.locator('[data-do=save-buffer]').click()
        expect(page.locator('#notice')).to_contain_text('Saved demo.org')
        assert bytes(page.evaluate('getNote()')) == '\ufeff* DONE 一稿\r\n'.encode()
        page.evaluate("setNote('other')")
        area.fill('ours')
        page.locator('[data-do=save-buffer]').click()
        expect(page.locator('#notice')).to_contain_text('Compare')
        expect(area).to_have_value('other')
        assert bytes(page.evaluate('getNote()')) == b'other'
        print('Directory search, file handle, UTF-8 BOM, CRLF and concurrent file change passed')

    with browser.new_context() as ctx:
        ctx.add_init_script("""Object.defineProperty(navigator.storage, 'getDirectory', {value: null});
          Object.defineProperty(window, 'showOpenFilePicker', {value: null});""")
        page = ctx.new_page()
        page.goto(url)
        expect(page.locator('#position')).to_have_text('IndexedDB', timeout=15000)
        with page.expect_file_chooser() as chooser:
            page.locator('[data-do=open-file]').click()
        chooser.value.set_files({'name': 'sample.org', 'mimeType': 'text/plain', 'buffer': '导入😀\n'.encode()})
        expect(page.locator('textarea')).to_have_value('导入😀\n')
        page.locator('[data-do=save-buffer]').click()
        expect(page.locator('#notice')).to_contain_text('Saved sample.org')
        page.reload()
        page.locator('#files button[title="private:/sample.org"]').click()
        expect(page.locator('textarea')).to_have_value('导入😀\n')
        with page.expect_download() as exported:
            page.locator('[data-do=export]').click()
        assert exported.value.path().read_bytes() == '导入😀\n'.encode()
        print('IndexedDB fallback and byte-for-byte import, reload and export passed')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('root', nargs='?', default='out/web')
    parser.add_argument('--chrome')
    parser.add_argument('--snapshots', type=Path)
    args = parser.parse_args()
    handler = functools.partial(Host, directory=args.root)
    with http.server.ThreadingHTTPServer(('127.0.0.1', 0), handler) as server, sync_playwright() as pw:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        browser = pw.chromium.launch(executable_path=args.chrome)
        try:
            origin = f'http://127.0.0.1:{server.server_port}/'
            check(browser, origin, args.snapshots)
            storage_checks(browser, origin, args.snapshots)
        finally:
            browser.close()
            server.shutdown()
