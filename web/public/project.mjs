// SPDX-License-Identifier: GPL-3.0-or-later
import {t} from './i18n.mjs'
import {decodeFile} from './storage.mjs'
import {message} from './ui.mjs'

// A directory selected through a file input yields read-only File objects.
// Build a tree of references and import individual texts only on demand.
export function importFolder(files) {
  const folder = name => ({name, kind: 'directory', children: new Map(),
    values() { return this.children.values() }})
  const root = folder(files[0].webkitRelativePath.split('/')[0])
  for (const file of files) {
    let dir = root
    for (const name of file.webkitRelativePath.split('/').slice(1, -1)) {
      if (!dir.children.has(name)) dir.children.set(name, folder(name))
      dir = dir.children.get(name)
    }
    dir.children.set(file.name, {kind: 'file', name: file.name, importOnly: true, getFile: () => file})
  }
  return root
}

async function *walk(folder, path, signal) {
  for await (const entry of folder.values()) {
    signal.throwIfAborted()
    const next = path + '/' + entry.name
    if (entry.kind === 'file') yield [next, entry]
    else if (entry.name !== '.git') yield *walk(entry, next, signal)
  }
}

// Read only on explicit project commands. Reuse dirty editor text instead
// of returning results from the on-disk copy of an open file.
export function project(mini, openLocal, lookup, goTo) {
  let folder, current
  function cancel() {
    current?.abort()
    current = null
  }
  async function scan(query) {
    if (!folder) throw Error(t('Open a local folder first'))
    cancel()
    const controller = current = new AbortController()
    const {signal} = controller
    const matches = new Map()
    let skipped = 0
    message('Searching ' + folder.name + ' · C-g cancels')
    try {
      for await (const [path, handle] of walk(folder, 'local:/' + folder.name, signal)) {
        if (!query) matches.set(path, {handle, path})
        else {
          let text = lookup(path)?.text
          if (text === undefined) {
            try {
              const file = await handle.getFile()
              if (file.size > 2 * 1024 * 1024) { ++skipped; continue }
              text = (await decodeFile(file)).text
            } catch { ++skipped; continue }
          }
          for (const [i, line] of text.split('\n').entries()) {
            const found = line.indexOf(query)
            if (found === -1) continue
            const context = line.slice(Math.max(0, found - 24), found + 76)
            matches.set(path + '  L' + (i + 1) + '   ' + context, {handle, path, at: i})
            if (matches.size === 500) break
          }
          if (matches.size === 500) break
        }
      }
      signal.throwIfAborted()
      const count = query && matches.size === 500 ? 'First 500' : matches.size
      message(count + ' results' + (skipped ? ' · ' + skipped + ' files skipped' : ''))
      if (matches.size) mini.ask(t('Project'), '', async key => {
        const {path, handle, at} = matches.get(key)
        const doc = await openLocal(await handle.getFile(), handle, path)
        if (at != null) goTo(doc, at)
      }, [...matches.keys()])
    } finally {
      if (current === controller) current = null
    }
  }
  return {
    setFolder(dir) { cancel(); folder = dir },
    cancel,
    find: () => scan(null),
    search: () => mini.ask(t('Find in project'), '', text => text && scan(text))
  }
}
