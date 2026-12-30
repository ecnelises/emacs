// SPDX-License-Identifier: GPL-3.0-or-later
// Textarea ranges are UTF-16. Walk actual grapheme boundaries within a
// line for motion so C-f and C-b don't stop inside a composed emoji.
export function editing(ensureEditor, cursor, insert) {
  let killed = ''
  const segmenter = new Intl.Segmenter(undefined, {granularity: 'grapheme'})
  function move(direction) {
    const pane = ensureEditor()
    const {area, doc: {text}} = pane
    const p = area.selectionDirection === 'backward' ? area.selectionStart : area.selectionEnd
    const start = p ? text.lastIndexOf('\n', p - 1) + 1 : 0
    const nl = text.indexOf('\n', p)
    const end = nl === -1 ? text.length : nl
    const target = {home: start, end, first: 0, last: text.length}
    if (direction === 'forward' || direction === 'backward') {
      const fwd = direction === 'forward'
      let offset = fwd ? Math.min(p + 1, text.length) : Math.max(p - 1, 0)
      if (fwd ? p < end : p > start) {
        const segments = segmenter.segment(text.slice(start, end))
        const part = segments.containing(p - start - (fwd ? 0 : 1))
        offset = start + part.index + (fwd ? part.segment.length : 0)
      }
      target[direction] = offset
    }
    if (direction === 'kill') {
      if (area.selectionStart === area.selectionEnd) cursor(pane, p, p === end ? p + 1 : end)
      killed = text.slice(area.selectionStart, area.selectionEnd)
      if (killed) insert('')
    } else if (direction === 'all') cursor(pane, 0, text.length)
    else cursor(pane, target[direction], target[direction], true)
  }
  return {
    'beginning-of-line': () => move('home'),
    'end-of-line': () => move('end'),
    'beginning-of-buffer': () => move('first'),
    'end-of-buffer': () => move('last'),
    'forward-char': () => move('forward'),
    'backward-char': () => move('backward'),
    'mark-whole-buffer': () => move('all'),
    'kill-line': () => move('kill'),
    'yank': () => { if (killed) insert(killed) }
  }
}
