// SPDX-License-Identifier: GPL-3.0-or-later
import {t} from './i18n.mjs'
// Only these operations are available on the opt-in loopback transport.
import {request} from './storage.mjs'
import {nameOf} from './buffers.mjs'
import {message} from './ui.mjs'

async function rpc(action, args = {}) {
  try {
    const response = await request('./_rev', {
      method: 'POST', headers: {'Content-Type': 'application/json', 'X-Rev-Web': '1'},
      body: JSON.stringify({action, ...args})
    })
    return await response.json()
  } catch (error) {
    if (error.message === 'HTTP 409') throw Error(t('Desktop buffer changed. Reconnect and review the new version.'))
    if (error.message === 'HTTP 404') throw Error('Start web/serve.py with --socket and --share to connect')
    throw error
  }
}
export async function connectEditor(mini, openCopy) {
  const {files} = await rpc('list')
  const choices = new Map(files.map((item, i) => [(i + 1) + ' · ' + item.name, item]))
  mini.ask(t('Desktop file'), '', async name => {
    const {id, name: file} = choices.get(name)
    const {text, revision} = await rpc('read', {id})
    await openCopy(file, text, {desktop: {id, revision, file, text}})
    message(t('Local copy · M-x propose-edits for review · M-x git-show-head to compare'))
  }, [...choices.keys()])
}
function shared(doc) {
  if (!doc.desktop) throw Error(t('First open a file with M-x connect-editor'))
  return doc.desktop
}
export async function propose(doc) {
  const {id, file, revision, text} = shared(doc)
  if (text === doc.text) throw Error(t('No changes to propose'))
  if (!confirm('Send changes to ' + file + ' for review in the desktop editor?')) return
  await rpc('propose', {id, revision, text: doc.text})
  message(t('Proposal sent · accept and save in the desktop editor'))
}
export async function gitHead(doc, split, openCopy) {
  const {id} = shared(doc)
  const {text} = await rpc('head', {id})
  split(false)
  await openCopy('HEAD-' + nameOf(doc.path), text)
  message(t('Git HEAD · read from the shared repository'))
}
