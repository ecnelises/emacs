// SPDX-License-Identifier: GPL-3.0-or-later
import createEngine from './engine.mjs'

export async function boot() {
  const wasm = await createEngine()
  const encoder = new TextEncoder()
  const decoder = new TextDecoder('utf-8', {fatal: true, ignoreBOM: true})
  function send(name, string, ...args) {
    const bytes = encoder.encode(string)
    const p = wasm._malloc(bytes.length + 1)
    if (!p) throw Error('Out of memory')
    try {
      wasm.HEAPU8.set(bytes, p)
      return wasm['_rev_' + name](...args, p, bytes.length)
    } finally {
      wasm._free(p)
    }
  }
  function output() {
    const p = wasm._rev_output()
    return decoder.decode(wasm.HEAPU8.subarray(p, p + wasm._rev_size()))
  }
  function read(id) {
    if (!wasm._rev_read(id)) throw Error('Buffer was closed')
    return output()
  }
  wasm._rev_boot()
  return function handle({op, id, a, b, text, request}) {
    switch (op) {
      case 'open': {
        const id = send('open', text)
        if (!id) throw Error('Invalid text')
        return {id}
      }
      case 'close': wasm._rev_close(id); return {}
      case 'read': return {text: read(id)}
      case 'edit':
        if (!send('edit', text, id, a, b)) throw Error('Invalid edit range')
        return {}
      case 'undo': case 'redo':
        return wasm._rev_history(id, op === 'redo') ? {text: read(id)} : {}
      case 'scheme': {
        const code = send('eval', JSON.stringify(request), id, a, b)
        if (!code) throw Error('Invalid selection or Scheme response')
        const reply = JSON.parse(output())
        if (code === 2) reply.text = read(id)
        return reply
      }
      default: throw Error('Unknown core operation')
    }
  }
}
