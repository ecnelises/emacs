// SPDX-License-Identifier: GPL-3.0-or-later
// node test/core/web-engine.mjs out/web
import assert from 'node:assert/strict'
import {pathToFileURL} from 'node:url'

const root = pathToFileURL((process.argv[2] || 'out/web') + '/')
const {boot} = await import(new URL('core.mjs', root))
const {splice} = await import(new URL('ui.mjs', root))
const core = await boot()
const original = '* TODO 🌦天气\n正文\n#+begin_src text\n* TODO hidden\n#+end_src\n'
const {id} = core({op: 'open', text: original})
const read = () => core({op: 'read', id}).text
const run = (action, text, a = 0, b = a, more = {}) =>
  core({op: 'scheme', id, a, b, request: {action, text, ...more}})
const info = run('info')
assert.match(info.version, /Chez Scheme Version 10\.4\.1/)
assert.deepEqual(run('agenda', '', 0, original.length).rows, [[0, 'TODO 🌦天气']])
assert.equal(run('org-todo', '', 0, original.length, {line: 0}).line, '* DONE 🌦天气')
assert.ok(run('org-todo', '', 0, original.length, {line: 3}).error)
assert.throws(() => run('eval', '(insert! "bad")', 8))
assert.equal(run('eval', '(insert! "你好，来自浏览器中的 Chez Scheme！")').text,
  '你好，来自浏览器中的 Chez Scheme！' + original)
assert.equal(core({op: 'undo', id}).text, original)
assert.equal(run('eval', '(insert! "a\\r\\nb\\rc")').text, 'a\nb\nc' + original)
assert.equal(core({op: 'undo', id}).text, original)
assert.ok(run('eval', '(begin (insert! "oops") (error \'test "failed"))').error)
assert.equal(read(), original)
assert.ok(run('eval', '(let loop () (loop))').error.includes('budget'))
assert.equal(run('eval', '(+ 4 2)').result, '6')
assert.equal(run('profile', info.lesson).keys['C-c j'], 'my-wrap')
assert.equal(run('command', 'my-wrap', 7, 9).text, original.replace('🌦', '[🌦]'))
assert.equal(core({op: 'undo', id}).text, original)
assert.equal(run('profile', info.lessonZh).keys['C-c j'], 'my-wrap')
assert.ok(run('profile', "(editor-theme! 'default)\n(bad").error)
assert.equal(run('command', 'my-wrap', 7, 9).text, original.replace('🌦', '《🌦》'))
assert.equal(core({op: 'undo', id}).text, original)
const fetch = run('eval', '(web-fetch! "/news" (lambda (s) (open-buffer! "news" s)))').effects[0]
assert.deepEqual(run('callback', '消息', 0, 0, {id: fetch[2]}).effects, [['open', 'news', '消息']])
assert.ok(run('callback', '消息', 0, 0, {id: fetch[2]}).error)
for (const text of ['a🌦b', 'a🌧b', 'a🄧b', '', '中文', 'a\0b', original]) {
  core({op: 'edit', id, ...splice(read(), text)})
  assert.equal(read(), text)
}
core({op: 'close', id})
assert.throws(read)
console.log(info.version, '· core, Unicode, history, Org, profile rollback, callbacks and budget passed')
