// 面板按鈕的三個層級。同層級的按鈕以展開語法套用同一組 props。
// 主要：該畫面最重要的動作。
export const PRIMARY_BUTTON = { variant: 'primary' } as const
// 一般：頁尾、返回與清理流程的動作。
export const STANDARD_BUTTON = {} as const
// 輕量文字：區塊標題、導覽與篩選；必須帶子 Text 決定字級與灰階。
export const TEXT_BUTTON = { plain: true } as const

export type ButtonTier = 'primary' | 'standard' | 'text'

// 由按鈕 props 判定層級；混用 variant、plain、dimColor 的組合不屬任何層級，回傳 null。
export function buttonTier(props: { variant?: unknown; plain?: unknown; dimColor?: unknown }): ButtonTier | null {
  const hasVariant = props.variant !== undefined
  const hasPlain = props.plain !== undefined
  if (props.dimColor !== undefined) return null
  if (hasVariant) return props.variant === 'primary' && !hasPlain ? 'primary' : null
  if (hasPlain) return props.plain === true ? 'text' : null
  return 'standard'
}
