// SPDX-License-Identifier: GPL-3.0-or-later
export const $ = selector => document.querySelector(selector)
export function element(tag, text) {
  const node = document.createElement(tag)
  node.textContent = text
  return node
}
const paths = {
  home: 'M3 10 12 3l9 7v11h-7v-7h-4v7H3z',
  agenda: 'M3 5h18v16H3z M3 10h18 M8 3v4m8-4v4M7 14h3m4 0h3m-10 3h3',
  plus: 'M12 4v16M4 12h16',
  file: 'M5 3h9l5 5v13H5zM13 3v6h6',
  folder: 'M3 5h7l2 3h9v12H3zM3 11h18',
  settings: 'M3 6h4m4 0h10M3 18h10m4 0h4M9 3v6m6 6v6M3 12h18',
  prompt: 'm5 6 6 6-6 6m8 0h7',
  code: 'm7 6-5 6 5 6m10-12 5 6-5 6M14 3l-4 18',
  globe: 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M2 12h20M12 2q-9 10 0 20 9-10 0-20',
  rail: 'M3 4h18v16H3zM9 4v16',
  split: 'M3 4h18v16H3zM12 4v16',
  save: 'M4 3h12l5 5v13H4zM8 3v6h8V3M8 21v-7h9v7',
  undo: 'm9 5-6 6 6 6M3 11h10q8 0 8 8',
  redo: 'm15 5 6 6-6 6m6-6H11q-8 0-8 8',
  search: 'M17 10A7 7 0 1 1 3 10a7 7 0 1 1 14 0m-2 5 6 6',
  export: 'M12 3v12m-6-6 6-6 6 6M3 15v6h18v-6',
  close: 'M6 6l12 12M6 18 18 6',
  org: 'M3 6h3m4 0h11M6 12h3m4 0h8M6 18h3m4 0h8'
}
function vector(path) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', 'path')
  node.setAttribute('d', path)
  node.setAttribute('fill', 'none')
  node.setAttribute('stroke', 'currentColor')
  node.setAttribute('stroke-linecap', 'round')
  node.setAttribute('stroke-linejoin', 'round')
  return node
}
export function icon(button, name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  svg.setAttribute('viewBox', '0 0 24 24')
  svg.setAttribute('stroke-width', '1.65')
  svg.setAttribute('aria-hidden', 'true')
  svg.append(vector(paths[name]))
  button.prepend(svg)
}
export function decorate(parent) {
  parent.querySelectorAll('[data-icon]').forEach(el => icon(el, el.dataset.icon))
}
export function label(title, name, action, key) {
  const button = element('button', '')
  icon(button, name)
  button.append(element('span', title))
  if (key) button.append(element('kbd', key))
  button.onclick = action
  return button
}
export function landscape() {
  for (let i = 0; i <= 25; ++i) {
    const path = vector('M320 ' + (91 - i * 0.5) + ' C419 ' + (70 + 3 * i) +
      ' 448 ' + (166 - 6.3 * i) + ' 523 ' + (69 - 1.8 * i) +
      ' S617 ' + (131 - 4 * i) + ' 705 ' + (34 + 2.5 * i))
    path.setAttribute('opacity', String(0.25 + i / 70))
    $('#contours').append(path)
  }
}
export function message(value, error = false) {
  $('#notice').textContent = $('#notice').title = String(value)
  $('#notice').classList.toggle('error', error)
}
export function fail(e) {
  if (e.name !== 'AbortError') message(e.message || e, true)
}
export function attempt(fn) {
  return (...args) => Promise.resolve().then(() => fn(...args)).catch(fail)
}

// The text area owns composition. Only its committed value crosses the
// worker boundary. Both ends of the minimal splice must be scalar boundaries.
export function splice(before, after) {
  let a = 0, b = before.length, c = after.length
  while (a < b && a < c && before[a] === after[a]) ++a
  if (a && /[\uD800-\uDBFF]/.test(before[a - 1])) --a
  while (b > a && c > a && before[b - 1] === after[c - 1]) { --b; --c }
  if (b < before.length && /[\uDC00-\uDFFF]/.test(before[b])) { ++b; ++c }
  return {a, b, text: after.slice(a, c)}
}
export function scalarOffset(text, n) {
  let i = 0
  for (let j = 0; j < n && i < text.length; ++j) i += text.codePointAt(i) > 0xffff ? 2 : 1
  return i
}
export function binding(e) {
  if (e.isComposing || e.keyCode === 229 || ['Control', 'Shift', 'Alt', 'Meta'].includes(e.key)) return ''
  if (e.altKey && e.code === 'Semicolon' && e.shiftKey) return 'M-:'
  if (e.altKey && e.code === 'KeyX') return 'M-x'
  if (e.altKey && e.shiftKey && e.code === 'Comma') return 'M-<'
  if (e.altKey && e.shiftKey && e.code === 'Period') return 'M->'
  if (e.ctrlKey || e.metaKey || e.altKey) {
    const mod = e.ctrlKey ? 'C-' : e.metaKey ? 's-' : 'M-'
    return mod + (e.shiftKey ? 'S-' : '') + e.key.toLowerCase()
  }
  return e.key
}

export function minibuffer(restore) {
  const answer = $('#answer'), choices = $('#choices')
  let submit, options = [], index, filtered, freeText
  function finish() {
    $('#mini').hidden = choices.hidden = true
    submit = null
    answer.blur()
    restore()
  }
  function suggest() {
    const query = answer.value.toLowerCase()
    filtered = options.filter(s => s.toLowerCase().includes(query)).slice(0, 100)
    choices.hidden = !filtered.length
    choices.replaceChildren()
    filtered.forEach((option, i) => {
      const button = element('button', option)
      button.type = 'button'
      button.classList.toggle('chosen', i === index)
      button.onmousedown = e => e.preventDefault()
      button.onclick = () => choose(option)
      choices.append(button)
    })
    choices.querySelector('.chosen')?.scrollIntoView({block: 'nearest'})
  }
  function choose(text) {
    const done = submit
    finish()
    if (done) attempt(done)(text)
  }
  answer.oninput = () => { index = 0; suggest() }
  answer.onkeydown = e => {
    if (e.isComposing || e.keyCode === 229) return
    if (e.key === 'Escape' || (e.ctrlKey && e.key === 'g')) {
      e.preventDefault()
      finish()
    } else if (filtered.length && ['Tab', 'ArrowDown', 'ArrowUp'].includes(e.key)) {
      e.preventDefault()
      if (e.key === 'Tab') answer.value = filtered[index]
      index = e.key === 'Tab' ? 0 : (index + (e.key === 'ArrowDown' ? 1 : -1) + filtered.length) % filtered.length
      suggest()
    }
  }
  $('#mini').onsubmit = e => {
    e.preventDefault()
    choose(freeText || filtered.includes(answer.value) ? answer.value : filtered[index] || answer.value)
  }
  return {
    ask(label, initial, fn, values = [], allowText = !values.length) {
      submit = fn
      options = values
      freeText = allowText
      index = 0
      $('#label').textContent = label
      $('#mini').hidden = false
      answer.value = initial
      answer.focus()
      answer.setSelectionRange(initial.length, initial.length)
      suggest()
    },
    finish
  }
}
