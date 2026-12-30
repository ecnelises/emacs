// SPDX-License-Identifier: GPL-3.0-or-later
import {boot} from './core.mjs'
const handle = await boot()
self.onmessage = ({data}) => {
  try {
    self.postMessage({seq: data.seq, result: handle(data)})
  } catch (e) {
    self.postMessage({seq: data.seq, error: String(e)})
  }
}
self.postMessage({ready: true})
