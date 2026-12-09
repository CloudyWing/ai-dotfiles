import { expect, test } from 'claude-code/testing'
import { PRIMARY_BUTTON, STANDARD_BUTTON, TEXT_BUTTON, buttonTier } from '../hooks/board/buttons'

test('subviews-9 buttonTier recognises the three tiers and rejects mixed props', () => {
  expect(buttonTier({ variant: 'primary' })).toBe('primary')
  expect(buttonTier({})).toBe('standard')
  expect(buttonTier({ plain: true })).toBe('text')
  expect(buttonTier({ plain: true, dimColor: true })).toBe(null)
  expect(buttonTier({ variant: 'primary', plain: true })).toBe(null)
  expect(buttonTier({ dimColor: true })).toBe(null)
  expect(buttonTier({ variant: 'secondary' })).toBe(null)
  expect(buttonTier({ plain: false })).toBe(null)
  expect([PRIMARY_BUTTON, STANDARD_BUTTON, TEXT_BUTTON].map(props => buttonTier(props))).toEqual(['primary', 'standard', 'text'])
})
