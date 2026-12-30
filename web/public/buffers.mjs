// SPDX-License-Identifier: GPL-3.0-or-later
import {t, language} from './i18n.mjs'
import {INIT, INBOX, LESSON, LESSON_ZH, SCRATCH, privatePath, workspace} from './storage.mjs'
import {fail, message, splice} from './ui.mjs'

export async function connect() {
  const worker = new Worker(new URL('./worker.mjs', import.meta.url), {type: 'module'})
  const queue = new Map()
  let seq = 0, dead
  await new Promise((resolve, reject) => {
    worker.onerror = event => {
      dead = Error(event.message || 'Worker stopped. Export unsaved text before reloading.')
      reject(dead)
      for (const call of queue.values()) call.reject(dead)
      queue.clear()
      fail(dead)
    }
    worker.onmessage = ({data}) => {
      if (data.ready) return resolve()
      const call = queue.get(data.seq)
      queue.delete(data.seq)
      if (data.error) call.reject(Error(data.error))
      else call.resolve(data.result)
    }
  })
  return payload => new Promise((resolve, reject) => {
    if (dead) return reject(dead)
    queue.set(++seq, {resolve, reject})
    worker.postMessage({...payload, seq})
  })
}

export const nameOf = path => path.split('/').pop() || path
export const dirty = doc => doc.text !== doc.saved
export const isOrg = doc => /\.org(?:$|\?)/i.test(doc.path)

export async function buffers(update) {
  const core = await connect()
  const docs = new Map()
  const store = await workspace().catch(() => null)
  const unavailable = []
  const defaults = new Map([
    [SCRATCH, ''],
    [INBOX, ''],
    [INIT, ";; Rev Emacs Web\n(import (cf web))\n(editor-theme! 'default)\n"]
  ])
  const settings = await store?.settings() || {}
  let writing = 0
  window.addEventListener('beforeunload', e => {
    if (writing || [...docs.values()].some(d => d.modified || d.failure || d.composing || d.saving)) {
      e.preventDefault()
      e.returnValue = true
    }
  })

  async function open(path, text, props = {}) {
    const {id} = await core({op: 'open', text})
    const doc = {id, path, text, saved: text, key: path, version: '', work: Promise.resolve(),
      kind: 'private', modified: false, cursor: 0, touched: 0, ...props}
    if (docs.has(path)) {
      await core({op: 'close', id})
      return docs.get(path)
    }
    docs.set(path, doc)
    return doc
  }
  function unique(path) {
    if (!docs.has(path)) return path
    let i = 2
    const suffix = path.match(/\.[^./]+$/)?.[0] || ''
    const stem = path.slice(0, path.length - suffix.length)
    while (docs.has(stem + '-' + i + suffix)) ++i
    return stem + '-' + i + suffix
  }
  function create(path, text = '', props = {}) {
    path = privatePath(path)
    return docs.get(path) || open(path, text, {saved: defaults.get(path) ?? null, ...props})
  }
  // Serialize the storage acknowledgements, independent of subsequent typing.
  // A late save must never clear a draft for a newer edit.
  function persist(doc, changes) {
    ++writing
    const task = doc.work.then(async () => {
      if (!store) throw Error(t('Browser storage unavailable. Use Export.'))
      doc.version = await store.write(doc.key, doc.version, changes)
      doc.failure = false
    }).catch(e => {
      doc.failure = true
      throw e
    }).finally(() => { --writing })
    doc.work = task.catch(() => {})
    return task
  }
  function draft(doc) {
    clearTimeout(doc.timer)
    if (!doc.modified) return
    if (!store) {
      doc.failure = dirty(doc)
      if (doc.failure) message(t('Storage unavailable. Export before closing.'), true)
      return
    }
    doc.modified = false
    const changes = dirty(doc)
      ? {draft: doc.text, cursor: doc.cursor, eol: doc.eol, bom: doc.bom}
      : doc.kind === 'private' ? {draft: null} : {remove: true}
    return persist(doc, changes).catch(fail)
  }
  function schedule(doc) {
    doc.edits = (doc.edits || 0) + 1
    doc.modified = true
    clearTimeout(doc.timer)
    doc.timer = setTimeout(() => draft(doc), 160)
  }
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) for (const doc of docs.values()) draft(doc)
  })
  function edit(doc, text, cursor) {
    if (doc.text === text) return
    const delta = splice(doc.text, text)
    doc.text = text
    doc.cursor = cursor
    schedule(doc)
    core({op: 'edit', id: doc.id, ...delta}).catch(e => {
      doc.damaged = true
      fail(Error(e.message + '. Export and reopen before continuing.'))
    })
    update(doc)
  }
  async function apply(doc, operation) {
    if (doc.composing || doc.busy || doc.damaged) throw Error(t('Finish the current edit first'))
    doc.busy = true
    update(doc)
    let changed = false
    try {
      const result = await core({id: doc.id, ...operation})
      if (result.text !== undefined && doc.text !== result.text) {
        changed = true
        const delta = splice(doc.text, result.text)
        doc.cursor = delta.a + delta.text.length
        doc.text = result.text
        schedule(doc)
      }
      return result
    } finally {
      doc.busy = false
      update(doc, changed)
    }
  }

  async function save(doc, write, trust) {
    if (doc.composing || doc.saving || doc.busy || doc.damaged) throw Error(t('Finish the current edit first'))
    const text = doc.text, edits = doc.edits
    doc.saving = true
    try {
      const state = await core({op: 'read', id: doc.id})
      if (state.text !== text) throw Error(t('Buffer changed. Export a copy and reload.'))
      if (doc.kind === 'private') {
        await draft(doc)
        await persist(doc, {body: text, draft: null, trusted: !!trust, cursor: doc.cursor,
          eol: doc.eol, bom: doc.bom})
      } else {
        await write(text)
      }
      doc.saved = text
      doc.trusted = !!trust
      // Reconcile drafts queued during the write against the new saved base.
      if (edits !== doc.edits || doc.kind !== 'private') {
        schedule(doc)
        await draft(doc)
      }
      update(doc)
      if (!doc.failure) message(t('Saved ') + nameOf(doc.path) + (dirty(doc) ? t(' · newer edits remain') : ''))
    } finally { doc.saving = false }
  }

  const scratch = await open(SCRATCH, '')
  const info = await core({op: 'scheme', id: scratch.id, a: 0, b: 0, request: {action: 'info'}})
  if (!info.version) throw Error(info.error || 'Chez failed to start')
  defaults.set(LESSON, info.lesson)
  defaults.set(LESSON_ZH, info.lessonZh)
  const entries = await store?.files() || []
  for (const entry of entries) {
    let saved
    try {
      saved = entry.blob || entry.body !== undefined ? await store.contents(entry) : defaults.get(entry.key) ?? null
    } catch {
      // Don't let a missing revision hide the other documents or run an
      // unsaved draft as a previously trusted startup file.
      unavailable.push(entry.key)
      if (entry.draft != null) {
        await open(unique('private:/recovered/' + nameOf(entry.key)), entry.draft, {saved: null})
      }
      continue
    }
    const source = saved ?? ''
    const doc = docs.get(entry.key) || await open(entry.key, source)
    if (doc.text !== source) {
      await core({op: 'close', id: doc.id})
      doc.id = (await core({op: 'open', text: source})).id
    }
    Object.assign(doc, {saved, text: source, version: entry.version, cursor: entry.cursor || 0,
      touched: entry.updated, trusted: entry.trusted, eol: entry.eol, bom: entry.bom})
    if (entry.draft != null && entry.draft !== source) {
      await core({op: 'edit', id: doc.id, ...splice(source, entry.draft)})
      doc.text = entry.draft
    }
  }
  for (const path of [INBOX, language === 'zh-CN' ? LESSON_ZH : LESSON, INIT]) {
    if (!docs.has(path)) await open(path, defaults.get(path))
  }
  return {docs, core, store, info, settings, defaults, unavailable, edit, apply, save, schedule, open, create, unique}
}
