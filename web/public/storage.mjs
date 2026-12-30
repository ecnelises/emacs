// SPDX-License-Identifier: GPL-3.0-or-later
// An IndexedDB transaction publishes each immutable OPFS revision. A quota
// failure leaves the previous file and draft reachable. Compare versions
// inside the transaction, including when another tab is still typing.
export const INIT = 'private:/config/init.scm'
export const INBOX = 'private:/inbox.org'
export const LESSON_ZH = 'private:/learn.zh-CN.scm'
export const LESSON = 'private:/learn.scm'
export const SCRATCH = 'private:/scratch.org'

export function privatePath(value) {
  const name = value.trim().replace(/^private:\/?/, '')
  if (!name || /[\x00-\x1f]/.test(name) ||
      name.split('/').some(p => !p || p === '.' || p === '..')) {
    throw Error('Enter a name such as private:/notes.org')
  }
  return 'private:/' + name
}

function openDatabase() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open('rev-emacs', 1)
    req.onupgradeneeded = () => {
      req.result.createObjectStore('files', {keyPath: 'key'})
      req.result.createObjectStore('settings')
    }
    req.onerror = () => reject(req.error)
    req.onsuccess = () => resolve(req.result)
  })
}

export async function workspace() {
  const db = await openDatabase()
  let root
  try {
    const dir = await navigator.storage.getDirectory()
    root = await dir.getDirectoryHandle('rev-files', {create: true})
    if (!globalThis.FileSystemFileHandle?.prototype.createWritable) root = null
  } catch { root = null }

  function transaction(name, mode, work) {
    return new Promise((resolve, reject) => {
      const tx = db.transaction(name, mode)
      let result, error
      tx.oncomplete = () => resolve(result)
      tx.onabort = () => reject(error || tx.error || Error('Storage transaction aborted'))
      const done = value => { result = value }
      const fail = reason => { error = reason; tx.abort() }
      work(tx.objectStore(name), done, fail)
    })
  }

  const files = () => transaction('files', 'readonly', (store, done) => {
    const req = store.getAll()
    req.onsuccess = () => done(req.result)
  })
  async function contents(entry) {
    if (!entry.blob) return entry.body ?? ''
    if (!root) throw Error('Cannot access the private file system')
    const handle = await root.getFileHandle(entry.blob)
    const file = await handle.getFile()
    return new TextDecoder('utf-8', {fatal: true, ignoreBOM: true}).decode(await file.arrayBuffer())
  }
  async function write(key, version, changes) {
    const next = {...changes}
    if (next.body !== undefined) {
      next.blob = null
      if (root) {
        const name = crypto.randomUUID()
        const handle = await root.getFileHandle(name, {create: true})
        try {
          await writeFile(handle, next.body)
          next.blob = name
          delete next.body
        } catch (error) {
          await root.removeEntry(name).catch(() => {})
          throw error
        }
      }
    }
    let oldBlob
    try {
      const result = await transaction('files', 'readwrite', (store, done, fail) => {
        const req = store.get(key)
        req.onsuccess = () => {
          try {
            const prev = req.result
            if ((prev?.version || '') !== version) {
              fail(Error('Changed in another tab. Export this buffer before reloading.'))
              return
            }
            oldBlob = prev?.blob
            const record = {...prev, ...next, key, version: crypto.randomUUID(), updated: Date.now()}
            if (next.blob) delete record.body
            if (next.remove) store.delete(key)
            else store.put(record)
            done(next.remove ? '' : record.version)
          } catch (e) { fail(e) }
        }
      })
      if (oldBlob && (next.remove || next.blob !== undefined)) {
        root?.removeEntry(oldBlob).catch(() => {})
      }
      return result
    } catch (error) {
      if (next.blob) await root.removeEntry(next.blob).catch(() => {})
      throw error
    }
  }
  const settings = () => transaction('settings', 'readonly', (store, done) => {
    const req = store.getAll()
    req.onsuccess = () => done(Object.fromEntries(req.result))
  })
  const set = (key, value) => transaction('settings', 'readwrite', store => {
    store.put([key, value], key)
  })
  return {files, contents, write, settings, set, name: root ? 'OPFS' : 'IndexedDB'}
}

export async function writeFile(handle, text) {
  const writer = await handle.createWritable()
  try {
    await writer.write(text)
    await writer.close()
  } catch (e) {
    await writer.abort().catch(() => {})
    throw e
  }
}

// Refuse binary or mixed line endings instead of silently rewriting bytes.
export async function decodeFile(file) {
  if (file.size > 16 * 1024 * 1024) throw Error('File exceeds 16 MiB')
  const bytes = await file.arrayBuffer()
  const raw = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true}).decode(bytes)
  if (raw.includes('\0')) throw Error('Choose UTF-8 text')
  const bom = raw.startsWith('\uFEFF') ? '\uFEFF' : ''
  const newlines = new Set(raw.match(/\r\n|\n|\r/g))
  if (newlines.size > 1) throw Error('Mixed line endings. Normalize before opening.')
  return {text: raw.slice(bom.length).replace(/\r\n?/g, '\n'), bom, eol: [...newlines][0] ?? '\n'}
}

export function encodeFile(doc, text) {
  return (doc.bom || '') + text.replaceAll('\n', doc.eol || '\n')
}

export function webURL(value) {
  const url = new URL(value, location.href)
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password) {
    throw Error('Use an HTTP(S) URL without embedded credentials')
  }
  url.hash = ''
  return url.href
}

export async function request(url, options = {}) {
  const response = await fetch(webURL(url), {
    credentials: 'omit', referrerPolicy: 'no-referrer', cache: 'no-store',
    redirect: 'error', signal: AbortSignal.timeout(30000), ...options
  })
  if (!response.ok) throw Error('HTTP ' + response.status)
  return response
}

export function strongETag(response) {
  const tag = response.headers.get('ETag')
  return /^"[^"]*"$/.test(tag || '') ? tag : null
}
