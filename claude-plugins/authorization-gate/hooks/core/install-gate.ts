// 安裝類判定。同意清單內的項目與依鎖定檔的還原放行，其他新增、移除與更新跳出確認框。
import type { GateInput, GateIo, Verdict } from './io'
import { PASS, mergeVerdicts } from './io'
import { isTrustedScript, scriptCall } from './push-gate'
import { commandName, isAbsolutePath, resolvePath } from './shell-segments'
import type { Arg, Segment } from './shell-segments'

export const REGISTER_NAME = 'Register-InstallApproval.ps1'
const STANDARD_REGISTER = `pwsh -NoProfile -File ~/.ai-agents/scripts/${REGISTER_NAME} -Items '工具|名稱|版本|來源;...' -Line <slug>`
const TOOLS = new Set(['npm', 'nuget', 'dotnet-tool', 'dotnet-template', 'dotnet-workload', 'pip', 'winget', 'choco', 'scoop', 'psgallery', 'playwright'])
const DEFAULT_SOURCE = 'default'
const REMOVE = 'remove'
const LINE_LESS_LIFETIME_MS = 24 * 60 * 60 * 1000
const GIT_TIMEOUT_MS = 10_000

// 命令無法完整解析時，原文含這些寫法就跳框。
const INSTALL_TEXT = /\b(npm|pnpm|yarn)(\.cmd)?\s+(i|install|add|remove|rm|uninstall|update|upgrade|up|dlx|dedupe|prune|self-update)\b|\bnpx\b|\bpip3?\s+(install|uninstall)\b|\bpip-sync\b|\b(winget|choco|scoop)\s+(install|add|uninstall|remove|upgrade|update|repair|import|configure)\b|\b(Install|Uninstall|Update)-(Module|PSResource|Script|Package)\b|\bdotnet(\.exe)?\s+(add|remove|tool|new|workload|package)\b|\bplaywright(\.ps1)?\s+(install|install-deps|uninstall)\b|\buv\s+(add|remove|pip|tool|self|lock)\b|\bpipx\s+(install|uninstall|upgrade|reinstall|inject|uninject)(-all)?\b|\b(npm|pnpm|yarn)(\.cmd)?\s+(create|init\s+[^-\s]|audit\s+(fix|--fix))/iu

interface Item {
  tool: string
  name: string
  /** 沒有寫明或是範圍時為 undefined。 */
  version: string | undefined
  source: string
  isVariable: boolean
}

interface Finding {
  items: Item[]
  /** 不論清單內容都要跳框的原因。 */
  notes: string[]
}

const NOTHING: Finding = { items: [], notes: [] }
// 套件管理器自身的說明與版本查詢。winget 的 -h 是 --silent，不能當成說明。
const QUERY_FLAGS = ['--help', '-h', '-?', '/?', '--version']
const WINGET_QUERY_FLAGS = ['--help', '-?', '/?', '--version']
const PSGALLERY_QUERY_FLAGS = ['-?', '/?']

/** 引數中有說明或版本查詢。帶值選項的值不算，-- 之後的引數不算。 */
function isQuery(args: readonly Arg[], flags: readonly string[] = QUERY_FLAGS, valueOptions: readonly string[] = []): boolean {
  for (let index = 0; index < args.length; index++) {
    const text = args[index]?.text ?? ''
    if (text === '--') return false
    // --version 在部分命令帶值，後面沒有值時才是查詢。
    if (valueOptions.includes(text) && index + 1 < args.length) index++
    else if (flags.includes(text)) return true
  }
  return false
}

// 與 Invoke-GatedPush.ps1 的 Hide-UrlCredential 同一條規則。密碼可含引號與未編碼的 @。
const hideCredential = (text: string): string => text
  .replace(/(?<=[A-Za-z][A-Za-z0-9+.-]*:\/\/)[^/\s?#]*@/gu, '')
  .replace(/(?<=[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\s?#]*)\?[^\s#、，]*/gu, '?…')

const hasCredential = (text: string): boolean => hideCredential(text) !== text
const ask = (text: string): Verdict => ({ kind: 'ask', text })
const deny = (text: string): Verdict => ({ kind: 'deny', text })
const note = (text: string): Finding => ({ items: [], notes: [text] })

interface Parsed {
  positionals: Arg[]
  options: Map<string, Arg[]>
  flags: Set<string>
}

/** 依會吃掉下一個引數的選項清單，把引數分成位置引數、帶值選項與旗標。 */
function parseArgs(args: readonly Arg[], valueOptions: readonly string[], isPowerShell = false): Parsed {
  const parsed: Parsed = { positionals: [], options: new Map(), flags: new Set() }
  for (let index = 0; index < args.length; index++) {
    const arg = args[index] as Arg
    if (arg.text === '--') {
      parsed.positionals.push(...args.slice(index + 1))
      break
    }
    if (!arg.text.startsWith('-') || arg.text === '-') {
      parsed.positionals.push(arg)
      continue
    }
    const separator = arg.text.search(isPowerShell ? /:/u : /=/u)
    const raw = separator < 0 ? arg.text : arg.text.slice(0, separator)
    const option = isPowerShell ? raw.toLowerCase() : raw
    const known = isPowerShell ? valueOptions.find(name => option.length > 1 && name.startsWith(option)) : valueOptions.find(name => name === option)
    if (known === undefined) {
      parsed.flags.add(option)
      continue
    }
    const value = separator >= 0 ? { text: arg.text.slice(separator + 1), hasVariable: arg.hasVariable } : args[++index]
    if (value === undefined) continue
    const values = parsed.options.get(known)
    if (values === undefined) parsed.options.set(known, [value])
    else values.push(value)
  }
  return parsed
}

function option(parsed: Parsed, ...names: string[]): Arg | undefined {
  for (const name of names) {
    const value = parsed.options.get(name)?.[0]
    if (value !== undefined) return value
  }
  return undefined
}

function allOptions(parsed: Parsed, names: readonly string[]): Arg[] {
  return names.flatMap(name => parsed.options.get(name) ?? [])
}

/** 清單的每個項目只記一個來源，指定兩個以上時無法逐項核對。 */
function sourceNotes(parsed: Parsed, names: readonly string[]): string[] {
  const sources = allOptions(parsed, names)
  return sources.length < 2 ? [] : [`指定了兩個以上的套件來源：${sources.map(source => source.text).join('、')}`]
}

function exactVersion(text: string | undefined, minimumParts = 1): string | undefined {
  if (text === undefined) return undefined
  const match = /^(\d+(?:\.\d+){0,3})(?:\.?(?:a|b|rc|post|dev)\d+)?(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$/u.exec(text)
  return match !== null && (match[1] as string).split('.').length >= minimumParts ? text : undefined
}

function makeItem(tool: string, name: Arg, version: string | undefined, source: Arg | undefined, extraVariable = false): Item {
  return {
    tool,
    name: name.text,
    version,
    source: source?.text ?? DEFAULT_SOURCE,
    isVariable: extraVariable || name.hasVariable || source?.hasVariable === true
  }
}

/** 把 名稱@版本 這類規格拆開。開頭的 @ 是 npm 的 scope。 */
function splitSpec(spec: Arg, separator: RegExp): { name: Arg; version: string | undefined } {
  const match = separator.exec(spec.text.slice(1))
  // 網址中的 @ 是帳號部分，拆開會讓帳號密碼避過遮蔽。
  if (match === null || spec.text.slice(0, match.index + 1).includes('://')) return { name: spec, version: undefined }
  const at = match.index + 1
  return { name: { text: spec.text.slice(0, at), hasVariable: spec.hasVariable }, version: spec.text.slice(at + match[0].length) }
}

function packages(tool: string, specs: readonly Arg[], source: Arg | undefined, isRemove: boolean, minimumParts = 1, separator = /@/u): Item[] {
  return specs.map(spec => {
    const { name, version } = splitSpec(spec, separator)
    return makeItem(tool, name, isRemove ? REMOVE : exactVersion(version, minimumParts), source, spec.hasVariable)
  })
}

/** 還原命令另外指定來源時，只有字面的本機路徑放行。 */
function restoreSource(parsed: Parsed, names: readonly string[]): Finding {
  const remote = allOptions(parsed, names).filter(source =>
    source.hasVariable || /:\/\//u.test(source.text) || !(isAbsolutePath(source.text) || source.text.startsWith('.')))
  return remote.length === 0 ? NOTHING : note(`還原套件時另外指定了來源：${remote.map(source => source.text).join('、')}`)
}

const LOCK_HINT = '沒有指定套件名稱的安裝可能改寫鎖定檔，建議改用鎖定檔還原（npm ci、pnpm install --frozen-lockfile、yarn install --immutable）。'

// 各工具會吃掉下一個引數的選項不同，例如 -w 在 npm 帶值，在 pnpm 是旗標。
const NODE_VALUE_OPTIONS: Record<string, readonly string[]> = {
  npm: ['--registry', '--prefix', '--workspace', '-w', '-C', '--tag', '--loglevel', '--cache'],
  pnpm: ['--registry', '--filter', '-F', '--dir', '-C', '--tag', '--loglevel', '--store-dir', '--reporter'],
  yarn: ['--registry', '--cwd', '--tag', '--cache-folder', '--modules-folder']
}

interface Runner {
  name: Arg
  rest: Arg[]
  isNoInstall: boolean
  isPackage: boolean
}

/** npx 與各套件管理工具的 exec：第一個不是選項的引數是要執行的名稱。 */
function runner(args: readonly Arg[]): Runner | undefined {
  let isNoInstall = false
  let isPackage = false
  for (let index = 0; index < args.length; index++) {
    const arg = args[index] as Arg
    if (arg.text === '--no-install' || arg.text === '--no') isNoInstall = true
    else if (arg.text === '-p' || arg.text === '--package' || arg.text.startsWith('--package=')) {
      isPackage = true
      if (!arg.text.includes('=')) index++
    } else if (!arg.text.startsWith('-')) return { name: arg, rest: args.slice(index + 1), isNoInstall, isPackage }
  }
  return undefined
}

/** 從各目錄逐層往上找，任一層符合即為真。 */
async function someAncestor(directories: readonly (string | undefined)[], isMatch: (directory: string) => Promise<boolean>): Promise<boolean> {
  for (const start of directories) {
    let directory = start
    while (directory !== undefined && directory !== '') {
      // 查詢失敗視為沒有找到，結果是跳框。
      if (await isMatch(directory.replace(/[\\/]+$/u, '')).catch(() => false)) return true
      const parent = directory.replace(/[\\/]+[^\\/]*[\\/]*$/u, '')
      if (parent === directory) break
      directory = parent
    }
  }
  return false
}

async function isLocalBinary(io: GateIo, name: string, directories: readonly (string | undefined)[]): Promise<boolean> {
  // scoped 套件的執行檔名稱與套件名稱不同，改看套件本身是否已安裝。
  const scoped = /^(@[A-Za-z0-9._-]+)\/([A-Za-z0-9._-]+)$/u.exec(name)
  if (scoped !== null) {
    return someAncestor(directories, async directory => io.exists(`${directory}\\node_modules\\${scoped[1]}\\${scoped[2]}\\package.json`))
  }
  if (!/^[A-Za-z0-9._-]+$/u.test(name)) return false
  return someAncestor(directories, async directory => {
    const binary = `${directory}\\node_modules\\.bin\\${name}`
    return await io.exists(binary) || io.exists(`${binary}.cmd`)
  })
}

/** yarn <名稱> 優先執行 package.json 的 scripts，不下載套件。 */
async function isPackageScript(io: GateIo, name: string, directories: readonly (string | undefined)[]): Promise<boolean> {
  return someAncestor(directories, async directory => {
    const path = `${directory}\\package.json`
    if (!await io.exists(path)) return false
    try {
      const { scripts } = JSON.parse((await io.readText(path)).replace(/^\uFEFF/u, '')) as { scripts?: object }
      return Object.hasOwn(scripts ?? {}, name)
    } catch {
      return false
    }
  })
}

const PLAYWRIGHT_CHANGES = new Set(['install', 'install-deps', 'uninstall'])

/** args 是 playwright 之後的引數。 */
function judgePlaywright(args: readonly Arg[], version: string | undefined): Finding {
  const [verb, ...rest] = args
  if (verb === undefined || !PLAYWRIGHT_CHANGES.has(verb.text) || isQuery(rest)) return NOTHING
  if (verb.text === 'install') return playwrightInstall(rest, version)
  return note(verb.text === 'uninstall' ? 'playwright uninstall 會移除已下載的瀏覽器。' : 'playwright install-deps 會安裝系統套件。')
}

function playwrightInstall(args: readonly Arg[], version: string | undefined): Finding {
  const { positionals } = parseArgs(args, [])
  const browsers = positionals.length > 0 ? positionals : [{ text: '全部瀏覽器', hasVariable: false }]
  return { items: browsers.map(browser => makeItem('playwright', browser, exactVersion(version), undefined)), notes: [] }
}

async function judgeRunner(io: GateIo, args: readonly Arg[], segment: Segment, root: string): Promise<Finding> {
  const call = runner(args)
  if (call === undefined) return NOTHING
  const { name, version } = splitSpec(call.name, /@/u)
  // 本機已安裝時同樣要問，因此放在本機執行檔放行之前。
  if (name.text === 'playwright') {
    const finding = judgePlaywright(call.rest, version)
    if (finding !== NOTHING) return finding
  }
  if (call.isNoInstall) return NOTHING
  if (!call.isPackage && !call.name.hasVariable && await isLocalBinary(io, call.name.text, [segment.cwd, root])) return NOTHING
  return note(`執行 ${call.name.text} 可能會從網路下載套件，本機的 node_modules/.bin 沒有這個檔案。`)
}

const YARN_BUILTINS = new Set(['run', 'test', 'config', 'cache', 'why', 'list', 'info', 'outdated', 'audit', 'version', 'versions', 'help', 'bin', 'init', 'link', 'unlink', 'pack', 'publish', 'login', 'logout', 'workspace', 'workspaces', 'licenses', 'owner', 'tag', 'team', 'check', 'node', 'plugin', 'set', 'policies', 'npm', 'constraints', 'patch', 'patch-commit', 'rebuild', 'stage', 'search', 'autoclean', 'generate-lock-entry', 'import'])

const NODE_CHANGE_VERBS = new Set(['install', 'i', 'add', 'in', 'isntall', 'uninstall', 'remove', 'rm', 'un', 'r', 'unlink', 'update', 'upgrade', 'up', 'upgrade-interactive', 'dedupe'])

async function judgeNode(io: GateIo, segment: Segment, root: string, isWorkspace = false): Promise<Finding> {
  const manager = segment.name.replace(/\.ps1$/u, '')
  const args = segment.args.slice(1)
  if (manager === 'npx') return judgeRunner(io, args, segment, root)
  const parsed = parseArgs(args, NODE_VALUE_OPTIONS[manager] ?? [])
  let [verb, ...specs] = parsed.positionals
  const source = option(parsed, '--registry')
  const notes = sourceNotes(parsed, ['--registry'])
  if (manager === 'yarn' && verb?.text === 'global') [verb, ...specs] = specs
  if (verb === undefined) {
    const isVersionQuery = ['-v', ...QUERY_FLAGS].some(flag => parsed.flags.has(flag))
    if (manager !== 'yarn' || isVersionQuery) return NOTHING
    return parsed.flags.has('--immutable') || parsed.flags.has('--frozen-lockfile') ? restoreSource(parsed, ['--registry']) : note(LOCK_HINT)
  }
  const command = verb.text
  // 交給下載或執行對象的引數不是套件管理器自己的查詢。
  const passesThrough = ['exec', 'x', 'dlx', 'create', 'init', 'innit'].includes(command)
  let own = args
  if (passesThrough) {
    let end = args.indexOf(verb) + 1
    while (args[end]?.text.startsWith('-') === true && args[end]?.text !== '--') end++
    own = args.slice(0, end)
  } else if (manager === 'yarn' && (command === 'workspace' || (!YARN_BUILTINS.has(command) && !NODE_CHANGE_VERBS.has(command)))) {
    own = args.slice(0, args.indexOf(verb))
  }
  if (isQuery(own, QUERY_FLAGS, NODE_VALUE_OPTIONS[manager])) return NOTHING
  // pnpm 與 yarn 可以省略 exec 直接執行本機的 playwright。
  if (manager !== 'npm' && command === 'playwright' && PLAYWRIGHT_CHANGES.has(specs[0]?.text ?? '')) {
    const finding = await judgeRunner(io, [verb, ...args.slice(args.indexOf(verb) + 1)], segment, root)
    if (finding !== NOTHING) return finding
  }
  const isBulk = command === 'dedupe' || (manager !== 'yarn' && (command === 'ddp' || command === 'prune' || command === 'self-update'))
  // 只檢查不改動的旗標各套件管理器不同。
  const checkFlag = manager === 'npm' ? '--dry-run' : '--check'
  if (isBulk) return args.some(arg => arg.text === checkFlag) ? NOTHING : note(`${manager} ${command} 會一次改裝多個套件。`)
  if (command === 'exec' || command === 'x' || command === 'dlx') {
    const after = args.slice(args.indexOf(verb) + 1)
    if (command === 'dlx') return note(`${manager} dlx 會從網路下載套件後執行：${specs[0]?.text ?? ''}`)
    return judgeRunner(io, after, segment, root)
  }
  if (manager === 'npm' && command === 'ci') return restoreSource(parsed, ['--registry'])
  if (manager === 'yarn' && command === 'workspace') {
    const [name, next] = specs
    if (name === undefined || next === undefined) return NOTHING
    const inner = { ...segment, args: [segment.args[0] as Arg, ...args.slice(args.indexOf(name) + 1)] }
    return judgeNode(io, inner, root, true)
  }
  // create 與 init <名稱> 會下載範本套件後執行。
  const isCreate = command === 'create' || ((command === 'init' || command === 'innit') && manager !== 'yarn')
  if (isCreate && specs.length > 0) return note(`${manager} ${command} ${specs[0]?.text} 會下載範本套件後執行。`)
  if (command === 'audit' && (parsed.flags.has('--fix') || specs[0]?.text === 'fix')) return note(`${manager} audit fix 會改裝相依性套件。`)
  const isInstall = ['install', 'i', 'add', 'in', 'isntall'].includes(command)
  if (isInstall && specs.length === 0) {
    if (manager !== 'npm' && (parsed.flags.has('--frozen-lockfile') || (manager === 'yarn' && parsed.flags.has('--immutable')))) return restoreSource(parsed, ['--registry'])
    return note(LOCK_HINT)
  }
  if (isInstall) return { items: packages('npm', specs, source, false, 3), notes }
  if (['uninstall', 'remove', 'rm', 'un', 'r', 'unlink'].includes(command) && !(manager === 'yarn' && command === 'unlink')) {
    return { items: packages('npm', specs, source, true), notes: [] }
  }
  if (['update', 'upgrade', 'up', 'upgrade-interactive'].includes(command)) {
    return specs.length === 0 ? note('更新全部相依性套件。') : { items: packages('npm', specs, source, false, 3), notes }
  }
  // 工作區內的其他名稱是該工作區的 script，它的 package.json 位置無從得知。
  if (manager === 'yarn' && !isWorkspace && !YARN_BUILTINS.has(command)) {
    if (!verb.hasVariable && await isPackageScript(io, command, [segment.cwd, root])) return NOTHING
    return judgeRunner(io, [verb, ...specs], segment, root)
  }
  return NOTHING
}

const DOTNET_VALUE_OPTIONS = ['--version', '-v', '--source', '-s', '--add-source', '--framework', '-f', '--package-directory', '--tool-path', '--configfile', '--verbosity', '--project', '--settings', '--configuration', '-c', '--output', '-o', '--runtime', '-r', '--arch', '-a', '--tool-manifest']

function judgeDotnet(segment: Segment): Finding {
  const args = segment.args.slice(1)
  if (args[0]?.text === 'playwright') return judgePlaywright(args.slice(1), undefined)
  if (isQuery(args, QUERY_FLAGS, DOTNET_VALUE_OPTIONS)) return NOTHING
  const parsed = parseArgs(args, DOTNET_VALUE_OPTIONS)
  const [verb, second, ...rest] = parsed.positionals
  const source = option(parsed, '--source', '-s', '--add-source')
  const notes = sourceNotes(parsed, ['--source', '-s', '--add-source'])
  const version = exactVersion(option(parsed, '--version', '-v')?.text)
  const nuget = (specs: readonly Arg[], isRemove: boolean): Finding => ({
    items: specs.map(spec => {
      const split = splitSpec(spec, /@/u)
      return makeItem('nuget', split.name, isRemove ? REMOVE : exactVersion(split.version) ?? version, source, spec.hasVariable)
    }),
    notes
  })
  switch (verb?.text) {
    case 'restore':
    case 'build':
      return restoreSource(parsed, ['--source', '-s'])
    case 'test':
      return restoreSource(parsed, ['--source'])
    case 'add':
    case 'remove': {
      // dotnet add [專案] package <名稱> 的專案路徑可有可無。
      const at = parsed.positionals.findIndex(arg => arg.text === 'package')
      return at < 0 ? NOTHING : nuget(parsed.positionals.slice(at + 1), verb.text === 'remove')
    }
    case 'package':
      if (second?.text === 'add') return nuget(rest, false)
      if (second?.text === 'remove') return nuget(rest, true)
      if (second?.text === 'update') return rest.length === 0 ? note('更新全部 NuGet 套件。') : nuget(rest, false)
      return NOTHING
    case 'tool':
      if (second?.text === 'restore') return restoreSource(parsed, ['--add-source', '--source'])
      if (second === undefined || !['install', 'update', 'uninstall'].includes(second.text)) return NOTHING
      if (rest.length === 0) return note('安裝或更新全部 dotnet 工具。')
      return {
        items: rest.map(spec => {
          const split = splitSpec(spec, /@/u)
          return makeItem('dotnet-tool', split.name, second.text === 'uninstall' ? REMOVE : exactVersion(split.version) ?? version, source, spec.hasVariable)
        }),
        notes
      }
    case 'new': {
      const action = second?.text.replace(/^-+/u, '')
      if (action === 'update' || parsed.flags.has('--update-apply')) return note('更新全部 dotnet 範本。')
      if (action !== 'install' && action !== 'uninstall') {
        if (parsed.flags.has('--install') || parsed.flags.has('-i')) return { items: packages('dotnet-template', parsed.positionals.slice(1), source, false, 1, /::|@/u), notes }
        if (parsed.flags.has('--uninstall') || parsed.flags.has('-u')) return { items: packages('dotnet-template', parsed.positionals.slice(1), source, true, 1, /::|@/u), notes: [] }
        return NOTHING
      }
      return { items: packages('dotnet-template', rest, source, action === 'uninstall', 1, /::|@/u), notes }
    }
    case 'workload':
      if (second?.text === 'restore' || second?.text === 'update') return note(`dotnet workload ${second.text} 會下載或更新工作負載。`)
      if (second === undefined || !['install', 'uninstall', 'repair'].includes(second.text)) return NOTHING
      if (rest.length === 0) return note(`dotnet workload ${second.text} 沒有列出個別工作負載。`)
      return { items: rest.map(name => makeItem('dotnet-workload', name, second.text === 'uninstall' ? REMOVE : version, source)), notes }
    default:
      return NOTHING
  }
}

const PIP_VALUE_OPTIONS = ['-r', '--requirement', '-c', '--constraint', '-e', '--editable', '-i', '--index-url', '--extra-index-url', '-f', '--find-links', '-t', '--target', '--python', '--prefix', '--root', '--proxy', '--timeout']

function judgePip(args: readonly Arg[]): Finding {
  if (isQuery(args, [...QUERY_FLAGS, '-V'], PIP_VALUE_OPTIONS)) return NOTHING
  const parsed = parseArgs(args, PIP_VALUE_OPTIONS)
  const [verb, ...specs] = parsed.positionals
  if (verb?.text !== 'install' && verb?.text !== 'uninstall') return NOTHING
  if (option(parsed, '-r', '--requirement') !== undefined || option(parsed, '-e', '--editable') !== undefined) {
    return note('pip 依需求檔或本機專案安裝，內容無法逐項核對，建議改用鎖定檔還原（uv sync --frozen）。')
  }
  if (specs.length === 0) return note(`pip ${verb.text} 沒有列出個別套件。`)
  const source = option(parsed, '-i', '--index-url', '--extra-index-url', '-f', '--find-links')
  return {
    items: specs.map(spec => {
      const match = /^([A-Za-z0-9._-]+(?:\[[^\]]*\])?)==([^=,;\s]+)$/u.exec(spec.text)
      const name = match === null ? spec : { text: match[1] as string, hasVariable: spec.hasVariable }
      return makeItem('pip', name, verb.text === 'uninstall' ? REMOVE : exactVersion(match?.[2]), source, spec.hasVariable)
    }),
    notes: sourceNotes(parsed, ['-i', '--index-url', '--extra-index-url', '-f', '--find-links'])
  }
}

const PIPX_BULK = new Set(['upgrade-all', 'uninstall-all', 'reinstall-all', 'install-all', 'reinstall', 'inject', 'uninject'])

function judgePipx(args: readonly Arg[]): Finding {
  const valueOptions = ['--python', '-i', '--index-url', '--pip-args', '--suffix']
  if (isQuery(args, QUERY_FLAGS, valueOptions)) return NOTHING
  const parsed = parseArgs(args, valueOptions)
  const [verb, ...specs] = parsed.positionals
  if (verb !== undefined && PIPX_BULK.has(verb.text)) return note(`pipx ${verb.text} 會更動已安裝工具的套件。`)
  if (verb?.text !== 'install' && verb?.text !== 'uninstall' && verb?.text !== 'upgrade') return NOTHING
  if (specs.length === 0) return note(`pipx ${verb.text} 沒有列出個別套件。`)
  return {
    items: packages('pip', specs, option(parsed, '-i', '--index-url'), verb.text === 'uninstall', 1, /==|@/u),
    notes: sourceNotes(parsed, ['-i', '--index-url'])
  }
}

function judgeUv(segment: Segment): Finding {
  const args = segment.args.slice(1)
  const valueOptions = ['--index-url', '--index', '--default-index', '--python', '-p', '--directory', '--project', '--group']
  const parsed = parseArgs(args, valueOptions)
  const [verb, second, ...rest] = parsed.positionals
  // uv run 與 uv tool run 之後的引數屬於執行對象，兩者本來就不判定。
  if (verb?.text !== 'run' && isQuery(args, [...QUERY_FLAGS, '-V'], valueOptions)) return NOTHING
  const source = option(parsed, '--index-url', '--default-index', '--index')
  const notes = sourceNotes(parsed, ['--index-url', '--default-index', '--index'])
  switch (verb?.text) {
    case 'pip':
      return second?.text === 'sync' ? note('uv pip sync 會依清單檔安裝與移除套件。') : judgePip(args.slice(args.indexOf(verb) + 1))
    case 'self':
      return second?.text === 'update' ? note('uv self update 會更新 uv。') : NOTHING
    case 'lock':
      return ['--upgrade', '-U', '--upgrade-package', '-P'].some(flag => [...parsed.flags].some(text => text.split('=')[0] === flag)) ? note('uv lock 會更新鎖定檔中的套件版本。') : NOTHING
    case 'sync':
      return parsed.flags.has('--frozen') ? restoreSource(parsed, ['--index-url', '--default-index', '--index']) : note('uv sync 沒有加 --frozen，可能改寫鎖定檔。')
    case 'add':
    case 'remove': {
      const specs = second === undefined ? [] : [second, ...rest]
      return { items: specs.map(spec => {
        const match = /^([^=<>~!]+)==([^=,;\s]+)$/u.exec(spec.text)
        const name = match === null ? spec : { text: match[1] as string, hasVariable: spec.hasVariable }
        return makeItem('pip', name, verb.text === 'remove' ? REMOVE : exactVersion(match?.[2]), source, spec.hasVariable)
      }), notes }
    }
    case 'tool':
      if (second?.text !== 'install' && second?.text !== 'uninstall' && second?.text !== 'upgrade') return NOTHING
      if (rest.length === 0) return note(`uv tool ${second.text} 沒有列出個別工具。`)
      return { items: packages('pip', rest, source, second.text === 'uninstall', 1, /==|@/u), notes }
    default:
      return NOTHING
  }
}

function judgeSystem(segment: Segment): Finding {
  const args = segment.args.slice(1)
  if (segment.name === 'winget') {
    const valueOptions = ['--id', '--name', '--moniker', '-v', '--version', '-s', '--source', '--scope', '-l', '--location', '--override', '--custom', '-a', '--architecture', '--locale', '-q', '--query', '-m', '--manifest', '-i']
    if (isQuery(args, WINGET_QUERY_FLAGS, valueOptions)) return NOTHING
    const parsed = parseArgs(args, valueOptions)
    const [verb, ...rest] = parsed.positionals
    const command = verb?.text.toLowerCase()
    if (command === 'import') return note('winget import 會依清單檔安裝多個程式。')
    if (command === 'repair') return note('winget repair 會重新安裝或修復程式。')
    if (command === 'configure' || command === 'configuration') {
      return ['show', 'list', 'test', 'validate', 'export'].includes(rest[0]?.text ?? '') ? NOTHING : note('winget configure 會依設定檔安裝多個程式。')
    }
    const isRemove = command === 'uninstall' || command === 'remove' || command === 'rm'
    const isUpgrade = command === 'upgrade' || command === 'update'
    if (!isRemove && !isUpgrade && command !== 'install' && command !== 'add') return NOTHING
    const named = option(parsed, '--id', '--name', '--moniker', '-q', '--query', '-m', '--manifest')
    const names = named === undefined ? rest : [named]
    if (names.length === 0) return isUpgrade && !parsed.flags.has('--all') && !parsed.flags.has('-r') ? NOTHING : note(`winget ${command} 的對象不是逐一指定的程式。`)
    const version = exactVersion(option(parsed, '-v', '--version')?.text)
    return { items: names.map(name => makeItem('winget', name, isRemove ? REMOVE : version, option(parsed, '-s', '--source'))), notes: sourceNotes(parsed, ['-s', '--source']) }
  }
  if (segment.name === 'scoop') {
    if (isQuery(args, QUERY_FLAGS, ['-a', '--arch'])) return NOTHING
    const parsed = parseArgs(args, ['-a', '--arch'])
    const [verb, ...specs] = parsed.positionals
    const command = verb?.text
    if (command === 'import') return note('scoop import 會依清單檔安裝多個軟體。')
    if (command !== 'install' && command !== 'uninstall' && command !== 'update') return NOTHING
    if (specs.some(spec => spec.text === '*' || spec.text.toLowerCase() === 'all')) return note(`scoop ${command} 的對象是全部軟體。`)
    if (specs.length === 0) return command === 'update' ? note('scoop update 會更新已安裝的軟體。') : NOTHING
    return { items: packages('scoop', specs, undefined, command === 'uninstall'), notes: [] }
  }
  const valueOptions = ['--version', '-s', '--source', '--params', '--install-arguments', '--ia']
  if (isQuery(args, QUERY_FLAGS, valueOptions)) return NOTHING
  const parsed = parseArgs(args, valueOptions)
  let [verb, ...specs] = parsed.positionals
  let command = verb?.text
  if (segment.name === 'cinst' || segment.name === 'cup' || segment.name === 'cuninst') {
    command = segment.name === 'cinst' ? 'install' : segment.name === 'cup' ? 'upgrade' : 'uninstall'
    specs = parsed.positionals
  }
  if (command === 'update') command = 'upgrade'
  if (command !== 'install' && command !== 'upgrade' && command !== 'uninstall') return NOTHING
  if (specs.length === 0 || specs.some(spec => spec.text.toLowerCase() === 'all')) return note(`choco ${command} 的對象不是逐一指定的套件。`)
  const version = exactVersion(option(parsed, '--version')?.text)
  return { items: specs.map(name => makeItem('choco', name, command === 'uninstall' ? REMOVE : version, option(parsed, '-s', '--source'))), notes: sourceNotes(parsed, ['-s', '--source']) }
}

const PSGALLERY_VERBS: Record<string, boolean> = {
  'install-module': false, 'install-psresource': false, 'install-script': false, 'isres': false,
  'update-module': false, 'update-psresource': false, 'update-script': false,
  'uninstall-module': true, 'uninstall-psresource': true, 'uninstall-script': true,
  'install-package': false, 'update-package': false, 'uninstall-package': true
}

function judgePsGallery(segment: Segment): Finding {
  const isRemove = PSGALLERY_VERBS[segment.name] as boolean
  if (isQuery(segment.args.slice(1), PSGALLERY_QUERY_FLAGS)) return NOTHING
  const parsed = parseArgs(segment.args.slice(1), ['-name', '-requiredversion', '-version', '-repository', '-scope', '-minimumversion', '-maximumversion', '-credential', '-proxy', '-path', '-requiredresource', '-requiredresourcefile', '-source', '-providername', '-id', '-projectname'], true)
  if (option(parsed, '-requiredresource', '-requiredresourcefile') !== undefined) return note(`${segment.args[0]?.text} 依資源清單安裝，內容無法逐項核對。`)
  const named = option(parsed, '-name', '-id')
  const names = (named === undefined ? parsed.positionals : [named])
    .flatMap(arg => arg.text.split(',').filter(text => text !== '').map(text => ({ text, hasVariable: arg.hasVariable })))
  if (names.length === 0) return note(`${segment.args[0]?.text} 沒有寫出模組名稱。`)
  const version = exactVersion(option(parsed, '-requiredversion', '-version')?.text)
  return { items: names.map(name => makeItem('psgallery', name, isRemove ? REMOVE : version, option(parsed, '-repository', '-source'))), notes: [] }
}

async function judgeSegment(io: GateIo, segment: Segment, root: string): Promise<Finding> {
  const name = segment.name.replace(/\.ps1$/u, '')
  if (name === 'npm' || name === 'pnpm' || name === 'yarn' || name === 'npx') return judgeNode(io, segment, root)
  if (name === 'dotnet') return judgeDotnet(segment)
  if (name === 'uv') return judgeUv(segment)
  if (name === 'pipx') return judgePipx(segment.args.slice(1))
  if (/^pip(\d(\.\d+)?)?$/u.test(name)) return judgePip(segment.args.slice(1))
  if (name === 'pip-sync') return isQuery(segment.args.slice(1)) ? NOTHING : note('pip-sync 會依清單檔安裝與移除套件。')
  if (/^(python(\d(\.\d+)?)?|py)$/u.test(name)) {
    const at = segment.args.findIndex((arg, index) => arg.text === '-m' && ['pip', 'playwright'].includes(segment.args[index + 1]?.text ?? ''))
    if (at < 0) return NOTHING
    const rest = segment.args.slice(at + 2)
    return segment.args[at + 1]?.text === 'pip' ? judgePip(rest) : judgePlaywright(rest, undefined)
  }
  if (name === 'playwright') return judgePlaywright(segment.args.slice(1), undefined)
  if (['winget', 'choco', 'scoop', 'cinst', 'cup', 'cuninst'].includes(name)) return judgeSystem(segment)
  if (segment.name in PSGALLERY_VERBS) return judgePsGallery(segment)
  const call = scriptCall(segment)
  if (call !== undefined && commandName(call.script.text) === 'playwright.ps1') return judgePlaywright(call.parameters, undefined)
  return NOTHING
}

/** 同一個 repo 的主工作樹與連結工作樹得到相同的鍵；不在 Git 內時用目錄本身。 */
async function listKey(io: GateIo, directory: string): Promise<string> {
  let value = directory
  try {
    const result = await io.run(['git', '-C', directory, 'rev-parse', '--path-format=absolute', '--git-common-dir'], GIT_TIMEOUT_MS)
    if (result.exitCode === 0 && result.stdout.trim() !== '') value = result.stdout.trim()
  } catch { /* 沒有 git 時用目錄本身 */ }
  return normalizeKey(value)
}

function normalizeKey(value: string): string {
  return value.replace(/\\/gu, '/').replace(/\/+$/u, '').toLowerCase()
}

interface Approval {
  key?: unknown
  lineJson?: unknown
  closureReport?: unknown
  createdAt?: unknown
  items?: unknown
}

async function isValidApproval(io: GateIo, entry: Approval): Promise<boolean> {
  if (typeof entry.lineJson === 'string' && entry.lineJson !== '') {
    // 查詢失敗時看不出是否結案，清單不套用。
    try {
      if (!await io.exists(entry.lineJson)) return false
      return !(typeof entry.closureReport === 'string' && await io.exists(entry.closureReport))
    } catch {
      return false
    }
  }
  const created = typeof entry.createdAt === 'string' ? Date.parse(entry.createdAt) : Number.NaN
  return Number.isFinite(created) && Date.now() - created < LINE_LESS_LIFETIME_MS
}

/** 網址只有協定與主機不分大小寫，路徑與查詢保留原樣；具名來源與本機路徑不分大小寫。 */
function sourceKey(source: string): string {
  const url = /^([a-z][a-z0-9+.-]*:\/\/[^/?#]*)(.*)$/isu.exec(source)
  return url === null ? source.toLowerCase() : (url[1] as string).toLowerCase() + (url[2] as string)
}

const approvalKey = (tool: string, name: string, version: string, source: string): string =>
  [tool, name.toLowerCase(), version, sourceKey(source)].join('|')

/** 清單讀不到或無法解析時視為沒有清單。 */
async function approvedItems(io: GateIo, directory: string): Promise<Set<string>> {
  const approved = new Set<string>()
  const localAppData = await io.localAppData()
  if (localAppData === undefined || localAppData === '') return approved
  let entries: Approval[]
  try {
    const parsed = JSON.parse((await io.readText(`${localAppData}\\ai-agents\\install-approvals.json`)).replace(/^\uFEFF/u, '')) as { entries?: unknown }
    if (!Array.isArray(parsed.entries)) return approved
    entries = parsed.entries as Approval[]
  } catch {
    return approved
  }
  const key = await listKey(io, directory)
  for (const entry of entries) {
    if (typeof entry?.key !== 'string' || normalizeKey(entry.key) !== key || !Array.isArray(entry.items)) continue
    if (!await isValidApproval(io, entry)) continue
    for (const item of entry.items as Array<Record<string, unknown>>) {
      approved.add(approvalKey(String(item?.tool), String(item?.name), String(item?.version), String(item?.source)))
    }
  }
  return approved
}

function describeItem(item: Item): string {
  const version = item.version === REMOVE ? '移除' : item.version ?? '版本未寫明或為範圍'
  const source = item.source === DEFAULT_SOURCE ? '' : `，來源 ${item.source}`
  return `${item.tool} ${item.name}：${version}${source}${item.isVariable ? '，含變數，實際內容無法得知' : ''}`
}

/** 登記命令的項目清單。格式不對時回傳 undefined。 */
function parseItems(value: string): Item[] | undefined {
  const items: Item[] = []
  for (const text of value.split(';').map(part => part.trim()).filter(part => part !== '')) {
    const parts = text.split('|').map(part => part.trim())
    const [tool, name, version, source] = parts
    if (parts.length !== 4 || !tool || !name || !version || !source || !TOOLS.has(tool)) return undefined
    if (version !== REMOVE && !/^\d[0-9A-Za-z.+-]*$/u.test(version)) return undefined
    items.push({ tool, name, version, source, isVariable: false })
  }
  return items.length > 0 ? items : undefined
}

/** 顯示給使用者的專案目錄。在 Git 內時為工作樹的根目錄，清單不只適用目前的子目錄。 */
async function projectDirectory(io: GateIo, directory: string): Promise<string> {
  try {
    const result = await io.run(['git', '-C', directory, 'rev-parse', '--show-toplevel'], GIT_TIMEOUT_MS)
    if (result.exitCode === 0 && result.stdout.trim() !== '') return result.stdout.trim()
  } catch { /* 沒有 git 時用目錄本身 */ }
  return directory
}

async function judgeRegistration(io: GateIo, input: GateInput): Promise<Verdict> {
  const usage = `登記安裝清單只接受單獨執行的標準寫法，參數直接寫出內容：${STANDARD_REGISTER}。工具為 ${[...TOOLS].join('、')}；版本寫確切版本或 remove；來源 default 表示專案或工具的既有設定。`
  let isRegistration = false
  for (const segment of input.segments) {
    const call = scriptCall(segment)
    if (call === undefined) continue
    const isNamed = commandName(call.script.text).endsWith(REGISTER_NAME.toLowerCase())
    // 腳本路徑是變數時看不出是哪一支，參數像安裝清單就視為登記。
    const looksLikeItems = call.script.hasVariable && call.parameters.some((arg, index) =>
      /^-items?$/iu.test(arg.text) && (call.parameters[index + 1]?.text.split('|').length ?? 0) >= 4)
    if (isNamed || looksLikeItems) isRegistration = true
  }
  if (!isRegistration) return PASS
  const [segment, ...others] = input.segments
  if (segment === undefined || others.length > 0 || !input.isComplete || segment.hasRedirect || segment.isNested || segment.name !== 'pwsh') return deny(usage)
  const args = segment.args
  if ((args.length !== 6 && args.length !== 8) || args.some(arg => arg.hasVariable)) return deny(usage)
  const [, noProfile, file, script, itemsOption, itemsValue, lineOption, lineValue] = args as [Arg, Arg, Arg, Arg, Arg, Arg, Arg?, Arg?]
  if (noProfile.text.toLowerCase() !== '-noprofile' || file.text.toLowerCase() !== '-file' || itemsOption.text.toLowerCase() !== '-items') return deny(usage)
  if (lineOption !== undefined && (lineOption.text.toLowerCase() !== '-line' || !/^[A-Za-z0-9][A-Za-z0-9._-]*$/u.test(lineValue?.text ?? ''))) return deny(usage)
  if (!isTrustedScript(io, script, input.home, REGISTER_NAME)) return deny(usage)
  const items = parseItems(itemsValue.text)
  if (items === undefined) return deny(usage)
  if (items.some(item => hasCredential(item.name) || hasCredential(item.source))) {
    return deny('帶有帳號密碼或查詢字串的網址不能登記。請把認證放在套件管理器既有的設定，來源寫 default 或不含認證的網址。')
  }
  const scope = lineValue === undefined ? '登記後 24 小時內' : `到「${lineValue.text}」這條工作線結案為止`
  const directory = segment.cwd === undefined ? undefined : resolvePath(segment.cwd, undefined, input.home)
  const project = `適用的專案目錄：${directory === undefined ? '目前所在目錄' : await projectDirectory(io, directory)}（同一個 repo 的其他工作樹也適用）`
  return ask(`登記相依性安裝的同意清單。${project}\n同意後，這個專案的下列安裝${scope}不再詢問：\n${items.map(item => `- ${describeItem(item)}`).join('\n')}`)
}

// 以選項改變套件管理器實際作用的目錄。
const DIRECTORY_OPTIONS: Record<string, readonly string[]> = {
  npm: ['--prefix', '-C'], pnpm: ['--dir', '-C'], yarn: ['--cwd'], uv: ['--directory', '--project']
}

/** dotnet add <專案> package 與 dotnet package add --project <專案> 指定的專案。 */
function dotnetProject(args: readonly Arg[]): Arg | undefined {
  const parsed = parseArgs(args, DOTNET_VALUE_OPTIONS)
  const [verb, second, third] = parsed.positionals
  if ((verb?.text === 'add' || verb?.text === 'remove') && third?.text === 'package') return second
  return verb?.text === 'package' ? option(parsed, '--project') : undefined
}

/** 這一段命令實際作用的目錄。看不出來時回傳 undefined。 */
function executionDirectory(segment: Segment, home: string): string | undefined {
  const base = segment.cwd === undefined ? undefined : resolvePath(segment.cwd, undefined, home)
  const name = segment.name.replace(/\.ps1$/u, '')
  if (name === 'dotnet') {
    const project = dotnetProject(segment.args.slice(1))
    if (project === undefined) return base
    const path = project.hasVariable ? undefined : resolvePath(project.text, base, home)
    return path !== undefined && /\.\w*proj$/iu.test(path) ? path.replace(/[\\/][^\\/]*$/u, '') : path
  }
  const names = Object.hasOwn(DIRECTORY_OPTIONS, name) ? DIRECTORY_OPTIONS[name] : undefined
  if (names === undefined) return base
  const moved = option(parseArgs(segment.args.slice(1), names), ...names)
  if (moved === undefined) return base
  return moved.hasVariable ? undefined : resolvePath(moved.text, base, home)
}

export async function judgeInstall(io: GateIo, input: GateInput): Promise<Verdict> {
  const verdicts: Verdict[] = [await judgeRegistration(io, input)]
  if (!input.isComplete && INSTALL_TEXT.test(input.command)) verdicts.push(ask('命令無法完整解析，而且看起來會安裝、移除或更新套件。'))

  let root: string | undefined
  const items: Array<{ item: Item; directory: string | undefined }> = []
  const notes: string[] = []
  for (const segment of input.segments) {
    root ??= await io.root()
    const finding = await judgeSegment(io, segment, root)
    notes.push(...finding.notes)
    const directory = executionDirectory(segment, input.home)
    items.push(...finding.items.map(item => ({ item, directory })))
  }

  const missing: Item[] = []
  const lists = new Map<string | undefined, Set<string>>()
  for (const { item, directory } of items) {
    let approved = lists.get(directory)
    if (approved === undefined) {
      // 目錄未知時不套用任何清單。
      approved = directory === undefined ? new Set<string>() : await approvedItems(io, directory)
      lists.set(directory, approved)
    }
    if (item.isVariable || item.version === undefined || !approved.has(approvalKey(item.tool, item.name, item.version, item.source))) missing.push(item)
  }

  if (missing.length > 0 || notes.length > 0) {
    const lines = [...missing.map(item => `- ${describeItem(item)}`), ...notes.map(text => `- ${text}`)]
    verdicts.push(ask(`要安裝、移除或更新套件，下列內容不在同意清單內：\n${[...new Set(lines)].join('\n')}\n同意只放行這一次命令。`))
  }
  // 來源與套件名稱可能是帶帳號密碼的網址，顯示前一併遮住。
  return mergeVerdicts(verdicts.map(verdict => verdict.kind === 'pass' ? verdict : { kind: verdict.kind, text: hideCredential(verdict.text) }))
}
