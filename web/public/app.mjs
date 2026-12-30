// SPDX-License-Identifier: GPL-3.0-or-later
import {t, language, chooseLanguage, localize} from './i18n.mjs'
import {connectEditor, propose, gitHead} from './desktop.mjs'
import {editing} from './editing.mjs'
import {project, importFolder} from './project.mjs'
import {buffers, dirty, isOrg, nameOf} from './buffers.mjs'
import {INIT, LESSON, LESSON_ZH, INBOX, SCRATCH, privatePath, decodeFile, encodeFile,
        webURL, request, strongETag, writeFile} from './storage.mjs'
import {$, element, label, landscape, decorate, message, fail, attempt,
        binding, minibuffer, scalarOffset} from './ui.mjs'

let space, active, page = 'workbench', keys = {}, commands = [], prefix = '', search = ''
const panes = []
const narrow = matchMedia('(max-width: 840px)')
const mini = minibuffer(() => { if (page === 'buffer') active.area.focus() })
const tree = project(mini, openLocal, path => space.docs.get(path), goTo)
let options = {}

function selectPage(next) {
  page = next
  $('#home').hidden = next !== 'workbench'
  $('#agenda').hidden = next !== 'org-agenda'
  $('#panes').hidden = next !== 'buffer'
  if (narrow.matches) $('#rail').hidden = true
  refresh()
}
function refresh() {
  if (!space) return
  const doc = active?.doc
  $('#crumb').textContent = page === 'buffer' ? doc.path : page === 'workbench' ? t('Workbench') : t('Agenda')
  $('#mode').textContent = page === 'buffer'
    ? (isOrg(doc) ? 'Org' : /\.scm$/.test(doc.path) ? 'Scheme' : t('Text')) + ' · UTF-8'
    : 'Rev Emacs'
  $('#rail').querySelectorAll('nav button').forEach(button =>
    button.classList.toggle('current', page === button.dataset.do))
  const docs = [...space.docs.values()]
  function item(buffer) {
    const path = buffer.path
    const btn = label(nameOf(path), isOrg(buffer) ? 'org' : path.endsWith('.scm') ? 'code' : 'file',
      () => visit(buffer))
    btn.classList.toggle('changed', dirty(buffer))
    btn.classList.toggle('current', doc === buffer && page === 'buffer')
    btn.title = path
    return btn
  }
  $('#files').replaceChildren(...docs.map(item))
  $('#recent').replaceChildren(...docs.sort((a, b) => b.touched - a.touched).slice(0, 4).map(item))
  document.title = page === 'buffer' ? (dirty(doc) ? '• ' : '') + nameOf(doc.path) + ' — Rev Emacs' : 'Rev Emacs'
  position()
}
function position() {
  if (page !== 'buffer') {
    $('#position').textContent = space?.store?.name || 'Memory'
    return
  }
  const {area, doc} = active
  const p = area.selectionDirection === 'backward' ? area.selectionStart : area.selectionEnd
  doc.cursor = p
  const before = area.value.slice(0, p)
  const line = before.split('\n').length
  const col = [...before.slice(before.lastIndexOf('\n') + 1)].length + 1
  $('#position').textContent = 'Ln ' + line + '  Col ' + col
}
function cursor(pane, start, end = start, reveal = false) {
  const area = pane.area
  area.setSelectionRange(start, end)
  if (reveal) {
    const line = pane.doc.text.slice(0, start).split('\n').length - 1
    const height = parseFloat(getComputedStyle(area).lineHeight)
    const y = line * height
    if (y < area.scrollTop || y + 2 * height > area.scrollTop + area.clientHeight) {
      area.scrollTop = Math.max(0, y - area.clientHeight / 3)
    }
  }
  if (pane === active) position()
}
function render(pane, reset = false) {
  const {node, doc, area} = pane
  node.querySelector('.name').textContent = (dirty(doc) ? '● ' : '') + nameOf(doc.path)
  node.querySelector('.preview').hidden = ![LESSON, LESSON_ZH, INIT].includes(doc.path)
  area.readOnly = !!doc.busy || !!doc.damaged
  if (doc.composing === pane) return
  if (area.value !== doc.text) {
    const [a, b] = [area.selectionStart, area.selectionEnd]
    area.value = doc.text
    if (!reset) area.setSelectionRange(a, b)
  }
  if (reset) cursor(pane, doc.cursor, doc.cursor, true)
  const count = doc.text.split('\n').length
  if (count !== pane.lines) {
    pane.lines = count
    node.querySelector('pre').textContent = Array.from({length: count}, (_, i) => i + 1).join('\n')
  }
}
function update(doc, pull = false) {
  for (const pane of panes) if (pane.doc === doc) render(pane, pull && pane === active)
  if (dirty(doc) !== doc.marked) {
    doc.marked = dirty(doc)
    if (doc.marked && active?.doc === doc && $('#notice').textContent.startsWith(t('Saved '))) {
      message(t('Unsaved changes'))
    }
    refresh()
  }
  position()
}
function selectPane(pane) {
  active = pane
  for (const entry of panes) entry.node.classList.toggle('active', pane === entry)
  refresh()
}
function makePane(doc) {
  const node = $('#pane-template').content.firstElementChild.cloneNode(true)
  const translate = localize(node)
  decorate(node)
  const area = node.querySelector('textarea')
  const pane = {node, area, doc, translate}
  function sync() {
    if (!pane.doc.composing && !pane.doc.busy) space.edit(pane.doc, area.value, area.selectionEnd)
  }
  // Chrome's final insertCompositionText still has isComposing set.
  // Register actual DOM listeners and commit the value exactly once.
  area.addEventListener('compositionstart', () => { pane.doc.composing = pane; prefix = '' })
  area.addEventListener('compositionend', () => { pane.doc.composing = null; sync() })
  area.oninput = e => { if (!e.isComposing) sync() }
  area.onbeforeinput = e => {
    if (e.inputType === 'historyUndo' || e.inputType === 'historyRedo') {
      e.preventDefault()
      run(e.inputType === 'historyUndo' ? 'undo' : 'redo')
    }
  }
  area.onfocus = () => { if (active !== pane) selectPane(pane) }
  node.onpointerdown = () => { if (active !== pane) selectPane(pane) }
  area.onscroll = () => { node.querySelector('pre').style.transform = 'translateY(' + -area.scrollTop + 'px)' }
  area.onselect = area.onkeyup = area.onclick = () => { if (pane === active) position() }
  $('#panes').append(node)
  panes.push(pane)
  return pane
}
function visit(doc, at = doc.cursor) {
  if (!active) active = makePane(doc)
  doc.touched = Date.now()
  active.doc = doc
  selectPage('buffer')
  selectPane(active)
  render(active)
  active.area.focus()
  cursor(active, at, at, true)
  message(doc.failure ? t('Draft not saved. Export a copy.') : dirty(doc) ? t('Unsaved changes') : '', doc.failure)
}
function ensureEditor() {
  if (page !== 'buffer') visit(space.docs.get(SCRATCH))
  return active
}
function split(stacked) {
  ensureEditor()
  $('#panes').classList.toggle('stacked', stacked)
  const doc = active.doc
  selectPane(panes.length === 1 ? makePane(doc) : panes.find(p => p !== active))
  visit(active.doc)
}
function only() {
  ensureEditor()
  for (const pane of panes) if (pane !== active) pane.node.remove()
  panes.splice(0, panes.length, active)
  active.area.focus()
}
function goTo(doc, line) {
  const text = doc.text.split('\n').slice(0, line).join('\n')
  visit(doc, line ? text.length + 1 : 0)
}
function insert(text) {
  const {area, doc} = ensureEditor()
  if (area.readOnly || doc.composing) return
  area.setRangeText(text, area.selectionStart, area.selectionEnd, 'end')
  space.edit(doc, area.value, area.selectionEnd)
  cursor(active, area.selectionEnd, area.selectionEnd, true)
}
async function history(op) {
  const {doc} = ensureEditor()
  const result = await space.apply(doc, {op})
  message(result.text === undefined ? 'No more ' + op : op === 'undo' ? t('Undo') : t('Redo'))
}
async function agenda() {
  selectPage('org-agenda')
  const tasks = $('#tasks')
  tasks.replaceChildren()
  for (const doc of space.docs.values()) {
    if (!isOrg(doc)) continue
    const result = await space.core({op: 'scheme', id: doc.id, a: 0, b: doc.text.length, request: {action: 'agenda'}})
    if (result.error) throw Error(result.error)
    if (!result.rows.length) continue
    tasks.append(element('h2', nameOf(doc.path)))
    for (const [line, title] of result.rows) {
      const row = element('div', '')
      const next = element('button', t('Next state'))
      next.onclick = attempt(async () => {
        await cycleTask(doc, line)
        await agenda()
      })
      row.append(label(title, 'org', () => goTo(doc, line), 'L' + (line + 1)), next)
      tasks.append(row)
    }
  }
  if (!tasks.childElementCount) tasks.append(element('p', t('No open tasks. Use Capture to add one.')))
}
async function cycleTask(doc, line) {
  if (!isOrg(doc)) throw Error(t('Open an Org file first'))
  const text = doc.text
  const result = await space.core({op: 'scheme', id: doc.id, a: 0, b: text.length,
    request: {action: 'org-todo', line}})
  if (result.error) throw Error(result.error)
  if (text !== doc.text || doc.busy || doc.composing) throw Error(t('Buffer changed. Try again.'))
  const rows = text.split('\n')
  rows[line] = result.line
  space.edit(doc, rows.join('\n'), doc.cursor)
  if (page === 'buffer') goTo(doc, line)
  message('Task updated · C-x C-s to save ' + nameOf(doc.path))
}
function capture() {
  mini.ask(t('Capture TODO'), '', title => {
    const inbox = space.docs.get(INBOX)
    if (!title.trim()) return
    if (inbox.busy || inbox.composing) throw Error(t('Finish the current edit first'))
    const text = inbox.text + (inbox.text && !inbox.text.endsWith('\n') ? '\n' : '') +
      '* TODO ' + title.trim() + '\n'
    space.edit(inbox, text, text.length - 1)
    visit(inbox)
    message(t('Captured in inbox.org · C-x C-s to save'))
  })
}
function find() {
  const pane = ensureEditor()
  mini.ask(t('Search'), search, text => {
    if (!text) return
    search = text
    const from = pane.area.selectionEnd
    let at = pane.doc.text.indexOf(text, from)
    if (at < 0) at = pane.doc.text.indexOf(text)
    if (at < 0) return message(t('No match'), true)
    cursor(pane, at, at + text.length, true)
    message(at < from ? t('Wrapped') : t('Found'))
  })
}

async function openCopy(name, text, props = {}) {
  const safe = nameOf(name).replace(/[\x00-\x1f:*]/g, '').trim()
  const path = space.unique('private:/' + (safe && !/^\.+$/.test(safe) ? safe : 'untitled.txt'))
  const doc = await space.create(path, text.replace(/\r\n?/g, '\n'), props)
  space.schedule(doc)
  visit(doc)
  return doc
}
function externalKey(name) {
  return 'private:/recovered/' + crypto.randomUUID() + '-' + nameOf(name)
}
async function openLocal(file, handle = null, path = 'local:/' + file.name) {
  const {text, bom, eol} = await decodeFile(file)
  if (!handle || handle.importOnly) return openCopy(file.name, text, {bom, eol})
  for (const other of space.docs.values()) {
    if (other.handle && await handle.isSameEntry(other.handle)) {
      visit(other)
      return other
    }
  }
  const doc = await space.open(space.unique(path), text, {kind: 'local', handle, bom, eol, key: externalKey(path)})
  visit(doc)
  return doc
}
async function picker(folder) {
  if (!folder && window.showOpenFilePicker) {
    for (const file of await showOpenFilePicker({multiple: true})) await openLocal(await file.getFile(), file)
  } else if (folder && window.showDirectoryPicker) {
    await showDirectory(await showDirectoryPicker())
  } else {
    const picker = $('#picker')
    picker.value = ''
    picker.toggleAttribute('webkitdirectory', folder)
    picker.click()
  }
}
async function showDirectory(directory) {
  tree.setFolder(directory)
  const root = $('#directory')
  root.replaceChildren(element('h3', directory.name),
    label('Find file', 'file', attempt(tree.find), 'C-x p f'),
    label(t('Search'), 'search', attempt(tree.search), 'C-x p g'))
  if (narrow.matches) $('#rail').hidden = false
  await listDirectory(directory, root, 'local:/' + directory.name)
}
async function listDirectory(folder, parent, path) {
  const entries = []
  for await (const entry of folder.values()) entries.push(entry)
  entries.sort((a, b) => a.kind.localeCompare(b.kind) || a.name.localeCompare(b.name))
  for (const entry of entries) {
    const next = path + '/' + entry.name
    if (entry.kind === 'file') {
      parent.append(label(entry.name, 'file', attempt(async () => openLocal(await entry.getFile(), entry, next))))
    } else {
      const group = element('details', '')
      group.append(element('summary', entry.name))
      group.ontoggle = attempt(async () => {
        if (group.open && group.childElementCount === 1) await listDirectory(entry, group, next)
      })
      parent.append(group)
    }
  }
}
$('#picker').onchange = attempt(async e => {
  if (e.target.files[0]?.webkitRelativePath) return showDirectory(importFolder(e.target.files))
  for (const file of e.target.files) await openLocal(file)
})
function download() {
  const {doc} = ensureEditor()
  const url = URL.createObjectURL(new Blob([encodeFile(doc, doc.text)], {type: 'text/plain;charset=UTF-8'}))
  const anchor = element('a', '')
  anchor.href = url
  anchor.download = nameOf(doc.path) || 'buffer.txt'
  anchor.click()
  setTimeout(() => URL.revokeObjectURL(url), 10000)
  message(t('Export requested · buffer unchanged'))
}
async function openPath(name) {
  const path = name.trim()
  if (space.docs.has(path)) return visit(space.docs.get(path))
  if (/^https?:\/\//i.test(path)) {
    const url = webURL(path)
    if (space.docs.has(url)) return visit(space.docs.get(url))
    const response = await request(url)
    const {text, eol, bom} = await decodeFile(await response.blob())
    const doc = await space.open(url, text, {kind: 'http', tag: strongETag(response), bom, eol, key: externalKey(url)})
    visit(doc)
    if (!doc.tag) message(t('No strong ETag · export edits to save a copy'))
    return
  }
  const doc = await space.create(privatePath(path))
  visit(doc)
  if (dirty(doc)) space.schedule(doc)
}
async function conflict(doc, incoming, tag) {
  const latest = await decodeFile(incoming)
  doc.conflict = {...latest, tag}
  visit(doc)
  split(false)
  const other = await openCopy('incoming-' + nameOf(doc.path), latest.text, {eol: latest.eol, bom: latest.bom})
  const left = doc.text.split('\n'), right = latest.text.split('\n')
  let line = 0
  while (line < Math.max(left.length, right.length) && left[line] === right[line]) ++line
  for (const pane of panes) {
    const lines = pane.doc === other ? right : left
    const start = lines.slice(0, line).join('\n').length + (line ? 1 : 0)
    cursor(pane, start, start + (lines[line]?.length || 0), true)
  }
  throw Error(t('Changed on disk or server. Compare the incoming copy, then save the original again.'))
}
async function save() {
  const {doc} = ensureEditor()
  if (doc.conflict && !confirm(t('Reviewed the incoming copy? Replace that version with this buffer?'))) return
  const tag = doc.conflict ? doc.conflict.tag : doc.tag
  if (doc.kind === 'http') {
    if (!tag) throw Error(t('Saving requires a strong ETag. Use Export.'))
    if (!confirm('Send this buffer by PUT to ' + doc.path + '?')) return
  }
  const trust = doc.path === INIT && confirm(t('Run this saved init.scm on future launches? Only enable trusted code.'))
  await space.save(doc, async text => {
    const data = encodeFile(doc, text)
    if (doc.kind === 'local') {
      const current = await doc.handle.getFile()
      const expected = doc.conflict ? encodeFile(doc.conflict, doc.conflict.text) : encodeFile(doc, doc.saved)
      const actual = await decodeFile(current)
      if (encodeFile(actual, actual.text) !== expected) return conflict(doc, current)
      await writeFile(doc.handle, data)
    } else {
      try {
        const result = await request(doc.path, {
          method: 'PUT', headers: {'If-Match': tag, 'Content-Type': 'text/plain;charset=UTF-8'}, body: data
        })
        doc.tag = strongETag(result)
      } catch (e) {
        if (e.message !== 'HTTP 412') throw e
        const response = await request(doc.path)
        return conflict(doc, await response.blob(), strongETag(response))
      }
    }
    doc.conflict = null
  }, trust)
}

// Only explicit evaluations and a separately trusted saved init file run.
// Network effects require a fresh decision and can never choose a file handle.
async function effect(doc, [kind, arg, value]) {
  switch (kind) {
    case 'notify':
      message(arg + ' · ' + value)
      if (window.Notification?.permission === 'granted') new Notification(arg, {body: value})
      return
    case 'store':
      if (!space.store) throw Error(t('Storage unavailable'))
      await space.store.set(arg, value)
      Object.defineProperty(space.settings, arg, {value, configurable: true, enumerable: true})
      return
    case 'open': return openCopy(arg, value)
    case 'fetch': {
      let text = false
      try {
        const url = webURL(arg)
        if (confirm('Allow Scheme to fetch ' + url + ' once?')) {
          text = (await decodeFile(await (await request(url)).blob())).text
        }
      } finally {
        await scheme(doc, {action: 'callback', id: value, text})
      }
    }
  }
}
async function scheme(doc, request, pane = null) {
  const a = pane?.area.selectionStart ?? 0, b = pane?.area.selectionEnd ?? a
  const response = await space.apply(doc, {op: 'scheme', a, b, request: {...request, storage: space.settings}})
  if (response.error) {
    if (request.action === 'profile' && pane) {
      const at = scalarOffset(request.text, response.position)
      cursor(pane, at, at, true)
      throw Error('Line ' + request.text.slice(0, at).split('\n').length + ' · ' + response.error)
    }
    throw Error(response.error)
  }
  document.documentElement.dataset.theme = response.theme
  options = response.options
  document.documentElement.dataset.numbers = options['display-line-numbers'] === false ? 'off' : 'on'
  document.documentElement.style.setProperty('--tab', options['tab-width'] || 4)
  keys = response.keys
  commands = response.commands
  if (request.action === 'profile') {
    doc.preview = request.text
    message(pane ? t('Preview active · C-c , R reload saved settings') : t('Settings loaded'))
  } else message('⇒ ' + response.result)
  for (const item of response.effects) await effect(doc, item)
}
function preview() {
  const pane = ensureEditor()
  if (![INIT, LESSON, LESSON_ZH].includes(pane.doc.path)) throw Error(t('Open Learn Scheme or Edit init.scm'))
  mini.ask(t('Run trusted Scheme? Type yes'), '', value => {
    if (value === 'yes') return scheme(pane.doc, {action: 'profile', text: pane.doc.text}, pane)
    message(t('Cancelled'))
  })
}
function recover() {
  const {doc} = ensureEditor()
  if (![INIT, LESSON, LESSON_ZH].includes(doc.path)) throw Error(t('Open Learn Scheme or Edit init.scm'))
  const text = doc.preview ?? doc.saved ?? space.defaults.get(doc.path)
  if (!confirm(t('Restore the last working source in this buffer? C-x u undoes this edit.'))) return
  space.edit(doc, text, 0)
  cursor(active, 0, 0, true)
}
async function reload(startup = false) {
  const doc = space.docs.get(INIT)
  if (startup && !doc.trusted) return
  if (!startup && !doc.trusted && doc.version && !confirm(t('Run the saved init.scm once?'))) return
  await scheme(doc, {action: 'profile', text: doc.saved})
}

const bindings = {
  'C-x C-f': 'find-file', 'C-x C-s': 'save-buffer', 'C-x b': 'switch-to-buffer',
  'C-x 1': 'delete-other-windows', 'C-x 2': 'split-window-below', 'C-x 3': 'split-window-right',
  'C-x o': 'other-window', 'C-x u': 'undo', 'C-/': 'undo', 'C-z': 'undo', 's-z': 'undo',
  's-S-z': 'redo', 'C-S-z': 'redo', 's-s': 'save-buffer',
  'C-a': 'beginning-of-line', 'C-e': 'end-of-line', 'C-b': 'backward-char', 'C-f': 'forward-char',
  'M-<': 'beginning-of-buffer', 'M->': 'end-of-buffer', 'C-x h': 'mark-whole-buffer',
  'C-k': 'kill-line', 'C-y': 'yank', 'C-x p f': 'project-find-file', 'C-x p g': 'project-search',
  'C-s': 'isearch-forward', 's-f': 'isearch-forward',
  'M-x': 'execute-extended-command', 'M-:': 'eval-expression', 'C-c z :': 'eval-expression',
  'C-c W': 'workbench',
  'C-c z p': 'preview-profile', 'C-c z u': 'restore-profile-source', 'C-c , R': 'reload-profile',
  'C-c a': 'org-agenda', 'C-c c': 'org-capture', 'C-c C-t': 'org-todo', 'C-h k': 'describe-key',
  'C-g': 'keyboard-quit', 'Escape': 'keyboard-quit'
}
const actions = {
  ...editing(ensureEditor, cursor, insert),
  'project-find-file': tree.find,
  'project-search': tree.search,
  'workbench': () => selectPage('workbench'),
  'scratch': () => visit(space.docs.get(SCRATCH)),
  'toggle-sidebar': () => { $('#rail').hidden = !$('#rail').hidden },
  'new': () => mini.ask(t('New buffer'), 'private:/', openPath),
  'open-file': () => picker(false),
  'open-directory': () => picker(true),
  'find-file': () => mini.ask(t('Find file or URL'), '', openPath, [...space.docs.keys()], true),
  'switch-to-buffer': () => mini.ask(t('Buffer'), '', openPath, [...space.docs.keys()]),
  'save-buffer': save,
  'export': download,
  'connect-editor': () => connectEditor(mini, openCopy),
  'propose-edits': () => propose(ensureEditor().doc),
  'git-show-head': () => gitHead(ensureEditor().doc, split, openCopy),
  'org-agenda': agenda,
  'org-todo': () => {
    const {doc, area} = ensureEditor()
    return cycleTask(doc, doc.text.slice(0, area.selectionStart).split('\n').length - 1)
  },
  'org-capture': capture,
  'scheme-tutorial': async () => {
    const path = language === 'zh-CN' ? LESSON_ZH : LESSON
    visit(await space.create(path, space.defaults.get(path)))
  },
  'edit-user-init-file': () => visit(space.docs.get(INIT)),
  'preview-profile': preview,
  'reload-profile': () => reload(),
  'restore-profile-source': recover,
  'eval-expression': () => {
    const first = page === 'workbench' && !space.docs.get(SCRATCH).text
    const pane = ensureEditor()
    const example = first ? t('(insert! "Hello from Chez Scheme in the browser!")') : ''
    mini.ask('M-:', example, text => scheme(pane.doc, {action: 'eval', text}, pane))
    if (example) $('#answer').select()
  },
  'eval-region': () => {
    const pane = ensureEditor()
    const text = pane.doc.text.slice(pane.area.selectionStart, pane.area.selectionEnd)
    if (text && confirm(t('Evaluate the selected Scheme code?'))) return scheme(pane.doc, {action: 'eval', text}, pane)
  },
  'execute-extended-command': () => mini.ask('M-x', '', run, [...new Set([...commands, ...Object.keys(actions)])].sort()),
  'describe-key': () => mini.ask(t('Key sequence'), '', key => message(key + ' → ' + (keys[key] || bindings[key] || 'unbound'))),
  'split-window-below': () => split(true),
  'split-window-right': () => split(false),
  'other-window': () => { ensureEditor(); panes.find(p => p !== active)?.area.focus() },
  'delete-other-windows': only,
  'undo': () => history('undo'),
  'redo': () => history('redo'),
  'isearch-forward': find,
  'keyboard-quit': () => { tree.cancel(); prefix = ''; mini.finish(); message(t('Quit')) }
}
const run = attempt(async name => {
  if (!space) throw Error(t('Editor is still starting'))
  if (active?.doc.composing) return
  prefix = ''
  if (!$('#mini').hidden && name !== 'keyboard-quit') mini.finish()
  if (narrow.matches && name !== 'toggle-sidebar' && name !== 'open-directory') $('#rail').hidden = true
  if (Object.hasOwn(actions, name)) return actions[name]()
  if (commands.includes(name)) {
    const pane = ensureEditor()
    return scheme(pane.doc, {action: 'command', text: name}, pane)
  }
  throw Error('Unknown command ' + name)
})

document.addEventListener('click', event => {
  const button = event.target.closest('[data-do]')
  if (button) run(button.dataset.do)
  else if (narrow.matches && !event.target.closest('#rail')) $('#rail').hidden = true
})
document.addEventListener('keydown', e => {
  if (e.target.id === 'language' || !space || e.defaultPrevented || !$('#mini').hidden || active?.doc.composing) return
  const key = binding(e)
  if (!key) return
  const chord = !prefix || key === 'Escape' || key === 'C-g' ? key : prefix + ' ' + key
  const home = {l: 'scheme-tutorial', i: 'edit-user-init-file', f: 'open-file', s: 'scratch'}
  const command = keys[chord] || bindings[chord] || (page === 'workbench' && home[chord])
  if (command) {
    e.preventDefault()
    run(command)
  } else if (Object.keys({...bindings, ...keys}).some(k => k.startsWith(chord + ' '))) {
    e.preventDefault()
    prefix = chord
    message(prefix + ' …')
  } else if (prefix) {
    e.preventDefault()
    prefix = ''
    message('Unbound key ' + chord)
  } else if (page === 'buffer' && e.target === active.area && key === 'Tab') {
    e.preventDefault()
    insert(options['indent-tabs-mode'] ? '\t' : ' '.repeat(options['tab-width'] || 2))
  }
})
function network() {
  $('#network').textContent = !navigator.onLine ? t('Offline') :
    navigator.serviceWorker?.controller ? t('Offline ready') : ''
}
async function start() {
  const translate = localize(document)
  document.documentElement.lang = language
  const selector = $('#language')
  selector.value = language
  selector.onchange = attempt(async () => {
    chooseLanguage(selector.value)
    document.documentElement.lang = language
    translate()
    for (const pane of panes) pane.translate()
    network()
    refresh()
    if (page === 'org-agenda') await agenda()
    if (!$('#notice').classList.contains('error')) message(t('M-x commands   ·   M-: evaluate Scheme'))
  })
  decorate(document)
  landscape()
  $('#rail').hidden = narrow.matches
  narrow.onchange = () => { $('#rail').hidden = narrow.matches }
  if (navigator.serviceWorker) {
    navigator.serviceWorker.addEventListener('controllerchange', network)
    navigator.serviceWorker.register('./sw.js').catch(fail)
  }
  window.onoffline = window.ononline = network
  network()
  space = await buffers(update)
  $('#runtime').textContent = space.info.version.replace(' Version', '') + '  ·  WebAssembly'
  selectPage('workbench')
  const safe = location.hash === '#safe'
  if (!safe) await reload(true)
  const count = [...space.docs.values()].filter(dirty).length
  if (space.unavailable.length) message('Could not read ' + space.unavailable.join(', '), true)
  else if (safe) message(t('Safe mode · skipped startup profile'))
  else if (count) message('Recovered ' + count + ' unsaved buffer(s)')
  else if (!space.store) message(t('Private storage unavailable. Export before closing.'), true)
  else message(t('M-x commands   ·   M-: evaluate Scheme'))
}
start().catch(e => {
  fail(e)
  if (!space) $('#runtime').textContent = 'Startup failed. ' + e.message
})
