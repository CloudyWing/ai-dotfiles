import { expect, mock, test } from 'claude-code/testing'
import type { Board, BoardAttentionItem, BoardRow, CleanupItem, CleanupPlan, SectionState } from '../types'
import type { Engine, On } from 'claude-code'
import { DIVIDER_SVG, FOOTER_STACK_BELOW_COLUMNS, LIGHT_DIVIDER_SVG, KPI_CAPTION_MIN_COLUMNS, buildBoard } from '../hooks/board/board'
import { BADGE_BG, DISABLED_TEXT, NEUTRAL_BADGE_BG, TONE_BG } from '../hooks/board/common'
import { buttonTier } from '../hooks/board/buttons'
import type { ButtonTier } from '../hooks/board/buttons'
import { antigravityRow } from '../hooks/board/quota'
import { SELF_SESSION_TIMEOUT_MS } from '../hooks/board/sessions'
import { notify } from '../hooks/register'

const PANE = {
  plugin: 'line-status-board', component: 'Pane', requestId: 'line-status-board',
  props: { title: '工作總覽', isFocused: false, bodyColumns: 40, placement: 'dock', scroll: { offset: 0, bodyRows: 20 }, view: {} }
} as const
const row: BoardRow = { name: 'item', tag: '', right: '', rightShrink: false, dot: 'inactive', detail: null, bar: null, tone: 'normal', isCurrent: false, link: null, login: null }
const section = (rows: BoardRow[] = [{ ...row }]) => ({ rows, total: rows.length, errorMessage: null })
const endedItem = (name: string, abnormal = false, runCount = 1) => ({ row: { ...row, name }, abnormal, runCount })
const endedOf = (items = [endedItem('ended-row', false, 3)]) => ({ items, totalRuns: items.reduce((sum, item) => sum + item.runCount, 0), abnormalRuns: items.filter(item => item.abnormal).reduce((sum, item) => sum + item.runCount, 0), note: null, errorMessage: null })
const snapshot: Board = {
  summary: { attention: 0, attentionTone: null, runningSessions: 1, runningDispatches: 0, executors: { usable: 1, total: 1, codexAllDown: false, recoveryMs: null }, cacheHitPercent: null },
  attention: [],
  sections: {
    running: section([{ ...row, dot: 'success', tag: 'line-one', right: '剛剛' }]),
    lines: section(),
    stalledLines: section([]),
    executors: section([{ ...row, name: 'account', tag: 'Codex', right: '可用' }]),
    quotaAccounts: section([{ ...row, name: 'account', tag: 'Codex', dot: 'warning', right: '剩 40%', bar: { percent: 40, tone: 'warning', window: '5 小時' }, detail: [{ text: '5 小時 · 週 ', tone: 'normal' }, { text: '28%', tone: 'warning' }] }]),
    closedLines: section([{ ...row, name: 'closed-row' }]),
    workRoots: section([{ ...row, dot: 'warning', right: 'main', rightShrink: true, isCurrent: true, detail: [{ text: '3', tone: 'warning' }, { text: ' 未 commit', tone: 'normal' }] }])
  },
  ended: endedOf(),
  currentLabel: null,
  scannedRoots: ['C:\\repo'],
  waitingCount: 0,
  dispatchDetail: null,
  errorMessage: null
}
const snapshotAnswer = (value: Board | null, shape = 'snapshot-12') => ({ value: { value: { shape, value }, version: 1 } })
const sectionKey = 'section-state'
const expandAll: Record<string, SectionState> = { [sectionKey]: { running: false, lines: false, stalledLines: false, executors: false } }
type Mounted = Awaited<ReturnType<Engine['ui']['mount']>>
// 子畫面的入口只在總覽畫面；已停在子畫面時不重複進入。
const openSubview = async (ui: Mounted, id: string) => { if (await ui.find({ type: 'Button', key: `open-${id}` })) await ui.press({ key: `open-${id}` }) }
const backToOverview = async (ui: Mounted) => { if (await ui.find({ type: 'Button', key: 'back-overview' })) await ui.press({ key: 'back-overview' }) }
const standardKeys = /^(copy-dispatch|cleanup-open|refresh|back-overview|copy-diagnostic|cleanup-relist|cleanup-cancel|cleanup-close|cleanup-retry|copy-login-.+|attention-open-.+|cleanup-mark-.+|cleanup-unmark-.+)$/
const primaryKeys = /^(cleanup-confirm|quota-requery)$/
// 畫面上的每顆按鈕屬於三層級之一，層級由 key 決定；錯誤卡的 refresh 是主要層級，頁尾的 refresh 是一般層級。
async function expectButtonTiers(ui: Mounted, errorCard = false): Promise<void> {
  const buttons = await ui.findAll({ type: 'Button' })
  expect(buttons.length).toBeGreaterThan(0)
  for (const item of buttons) {
    const key = String(item.key)
    const expected: ButtonTier = (errorCard && key === 'refresh') || primaryKeys.test(key) ? 'primary' : standardKeys.test(key) ? 'standard' : 'text'
    expect([key, buttonTier(item.props)]).toEqual([key, expected])
    if (expected === 'text') expect([key, await ui.find({ type: 'Text', text: String(item.props.label) }) === undefined]).toEqual([key, false])
    else expect([key, item.props.dimColor]).toEqual([key, undefined])
    if (expected === 'standard') expect([key, item.props.plain]).toEqual([key, undefined])
  }
}
const keysOf = async (ui: { findAll: (query: { type: string }) => Promise<{ key?: string | null }[]> }, type: string) => (await ui.findAll({ type })).map(item => item.key)

const loginText = '$env:CODEX_HOME = "C:\\Users\\X\\.codex-a"; codex login; Remove-Item Env:CODEX_HOME'
const loginRow: BoardRow = { ...row, name: 'account', tag: 'Codex', right: '登入失效', dot: 'error', tone: 'error', login: { account: 'account', command: loginText } }
const loginSnapshot: Board = { ...snapshot, sections: { ...snapshot.sections, executors: section([loginRow]) } }

test('P7 phase 4 opens only Desktop Session rows through process fallback', async ($, on) => {
  mock.store(on, expandAll)
  const link = 'claude://claude.ai/epitaxy/local_123'
  const linked: Board = {
    ...snapshot,
    sections: {
      ...snapshot.sections,
      running: section([{ ...row, name: 'linked session', link }, { ...row, name: 'plain session' }]),
      executors: section([{ ...row, name: 'quota row', link }]),
      lines: section([{ ...row, name: 'line row', link }]),
      workRoots: section([{ ...row, name: 'root row', link }])
    }
  }
  const calls: string[][] = []
  const toasts: string[] = []
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(linked) : next(e))
  on('process.run', (_, e) => { calls.push([...e.argv]); return { value: result('', 1) } })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  const desktop = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await desktop.findAll({ type: 'Link' })).length).toBe(0)
  expect(await desktop.find({ type: 'Button', key: 'session-open-0' })).not.toBe(undefined)
  expect(await desktop.find({ type: 'Button', key: 'session-open-1' })).toBe(undefined)
  await desktop.press({ key: 'session-open-0' })
  expect(calls).toEqual([['explorer.exe', link]])
  expect(toasts).toEqual([])
  for (const name of ['plain session', 'quota row', 'line row']) expect(await desktop.find({ type: 'Text', text: name })).not.toBe(undefined)
  expect(await desktop.find({ type: 'Text', text: 'root row' })).toBe(undefined)
  await desktop.press({ key: 'open-workRoots' })
  expect(await desktop.find({ type: 'Text', text: 'root row' })).not.toBe(undefined)
  await desktop.press({ key: 'back-overview' })
  await desktop.unmount()
  for (const surface of ['terminal', 'mobile', 'vscode'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect((await ui.findAll({ type: 'Link' })).length).toBe(0)
    expect(await ui.find({ type: 'Text', text: 'linked session' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: 'plain session' })).not.toBe(undefined)
    await ui.unmount()
  }
})
test('P7 phase 4 process rejection shows a toast', async ($, on) => {
  mock.store(on)
  const linked: Board = { ...snapshot, sections: { ...snapshot.sections, running: section([{ ...row, link: 'claude://claude.ai/epitaxy/local_123' }]) } }
  const toasts: string[] = []
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(linked) : next(e))
  on('process.run', () => { throw new Error('process failed') })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'session-open-0' })
  expect(toasts).toEqual(['無法開啟 Session'])
  await ui.unmount()
})

test('P7 phase 2 login copy uses the active surface and reports success', async ($, on) => {
  mock.store(on)
  const calls: { text: string; surface?: string }[] = []
  const toasts: string[] = []
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(loginSnapshot) : next(e))
  on('ui.copy', (_, e) => { calls.push({ text: e.text, surface: e.surface }); return { value: { isCopied: true } } })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  for (const surface of ['desktop', 'terminal', 'mobile', 'vscode'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect(await ui.find({ type: 'Button', key: 'copy-login-account' })).not.toBe(undefined)
    await ui.press({ key: 'copy-login-account' })
    expect(await ui.find({ type: 'Text', text: loginText })).toBe(undefined)
    await ui.unmount()
  }
  expect(calls).toEqual(['desktop', 'terminal', 'mobile', 'vscode'].map(surface => ({ text: loginText, surface })))
  expect(toasts).toEqual(Array(4).fill('已複製 account 的登入命令'))
})
for (const failure of ['no-clipboard', 'reject'] as const) test(`P7 phase 2 copy ${failure} reveals the command`, async ($, on) => {
  mock.store(on)
  const toasts: string[] = []
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(loginSnapshot) : next(e))
  on('ui.copy', () => { if (failure === 'reject') throw new Error('copy failed'); return { value: { isCopied: false, reason: 'no-clipboard' } } })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'copy-login-account' })
  const command = await ui.find({ type: 'Text', text: loginText })
  expect(command?.props.mono).toBe(true)
  expect(toasts).toEqual([`無法複製（${failure === 'reject' ? 'no implementation for ui.copy' : failure}），已改顯示命令`])
  await ui.unmount()
})
test('P7 phase 2 invalid login path displays guidance without copy', async ($, on) => {
  mock.store(on)
  const invalid: Board = { ...loginSnapshot, sections: { ...loginSnapshot.sections, executors: section([{ ...row, login: { account: 'account', command: null } }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(invalid) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: 'CodexHome 路徑含特殊字元，請手動登入' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'copy-login-account' })).toBe(undefined)
  await ui.unmount()
})
test('P7 phase 2 previous snapshot shape is treated as absent', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot, 'snapshot-' + '7') : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Box', key: 'row-running-0' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '正在取得工作總覽資料…' })).not.toBe(undefined)
  await ui.unmount()
})

test('R1 desktop components and refresh', async ($, on) => {
  mock.store(on, expandAll)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  for (const id of ['running', 'lines', 'executors']) {
    expect(await ui.find({ type: 'Button', key: `toggle-${id}` })).not.toBe(undefined)
    expect(await ui.find({ type: 'Box', key: `row-${id}-0` })).not.toBe(undefined)
  }
  for (const id of ['quota', 'dispatchHistory', 'closedLines', 'workRoots']) expect(await ui.find({ type: 'Button', key: `open-${id}` })).not.toBe(undefined)
  expect((await ui.findAll({ type: 'Svg' })).some(item => /剩餘/.test(String(item.props.alt)))).toBe(false)
  expect(await ui.find({ type: 'Button', key: 'refresh' })).not.toBe(undefined)
  for (const [id, rowGroup] of [['quota', 'quotaAccounts'], ['dispatchHistory', 'endedDispatch'], ['closedLines', 'closedLines'], ['workRoots', 'workRoots']] as const) {
    await openSubview(ui, id)
    expect(await ui.find({ type: 'Box', key: `row-${rowGroup}-0` })).not.toBe(undefined)
    if (id === 'quota') expect((await ui.findAll({ type: 'Svg' })).some(item => /剩餘/.test(String(item.props.alt)))).toBe(true)
    await backToOverview(ui)
  }
  await ui.unmount()
})
test('R2 toggle persists and restores', async ($, on) => {
  let stored: unknown
  on('store.get', () => ({ value: stored }))
  on('store.set', ($, e) => { stored = e.value; return { value: undefined } })
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'toggle-lines' })
  expect(await ui.find({ type: 'Box', key: 'row-lines-0' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: /^進行中的工作線 .*▸$/ })).not.toBe(undefined)
  expect(stored).toEqual({ lines: true })
  await ui.press({ key: 'toggle-lines' })
  expect(await ui.find({ type: 'Box', key: 'row-lines-0' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: /^進行中的工作線 .*▾$/ })).not.toBe(undefined)
  expect(stored).toEqual({ lines: false })
  await ui.unmount()
})
test('R2b opening a collapsed section writes an explicit false and keeps the other stored values', async ($, on) => {
  let stored: unknown = { executors: true }
  on('store.get', () => ({ value: stored }))
  on('store.set', ($, e) => { stored = e.value; return { value: undefined } })
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Box', key: 'row-executors-0' })).toBe(undefined)
  await ui.press({ key: 'toggle-executors' })
  expect(stored).toEqual({ executors: false })
  expect(await ui.find({ type: 'Box', key: 'row-executors-0' })).not.toBe(undefined)
  await ui.press({ key: 'toggle-lines' })
  expect(stored).toEqual({ executors: false, lines: true })
  await ui.unmount()
})
test('R3 stored collapse on new session', async ($, on) => {
  mock.store(on, { [sectionKey]: { executors: true } })
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Box', key: 'row-executors-0' })).toBe(undefined)
  for (const id of ['running', 'lines']) expect(await ui.find({ type: 'Box', key: `row-${id}-0` })).not.toBe(undefined)
  for (const id of ['quotaAccounts', 'endedDispatch', 'closedLines', 'workRoots']) expect(await ui.find({ type: 'Box', key: `row-${id}-0` })).toBe(undefined)
  await ui.unmount()
})
for (const [label, value] of [['missing', undefined], ['string', 'x'], ['array', ['bogus']], ['object', {}], ['unknown keys', { bogus: true }], ['non boolean', { running: 'yes', executors: 1 }]] as const) {
  test(`R4 invalid store ${label} falls back to the default expanded set`, async ($, on) => {
    mock.store(on, value === undefined ? {} : { [sectionKey]: value })
    on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
    const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
    for (const id of ['running', 'lines', 'executors']) expect(await ui.find({ type: 'Box', key: `row-${id}-0` })).not.toBe(undefined)
    for (const id of ['quotaAccounts', 'endedDispatch', 'closedLines', 'workRoots']) expect(await ui.find({ type: 'Box', key: `row-${id}-0` })).toBe(undefined)
    await ui.unmount()
  })
}
test('R5 non desktop uses text bars', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  for (const surface of ['terminal', 'mobile'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect(await ui.find({ type: 'Svg' })).toBe(undefined)
    expect(await ui.find({ type: 'Text', text: /[█░]/ })).toBe(undefined)
    expect((await ui.findAll({ type: 'Text', text: /^─+$/ })).length).toBe(1)
    await openSubview(ui, 'quota')
    expect(await ui.find({ type: 'Svg' })).toBe(undefined)
    expect(await ui.find({ type: 'Text', text: /[█░]/ })).not.toBe(undefined)
    await backToOverview(ui)
    await ui.unmount()
  }
})
test('R6 no old header or extra buttons', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  for (const surface of ['desktop', 'terminal', 'mobile', 'vscode'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect(await ui.find({ type: 'Text', text: /Session（|● 執行中/ })).toBe(undefined)
    expect((await ui.findAll({ type: 'Button' })).length).toBe(9)
    await ui.unmount()
  }
})
test('R10 R11 section order, default collapse and titles', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await keysOf(ui, 'Button')).toEqual(['toggle-executors', 'open-quota', 'toggle-running', 'toggle-lines', 'open-dispatchHistory', 'open-closedLines', 'open-workRoots', 'cleanup-open', 'refresh'])
  for (const title of ['Session 與派工 1 項 ▾', '進行中的工作線 1 條 ▾', '執行者狀態 1 個 ▾', '派工歷史 3 筆 ›', '已結束的線 1 條 ›', '工作目錄 1 個 ›']) expect(await ui.find({ type: 'Text', text: title })).not.toBe(undefined)
  for (const id of ['running', 'lines', 'executors']) expect(await ui.find({ type: 'Box', key: `row-${id}-0` })).not.toBe(undefined)
  for (const id of ['quotaAccounts', 'endedDispatch', 'closedLines', 'workRoots']) expect(await ui.find({ type: 'Box', key: `row-${id}-0` })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: /^停擺的線/ })).toBe(undefined)
  expect(await ui.find({ type: 'Box', key: 'row-stalledLines-0' })).toBe(undefined)
  expect((await keysOf(ui, 'Box')).filter(key => String(key).startsWith('section-'))).toEqual(['section-executors', 'section-running', 'section-lines'])
  expect((await ui.findAll({ type: 'Svg' })).filter(x => x.props.alt === '分隔線').length).toBe(3)
  await ui.unmount()
})
test('R10c stalled lines get their own collapsible section after the active lines', async ($, on) => {
  let stored: unknown
  on('store.get', () => ({ value: stored }))
  on('store.set', ($, e) => { stored = e.value; return { value: undefined } })
  const stalled: Board = { ...snapshot, sections: { ...snapshot.sections, stalledLines: section([{ ...row, name: 'stalled-row' }, { ...row, name: 'stalled-row-2' }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(stalled) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await keysOf(ui, 'Button')).toEqual(['toggle-executors', 'open-quota', 'toggle-running', 'toggle-lines', 'toggle-stalledLines', 'open-dispatchHistory', 'open-closedLines', 'open-workRoots', 'cleanup-open', 'refresh'])
  expect(await ui.find({ type: 'Text', text: '停擺的線 2 條 ▾' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Box', key: 'row-stalledLines-0' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'stalled-row' })).not.toBe(undefined)
  const stalledDividers = (await ui.findAll({ type: 'Svg' })).filter(x => x.props.alt === '分隔線')
  expect(stalledDividers.length).toBe(4)
  expect([stalledDividers.filter(x => x.props.source === LIGHT_DIVIDER_SVG).length, stalledDividers.filter(x => x.props.source === DIVIDER_SVG).length]).toEqual([3, 1])
  expect(await ui.find({ type: 'Text', text: '已結束的線 1 條 ›' })).not.toBe(undefined)
  await ui.press({ key: 'toggle-stalledLines' })
  expect(stored).toEqual({ stalledLines: true })
  expect(await ui.find({ type: 'Box', key: 'row-stalledLines-0' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '停擺的線 2 條 ▸' })).not.toBe(undefined)
  await ui.press({ key: 'toggle-stalledLines' })
  expect(stored).toEqual({ stalledLines: false })
  expect(await ui.find({ type: 'Box', key: 'row-stalledLines-0' })).not.toBe(undefined)
  await ui.unmount()
})
test('R10d the closed lines subview is titled for ended lines only and does not list stalled lines', async ($, on) => {
  mock.store(on)
  const stalled: Board = { ...snapshot, sections: { ...snapshot.sections, stalledLines: section([{ ...row, name: 'stalled-row' }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(stalled) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(ui, 'closedLines')
  expect(await ui.find({ type: 'Text', text: '已結束的線 1 條' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'closed-row' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'stalled-row' })).toBe(undefined)
  expect(await ui.find({ type: 'Box', key: 'row-stalledLines-0' })).toBe(undefined)
  await ui.unmount()
})
test('R10b section titles show both numbers when only part of the rows is listed', async ($, on) => {
  mock.store(on)
  const partial: Board = { ...snapshot, sections: { ...snapshot.sections, running: { ...section(), total: 4 } } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(partial) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: 'Session 與派工 顯示 1 項，共 4 項 ▾' })).not.toBe(undefined)
  await ui.unmount()
})
test('R11b empty states say why and what to do next', async ($, on) => {
  const none = { rows: [], total: 0, errorMessage: null }
  mock.store(on, expandAll)
  const empty: Board = { ...snapshot, summary: { ...snapshot.summary, runningSessions: 0, executors: null }, sections: { running: none, lines: none, stalledLines: none, executors: none, quotaAccounts: none, closedLines: none, workRoots: none }, ended: endedOf([]) }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(empty) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  for (const text of [
    '目前沒有執行中的 Session 或派工，也沒有最近 24 小時有活動的 Session，較舊的 Session 不列出。開始工作或派工後會列在這裡。',
    '最近 24 小時沒有活動的工作線，較早的線列在「停擺的線」與「已結束的線」。',
    '沒有 Codex 帳號資料，請確認派工帳號已登記。'
  ]) {
    const found = await ui.find({ type: 'Text', text })
    expect(found).not.toBe(undefined)
    expect(found?.props.size).toBe('caption')
  }
  for (const [id, text] of [
    ['quota', '沒有 Codex 帳號資料，請確認派工帳號已登記。'],
    ['dispatchHistory', '還沒有已結束的派工，派工完成後會列在這裡。'],
    ['closedLines', '最近 30 天內沒有已結束的線。'],
    ['workRoots', '沒有可掃描的工作目錄，請確認「掃描位置」設定。']
  ] as const) {
    await openSubview(ui, id)
    const found = await ui.find({ type: 'Text', text })
    expect(found).not.toBe(undefined)
    expect(found?.props.size).toBe('caption')
    await backToOverview(ui)
  }
  await openSubview(ui, 'dispatchHistory')
  expect(await ui.find({ type: 'Button', key: 'ended-filter-all' })).toBe(undefined)
  await ui.unmount()
})
test('R11c executors section with only the Antigravity row does not show the empty Codex state', async ($, on) => {
  const idleRow = antigravityRow({ Name: 'agy', Platform: 'antigravity', Unsupported: [] }, new Date('2026-11-16T12:00:00Z'))
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer({ ...snapshot, sections: { ...snapshot.sections, executors: section([idleRow]) } }) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '沒有 Codex 帳號資料，請確認派工帳號已登記。' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'Antigravity' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '尚未派工' })).not.toBe(undefined)
  await ui.unmount()
})
test('R12 R13 dot and number colours', async ($, on) => {
  mock.store(on, expandAll)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.findAll({ type: 'Text', text: /^●$/ })).map(x => x.props.color)).toEqual(['inactive', 'success', 'inactive'])
  await openSubview(ui, 'workRoots')
  expect((await ui.findAll({ type: 'Text', text: /^●$/ })).map(x => x.props.color)).toEqual(['warning'])
  expect((await ui.findAll({ type: 'Text' })).some(x => x.text === '3' && x.props.color === 'warning')).toBe(true)
  expect((await ui.findAll({ type: 'Text' })).some(x => x.text === ' 未 commit' && x.props.dimColor === true)).toBe(true)
  await backToOverview(ui)
  await openSubview(ui, 'quota')
  expect((await ui.findAll({ type: 'Text', text: /^●$/ })).map(x => x.props.color)).toEqual(['warning'])
  expect((await ui.findAll({ type: 'Text' })).some(x => x.text === '28%' && x.props.color === 'warning')).toBe(true)
  await ui.unmount()
})
test('R14 R15 dividers and icons', async ($, on) => {
  mock.store(on, expandAll)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const svg = await ui.findAll({ type: 'Svg' })
  expect(svg[0].props.alt).toBe('額度圖示')
  const dividers = svg.filter(x => x.props.alt === '分隔線')
  expect(dividers.length).toBe(3)
  expect(dividers.every(x => x.props.height === 1 && x.props.width === undefined)).toBe(true)
  for (const [alt, count] of [['Session 圖示', 1], ['派工圖示', 1], ['額度圖示', 1], ['工作線圖示', 2], ['工作目錄圖示', 1]] as const) {
    const icons = svg.filter(x => x.props.alt === alt)
    expect(icons.length).toBe(count)
    expect(icons[0].props.width).toBe(14)
    expect(icons[0].props.height).toBe(14)
  }
  await ui.unmount()
  for (const surface of ['terminal', 'mobile'] as const) {
    const other = await $.ui.mount({ ...PANE, surface })
    expect((await other.findAll({ type: 'Svg' })).length).toBe(0)
    expect((await other.findAll({ type: 'Text', text: /^─+$/ })).map(x => x.text?.length)).toEqual([40])
    await other.unmount()
  }
})
test('R16 layout shrink, padding and current background', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const boxes = await ui.findAll({ type: 'Box' })
  expect(boxes.find(x => x.text === '剛剛')?.props.flexShrink).toBe(0)
  expect(boxes.filter(x => x.props.flexShrink === 8).length).toBe(2)
  expect(boxes.some(x => x.props.flexShrink === 1)).toBe(true)
  expect(boxes.filter(x => x.props.paddingLeft === 'xs').length).toBe(3)
  expect(boxes.filter(x => x.props.paddingLeft === 2).length).toBe(0)
  expect((await ui.find({ type: 'Box', key: 'row-running-0' }))?.props.backgroundColor).toBe(undefined)
  await ui.unmount()
  const open = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(open, 'workRoots')
  expect((await open.find({ type: 'Box', key: 'row-workRoots-0' }))?.props.backgroundColor).toBe('#80808014')
  expect((await open.findAll({ type: 'Box' })).filter(x => x.props.flexShrink === 8).length).toBe(1)
  await open.unmount()
})
test('R17 the closed lines subview opens from the navigation row and writes nothing to the store', async ($, on) => {
  let stored: unknown = { running: true }
  on('store.get', () => ({ value: stored }))
  on('store.set', ($, e) => { stored = e.value; return { value: undefined } })
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '已結束的線 1 條 ›' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Box', key: 'row-closedLines-0' })).toBe(undefined)
  await ui.press({ key: 'open-closedLines' })
  expect(await ui.find({ type: 'Box', key: 'row-closedLines-0' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '超過 30 天沒有活動的線不列出' })).toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'back-overview' })).not.toBe(undefined)
  await ui.press({ key: 'back-overview' })
  expect(await ui.find({ type: 'Box', key: 'row-closedLines-0' })).toBe(undefined)
  expect(stored).toEqual({ running: true })
  await ui.unmount()
})
test('R17b the closed lines note shows under the rows', async ($, on) => {
  mock.store(on, expandAll)
  const noted: Board = { ...snapshot, sections: { ...snapshot.sections, closedLines: { ...snapshot.sections.closedLines, note: '超過 30 天沒有活動的線不列出' } } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(noted) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(ui, 'closedLines')
  expect((await ui.find({ type: 'Text', text: '超過 30 天沒有活動的線不列出' }))?.props.size).toBe('caption')
  await ui.unmount()
})
test('R19 line name dim tone', async ($, on) => {
  mock.store(on)
  const value: Board = { ...snapshot, sections: { ...snapshot.sections, lines: section([{ ...row, name: 'dim-line', tone: 'dim' }, { ...row, name: 'normal-line' }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(value) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: 'dim-line' }))?.props.dimColor).toBe(true)
  expect((await ui.find({ type: 'Text', text: 'normal-line' }))?.props.dimColor).toBe(false)
  await ui.unmount()
})
test('R20 note responds to body columns', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  for (const columns of [28, 27, undefined]) {
    const props = { ...PANE.props, bodyColumns: columns }
    const ui = await $.ui.mount({ ...PANE, props, surface: 'desktop' })
    expect(!!(await ui.find({ type: 'Text', text: 'line-one' }))).toBe(columns !== 27)
    expect(await ui.find({ type: 'Text', text: 'item' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: '剛剛' })).not.toBe(undefined)
    await ui.unmount()
  }
})
test('R21 stage label and subtitles use the agreed text sizes', async ($, on) => {
  mock.store(on)
  const value: Board = { ...snapshot, sections: { ...snapshot.sections, executors: section([]), lines: section([{ ...row, name: 'line', right: '開發中 · 1 天前', detail: [{ text: '第二階段', tone: 'normal' }] }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(value) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.findAll({ type: 'Text', text: '開發中 · 1 天前' }))[0].props.size).toBe('footnote')
  expect((await ui.find({ type: 'Text', text: /^進行中的工作線/ }))?.props.size).toBe('footnote')
  expect((await ui.find({ type: 'Text', text: '沒有 Codex 帳號資料，請確認派工帳號已登記。' }))?.props.size).toBe('caption')
  expect((await ui.findAll({ type: 'Text' })).some(item => item.props.size === 'caption' && item.text === '第二階段')).toBe(true)
  await ui.unmount()
})
test('R22 the main screen shows availability and the quota subview shows the remaining quota', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '剩 40%' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '可用' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '已結束的線 1 條 ›' })).not.toBe(undefined)
  await ui.press({ key: 'open-quota' })
  expect(await ui.find({ type: 'Text', text: '剩 40%' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '可用' })).toBe(undefined)
  await ui.unmount()
})

test('R23 quota row without a weekly window', async ($, on) => {
  mock.store(on)
  const noWeekly: Board = { ...snapshot, sections: { ...snapshot.sections, quotaAccounts: section([{ ...row, dot: 'warning', right: '剩 40%', bar: { percent: 40, tone: 'warning', window: '5 小時' }, detail: [{ text: '無週視窗', tone: 'normal' }] }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(noWeekly) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(ui, 'quota')
  expect(await ui.find({ type: 'Box', key: 'row-quotaAccounts-0' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '無週視窗' })).not.toBe(undefined)
  await ui.unmount()
})

test('R24 quota bar alt text follows the account window length', async ($, on) => {
  mock.store(on)
  const quota = [
    { Name: 'monthly', State: 'ok', PrimaryRemaining: 40, PrimaryWindowMinutes: 43200 },
    { Name: 'short', State: 'ok', PrimaryRemaining: 40, PrimaryWindowMinutes: 300, SecondaryRemaining: 70 },
    { Name: 'legacy', State: 'ok', PrimaryRemaining: 40 },
    { Name: 'unknown-level', State: 'ok', PrimaryWindowMinutes: 43200 }
  ]
  const built = buildBoard({ ok: true, value: { scannedRoots: [], lines: [], workRoots: [], quota, warnings: [] } }, { ok: true, value: [] }, new Date('2026-11-05T01:23:10Z'), null)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(built) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(ui, 'quota')
  const alts = (await ui.findAll({ type: 'Svg' })).map(item => String(item.props.alt)).filter(alt => /剩餘/.test(alt))
  expect(alts).toEqual(['30 天剩餘 40%', '5 小時剩餘 40%', '5 小時剩餘 40%', '30 天剩餘量未知'])
  await ui.unmount()
})

const attentionItems: BoardAttentionItem[] = [
  { id: 'session:local_1', category: 'Session', tone: 'warning', title: '等待中的 Session', badge: '等你同意', when: '2 分鐘前', detail: '工作線 line-one · 需要你同意工具使用', link: 'claude://claude.ai/epitaxy/local_1', login: null },
  { id: 'dispatch:k1', category: '派工', tone: 'error', title: 'line-a · 審查', badge: '逾時', when: '3 小時前開始', detail: '派工已超過時限', link: null, login: null },
  { id: 'account:account', category: '帳號', tone: 'error', title: 'account · 登入失效', badge: '需登入', when: '', detail: '登入憑證已失效，需重新登入才可派工', link: null, login: { account: 'account', command: loginText } },
  { id: 'permission:antigravity', category: '權限', tone: 'error', title: 'Antigravity · 權限設定不符', badge: '派工會被拒', when: '', detail: '全域允許規則不符規定，請移除不符規則後重新整理', link: null, login: null },
  { id: 'directory:c:\\repo', category: '目錄', tone: 'warning', title: 'repo', badge: '未提交改動', when: '', detail: '3 未 commit', link: null, login: null }
]
const withAttention: Board = { ...snapshot, summary: { ...snapshot.summary, attention: attentionItems.length }, attention: attentionItems }
test('Z5 the attention card follows the summary bar and lists one entry per category', async ($, on) => {
  mock.store(on)
  const calls: string[][] = []
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(withAttention) : next(e))
  on('process.run', (_, e) => { calls.push([...e.argv]); return { value: result('', 0) } })
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const order = (await keysOf(ui, 'Box')).filter(key => key === 'kpi' || key === 'attention' || key === 'section-running')
  expect(order).toEqual(['kpi', 'attention', 'section-running'])
  for (const item of attentionItems) expect(await ui.find({ type: 'Box', key: `attention-${item.id}` })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '需要你處理 5 項' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'copy-login-account' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'attention-open-dispatch:k1' })).toBe(undefined)
  await ui.press({ key: 'attention-open-session:local_1' })
  expect(calls).toEqual([['explorer.exe', 'claude://claude.ai/epitaxy/local_1']])
  await ui.unmount()
  const terminal = await $.ui.mount({ ...PANE, surface: 'terminal' })
  expect(await terminal.find({ type: 'Box', key: 'attention-session:local_1' })).not.toBe(undefined)
  expect(await terminal.find({ type: 'Button', key: 'attention-open-session:local_1' })).toBe(undefined)
  await terminal.unmount()
})
test('Z5 without attention items the card is absent and the running section follows the summary bar', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await keysOf(ui, 'Box')).filter(key => key === 'kpi' || key === 'attention' || key === 'section-running')).toEqual(['kpi', 'section-running'])
  await ui.unmount()
})
test('Z5 the summary bar hides its caption row below the narrow-pane threshold', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  for (const [columns, shown] of [[KPI_CAPTION_MIN_COLUMNS - 1, false], [KPI_CAPTION_MIN_COLUMNS, true], [undefined, true]] as const) {
    const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: columns }, surface: 'desktop' })
    expect(!!(await ui.find({ type: 'Text', text: '沒有待處理' }))).toBe(shown)
    expect(await ui.find({ type: 'Text', text: '待處理' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: '1 / 1' })).not.toBe(undefined)
    await ui.unmount()
  }
})
test('P7 the fourth summary cell shows the cache hit rate or no data and never prints 0.0% for missing data', async ($, on) => {
  mock.store(on)
  let current: Board = { ...snapshot, summary: { ...snapshot.summary, cacheHitPercent: 80 } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(current) : next(e))
  let ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '快取命中' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '80.0%' })).not.toBe(undefined)
  await ui.unmount()
  current = { ...snapshot, summary: { ...snapshot.summary, cacheHitPercent: null } }
  ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '快取命中' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '無資料' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '80.0%' })).toBe(undefined)
  expect((await ui.findAll({ type: 'Text' })).some(item => String(item.text).includes('0.0%'))).toBe(false)
  await ui.unmount()
})
test('P7 an active line row shows the dispatch token segment or the no-data text', async ($, on) => {
  mock.store(on)
  const withTokens: BoardRow = { ...row, name: 'line-token', extra: [{ text: '派工 token 輸入 1.2k・快取 800・輸出 50', tone: 'normal' }] }
  const withoutTokens: BoardRow = { ...row, name: 'line-plain', extra: [{ text: '派工 token 無資料', tone: 'normal' }] }
  const current: Board = { ...snapshot, sections: { ...snapshot.sections, lines: section([withTokens, withoutTokens]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(current) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const texts = (await ui.findAll({ type: 'Text' })).map(item => String(item.text))
  expect(texts.some(text => text.includes('派工 token 輸入 1.2k・快取 800・輸出 50'))).toBe(true)
  expect(texts.some(text => text.includes('派工 token 無資料'))).toBe(true)
  await ui.unmount()
})
test('Z5 the loading card shows while the board is absent and cleanup is disabled', async ($, on) => {
  mock.store(on)
  for (const surface of ['desktop', 'terminal'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect(await ui.find({ type: 'Text', text: '正在取得工作總覽資料…' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: '正在掃描執行中的 Session、工作線、派工紀錄與執行者額度。' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'cleanup-open' })).toBe(undefined)
    expect(await ui.find({ type: 'Text', text: '清理…' })).not.toBe(undefined)
    expect((await ui.find({ type: 'Text', text: '清理…' }))?.props.color).toBe(DISABLED_TEXT)
    expect(await ui.find({ type: 'Text', text: '尚未取得掃描範圍，暫不可清理' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'refresh' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'toggle-running' })).toBe(undefined)
    expect((await ui.findAll({ type: 'Svg' })).length).toBe(surface === 'desktop' ? 1 : 0)
    await ui.unmount()
  }
})
test('Z5 the error card keeps the raw error off the screen and copies diagnostics', async ($, on) => {
  mock.store(on)
  const failed: Board = buildBoard({ ok: false, error: 'boom at C:\\secret\\Get-LineStatus.ps1' }, { ok: true, value: [] }, new Date())
  const copied: string[] = []
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(failed) : next(e))
  const toasts: string[] = []
  on('ui.copy', (_, e) => { copied.push(e.text); return { value: { isCopied: true } } })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '無法取得工作總覽資料' })).not.toBe(undefined)
  expect((await ui.findAll({ type: 'Text' })).some(item => /boom|secret/.test(String(item.text)))).toBe(false)
  expect(await keysOf(ui, 'Button')).toEqual(['refresh', 'copy-diagnostic', 'toggle-running'])
  expect(await ui.find({ type: 'Button', key: 'cleanup-open' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '因狀態查詢失敗而無法判定掃描範圍，恢復後重新整理將自動補齊。' })).not.toBe(undefined)
  await ui.press({ key: 'copy-diagnostic' })
  expect(toasts).toEqual(['已複製診斷明細'])
  expect(JSON.parse(copied[0])).toEqual({ error: 'boom at C:\\secret\\Get-LineStatus.ps1' })
  await ui.unmount()
})
test('Z5 the dispatch history subview pages and filters the merged rows', async ($, on) => {
  mock.store(on, expandAll)
  const items = Array.from({ length: 25 }, (_, index) => endedItem(`ended-${String(index).padStart(2, '0')}`, index % 5 === 0))
  const many: Board = { ...snapshot, ended: endedOf(items) }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(many) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const rows = async () => (await keysOf(ui, 'Box')).filter(key => /^row-endedDispatch-/.test(String(key))).length
  expect(await ui.find({ type: 'Text', text: '派工歷史 25 筆 ›' })).not.toBe(undefined)
  await ui.press({ key: 'open-dispatchHistory' })
  expect(await ui.find({ type: 'Text', text: '派工歷史 25 筆' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'ended-filter-all' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'ended-filter-abnormal' })).not.toBe(undefined)
  expect((await ui.find({ type: 'Text', text: '全部（25 筆）' }))?.props.weight).toBe('medium')
  expect((await ui.find({ type: 'Text', text: '全部（25 筆）' }))?.props.dimColor).toBe(false)
  expect((await ui.find({ type: 'Text', text: '僅失敗（5 筆）' }))?.props.dimColor).toBe(true)
  expect(await rows()).toBe(10)
  expect(await ui.find({ type: 'Text', text: '第 1 / 3 頁' })).not.toBe(undefined)
  for (const key of ['ended-page-first', 'ended-page-prev']) {
    expect(await ui.find({ type: 'Button', key })).toBe(undefined)
    expect((await ui.find({ type: 'Text', text: key === 'ended-page-first' ? '第一頁' : '上一頁' }))?.props.color).toBe(DISABLED_TEXT)
  }
  for (const key of ['ended-page-next', 'ended-page-last']) expect(await ui.find({ type: 'Button', key })).not.toBe(undefined)
  await ui.press({ key: 'ended-page-next' })
  expect(await ui.find({ type: 'Text', text: '第 2 / 3 頁' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'ended-10' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'ended-page-prev' })).not.toBe(undefined)
  await ui.press({ key: 'ended-page-last' })
  expect(await ui.find({ type: 'Text', text: '第 3 / 3 頁' })).not.toBe(undefined)
  expect(await rows()).toBe(5)
  expect(await ui.find({ type: 'Button', key: 'ended-page-next' })).toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'ended-page-last' })).toBe(undefined)
  await ui.press({ key: 'ended-filter-abnormal' })
  expect(await rows()).toBe(5)
  expect(await ui.find({ type: 'Text', text: /^第 \d+ \/ \d+ 頁$/ })).toBe(undefined)
  expect((await ui.find({ type: 'Text', text: '僅失敗（5 筆）' }))?.props.weight).toBe('medium')
  await ui.press({ key: 'ended-filter-all' })
  expect(await ui.find({ type: 'Text', text: '第 1 / 3 頁' })).not.toBe(undefined)
  await ui.unmount()
})
test('Z5 the dispatch history filter says so when there is no failed record, and the subview shows its error', async ($, on) => {
  mock.store(on, expandAll)
  let current: Board = { ...snapshot, ended: endedOf([endedItem('only-success', false, 2)]) }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(current) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(ui, 'dispatchHistory')
  await ui.press({ key: 'ended-filter-abnormal' })
  expect(await ui.find({ type: 'Text', text: '沒有失敗的派工紀錄。' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Box', key: 'row-endedDispatch-0' })).toBe(undefined)
  await ui.unmount()
  current = { ...snapshot, ended: { items: [], totalRuns: 0, abnormalRuns: 0, note: null, errorMessage: '派工紀錄無法彙整，請按「重新整理」再試一次' } }
  const failed = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(failed, 'dispatchHistory')
  expect(await failed.find({ type: 'Text', text: '派工紀錄無法彙整，請按「重新整理」再試一次' })).not.toBe(undefined)
  expect(await failed.find({ type: 'Button', key: 'ended-filter-all' })).toBe(undefined)
  await failed.unmount()
})
test('Z5 the lines section lists every active line without a cut-off', async ($, on) => {
  mock.store(on)
  const lines = Array.from({ length: 24 }, (_, index) => ({ ...row, name: `line-${String(index).padStart(2, '0')}` }))
  const many: Board = { ...snapshot, sections: { ...snapshot.sections, lines: section(lines) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(many) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const keys = (await keysOf(ui, 'Box')).filter(key => /^row-lines-/.test(String(key)))
  expect(keys.length).toBe(24)
  expect(keys[23]).toBe('row-lines-23')
  expect(await ui.find({ type: 'Text', text: '進行中的工作線 24 條 ▾' })).not.toBe(undefined)
  expect((await ui.findAll({ type: 'Text' })).some(item => /未顯示/.test(String(item.text)))).toBe(false)
  await ui.unmount()
})
test('Z5 only the executors section lets the detail lines wrap', async ($, on) => {
  mock.store(on)
  const detail = [{ text: '額度用完 · 恢復 12/04 17:21（約 3 小時後）', tone: 'warning' as const }]
  const value: Board = { ...snapshot, sections: { ...snapshot.sections, executors: section([{ ...row, name: 'acct', wrap: true, detail, extra: detail }]), lines: section([{ ...row, name: 'line', detail: [{ text: '一般說明', tone: 'normal' }] }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(value) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const recovery = (await ui.findAll({ type: 'Text' })).filter(item => item.props.size === 'caption' && String(item.text).startsWith('額度用完'))
  expect(recovery.length).toBe(2)
  const wrapped = (await ui.findAll({ type: 'Text' })).filter(item => item.props.size === 'caption' && item.props.wrap === undefined && item.props.dimColor === undefined)
  expect(wrapped.some(item => String(item.text).startsWith('額度用完'))).toBe(true)
  const truncated = (await ui.findAll({ type: 'Text' })).filter(item => item.props.size === 'caption' && item.props.wrap === 'truncate-end')
  expect(truncated.some(item => String(item.text) === '一般說明')).toBe(true)
  expect(truncated.some(item => String(item.text).startsWith('額度用完'))).toBe(false)
  await ui.unmount()
})
test('Z5 status badges and the dispatch badge render beside the right column', async ($, on) => {
  mock.store(on)
  const value: Board = { ...snapshot, sections: { ...snapshot.sections, lines: section([{ ...row, name: 'line', right: '開發中 · 1 天前', badge: { text: '審查被拒絕', tone: 'warning' } }]) } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(value) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect((await ui.find({ type: 'Text', text: '審查被拒絕' }))?.props.size).toBe('caption')
  expect(await ui.find({ type: 'Text', text: '開發中 · 1 天前' })).not.toBe(undefined)
  await ui.unmount()
})
test('Z5 the dispatch view lives only in the pane and is not written to the store', async ($, on) => {
  const writes: string[] = []
  on('store.get', (_, e) => ({ value: e.key === sectionKey ? expandAll[sectionKey] : undefined }))
  on('store.set', (_, e) => { writes.push(e.key); return { value: undefined } })
  const items = Array.from({ length: 12 }, (_, index) => endedItem(`ended-${index}`, true))
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer({ ...snapshot, ended: endedOf(items) }) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'open-dispatchHistory' })
  await ui.press({ key: 'ended-page-next' })
  await ui.press({ key: 'ended-filter-abnormal' })
  await ui.press({ key: 'back-overview' })
  expect(writes).toEqual([])
  await ui.unmount()
})

type Call = { argv: readonly string[]; cwd?: string; timeoutMs?: number }
type Fixture = { calls: Call[]; placed: boolean; cwd: string; failure: string; release?: () => void; active: number; peak: number; writes: number; sessions: object[]; sessionFailure?: boolean; self?: object | null; selfHang?: boolean; selfGate?: Promise<void>; usage?: (argv: readonly string[]) => Promise<ReturnType<typeof result>>; document: object; porcelain?: string; branches: string; branchFailure?: 'exit' | 'reject'; clock?: ReturnType<typeof mock.clock>; store?: Map<string, unknown> }
const options = { options: { workRoots: '', scriptPath: 'C:\\x\\Get-LineStatus.ps1' } }
const result = (stdout: string, exitCode = 0, stderr = '') => ({ exitCode, stdout, stderr, isStdoutTruncated: false, isStderrTruncated: false })
async function waitFor(predicate: () => boolean, calls: Call[]): Promise<void> {
  for (let i = 0; i < 200; i++) {
    if (predicate()) return
    await new Promise(resolve => setTimeout(resolve, 0))
  }
  throw new Error('等待逾時：' + JSON.stringify(calls))
}
function setup(on: On, profile = true, useStore = true): Fixture {
  const state: Fixture = { calls: [], placed: true, cwd: 'D:\\Work\\Other.wt\\feat', failure: '', active: 0, peak: 0, writes: 0, sessions: [], branches: '', document: { scannedRoots: [], lines: [], workRoots: [], quota: [], warnings: [] } }
  if (useStore) mock.store(on)
  state.clock = mock.clock(on)
  mock.env(on, profile ? { USERPROFILE: 'C:\\Users\\X' } : {})
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('ui.panes', () => ({ value: [{ id: 'line-status-board', title: '工作總覽', isPlaced: state.placed }] }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('classic.CwdChanged', () => ({}))
  on('session.cwd', () => ({ value: state.cwd }))
  on('mcp.call', (_, e) => {
    if (e.tool === 'get_session' && state.selfHang) return new Promise(() => undefined)
    if (e.tool === 'get_session' && state.selfGate) return state.selfGate.then(() => ({ value: { structuredContent: state.self } }))
    if (e.tool === 'get_session' && state.self !== undefined) return { value: state.self === null ? { isError: true, content: [{ type: 'text', text: 'no' }] } : { structuredContent: state.self } }
    if (state.sessionFailure) throw new Error('session list failed')
    return { value: { structuredContent: { sessions: state.sessions } } }
  })
  on('fs.write', () => { state.writes++; return { value: undefined } })
  on('process.run', async (_, e) => {
    state.calls.push({ argv: e.argv, cwd: e.init?.cwd, timeoutMs: e.init?.timeoutMs })
    if (state.usage && e.argv.some(item => String(item).endsWith('Get-ClaudeSessionUsage.ps1'))) return { value: await state.usage(e.argv) }
    if (e.argv.includes('rev-parse')) {
      if (state.failure === 'reject') throw new Error('timeout')
      if (state.failure === 'notRepo') return { value: result('', 128) }
      const top = e.init?.cwd?.includes('Second') ? 'E:\\Second' : 'D:\\Work\\Other.wt\\feat'
      return { value: result(top + '\n') }
    }
    if (e.argv.includes('worktree')) {
      if (state.failure === 'worktree') throw new Error('timeout')
      const top = e.init?.cwd?.includes('Second') ? 'E:\\Second' : 'D:\\Work\\Other.wt\\feat'
      return { value: result(state.porcelain ?? (top === 'E:\\Second' ? 'worktree E:/Second\n' : 'worktree D:/Work/Other\n\nworktree D:/Work/Other.wt/feat\n\nworktree D:/Work/Other.wt/two\n')) }
    }
    if (e.argv.includes('branch')) {
      if (state.branchFailure === 'reject') throw new Error('timeout')
      return { value: result(state.branches, state.branchFailure === 'exit' ? 1 : 0) }
    }
    state.active++
    state.peak = Math.max(state.peak, state.active)
    if (state.failure === 'defer') await new Promise<void>(resolve => { state.release = resolve })
    state.active--
    if (state.failure === 'old') return { value: result('', 1, 'ForceWorkRoot unsupported') }
    // 帶 -SkipQuota 的腳本不查詢額度：沒有 Codex 額度，Antigravity 項目的 Usage 為 null。
    const skipped = { ...state.document, quota: [], dispatch: state.document.dispatch ? { ...state.document.dispatch, accounts: state.document.dispatch.accounts.map(account => account.Platform === 'antigravity' ? { ...account, Usage: null, UsageError: null } : account) } : state.document.dispatch }
    return { value: result(JSON.stringify(e.argv.includes('-SkipQuota') ? skipped : state.document)) }
  })
  return state
}
const scripts = (state: Fixture) => state.calls.filter(call => call.argv[0] === 'pwsh')
const argument = (call: Call, name: string) => call.argv[call.argv.indexOf(name) + 1]
async function finish(state: Fixture, count = 1): Promise<void> {
  await waitFor(() => scripts(state).length >= count && state.active === 0, state.calls)
  for (let i = 0; i < 30; i++) await new Promise(resolve => setTimeout(resolve, 0))
}
const quotaScripts = (state: Fixture) => scripts(state).filter(call => !call.argv.includes('-SkipQuota'))
// 以 60 秒計時器推進指定次數，每次等更新結束，使每個計時觸發的更新都實際執行。
async function advanceTicks(state: Fixture, count: number): Promise<void> {
  for (let i = 0; i < count; i++) {
    await state.clock!.advance(60000)
    await waitFor(() => state.active === 0, state.calls)
    for (let step = 0; step < 30; step++) await new Promise(resolve => setTimeout(resolve, 0))
  }
}
test('P7 phase 3 session refresh reports one transition and keeps baseline on failure', options, async ($, on) => {
  const state = setup(on)
  const toasts: string[] = []
  state.sessions = [{ sessionId: 'one', cwd: state.cwd, title: '任務一', isRunning: true }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(toasts).toEqual([])
  state.sessions = [{ sessionId: 'one', cwd: state.cwd, title: '任務一', isRunning: false }]
  state.sessionFailure = true
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(toasts).toEqual([])
  state.sessionFailure = false
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 3)
  expect(toasts).toEqual(['「任務一」已跑完'])
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 4)
  expect(toasts).toEqual(['「任務一」已跑完'])
})
test('P7 phase 3 disabled session notification remains silent', { options: { ...options.options, notifySessionDone: false } }, async ($, on) => {
  const state = setup(on)
  const toasts: string[] = []
  state.sessions = [{ sessionId: 'disabled', cwd: state.cwd, isRunning: true }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  state.sessions = [{ sessionId: 'disabled', cwd: state.cwd, isRunning: false }]
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(toasts).toEqual([])
})
test('P7 phase 3 enabling session notification does not replay disabled transitions', async () => {
  const toasts: string[] = []
  const cwd = 'D:\\Work\\Switch'
  const script = { ok: true as const, value: { scannedRoots: [cwd], lines: [], workRoots: [], quota: [], warnings: [] } }
  const sessions = (isRunning: boolean) => ({ ok: true as const, value: [{ sessionId: 'switch', cwd, isRunning }] })
  const engine = { store: { get: async () => null, set: async () => {} }, ui: { toast: (text: string) => toasts.push(text) } } as unknown as Engine
  await notify(engine, { notifySessionDone: false }, script, sessions(true))
  await notify(engine, { notifySessionDone: false }, script, sessions(false))
  await notify(engine, { notifySessionDone: true }, script, sessions(false))
  expect(toasts).toEqual([])
  await notify(engine, { notifySessionDone: true }, script, sessions(true))
  await notify(engine, { notifySessionDone: true }, script, sessions(false))
  expect(toasts).toEqual(['「switch」已跑完'])
})
test('P7 phase 3 stored quota signature prevents a repeat on startup', options, async ($, on) => {
  const state = setup(on, true, false)
  const toasts: string[] = []
  let reads = 0
  let writes = 0
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'stored', State: 'ok', PrimaryRemaining: 7, PrimaryResetsAtLocal: 'T' }], warnings: [] }
  on('store.get', (_, e) => { if (e.key === 'quota-alert') reads++; return { value: 'stored@T' } })
  on('store.set', (_, e) => { if (e.key === 'quota-alert') writes++; return { value: undefined } })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect([reads, writes]).toEqual([1, 0])
  expect(toasts).toEqual([])
})
test('P7 phase 3 quota signature persists and rearms after reset', options, async ($, on) => {
  const state = setup(on, true, false)
  const toasts: string[] = []
  const saved: unknown[] = []
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 10, PrimaryResetsAtLocal: 'T' }], warnings: [] }
  on('store.get', (_, e, next) => e.key === 'quota-alert' ? { value: null } : next(e))
  on('store.set', (_, e, next) => { if (e.key !== 'quota-alert') return next(e); saved.push(e.value); return { value: undefined } })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(saved).toEqual(['a@T'])
  expect(toasts).toEqual(['Codex 5 小時額度：a 剩 10%'])
  await advanceTicks(state, 10)
  expect(quotaScripts(state).length).toBe(2)
  expect(saved).toEqual(['a@T'])
  expect(toasts.length).toBe(1)
  state.failure = 'old'
  await advanceTicks(state, 10)
  expect(quotaScripts(state).length).toBe(3)
  expect(saved).toEqual(['a@T'])
  expect(toasts.length).toBe(1)
  state.failure = ''
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 10, PrimaryResetsAtLocal: 'T2' }], warnings: [] }
  await advanceTicks(state, 10)
  expect(quotaScripts(state).length).toBe(4)
  expect(saved).toEqual(['a@T', 'a@T2'])
  expect(toasts.length).toBe(2)
})
test('P7 phase 3 quota store write failure keeps in-memory signature', options, async ($, on) => {
  const state = setup(on, true, false)
  const toasts: string[] = []
  let writes = 0
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'b', State: 'ok', PrimaryRemaining: 5, PrimaryResetsAtLocal: 'W' }], warnings: [] }
  on('store.get', (_, e, next) => e.key === 'quota-alert' ? { value: null } : next(e))
  on('store.set', (_, e, next) => { if (e.key !== 'quota-alert') return next(e); writes++; throw new Error('store unavailable') })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(writes).toBe(1)
  expect(toasts).toEqual(['Codex 5 小時額度：b 剩 5%'])
})
test('P7 phase 2 refresh publishes scoped running count and lowest quota', options, async ($, on) => {
  const state = setup(on)
  const statuses: (string | undefined)[] = []
  state.sessions = [{ cwd: state.cwd, isRunning: true }, { cwd: state.cwd, isRunning: false }, { cwd: 'C:\\outside', isRunning: true }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 3 }, { Name: 'b', State: 'unknown', PrimaryRemaining: 0 }], warnings: [] }
  on('ui.status', (_, e) => { statuses.push(e.text); return { value: undefined } })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(statuses).toEqual(['1 執行中 · 額度 3%'])
})
test('P7 phase 2 status failure does not prevent snapshot update', options, async ($, on) => {
  const state = setup(on)
  let attempted = false
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'unknown', ErrorKind: 'limit-reached' }], warnings: [] }
  on('ui.status', () => { attempted = true; throw new Error('status failed') })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(attempted).toBe(true)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '已達上限' })).not.toBe(undefined)
  await ui.unmount()
})
test('H0 opens the work overview pane', async ($, on) => {
  let title: string | undefined
  mock.clock(on)
  on('ui.open', (_, event) => { title = event.title; return { value: { isPlaced: false } } })
  on('session.start', (_, event) => ({ cwd: event.cwd }))
  await $.session.start({ cwd: 'D:\\Work\\Other', surface: 'desktop', isInteractive: true })
  expect(title).toBe('工作總覽')
})
test('H1 repo arguments', options, async ($, on) => {
  const state = setup(on)
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(state.calls[0].argv).toEqual(['git', '--no-optional-locks', 'rev-parse', '--show-toplevel'])
  expect(state.calls[1].argv).toEqual(['git', '--no-optional-locks', 'worktree', 'list', '--porcelain'])
  expect(state.calls[0].cwd).toBe(state.cwd)
  expect(state.calls[1].cwd).toBe(state.cwd)
  expect(argument(scripts(state)[0], '-WorkRoot')).toBe('D:\\Work\\Other;D:\\Work\\Other.wt\\feat;D:\\Work\\Other.wt\\two')
  expect(scripts(state)[0].argv.includes('-IncludeDefaultWorkRoot')).toBe(true)
  expect(argument(scripts(state)[0], '-ForceWorkRoot')).toBe('D:\\Work\\Other;D:\\Work\\Other.wt\\feat')
})
test('H2 cwd event', options, async ($, on) => {
  const state = setup(on)
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: 'E:\\Second' })
  await finish(state, 2)
  expect(state.calls.filter(call => call.argv.includes('rev-parse'))[1].cwd).toBe('E:\\Second')
  expect(argument(scripts(state)[1], '-WorkRoot').includes('E:\\Second')).toBe(true)
  expect(argument(scripts(state)[1], '-ForceWorkRoot')).toBe('E:\\Second')
  expect(argument(scripts(state)[1], '-WorkRoot').includes('D:\\Work\\Other')).toBe(false)
})
test('H2b empty cwd event falls back to session cwd', options, async ($, on) => {
  const state = setup(on)
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: '' })
  await finish(state, 2)
  expect(state.calls.filter(call => call.argv.includes('rev-parse'))[1].cwd).toBe(state.cwd)
  expect(argument(scripts(state)[1], '-ForceWorkRoot')).toBe('D:\\Work\\Other;D:\\Work\\Other.wt\\feat')
})
test('H3 pane unplaced', options, async ($, on) => {
  const state = setup(on)
  state.placed = false
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: 'E:\\Second' })
  for (let i = 0; i < 30; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect(state.calls.length).toBe(0)
})
test('H4 busy cwd coalescing', options, async ($, on) => {
  const state = setup(on)
  state.failure = 'defer'
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await waitFor(() => !!state.release, state.calls)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: 'E:\\Second\\B' })
  await $.classic.CwdChanged({ old_cwd: 'E:\\Second\\B', new_cwd: 'E:\\Second\\C' })
  for (let i = 0; i < 10; i++) await new Promise(resolve => setTimeout(resolve, 0))
  state.failure = ''
  state.release?.()
  await finish(state, 2)
  expect(state.peak).toBe(1)
  expect(scripts(state).length).toBe(2)
  expect(state.calls.filter(call => call.argv.includes('rev-parse')).map(call => call.cwd)).toEqual([state.cwd, 'E:\\Second\\C'])
})
test('H5 git reject', options, async ($, on) => {
  const state = setup(on)
  state.failure = 'reject'
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(scripts(state)[0].argv.includes('-ForceWorkRoot')).toBe(false)
  expect(scripts(state)[0].argv.includes('-WorkRoot')).toBe(false)
  expect(scripts(state)[0].argv.includes('-IncludeDefaultWorkRoot')).toBe(false)
})
test('H5 git reject with configured roots', { options: { workRoots: 'D:\\a', scriptPath: 'C:\\x\\Get-LineStatus.ps1' } }, async ($, on) => {
  const state = setup(on)
  state.failure = 'reject'
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(argument(scripts(state)[0], '-WorkRoot')).toBe('D:\\a')
  expect(scripts(state)[0].argv.includes('-IncludeDefaultWorkRoot')).toBe(false)
  expect(scripts(state)[0].argv.includes('-ForceWorkRoot')).toBe(false)
})
test('H6 non Git and partial failure', options, async ($, on) => {
  const state = setup(on)
  state.failure = 'notRepo'
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(argument(scripts(state)[0], '-ForceWorkRoot')).toBe(state.cwd)
  expect(argument(scripts(state)[0], '-WorkRoot')).toBe(state.cwd)
  expect(scripts(state)[0].argv.includes('-IncludeDefaultWorkRoot')).toBe(true)
  state.failure = 'worktree'
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: 'E:\\Second' })
  await finish(state, 2)
  expect(argument(scripts(state)[1], '-ForceWorkRoot')).toBe('E:\\Second')
  expect(argument(scripts(state)[1], '-WorkRoot')).toBe('E:\\Second')
  expect(scripts(state)[1].argv.includes('-IncludeDefaultWorkRoot')).toBe(true)
})
test('H7 time budget and missing profile', options, async ($, on) => {
  const state = setup(on, false)
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(state.calls.filter(call => call.argv[0] === 'git').every(call => call.timeoutMs === 3000)).toBe(true)
  expect(scripts(state)[0].timeoutMs! >= 34000 && scripts(state)[0].timeoutMs! <= 40000).toBe(true)
  expect(argument(scripts(state)[0], '-WorkRoot')).toBe('D:\\Work\\Other;D:\\Work\\Other.wt\\feat;D:\\Work\\Other.wt\\two')
  expect(scripts(state)[0].argv.includes('-IncludeDefaultWorkRoot')).toBe(true)
  expect(scripts(state)[0].argv.includes('-ForceWorkRoot')).toBe(true)
})
test('H8 readonly git', options, async ($, on) => {
  const state = setup(on)
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(state.calls.filter(call => call.argv[0] === 'git').every(call => ['rev-parse', 'worktree', 'branch'].includes(call.argv[2]))).toBe(true)
  expect(state.writes).toBe(0)
})
test('H9 old script error', options, async ($, on) => {
  const state = setup(on)
  state.failure = 'old'
  const copied: string[] = []
  on('ui.copy', (_, e) => { copied.push(e.text); return { value: { isCopied: true } } })
  on('ui.toast', () => ({ value: undefined }))
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '無法取得工作總覽資料' })).not.toBe(undefined)
  expect((await ui.findAll({ type: 'Text', text: /ForceWorkRoot/ })).length).toBe(0)
  await ui.press({ key: 'copy-diagnostic' })
  expect(copied[0]).toMatch(/ForceWorkRoot/)
  expect(scripts(state).length).toBe(1)
  await ui.unmount()
})
test('H11 branch command once', options, async ($, on) => {
  const state = setup(on)
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const calls = state.calls.filter(call => call.argv.includes('branch'))
  expect(calls.length).toBe(1)
  expect(calls[0]).toEqual({ argv: ['git', '--no-optional-locks', 'branch', '--no-color', '--list', 'feature/*'], cwd: 'D:\\Work\\Other', timeoutMs: 3000 })
})
const landedDocument = {
  scannedRoots: ['D:\\Work\\Other', 'D:\\Work\\Other.wt\\feat'],
  lines: [{ LineSlug: 'landed', WorkRoot: 'D:\\Work\\Other.wt\\feat', CheckpointType: 'developer-collected', CheckpointUpdatedUtc: new Date().toISOString() }, { LineSlug: 'landed', WorkRoot: 'D:\\Work\\Other' }],
  workRoots: [{ Path: 'D:\\Work\\Other', IsLinkedWorktree: false }, { Path: 'D:\\Work\\Other.wt\\feat', IsLinkedWorktree: true }], quota: [], warnings: []
}
test('H12 landed line is folded', options, async ($, on) => {
  const state = setup(on)
  state.document = landedDocument
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Box', key: 'row-lines-0' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '已結束的線 1 條 ›' })).not.toBe(undefined)
  await ui.unmount()
})
for (const failure of ['exit', 'reject'] as const) test(`H13 branch ${failure}`, options, async ($, on) => {
  const state = setup(on)
  state.document = landedDocument
  state.branchFailure = failure
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Box', key: 'row-lines-0' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: /^已結束的線 0 條/ })).not.toBe(undefined)
  expect(scripts(state).length).toBe(1)
  await ui.unmount()
})
test('H14 existing branch and unavailable repository', options, async ($, on) => {
  const state = setup(on)
  state.document = landedDocument
  state.branches = '* feature/landed\n'
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Box', key: 'row-lines-0' })).not.toBe(undefined)
  await ui.unmount()
  for (const failure of ['reject', 'notRepo']) {
    state.failure = failure
    const before = state.calls.filter(call => call.argv.includes('branch')).length
    await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: 'E:\\Second' })
    await finish(state, failure === 'reject' ? 2 : 3)
    expect(state.calls.filter(call => call.argv.includes('branch')).length).toBe(before)
  }
})

test('R7 current label on all surfaces', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer({ ...snapshot, currentLabel: '目前：Other' }) : next(e))
  for (const surface of ['desktop', 'terminal', 'mobile', 'vscode'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    const label = await ui.find({ type: 'Text', text: '目前：Other' })
    expect(label).not.toBe(undefined)
    expect((await ui.findAll({ type: 'Text' }))[0]).toEqual(label)
    await ui.unmount()
  }
})
test('R8 no current label', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /^目前：/ })).toBe(undefined)
  await ui.unmount()
})
test('R8 unloaded snapshot', async ($, on) => {
  mock.store(on)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: /^目前：/ })).toBe(undefined)
  await ui.unmount()
})
test('R9 current repo and sessions', options, async ($, on) => {
  const state = setup(on)
  state.sessions = [{ cwd: state.cwd, title: 'Other session', lastActivityAt: Date.now() }]
  state.document = { scannedRoots: ['D:\\Work\\Other.wt\\feat'], lines: [], workRoots: [{ Path: 'C:\\Unrelated' }, { Path: 'D:\\Work\\Other' }], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '目前：Other' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Box', key: 'row-running-0' })).not.toBe(undefined)
  await ui.press({ key: 'open-workRoots' })
  expect(await ui.find({ type: 'Box', key: 'row-workRoots-0' })).not.toBe(undefined)
  const text = (await ui.findAll({ type: 'Text' })).map(item => item.text)
  expect(text.indexOf('Other') >= 0 && text.indexOf('Other') < text.indexOf('Unrelated')).toBe(true)
  await ui.unmount()
})

const cleanupEntry: CleanupItem = { id: 'worktree:one', kind: 'worktree', root: 'C:\\one', path: 'C:\\one\\dispatch', name: 'dev-one', lineSlug: 'line-one', category: null, status: 'cleanable', reasons: [], sizeBytes: 1536, fileCount: 5, protectedFileCount: 0, trackedChangeCount: 3, untrackedCount: 2 }
const reviewEntry: CleanupItem = { ...cleanupEntry, id: 'review:one', name: 'review', status: 'needs-review', reasons: ['Session 使用中'] }
const protectedEntry: CleanupItem = { ...cleanupEntry, id: 'protected:one', kind: 'lineArtifacts', status: 'protected', reasons: ['未結案'] }
const cleanupPlan: CleanupPlan = { schema: 'ai-agents.work-overview-cleanup.v1', mode: 'list', generatedAtUtc: '2026-11-08T00:00:00Z', planId: 'plan-123', sessionsKnown: true, items: [cleanupEntry, reviewEntry, protectedEntry], totals: { cleanableCount: 1, cleanableBytes: 1536, needsReviewCount: 1, protectedCount: 1 }, warnings: [], result: null }
type CleanupCall = { argv: readonly string[]; stdin?: string; timeoutMs?: number }
type CleanupFixture = { calls: CleanupCall[]; sessions: object[]; sessionFailure: boolean; plan: CleanupPlan; exitCode: number; stderr: string; defer: boolean; release?: () => void; writes: number; missingScript: boolean; partialFailure: boolean; rawOutput: string | null; storedCleanup: object | null }

function setupCleanup(on: On, roots = ['C:\\one', 'D:\\two']): CleanupFixture {
  const state: CleanupFixture = { calls: [], sessions: [{ cwd: 'C:\\one\\work', name: 'first', title: 'First' }, { cwd: 'D:\\two\\old', name: 'old', isArchived: true }], sessionFailure: false, plan: cleanupPlan, exitCode: 0, stderr: '', defer: false, writes: 0, missingScript: false, partialFailure: false, rawOutput: null, storedCleanup: null }
  mock.store(on)
  mock.env(on, { USERPROFILE: 'C:\\Users\\X' })
  let seeded = true
  on('state.get', ($, e, next) => {
    if (e.key === 'cleanup' && state.storedCleanup) return { value: { value: { shape: 'cleanup-1', value: state.storedCleanup }, version: 1 } }
    return e.key === 'snapshot' && seeded ? snapshotAnswer({ ...snapshot, scannedRoots: roots }) : next(e)
  })
  on('state.set', ($, e, next) => { if (e.key === 'snapshot') seeded = false; return next(e) })
  on('fs.stat', () => {
    if (state.missingScript) throw new Error('missing')
    return { value: { kind: 'file', size: 0, mtimeMs: 0, isLink: false } }
  })
  on('fs.write', () => { state.writes++; return { value: undefined } })
  on('mcp.call', () => {
    if (state.sessionFailure) throw new Error('session list failed')
    return { value: { structuredContent: { sessions: state.sessions } } }
  })
  on('session.cwd', () => ({ value: '' }))
  on('process.run', async (_, e) => {
    state.calls.push({ argv: e.argv, stdin: e.init?.stdin, timeoutMs: e.init?.timeoutMs })
    if (!e.argv.includes('-SessionsFromStdin')) return { value: result(JSON.stringify({ scannedRoots: roots, lines: [], workRoots: [], quota: [], warnings: [] })) }
    if (state.defer) await new Promise<void>(resolve => { state.release = resolve })
    if (state.exitCode) return { value: result('', state.exitCode, state.stderr) }
    if (state.rawOutput !== null) return { value: result(state.rawOutput) }
    const deleting = e.argv.includes('-ConfirmPlan')
    const failed = state.partialFailure ? [{ id: 'protected:two', reason: '檔案被占用' }] : []
    const plan = deleting ? { ...state.plan, mode: 'delete', result: { deleted: [{ id: cleanupEntry.id, bytes: 1536 }], failed, freedBytes: 1536 } } : state.plan
    return { value: result(JSON.stringify(plan), deleting && state.partialFailure ? 2 : 0) }
  })
  return state
}

const cleanupCalls = (state: CleanupFixture) => state.calls.filter(call => call.argv.includes('-SessionsFromStdin'))

test('P7 phase 6 lists, confirms, refreshes, and never writes through fs', options, async ($, on) => {
  const state = setupCleanup(on)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Button', key: 'cleanup-open' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-confirm' })).toBe(undefined)
  await ui.press({ key: 'cleanup-open' })
  await expectButtonTiers(ui)
  expect(cleanupCalls(state).length).toBe(1)
  const listed = cleanupCalls(state)[0]
  expect(listed.argv).toEqual(['pwsh', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', 'C:\\x\\Invoke-WorkOverviewCleanup.ps1', '-Root', 'C:\\one;D:\\two', '-SessionsFromStdin', '-AsJson'])
  expect(listed.timeoutMs).toBe(300000)
  expect(JSON.parse(listed.stdin || '')).toEqual({ sessions: [{ cwd: 'C:\\one\\work', name: 'first', title: 'First' }] })
  expect(state.calls.every(call => !call.argv.includes('-ConfirmPlan'))).toBe(true)
  const texts = (await ui.findAll({ type: 'Text' })).map(item => item.text)
  expect(texts).toContain('可清理 1 項（2 KB）· 待確認 1 項 · 保留 1 項')
  expect(texts).toContain('工作目錄 dev-one')
  expect(texts.some(text => /未 commit 改動 3 個、未追蹤 2 個/.test(text))).toBe(true)
  expect(texts.some(text => /Session 使用中/.test(text))).toBe(true)
  expect(texts.some(text => /保留 1 項：未結案 1 項/.test(text))).toBe(true)
  expect((await ui.find({ type: 'Button', key: 'cleanup-confirm' }))?.props.label).toBe('確認刪除 1 項（2 KB）')
  state.sessions = [{ cwd: 'D:\\two\\new', name: 'second', title: 'Second' }]
  await ui.press({ key: 'cleanup-confirm' })
  expect(cleanupCalls(state).length).toBe(2)
  const confirmed = cleanupCalls(state)[1]
  expect(confirmed.argv.slice(-2)).toEqual(['-ConfirmPlan', 'plan-123'])
  expect(confirmed.timeoutMs).toBe(600000)
  expect(JSON.parse(confirmed.stdin || '')).toEqual({ sessions: [{ cwd: 'D:\\two\\new', name: 'second', title: 'Second' }] })
  expect(state.calls.some(call => call.argv.includes('Get-LineStatus.ps1') || call.argv.includes('C:\\x\\Get-LineStatus.ps1'))).toBe(true)
  expect(await ui.find({ type: 'Text', text: '已刪除 1 項，釋出 2 KB；失敗 0 項' })).not.toBe(undefined)
  expect(state.writes).toBe(0)
  await ui.press({ key: 'cleanup-close' })
  expect(await ui.find({ type: 'Button', key: 'cleanup-open' })).not.toBe(undefined)
  await ui.unmount()
})

test('P7 phase 6 cancel and empty plan never confirm', options, async ($, on) => {
  const state = setupCleanup(on)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'cleanup-open' })
  await ui.press({ key: 'cleanup-cancel' })
  expect(state.calls.every(call => !call.argv.includes('-ConfirmPlan'))).toBe(true)
  state.plan = { ...cleanupPlan, items: [], totals: { cleanableCount: 0, cleanableBytes: 0, needsReviewCount: 0, protectedCount: 0 } }
  await ui.press({ key: 'cleanup-open' })
  expect(await ui.find({ type: 'Text', text: '沒有可清理項目' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-confirm' })).toBe(undefined)
  await ui.press({ key: 'cleanup-cancel' })
  expect(cleanupCalls(state).length).toBe(2)
  await ui.unmount()
})

test('P7 phase 6 handles changed plans, retry, and Session failure', options, async ($, on) => {
  const state = setupCleanup(on)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  state.sessionFailure = true
  await ui.press({ key: 'cleanup-open' })
  expect(JSON.parse(cleanupCalls(state)[0].stdin || '')).toEqual({ sessions: null })
  state.exitCode = 3
  await ui.press({ key: 'cleanup-confirm' })
  expect(await ui.find({ type: 'Text', text: '清單已變更，請重新列出' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-retry' })).not.toBe(undefined)
  state.exitCode = 0
  await ui.press({ key: 'cleanup-retry' })
  expect(cleanupCalls(state)[2].argv.includes('-ConfirmPlan')).toBe(false)
  expect(await ui.find({ type: 'Button', key: 'cleanup-confirm' })).not.toBe(undefined)
  await ui.press({ key: 'cleanup-cancel' })
  await ui.unmount()
})

test('P7 phase 6 rejects missing roots and missing script before running cleanup', options, async ($, on) => {
  const state = setupCleanup(on, [])
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Button', key: 'cleanup-open' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '尚未取得掃描範圍，暫不可清理' })).not.toBe(undefined)
  expect(state.calls.length).toBe(0)
  await ui.unmount()
})

test('P7 phase 6 missing script reports the cleanup script name', options, async ($, on) => {
  const state = setupCleanup(on)
  state.missingScript = true
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'cleanup-open' })
  expect(state.calls.length).toBe(0)
  expect(await ui.find({ type: 'Text', text: '找不到 Invoke-WorkOverviewCleanup.ps1' })).not.toBe(undefined)
  await ui.press({ key: 'cleanup-close' })
  await ui.unmount()
})

test('P7 phase 6 prevents duplicate presses while listing', options, async ($, on) => {
  const state = setupCleanup(on)
  state.defer = true
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const first = ui.press({ key: 'cleanup-open' })
  const second = ui.press({ key: 'cleanup-open' })
  for (let i = 0; i < 200 && !state.release; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect(cleanupCalls(state).length).toBe(1)
  expect(await ui.find({ type: 'Text', text: '正在列出清理清單…' })).not.toBe(undefined)
  state.release?.()
  await Promise.all([first, second])
  await ui.press({ key: 'cleanup-cancel' })
  await ui.unmount()
})

test('P7 phase 6 partial delete failure still reports the result and refreshes', options, async ($, on) => {
  const state = setupCleanup(on)
  state.partialFailure = true
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'cleanup-open' })
  await ui.press({ key: 'cleanup-confirm' })
  expect(await ui.find({ type: 'Text', text: '已刪除 1 項，釋出 2 KB；失敗 1 項' })).not.toBe(undefined)
  expect(state.calls.some(call => call.argv.includes('-AsJson') && !call.argv.includes('-SessionsFromStdin'))).toBe(true)
  await ui.press({ key: 'cleanup-close' })
  await ui.unmount()
})

test('P7 phase 6 shows the first stderr line and rejects unreadable output', options, async ($, on) => {
  const state = setupCleanup(on)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  state.exitCode = 4
  state.stderr = '另一個清理程序執行中\r\n第二行'
  await ui.press({ key: 'cleanup-open' })
  expect(await ui.find({ type: 'Text', text: '另一個清理程序執行中' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-retry' })).toBe(undefined)
  await ui.press({ key: 'cleanup-close' })
  state.exitCode = 0
  state.rawOutput = 'not json'
  await ui.press({ key: 'cleanup-open' })
  expect(await ui.find({ type: 'Button', key: 'cleanup-confirm' })).toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-close' })).not.toBe(undefined)
  expect(state.calls.every(call => !call.argv.includes('-ConfirmPlan'))).toBe(true)
  await ui.press({ key: 'cleanup-close' })
  await ui.unmount()
})

test('P7 phase 6 stale in-progress state from a reload renders as idle', options, async ($, on) => {
  const state = setupCleanup(on)
  state.storedCleanup = { phase: 'listing', plan: null, message: null }
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Button', key: 'cleanup-open' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '正在列出清理清單…' })).toBe(undefined)
  expect(state.calls.length).toBe(0)
  await ui.unmount()
})

const openLine: CleanupItem = { ...protectedEntry, id: 'line:alpha', name: 'alpha', lineSlug: 'alpha', category: 'all', reasons: ['缺少結案檢查點'] }
const busyLine: CleanupItem = { ...openLine, id: 'line:busy', name: 'busy', lineSlug: 'busy', reasons: ['同名 Session 使用中'] }
const closedHistory: CleanupItem = { ...openLine, id: 'line:alpha:history', name: 'alpha · history', category: 'history', status: 'cleanable', reasons: [], sizeBytes: 2048, fileCount: 3 }
const linesPlan: CleanupPlan = { ...cleanupPlan, items: [cleanupEntry, openLine, busyLine], totals: { cleanableCount: 1, cleanableBytes: 1536, needsReviewCount: 0, protectedCount: 2 } }
const designatedPlan: CleanupPlan = { ...cleanupPlan, items: [cleanupEntry, closedHistory, busyLine], totals: { cleanableCount: 2, cleanableBytes: 3584, needsReviewCount: 0, protectedCount: 1 } }
const closedLineValues = (argv: readonly string[]) => argv.filter((value, index) => argv[index - 1] === '-ClosedLine' || value === '-ClosedLine')

test('P7 review round 2 designated closed lines go to both list and confirm calls', options, async ($, on) => {
  const state = setupCleanup(on)
  state.plan = linesPlan
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'cleanup-open' })
  expect(cleanupCalls(state)[0].argv.includes('-ClosedLine')).toBe(false)
  expect(await ui.find({ type: 'Button', key: 'cleanup-mark-alpha' })).not.toBe(undefined)
  await expectButtonTiers(ui)
  expect(await ui.find({ type: 'Button', key: 'cleanup-mark-busy' })).toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-relist' })).toBe(undefined)
  await ui.press({ key: 'cleanup-mark-alpha' })
  expect(cleanupCalls(state).length).toBe(1)
  expect(await ui.find({ type: 'Button', key: 'cleanup-unmark-alpha' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-mark-alpha' })).toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-relist' })).not.toBe(undefined)
  await expectButtonTiers(ui)
  expect(await ui.find({ type: 'Button', key: 'cleanup-confirm' })).toBe(undefined)
  state.plan = designatedPlan
  await ui.press({ key: 'cleanup-relist' })
  expect(cleanupCalls(state).length).toBe(2)
  const relisted = cleanupCalls(state)[1]
  expect(closedLineValues(relisted.argv)).toEqual(['-ClosedLine', 'alpha'])
  expect(relisted.argv.slice(-3)).toEqual(['-AsJson', '-ClosedLine', 'alpha'])
  expect(relisted.argv.includes('-ConfirmPlan')).toBe(false)
  expect(await ui.find({ type: 'Button', key: 'cleanup-unmark-alpha' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-relist' })).toBe(undefined)
  expect((await ui.find({ type: 'Button', key: 'cleanup-confirm' }))?.props.label).toBe('確認刪除 2 項（4 KB）')
  await ui.press({ key: 'cleanup-confirm' })
  expect(cleanupCalls(state).length).toBe(3)
  const confirmed = cleanupCalls(state)[2]
  expect(confirmed.argv.slice(-4)).toEqual(['-ClosedLine', 'alpha', '-ConfirmPlan', 'plan-123'])
  expect(state.writes).toBe(0)
  await ui.press({ key: 'cleanup-close' })
  await ui.press({ key: 'cleanup-open' })
  expect(cleanupCalls(state).length).toBe(4)
  expect(cleanupCalls(state)[3].argv.includes('-ClosedLine')).toBe(false)
  await ui.press({ key: 'cleanup-cancel' })
  await ui.unmount()
})

test('P7 review round 2 designation can be cancelled before listing again', options, async ($, on) => {
  const state = setupCleanup(on)
  state.plan = linesPlan
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'cleanup-open' })
  await ui.press({ key: 'cleanup-mark-alpha' })
  expect(await ui.find({ type: 'Button', key: 'cleanup-confirm' })).toBe(undefined)
  await ui.press({ key: 'cleanup-unmark-alpha' })
  expect(await ui.find({ type: 'Button', key: 'cleanup-mark-alpha' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-relist' })).toBe(undefined)
  expect(await ui.find({ type: 'Button', key: 'cleanup-confirm' })).not.toBe(undefined)
  await ui.press({ key: 'cleanup-confirm' })
  expect(cleanupCalls(state).length).toBe(2)
  expect(cleanupCalls(state)[1].argv.includes('-ClosedLine')).toBe(false)
  expect(cleanupCalls(state)[1].argv.slice(-2)).toEqual(['-ConfirmPlan', 'plan-123'])
  await ui.press({ key: 'cleanup-close' })
  await ui.unmount()
})
test('Z2a timer refresh reuses a fresh script result from another Session while manual refresh runs the script', options, async ($, on) => {
  const state = setup(on, true, false)
  const store = new Map<string, unknown>()
  on('store.get', (_, e) => ({ value: store.get(e.key) }))
  on('store.set', (_, e) => { store.set(e.key, e.value); return { value: undefined } })
  on('store.delete', (_, e) => { store.delete(e.key); return { value: undefined } })
  on('store.keys', () => ({ value: [...store.keys()] }))
  on('ui.status', () => ({ value: undefined }))
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  const saved = store.get('script-cache') as { signature: string; owner: string; at: number; stdout: string }
  expect(saved.signature.includes('-SkipQuota')).toBe(true)
  expect(typeof saved?.signature).toBe('string')
  expect(JSON.parse(saved.stdout).scannedRoots).toEqual([state.cwd])
  const sharedAt = Date.now() - 50000
  store.set('script-cache', { ...saved, owner: 'another-session', at: sharedAt })
  await state.clock!.advance(60000)
  for (let i = 0; i < 30; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect(scripts(state).length).toBe(2)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: `最後更新 ${new Date(sharedAt).toLocaleTimeString('zh-TW', { hour12: false })}` })).not.toBe(undefined)
  await ui.press({ key: 'refresh' })
  await finish(state, 3)
  expect(scripts(state).length).toBe(3)
  store.set('script-cache', { ...saved, owner: 'another-session', at: Date.now() - 61000 })
  await state.clock!.advance(60000)
  await finish(state, 4)
  expect(scripts(state).length).toBe(4)
  await ui.unmount()
})
test('Z2a refresh reads waits from the store, shows the live one, counts it and deletes expired and old-format keys', options, async ($, on) => {
  const state = setup(on, true, false)
  const store = new Map<string, unknown>()
  const statuses: (string | undefined)[] = []
  on('store.get', (_, e) => ({ value: store.get(e.key) }))
  on('store.set', (_, e) => { store.set(e.key, e.value); return { value: undefined } })
  on('store.delete', (_, e) => { store.delete(e.key); return { value: undefined } })
  on('store.keys', () => ({ value: [...store.keys()] }))
  on('ui.status', (_, e) => { statuses.push(e.text); return { value: undefined } })
  on('ui.toast', () => ({ value: undefined }))
  const nowMs = Date.now()
  state.sessions = [
    { sessionId: 'local_w', cwd: state.cwd, title: '等待者', isRunning: false, lastActivityAt: new Date(nowMs - 3 * 60000).toISOString() },
    { sessionId: 'local_s', cwd: state.cwd, title: '舊請求', isRunning: true, lastActivityAt: new Date(nowMs - 13 * 60000).toISOString() }
  ]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  store.set('waiting:local_w:c1', { kind: 'permission', tool: 'Bash', at: nowMs - 2 * 60000 })
  store.set('waiting:local_s:c2', { kind: 'permission', tool: 'Edit', at: nowMs - 12 * 60000 })
  store.set('waiting:local_w:c0', { kind: 'permission', tool: 'Bash', at: nowMs - 25 * 60 * 60000 })
  store.set('waiting:local_old', { kind: 'permission', tool: 'Bash', at: nowMs - 60000 })
  store.set('waiting:local_w:bad', { kind: 'nope', at: nowMs - 60000 })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  for (let i = 0; i < 30; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect([...store.keys()].filter(key => key.startsWith('waiting:')).sort()).toEqual(['waiting:local_s:c2', 'waiting:local_w:c1'])
  expect(statuses.at(-1)).toBe('1 等你 · 1 執行中')
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '等你同意：Bash · 2 分鐘前' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '同意請求 12 分鐘前：Edit' })).not.toBe(undefined)
  await ui.unmount()
})

test('board-session-scope the panel session is marked and raises no finished toast even when the session list holds it', options, async ($, on) => {
  const state = setup(on)
  const toasts: string[] = []
  const self = { sessionId: 'local_me', cwd: state.cwd, title: 'This one', isRunning: true, lastActivityAt: Date.now() }
  state.self = self
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other one', isRunning: true }, { ...self }, { sessionId: 'local_elsewhere', cwd: 'C:\\Unrelated', title: 'Elsewhere', isRunning: true }]
  state.document = { scannedRoots: [state.cwd, 'C:\\Unrelated'], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const text = async () => (await ui.findAll({ type: 'Text' })).map(item => String(item.text))
  expect((await text()).filter(item => item.includes('This one'))).toEqual(['本 Session · This one'])
  expect(await text()).toContain('Other one')
  expect(await text()).not.toContain('Elsewhere')
  self.isRunning = false
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other one', isRunning: false, lastActivityAt: Date.now() }, { ...self }]
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(toasts).toEqual(['「Other one」已跑完'])
  state.self = null
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other one', isRunning: false, lastActivityAt: Date.now() }]
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 3)
  expect((await text()).filter(item => item.includes('This one'))).toEqual(['本 Session · This one'])
  expect(await text()).toContain('Other one')
  await ui.unmount()
})
test('board-session-scope the marker stays visible at 40 columns with a long title', options, async ($, on) => {
  const state = setup(on)
  state.self = { sessionId: 'local_me', cwd: state.cwd, title: '修正工作總覽面板的長標題範例文字內容很長很長很長', isRunning: true, lastActivityAt: Date.now() }
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: 40 }, surface: 'desktop' })
  const texts = (await ui.findAll({ type: 'Text' })).map(item => String(item.text))
  expect(texts.some(item => item.startsWith('本 Session · 修正工作總覽面板'))).toBe(true)
  await ui.unmount()
})
test('board-session-scope a toast already shown is not repeated after switching repo and back', options, async ($, on) => {
  const state = setup(on, true, false)
  const store = new Map<string, unknown>()
  const toasts: string[] = []
  on('store.get', (_, e) => ({ value: store.get(e.key) }))
  on('store.set', (_, e) => { store.set(e.key, e.value); return { value: undefined } })
  on('store.delete', (_, e) => { store.delete(e.key); return { value: undefined } })
  on('store.keys', () => ({ value: [...store.keys()] }))
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  state.sessions = [{ sessionId: 'local_w', cwd: state.cwd, title: 'Waiter', isRunning: false, lastActivityAt: new Date(Date.now() - 20000).toISOString() }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  store.set('waiting:local_w:c1', { kind: 'question', tool: null, at: Date.now() - 5000 })
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(toasts).toEqual(['「Waiter」等你回答'])
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: 'E:\\Second' })
  await finish(state, 3)
  await $.classic.CwdChanged({ old_cwd: 'E:\\Second', new_cwd: state.cwd })
  await finish(state, 4)
  expect(toasts).toEqual(['「Waiter」等你回答'])
})
const settle = async () => { for (let i = 0; i < 30; i++) await new Promise(resolve => setTimeout(resolve, 0)) }
test('board-session-scope a session lookup that never answers does not hold back the rest of the board', options, async ($, on) => {
  const state = setup(on)
  state.selfHang = true
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other one', isRunning: false, lastActivityAt: Date.now() }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const texts = async () => (await ui.findAll({ type: 'Text' })).map(item => String(item.text))
  expect(await texts()).toContain('Other one')
  await state.clock!.advance(SELF_SESSION_TIMEOUT_MS)
  await settle()
  expect(await texts()).toContain('Other one')
  expect((await texts()).some(item => item.startsWith('本 Session'))).toBe(false)
  await ui.unmount()
})
test('board-session-scope a late session lookup adds the panel session after the board is shown', options, async ($, on) => {
  const state = setup(on)
  let answer: () => void = () => undefined
  state.selfGate = new Promise<void>(resolve => { answer = resolve })
  state.self = { sessionId: 'local_me', cwd: state.cwd, title: 'This one', isRunning: true, lastActivityAt: Date.now() }
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other one', isRunning: false, lastActivityAt: Date.now() }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const texts = async () => (await ui.findAll({ type: 'Text' })).map(item => String(item.text))
  expect(await texts()).toContain('Other one')
  expect(await texts()).not.toContain('本 Session · This one')
  answer()
  await settle()
  expect(await texts()).toContain('本 Session · This one')
  expect(await texts()).toContain('Other one')
  expect(scripts(state).length).toBe(1)
  await ui.unmount()
})
test('board-session-scope the next refresh shows the panel session from the previous answer while the lookup hangs', options, async ($, on) => {
  const state = setup(on)
  state.self = { sessionId: 'local_me', cwd: state.cwd, title: 'This one', isRunning: true, lastActivityAt: Date.now() }
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other one', isRunning: false, lastActivityAt: Date.now() }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const texts = async () => (await ui.findAll({ type: 'Text' })).map(item => String(item.text))
  expect(await texts()).toContain('本 Session · This one')
  state.selfHang = true
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other renamed', isRunning: false, lastActivityAt: Date.now() }]
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(await texts()).toContain('Other renamed')
  expect(await texts()).toContain('本 Session · This one')
  await ui.unmount()
})

test('F-003 the cache hit lookup does not hold back a board refresh and is added when it finishes', options, async ($, on) => {
  const state = setup(on)
  const guid = '11111111-2222-3333-4444-555555555555'
  const usageCalls: string[][] = []
  let finishUsage: () => void = () => undefined
  const usageGate = new Promise<void>(resolve => { finishUsage = resolve })
  state.self = { sessionId: `local_${guid}`, cwd: state.cwd, title: 'This one', isRunning: true, lastActivityAt: Date.now() }
  state.sessions = [{ sessionId: 'local_other', cwd: state.cwd, title: 'Other one', isRunning: false, lastActivityAt: Date.now() }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  on('fs.stat', () => ({ value: { kind: 'file', size: 0, mtimeMs: 0, isLink: false } }))
  state.usage = async argv => {
    usageCalls.push([...argv])
    await usageGate
    return result(['transcript=C:\\t.jsonl', `session_id=${guid}`, 'main_status=ok', 'main_input_tokens=100', 'main_cache_write_tokens=100', 'main_cache_read_tokens=800', 'last_write_time_utc=2026-12-20T00:00:00Z'].join('\n'))
  }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(scripts(state).filter(call => call.argv.some(item => String(item).endsWith('Get-LineStatus.ps1'))).length).toBe(1)
  // 第二次更新時用量查詢仍未結束：面板照常發佈，命中率沒有資料，不重複啟動查詢。
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await waitFor(() => scripts(state).filter(call => call.argv.some(item => String(item).endsWith('Get-LineStatus.ps1'))).length >= 2 && state.active === 0, state.calls)
  await settle()
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '無資料' })).not.toBe(undefined)
  expect(usageCalls.length).toBe(1)
  finishUsage()
  await settle()
  expect(await ui.find({ type: 'Text', text: '80.0%' })).not.toBe(undefined)
  await ui.unmount()
})

type Feed = { value: Board | null; shape: string }
const boardFeed = (on: On): Feed => {
  const feed: Feed = { value: null, shape: 'snapshot-12' }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(feed.value, feed.shape) : next(e))
  return feed
}
const withMountedBoard = async ($: Engine, feed: Feed, value: Board | null, surface: 'desktop' | 'terminal', body: (ui: Awaited<ReturnType<Engine['ui']['mount']>>) => Promise<void>, shape = 'snapshot-12') => {
  feed.value = value
  feed.shape = shape
  const ui = await $.ui.mount({ ...PANE, surface })
  try { await body(ui) } finally { await ui.unmount() }
}
test('Z7-m the page shows no status badge on either surface and the header holds only the current location', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const failed = buildBoard({ ok: false, error: 'boom' }, { ok: true, value: [] }, new Date())
  const located: Board = { ...withAttention, currentLabel: 'repo · main' }
  for (const surface of ['desktop', 'terminal'] as const) {
    for (const value of [snapshot, located, failed]) {
      await withMountedBoard($, feed, value, surface, async ui => {
        const texts = (await ui.findAll({ type: 'Text' })).map(item => String(item.text))
        expect(texts.some(text => text.startsWith('● '))).toBe(false)
      })
    }
    await withMountedBoard($, feed, located, surface, async ui => {
      expect(await ui.find({ type: 'Text', text: 'repo · main' })).not.toBe(undefined)
      const header = (await ui.findAll({ type: 'Box' })).find(item => item.props.justifyContent === 'space-between' && String(item.text) === 'repo · main')
      expect(header).not.toBe(undefined)
    })
  }
})
test('Z7-n the summary bar colours its numbers by state and keeps the caption row untruncated', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const base = snapshot.summary
  const cases: [Board['summary'], string, string, string | undefined][] = [
    [{ ...base, attention: 2, attentionTone: 'error', executors: { usable: 1, total: 2, codexAllDown: true, recoveryMs: null } }, '2', 'error', 'Codex 暫停'],
    [{ ...base, attention: 1, attentionTone: 'warning', executors: { usable: 1, total: 2, codexAllDown: false, recoveryMs: null } }, '1', 'warning', '部分可用'],
    [{ ...base, attention: 0, attentionTone: null, executors: { usable: 2, total: 2, codexAllDown: false, recoveryMs: null } }, '0', undefined, '全部可用']
  ]
  for (const [summary, count, color, caption] of cases) {
    await withMountedBoard($, feed, { ...snapshot, summary }, 'desktop', async ui => {
      const texts = await ui.findAll({ type: 'Text' })
      const number = texts.find(item => item.props.size === 'heading' && item.text === count)
      expect(number?.props.color).toBe(color)
      expect(number?.props.dimColor === true).toBe(count === '0')
      const captionText = texts.find(item => item.text === caption)
      expect(captionText).not.toBe(undefined)
      expect(captionText?.props.wrap).toBe(undefined)
      expect(captionText?.props.size).toBe('caption')
      const executors = texts.find(item => item.props.size === 'heading' && item.text === `${summary.executors?.usable} / ${summary.executors?.total}`)
      expect(executors?.props.color).toBe(caption === 'Codex 暫停' ? 'error' : caption === '部分可用' ? 'warning' : undefined)
    })
  }
  const paused: Board = { ...snapshot, summary: { ...base, executors: { usable: 0, total: 2, codexAllDown: true, recoveryMs: Date.UTC(2026, 11, 4, 9, 21) } } }
  await withMountedBoard($, feed, paused, 'desktop', async ui => {
    expect((await ui.findAll({ type: 'Text' })).some(item => /^派工暫停 · 恢復 \d\d\/\d\d \d\d:\d\d$/.test(String(item.text)))).toBe(true)
  })
})
test('Z7-o section titles split into a name and a dimmed suffix and the dividers keep their roles', async ($, on) => {
  mock.store(on, expandAll)
  const feed = boardFeed(on)
  await withMountedBoard($, feed, snapshot, 'desktop', async ui => {
    const toggle = await ui.find({ type: 'Button', key: 'toggle-running' })
    expect(toggle).not.toBe(undefined)
    const title = await ui.find({ type: 'Text', text: 'Session 與派工 1 項 ▾' })
    expect(title?.props.dimColor).toBe(undefined)
    expect(title?.props.weight).toBe('medium')
    const suffixes = (await ui.findAll({ type: 'Text' })).filter(item => String(item.text).trim() === '1 項 ▾')
    expect(suffixes.map(item => item.props.dimColor)).toContain(true)
    const dividers = (await ui.findAll({ type: 'Svg' })).filter(item => item.props.alt === '分隔線')
    expect(dividers.filter(item => item.props.source === LIGHT_DIVIDER_SVG).length).toBe(2)
    expect(dividers.filter(item => item.props.source === DIVIDER_SVG).length).toBe(1)
    expect(dividers.length).toBe(3)
  })
  await withMountedBoard($, feed, snapshot, 'terminal', async ui => {
    expect((await ui.findAll({ type: 'Svg' })).length).toBe(0)
    expect((await ui.findAll({ type: 'Text', text: /^─+$/ })).length).toBe(1)
  })
})
test('Z7-p line badges use their tone background and the attention card badge is neutral grey', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const badges: BoardRow = { ...row, name: 'line', badge: { text: '審查失敗', tone: 'error' } }
  const value: Board = { ...withAttention, sections: { ...withAttention.sections, lines: section([badges, { ...row, name: 'other', badge: { text: '派工中 · 審查', tone: 'success' } }]) } }
  await withMountedBoard($, feed, value, 'desktop', async ui => {
    const boxes = await ui.findAll({ type: 'Box' })
    expect(boxes.filter(item => item.text === '審查失敗').map(item => item.props.backgroundColor)).toContain(BADGE_BG.error)
    expect(boxes.filter(item => item.text === '派工中 · 審查').map(item => item.props.backgroundColor)).toContain(BADGE_BG.success)
    expect(boxes.filter(item => item.text === '等你同意').map(item => item.props.backgroundColor)).toContain(NEUTRAL_BADGE_BG)
    expect((await ui.findAll({ type: 'Text', text: '等你同意' })).map(item => item.props.dimColor)).toContain(true)
    expect(boxes.find(item => item.key === 'attention')?.props.backgroundColor).toBe(TONE_BG.error)
  })
  const onlyWarning: Board = { ...withAttention, attention: [attentionItems[0]] }
  await withMountedBoard($, feed, onlyWarning, 'desktop', async ui => {
    expect((await ui.findAll({ type: 'Box' })).find(item => item.key === 'attention')?.props.backgroundColor).toBe(TONE_BG.warning)
  })
})
test('Z7-q the ended dispatch filter, page controls and hint use the new labels and spacing', async ($, on) => {
  mock.store(on, expandAll)
  const feed = boardFeed(on)
  const items = Array.from({ length: 25 }, (_, index) => endedItem(`ended-${String(index).padStart(2, '0')}`, index % 5 === 0))
  const value: Board = { ...snapshot, ended: { ...endedOf(items), note: '僅列出最近 25 筆（共 40 筆紀錄）' } }
  await withMountedBoard($, feed, value, 'desktop', async ui => {
    await openSubview(ui, 'dispatchHistory')
    expect(await ui.find({ type: 'Text', text: '全部（25 筆）' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: '僅失敗（5 筆）' })).not.toBe(undefined)
    const boxes = await ui.findAll({ type: 'Box' })
    const spaced = (text: string) => boxes.find(item => String(item.text).includes(text) && item.props.paddingX === 'xs' && item.props.paddingY === 'xs')
    expect(spaced('全部（25 筆）')).not.toBe(undefined)
    expect(spaced('第 1 / 3 頁')).not.toBe(undefined)
    expect(boxes.find(item => item.text === '僅列出最近 25 筆（共 40 筆紀錄）')?.props.paddingX).toBe('xs')
    expect((await ui.find({ type: 'Text', text: '下一頁' }))?.props.dimColor).toBe(undefined)
    expect((await ui.find({ type: 'Text', text: '上一頁' }))?.props.color).toBe(DISABLED_TEXT)
    expect((await ui.find({ type: 'Text', text: '第 1 / 3 頁' }))?.props.dimColor).toBe(true)
    await ui.press({ key: 'ended-page-last' })
    expect((await ui.find({ type: 'Text', text: '最末頁' }))?.props.color).toBe(DISABLED_TEXT)
    await ui.press({ key: 'ended-filter-abnormal' })
    expect(await ui.find({ type: 'Text', text: '僅失敗（5 筆）' })).not.toBe(undefined)
  })
  const clean: Board = { ...snapshot, ended: endedOf([endedItem('only-success', false, 2)]) }
  await withMountedBoard($, feed, clean, 'desktop', async ui => {
    await openSubview(ui, 'dispatchHistory')
    await ui.press({ key: 'ended-filter-abnormal' })
    const empty = await ui.find({ type: 'Text', text: '沒有失敗的派工紀錄。' })
    expect(empty).not.toBe(undefined)
    expect(empty?.props.size).toBe('caption')
    expect((await ui.findAll({ type: 'Box' })).some(item => item.text === '沒有失敗的派工紀錄。' && item.props.paddingX === 'xs')).toBe(true)
  })
})
test('Z7-r the footer holds the dispatch diagnostics copy button and the page body has no diagnostics copy button', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const value: Board = { ...snapshot, dispatchDetail: '{"runs":[]}' }
  for (const surface of ['desktop', 'terminal'] as const) {
    await withMountedBoard($, feed, value, surface, async ui => {
      const keys = (await keysOf(ui, 'Button')).map(String)
      expect(keys.slice(-3)).toEqual(['copy-dispatch', 'cleanup-open', 'refresh'])
      expect(keys.indexOf('open-workRoots')).toBeGreaterThan(-1)
      expect(keys.indexOf('open-workRoots')).toBeLessThan(keys.indexOf('copy-dispatch'))
      const copy = await ui.find({ type: 'Button', key: 'copy-dispatch' })
      expect([copy?.props.plain, copy?.props.dimColor]).toEqual([undefined, undefined])
      expect((await ui.findAll({ type: 'Text', text: '複製派工診斷' })).filter(item => item.props.size === 'caption').length).toBe(0)
      expect(await ui.find({ type: 'Text', text: '複製診斷明細' })).toBe(undefined)
      expect(await ui.find({ type: 'Button', key: 'copy-diagnostic' })).toBe(undefined)
    })
  }
  const failed = buildBoard({ ok: false, error: 'boom' }, { ok: true, value: [] }, new Date())
  await withMountedBoard($, feed, failed, 'desktop', async ui => {
    expect(await ui.find({ type: 'Button', key: 'copy-diagnostic' })).not.toBe(undefined)
    expect((await ui.findAll({ type: 'Text' })).some(item => /複製診斷明細/.test(String(item.text)))).toBe(true)
    expect(await ui.find({ type: 'Button', key: 'copy-dispatch' })).toBe(undefined)
  })
})
test('Z7-s abnormal states are red on the right while names stay plain, and ended results are coloured by outcome', async ($, on) => {
  mock.store(on, expandAll)
  const feed = boardFeed(on)
  const executor: BoardRow = { ...row, name: 'acct-limit', tag: 'Codex', right: '已達上限', rightTone: 'error', dot: 'error', wrap: true, extra: [{ text: '恢復 12/04 17:21（約 3 小時後）', tone: 'warning' }, { text: ' · ', tone: 'normal' }, { text: '上次派工完成 · 1 小時前', tone: 'normal' }] }
  const detached: BoardRow = { ...row, name: 'detached-root', right: '未在分支上', rightTone: 'warning', dot: 'warning' }
  const segment = (text: string, tone: 'normal' | 'warning' | 'error') => ({ text, tone })
  const failed: BoardRow = { ...row, name: 'failed-run', detail: [segment('失敗（超過時限）', 'error')] }
  const rejected: BoardRow = { ...row, name: 'rejected-run', detail: [segment('被拒絕（額度用完）', 'warning')] }
  const value: Board = { ...snapshot, sections: { ...snapshot.sections, executors: section([executor]), workRoots: section([detached]) }, ended: endedOf([{ row: failed, abnormal: true, runCount: 1 }, { row: rejected, abnormal: false, runCount: 1 }]) }
  await withMountedBoard($, feed, value, 'desktop', async ui => {
    const texts = await ui.findAll({ type: 'Text' })
    const named = (text: string) => texts.filter(item => item.text === text)
    const colours = (text: string) => named(text).map(item => item.props.color)
    expect(colours('acct-limit')).not.toContain('error')
    expect(colours('已達上限')).toContain('error')
    expect(colours('恢復 12/04 17:21（約 3 小時後）')).toContain('warning')
    expect(colours('上次派工完成 · 1 小時前')).not.toContain('warning')
    expect(named('上次派工完成 · 1 小時前').map(item => item.props.dimColor)).toContain(true)
  })
  await withMountedBoard($, feed, value, 'desktop', async ui => {
    await openSubview(ui, 'workRoots')
    expect((await ui.findAll({ type: 'Text', text: '未在分支上' })).map(item => item.props.color)).toContain('warning')
    await backToOverview(ui)
    await openSubview(ui, 'dispatchHistory')
    const texts = await ui.findAll({ type: 'Text' })
    expect(texts.filter(item => item.text === '失敗（超過時限）').map(item => item.props.color)).toContain('error')
    expect(texts.filter(item => item.text === '被拒絕（額度用完）').map(item => item.props.color)).toContain('warning')
    await backToOverview(ui)
  })
})
test('Z7-t a snapshot with the previous shape is treated as absent and the current shape renders', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  await withMountedBoard($, feed, snapshot, 'desktop', async ui => {
    expect(await ui.find({ type: 'Text', text: '正在取得工作總覽資料…' })).toBe(undefined)
    expect(await ui.find({ type: 'Box', key: 'row-running-0' })).not.toBe(undefined)
  }, 'snapshot-12')
  await withMountedBoard($, feed, snapshot, 'desktop', async ui => {
    expect(await ui.find({ type: 'Text', text: '正在取得工作總覽資料…' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Box', key: 'row-running-0' })).toBe(undefined)
  }, 'snapshot-' + '10')
})
test('Z7-w the empty lines section names the 24 hour window', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const value: Board = { ...snapshot, sections: { ...snapshot.sections, lines: { rows: [], total: 0, errorMessage: null } } }
  await withMountedBoard($, feed, value, 'desktop', async ui => {
    const text = await ui.find({ type: 'Text', text: '最近 24 小時沒有活動的工作線，較早的線列在「停擺的線」與「已結束的線」。' })
    expect(text?.props.size).toBe('caption')
    expect((await ui.findAll({ type: 'Text' })).some(item => String(item.text).includes('3 天'))).toBe(false)
  })
})

const codexAccounts = (...names: string[]) => ({ runs: [], accounts: names.map(name => ({ Name: name, Platform: 'codex' })), totalCount: 0, warnings: [], error: null })
test('subviews-7 the timer refresh skips the quota query and every tenth tick runs it', options, async ($, on) => {
  const state = setup(on)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 60 }], warnings: [], dispatch: codexAccounts('a') }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(scripts(state)[0].argv.includes('-SkipQuota')).toBe(false)
  await advanceTicks(state, 9)
  expect(scripts(state).length).toBe(10)
  for (const call of scripts(state).slice(1, 10)) expect(call.argv.includes('-SkipQuota')).toBe(true)
  await advanceTicks(state, 1)
  expect(scripts(state).length).toBe(11)
  expect(scripts(state)[10].argv.includes('-SkipQuota')).toBe(false)
  await advanceTicks(state, 10)
  expect(scripts(state).length).toBe(21)
  for (const call of scripts(state).slice(11, 20)) expect(call.argv.includes('-SkipQuota')).toBe(true)
  expect(scripts(state)[20].argv.includes('-SkipQuota')).toBe(false)
})
test('subviews-7 the footer refresh never runs the quota query', options, async ($, on) => {
  const state = setup(on)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 60 }], warnings: [], dispatch: codexAccounts('a') }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'refresh' })
  await finish(state, 2)
  expect(scripts(state).length).toBe(2)
  expect(scripts(state).at(-1)?.argv.includes('-SkipQuota')).toBe(true)
  await ui.unmount()
})
test('subviews-7 a login failure and a reached limit stay on the board after refreshes without quota', options, async ($, on) => {
  const state = setup(on)
  state.document = {
    scannedRoots: [state.cwd], lines: [], workRoots: [], warnings: [], dispatch: { ...codexAccounts('a', 'b'), accounts: [...codexAccounts('a', 'b').accounts, { Name: 'Antigravity', Platform: 'antigravity' }] },
    quota: [{ Name: 'a', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\Users\\X\\.codex-a' }, { Name: 'b', State: 'unknown', ErrorKind: 'limit-reached' }]
  }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(scripts(state)[1].argv.includes('-SkipQuota')).toBe(true)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Box', key: 'attention-account:a' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: /^Codex 暫停/ })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '登入失效' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '已達上限' })).not.toBe(undefined)
  await ui.unmount()
})
const agyUsage = [
  { Group: 'Gemini Models', Id: 'gemini-weekly', Window: 'weekly', RemainingPercent: 6.1, ResetsAtUtc: '2026-12-13T06:14:43Z' },
  { Group: 'Gemini Models', Id: 'gemini-5h', Window: '5h', RemainingPercent: 98.4, ResetsAtUtc: '2026-12-09T09:30:30Z' }
]
const withAgy = (usage: typeof agyUsage | null, usageError: string | null = null) => ({ ...codexAccounts('a'), accounts: [...codexAccounts('a').accounts, { Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: usage, UsageError: usageError }] })
test('subviews-8 the Antigravity quota stays in the quota subview after refreshes without quota and the main row is unchanged', options, async ($, on) => {
  const state = setup(on)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], warnings: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 60 }], dispatch: withAgy(agyUsage) }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(scripts(state)[0].argv.includes('-SkipQuota')).toBe(false)
  for (const round of [2, 3]) {
    await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
    await finish(state, round)
    expect(scripts(state)[round - 1].argv.includes('-SkipQuota')).toBe(true)
  }
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '可用' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'Gemini Models' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '執行者狀態 2 個 ▾' })).not.toBe(undefined)
  await openSubview(ui, 'quota')
  expect(await ui.find({ type: 'Text', text: 'Gemini Models' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '剩 98%' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '沒有額度資料' })).toBe(undefined)
  expect((await ui.findAll({ type: 'Text' })).some(item => /^額度更新於 .+ · 每 10 分鐘自動更新$/.test(String(item.text)))).toBe(true)
  await ui.unmount()
})
test('subviews-8 an Antigravity row says there is no data when nothing was ever returned', options, async ($, on) => {
  const state = setup(on)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], warnings: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 60 }], dispatch: withAgy(null) }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(ui, 'quota')
  expect(await ui.find({ type: 'Text', text: '沒有額度資料' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'Gemini Models' })).toBe(undefined)
  await ui.unmount()
})
test('subviews-8 a failed Antigravity query replaces the retained usage, stays through refreshes without quota and clears on the next success', options, async ($, on) => {
  const state = setup(on)
  const document = (dispatch: ReturnType<typeof withAgy>) => ({ scannedRoots: [state.cwd], lines: [], workRoots: [], warnings: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 60 }], dispatch })
  state.document = document(withAgy(agyUsage))
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await openSubview(ui, 'quota')
  expect(await ui.find({ type: 'Text', text: 'Gemini Models' })).not.toBe(undefined)
  state.document = document(withAgy(null, '查詢逾時（10 秒）'))
  await ui.press({ key: 'quota-requery' })
  await finish(state, 2)
  expect(scripts(state)[1].argv.includes('-SkipQuota')).toBe(false)
  expect(await ui.find({ type: 'Text', text: 'Gemini Models' })).toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'Antigravity · 無法取得：查詢逾時（10 秒）' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '沒有額度資料' })).toBe(undefined)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 3)
  expect(scripts(state)[2].argv.includes('-SkipQuota')).toBe(true)
  expect(await ui.find({ type: 'Text', text: 'Antigravity · 無法取得：查詢逾時（10 秒）' })).not.toBe(undefined)
  state.document = document(withAgy(agyUsage))
  await ui.press({ key: 'quota-requery' })
  await finish(state, 4)
  expect(scripts(state)[3].argv.includes('-SkipQuota')).toBe(false)
  expect(await ui.find({ type: 'Text', text: 'Gemini Models' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'Antigravity · 無法取得：查詢逾時（10 秒）' })).toBe(undefined)
  await ui.unmount()
})
test('subviews-8 the quota subview title counts executors, not Antigravity group rows', options, async ($, on) => {
  const state = setup(on)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], warnings: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 60 }], dispatch: withAgy([...agyUsage, { Group: 'Claude and GPT models', Id: 'c-5h', Window: '5h', RemainingPercent: 70, ResetsAtUtc: null }]) }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  expect(await ui.find({ type: 'Text', text: '執行者狀態 2 個 ▾' })).not.toBe(undefined)
  await openSubview(ui, 'quota')
  expect(await ui.find({ type: 'Text', text: ' 2 個' })).not.toBe(undefined)
  await ui.unmount()
})
test('subviews-7 refreshes without quota keep the stored alert signature', options, async ($, on) => {
  const state = setup(on, true, false)
  const toasts: string[] = []
  const saved: unknown[] = []
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 10, PrimaryResetsAtLocal: 'T' }], warnings: [], dispatch: codexAccounts() }
  on('store.get', (_, e, next) => e.key === 'quota-alert' ? { value: null } : next(e))
  on('store.set', (_, e, next) => { if (e.key !== 'quota-alert') return next(e); saved.push(e.value); return { value: undefined } })
  on('ui.toast', (_, e) => { toasts.push(e.text); return { value: undefined } })
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  expect(saved).toEqual(['a@T'])
  expect(toasts).toEqual(['Codex 5 小時額度：a 剩 10%'])
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 3)
  expect(scripts(state).slice(1).every(call => call.argv.includes('-SkipQuota'))).toBe(true)
  expect(saved).toEqual(['a@T'])
  expect(toasts.length).toBe(1)
})
test('subviews-7 the pending quota text survives the late panel session rebuild', options, async ($, on) => {
  const state = setup(on)
  let seeded = false
  on('state.get', ($, e, next) => e.key === 'snapshot' && seeded ? snapshotAnswer(snapshot) : next(e))
  on('state.set', ($, e, next) => { if (e.key === 'snapshot') seeded = false; return next(e) })
  state.failure = 'old'
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  state.failure = ''
  seeded = true
  const before = scripts(state).length
  let answer: () => void = () => undefined
  state.selfGate = new Promise<void>(resolve => { answer = resolve })
  state.self = { sessionId: 'local_me', cwd: state.cwd, title: 'This one', isRunning: true, lastActivityAt: Date.now() }
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'refresh' })
  await finish(state, before + 1)
  expect(scripts(state).length).toBe(before + 1)
  expect(scripts(state).at(-1)?.argv.includes('-SkipQuota')).toBe(true)
  await ui.press({ key: 'open-quota' })
  const pending = /尚未取得額度資料，稍後自動查詢。/
  expect(await ui.find({ type: 'Text', text: pending })).not.toBe(undefined)
  answer()
  await settle()
  expect(await ui.find({ type: 'Text', text: pending })).not.toBe(undefined)
  await ui.press({ key: 'back-overview' })
  await ui.unmount()
})
test('subviews-7 a quota request during a running refresh runs right after it', options, async ($, on) => {
  const state = setup(on)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 60 }], warnings: [], dispatch: codexAccounts('a') }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  state.failure = 'defer'
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await waitFor(() => !!state.release, state.calls)
  for (let i = 0; i < 10; i++) {
    await state.clock!.advance(60000)
    for (let step = 0; step < 10; step++) await new Promise(resolve => setTimeout(resolve, 0))
  }
  expect(scripts(state).length).toBe(2)
  state.failure = ''
  state.release?.()
  await finish(state, 3)
  expect(scripts(state).length).toBe(3)
  expect(scripts(state)[1].argv.includes('-SkipQuota')).toBe(true)
  expect(scripts(state)[2].argv.includes('-SkipQuota')).toBe(false)
  expect(state.peak).toBe(1)
})

test('subviews-1 every subview opens from the overview and returns with the back button', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  for (const [id, title] of [['quota', /^執行者額度/], ['dispatchHistory', /^派工歷史/], ['closedLines', /^已結束的線/], ['workRoots', /^工作目錄/]] as const) {
    await ui.press({ key: `open-${id}` })
    expect(await ui.find({ type: 'Button', key: 'back-overview' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: title })).not.toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'toggle-running' })).toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'refresh' })).toBe(undefined)
    await ui.press({ key: 'back-overview' })
    expect(await ui.find({ type: 'Button', key: 'toggle-running' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'back-overview' })).toBe(undefined)
  }
  await ui.unmount()
})
test('subviews-1 a background refresh while a subview is open shows the new data', options, async ($, on) => {
  const state = setup(on)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [{ Path: 'D:\\Work\\Before' }], quota: [], warnings: [] }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'open-workRoots' })
  expect(await ui.find({ type: 'Text', text: 'Before' })).not.toBe(undefined)
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [{ Path: 'D:\\Work\\After' }], quota: [], warnings: [] }
  await $.classic.CwdChanged({ old_cwd: state.cwd, new_cwd: state.cwd })
  await finish(state, 2)
  expect(await ui.find({ type: 'Button', key: 'back-overview' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'After' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'Before' })).toBe(undefined)
  await ui.press({ key: 'back-overview' })
  await ui.unmount()
})
test('subviews-2 the overview shows four blocks, the navigation rows and the footer', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(snapshot) : next(e))
  for (const surface of ['desktop', 'terminal'] as const) {
    const ui = await $.ui.mount({ ...PANE, surface })
    expect(await keysOf(ui, 'Button')).toEqual(['toggle-executors', 'open-quota', 'toggle-running', 'toggle-lines', 'open-dispatchHistory', 'open-closedLines', 'open-workRoots', 'cleanup-open', 'refresh'])
    for (const title of ['派工歷史 3 筆 ›', '已結束的線 1 條 ›', '工作目錄 1 個 ›']) expect(await ui.find({ type: 'Text', text: title })).not.toBe(undefined)
    for (const key of ['toggle-endedDispatch', 'toggle-closedLines', 'toggle-workRoots']) expect(await ui.find({ type: 'Button', key })).toBe(undefined)
    for (const key of ['row-endedDispatch-0', 'row-closedLines-0', 'row-workRoots-0', 'row-quotaAccounts-0']) expect(await ui.find({ type: 'Box', key })).toBe(undefined)
    const texts = await ui.findAll({ type: 'Text' })
    expect(texts.some(item => /^剩 /.test(String(item.text)))).toBe(false)
    expect(texts.some(item => /^週 |無週視窗/.test(String(item.text)))).toBe(false)
    if (surface === 'desktop') expect((await ui.findAll({ type: 'Svg' })).some(item => /剩餘/.test(String(item.props.alt)))).toBe(false)
    else expect(texts.some(item => /[█░]/.test(String(item.text)))).toBe(false)
    await ui.unmount()
  }
})
test('subviews-3 the quota subview lists windows and reset times and the query button refreshes them', options, async ($, on) => {
  const state = setup(on)
  const quota = (remaining: number) => [{ Name: 'p', State: 'ok', PrimaryRemaining: remaining, PrimaryWindowMinutes: 300, PrimaryResetsAtLocal: '2026-12-09T05:30:00', SecondaryRemaining: 38, SecondaryResetsAtLocal: '2026-12-14T09:00:00' }]
  state.document = { scannedRoots: [state.cwd], lines: [], workRoots: [], quota: quota(68), warnings: [], dispatch: codexAccounts('p') }
  await $.session.start({ cwd: state.cwd, surface: 'desktop', isInteractive: true })
  await finish(state)
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'open-quota' })
  expect(await ui.find({ type: 'Text', text: '剩 68%' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '5 小時 · 12-09 05:30 重置 · 週 38%（12-14 09:00 重置）' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '額度更新於 剛剛 · 每 10 分鐘自動更新' })).not.toBe(undefined)
  state.document = { ...state.document, quota: quota(40) }
  await ui.press({ key: 'quota-requery' })
  await finish(state, 2)
  expect(scripts(state)[1].argv.includes('-SkipQuota')).toBe(false)
  expect(await ui.find({ type: 'Text', text: '剩 40%' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '剩 68%' })).toBe(undefined)
  state.failure = 'defer'
  await ui.press({ key: 'quota-requery' })
  await waitFor(() => !!state.release, state.calls)
  expect((await ui.find({ type: 'Button', key: 'quota-requery' }))?.props.label).toBe('查詢中…')
  expect(await ui.find({ type: 'Text', text: '正在查詢各帳號額度，完成後自動更新畫面。' })).not.toBe(undefined)
  state.failure = ''
  state.release?.()
  await finish(state, 3)
  expect(scripts(state)[2].argv.includes('-SkipQuota')).toBe(false)
  expect(await ui.find({ type: 'Text', text: '正在查詢各帳號額度，完成後自動更新畫面。' })).toBe(undefined)
  expect((await ui.find({ type: 'Button', key: 'quota-requery' }))?.props.label).toBe('重新查詢')
  await ui.press({ key: 'back-overview' })
  await ui.unmount()
})
test('subviews-4 the dispatch history subview keeps merging, filtering and paging', async ($, on) => {
  mock.store(on)
  const items = Array.from({ length: 25 }, (_, index) => endedItem(`ended-${String(index).padStart(2, '0')}`, index % 5 === 0))
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer({ ...snapshot, ended: endedOf(items) }) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const rows = async () => (await keysOf(ui, 'Box')).filter(key => /^row-endedDispatch-/.test(String(key))).length
  await ui.press({ key: 'open-dispatchHistory' })
  expect(await rows()).toBe(10)
  expect(await ui.find({ type: 'Text', text: '第 1 / 3 頁' })).not.toBe(undefined)
  await ui.press({ key: 'ended-page-next' })
  expect(await ui.find({ type: 'Text', text: '第 2 / 3 頁' })).not.toBe(undefined)
  await ui.press({ key: 'ended-filter-abnormal' })
  expect(await rows()).toBe(5)
  expect(await ui.find({ type: 'Text', text: /^第 \d+ \/ \d+ 頁$/ })).toBe(undefined)
  await ui.press({ key: 'back-overview' })
  await ui.unmount()
})
test('subviews-5 the closed lines subview lists the same rows and the 30 day note', async ($, on) => {
  mock.store(on)
  const noted: Board = { ...snapshot, sections: { ...snapshot.sections, closedLines: { ...snapshot.sections.closedLines, note: '超過 30 天沒有活動的線不列出' } } }
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(noted) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'open-closedLines' })
  expect(await ui.find({ type: 'Box', key: 'row-closedLines-0' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: 'closed-row' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Text', text: '超過 30 天沒有活動的線不列出' })).not.toBe(undefined)
  await ui.press({ key: 'back-overview' })
  await ui.unmount()
})
test('subviews-6 the work roots subview lists the same rows and the main checkout issue stays in the attention card', async ($, on) => {
  mock.store(on)
  on('state.get', ($, e, next) => e.key === 'snapshot' ? snapshotAnswer(withAttention) : next(e))
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'open-workRoots' })
  expect((await ui.find({ type: 'Box', key: 'row-workRoots-0' }))?.props.backgroundColor).toBe('#80808014')
  await ui.press({ key: 'back-overview' })
  expect(await ui.find({ type: 'Box', key: 'attention-directory:c:\\repo' })).not.toBe(undefined)
  expect(await ui.find({ type: 'Box', key: 'row-workRoots-0' })).toBe(undefined)
  await ui.unmount()
})

test('subviews-9 every button on every screen belongs to one tier and the footer buttons are standard', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const rich: Board = {
    ...withAttention,
    dispatchDetail: '{"runs":[]}',
    sections: { ...withAttention.sections, running: section([{ ...row, name: 'linked session', link: 'claude://claude.ai/epitaxy/local_1' }, { ...row, name: 'plain session' }]), executors: section([loginRow]) }
  }
  const items = Array.from({ length: 25 }, (_, index) => endedItem(`ended-${String(index).padStart(2, '0')}`, index % 5 === 0))
  await withMountedBoard($, feed, { ...rich, ended: endedOf(items) }, 'desktop', async ui => {
    await backToOverview(ui)
    await expectButtonTiers(ui)
    const footer = await keysOf(ui, 'Button')
    expect(footer.slice(-3)).toEqual(['copy-dispatch', 'cleanup-open', 'refresh'])
    for (const id of ['quota', 'dispatchHistory', 'closedLines', 'workRoots']) {
      await openSubview(ui, id)
      await expectButtonTiers(ui)
      await backToOverview(ui)
    }
  })
  const failed = buildBoard({ ok: false, error: 'boom' }, { ok: true, value: [] }, new Date())
  await withMountedBoard($, feed, failed, 'desktop', async ui => {
    await backToOverview(ui)
    await expectButtonTiers(ui, true)
  })
})
test('subviews-9 the footer stacks into two rows on a narrow pane', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const footerBox = async (ui: Mounted) => (await ui.findAll({ type: 'Box' })).find(item => item.props.paddingTop === 'xs' && String(item.text).includes('最後更新') && String(item.text).includes('重新整理'))
  for (const [columns, direction] of [[40, 'column'], [48, 'column'], [56, 'column'], [FOOTER_STACK_BELOW_COLUMNS - 1, 'column'], [FOOTER_STACK_BELOW_COLUMNS, 'row'], [FOOTER_STACK_BELOW_COLUMNS + 20, 'row']] as const) {
    feed.value = snapshot
    const ui = await $.ui.mount({ ...PANE, props: { ...PANE.props, bodyColumns: columns }, surface: 'desktop' })
    expect([columns, (await footerBox(ui))?.props.flexDirection]).toEqual([columns, direction])
    expect(await ui.find({ type: 'Button', key: 'refresh' })).not.toBe(undefined)
    await ui.unmount()
  }
})
test('subviews-9 a disabled cleanup button is grey static text', async ($, on) => {
  mock.store(on)
  const feed = boardFeed(on)
  const failed = buildBoard({ ok: false, error: 'boom' }, { ok: true, value: [] }, new Date())
  await withMountedBoard($, feed, failed, 'desktop', async ui => {
    await backToOverview(ui)
    const disabled = await ui.find({ type: 'Text', text: '清理…' })
    expect(disabled?.props.color).toBe(DISABLED_TEXT)
    expect(disabled?.props.dimColor).toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'cleanup-open' })).toBe(undefined)
  })
})

const ISO_HOUR = 3600000
const sessionBoard = (sessions: object[], now: Date): Board => buildBoard({ ok: true, value: { scannedRoots: ['C:\\repo'], lines: [], workRoots: [], quota: [], warnings: [] } }, { ok: true, value: sessions }, now)
test('layout-1 the overview lists the executors before the sessions and keeps the stalled lines last', async ($, on) => {
  mock.store(on, expandAll)
  const feed = boardFeed(on)
  const stalled: Board = { ...withAttention, sections: { ...withAttention.sections, stalledLines: section([{ ...row, name: 'stalled-row' }]) } }
  await withMountedBoard($, feed, stalled, 'desktop', async ui => {
    const boxes = (await keysOf(ui, 'Box')).filter(key => key === 'kpi' || key === 'attention' || String(key).startsWith('section-'))
    expect(boxes).toEqual(['kpi', 'attention', 'section-executors', 'section-running', 'section-lines', 'section-stalledLines'])
    expect((await keysOf(ui, 'Button')).filter(key => String(key).startsWith('toggle-'))).toEqual(['toggle-executors', 'toggle-running', 'toggle-lines', 'toggle-stalledLines'])
    const dividers = (await ui.findAll({ type: 'Svg' })).filter(item => item.props.alt === '分隔線')
    expect([dividers.filter(item => item.props.source === LIGHT_DIVIDER_SVG).length, dividers.filter(item => item.props.source === DIVIDER_SVG).length]).toEqual([3, 1])
  })
  await withMountedBoard($, feed, snapshot, 'desktop', async ui => {
    expect((await keysOf(ui, 'Box')).filter(key => String(key).startsWith('section-'))).toEqual(['section-executors', 'section-running', 'section-lines'])
    const dividers = (await ui.findAll({ type: 'Svg' })).filter(item => item.props.alt === '分隔線')
    expect([dividers.filter(item => item.props.source === LIGHT_DIVIDER_SVG).length, dividers.filter(item => item.props.source === DIVIDER_SVG).length]).toEqual([2, 1])
  })
})
test('layout-2 rows get vertical padding smaller than the section padding, in the overview and in the subviews', async ($, on) => {
  mock.store(on, expandAll)
  const feed = boardFeed(on)
  const detailed: Board = { ...snapshot, sections: { ...snapshot.sections, executors: section([{ ...row, name: 'account', detail: [{ text: '第二行', tone: 'normal' }] }]) } }
  await withMountedBoard($, feed, detailed, 'desktop', async ui => {
    for (const key of ['row-executors-0', 'row-running-0', 'row-lines-0']) expect([key, (await ui.find({ type: 'Box', key }))?.props.paddingY]).toEqual([key, 'xs'])
    for (const key of ['section-executors', 'section-running', 'section-lines']) {
      const box = await ui.find({ type: 'Box', key })
      expect([key, box?.props.paddingY, box?.props.gap]).toEqual([key, 'sm', 'xs'])
    }
    expect((await ui.find({ type: 'Text', text: '第二行' }))?.props.size).toBe('caption')
    for (const [id, rowGroup] of [['dispatchHistory', 'endedDispatch'], ['closedLines', 'closedLines'], ['workRoots', 'workRoots'], ['quota', 'quotaAccounts']] as const) {
      await openSubview(ui, id)
      expect([rowGroup, (await ui.find({ type: 'Box', key: `row-${rowGroup}-0` }))?.props.paddingY]).toEqual([rowGroup, 'xs'])
      await backToOverview(ui)
    }
  })
})
test('layout-3 the session block lists running and recent sessions and counts the older ones in the title', async ($, on) => {
  mock.store(on, expandAll)
  const feed = boardFeed(on)
  const now = new Date()
  const at = (ms: number) => now.getTime() - ms
  const board = sessionBoard([
    { sessionId: 'recent', cwd: 'C:\\repo', title: 'recent-one', isRunning: false, lastActivityAt: at(2 * ISO_HOUR) },
    { sessionId: 'old-running', cwd: 'C:\\repo', title: 'old-running-one', isRunning: true, lastActivityAt: at(30 * ISO_HOUR) },
    { sessionId: 'old', cwd: 'C:\\repo', title: 'old-idle-one', isRunning: false, lastActivityAt: at(25 * ISO_HOUR) },
    { sessionId: 'unknown', cwd: 'C:\\repo', title: 'unknown-time-one', isRunning: false }
  ], now)
  await withMountedBoard($, feed, board, 'desktop', async ui => {
    expect(await ui.find({ type: 'Text', text: /^Session 與派工 1 執行中 · 顯示 2 項，共 4 項 ▾$/ })).not.toBe(undefined)
    for (const name of ['recent-one', 'old-running-one']) expect(await ui.find({ type: 'Text', text: name })).not.toBe(undefined)
    for (const name of ['old-idle-one', 'unknown-time-one']) expect(await ui.find({ type: 'Text', text: name })).toBe(undefined)
  })
  const quiet = sessionBoard([{ sessionId: 'old', cwd: 'C:\\repo', title: 'old-idle-one', isRunning: false, lastActivityAt: at(48 * ISO_HOUR) }], now)
  await withMountedBoard($, feed, quiet, 'desktop', async ui => {
    expect(await ui.find({ type: 'Text', text: 'Session 與派工 顯示 0 項，共 1 項 ▾' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: /沒有最近 24 小時有活動的 Session，較舊的 Session 不列出/ })).not.toBe(undefined)
  })
})
