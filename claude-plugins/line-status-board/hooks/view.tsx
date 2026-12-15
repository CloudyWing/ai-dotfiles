import type { Engine, RenderSurface } from 'claude-code'
import type { Board, BoardAttentionItem, BoardBadge, BoardListId, BoardLogin, BoardRow, BoardSection, BoardSummary, CleanupItem, CleanupView, DetailSegment, DispatchView, DotTone, IconId, PaneView, QuotaStatus, RowGroupId, SectionId, SectionState, SubviewId } from '../types'
import { ATTENTION_TITLE, DIVIDER_MODE, DIVIDER_SVG, ICON_ALT, FOOTER_STACK_BELOW_COLUMNS, KPI_CAPTION_MIN_COLUMNS, LIGHT_DIVIDER_SVG, SECTION_ICONS, SUBVIEW_ICONS, SUBVIEW_NAV_IDS, SUBVIEW_TITLES, SUBVIEW_UNITS, dividerText, iconSvg, isCollapsed, kpiText, sectionTitleParts, subviewCountSuffix } from './board/board'
import { PRIMARY_BUTTON, STANDARD_BUTTON, TEXT_BUTTON } from './board/buttons'
import { cleanupItemDetail, cleanupItemName, formatBytes, groupCleanupItems, closableCleanupLines } from './board/cleanup'
import { BADGE_BG, BAR_HEIGHT, BAR_WIDTH, CURRENT_BG, DISABLED_TEXT, HOVER_BG, ICON_SIZE, NAME_SHRINK, NEUTRAL_BADGE_BG, NOTE_SHRINK, TONE_BG, canShowNote } from './board/common'
import { pageEnded } from './board/dispatch'
import type { EndedFilter } from './board/dispatch'
import { quotaBarSvg, quotaBarText, LOGIN_COMMAND_MODE, loginDisplayMode, quotaUpdatedText, windowLabel } from './board/quota'
import type { QuotaMode } from './board/quota'
import { SESSION_OPEN_MODE, sessionOpenTarget } from './board/sessions'

// 面板畫面：只依傳入的資料與動作產生畫面，不讀 atom、不註冊事件。atom、動作函式與事件註冊在 register.tsx。
type ResolvedUi = ReturnType<Engine['ui']['resolve']>
export type PaneUi = Pick<ResolvedUi, 'Box' | 'Text' | 'Button' | 'Link'> & { Svg?: ResolvedUi['Svg'] }
export type PaneData = {
  board: Board | null
  updated: string | null
  busy: boolean
  sectionState: SectionState
  view: DispatchView
  pane: PaneView
  quotaStatus: QuotaStatus
  shownLogins: string[]
  cleanupView: CleanupView
  pendingClosed: string[]
  appliedClosed: string[]
  closedChanged: boolean
  columns: number | undefined
  canCleanup: boolean
}
export type PaneActions = {
  toggle(id: SectionId): Promise<void>
  setView(id: PaneView['id']): Promise<void>
  setDispatchView(patch: Partial<DispatchView>): Promise<void>
  refresh(cwd?: string, isCwdChange?: boolean, useCache?: boolean, quota?: QuotaMode): Promise<void>
  copyLogin(login: BoardLogin, surface: RenderSurface): Promise<void>
  openSession(argv: string[]): Promise<void>
  copyDispatchDetail(text: string | null, surface: RenderSurface, successText?: string): Promise<void>
  runCleanup(confirm: boolean, reset?: boolean): Promise<void>
  closeCleanup(): Promise<void>
  toggleClosedLineSelection(slug: string): Promise<void>
}

const EMPTY_TEXT: Record<RowGroupId, string> = {
  running: '目前沒有執行中的 Session 或派工，也沒有最近 24 小時有活動的 Session，較舊的 Session 不列出。開始工作或派工後會列在這裡。',
  lines: '最近 24 小時沒有活動的工作線，較早的線列在「停擺的線」與「已結束的線」。',
  stalledLines: '目前沒有停擺的線。',
  executors: '沒有 Codex 帳號資料，請確認派工帳號已登記。',
  quotaAccounts: '沒有 Codex 帳號資料，請確認派工帳號已登記。',
  endedDispatch: '還沒有已結束的派工，派工完成後會列在這裡。',
  closedLines: '最近 30 天內沒有已結束的線。',
  workRoots: '沒有可掃描的工作目錄，請確認「掃描位置」設定。'
}
const SCOPE_UNKNOWN_TEXT = '因狀態查詢失敗而無法判定掃描範圍，恢復後重新整理將自動補齊。'

export function renderPane(ui: PaneUi, data: PaneData, actions: PaneActions) {
  const { Box, Text, Button, Link, Svg } = ui
  const { board, updated, busy, sectionState, view, pane, quotaStatus, shownLogins, cleanupView, pendingClosed, closedChanged, columns, canCleanup } = data
  const renderLogin = (login: BoardLogin) => {
    const mode = loginDisplayMode(LOGIN_COMMAND_MODE, login.command, shownLogins.includes(login.account))
    return <Box flexDirection="column">
      {mode === 'invalid' && <Text size="caption" dimColor>CodexHome 路徑含特殊字元，請手動登入</Text>}
      {(mode === 'copy' || mode === 'copy-and-text') && <Button key={`copy-login-${login.account}`} label="複製登入命令" {...STANDARD_BUTTON} onPress={press => actions.copyLogin(login, press.surface)} />}
      {(mode === 'text' || mode === 'copy-and-text') && <Text mono>{login.command}</Text>}
    </Box>
  }
  // 工作線徽章：底色依 tone；只承載需要注意或進行中的派工狀態。
  const renderBadge = (badge: BoardBadge) => <Box flexShrink={0} paddingX="xs" backgroundColor={BADGE_BG[badge.tone]}><Text size="caption" color={badge.tone}>{badge.text}</Text></Box>
  // 「需要你處理」卡內徽章：中性灰底加 dimColor，只承載原因分類，嚴重度由圓點與卡片底色表達。
  const renderNeutralBadge = (text: string) => <Box flexShrink={0} paddingX="xs" backgroundColor={NEUTRAL_BADGE_BG}><Text size="caption" dimColor>{text}</Text></Box>
  const renderSegments = (segments: DetailSegment[], wrap: boolean) => <Text size="caption" wrap={wrap ? undefined : 'truncate-end'}>{segments.map((segment, i) => <Text key={String(i)} color={segment.tone === 'warning' ? 'warning' : segment.tone === 'error' ? 'error' : undefined} dimColor={segment.tone === 'normal'}>{segment.text}</Text>)}</Text>
  const renderRow = (sectionId: RowGroupId, item: BoardRow, index: number) => {
    const iconId: IconId = item.icon ?? SECTION_ICONS[sectionId]
    const target = Svg && iconId === 'sessions' ? sessionOpenTarget(SESSION_OPEN_MODE, item.link) : null
    return <Box key={`row-${sectionId}-${index}`} flexDirection="row" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={item.isCurrent ? CURRENT_BG : undefined} hover={{ backgroundColor: HOVER_BG }}>
      <Box flexDirection="row" flexShrink={0} height={1} alignSelf="flex-start" alignItems="center" gap="xs">
        {Svg && <Svg source={iconSvg(iconId)} alt={ICON_ALT[iconId]} width={ICON_SIZE} height={ICON_SIZE} />}
        <Text color={item.dot}>●</Text>
      </Box>
      <Box flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0}>
        <Box flexDirection="row" gap="xs">
          <Box flexDirection="row" flexGrow={1} flexShrink={1} minWidth={0} gap="xs">
            <Box flexShrink={NAME_SHRINK} minWidth={0}>
              {target?.kind === 'process'
                ? <Button key={`session-open-${index}`} label={item.name} {...TEXT_BUTTON} onPress={() => actions.openSession(target.argv)}><Text wrap="truncate-end">{item.name}</Text></Button>
                : <Text wrap="truncate-end" color={item.tone === 'error' ? 'error' : undefined} dimColor={item.tone === 'dim'}>{target?.kind === 'link' ? <Link href={target.href}>{item.name}</Link> : item.name}</Text>}
            </Box>
            {canShowNote(columns, item.name, item.tag, item.right) && <Box flexShrink={NOTE_SHRINK} minWidth={0}><Text size="footnote" dimColor wrap="truncate-end">{item.tag}</Text></Box>}
          </Box>
          {(item.badge || item.right || item.bar) && <Box flexDirection="row" alignItems="center" gap="xs" minWidth={0} flexShrink={item.rightShrink ? NOTE_SHRINK : 0}>
            {item.badge && renderBadge(item.badge)}
            {item.right && <Text size="footnote" color={item.rightTone ?? (item.tone === 'error' ? 'error' : undefined)} dimColor={item.rightTone === undefined && item.tone !== 'error'} wrap="truncate-end">{item.right}</Text>}
            {item.bar && (Svg ? <Svg source={quotaBarSvg(item.bar.percent, item.bar.tone)} alt={`${item.bar.window ?? windowLabel(null)}${item.bar.percent === null ? '剩餘量未知' : `剩餘 ${item.bar.percent}%`}`} width={BAR_WIDTH} height={BAR_HEIGHT} /> : <Text color={item.bar.tone}>{quotaBarText(item.bar.percent)}</Text>)}
          </Box>}
        </Box>
        {item.detail && renderSegments(item.detail, item.wrap === true)}
        {item.extra && renderSegments(item.extra, item.wrap === true)}
        {item.login && renderLogin(item.login)}
      </Box>
    </Box>
  }
  const renderSection = (id: SectionId, counts: { shown: number; total: number; active?: number } | null, content: unknown, trailing: unknown = null) => {
    const isClosed = isCollapsed(sectionState, id)
    const parts = sectionTitleParts(id, counts, isClosed)
    const toggleButton = <Button key={`toggle-${id}`} label={parts.name + parts.suffix} {...TEXT_BUTTON} onPress={() => void actions.toggle(id)}><Text size="footnote" weight="medium">{parts.name}<Text dimColor>{parts.suffix}</Text></Text></Button>
    return <Box key={`section-${id}`} flexDirection="column" gap="xs" paddingY="sm">
      {trailing === null ? toggleButton : <Box flexDirection="row" justifyContent="space-between" alignItems="center">{toggleButton}{trailing}</Box>}
      {!isClosed && <Box flexDirection="column" paddingLeft="xs">{content}</Box>}
    </Box>
  }
  const renderEmpty = (text: string) => <Text size="caption" dimColor>{text}</Text>
  const renderRows = (id: BoardListId, section: BoardSection, forcedMessage: string | null = null) => <>
    {(forcedMessage ?? section.errorMessage) && <Text size="caption" color="error">{forcedMessage ?? section.errorMessage}</Text>}
    {!section.errorMessage && !forcedMessage && section.rows.length === 0 && renderEmpty(EMPTY_TEXT[id] + (section.warning ? ' ' + section.warning : ''))}
    {!forcedMessage && section.rows.map((item, index) => renderRow(id, item, index))}
    {!forcedMessage && section.rows.length > 0 && section.warning && <Box paddingX="xs"><Text size="caption" dimColor>{section.warning}</Text></Box>}
    {!forcedMessage && section.note && <Box paddingX="xs"><Text size="caption" dimColor>{section.note}</Text></Box>}
  </>
  // 可點擊的分頁按鈕為一般色；停用的以 DISABLED_TEXT 與可點擊者區分，靜態頁碼維持 dimColor。
  const renderPageButton = (key: string, label: string, enabled: boolean, onPress: () => void) => enabled
    ? <Button key={key} label={label} {...TEXT_BUTTON} onPress={onPress}><Text size="caption">{label}</Text></Button>
    : <Text key={key} size="caption" color={DISABLED_TEXT}>{label}</Text>
  const renderEnded = (data: Board) => {
    const ended = data.ended
    if (ended.errorMessage) return <Text size="caption" color="error">{ended.errorMessage}</Text>
    if (ended.items.length === 0) return renderEmpty(EMPTY_TEXT.endedDispatch)
    const page = pageEnded(ended, view.filter, view.page)
    const tab = (key: string, label: string, active: boolean, filter: EndedFilter) => <Button key={key} label={label} {...TEXT_BUTTON} onPress={() => void actions.setDispatchView({ filter, page: 1 })}><Text size="caption" weight={active ? 'medium' : undefined} dimColor={!active}>{label}</Text></Button>
    return <>
      <Box flexDirection="row" gap="xs" paddingX="xs" paddingY="xs">
        {tab('ended-filter-all', `全部（${ended.totalRuns} 筆）`, view.filter === 'all', 'all')}
        {tab('ended-filter-abnormal', `僅失敗（${ended.abnormalRuns} 筆）`, view.filter === 'abnormal', 'abnormal')}
      </Box>
      {page.items.length === 0 && <Box paddingX="xs">{renderEmpty('沒有失敗的派工紀錄。')}</Box>}
      {page.items.map((item, index) => renderRow('endedDispatch', item.row, index))}
      {page.pageCount > 1 && <Box flexDirection="row" gap="xs" alignItems="center" paddingX="xs" paddingY="xs">
        {renderPageButton('ended-page-first', '第一頁', page.page > 1, () => void actions.setDispatchView({ page: 1 }))}
        {renderPageButton('ended-page-prev', '上一頁', page.page > 1, () => void actions.setDispatchView({ page: page.page - 1 }))}
        <Text size="caption" dimColor>{`第 ${page.page} / ${page.pageCount} 頁`}</Text>
        {renderPageButton('ended-page-next', '下一頁', page.page < page.pageCount, () => void actions.setDispatchView({ page: page.page + 1 }))}
        {renderPageButton('ended-page-last', '最末頁', page.page < page.pageCount, () => void actions.setDispatchView({ page: page.pageCount }))}
      </Box>}
      {ended.note && <Box paddingX="xs"><Text size="caption" dimColor>{ended.note}</Text></Box>}
    </>
  }
  const renderAttention = (item: BoardAttentionItem) => {
    const target = Svg && item.link ? sessionOpenTarget(SESSION_OPEN_MODE, item.link) : null
    return <Box key={`attention-${item.id}`} flexDirection="row" gap="xs">
      <Text color={item.tone}>●</Text>
      <Box flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0}>
        <Box flexDirection="row" gap="xs">
          <Box flexGrow={1} flexShrink={1} minWidth={0}><Text wrap="truncate-end">{item.title}</Text></Box>
          {renderNeutralBadge(item.badge)}
          {item.when && <Text size="footnote" dimColor wrap="truncate-end">{item.when}</Text>}
        </Box>
        <Text size="caption" dimColor>{item.detail}</Text>
        {target?.kind === 'process' && <Button key={`attention-open-${item.id}`} label="前往 Session" {...STANDARD_BUTTON} onPress={() => actions.openSession(target.argv)} />}
        {target?.kind === 'link' && <Text size="caption"><Link href={target.href}>前往 Session</Link></Text>}
        {item.login && renderLogin(item.login)}
      </Box>
    </Box>
  }
  const renderAttentionCard = (items: BoardAttentionItem[]) => {
    const worst: DotTone = items.some(item => item.tone === 'error') ? 'error' : 'warning'
    return <Box key="attention" flexDirection="column" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={TONE_BG[worst]}>
      <Box flexDirection="row" gap="xs" alignItems="center">
        {Svg && <Svg source={iconSvg('attention', worst)} alt={ICON_ALT.attention} width={ICON_SIZE} height={ICON_SIZE} />}
        <Text size="footnote" weight="medium" color={worst}>{`${ATTENTION_TITLE} ${items.length} 項`}</Text>
      </Box>
      {items.map(renderAttention)}
    </Box>
  }
  const renderKpi = (summary: BoardSummary) => {
    const { cells } = kpiText(summary)
    const showCaption = columns === undefined || !Number.isFinite(columns) || columns >= KPI_CAPTION_MIN_COLUMNS
    return <Box key="kpi" flexDirection="row" gap="xs">
      {cells.map(cell => <Box key={`kpi-${cell.label}`} flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0} paddingX="xs" paddingY="xs" backgroundColor={CURRENT_BG}>
        <Text size="footnote" dimColor wrap="truncate-end">{cell.label}</Text>
        <Text size="heading" color={cell.muted || cell.tone === null ? undefined : cell.tone} dimColor={cell.muted} wrap="truncate-end">{cell.value}</Text>
        {showCaption && <Text size="caption" dimColor>{cell.caption}</Text>}
      </Box>)}
    </Box>
  }
  const renderDivider = () => Svg && DIVIDER_MODE === 'svg' ? <Svg key="divider" source={DIVIDER_SVG} alt="分隔線" height={1} /> : <Text key="divider" dimColor wrap="truncate-end">{dividerText(columns)}</Text>
  // 預設展開的區塊之間的淡分隔線，只在桌面（有 Svg）渲染。
  const renderLightDivider = (key: string) => Svg && DIVIDER_MODE === 'svg' ? <Svg key={key} source={LIGHT_DIVIDER_SVG} alt="分隔線" height={1} /> : null
  const renderLoading = () => <Box key="loading" flexDirection="column" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={CURRENT_BG}>
    <Text weight="medium">正在取得工作總覽資料…</Text>
    {Svg ? <Svg source={quotaBarSvg(null, 'inactive')} alt="載入中" width={BAR_WIDTH} height={BAR_HEIGHT} /> : <Text dimColor>{quotaBarText(null)}</Text>}
    <Text size="caption" dimColor>正在掃描執行中的 Session、工作線、派工紀錄與執行者額度。</Text>
  </Box>
  const renderError = (data: Board) => <Box key="error" flexDirection="column" gap="xs" paddingX="xs" paddingY="xs" backgroundColor={TONE_BG.error}>
    <Box flexDirection="row" gap="xs" alignItems="center">
      {Svg && <Svg source={iconSvg('attention', 'error')} alt={ICON_ALT.attention} width={ICON_SIZE} height={ICON_SIZE} />}
      <Text weight="medium" color="error">無法取得工作總覽資料</Text>
    </Box>
    <Text size="caption" dimColor>狀態查詢未能完成，目前無法顯示工作線、派工與執行者額度。請按「重新整理」再試一次；若持續失敗，可複製診斷明細檢查本機腳本路徑與 PowerShell 7 環境。</Text>
    <Box flexDirection="row" gap="xs">
      <Button key="refresh" label={busy ? '重新查詢中…' : '重新整理'} {...PRIMARY_BUTTON} onPress={() => void actions.refresh()} />
      <Button key="copy-diagnostic" label="複製診斷明細" {...STANDARD_BUTTON} onPress={press => actions.copyDispatchDetail(JSON.stringify({ error: data.errorMessage }, null, 2), press.surface, '已複製診斷明細')} />
    </Box>
  </Box>
  const renderCleanupRow = (item: CleanupItem, index: number) => <Box key={`cleanup-${item.status}-${index}`} flexDirection="row" gap="xs" paddingX="xs">
    <Text color={item.status === 'needs-review' ? 'warning' : 'inactive'}>●</Text>
    <Box flexDirection="column" flexGrow={1} flexShrink={1} minWidth={0}>
      <Box flexDirection="row" justifyContent="space-between" gap="xs">
        <Text wrap="truncate-end">{cleanupItemName(item)}</Text>
        <Text size="footnote" dimColor>{formatBytes(item.sizeBytes)}</Text>
      </Box>
      <Text size="caption" dimColor>{cleanupItemDetail(item)}</Text>
    </Box>
  </Box>
  const renderCleanup = () => {
    if (cleanupView.phase === 'idle') return null
    const plan = cleanupView.plan
    const groups = plan ? groupCleanupItems(plan.items) : null
    const summary = plan?.totals
    const closable = plan ? closableCleanupLines(plan.items, pendingClosed) : { shown: [], hidden: 0 }
    return <Box flexDirection="column" paddingY="xs">
      <Text size="footnote" weight="medium" dimColor>清理</Text>
      {cleanupView.phase === 'listing' && <Text size="caption" dimColor>正在列出清理清單…</Text>}
      {cleanupView.phase === 'deleting' && <Text size="caption" dimColor>正在清理…</Text>}
      {cleanupView.phase === 'listed' && plan && summary && groups && <Box flexDirection="column" paddingLeft="xs">
        <Text>可清理 {summary.cleanableCount} 項（{formatBytes(summary.cleanableBytes)}）· 待確認 {summary.needsReviewCount} 項 · 保留 {summary.protectedCount} 項</Text>
        {summary.cleanableCount === 0 && <Text size="caption" dimColor>沒有可清理項目</Text>}
        {groups.cleanable.map(renderCleanupRow)}
        {groups.cleanableHidden > 0 && <Text size="caption" dimColor>另 {groups.cleanableHidden} 項未顯示</Text>}
        {groups.review.map(renderCleanupRow)}
        {groups.reviewHidden > 0 && <Text size="caption" dimColor>另 {groups.reviewHidden} 項待確認未顯示</Text>}
        {groups.protected.length > 0 && <Text size="caption" dimColor>保留 {summary.protectedCount} 項：{groups.protected.map(item => `${item.reason} ${item.count} 項`).join('、')}</Text>}
        {plan.warnings.map((warning, index) => <Text key={`cleanup-warning-${index}`} color="warning">{warning}</Text>)}
        {(pendingClosed.length > 0 || closable.shown.length > 0) && <Box flexDirection="column" paddingY="xs">
          <Text size="footnote" weight="medium" dimColor>手動指定已結案的線（僅影響這次清理）</Text>
          {pendingClosed.map(slug => <Box key={`cleanup-closed-${slug}`} flexDirection="row" gap="xs">
            <Text wrap="truncate-end">{slug}</Text>
            <Button key={`cleanup-unmark-${slug}`} label="取消指定" {...STANDARD_BUTTON} onPress={() => actions.toggleClosedLineSelection(slug)} />
          </Box>)}
          {closedChanged && <Text color="warning">指定已變更，需重新列出後才能確認刪除</Text>}
          {closable.shown.map(line => <Box key={`cleanup-closable-${line.slug}`} flexDirection="row" gap="xs">
            <Text wrap="truncate-end">{line.slug}</Text>
            <Text size="caption" dimColor wrap="truncate-end">{line.reason}</Text>
            <Button key={`cleanup-mark-${line.slug}`} label="指定已結案" {...STANDARD_BUTTON} onPress={() => actions.toggleClosedLineSelection(line.slug)} />
          </Box>)}
          {closable.hidden > 0 && <Text size="caption" dimColor>另 {closable.hidden} 條線未顯示</Text>}
        </Box>}
        <Box flexDirection="row" gap="xs">
          {summary.cleanableCount > 0 && !closedChanged && <Button key="cleanup-confirm" label={`確認刪除 ${summary.cleanableCount} 項（${formatBytes(summary.cleanableBytes)}）`} {...PRIMARY_BUTTON} onPress={() => actions.runCleanup(true)} />}
          {closedChanged && <Button key="cleanup-relist" label="重新列出" {...STANDARD_BUTTON} onPress={() => actions.runCleanup(false)} />}
          <Button key="cleanup-cancel" label="取消" {...STANDARD_BUTTON} onPress={() => actions.closeCleanup()} />
        </Box>
      </Box>}
      {cleanupView.phase === 'done' && plan?.result && <Box flexDirection="column" paddingLeft="xs">
        <Text>已刪除 {plan.result.deleted.length} 項，釋出 {formatBytes(plan.result.freedBytes)}；失敗 {plan.result.failed.length} 項</Text>
        <Button key="cleanup-close" label="關閉" {...STANDARD_BUTTON} onPress={() => actions.closeCleanup()} />
      </Box>}
      {cleanupView.phase === 'error' && <Box flexDirection="column" paddingLeft="xs">
        <Text color="error">{cleanupView.message}</Text>
        <Box flexDirection="row" gap="xs">
          {cleanupView.message === '清單已變更，請重新列出' && <Button key="cleanup-retry" label="重新列出" {...STANDARD_BUTTON} onPress={() => actions.runCleanup(false)} />}
          <Button key="cleanup-close" label="關閉" {...STANDARD_BUTTON} onPress={() => actions.closeCleanup()} />
        </Box>
      </Box>}
    </Box>
  }
  const body = () => {
    if (board === null) return renderLoading()
    if (board.errorMessage) return <>
      {renderError(board)}
      {renderSection('running', null, renderRows('running', board.sections.running, SCOPE_UNKNOWN_TEXT))}
    </>
    const sections = board.sections
    const counts = (section: BoardSection) => section.errorMessage ? null : { shown: section.rows.length, total: section.total, active: section.active }
    return <>
      {renderKpi(board.summary)}
      {board.attention.length > 0 && renderAttentionCard(board.attention)}
      {renderSection('executors', counts(sections.executors), renderRows('executors', sections.executors), <Button key="open-quota" label="查看額度 ›" {...TEXT_BUTTON} onPress={() => void actions.setView('quota')}><Text size="caption">查看額度 ›</Text></Button>)}
      {renderLightDivider('divider-executors')}
      {renderSection('running', counts(sections.running), renderRows('running', sections.running))}
      {renderLightDivider('divider-running')}
      {renderSection('lines', counts(sections.lines), renderRows('lines', sections.lines))}
      {sections.stalledLines.rows.length > 0 && renderLightDivider('divider-lines')}
      {sections.stalledLines.rows.length > 0 && renderSection('stalledLines', counts(sections.stalledLines), renderRows('stalledLines', sections.stalledLines))}
      {renderDivider()}
      {renderNav(board)}
    </>
  }
  const subviewCount = (id: SubviewId, data: Board): number | null => {
    if (id === 'dispatchHistory') return data.ended.errorMessage ? null : data.ended.totalRuns
    const section = id === 'quota' ? data.sections.quotaAccounts : data.sections[id]
    return section.errorMessage ? null : section.total
  }
  // 事後查閱用的子畫面入口，依序列出並附筆數。
  const renderNav = (data: Board) => SUBVIEW_NAV_IDS.map(id => {
    const iconId = SUBVIEW_ICONS[id]
    const suffix = subviewCountSuffix(id, subviewCount(id, data))
    return <Box key={`nav-${id}`} flexDirection="row" gap="xs" paddingX="xs">
      {Svg && <Svg source={iconSvg(iconId)} alt={ICON_ALT[iconId]} width={ICON_SIZE} height={ICON_SIZE} />}
      <Button key={`open-${id}`} label={SUBVIEW_TITLES[id] + suffix} {...TEXT_BUTTON} onPress={() => void actions.setView(id)}><Text size="footnote">{SUBVIEW_TITLES[id]}<Text dimColor>{suffix}</Text></Text></Button>
    </Box>
  })
  const renderSubview = (id: SubviewId) => {
    const count = board === null ? null : subviewCount(id, board)
    const content = (data: Board) => id === 'quota' ? renderRows('quotaAccounts', data.sections.quotaAccounts)
      : id === 'dispatchHistory' ? renderEnded(data)
      : renderRows(id, data.sections[id])
    return <>
      <Box key="subview-top" flexDirection="row" justifyContent="space-between" alignItems="center" gap="xs">
        <Button key="back-overview" label="← 返回總覽" {...STANDARD_BUTTON} onPress={() => void actions.setView('overview')} />
        {id === 'quota' && <Button key="quota-requery" label={quotaStatus.isQuerying ? '查詢中…' : '重新查詢'} {...PRIMARY_BUTTON} onPress={() => { if (!quotaStatus.isQuerying) void actions.refresh(undefined, false, false, 'force') }} />}
      </Box>
      <Box key="subview-title" flexDirection="column" paddingX="xs">
        <Text size="footnote" weight="medium">{SUBVIEW_TITLES[id]}{count === null ? null : <Text dimColor>{` ${count} ${SUBVIEW_UNITS[id]}`}</Text>}</Text>
        {id === 'quota' && <Text size="caption" dimColor>{quotaUpdatedText(quotaStatus.at, new Date())}</Text>}
        {id === 'quota' && quotaStatus.isQuerying && <Text size="caption" dimColor>正在查詢各帳號額度，完成後自動更新畫面。</Text>}
      </Box>
      {board === null ? renderLoading() : <Box key="subview-content" flexDirection="column" paddingLeft="xs">{content(board)}</Box>}
    </>
  }
  if (pane.id !== 'overview') return <Box flexDirection="column" gap="sm">{renderSubview(pane.id)}</Box>
  // 頁尾：最後更新與三顆一般層級按鈕；窄版時按鈕移到第二列。
  const renderFooter = () => {
    const stacked = columns !== undefined && Number.isFinite(columns) && columns < FOOTER_STACK_BELOW_COLUMNS
    const updatedText = <Text size="caption" dimColor>最後更新 {updated ? new Date(updated).toLocaleTimeString('zh-TW', { hour12: false }) : '-'}{busy ? ' 更新中…' : ''}</Text>
    const buttons = <Box flexDirection="row" gap="xs">
      {board !== null && board.errorMessage === null && board.dispatchDetail !== null && <Button key="copy-dispatch" label="複製派工診斷" {...STANDARD_BUTTON} onPress={press => actions.copyDispatchDetail(board.dispatchDetail, press.surface)} />}
      {cleanupView.phase === 'idle' && (canCleanup
        ? <Button key="cleanup-open" label="清理…" {...STANDARD_BUTTON} onPress={() => actions.runCleanup(false, true)} />
        : <Text size="caption" color={DISABLED_TEXT}>清理…</Text>)}
      {!(board !== null && board.errorMessage) && <Button key="refresh" label={busy ? '更新中…' : '重新整理'} {...STANDARD_BUTTON} onPress={() => void actions.refresh(undefined, false, false, 'skip')} />}
    </Box>
    return stacked
      ? <Box flexDirection="column" gap="xs" paddingTop="xs">{updatedText}{buttons}</Box>
      : <Box flexDirection="row" justifyContent="space-between" paddingTop="xs">{updatedText}{buttons}</Box>
  }
  return (
    <Box flexDirection="column" gap="sm">
      <Box flexDirection="row" justifyContent="space-between" alignItems="center" gap="xs">
        <Box flexGrow={1} flexShrink={1} minWidth={0}>{board?.currentLabel && <Text size="footnote" dimColor wrap="truncate-end">{board.currentLabel}</Text>}</Box>
      </Box>
      {body()}
      {renderCleanup()}
      {renderFooter()}
      {cleanupView.phase === 'idle' && !canCleanup && <Text size="caption" dimColor>尚未取得掃描範圍，暫不可清理</Text>}
    </Box>
  )
}
