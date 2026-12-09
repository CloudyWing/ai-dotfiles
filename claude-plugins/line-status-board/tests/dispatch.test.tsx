import { expect, mock, test } from 'claude-code/testing'
import type { Engine, On } from 'claude-code'
import type { Board } from '../types'
import { buildBoard } from '../hooks/board/board'
import { durationText } from '../hooks/board/common'
import { dispatchDetailText, dispatchResultText, dispatchRow, parseDispatch, DISPATCH_PAGE_SIZE, dispatchTaskLabel, endedSource, endedView, lineDispatchBadge, mergeEndedRuns, pageEnded } from '../hooks/board/dispatch'
import type { Dispatch, DispatchRun, DispatchHistoryItem } from '../hooks/board/dispatch'
import { accountExtra, statusText, antigravityRow, codexQuotaRow, codexStatusRow, executorRows, executorSummary, quotaAccountRows } from '../hooks/board/quota'
import { parseScriptOutput, reusableScriptOutput, scriptSignature, SCRIPT_CACHE_KEY } from '../hooks/board/script'
import type { Document } from '../hooks/board/script'
import { parseSelfSessionId } from '../hooks/board/sessions'
import type { Session } from '../hooks/board/sessions'
import { ACTIVITY_TOLERANCE_MS } from '../hooks/board/waiting'
import type { WaitingEntry } from '../hooks/board/waiting'

const now = new Date('2026-11-16T12:00:00Z')
const base: DispatchRun = { RunKey: 'k', LineSlug: 'line-a', State: 'ended', TaskType: 'review', Profile: 'review', Account: 'acct-a', Model: 'model-x' }
const dispatch = (runs: DispatchRun[], extra: Partial<Dispatch> = {}): Dispatch => ({ runs, accounts: [], totalCount: runs.length, warnings: [], error: null, errorDetail: null, ...extra })
const segmentsText = (value: { text: string }[] | null | undefined) => (value || []).map(item => item.text).join('')
const documentWith = (value: unknown): Document => ({ scannedRoots: ['C:\\repo'], lines: [], workRoots: [], quota: [], warnings: [], dispatch: parseDispatch(value) })

test('Z2a parses the dispatch section emitted by the script and ignores unknown fields', () => {
  const emitted = String.raw`{"schema":"ai-agents.line-status.v1","scannedRoots":["C:\\repo"],"warnings":[],"workRoots":[],"lines":[],"quota":[],"dispatch":{"timeoutSeconds":1800,"turnEndGraceSeconds":60,"totalCount":3,"runs":[{"RunKey":"r1","LineSlug":"line-a","State":"running","LimitSource":"default","Account":"acct-a","Model":"model-x","StartedUtc":"2026-11-16T11:50:00Z","LastEventUtc":"2026-11-16T11:59:50Z","FutureField":{"x":1},"IsQuiet":"legacy","DurationSeconds":null},{"RunKey":"bad"},{"RunKey":"r2","LineSlug":"line-b","State":"ended","Result":"rejected","RejectionKind":"usage-limit","DurationSeconds":15.7}],"accounts":[{"Name":"acct-a","LastResult":"success","Unsupported":{"Profile":"review","Model":"model-x","ExpiresAtUtc":"2026-11-17T00:00:00Z"}},{"Name":"acct-b","Unsupported":[]},{"LastResult":"x"}],"warnings":["w\u8b66\u544a"],"error":null,"errorDetail":null}}`
  const parsed = parseScriptOutput(emitted)
  expect(parsed.ok).toBe(true)
  if (!parsed.ok) return
  const value = parsed.value.dispatch
  expect(value?.runs.map(run => run.RunKey)).toEqual(['r1', 'r2'])
  expect(value?.totalCount).toBe(3)
  expect(value?.accounts.map(account => account.Name)).toEqual(['acct-a', 'acct-b'])
  expect(value?.accounts[0].Unsupported).toEqual([{ Profile: 'review', Model: 'model-x' }])
  expect(value?.warnings).toEqual(['w警告'])
  expect(value?.error).toBe(null)
})
test('Z2a missing or malformed dispatch section keeps the rest of the board', () => {
  const old = parseScriptOutput(JSON.stringify({ scannedRoots: [], lines: [], workRoots: [], quota: [], warnings: [] }))
  expect(old.ok && old.value.dispatch).toBe(null)
  expect(parseDispatch('text')).toBe(null)
  expect(parseDispatch({ runs: 'x', accounts: null })).toEqual({ runs: [], accounts: [], totalCount: 0, warnings: [], error: null, errorDetail: null })
  expect(endedView(null, now).errorMessage).toBe('狀態腳本沒有提供派工資料，請更新腳本後重新整理')
  const failed = parseDispatch({ runs: [], accounts: [], error: '派工紀錄無法彙整', errorDetail: '找不到路徑 C:\\secret\\a.record.json' })
  expect(endedView(failed, now).errorMessage).toBe('派工紀錄無法彙整，請按「重新整理」再試一次')
  expect(endedView(failed, now).errorMessage).not.toMatch(/C:|secret/)
  expect(JSON.parse(dispatchDetailText(failed) ?? '{}').errorDetail).toBe('找不到路徑 C:\\secret\\a.record.json')
  const snap = buildBoard({ ok: true, value: documentWith(undefined) }, { ok: true, value: [] }, now)
  expect(snap.ended.errorMessage).not.toBe(null)
  expect(snap.sections.executors.errorMessage).toBe(null)
  expect(snap.dispatchDetail).toBe(null)
})
test('Z2a dispatch rows describe running, overdue, ended and unreadable runs without implying a stall', () => {
  const running = dispatchRow({ ...base, State: 'running', StartedUtc: '2026-11-16T11:35:00Z', LastEventUtc: '2026-11-16T11:59:50Z' }, now)
  expect([running.name, running.tag, running.right, running.dot, segmentsText(running.detail)]).toEqual(['line-a · 審查', 'acct-a', '已跑 25 分鐘', 'success', '最後事件 剛剛 · model-x'])
  const longGap = dispatchRow({ ...base, State: 'running', StartedUtc: '2026-11-16T10:30:00Z', LastEventUtc: '2026-11-16T11:40:00Z', Model: null }, now)
  expect([longGap.right, longGap.dot, segmentsText(longGap.detail), longGap.detail?.[0].tone]).toEqual(['已跑 1 小時 30 分', 'success', '最後事件 20 分鐘前', 'normal'])
  const noEvents = dispatchRow({ ...base, State: 'running', StartedUtc: '2026-11-16T11:59:30Z', TaskType: 'scan', Profile: 'test' }, now)
  expect([noEvents.name, noEvents.right, segmentsText(noEvents.detail)]).toEqual(['line-a · 派工', '已跑 30 秒', '尚無事件 · model-x'])
  const overdue = dispatchRow({ ...base, State: 'overdue', StartedUtc: '2026-11-16T10:00:00Z', LastEventUtc: '2026-11-16T10:20:00Z' }, now)
  expect([overdue.dot, overdue.right, segmentsText(overdue.detail)]).toEqual(['error', '2 小時前開始', '超過時限仍沒有結果，可能已中斷 · 最後事件 1 小時前'])
  const ok = dispatchRow({ ...base, Result: 'success', EndedUtc: '2026-11-16T11:10:00Z', DurationSeconds: 600 }, now)
  expect([ok.dot, ok.right, segmentsText(ok.detail), ok.tone]).toEqual(['inactive', '50 分鐘前', '完成 · 耗時 10 分鐘', 'normal'])
  const rejected = dispatchRow({ ...base, Result: 'rejected', RejectionKind: 'usage-limit', FailureReason: 'usage-limit', EndedUtc: '2026-11-14T11:00:00Z', DurationSeconds: 15.7 }, now)
  expect([rejected.dot, segmentsText(rejected.detail), rejected.tone]).toEqual(['warning', '被拒絕（額度用完） · 耗時 15 秒', 'dim'])
  const timeout = dispatchRow({ ...base, Result: 'failed', FailureReason: 'timeout', EndedUtc: '2026-11-16T11:30:00Z', DurationSeconds: 1800.2 }, now)
  expect([timeout.dot, segmentsText(timeout.detail)]).toEqual(['error', '失敗（超過時限） · 耗時 30 分鐘'])
  const unknown = dispatchRow({ ...base, Result: 'paused', EndedUtc: '2026-11-16T11:30:00Z' }, now)
  expect([unknown.dot, segmentsText(unknown.detail)]).toEqual(['inactive', '結果不明'])
  const invalid = dispatchRow({ RunKey: 'x', LineSlug: 'line-bad', State: 'invalid', RecordUpdatedUtc: '2026-11-16T11:00:00Z', Error: '執行紀錄無法讀取：x' }, now)
  expect([invalid.name, invalid.dot, invalid.tone, invalid.right]).toEqual(['line-bad · 紀錄無法讀取', 'error', 'error', '1 小時前'])
  for (const item of [running, longGap, noEvents, overdue, ok, rejected, timeout, unknown, invalid]) expect(JSON.stringify(item)).not.toMatch(/RunKey|\\\\|C:|usage-limit|timeout|scan|test|review/)
})
test('Z2a result texts follow the action the user can take', () => {
  expect(dispatchResultText('rejected', null, 'unauthorized')).toBe('被拒絕（登入失效）')
  expect(dispatchResultText('rejected', null, 'model-not-supported')).toBe('被拒絕（帳號不支援這個 model）')
  expect(dispatchResultText('rejected', null, 'other-kind')).toBe('被拒絕（服務端拒絕）')
  expect(dispatchResultText('failed', 'report-empty', null)).toBe('失敗（沒有產出報告）')
  expect(dispatchResultText('failed', 'launch-failed', null)).toBe('失敗（無法啟動）')
  expect(dispatchResultText('failed', 'something-new', null)).toBe('失敗（原因不明）')
  expect(dispatchResultText(null, null, null)).toBe('結果不明')
  expect([durationText(null), durationText(-1), durationText(59.9), durationText(3600)]).toEqual(['', '', '59 秒', '1 小時'])
})
test('Z2a every failure reason written by the Codex, Antigravity and Claude run records has a plain-language text', () => {
  const expected: Record<string, string> = {
    'timeout': '超過時限',
    'nonzero-exit': '執行異常結束',
    'no-last-message': '沒有產出結論',
    'response-empty': '沒有產出結論',
    'report-missing': '沒有產出報告',
    'report-empty': '沒有產出報告',
    'launch-failed': '無法啟動',
    'unauthorized': '登入失效',
    'agent-error': '執行時發生錯誤',
    'output-invalid': '輸出內容無法解讀',
    'permission-skipped': '需要的權限被略過',
    'questions-missing': '部分題目沒有回答',
    'source-changed': '唯讀的目標被改動',
    'demo-empty': '沒有產出 Demo 檔',
    'demo-path-invalid': 'Demo 檔的路徑不符規定',
    'demo-locked': 'Demo 目的地正被使用',
    'image-missing': '沒有產出圖片',
    'image-copy-failed': '圖片無法存到目的地',
    'dispatch-changed': '派遣檔在執行中被改動',
    'review-report-invalid': '審查報告格式不符',
  }
  for (const [reason, text] of Object.entries(expected)) {
    expect(dispatchResultText('failed', reason, null)).toBe(`失敗（${text}）`)
    expect(text).not.toContain(reason)
  }
  // 登入失效的失敗紀錄（Antigravity 以 failed 記錄）不被歸為原因不明。
  expect(dispatchResultText('failed', 'unauthorized', 'unauthorized')).toBe('失敗（登入失效）')
  expect(dispatchResultText('failed', 'toString', null)).toBe('失敗（原因不明）')
  expect(dispatchResultText('failed', null, null)).toBe('失敗（原因不明）')
})
test('Z2a antigravity run keeps its executor platform and records without the field still parse', () => {
  const parsed = parseDispatch({ runs: [{ RunKey: 'a', LineSlug: 'l', State: 'ended', ExecutorPlatform: 'antigravity', Account: 'agy' }, { RunKey: 'c', LineSlug: 'l', State: 'ended', ExecutorPlatform: 'codex', Account: 'agy' }, { RunKey: 'old', LineSlug: 'l', State: 'ended', Account: 'agy' }, { RunKey: 'bad', LineSlug: 'l', State: 'ended', ExecutorPlatform: 5 }], accounts: [], totalCount: 4, warnings: [], error: null })
  expect(parsed?.runs.map(run => [run.RunKey, run.ExecutorPlatform ?? null])).toEqual([['a', 'antigravity'], ['c', 'codex'], ['old', null]])
  // 帳號名相同的 Codex 與 Antigravity 兩個項目，各自只取自己平台的最近結果。
  const value = documentWith({ runs: [], accounts: [{ Name: 'agy', Platform: 'codex', LastResult: 'failed', LastFailureReason: 'timeout', LastEndedUtc: '2026-11-16T11:00:00Z', Unsupported: [] }, { Name: 'agy', Platform: 'antigravity', LastResult: 'success', LastEndedUtc: '2026-11-16T11:30:00Z', Unsupported: [] }], totalCount: 0, warnings: [], error: null })
  value.quota = [{ Name: 'agy', State: 'ok', PrimaryRemaining: 40 }]
  const snap = buildBoard({ ok: true, value }, { ok: true, value: [] }, now)
  expect(snap.sections.executors.rows.map(item => item.name)).toEqual(['agy', 'Antigravity'])
  expect(segmentsText(snap.sections.executors.rows[0].extra)).toContain('上次派工失敗（超過時限）')
  expect(segmentsText(snap.sections.executors.rows[1].extra)).toBe('上次派工完成 · 30 分鐘前')
})
test('Z2a the running section lists open dispatches first and carries the dispatch warnings and detail', () => {
  const ended = Array.from({ length: 8 }, (_, i): DispatchRun => ({ ...base, RunKey: `e${i}`, LineSlug: `ended-${i}`, Result: 'success', EndedUtc: '2026-11-16T11:00:00Z' }))
  const value = dispatch([{ ...base, RunKey: 'r', LineSlug: 'running-1', State: 'running', StartedUtc: '2026-11-16T11:00:00Z' }, { ...base, RunKey: 'o', LineSlug: 'overdue-1', State: 'overdue', StartedUtc: '2026-11-16T09:00:00Z' }, ...ended], { totalCount: 30, warnings: ['讀不到派工的逾時設定'] })
  const board = buildBoard({ ok: true, value: { scannedRoots: [], lines: [], workRoots: [], quota: [], warnings: [], dispatch: value } }, { ok: true, value: [] }, now)
  expect(board.sections.running.rows.map(item => item.name)).toEqual(['running-1 · 審查', 'overdue-1 · 審查'])
  expect(board.sections.running.rows.every(item => item.icon === 'dispatch')).toBe(true)
  expect(board.sections.running.warning).toBe('讀不到派工的逾時設定')
  expect(JSON.parse(dispatchDetailText(value) ?? '{}').runs[0].RunKey).toBe('r')
  expect(dispatchDetailText(dispatch([]))).toBe(null)
  expect(buildBoard({ ok: true, value: { scannedRoots: [], lines: [], workRoots: [], quota: [], warnings: [], dispatch: dispatch([]) } }, { ok: true, value: [] }, now).sections.running.rows).toEqual([])
})
test('Z2a account state joins the existing quota rows instead of a new block', () => {
  const value = documentWith({ runs: [], accounts: [
    { Name: 'acct-a', LastResult: 'rejected', LastRejectionKind: 'usage-limit', LastEndedUtc: '2026-11-16T11:00:00Z', Unsupported: [{ Profile: 'review', Model: 'model-x' }, { Profile: 'test', Model: 'model-x' }] },
    { Name: 'acct-b', LastResult: 'success', LastEndedUtc: '2026-11-16T11:59:00Z', Unsupported: [] },
    { Name: 'acct-c', Unsupported: [{ Profile: 'review', Model: null }] }
  ], totalCount: 0, warnings: [], error: null })
  value.quota = [{ Name: 'ACCT-A', State: 'ok', PrimaryRemaining: 40 }, { Name: 'acct-b', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\h' }, { Name: 'acct-c', State: 'ok', PrimaryRemaining: 90 }, { Name: 'acct-d', State: 'ok', PrimaryRemaining: 90 }]
  const snap = buildBoard({ ok: true, value }, { ok: true, value: [] }, now)
  expect(snap.sections.executors.rows.map(item => segmentsText(item.extra))).toEqual(['上次派工被拒絕（額度用完） · 1 小時前 · 不支援 model-x', '有不支援的 model', '', ''])
  expect(snap.sections.executors.rows[0].extra?.map(item => item.tone)).toEqual(['normal', 'normal', 'warning'])
  expect(snap.sections.executors.rows[3].login?.account).toBe('acct-b')
  expect(JSON.stringify(snap.sections.executors.rows[1])).not.toMatch(/review/)
  expect(accountExtra(undefined, now)).toBe(null)
  expect(accountExtra({ Name: 'x', Unsupported: [] }, now)).toBe(null)
})

test('usage-limit-display account row shows the recorded recovery time before the last dispatch and the unsupported models', () => {
  const localStamp = (at: Date) => `${pad2(at.getMonth() + 1)}/${pad2(at.getDate())} ${pad2(at.getHours())}:${pad2(at.getMinutes())}`
  const pad2 = (value: number) => String(value).padStart(2, '0')
  const rowFor = (account: Record<string, unknown>, limited = false) => {
    const value = documentWith({ runs: [], accounts: [{ Name: 'acct-a', Unsupported: [], ...account }], totalCount: 0, warnings: [], error: null })
    value.quota = [limited ? { Name: 'acct-a', State: 'unknown', ErrorKind: 'limit-reached' } : { Name: 'acct-a', State: 'ok', PrimaryRemaining: 40 }]
    return buildBoard({ ok: true, value }, { ok: true, value: [] }, now).sections.quotaAccounts.rows[0]
  }
  const until = new Date(now.getTime() + 3 * 3600000)
  const untilText = new Date(until.getTime()).toISOString()
  // 伺服器重設時間：額度用完 · 恢復 MM/dd HH:mm（約 N 後）。
  expect(segmentsText(rowFor({ UsageLimitUntilUtc: untilText, UsageLimitBasis: 'server-reset' }).extra)).toBe(`額度用完 · 恢復 ${localStamp(until)}（約 3 小時後）`)
  // 預設估計：改為「預估恢復」。
  expect(segmentsText(rowFor({ UsageLimitUntilUtc: untilText, UsageLimitBasis: 'default' }).extra)).toBe(`額度用完 · 預估恢復 ${localStamp(until)}（約 3 小時後）`)
  // 只有 server-reset 才寫「恢復」；basis 為 null、缺欄位或未知字串時一律為「預估恢復」。
  const estimated = `額度用完 · 預估恢復 ${localStamp(until)}（約 3 小時後）`
  expect(segmentsText(rowFor({ UsageLimitUntilUtc: untilText, UsageLimitBasis: null }).extra)).toBe(estimated)
  expect(segmentsText(rowFor({ UsageLimitUntilUtc: untilText }).extra)).toBe(estimated)
  expect(segmentsText(rowFor({ UsageLimitUntilUtc: untilText, UsageLimitBasis: 'unknown-basis' }).extra)).toBe(estimated)
  // 順序：額度用完恢復時間、上次派工、不支援。
  const full = rowFor({ LastResult: 'rejected', LastRejectionKind: 'usage-limit', LastEndedUtc: '2026-11-16T11:00:00Z', LastLimitResetLocal: '2026-11-22T17:21:00', UsageLimitUntilUtc: untilText, UsageLimitBasis: 'server-reset', Unsupported: [{ Profile: 'review', Model: 'model-x' }] }, true)
  // 靠右已顯示「已達上限」時，恢復時間不再加「額度用完 · 」前綴，同因的「被拒絕（額度用完）」上次派工也省略。
  expect(segmentsText(full.extra)).toBe(`恢復 ${localStamp(until)}（約 3 小時後） · 不支援 model-x`)
  expect(segmentsText(full.extra)).not.toMatch(/重設 /)
  expect(full.extra?.map(item => item.tone)).toEqual(['warning', 'normal', 'warning'])
  // 額度用完的帳號列不出現「不支援」字樣。
  expect(segmentsText(rowFor({ UsageLimitUntilUtc: untilText, UsageLimitBasis: 'server-reset' }).extra)).not.toMatch(/不支援/)
  // 沒有額度用完段落時，既有的「重設」段落照舊。
  expect(segmentsText(rowFor({ LastResult: 'rejected', LastRejectionKind: 'usage-limit', LastEndedUtc: '2026-11-16T11:00:00Z', LastLimitResetLocal: '2099-11-22T17:21:00' }, true).extra)).toMatch(/重設 11\/22 17:21/)
  // 時間已過、無法解析、型別不符或為 null 時不加入，帳號列與現行相同。
  for (const value of ['2026-11-16T11:00:00Z', now.toISOString(), 'not a time', null, undefined, 123]) {
    expect(rowFor({ UsageLimitUntilUtc: value, UsageLimitBasis: 'default' }).extra ?? null).toBe(null)
  }
  expect(accountExtra({ Name: 'x', Unsupported: [], UsageLimitUntilUtc: null, UsageLimitBasis: null }, now)).toBe(null)
})
test('usage-limit-display lenient parse keeps the account when the new fields have the wrong type', () => {
  const parsed = parseDispatch({ runs: [], accounts: [{ Name: 'acct-a', Unsupported: [], UsageLimitUntilUtc: 123, UsageLimitBasis: { a: 1 } }, { Name: 'acct-b', Unsupported: [], UsageLimitUntilUtc: '2026-11-16T15:00:00Z', UsageLimitBasis: 'default' }, { Name: 'acct-c', Unsupported: [] }], totalCount: 0, warnings: [], error: null })
  expect(parsed?.accounts.map(item => [item.Name, item.UsageLimitUntilUtc ?? null, item.UsageLimitBasis ?? null])).toEqual([['acct-a', null, null], ['acct-b', '2026-11-16T15:00:00Z', 'default'], ['acct-c', null, null]])
})
test('antigravity-row quota block adds an Antigravity row after the Codex rows from the antigravity dispatch account', () => {
  const pad2 = (value: number) => String(value).padStart(2, '0')
  const localStamp = (at: Date) => `${pad2(at.getMonth() + 1)}/${pad2(at.getDate())} ${pad2(at.getHours())}:${pad2(at.getMinutes())}`
  const snapshotFor = (accounts: Record<string, unknown>[]) => {
    const value = documentWith({ runs: [], accounts, totalCount: 0, warnings: [], error: null })
    value.quota = [{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 40 }]
    return buildBoard({ ok: true, value }, { ok: true, value: [] }, now)
  }
  const codex = { Name: 'acct-a', Platform: 'codex', Unsupported: [] }
  const until = new Date(now.getTime() + 3 * 3600000)
  const untilText = until.toISOString()
  const limited = snapshotFor([codex, { Name: 'agy', Platform: 'antigravity', Unsupported: [], LastResult: 'success', LastEndedUtc: '2026-11-16T11:00:00Z', UsageLimitUntilUtc: untilText, UsageLimitBasis: 'server-reset' }])
  expect(limited.sections.executors.rows.map(item => item.name)).toEqual(['acct-a', 'Antigravity'])
  expect(limited.sections.executors.rows[1].right).toBe('已達上限')
  expect(limited.sections.executors.rows[1].rightTone).toBe('error')
  expect(limited.sections.executors.rows[1].dot).toBe('error')
  expect(limited.sections.executors.rows[1].bar).toBe(null)
  expect(segmentsText(limited.sections.executors.rows[1].extra)).toBe(`恢復 ${localStamp(until)}（約 3 小時後） · 上次派工完成 · 1 小時前`)
  expect(limited.sections.executors.rows[0].extra ?? null).toBe(null)
  const estimated = snapshotFor([{ Name: 'agy', Platform: 'antigravity', Unsupported: [], UsageLimitUntilUtc: untilText, UsageLimitBasis: 'default' }])
  expect(segmentsText(estimated.sections.executors.rows[1].extra)).toBe(`預估恢復 ${localStamp(until)}（約 3 小時後）`)
  const unsupported = snapshotFor([{ Name: 'agy', Platform: 'antigravity', Unsupported: [{ Profile: 'agy-neon', Model: 'gemini-4-neon' }] }])
  expect(unsupported.sections.executors.rows[1].dot).toBe('warning')
  expect(segmentsText(unsupported.sections.executors.rows[1].extra)).toBe('不支援 gemini-4-neon')
  const quiet = snapshotFor([{ Name: 'agy', Platform: 'antigravity', Unsupported: [], LastResult: 'success', LastEndedUtc: '2026-11-16T11:00:00Z' }])
  expect(quiet.sections.executors.rows[1].dot).toBe('inactive')
  expect(segmentsText(quiet.sections.executors.rows[1].extra)).toBe('上次派工完成 · 1 小時前')
  // 時間已過時不顯示額度用完；上次派工失敗不使圓點變色。
  const past = snapshotFor([{ Name: 'agy', Platform: 'antigravity', Unsupported: [], LastResult: 'failed', LastFailureReason: 'timeout', UsageLimitUntilUtc: '2026-11-16T11:00:00Z', UsageLimitBasis: 'default' }])
  expect(past.sections.executors.rows[1].dot).toBe('inactive')
  expect(segmentsText(past.sections.executors.rows[1].extra)).toBe('上次派工失敗（超過時限）')
})
test('antigravity-row no antigravity dispatch account leaves the quota block unchanged and never matches a Codex row by name', () => {
  const none = documentWith({ runs: [], accounts: [{ Name: 'acct-a', Platform: 'codex', Unsupported: [] }, { Name: 'acct-b', Unsupported: [] }], totalCount: 0, warnings: [], error: null })
  none.quota = [{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 40 }]
  const plain = buildBoard({ ok: true, value: none }, { ok: true, value: [] }, now)
  expect(plain.sections.executors.rows.map(item => item.name)).toEqual(['acct-a'])
  expect(buildBoard({ ok: true, value: documentWith(undefined) }, { ok: true, value: [] }, now).sections.executors.rows).toEqual([])
  // Codex 帳號名剛好是 agy 時，不會取到 Antigravity 項目的資料。
  const clash = documentWith({ runs: [], accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [{ Model: 'gemini-4-neon' }] }], totalCount: 0, warnings: [], error: null })
  clash.quota = [{ Name: 'agy', State: 'ok', PrimaryRemaining: 40 }]
  const snap = buildBoard({ ok: true, value: clash }, { ok: true, value: [] }, now)
  expect(snap.sections.executors.rows.map(item => item.name)).toEqual(['agy', 'Antigravity'])
  expect(snap.sections.executors.rows[0].extra ?? null).toBe(null)
  expect(segmentsText(snap.sections.executors.rows[1].extra)).toBe('不支援 gemini-4-neon')
  // 舊版腳本沒有 Platform 欄位，解析為 null 並維持 Codex 行為。
  const old = parseDispatch({ runs: [], accounts: [{ Name: 'acct-a', Unsupported: [] }, { Name: 'agy', Platform: 'antigravity', Unsupported: [] }, { Name: 'x', Platform: 5, Unsupported: [] }] })
  expect(old?.accounts.map(item => item.Platform ?? null)).toEqual([null, 'antigravity', null])
})
test('antigravity-row shows an idle row when nothing is recorded and marks a permission mismatch in red', () => {
  const agyRow = (fields: Record<string, unknown> = {}) => {
    const value = documentWith({ runs: [], accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [], ...fields }], totalCount: 0, warnings: [], error: null })
    return buildBoard({ ok: true, value }, { ok: true, value: [] }, now).sections.executors.rows[0]
  }
  const until = new Date(now.getTime() + 3 * 3600000).toISOString()
  // 沒有任何狀態：灰點、「尚未派工」。
  const idle = agyRow()
  expect(idle.name).toBe('Antigravity')
  expect(idle.dot).toBe('inactive')
  expect(idle.tone).toBe('normal')
  expect(idle.right).toBe('可用')
  expect(segmentsText(idle.extra)).toBe('尚未派工')
  expect(idle.extra?.[0].tone).toBe('normal')
  // 權限設定不符：紅點、靠右紅色「權限不符」；沒有其他狀態時 extra 為「尚未派工」。
  const mismatch = agyRow({ PermissionStatus: 'mismatch' })
  expect([mismatch.name, mismatch.right]).toEqual(['Antigravity', '權限不符'])
  expect(mismatch.tone).toBe('normal')
  expect(mismatch.rightTone).toBe('error')
  expect(mismatch.dot).toBe('error')
  expect(segmentsText(mismatch.extra)).toBe('尚未派工')
  // 與最近一次結果並存：extra 維持上次派工，不含「尚未派工」。
  const withResult = agyRow({ PermissionStatus: 'mismatch', LastResult: 'success', LastEndedUtc: '2026-11-16T11:00:00Z' })
  expect([withResult.name, withResult.right]).toEqual(['Antigravity', '權限不符'])
  expect(withResult.dot).toBe('error')
  expect(segmentsText(withResult.extra)).toBe('上次派工完成 · 1 小時前')
  expect(segmentsText(withResult.extra)).not.toContain('尚未派工')
  // 與額度用完、不支援 model 並存：圓點紅色，extra 兩者並列。
  const withLimit = agyRow({ PermissionStatus: 'mismatch', UsageLimitUntilUtc: until, UsageLimitBasis: 'server-reset', Unsupported: [{ Profile: 'agy-neon', Model: 'gemini-4-neon' }] })
  expect(withLimit.dot).toBe('error')
  expect(segmentsText(withLimit.extra)).toContain('恢復')
  expect(segmentsText(withLimit.extra)).toContain('不支援 gemini-4-neon')
  // 不支援 model 並存最近結果為失敗：圓點維持黃色（現行優先序）。
  const unsupportedFailed = agyRow({ LastResult: 'failed', LastFailureReason: 'timeout', Unsupported: [{ Model: 'gemini-4-neon' }] })
  expect(unsupportedFailed.dot).toBe('warning')
  expect(unsupportedFailed.name).toBe('Antigravity')
  // 有紀錄且權限狀態非 mismatch 時，名稱、圓點與 extra 同改動前。
  for (const status of ['ok', 'unknown', null, undefined, 5, 'MISMATCH', { a: 1 }]) {
    const quiet = agyRow({ PermissionStatus: status, LastResult: 'success', LastEndedUtc: '2026-11-16T11:00:00Z' })
    expect(quiet.name).toBe('Antigravity')
    expect(quiet.tone).toBe('normal')
    expect(quiet.dot).toBe('inactive')
    expect(segmentsText(quiet.extra)).toBe('上次派工完成 · 1 小時前')
    expect(agyRow({ PermissionStatus: status }).name).toBe('Antigravity')
    expect(segmentsText(agyRow({ PermissionStatus: status }).extra)).toBe('尚未派工')
  }
})
test('antigravity-row parseDispatch keeps PermissionStatus and falls back to null for missing or non-string values', () => {
  const parsed = parseDispatch({ runs: [], accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [], PermissionStatus: 'mismatch' }, { Name: 'agy', Platform: 'antigravity', Unsupported: [] }, { Name: 'agy', Platform: 'antigravity', Unsupported: [], PermissionStatus: 5 }, { Name: 'agy', Platform: 'antigravity', Unsupported: [], PermissionStatus: null }], totalCount: 0, warnings: [], error: null })
  expect(parsed?.accounts.map(item => item.PermissionStatus ?? null)).toEqual(['mismatch', null, null, null])
  expect(parsed?.accounts.length).toBe(4)
})
test('quota-reset-display limit-reached account row shows the server reset time only while it is in the future', () => {
  // 重設時間不含時區，以本地時間解析；測試以本地時間建構 now，避免依賴執行機器的時區。
  const quotaRow = (nowAt: Date, resetLocal: string | null, kind = 'usage-limit') => {
    const value = documentWith({ runs: [], accounts: [{ Name: 'acct-a', LastResult: 'rejected', LastRejectionKind: kind, LastLimitResetLocal: resetLocal, LastEndedUtc: nowAt.toISOString(), Unsupported: [] }], totalCount: 0, warnings: [], error: null })
    value.quota = [{ Name: 'acct-a', State: 'unknown', ErrorKind: 'limit-reached' }]
    return buildBoard({ ok: true, value }, { ok: true, value: [] }, nowAt).sections.executors.rows[0]
  }
  const reset = '2026-11-22T17:21:00'
  expect(segmentsText(quotaRow(new Date(2026, 10, 18, 17, 21), reset).extra)).toBe('重設 11/22 17:21（約 4 天後）')
  expect(segmentsText(quotaRow(new Date(2026, 10, 22, 14, 21), reset).extra)).toBe('重設 11/22 17:21（約 3 小時後）')
  expect(segmentsText(quotaRow(new Date(2026, 10, 22, 17, 0), reset).extra)).toBe('重設 11/22 17:21（約 21 分鐘後）')
  // 沒有重設時間、重設時間已過或無法解析時，靠右已顯示「已達上限」，同因的上次派工不重複，說明留白；拒絕種類不是 usage-limit 時仍顯示上次派工。
  for (const value of [null, '2026-11-22T17:21:00', 'not a time']) {
    expect(segmentsText(quotaRow(new Date(2026, 10, 22, 17, 21), value).extra)).toBe('')
  }
  expect(segmentsText(quotaRow(new Date(2026, 10, 18, 17, 21), reset, 'rate-limited').extra)).toBe('上次派工被拒絕（請求過於頻繁） · 剛剛')
  expect([quotaRow(new Date(2026, 10, 18, 17, 21), reset).name, quotaRow(new Date(2026, 10, 18, 17, 21), reset).right]).toEqual(['acct-a', '已達上限'])
  // 邊界：進位到下一個單位。
  const at = (h: number, m: number) => new Date(2026, 10, 22, h, m)
  expect(segmentsText(quotaRow(at(16, 22), reset).extra)).toMatch(/^重設 11\/22 17:21（約 59 分鐘後）$/)
  expect(segmentsText(quotaRow(at(16, 21), reset).extra)).toMatch(/^重設 11\/22 17:21（約 1 小時後）$/)
  expect(segmentsText(quotaRow(new Date(2026, 10, 21, 18, 21), reset).extra)).toMatch(/^重設 11\/22 17:21（約 23 小時後）$/)
  expect(segmentsText(quotaRow(new Date(2026, 10, 21, 17, 21), reset).extra)).toMatch(/^重設 11\/22 17:21（約 1 天後）$/)
  expect(segmentsText(quotaRow(new Date(2026, 10, 21, 17, 51), reset).extra)).toMatch(/^重設 11\/22 17:21（約 1 天後）$/)
  expect(segmentsText(quotaRow(new Date(2026, 10, 22, 17, 21), reset).extra)).toBe('')
  // 額度查詢正常、最近一次派工是 usage-limit 時不顯示重設時間。
  const okValue = documentWith({ runs: [], accounts: [{ Name: 'acct-a', LastResult: 'rejected', LastRejectionKind: 'usage-limit', LastLimitResetLocal: reset, LastEndedUtc: new Date(2026, 10, 18, 17, 21).toISOString(), Unsupported: [] }], totalCount: 0, warnings: [], error: null })
  okValue.quota = [{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 40 }]
  expect(segmentsText(buildBoard({ ok: true, value: okValue }, { ok: true, value: [] }, new Date(2026, 10, 18, 17, 21)).sections.executors.rows[0].extra)).toBe('上次派工被拒絕（額度用完） · 剛剛')
  expect(parseDispatch({ runs: [], accounts: [{ Name: 'a', LastLimitResetLocal: 5, Unsupported: [] }] })?.accounts).toEqual([])
})

const entry = (sessionId: string, kind: WaitingEntry['kind'], at: number, tool: string | null = null, callId = 'toolu_1'): WaitingEntry => ({ key: `waiting:${sessionId}:${callId}`, sessionId, callId, kind, tool, at })
const nowMs = now.getTime()
test('Z2a waiting sessions are listed first, old permission requests are grey and uncounted', () => {
  const at = nowMs - 120000
  const old = nowMs - 12 * 60000
  const sessions: Session[] = [
    { sessionId: 'busy', cwd: 'C:\\repo', title: '忙碌', isRunning: true, lastActivityAt: '2026-11-16T11:59:00Z' },
    { sessionId: 'wait', cwd: 'C:\\repo', title: '等待中', isRunning: false, lastActivityAt: new Date(at - 1000).toISOString() },
    { sessionId: 'answered', cwd: 'C:\\repo', title: '已回應', isRunning: true, lastActivityAt: new Date(at + ACTIVITY_TOLERANCE_MS + 30000).toISOString() },
    { sessionId: 'long', cwd: 'C:\\repo', title: '長時間工具', isRunning: true, lastActivityAt: new Date(old - 1000).toISOString() },
    { sessionId: 'outside', cwd: 'D:\\other', title: '別處', isRunning: true, lastActivityAt: new Date(at - 1000).toISOString() }
  ]
  const waiting = [entry('wait', 'permission', at, 'Bash'), entry('answered', 'permission', at, 'Write'), entry('long', 'permission', old, 'Bash'), entry('outside', 'plan', at)]
  const snap = buildBoard({ ok: true, value: documentWith({ runs: [], accounts: [] }) }, { ok: true, value: sessions }, now, null, null, waiting)
  expect(snap.sections.running.rows.map(item => item.name)).toEqual(['等待中', '已回應', '忙碌', '長時間工具'])
  expect([snap.sections.running.rows[0].dot, snap.sections.running.rows[0].right]).toEqual(['warning', '等你同意：Bash · 2 分鐘前'])
  expect(snap.sections.running.rows[1].right).toBe('剛剛')
  expect([snap.sections.running.rows[3].dot, snap.sections.running.rows[3].right]).toEqual(['inactive', '同意請求 12 分鐘前：Bash'])
  expect(snap.waitingCount).toBe(1)
  const detail = JSON.parse(snap.dispatchDetail ?? '{}')
  expect(detail.waiting.map((item: { sessionId: string; state: string; isRunning: unknown }) => [item.sessionId, item.state, item.isRunning])).toEqual([['long', 'stale', true], ['wait', 'active', false], ['answered', 'hidden', true], ['outside', 'active', true]])
  expect(statusText(2, 40, 1)).toBe('1 等你 · 2 執行中 · 額度 40%')
  expect(statusText(2, 40)).toBe('2 執行中 · 額度 40%')
  expect(buildBoard({ ok: false, error: 'x' }, { ok: true, value: sessions }, now, null, null, waiting).waitingCount).toBe(0)
})
test('Z2a self session id and shared script output helpers', () => {
  expect(parseSelfSessionId({ structuredContent: { sessionId: 'local_abc-1' } })).toBe('local_abc-1')
  expect(parseSelfSessionId({ content: [{ type: 'text', text: '{"sessionId":"local_x"}' }] })).toBe('local_x')
  for (const value of [null, { isError: true, structuredContent: { sessionId: 'local_x' } }, { structuredContent: { sessionId: 'bad id;' } }, { content: [{ type: 'text', text: 'not json' }] }]) expect(parseSelfSessionId(value)).toBe(null)
  const signature = scriptSignature(['pwsh', '-NoProfile', '-File', 'C:\\s.ps1', '-AsJson', '-WorkRoot', 'C:\\a'])
  expect(signature).toBe(['C:\\s.ps1', '-AsJson', '-WorkRoot', 'C:\\a'].join('\u0001'))
  const cache = { signature, owner: 'other', at: 1000, stdout: '{}' }
  expect(reusableScriptOutput(cache, signature, 'me', 30000, 60000)).toEqual({ stdout: '{}', at: 1000 })
  expect(reusableScriptOutput(cache, signature, 'other', 30000, 60000)).toBe(null)
  expect(reusableScriptOutput(cache, signature + 'x', 'me', 30000, 60000)).toBe(null)
  expect(reusableScriptOutput(cache, signature, 'me', 61000, 60000)).toBe(null)
  expect(reusableScriptOutput(cache, signature, 'me', 500, 60000)).toBe(null)
  expect(reusableScriptOutput({ ...cache, stdout: 1 }, signature, 'me', 30000, 60000)).toBe(null)
  expect(SCRIPT_CACHE_KEY).toBe('script-cache')
})

type Store = Map<string, unknown>
function recordingStore(on: On, store: Store): void {
  on('store.get', (_, e) => ({ value: store.get(e.key) }))
  on('store.set', (_, e) => { store.set(e.key, e.value); return { value: undefined } })
  on('store.delete', (_, e) => { store.delete(e.key); return { value: undefined } })
  on('store.keys', () => ({ value: [...store.keys()] }))
}
const selfAnswer = (id: string | null) => (_: unknown, e: { server: string; tool: string }) => {
  if (e.tool === 'get_session') return { value: id === null ? { isError: true, content: [{ type: 'text', text: 'no' }] } : { structuredContent: { sessionId: id } } }
  return { value: { structuredContent: { sessions: [] } } }
}
const ownKeys = (store: Store) => [...store.keys()].filter(key => key.startsWith('waiting:local_me:'))
async function until(predicate: () => boolean): Promise<boolean> {
  for (let i = 0; i < 200; i++) {
    if (predicate()) return true
    await new Promise(resolve => setTimeout(resolve, 0))
  }
  return predicate()
}
type Probe = { store: Store; seen: Record<string, unknown>; nested?: boolean; gate?: Promise<void> }
function waitingHarness($: Engine, on: On, id: string | null = 'local_me'): Probe {
  const probe: Probe = { store: new Map(), seen: {} }
  recordingStore(on, probe.store)
  mock.clock(on)
  on('mcp.call', selfAnswer(id) as never)
  on('ui.open', () => ({ value: { isPlaced: false, reason: 'test' } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('classic.PermissionRequest', () => ({}))
  on('prompt.submit', (_, e) => ({ text: e.text }) as never)
  on('turn.complete', () => ({ text: '' }) as never)
  on('session.end', () => ({ sessionId: 'cli-1' }) as never)
  on('tool.call', async (_: unknown, e: { tool: string }) => {
    if (e.tool === 'Write' || e.tool === 'Bash') {
      await $.classic.PermissionRequest({ tool_name: e.tool, tool_input: {} } as never)
      await until(() => ownKeys(probe.store).length > 0)
      probe.seen[e.tool] = ownKeys(probe.store).map(key => probe.store.get(key))
      if (probe.gate && e.tool === 'Bash') await probe.gate
      if (probe.nested && e.tool === 'Write') {
        await $.tool.call({ tool: 'Read', file_path: 'C:\\repo\\a.txt' } as never)
        probe.seen.afterNested = ownKeys(probe.store).length
      }
    }
    if (e.tool === 'ExitPlanMode' || e.tool === 'AskUserQuestion') {
      await until(() => ownKeys(probe.store).length > 0)
      await $.classic.PermissionRequest({ tool_name: e.tool, tool_input: {} } as never)
      await new Promise(resolve => setTimeout(resolve, 0))
      probe.seen[e.tool] = ownKeys(probe.store).map(key => probe.store.get(key))
    }
    return { deny: 'test' }
  })
  return probe
}
const kinds = (value: unknown) => (value as { kind: string; tool: string | null }[] | undefined)?.map(item => `${item.kind}:${item.tool}`)
test('Z2a a permission request raised inside the tool call is recorded per call and cleared when that call ends', async ($, on) => {
  const probe = waitingHarness($, on)
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  await $.tool.call({ tool: 'Write', file_path: 'C:\\repo\\a.txt', content: 'x' } as never)
  expect(kinds(probe.seen.Write)).toEqual(['permission:Write'])
  expect(await until(() => ownKeys(probe.store).length === 0)).toBe(true)
})
test('Z2a a parallel call that ends first does not clear another call that is still waiting', async ($, on) => {
  const probe = waitingHarness($, on)
  probe.nested = true
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  await $.tool.call({ tool: 'Write', file_path: 'C:\\repo\\a.txt', content: 'x' } as never)
  expect(probe.seen.afterNested).toBe(1)
  expect(await until(() => ownKeys(probe.store).length === 0)).toBe(true)
})
test('Z2a questions and plans keep their own text when a permission request follows', async ($, on) => {
  const probe = waitingHarness($, on)
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  await $.tool.call({ tool: 'ExitPlanMode', plan: 'x' } as never)
  await $.tool.call({ tool: 'AskUserQuestion', questions: [] } as never)
  expect(kinds(probe.seen.ExitPlanMode)).toEqual(['plan:null'])
  expect(kinds(probe.seen.AskUserQuestion)).toEqual(['question:null'])
  expect(await until(() => ownKeys(probe.store).length === 0)).toBe(true)
})
test('Z2a no Desktop session id means no waiting entry', async ($, on) => {
  const probe = waitingHarness($, on, null)
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  await $.classic.PermissionRequest({ tool_name: 'Bash', tool_input: {} } as never)
  for (let i = 0; i < 20; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect([...probe.store.keys()].filter(key => key.startsWith('waiting:'))).toEqual([])
})
test('Z2a session start removes this session entries left by an earlier run and keeps other sessions', async ($, on) => {
  const probe = waitingHarness($, on)
  probe.store.set('waiting:local_me:old', { kind: 'permission', tool: 'Bash', at: Date.now() })
  probe.store.set('waiting:local_other:x', { kind: 'plan', tool: null, at: Date.now() })
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  expect(await until(() => !probe.store.has('waiting:local_me:old'))).toBe(true)
  expect(probe.store.has('waiting:local_other:x')).toBe(true)
})
for (const [name, fire] of [
  ['prompt submit', async ($: Engine) => { await $.prompt.submit({ text: 'next' } as never) }],
  ['main turn complete', async ($: Engine) => { await $.turn.complete({ answer: '', durationMs: 1, isAborted: true, turnId: 't1', reason: 'aborted' } as never) }],
  ['session end', async ($: Engine) => { await $.session.end({ reason: 'clear' } as never) }]
] as const) {
  test(`Z2a ${name} clears a wait whose tool call has not finished`, async ($, on) => {
    const probe = waitingHarness($, on)
    let release = () => {}
    probe.gate = new Promise<void>(resolve => { release = resolve })
    await $.session.start({ cwd: 'C:\repo', surface: 'desktop', isInteractive: true })
    const pending = $.tool.call({ tool: 'Bash', command: 'x' } as never)
    expect(await until(() => ownKeys(probe.store).length === 1)).toBe(true)
    await fire($)
    expect(await until(() => ownKeys(probe.store).length === 0)).toBe(true)
    release()
    await pending
    expect(ownKeys(probe.store)).toEqual([])
  })
}
test('Z2a a subagent turn does not clear the main loop wait and a main turn does', async ($, on) => {
  const probe = waitingHarness($, on)
  let release = () => {}
  probe.gate = new Promise<void>(resolve => { release = resolve })
  await $.session.start({ cwd: 'C:\repo', surface: 'desktop', isInteractive: true })
  const pending = $.tool.call({ tool: 'Bash', command: 'x' } as never)
  expect(await until(() => ownKeys(probe.store).length === 1)).toBe(true)
  await $.turn.complete({ answer: '', durationMs: 1, isAborted: false, turnId: 't1', reason: 'answer', agentId: 'sub-1' } as never)
  for (let i = 0; i < 20; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect(ownKeys(probe.store).length).toBe(1)
  await $.turn.complete({ answer: '', durationMs: 1, isAborted: false, turnId: 't1', reason: 'answer' } as never)
  expect(await until(() => ownKeys(probe.store).length === 0)).toBe(true)
  release()
  await pending
})

test('Z2a without a clearing event the wait stays until its tool call ends', async ($, on) => {
  const probe = waitingHarness($, on)
  let release = () => {}
  probe.gate = new Promise<void>(resolve => { release = resolve })
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  const pending = $.tool.call({ tool: 'Bash', command: 'x' } as never)
  expect(await until(() => ownKeys(probe.store).length === 1)).toBe(true)
  for (let i = 0; i < 50; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect(ownKeys(probe.store).length).toBe(1)
  release()
  await pending
  expect(await until(() => ownKeys(probe.store).length === 0)).toBe(true)
})

function bareHarness($: Engine, on: On, beneath: (e: { tool: string; tool_use_id?: string }) => Promise<unknown>, mcp: (e: { tool: string }) => Promise<unknown> | unknown = e => selfAnswer('local_me')(undefined, e as never)): Store {
  const store: Store = new Map()
  recordingStore(on, store)
  mock.clock(on)
  on('mcp.call', ((_: unknown, e: { tool: string }) => mcp(e)) as never)
  on('ui.open', () => ({ value: { isPlaced: false, reason: 'test' } }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('classic.PermissionRequest', () => ({}))
  on('tool.check', ((_: unknown, e: { input?: { command?: string } }) => ({ decision: e.input?.command === 'inner-check' ? 'ask' : 'allow' })) as never)
  on('tool.call', (async (_: unknown, e: { tool: string; tool_use_id?: string }) => beneath(e)) as never)
  void $
  return store
}
test('Z2a tool.check marks the asking call so a permission request maps to it among same-name calls', async ($, on) => {
  const seen: { outer?: string; inner?: string; keys?: string[]; afterInner?: string[]; checked?: string } = {}
  let store: Store = new Map()
  store = bareHarness($, on, async e => {
    if (e.tool !== 'Bash') return { deny: 'test' }
    if (!seen.outer) {
      seen.outer = e.tool_use_id
      await $.tool.call({ tool: 'Bash', command: 'inner' } as never)
      seen.afterInner = ownKeys(store)
      return { deny: 'test' }
    }
    seen.inner = e.tool_use_id
    seen.checked = (await $.tool.check({ tool: 'Bash', input: { command: 'inner-check' }, tool_use_id: e.tool_use_id } as never) as { decision?: string }).decision
    await $.classic.PermissionRequest({ tool_name: 'Bash', tool_input: {} } as never)
    await until(() => ownKeys(store).length > 0)
    seen.keys = ownKeys(store)
    return { deny: 'test' }
  })
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  await $.tool.call({ tool: 'Bash', command: 'outer' } as never)
  expect(typeof seen.inner).toBe('string')
  expect(seen.checked).toBe('ask')
  expect(seen.keys).toEqual([`waiting:local_me:${seen.inner}`])
  expect(seen.afterInner).toEqual([])
})
test('Z2a a tool call that throws still removes its pending entry and its wait', async ($, on) => {
  let store: Store = new Map()
  let written: string[] = []
  store = bareHarness($, on, async e => {
    if (e.tool !== 'Write') return { deny: 'test' }
    await $.classic.PermissionRequest({ tool_name: 'Write', tool_input: {} } as never)
    await until(() => ownKeys(store).length > 0)
    written = ownKeys(store)
    throw new Error('aborted by the user')
  })
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  let failed = false
  try { await $.tool.call({ tool: 'Write', file_path: 'C:\\repo\\a.txt', content: 'x' } as never) } catch { failed = true }
  expect(written.length).toBe(1)
  expect(failed || ownKeys(store).length === 0).toBe(true)
  expect(await until(() => ownKeys(store).length === 0)).toBe(true)
  await $.classic.PermissionRequest({ tool_name: 'Write', tool_input: {} } as never)
  for (let i = 0; i < 20; i++) await new Promise(resolve => setTimeout(resolve, 0))
  expect(ownKeys(store)).toEqual([])
})
test('Z2a session start keeps a wait written while the session id was still being fetched', async ($, on) => {
  let releaseId = () => {}
  const idGate = new Promise<void>(resolve => { releaseId = resolve })
  let during: unknown
  let store: Store = new Map()
  store = bareHarness($, on, async e => {
    if (e.tool === 'ExitPlanMode') {
      releaseId()
      await until(() => ownKeys(store).some(key => key !== 'waiting:local_me:old'))
      for (let i = 0; i < 30; i++) await new Promise(resolve => setTimeout(resolve, 0))
      during = ownKeys(store)
    }
    return { deny: 'test' }
  }, async e => {
    if (e.tool === 'get_session') { await idGate; return { value: { structuredContent: { sessionId: 'local_me' } } } }
    return { value: { structuredContent: { sessions: [] } } }
  })
  store.set('waiting:local_me:old', { kind: 'permission', tool: 'Bash', at: Date.now() - 60000 })
  await $.session.start({ cwd: 'C:\\repo', surface: 'desktop', isInteractive: true })
  await $.tool.call({ tool: 'ExitPlanMode', plan: 'x' } as never)
  expect((during as string[]).filter(key => key !== 'waiting:local_me:old').length).toBe(1)
  expect((during as string[]).includes('waiting:local_me:old')).toBe(false)
})

const PANE = { plugin: 'line-status-board', component: 'Pane', requestId: 'line-status-board', props: { title: '工作總覽', isFocused: false, bodyColumns: 60, placement: 'dock', scroll: { offset: 0, bodyRows: 40 }, view: {} } } as const
test('Z2a the running section renders dispatch rows, an empty state and a copy button for details', async ($, on) => {
  mock.store(on)
  const value = dispatch([{ ...base, State: 'running', StartedUtc: '2026-11-16T11:50:00Z', LastEventUtc: new Date(Date.now() - 90000).toISOString() }])
  const filled = buildBoard({ ok: true, value: { scannedRoots: [], lines: [], workRoots: [], quota: [], warnings: [], dispatch: value } }, { ok: true, value: [] }, new Date())
  const empty: Board = { ...filled, sections: { ...filled.sections, running: { rows: [], total: 0, errorMessage: null } }, dispatchDetail: null }
  let current: Board = filled
  const copied: string[] = []
  on('state.get', ($, e, next) => e.key === 'snapshot' ? { value: { value: { shape: 'snapshot-11', value: current }, version: 1 } } : next(e))
  on('ui.copy', (_, e) => { copied.push(e.text); return { value: { isCopied: true } } })
  on('ui.toast', () => ({ value: undefined }))
  for (const surface of ['terminal', 'desktop'] as const) {
    current = filled
    const ui = await $.ui.mount({ ...PANE, surface })
    expect(await ui.find({ type: 'Text', text: 'line-a · 審查' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Button', key: 'toggle-running' })).not.toBe(undefined)
    expect(await ui.find({ type: 'Text', text: /1 執行中 · 共 1 項/ })).not.toBe(undefined)
    expect((await ui.findAll({ type: 'Text' })).some(item => item.text === '最後事件 1 分鐘前' && item.props.color !== 'warning')).toBe(true)
    await ui.press({ key: 'copy-dispatch' })
    await ui.unmount()
    current = empty
    const blank = await $.ui.mount({ ...PANE, surface })
    expect(await blank.find({ type: 'Text', text: '目前沒有執行中的 Session 或派工，也沒有最近 24 小時有活動的 Session，較舊的 Session 不列出。開始工作或派工後會列在這裡。' })).not.toBe(undefined)
    expect(await blank.find({ type: 'Button', key: 'copy-dispatch' })).toBe(undefined)
    await blank.unmount()
  }
  expect(copied.length).toBe(2)
  expect(JSON.parse(copied[0]).runs[0].RunKey).toBe('k')
})
test('Z2a pending runs say the dispatcher stopped and what to do next', () => {
  const pendingBase: DispatchRun = { ...base, State: 'pending', StartedUtc: '2026-11-16T11:00:00Z', OwnerRole: 'entry', OwnerPid: 4242, OwnerLiveness: 'gone', ChildPid: 9898 }
  const childAlive = dispatchRow({ ...pendingBase, ChildLiveness: 'alive' }, now)
  const childGone = dispatchRow({ ...pendingBase, ChildLiveness: 'gone' }, now)
  const noChild = dispatchRow({ ...pendingBase, ChildPid: null, ChildLiveness: null }, now)
  const claudeHost = dispatchRow({ ...pendingBase, OwnerRole: 'claude-host', ChildPid: null, ChildLiveness: null }, now)
  const claudeHostChildAlive = dispatchRow({ ...pendingBase, OwnerRole: 'claude-host', ChildLiveness: 'alive' }, now)
  expect([childAlive.name, childAlive.tag, childAlive.right, childAlive.dot, segmentsText(childAlive.detail), childAlive.detail?.[0].tone]).toEqual(['line-a · 審查', 'acct-a', '1 小時前開始', 'warning', '待判定：派工程式已中斷，子行程仍在執行，暫勿重派', 'warning'])
  expect([childGone.dot, segmentsText(childGone.detail)]).toEqual(['warning', '待判定：派工程式已中斷，結果不明，需整筆重跑'])
  expect([noChild.dot, segmentsText(noChild.detail)]).toEqual(['warning', '待判定：派工程式已中斷，結果不明，需整筆重跑'])
  expect([claudeHost.dot, segmentsText(claudeHost.detail)]).toEqual(['warning', '待判定：Claude Code 已結束，結果不明，需收尾後重跑'])
  expect(segmentsText(claudeHostChildAlive.detail)).toBe('待判定：派工程式已中斷，子行程仍在執行，暫勿重派')
  for (const item of [childAlive, childGone, noChild, claudeHost, claudeHostChildAlive]) {
    expect(item.name).not.toMatch(/紀錄無法讀取/)
    expect(JSON.stringify(item)).not.toMatch(/RunKey|\\\\|C:|4242|9898|usage-limit|timeout|scan|test|review/)
  }
})
test('Z2a an unknown State still lands in the unreadable row', () => {
  const weird = dispatchRow({ RunKey: 'x', LineSlug: 'line-weird', State: 'weird', OwnerLiveness: 'gone', RecordUpdatedUtc: '2026-11-16T11:00:00Z' }, now)
  expect([weird.name, weird.dot, weird.tone, weird.right]).toEqual(['line-weird · 紀錄無法讀取', 'error', 'error', '1 小時前'])
})
test('Z2a the running section keeps pending runs with the running ones and leaves ended runs out', () => {
  const ended = Array.from({ length: 6 }, (_, i): DispatchRun => ({ ...base, RunKey: `e${i}`, LineSlug: `ended-${i}`, Result: 'success', EndedUtc: '2026-11-16T11:00:00Z' }))
  const pending: DispatchRun = { ...base, RunKey: 'p', LineSlug: 'pending-1', State: 'pending', StartedUtc: '2026-11-16T10:00:00Z', OwnerRole: 'entry', OwnerLiveness: 'gone', ChildLiveness: null }
  const running: DispatchRun = { ...base, RunKey: 'r', LineSlug: 'running-1', State: 'running', StartedUtc: '2026-11-16T11:00:00Z' }
  const board = buildBoard({ ok: true, value: { scannedRoots: [], lines: [], workRoots: [], quota: [], warnings: [], dispatch: dispatch([running, pending, ...ended]) } }, { ok: true, value: [] }, now)
  expect(board.sections.running.rows.map(item => item.name)).toEqual(['running-1 · 審查', 'pending-1 · 審查'])
  expect(board.sections.running.total).toBe(2)
  expect(board.summary.runningDispatches).toBe(1)
})
test('Z2a parseDispatch accepts the process fields and an older script output without them', () => {
  const parsed = parseDispatch({ runs: [
    { RunKey: 'old', LineSlug: 'line-a', State: 'running' },
    { RunKey: 'new', LineSlug: 'line-a', State: 'pending', OwnerRole: 'entry', OwnerPid: 4242, OwnerLiveness: 'gone', ChildPid: 9898, ChildLiveness: 'alive' },
    { RunKey: 'nulls', LineSlug: 'line-a', State: 'pending', OwnerRole: null, OwnerPid: null, OwnerLiveness: null, ChildPid: null, ChildLiveness: null },
    { RunKey: 'bad-pid', LineSlug: 'line-a', State: 'pending', OwnerPid: '4242' },
    { RunKey: 'bad-child-pid', LineSlug: 'line-a', State: 'pending', ChildPid: {} },
    { RunKey: 'bad-liveness', LineSlug: 'line-a', State: 'pending', ChildLiveness: 1 },
  ], accounts: [] })
  expect(parsed?.runs.map(run => run.RunKey)).toEqual(['old', 'new', 'nulls'])
  expect(parsed?.runs[1].ChildLiveness).toBe('alive')
})

const ended = (index: number, fields: Partial<DispatchHistoryItem> = {}): DispatchHistoryItem => ({ RunKey: `e${index}`, LineSlug: `line-${index % 20}`, State: 'ended', TaskType: 'review', Result: 'success', ExecutorPlatform: 'codex', Account: 'acct-a', EndedUtc: new Date(now.getTime() - (index + 1) * 60000).toISOString(), DurationSeconds: 60, ...fields })
const historyOf = (count: number): DispatchHistoryItem[] => [
  ...Array.from({ length: 100 }, (_, index) => ended(index)),
  ...Array.from({ length: 8 }, (_, index) => ended(100 + index, { LineSlug: `failed-${index}`, Result: 'failed', FailureReason: 'timeout' })),
  ...Array.from({ length: 4 }, (_, index) => ended(108 + index, { LineSlug: `rejected-${index}`, Result: 'rejected', RejectionKind: 'usage-limit' })),
  ...Array.from({ length: 3 }, (_, index) => ended(112 + index, { LineSlug: `invalid-${index}`, State: 'invalid', Result: null, EndedUtc: null, RecordUpdatedUtc: new Date(now.getTime() - 60000).toISOString() }))
].slice(0, count)
test('Z4 ended runs merge successes per line and type, keep failures and rejections as their own rows and page by ten', () => {
  const view = endedView(dispatch([], { history: historyOf(115), totalCount: 115 }), now)
  expect(view.totalRuns).toBe(115)
  expect(view.abnormalRuns).toBe(11)
  expect(view.items.length).toBe(20 + 8 + 4 + 3)
  expect(view.note).toBe(null)
  expect(view.items.filter(item => item.abnormal).length).toBe(11)
  const merged = view.items.find(item => item.row.name === 'line-0 · 審查')
  expect(merged?.runCount).toBe(5)
  expect(segmentsText(merged?.row.detail)).toBe('acct-a · 完成 5 次 · 平均耗時 1 分鐘')
  expect(merged?.row.tag).toBe('Codex')
  const failed = view.items.find(item => item.row.name === 'failed-0 · 審查')
  expect(segmentsText(failed?.row.detail)).toBe('acct-a · 失敗（超過時限）')
  expect(failed?.row.dot).toBe('error')
  const rejected = view.items.find(item => item.row.name === 'rejected-0 · 審查')
  expect(segmentsText(rejected?.row.detail)).toBe('acct-a · 被拒絕（額度用完）')
  expect(rejected?.row.dot).toBe('warning')
  const invalid = view.items.find(item => item.row.name === 'invalid-0 · 審查')
  expect(segmentsText(invalid?.row.detail)).toBe('acct-a · 紀錄無法讀取')
  expect(invalid?.row.right).toBe('1 分鐘前')
  const first = pageEnded(view, 'all', 1)
  expect(DISPATCH_PAGE_SIZE).toBe(10)
  expect([first.items.length, first.page, first.pageCount, first.rowCount, first.runCount]).toEqual([10, 1, 4, 35, 115])
  expect(pageEnded(view, 'all', 4).items.length).toBe(5)
  expect(pageEnded(view, 'all', 99).page).toBe(4)
  expect(pageEnded(view, 'all', 0).page).toBe(1)
  expect(pageEnded(view, 'all', Number.NaN).page).toBe(1)
  const abnormal = pageEnded(view, 'abnormal', 1)
  expect(abnormal.items.every(item => item.abnormal)).toBe(true)
  expect([abnormal.items.length, abnormal.pageCount, abnormal.rowCount, abnormal.runCount]).toEqual([10, 2, 11, 11])
  expect(pageEnded(view, 'abnormal', 2).items.length).toBe(1)
  expect(pageEnded(endedView(dispatch([]), now), 'all', 1)).toEqual({ items: [], page: 1, pageCount: 1, rowCount: 0, runCount: 0 })
})
test('Z4 ended rows are ordered by their latest end time with missing times last, and records without a task type merge under one key', () => {
  const groups = mergeEndedRuns([
    ended(0, { LineSlug: 'a', TaskType: null, EndedUtc: '2026-11-16T10:00:00Z' }),
    ended(1, { LineSlug: 'a', TaskType: null, EndedUtc: '2026-11-16T11:00:00Z' }),
    ended(2, { LineSlug: 'b', EndedUtc: '2026-11-16T11:30:00Z' }),
    ended(3, { LineSlug: 'c', EndedUtc: null, RecordUpdatedUtc: null }),
    ended(4, { LineSlug: 'd', Result: 'failed', EndedUtc: '2026-11-16T09:00:00Z' })
  ])
  expect(groups.map(group => [group.lineSlug, group.kind, group.count])).toEqual([['b', 'success', 1], ['a', 'success', 2], ['d', 'failed', 1], ['c', 'success', 1]])
  expect(groups[1].latest.RunKey).toBe('e1')
  expect(dispatchTaskLabel({ TaskType: null })).toBe('派工')
  expect(mergeEndedRuns([ended(0, { Result: null }), ended(1, { Result: 'something-new' })]).map(group => group.kind)).toEqual(['failed', 'failed'])
})
test('Z4 ended time falls back to the record time and the single-run text omits the count', () => {
  const view = endedView(dispatch([], { history: [ended(0, { EndedUtc: null, RecordUpdatedUtc: '2026-11-16T11:00:00Z', DurationSeconds: null })], totalCount: 1 }), now)
  expect(view.items[0].row.right).toBe('1 小時前')
  expect(segmentsText(view.items[0].row.detail)).toBe('acct-a · 完成')
})
test('Z4 history is optional in the parsed section and falls back to the ended runs', () => {
  expect(parseDispatch({ runs: [], accounts: [] })?.history).toBe(undefined)
  const parsed = parseDispatch({ runs: [], accounts: [], history: [{ RunKey: 'h1', LineSlug: 'a', State: 'ended', Result: 'success' }, { RunKey: 5, LineSlug: 'a', State: 'ended' }, { RunKey: 'h3', LineSlug: 'a', State: 'ended', DurationSeconds: 'x' }] })
  expect(parsed?.history?.map(item => item.RunKey)).toEqual(['h1'])
  expect(parseDispatch({ runs: [], accounts: [], history: 'x' })?.history).toBe(undefined)
  const runs: DispatchRun[] = [{ ...base, RunKey: 'run-e', State: 'ended', Result: 'success', EndedUtc: '2026-11-16T11:00:00Z' }, { ...base, RunKey: 'run-o', State: 'running' }, { ...base, RunKey: 'run-i', State: 'invalid' }]
  expect(endedSource(dispatch(runs)).map(item => item.RunKey)).toEqual(['run-e', 'run-i'])
  expect(endedSource(dispatch(runs, { history: [] })).map(item => item.RunKey)).toEqual(['run-e', 'run-i'])
  expect(endedSource(dispatch(runs, { history: [ended(1)] })).map(item => item.RunKey)).toEqual(['e1'])
  expect(endedSource(null)).toEqual([])
  expect(endedView(dispatch(runs, { totalCount: 40 }), now).note).toBe('僅列出最近 2 筆（共 39 筆紀錄）')
})
test('Z4 line dispatch badge follows its five priorities', () => {
  const at = (ms: number) => new Date(now.getTime() - ms).toISOString()
  const mine = (fields: Partial<DispatchRun>): DispatchRun => ({ ...base, LineSlug: 'line-a', RunKey: `k-${Math.random()}`, ...fields })
  const open = [mine({ State: 'pending', StartedUtc: at(1000) }), mine({ State: 'overdue', StartedUtc: at(2000) }), mine({ State: 'running', StartedUtc: at(3000) })]
  expect(lineDispatchBadge('line-a', dispatch(open), now)).toEqual({ text: '待判定', tone: 'warning' })
  expect(lineDispatchBadge('line-a', dispatch(open.slice(1)), now)).toEqual({ text: '逾時 · 審查', tone: 'error' })
  expect(lineDispatchBadge('line-a', dispatch(open.slice(2)), now)).toEqual({ text: '派工中 · 審查', tone: 'success' })
  const endedAt = (result: string, ms: number, extra: Partial<DispatchRun> = {}) => mine({ State: 'ended', Result: result, EndedUtc: at(ms), ...extra })
  expect(lineDispatchBadge('line-a', dispatch([endedAt('success', 3600000)]), now)).toBe(null)
  expect(lineDispatchBadge('line-a', dispatch([endedAt('failed', 3600000, { TaskType: 'edit' })]), now)).toEqual({ text: '實作失敗', tone: 'error' })
  expect(lineDispatchBadge('line-a', dispatch([endedAt('rejected', 3600000, { TaskType: 'survey' })]), now)).toEqual({ text: '取證被拒絕', tone: 'warning' })
  // 只看最近一筆已結束紀錄，且超過三天不顯示；成功的結果不顯示徽章。
  expect(lineDispatchBadge('line-a', dispatch([endedAt('success', 7200000), endedAt('failed', 3600000)]), now)).toEqual({ text: '審查失敗', tone: 'error' })
  expect(lineDispatchBadge('line-a', dispatch([endedAt('success', 4 * 86400000)]), now)).toBe(null)
  // history 內的已結束紀錄也算；其他線的紀錄與空資料沒有徽章。
  expect(lineDispatchBadge('line-a', dispatch([], { history: [ended(0, { LineSlug: 'line-a' })] }), now)).toBe(null)
  expect(lineDispatchBadge('line-a', dispatch([endedAt('success', 3600000, { LineSlug: 'line-b' })]), now)).toBe(null)
  expect(lineDispatchBadge('line-a', dispatch([]), now)).toBe(null)
  expect(lineDispatchBadge('line-a', null, now)).toBe(null)
})
test('Z4 task labels include design, edit and survey and keep unknown types as dispatch', () => {
  expect(['design', 'edit', 'survey', 'review', 'test', 'factcheck', 'image', 'other', 'constructor'].map(type => dispatchTaskLabel({ TaskType: type }))).toEqual(['設計', '實作', '取證', '審查', '測試', '事實查核', '影像', '派工', '派工'])
})
test('Z4 executor rows show only the current state: expired login has no extra and a reached limit starts with the recovery time', () => {
  const accounts = [
    { Name: 'expired', LastResult: 'rejected', LastRejectionKind: 'usage-limit', LastEndedUtc: '2026-11-16T11:00:00Z', UsageLimitUntilUtc: '2026-11-16T15:00:00Z', UsageLimitBasis: 'server-reset', Unsupported: [{ Model: 'model-x' }] },
    { Name: 'limited', LastResult: 'success', LastEndedUtc: '2026-11-16T11:00:00Z', LastRejectionKind: 'usage-limit', LastLimitResetLocal: '2099-11-22T17:21:00', Unsupported: [{ Model: 'model-x' }] }
  ]
  const value = dispatch([], { accounts: accounts as Dispatch['accounts'], totalCount: 0 })
  const expired = codexQuotaRow({ Name: 'expired', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\home' }, value, now)
  expect(expired.extra ?? null).toBe(null)
  expect([expired.right, expired.tag, expired.wrap, expired.login?.account]).toEqual(['登入失效', 'Codex', true, 'expired'])
  expect(segmentsText(expired.detail)).toBe('需重新登入才可派工')
  const limited = codexQuotaRow({ Name: 'limited', State: 'unknown', ErrorKind: 'limit-reached' }, value, now)
  expect(limited.right).toBe('已達上限')
  expect(limited.extra?.[0].text).toMatch(/^重設 11\/22 17:21/)
  expect(limited.extra?.[0].tone).toBe('warning')
  expect(segmentsText(limited.extra)).toMatch(/ · 上次派工完成 · 1 小時前 · 不支援 model-x$/)
  expect(limited.wrap).toBe(true)
  // accountExtra 片段順序：恢復時間、上次派工、不支援的 model。
  const order = accountExtra({ Name: 'x', LastResult: 'failed', LastFailureReason: 'timeout', LastEndedUtc: '2026-11-16T11:00:00Z', UsageLimitUntilUtc: '2026-11-16T15:00:00Z', UsageLimitBasis: 'default', Unsupported: [{ Model: 'm' }] }, now)
  expect(order?.filter(item => item.text !== ' · ').map(item => item.text.split(' ')[0])).toEqual(['額度用完', '上次派工失敗（超過時限）', '不支援'])
})
test('Z4 executor rows list Codex accounts first and mark an Antigravity permission mismatch on the right', () => {
  const agy = { Name: 'agy', Platform: 'antigravity', Unsupported: [], PermissionStatus: 'mismatch', LastResult: 'success', LastEndedUtc: '2026-11-16T11:00:00Z' }
  const value = dispatch([], { accounts: [agy] as Dispatch['accounts'] })
  const rows = executorRows([{ Name: 'a', State: 'ok', PrimaryRemaining: 40 }], value, now)
  expect(rows.map(item => [item.name, item.right, item.wrap])).toEqual([['a', '可用', true], ['Antigravity', '權限不符', true]])
  expect(rows[0].bar).toBe(null)
  const quotaRows = quotaAccountRows([{ Name: 'a', State: 'ok', PrimaryRemaining: 40 }], value, now)
  expect(quotaRows.map(item => [item.name, item.right, item.wrap])).toEqual([['a', '剩 40%', true], ['Antigravity', '權限不符', true]])
  expect(rows[1].tone).toBe('normal')
  expect(rows[1].rightTone).toBe('error')
  expect(rows[1].dot).toBe('error')
  expect(segmentsText(rows[1].extra)).toBe('上次派工完成 · 1 小時前')
  expect(executorRows([], dispatch([], { accounts: [{ ...agy, PermissionStatus: 'ok' }] as Dispatch['accounts'] }), now)[0].right).toBe('可用')
  expect(executorRows([], null, now)).toEqual([])
})
test('Z4 executor summary counts usable Codex accounts and Antigravity, and ignores accounts whose query failed', () => {
  const accounts = [{ Name: 'c', UsageLimitUntilUtc: '2026-11-16T15:00:00Z', Unsupported: [] }, { Name: 'agy', Platform: 'antigravity', Unsupported: [], PermissionStatus: 'mismatch' }]
  const value = dispatch([], { accounts: accounts as Dispatch['accounts'] })
  const quota = [{ Name: 'a', State: 'ok' }, { Name: 'b', State: 'unknown', ErrorKind: 'auth-expired' }, { Name: 'c', State: 'ok' }, { Name: 'd', State: 'unknown', ErrorKind: 'limit-reached' }, { Name: 'e', State: 'unknown', ErrorKind: 'other' }]
  expect(executorSummary(quota, value, now)).toEqual({ usable: 2, total: 6, codexAllDown: false, recoveryMs: null })
  expect(executorSummary([{ Name: 'a', State: 'ok' }], dispatch([]), now)).toEqual({ usable: 1, total: 1, codexAllDown: false, recoveryMs: null })
  expect(executorSummary([], dispatch([], { accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [] }] as Dispatch['accounts'] }), now)).toEqual({ usable: 1, total: 1, codexAllDown: false, recoveryMs: null })
  expect(executorSummary([], null, now)).toBe(null)
})
test('Z7-e rejected runs merge by line, type and rejection kind and do not count as failures', () => {
  const rejected = (index: number, fields: Partial<DispatchHistoryItem> = {}) => ended(index, { LineSlug: 'line-r', Result: 'rejected', RejectionKind: 'usage-limit', ...fields })
  const view = endedView(dispatch([], { history: [
    rejected(0), rejected(1), rejected(2),
    rejected(3, { RejectionKind: 'unauthorized' }),
    rejected(4, { TaskType: 'edit' }),
    rejected(5, { LineSlug: 'line-s', RejectionKind: undefined }), rejected(6, { LineSlug: 'line-s', RejectionKind: null }),
    ended(7, { LineSlug: 'line-f', Result: 'failed', FailureReason: 'timeout' }),
    ended(8, { LineSlug: 'line-i', State: 'invalid', Result: null, EndedUtc: null, RecordUpdatedUtc: '2026-11-16T11:00:00Z' })
  ], totalCount: 9 }), now)
  const byName = (name: string, text?: string) => view.items.filter(item => item.row.name === name && (text === undefined || segmentsText(item.row.detail).endsWith(text)))
  const merged = byName('line-r · 審查', '被拒絕 3 次（額度用完）')
  expect(merged.length).toBe(1)
  expect([merged[0].runCount, merged[0].abnormal]).toEqual([3, false])
  expect(byName('line-r · 審查', '被拒絕（登入失效）').length).toBe(1)
  expect(byName('line-r · 實作').length).toBe(1)
  const unknownKind = byName('line-s · 審查')
  expect(unknownKind.length).toBe(1)
  expect(unknownKind[0].runCount).toBe(2)
  expect(view.items.filter(item => item.abnormal).map(item => item.row.name).sort()).toEqual(['line-f · 審查', 'line-i · 審查'])
  expect(view.totalRuns).toBe(9)
  expect(view.abnormalRuns).toBe(2)
  const onlyFailed = pageEnded(view, 'abnormal', 1)
  expect(onlyFailed.items.map(item => item.row.name).sort()).toEqual(['line-f · 審查', 'line-i · 審查'])
  expect([onlyFailed.rowCount, onlyFailed.runCount]).toEqual([2, 2])
})
test('Z7-f ended rows use short executor tags, put the Codex account in the detail and colour the result by outcome', () => {
  const item = (fields: Partial<DispatchHistoryItem>) => endedView(dispatch([], { history: [ended(0, { LineSlug: 'x', ...fields })], totalCount: 1 }), now).items[0].row
  const codex = item({ ExecutorPlatform: 'codex', Account: 'acct-a' })
  const agy = item({ ExecutorPlatform: 'antigravity', Account: 'agy' })
  const claude = item({ ExecutorPlatform: 'claude', Account: null })
  expect([codex.tag, agy.tag, claude.tag]).toEqual(['Codex', 'Antigravity', 'Claude'])
  expect(codex.detail?.[0]).toEqual({ text: 'acct-a', tone: 'normal' })
  expect(segmentsText(agy.detail)).not.toMatch(/agy/)
  expect(segmentsText(claude.detail)).toBe('完成 · 耗時 1 分鐘')
  const success = item({})
  expect(success.detail?.map(part => part.tone)).toEqual(['normal', 'normal', 'normal'])
  expect([success.dot, success.detail?.[2].text]).toEqual(['inactive', '完成 · 耗時 1 分鐘'])
  const failed = item({ Result: 'failed', FailureReason: 'timeout' })
  expect([failed.dot, failed.detail?.[2].tone]).toEqual(['error', 'error'])
  const rejected = item({ Result: 'rejected', RejectionKind: 'usage-limit' })
  expect([rejected.dot, rejected.detail?.[2].tone]).toEqual(['warning', 'warning'])
  const invalid = item({ State: 'invalid', Result: null, EndedUtc: null, RecordUpdatedUtc: '2026-11-16T11:00:00Z' })
  expect([invalid.dot, invalid.detail?.[2].tone]).toEqual(['error', 'error'])
})
test('Z7-f ended rows with a missing or unknown result are red failures with a red dot', () => {
  const item = (fields: Partial<DispatchHistoryItem>) => endedView(dispatch([], { history: [ended(0, { LineSlug: 'x', ...fields })], totalCount: 1 }), now).items[0]
  for (const fields of [{ Result: null }, { Result: 'unknown-result' }] as Partial<DispatchHistoryItem>[]) {
    const view = item(fields)
    expect([view.abnormal, view.row.dot, view.row.detail?.at(-1)?.tone]).toEqual([true, 'error', 'error'])
  }
})
test('Z7-g line dispatch badge shows only recent failures and rejections and keeps the open-run priorities', () => {
  const at = (ms: number) => new Date(now.getTime() - ms).toISOString()
  const mine = (fields: Partial<DispatchRun>): DispatchRun => ({ ...base, LineSlug: 'line-a', RunKey: `k-${Math.random()}`, ...fields })
  const endedAt = (result: string, ms: number, extra: Partial<DispatchRun> = {}) => mine({ State: 'ended', Result: result, EndedUtc: at(ms), ...extra })
  expect(lineDispatchBadge('line-a', dispatch([endedAt('success', 60000)]), now)).toBe(null)
  expect(lineDispatchBadge('line-a', dispatch([endedAt('failed', 7200000, { TaskType: 'edit' }), endedAt('success', 3600000)]), now)).toBe(null)
  expect(lineDispatchBadge('line-a', dispatch([endedAt('failed', 3600000)]), now)).toEqual({ text: '審查失敗', tone: 'error' })
  expect(lineDispatchBadge('line-a', dispatch([endedAt('rejected', 3600000, { TaskType: 'survey' })]), now)).toEqual({ text: '取證被拒絕', tone: 'warning' })
  expect(lineDispatchBadge('line-a', dispatch([endedAt('failed', 3 * 86400000 - 60000)]), now)).toEqual({ text: '審查失敗', tone: 'error' })
  expect(lineDispatchBadge('line-a', dispatch([endedAt('failed', 3 * 86400000 + 60000)]), now)).toBe(null)
  const open = [mine({ State: 'pending', StartedUtc: at(1000) }), mine({ State: 'overdue', StartedUtc: at(2000) }), mine({ State: 'running', StartedUtc: at(3000) })]
  expect(lineDispatchBadge('line-a', dispatch(open), now)).toEqual({ text: '待判定', tone: 'warning' })
  expect(lineDispatchBadge('line-a', dispatch(open.slice(1)), now)).toEqual({ text: '逾時 · 審查', tone: 'error' })
  expect(lineDispatchBadge('line-a', dispatch(open.slice(2)), now)).toEqual({ text: '派工中 · 審查', tone: 'success' })
})
test('Z7-h executor rows put usable executors first and order the unusable ones by recovery time', () => {
  const hours = (count: number) => new Date(now.getTime() + count * 3600000).toISOString()
  const value = dispatch([], { accounts: [
    { Name: 'late', UsageLimitUntilUtc: hours(5), UsageLimitBasis: 'server-reset', Unsupported: [] },
    { Name: 'soon', UsageLimitUntilUtc: hours(2), UsageLimitBasis: 'server-reset', Unsupported: [] },
    { Name: 'agy', Platform: 'antigravity', Unsupported: [] }
  ] as Dispatch['accounts'] })
  const quota = [
    { Name: 'late', State: 'unknown', ErrorKind: 'limit-reached' },
    { Name: 'login', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\h' },
    { Name: 'fine', State: 'ok', PrimaryRemaining: 60 },
    { Name: 'soon', State: 'unknown', ErrorKind: 'limit-reached' }
  ]
  expect(executorRows(quota, value, now).map(item => item.name)).toEqual(['fine', 'Antigravity', 'soon', 'late', 'login'])
  // 不可用的 Antigravity 排在可用的 Codex 之後。
  const mismatch = dispatch([], { accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [], PermissionStatus: 'mismatch' }] as Dispatch['accounts'] })
  expect(executorRows([{ Name: 'fine', State: 'ok', PrimaryRemaining: 60 }], mismatch, now).map(item => item.name)).toEqual(['fine', 'Antigravity'])
})
test('Z7-i Codex rows carry the recovery time first and keep the abnormal state on the right', () => {
  const accounts = [
    { Name: 'cut', LastResult: 'rejected', LastRejectionKind: 'usage-limit', LastEndedUtc: '2026-11-16T11:00:00Z', LastLimitResetLocal: '2099-11-22T17:21:00', Unsupported: [] },
    { Name: 'broke', LastResult: 'failed', LastFailureReason: 'timeout', LastEndedUtc: '2026-11-16T11:00:00Z', UsageLimitUntilUtc: '2026-11-16T15:00:00Z', UsageLimitBasis: 'server-reset', Unsupported: [] },
    { Name: 'okay', UsageLimitUntilUtc: '2026-11-16T15:00:00Z', UsageLimitBasis: 'server-reset', Unsupported: [{ Model: 'model-x' }] },
    { Name: 'gone', LastResult: 'success', Unsupported: [] }
  ]
  const value = dispatch([], { accounts: accounts as Dispatch['accounts'] })
  const reached = (name: string) => codexQuotaRow({ Name: name, State: 'unknown', ErrorKind: 'limit-reached' }, value, now)
  const cut = reached('cut')
  expect(cut.extra?.[0].text).toMatch(/^重設 /)
  expect(segmentsText(cut.extra)).not.toMatch(/額度用完/)
  expect(segmentsText(cut.extra)).not.toMatch(/上次派工/)
  const broke = reached('broke')
  expect(broke.extra?.[0].text).toMatch(/^恢復 /)
  expect(segmentsText(broke.extra)).not.toMatch(/額度用完/)
  expect(broke.extra?.filter(item => item.text.startsWith('上次派工')).map(item => [item.text, item.tone])).toEqual([['上次派工失敗（超過時限） · 1 小時前', 'normal']])
  const okay = codexQuotaRow({ Name: 'okay', State: 'ok', PrimaryRemaining: 60 }, value, now)
  expect(okay.extra?.[0].text).toMatch(/^額度用完 · 恢復 /)
  expect(okay.extra?.[okay.extra.length - 1]).toEqual({ text: '不支援 model-x', tone: 'warning' })
  const expired = codexQuotaRow({ Name: 'gone', State: 'unknown', ErrorKind: 'auth-expired', CodexHome: 'C:\\h' }, value, now)
  expect([expired.tone, expired.rightTone, expired.right]).toEqual(['normal', 'error', '登入失效'])
})
test('Z7-j Antigravity row shows availability on the right and the recovery time without the limit prefix', () => {
  const rowOf = (fields: Record<string, unknown> = {}) => antigravityRow({ Name: 'agy', Platform: 'antigravity', Unsupported: [], ...fields } as Dispatch['accounts'][number], now)
  const usable = rowOf()
  expect([usable.right, usable.rightTone ?? null, usable.tone]).toEqual(['可用', null, 'normal'])
  const mismatch = rowOf({ PermissionStatus: 'mismatch' })
  expect([mismatch.right, mismatch.rightTone, mismatch.tone]).toEqual(['權限不符', 'error', 'normal'])
  const limited = rowOf({ UsageLimitUntilUtc: new Date(now.getTime() + 3600000).toISOString(), UsageLimitBasis: 'server-reset' })
  expect([limited.right, limited.rightTone, limited.tone]).toEqual(['已達上限', 'error', 'normal'])
  expect(limited.extra?.[0].text).toMatch(/^恢復 /)
  expect(segmentsText(limited.extra)).not.toMatch(/額度用完/)
  // 權限不符與額度用完同時成立：靠右為「權限不符」，說明保留「額度用完 · 」前綴。
  const both = rowOf({ PermissionStatus: 'mismatch', UsageLimitUntilUtc: new Date(now.getTime() + 3600000).toISOString(), UsageLimitBasis: 'server-reset' })
  expect([both.right, both.rightTone, both.dot]).toEqual(['權限不符', 'error', 'error'])
  expect(both.extra?.[0].text).toMatch(/^額度用完 · 恢復 /)
})
test('Z7-k executor summary reports a paused Codex side and the earliest recovery time', () => {
  const hours = (count: number) => new Date(now.getTime() + count * 3600000).toISOString()
  const limited = [{ Name: 'a', State: 'unknown', ErrorKind: 'limit-reached' }, { Name: 'b', State: 'unknown', ErrorKind: 'limit-reached' }]
  const accounts = (agy: Record<string, unknown>) => dispatch([], { accounts: [
    { Name: 'a', UsageLimitUntilUtc: hours(3), Unsupported: [] },
    { Name: 'b', UsageLimitUntilUtc: hours(1), Unsupported: [] },
    { Name: 'agy', Platform: 'antigravity', Unsupported: [], ...agy }
  ] as Dispatch['accounts'] })
  // Codex 全部不可用但 Antigravity 可用：usable 大於 0，恢復時間取 Codex 最早者。
  expect(executorSummary(limited, accounts({}), now)).toEqual({ usable: 1, total: 3, codexAllDown: true, recoveryMs: now.getTime() + 3600000 })
  // 全部不可用：恢復時間取全部最早者。
  expect(executorSummary(limited, accounts({ UsageLimitUntilUtc: hours(0.5) }), now)).toEqual({ usable: 0, total: 3, codexAllDown: true, recoveryMs: now.getTime() + 1800000 })
  // 全部不可用且都沒有恢復時間：recoveryMs 為 null。
  expect(executorSummary([{ Name: 'x', State: 'unknown', ErrorKind: 'auth-expired' }], dispatch([]), now)).toEqual({ usable: 0, total: 1, codexAllDown: true, recoveryMs: null })
  expect(executorSummary([], dispatch([]), now)).toBe(null)
  expect(executorSummary([], null, now)).toBe(null)
})
test('Z7-x Antigravity dot stays grey and the right side says available when the last dispatch failed or was rejected', () => {
  const rowOf = (fields: Record<string, unknown>) => antigravityRow({ Name: 'agy', Platform: 'antigravity', Unsupported: [], ...fields } as Dispatch['accounts'][number], now)
  const failed = rowOf({ LastResult: 'failed', LastFailureReason: 'timeout', LastEndedUtc: '2026-11-16T11:00:00Z' })
  expect([failed.dot, failed.right, failed.rightTone ?? null]).toEqual(['inactive', '可用', null])
  expect(segmentsText(failed.extra)).toBe('上次派工失敗（超過時限） · 1 小時前')
  expect(failed.extra?.[0].tone).toBe('normal')
  const rejected = rowOf({ LastResult: 'rejected', LastRejectionKind: 'rate-limited', LastEndedUtc: '2026-11-16T11:00:00Z' })
  expect([rejected.dot, rejected.right]).toEqual(['inactive', '可用'])
  expect(segmentsText(rejected.extra)).toBe('上次派工被拒絕（請求過於頻繁） · 1 小時前')
  // 只有權限不符或額度用完時圓點才是紅色。
  expect(rowOf({ LastResult: 'failed', PermissionStatus: 'mismatch' }).dot).toBe('error')
  expect(rowOf({ LastResult: 'failed', UsageLimitUntilUtc: new Date(now.getTime() + 3600000).toISOString() }).dot).toBe('error')
})

test('subviews-2 main executor rows show availability only', () => {
  const accounts = [{ Name: 'acct-a', Unsupported: [], UsageLimitUntilUtc: new Date(now.getTime() + 3 * 3600000).toISOString(), UsageLimitBasis: 'server-reset' }, { Name: 'acct-b', Unsupported: [] }]
  const value = dispatch([], { accounts: accounts as Dispatch['accounts'] })
  const quota = [{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 100, SecondaryRemaining: 90 }, { Name: 'acct-b', State: 'ok', PrimaryRemaining: 55, SecondaryRemaining: 20 }]
  const rows = executorRows(quota, value, now)
  expect(rows.map(item => [item.name, item.right])).toEqual([['acct-b', '可用'], ['acct-a', '已達上限']])
  expect(rows.every(item => item.bar === null && item.detail === null)).toBe(true)
  expect(rows[1].rightTone).toBe('error')
  expect(segmentsText(rows[1].extra)).toMatch(/^恢復 /)
  expect(codexStatusRow({ Name: 'acct-b', State: 'ok', PrimaryRemaining: 55 }, value, now).dot).toBe('inactive')
})
test('subviews-3 quota rows keep both the remaining quota and the health record limit', () => {
  const until = new Date(now.getTime() + 3 * 3600000)
  const value = dispatch([], { accounts: [{ Name: 'acct-a', Unsupported: [], UsageLimitUntilUtc: until.toISOString(), UsageLimitBasis: 'server-reset' }] as Dispatch['accounts'] })
  const rows = quotaAccountRows([{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 100, PrimaryWindowMinutes: 300 }], value, now)
  expect(rows[0].right).toBe('剩 100%')
  expect(rows[0].dot).toBe('error')
  expect(rows[0].bar).toEqual({ percent: 100, tone: 'inactive', window: '5 小時' })
  expect(segmentsText(rows[0].extra)).toMatch(/^額度用完 · 恢復 /)
  const ok = quotaAccountRows([{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 100 }], dispatch([], { accounts: [{ Name: 'acct-a', Unsupported: [] }] as Dispatch['accounts'] }), now)
  expect(ok[0].dot).toBe('inactive')
  const agy = quotaAccountRows([], dispatch([], { accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [] }] as Dispatch['accounts'] }), now)
  expect(agy.length).toBe(1)
  expect(agy[0].bar).toBe(null)
  expect(segmentsText(agy[0].extra)).toBe('沒有額度資料 · 尚未派工')
})
const agyBuckets = [
  { Group: 'Gemini Models', Id: 'gemini-weekly', Window: 'weekly', RemainingPercent: 6.1, ResetsAtUtc: '2026-11-20T06:14:43Z' },
  { Group: 'Gemini Models', Id: 'gemini-5h', Window: '5h', RemainingPercent: 98.4, ResetsAtUtc: '2026-11-16T15:30:30Z' },
  { Group: 'Claude and GPT models', Id: '3p-weekly', Window: 'weekly', RemainingPercent: 100, ResetsAtUtc: null },
  { Group: 'Claude and GPT models', Id: '3p-5h', Window: '5h', RemainingPercent: 100, ResetsAtUtc: null }
]
const agyAccount = (extra: Record<string, unknown> = {}) => ({ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: agyBuckets, ...extra }) as Dispatch['accounts'][number]
test('subviews-8 the quota subview lists one Antigravity row per model group with the 5 hour window first', () => {
  const rows = quotaAccountRows([], dispatch([], { accounts: [agyAccount()] }), now)
  expect(rows.map(item => [item.name, item.tag, item.right])).toEqual([['Gemini Models', 'Antigravity', '剩 98%'], ['Claude and GPT models', 'Antigravity', '剩 100%']])
  expect(rows[0].bar).toEqual({ percent: 98, tone: 'inactive', window: '5 小時' })
  expect(rows[1].bar).toEqual({ percent: 100, tone: 'inactive', window: '5 小時' })
  // 說明比照 Codex 列：最短視窗與重置時間，之後是其餘視窗的剩餘量與重置時間；額度全滿沒有重置時間時省略該段。
  expect(segmentsText(rows[0].detail)).toMatch(/^5 小時 · \d\d-\d\d \d\d:\d\d 重置 · 週 6%（\d\d-\d\d \d\d:\d\d 重置）$/)
  expect(rows[0].detail?.find(item => item.text === '6%')?.tone).toBe('warning')
  expect(segmentsText(rows[1].detail)).toBe('5 小時 · 週 100%')
  expect(rows[1].detail?.find(item => item.text === '100%')?.tone).toBe('normal')
  // 週額度偏低時圓點取各視窗的最低值。
  expect([rows[0].dot, rows[1].dot]).toEqual(['error', 'inactive'])
  expect(rows.every(item => item.wrap === true && item.extra == null)).toBe(true)
})
test('subviews-8 Antigravity status labels and the last dispatch result appear once, on the first group row', () => {
  const limited = quotaAccountRows([], dispatch([], { accounts: [agyAccount({ UsageLimitUntilUtc: new Date(now.getTime() + 3 * 3600000).toISOString(), UsageLimitBasis: 'server-reset', LastResult: 'success', LastEndedUtc: '2026-11-16T11:00:00Z' })] }), now)
  expect(segmentsText(limited[0].extra)).toMatch(/^已達上限 · 恢復 .+ · 上次派工完成 · 1 小時前$/)
  expect(limited[0].extra?.[0]).toEqual({ text: '已達上限', tone: 'error' })
  expect(limited[1].extra == null).toBe(true)
  expect(limited.map(item => item.dot)).toEqual(['error', 'error'])
  const mismatch = quotaAccountRows([], dispatch([], { accounts: [agyAccount({ PermissionStatus: 'mismatch' })] }), now)
  expect(segmentsText(mismatch[0].extra)).toBe('權限不符')
  expect(mismatch.map(item => item.dot)).toEqual(['error', 'error'])
  const unsupported = quotaAccountRows([], dispatch([], { accounts: [agyAccount({ Unsupported: [{ Profile: 'agy-neon', Model: 'gemini-4-neon' }] })] }), now)
  expect(segmentsText(unsupported[0].extra)).toBe('不支援 gemini-4-neon')
})
test('subviews-8 an Antigravity row without usable windows falls back to the single row with a no-data note', () => {
  for (const usage of [null, undefined, []]) {
    const rows = quotaAccountRows([], dispatch([], { accounts: [agyAccount({ Usage: usage })] }), now)
    expect(rows.length).toBe(1)
    expect([rows[0].name, rows[0].right, rows[0].bar]).toEqual(['Antigravity', '可用', null])
    expect(segmentsText(rows[0].extra)).toBe('沒有額度資料 · 尚未派工')
  }
  const limited = quotaAccountRows([], dispatch([], { accounts: [agyAccount({ Usage: null, UsageLimitUntilUtc: new Date(now.getTime() + 3600000).toISOString() })] }), now)
  expect([limited[0].right, limited[0].rightTone]).toEqual(['已達上限', 'error'])
})
test('subviews-8 usage is display only: the main row, availability and summary ignore it', () => {
  const withUsage = dispatch([], { accounts: [agyAccount()] })
  const without = dispatch([], { accounts: [agyAccount({ Usage: null })] })
  expect(executorRows([], withUsage, now)).toEqual(executorRows([], without, now))
  expect(executorRows([], withUsage, now).map(item => [item.name, item.right, item.bar])).toEqual([['Antigravity', '可用', null]])
  expect(executorSummary([], withUsage, now)).toEqual(executorSummary([], without, now))
  // 額度視窗為 0% 也不使 Antigravity 變成不可用。
  const empty = dispatch([], { accounts: [agyAccount({ Usage: agyBuckets.map(item => ({ ...item, RemainingPercent: 0 })) })] })
  expect(executorSummary([], empty, now)).toEqual({ usable: 1, total: 1, codexAllDown: false, recoveryMs: null })
})
test('subviews-8 Antigravity rows stay next to each other while Codex rows are ordered by availability', () => {
  const value = dispatch([], { accounts: [{ Name: 'acct-a', Platform: 'codex', Unsupported: [], UsageLimitUntilUtc: new Date(now.getTime() + 3 * 3600000).toISOString(), UsageLimitBasis: 'server-reset' }, agyAccount()] as Dispatch['accounts'] })
  const rows = quotaAccountRows([{ Name: 'acct-a', State: 'ok', PrimaryRemaining: 100 }], value, now)
  expect(rows.map(item => item.name)).toEqual(['Gemini Models', 'Claude and GPT models', 'acct-a'])
})
test('subviews-8 parseDispatch keeps valid usage windows and drops malformed ones', () => {
  const parsed = parseDispatch({ runs: [], accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: [...agyBuckets, { Group: 'x', Window: '5h' }, { Group: 'x', Window: '5h', RemainingPercent: '12' }, 'junk', { Window: '5h', RemainingPercent: 1 }] }, { Name: 'b', Platform: 'antigravity', Unsupported: [], Usage: ['junk'] }, { Name: 'c', Unsupported: [] }] })
  expect(parsed?.accounts[0].Usage).toEqual(agyBuckets.map(item => ({ ...item })))
  expect(parsed?.accounts[1].Usage).toBe(null)
  expect(parsed?.accounts[2].Usage).toBe(null)
  expect(parseDispatch({ runs: [], accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: agyBuckets[1] }] })?.accounts[0].Usage).toEqual([agyBuckets[1]])
  const withError = parseDispatch({ runs: [], accounts: [{ Name: 'agy', Platform: 'antigravity', Unsupported: [], Usage: null, UsageError: '結束碼 3' }, { Name: 'b', Platform: 'antigravity', Unsupported: [], UsageError: 3 }, { Name: 'c', Platform: 'antigravity', Unsupported: [], UsageError: '  ' }] })
  expect(withError?.accounts.map(account => account.UsageError)).toEqual(['結束碼 3', null, null])
})
test('subviews-8 a failed Antigravity query shows a red unavailable row like a failed Codex query, with the status label kept', () => {
  const failed = quotaAccountRows([], dispatch([], { accounts: [agyAccount({ Usage: null, UsageError: '查詢逾時（10 秒）' })] }), now)
  expect(failed.length).toBe(1)
  expect([failed[0].name, failed[0].tone, failed[0].dot, failed[0].right, failed[0].bar]).toEqual(['Antigravity · 無法取得：查詢逾時（10 秒）', 'error', 'error', '', null])
  expect(segmentsText(failed[0].extra)).toBe('尚未派工')
  // 與 Codex 的查詢失敗列相同的外觀：紅字、紅點，不並列「沒有額度資料」。
  const codex = quotaAccountRows([{ Name: 'acct-a', State: 'unknown', Error: 'exit 1：x', ErrorReason: '查詢逾時（10 秒）' }], dispatch([], { accounts: [{ Name: 'acct-a', Platform: 'codex', Unsupported: [] }] as Dispatch['accounts'] }), now)
  expect([codex[0].tone, codex[0].dot]).toEqual([failed[0].tone, failed[0].dot])
  expect(JSON.stringify(failed)).not.toMatch(/沒有額度資料/)
  const limited = quotaAccountRows([], dispatch([], { accounts: [agyAccount({ Usage: null, UsageError: '結束碼 3', PermissionStatus: 'mismatch' })] }), now)
  expect([limited[0].right, limited[0].rightTone, limited[0].dot]).toEqual(['權限不符', 'error', 'error'])
  // 有額度時不顯示失敗列（額度優先）；失敗分類為空白時視為沒有失敗。
  expect(quotaAccountRows([], dispatch([], { accounts: [agyAccount({ UsageError: '結束碼 3' })] }), now).map(item => item.name)).toEqual(['Gemini Models', 'Claude and GPT models'])
  expect(segmentsText(quotaAccountRows([], dispatch([], { accounts: [agyAccount({ Usage: null, UsageError: '  ' })] }), now)[0].extra)).toBe('沒有額度資料 · 尚未派工')
  // 主畫面的 Antigravity 列不因查詢失敗改變。
  expect(executorRows([], dispatch([], { accounts: [agyAccount({ Usage: null, UsageError: '結束碼 3' })] }), now)).toEqual(executorRows([], dispatch([], { accounts: [agyAccount({ Usage: null })] }), now))
})
test('subviews-8 the quota subview count follows executors, not the number of Antigravity group rows', () => {
  const value = dispatch([], { accounts: [{ Name: 'a', Platform: 'codex', Unsupported: [] }, { Name: 'b', Platform: 'codex', Unsupported: [] }, agyAccount()] as Dispatch['accounts'] })
  const board = buildBoard({ ok: true, value: { scannedRoots: [], lines: [], workRoots: [], quota: [{ Name: 'a', State: 'ok', PrimaryRemaining: 50 }, { Name: 'b', State: 'ok', PrimaryRemaining: 60 }], warnings: [], dispatch: value } }, { ok: true, value: [] }, now)
  expect(board.sections.quotaAccounts.rows.length).toBe(4)
  expect(board.sections.quotaAccounts.total).toBe(3)
  expect(board.sections.executors.total).toBe(3)
})
