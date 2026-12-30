// SPDX-License-Identifier: GPL-3.0-or-later
const zh = {
  'Language': '语言', 'Workspace': '工作区', 'WORKSPACE': '工作区', 'Workbench': '工作台',
  'Agenda': '日程', 'Capture': '快速记录', 'Buffers': '缓冲区', 'New buffer': '新建缓冲区',
  'Learn Scheme': '学习 Scheme', 'Edit init.scm': '编辑 init.scm', 'Toggle sidebar': '切换侧边栏',
  'Run command': '运行命令', 'Evaluate Scheme': '执行 Scheme', 'Eval': '执行',
  'Split right': '向右分屏', 'Save': '保存', 'Starting Chez Scheme…': '正在启动 Chez Scheme…',
  'Start': '开始', 'Open file': '打开文件', 'Open folder': '打开文件夹',
  'Open URL or path': '打开网址或路径', 'Continue': '继续编辑',
  'Make your first command': '编写第一条命令',
  'Try a theme, wrap a selection and bind a key.': '试用主题，为选区加上书名号并绑定快捷键。',
  'Private files stay in this browser. Export important work before clearing site data.':
    '私有文件保存在此浏览器中。清除网站数据前，请导出重要文件。',
  'Open tasks in your Org buffers': 'Org 缓冲区中未完成的任务', 'Capture a task': '记录任务',
  'Preview': '预览', 'Undo': '撤销', 'Redo': '重做', 'Search': '搜索', 'Export file': '导出文件',
  'Keep only this pane': '只保留当前窗口', 'Buffer': '缓冲区', 'Text': '文本',
  'Offline': '离线', 'Offline ready': '离线可用', 'Unsaved changes': '更改尚未保存',
  'Draft not saved. Export a copy.': '草稿未保存。请导出副本。',
  'Next state': '下一状态', 'No open tasks. Use Capture to add one.': '暂无待办任务，可通过快速记录添加。',
  'Open an Org file first': '请先打开 Org 文件', 'Buffer changed. Try again.': '缓冲区已更改，请重试。',
  'Capture TODO': '记录待办', 'Finish the current edit first': '请先完成当前编辑',
  'Captured in inbox.org · C-x C-s to save': '已记入 inbox.org · 按 C-x C-s 保存',
  'No match': '没有匹配项', 'Wrapped': '已回到开头', 'Found': '已找到',
  'Export requested · buffer unchanged': '已请求导出 · 缓冲区未更改',
  'No strong ETag · export edits to save a copy': '缺少强 ETag · 请导出副本',
  'Saving requires a strong ETag. Use Export.': '保存需要强 ETag。请使用导出。',
  'Changed on disk or server. Compare the incoming copy, then save the original again.':
    '磁盘或服务器上的文件已更改。请对比新副本，然后重新保存原文件。',
  'Reviewed the incoming copy? Replace that version with this buffer?': '已检查新副本并确认用当前缓冲区覆盖该版本？',
  'Run this saved init.scm on future launches? Only enable trusted code.': '以后启动时运行已保存的 init.scm？仅启用可信代码。',
  'Storage unavailable': '存储不可用', 'Settings loaded': '已加载配置',
  'Preview active · C-c , R reload saved settings': '预览已生效 · 按 C-c , R 重新加载配置',
  'Open Learn Scheme or Edit init.scm': '请打开学习 Scheme 或编辑 init.scm',
  'Run trusted Scheme? Type yes': '运行可信的 Scheme 代码？输入 yes', 'Cancelled': '已取消',
  'Restore the last working source in this buffer? C-x u undoes this edit.': '恢复此缓冲区上次可用的代码？按 C-x u 撤销。',
  'Run the saved init.scm once?': '运行一次已保存的 init.scm？',
  'Find file or URL': '查找文件或网址', 'Evaluate the selected Scheme code?': '执行选中的 Scheme 代码？',
  'Key sequence': '按键序列', 'Quit': '已退出', 'Editor is still starting': '编辑器正在启动',
  'Safe mode · skipped startup profile': '安全模式 · 已跳过启动配置',
  'Private storage unavailable. Export before closing.': '私有存储不可用。请在关闭前导出。',
  'M-x commands   ·   M-: evaluate Scheme': 'M-x 运行命令   ·   M-: 执行 Scheme',
  'Saved ': '已保存 ', ' · newer edits remain': ' · 仍有未保存的更改',
  'Storage unavailable. Export before closing.': '存储不可用。请在关闭前导出。',
  'Browser storage unavailable. Use Export.': '浏览器存储不可用。请使用导出。',
  'Buffer changed. Export a copy and reload.': '缓冲区已更改。请导出副本并重新加载。',
  'Find in project': '在项目中查找', 'Project': '项目', 'Desktop file': '桌面端文件',
  'Open a local folder first': '请先打开本地文件夹',
  'No changes to propose': '没有可提交的更改',
  'Proposal sent · accept and save in the desktop editor': '已发送提案 · 请在桌面端接受并保存',
  'First open a file with M-x connect-editor': '请先通过 M-x connect-editor 打开文件',
  'Desktop buffer changed. Reconnect and review the new version.': '桌面端缓冲区已更改。请重新连接并检查新版本。',
  'Git HEAD · read from the shared repository': 'Git HEAD · 已从共享仓库读取',
  'Local copy · M-x propose-edits for review · M-x git-show-head to compare':
    '本地副本 · M-x propose-edits 请求审阅 · M-x git-show-head 对比',
  '(insert! "Hello from Chez Scheme in the browser!")': '(insert! "你好，来自浏览器中的 Chez Scheme！")'
}
const key = 'rev.ui-language'
export let language = 'en'
try { if (localStorage.getItem(key) === 'zh-CN') language = 'zh-CN' } catch {}
export function chooseLanguage(value) {
  language = value === 'zh-CN' ? value : 'en'
  try { localStorage.setItem(key, language) } catch {}
}
export function t(english) {
  return language === 'zh-CN' && Object.hasOwn(zh, english) ? zh[english] : english
}

// Capture only the original static controls, before inserting user data.
export function localize(root) {
  const render = []
  for (const el of root.querySelectorAll('*')) {
    for (const attr of ['title', 'aria-label']) {
      const id = el.getAttribute(attr)
      if (id) render.push(() => el.setAttribute(attr, t(id)))
    }
    for (const node of el.childNodes) {
      if (node.nodeType !== Node.TEXT_NODE) continue
      const text = node.data, id = text.trim()
      if (Object.hasOwn(zh, id)) render.push(() => { node.data = text.replace(id, t(id)) })
    }
  }
  const update = () => render.forEach(fn => fn())
  update()
  return update
}
