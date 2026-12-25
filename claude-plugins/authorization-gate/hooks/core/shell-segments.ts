// 把 Bash 與 PowerShell 的命令文字切成可判定的段落。引號內的文字與 heredoc 內文是資料，不視為命令。
// 只求分辨真正執行的命令與出現在訊息裡的文字，不是完整的 shell 剖析器。

export interface Arg {
  /** 展開引號與跳脫後的文字；變數保留原樣。 */
  text: string
  hasVariable: boolean
  /** 這個詞有任何部分寫在引號內。 */
  isQuoted?: boolean
}

export interface Segment {
  /** 略過環境變數指定與 sudo 之類的前置詞後的引數，第一個是命令。 */
  args: Arg[]
  /** 命令名稱：去掉路徑與 .exe 後轉小寫。命令本身是變數時為空字串。 */
  name: string
  /** 該段執行前的目錄。無法得知時為 undefined。 */
  cwd: string | undefined
  /** 目錄因為 popd 沒有對應的 pushd，或 cd -、cd +、pushd +1 推算不出目錄而無法得知。cd 到變數不算。 */
  isDirectoryLost: boolean
  hasRedirect: boolean
  /** 位於 bash -c 之類的字串引數內。 */
  isNested: boolean
  /** 以 PowerShell 的規則切段。 */
  isPowerShell: boolean
  /** 同一條管線中前面各段的引數。 */
  pipeInput: Arg[]
}

export interface ParseResult {
  segments: Segment[]
  isComplete: boolean
}

interface Context {
  isPowerShell: boolean
  home: string
  depth: number
  segments: Segment[]
  isComplete: boolean
  cwd: string | undefined
  isDirectoryLost: boolean
  /** pushd 存下的目錄。 */
  stack: Directory[]
  /** 切換前的目錄，cd - 會回到這裡。看不出來時為 undefined。 */
  previous: Directory | undefined
}

interface Directory {
  cwd: string | undefined
  isDirectoryLost: boolean
}

interface Heredoc {
  delimiter: string
  isExpanding: boolean
  isIndented: boolean
  /** 這段內文由 shell 從標準輸入讀取執行時，該 shell 的語法與目錄。 */
  shell?: StdinShell
}

interface StdinShell extends Directory {
  isPowerShell: boolean
}

const MAX_DEPTH = 3
// 後面接著另一個命令的前置詞與 shell 關鍵字。
const KEYWORDS = new Set(['if', 'then', 'else', 'elif', 'do', 'while', 'until', '!', 'nohup', 'command', 'exec', 'builtin', 'return'])
// 包裝程式中會吃掉下一個引數的選項。
const WRAPPER_VALUE_OPTIONS: Record<string, readonly string[]> = {
  env: ['-u', '--unset', '-C', '--chdir'],
  sudo: ['-u', '-g', '-h', '-p', '-C', '-r', '-t', '-U'],
  timeout: ['-k', '--kill-after', '-s', '--signal'],
  time: ['-o', '-f'],
  nice: ['-n']
}
const PWSH_VALUE_OPTIONS = new Set(['-executionpolicy', '-ep', '-ex', '-workingdirectory', '-wd', '-outputformat', '-inputformat', '-windowstyle', '-version'])
const CHANGE_DIRECTORY = new Set(['cd', 'pushd', 'chdir', 'sl', 'set-location', 'push-location'])
const LEAVE_DIRECTORY = new Set(['popd', 'pop-location'])
const PUSH_DIRECTORY = new Set(['pushd', 'push-location'])
// cd - 與 Bash 的同義寫法。
const PREVIOUS_DIRECTORY = /^(-|~-|\$OLDPWD|\$\{OLDPWD\})$/u
// PowerShell 只含引號字串與單純變數的陣列：@('a',$b) 與 ('a','b')。含 $(…) 或命令的不算。
const ELEMENT = String.raw`(?:'(?:[^']|'')*'|"(?:[^"$\x60]|""|\$(?!\())*"|\$[\w:]+)`
const COMMENT = String.raw`(?:#[^\n]*(?=\n)|<#(?:[^#]|#(?!>))*#>)`
const GAP = String.raw`(?:\s|${COMMENT})`
// 分隔只有一種切法，元素很多而最後不符時才不會大量回溯。
const LITERAL_ARRAY = new RegExp(String.raw`${GAP}*${ELEMENT}(?:(?:[,;]|${GAP})+${ELEMENT})*${GAP}*\)`, 'y')
const COMMENT_OR_ELEMENT = new RegExp(String.raw`${COMMENT}|(${ELEMENT})`, 'gu')
// 目前的詞停在可以接一個完整引數值的位置。
const VALUE_POSITION = /(^|[,:=])@?$/u

export function baseName(path: string): string {
  return path.slice(Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\')) + 1)
}

export function commandName(text: string): string {
  return baseName(text).toLowerCase().replace(/\.(exe|cmd)$/u, '')
}

export function isAbsolutePath(path: string): boolean {
  return /^([A-Za-z]:[\\/]|[\\/])/u.test(path)
}

/** 把 ~、/c/ 形式與 .. 整理成以反斜線分隔的路徑。相對路徑以 base 解析；沒有 base 時回傳 undefined。 */
export function resolvePath(path: string, base: string | undefined, home: string): string | undefined {
  let value = path
  if (value === '~' || value.startsWith('~/') || value.startsWith('~\\')) value = home + value.slice(1)
  value = value.replace(/^\/([A-Za-z])(?=\/|$)/u, '$1:')
  if (!isAbsolutePath(value) && !/^[A-Za-z]:$/u.test(value)) {
    if (base === undefined) return undefined
    value = base + '\\' + value
  }
  const parts = value.replace(/\//gu, '\\').split('\\')
  const result: string[] = []
  for (const [index, part] of parts.entries()) {
    if (part === '.' || (part === '' && index > 0)) continue
    if (part === '..') {
      if (result.length > 1) result.pop()
      continue
    }
    result.push(part)
  }
  const joined = result.join('\\')
  return /^[A-Za-z]:$/u.test(joined) ? joined + '\\' : joined
}

class Scanner {
  private index = 0
  private args: Arg[] = []
  private word = ''
  private hasWord = false
  private hasVariable = false
  private hasRedirect = false
  private skipNextWord = false
  private heredocs: Heredoc[] = []
  private isQuoted = false
  private isHereStringNext = false
  /** 目前這一段的 heredoc 與 <<< 內容，段落結束時才知道讀它的是什麼命令。 */
  private segmentHeredocs: Heredoc[] = []
  private segmentInputs: string[] = []
  private pipelineStart: number
  private isPipeOpen = false

  private readonly text: string
  private readonly context: Context
  private readonly isNested: boolean

  constructor(text: string, context: Context, isNested: boolean) {
    this.text = text
    this.context = context
    this.isNested = isNested
    this.pipelineStart = context.segments.length
  }

  private peek(offset = 0): string {
    return this.text.charAt(this.index + offset)
  }

  private append(value: string): void {
    this.word += value
    this.hasWord = true
  }

  private endWord(): void {
    if (this.hasWord) {
      if (this.isHereStringNext) {
        this.isHereStringNext = false
        this.segmentInputs.push(this.word)
      } else if (this.skipNextWord) this.skipNextWord = false
      else this.args.push({ text: this.word, hasVariable: this.hasVariable, isQuoted: this.isQuoted })
    }
    this.isQuoted = false
    this.word = ''
    this.hasWord = false
    this.hasVariable = false
  }

  private endSegment(): void {
    this.endWord()
    this.skipNextWord = false
    const hasRedirect = this.hasRedirect
    this.hasRedirect = false
    const args = this.args
    this.args = []
    const heredocs = this.segmentHeredocs
    const inputs = this.segmentInputs
    this.segmentHeredocs = []
    this.segmentInputs = []
    this.isHereStringNext = false
    if (args.length === 0) return
    this.isPipeOpen = false
    const pipeInput = this.context.segments.slice(this.pipelineStart).flatMap(segment => segment.args)
    const shell = emitSegment(args, hasRedirect, this.context, this.isNested, pipeInput)
    if (shell === undefined) return
    for (const heredoc of heredocs) heredoc.shell = shell
    for (const input of inputs) parseNested(input, shell.isPowerShell, { ...this.context, cwd: shell.cwd, isDirectoryLost: shell.isDirectoryLost }, this.context)
  }

  private endPipeline(): void {
    this.pipelineStart = this.context.segments.length
    this.isPipeOpen = false
  }

  /** 掃描到 closer 或結尾。closer 為空字串時掃到結尾。 */
  run(closer: string): number {
    const isPowerShell = this.context.isPowerShell
    const escape = isPowerShell ? '`' : '\\'
    while (this.index < this.text.length) {
      const char = this.peek()
      const next = this.peek(1)
      if (closer !== '' && char === closer && !(closer === '}' && !isPowerShell)) {
        this.index++
        this.endSegment()
        return this.index
      }
      if (char === escape) {
        if (next === '\r' || next === '\n') { this.index += next === '\r' && this.peek(2) === '\n' ? 3 : 2; continue }
        this.append(next)
        this.index += 2
        continue
      }
      if (isPowerShell && char === '@' && (next === '\'' || next === '"') && /^\r?\n/u.test(this.text.slice(this.index + 2, this.index + 4))) {
        this.hereString(next)
        continue
      }
      if (char === '\'' || (!isPowerShell && char === '$' && next === '\'')) {
        if (char === '$') this.index++
        this.singleQuoted()
        continue
      }
      if (char === '"') { this.doubleQuoted(); continue }
      if (!isPowerShell && char === '`') { this.backtick(); continue }
      if (char === '$') { this.variable(); continue }
      if (isPowerShell && char === '<' && next === '#') {
        const end = this.text.indexOf('#>', this.index + 2)
        if (end < 0) this.context.isComplete = false
        this.index = end < 0 ? this.text.length : end + 2
        continue
      }
      if (char === '#' && !this.hasWord) {
        const end = this.text.indexOf('\n', this.index)
        this.index = end < 0 ? this.text.length : end
        continue
      }
      if (char === ' ' || char === '\t' || char === '\r') { this.endWord(); this.index++; continue }
      if (char === '\n') {
        this.endSegment()
        // PowerShell 的管線符號可以寫在下一行開頭，中間也可以夾註解。
        const isContinued = isPowerShell && /^(?:\s|#[^\n]*\n|<#(?:(?!#>)[\s\S])*#>)*\|(?!\|)/u.test(this.text.slice(this.index))
        if (!this.isPipeOpen && !isContinued) this.endPipeline()
        this.index++
        this.consumeHeredocs()
        continue
      }
      if (char === '<' || char === '>' || (char === '&' && next === '>')) { this.redirect(); continue }
      if (char === ';' || char === '|' || char === '&') {
        this.endSegment()
        const isPipe = char === '|' && next !== '|'
        if (isPipe) this.isPipeOpen = true
        else this.endPipeline()
        this.index += next === char || (isPipe && next === '&') ? 2 : 1
        continue
      }
      if (char === '(' || char === ')' || char === '{' || char === '}') {
        this.bracket(char)
        continue
      }
      this.append(char)
      this.index++
    }
    this.endSegment()
    if (closer !== '' || this.heredocs.length > 0) this.context.isComplete = false
    return this.index
  }

  private nested(closer: string): void {
    const inner = new Scanner(this.text, this.context, this.isNested)
    inner.index = this.index
    const restore = saveDirectory(this.context)
    this.index = inner.run(closer)
    if (!this.context.isPowerShell) restore()
  }

  /** 把陣列的元素以逗號接進目前的詞，與 PowerShell 直接寫出清單相同。變數元素由呼叫端逐項排除。 */
  private literalArray(): boolean {
    if (this.args.length === 0 || this.hasVariable || !VALUE_POSITION.test(this.word)) return false
    LITERAL_ARRAY.lastIndex = this.index
    const found = LITERAL_ARRAY.exec(this.text)
    if (found === null) return false
    const elements = [...found[0].matchAll(COMMENT_OR_ELEMENT)].flatMap(match => match[1] === undefined ? [] : [match[1]]).map(element => {
      const quote = element.charAt(0)
      if (quote !== "'" && element.includes('$')) this.hasVariable = true
      return quote === '$' ? element : element.slice(1, -1).replaceAll(quote + quote, quote)
    })
    this.word = this.word.replace(/@$/u, '') + elements.join(',')
    this.hasWord = true
    this.isQuoted = true
    this.index += found[0].length
    return true
  }

  private bracket(char: string): void {
    const isOpening = char === '(' || char === '{'
    if (!this.context.isPowerShell) {
      // Bash 的大括號只有單獨成詞時才是群組，其餘是大括號展開的一部分。
      if (char === '{' || char === '}') {
        const following = this.peek(1)
        if (this.hasWord || (following !== '' && !/[\s;]/u.test(following))) {
          this.append(char)
          this.index++
          return
        }
      }
      this.index++
      if (char === '(') {
        this.endSegment()
        this.nested(')')
        return
      }
      this.endSegment()
      return
    }
    this.index++
    if (!isOpening) { this.endSegment(); return }
    // PowerShell 命令後面的括號與指令碼區塊是引數，內容另成段落，外層命令繼續。
    if (this.args.length === 0 && !this.hasWord) {
      this.nested(char === '(' ? ')' : '}')
      return
    }
    if (char === '(' && this.literalArray()) return
    // 括號接在文字後面時補上記號，逐項判定才看得出這一項含運算式。
    if (char === '(' && !VALUE_POSITION.test(this.word)) this.word += '(…)'
    this.hasVariable = true
    this.hasWord = true
    this.nested(char === '(' ? ')' : '}')
    this.endWord()
  }

  private redirect(): void {
    // 2>&1 之類的檔案描述元數字不是引數。
    if (/^[0-9*]$/u.test(this.word)) { this.word = ''; this.hasWord = false }
    this.endWord()
    this.hasRedirect = true
    const rest = this.text.slice(this.index)
    if (!this.context.isPowerShell && rest.startsWith('<<') && !rest.startsWith('<<<')) {
      const found = /^<<(-?)[ \t]*(?:'([^'\n]*)'|"([^"\n]*)"|(\\?)([^\s;&|<>()]+))/u.exec(rest)
      if (found !== null) {
        const quoted = found[2] ?? found[3]
        const heredoc: Heredoc = { delimiter: quoted ?? found[5] ?? '', isExpanding: quoted === undefined && found[4] === '', isIndented: found[1] === '-' }
        this.heredocs.push(heredoc)
        this.segmentHeredocs.push(heredoc)
        this.index += found[0].length
        return
      }
    }
    const operator = /^(?:&>>|&>|<<<|>>|>&[0-9-]?|<&[0-9-]?|<>|>\||>|<)/u.exec(rest)?.[0] ?? rest.charAt(0)
    this.index += operator.length
    if (operator === '<<<') this.isHereStringNext = true
    else if (!/[0-9-]$/u.test(operator)) this.skipNextWord = true
  }

  private consumeHeredocs(): void {
    while (this.heredocs.length > 0) {
      const heredoc = this.heredocs.shift() as Heredoc
      let isClosed = false
      const start = this.index
      let end = this.text.length
      while (this.index < this.text.length) {
        let lineEnd = this.text.indexOf('\n', this.index)
        if (lineEnd < 0) lineEnd = this.text.length
        let line = this.text.slice(this.index, lineEnd).replace(/\r$/u, '')
        if (heredoc.isIndented) line = line.replace(/^\t+/u, '')
        const lineStart = this.index
        this.index = Math.min(lineEnd + 1, this.text.length)
        if (line === heredoc.delimiter) { isClosed = true; end = lineStart; break }
      }
      if (!isClosed) this.context.isComplete = false
      if (heredoc.shell !== undefined) {
        const body = this.text.slice(start, end)
        parseNested(heredoc.isIndented ? body.replace(/^\t+/gmu, '') : body, heredoc.shell.isPowerShell, { ...this.context, cwd: heredoc.shell.cwd, isDirectoryLost: heredoc.shell.isDirectoryLost }, this.context)
      } else if (heredoc.isExpanding) this.expansions(this.text.slice(start, end))
    }
  }

  /** 可展開的字串內文只有 $( ) 與反引號內的命令會執行。 */
  private expansions(body: string): void {
    const pattern = this.context.isPowerShell ? /\$\(/gu : /\$\(|`/gu
    let match: RegExpExecArray | null
    while ((match = pattern.exec(body)) !== null) {
      if (body.charAt(match.index - 1) === (this.context.isPowerShell ? '`' : '\\')) continue
      const inner = new Scanner(body, this.context, this.isNested)
      inner.index = match.index + match[0].length
      const restore = saveDirectory(this.context)
      pattern.lastIndex = inner.run(match[0] === '`' ? '`' : ')')
      restore()
    }
  }

  private hereString(quote: string): void {
    const terminator = new RegExp(`\\r?\\n${quote}@`, 'gu')
    terminator.lastIndex = this.index + 2
    const found = terminator.exec(this.text)
    if (found === null) {
      this.context.isComplete = false
      this.index = this.text.length
      return
    }
    const body = this.text.slice(this.index + 2, found.index)
    this.append(body)
    this.isQuoted = true
    if (quote === '"') {
      if (body.includes('$')) this.hasVariable = true
      this.expansions(body)
    }
    this.index = found.index + found[0].length
  }

  private singleQuoted(): void {
    this.hasWord = true
    this.isQuoted = true
    this.index++
    while (this.index < this.text.length) {
      const char = this.peek()
      if (char === '\'') {
        if (this.context.isPowerShell && this.peek(1) === '\'') { this.append('\''); this.index += 2; continue }
        this.index++
        return
      }
      this.append(char)
      this.index++
    }
    this.context.isComplete = false
  }

  private doubleQuoted(): void {
    const isPowerShell = this.context.isPowerShell
    this.hasWord = true
    this.isQuoted = true
    this.index++
    while (this.index < this.text.length) {
      const char = this.peek()
      const next = this.peek(1)
      if (char === '"') {
        if (isPowerShell && next === '"') { this.append('"'); this.index += 2; continue }
        this.index++
        return
      }
      if (isPowerShell ? char === '`' : char === '\\' && '"\\$`\n'.includes(next)) {
        if (next !== '\n') this.append(next)
        this.index += 2
        continue
      }
      if (char === '$') { this.variable(); continue }
      if (!isPowerShell && char === '`') { this.backtick(); continue }
      this.append(char)
      this.index++
    }
    this.context.isComplete = false
  }

  private backtick(): void {
    this.hasVariable = true
    this.hasWord = true
    this.index++
    this.nested('`')
    this.append('`…`')
  }

  private variable(): void {
    const next = this.peek(1)
    if (next === '(') {
      this.hasVariable = true
      this.hasWord = true
      this.index += 2
      this.nested(')')
      this.append('$(…)')
      return
    }
    const found = /^\$(?:\{[^}]*\}|[A-Za-z_][A-Za-z0-9_]*(?::[A-Za-z_][A-Za-z0-9_]*)?|[0-9@*#?$!-])/u.exec(this.text.slice(this.index))
    if (found === null) {
      this.append('$')
      this.index++
      return
    }
    this.hasVariable = true
    this.append(found[0])
    this.index += found[0].length
  }
}

/** 去掉命令前的指定、關鍵字與包裝程式。 */
function stripPrefixes(args: Arg[], isPowerShell: boolean): Arg[] {
  let rest = args
  for (;;) {
    const first = rest[0]
    if (first === undefined) return rest
    const text = first.text
    if (isPowerShell) {
      // 指定式：$x = 命令、$x= 命令、$a, $b = 命令、[型別]$x = 命令。
      if (/^[$[]/u.test(text)) {
        const at = rest.findIndex(arg => arg.isQuoted !== true && /^(\$[\w:.]*|\[.*\]\$?[\w:]*)?[-+*\/]?=/u.test(arg.text))
        if (at >= 0 && rest.slice(0, at).every(arg => /^[$[]/u.test(arg.text))) {
          const assignment = rest[at] as Arg
          const tail = assignment.text.slice(assignment.text.indexOf('=') + 1)
          rest = [...(tail === '' ? [] : [{ text: tail, hasVariable: tail.startsWith('$') }]), ...rest.slice(at + 1)]
          continue
        }
      }
      if (text === '.') { rest = rest.slice(1); continue }
    } else if (/^[A-Za-z_][A-Za-z0-9_]*\+?=/u.test(text)) {
      rest = rest.slice(1)
      continue
    }
    const name = commandName(text)
    if (KEYWORDS.has(name)) { rest = rest.slice(1); continue }
    const valueOptions = Object.hasOwn(WRAPPER_VALUE_OPTIONS, name) && !(name === 'timeout' && isPowerShell) ? WRAPPER_VALUE_OPTIONS[name] : undefined
    if (valueOptions !== undefined) {
      let index = 1
      while (index < rest.length && /^(-|[A-Za-z_][A-Za-z0-9_]*=)/u.test(rest[index]?.text ?? '')) index += valueOptions.includes(rest[index]?.text ?? '') ? 2 : 1
      // timeout 的第一個非選項引數是時間。
      rest = rest.slice(name === 'timeout' ? index + 1 : index)
      continue
    }
    return rest
  }
}

/** bash -c、pwsh -Command、cmd /c 的字串引數。回傳 undefined 表示不是這類呼叫。 */
function nestedCommand(name: string, args: Arg[]): { text: string; isPowerShell: boolean } | undefined {
  if (name === 'bash' || name === 'sh') {
    const index = args.findIndex(arg => /^-[a-z]*c$/u.test(arg.text))
    const script = index < 0 ? undefined : args[index + 1]
    return script === undefined ? undefined : { text: script.text, isPowerShell: false }
  }
  if (name === 'pwsh' || name === 'powershell') {
    for (let index = 1; index < args.length; index++) {
      const option = (args[index]?.text ?? '').toLowerCase()
      if (option === '-file' || option === '-f') return undefined
      if (option === '-c' || (option.length > 3 && '-command'.startsWith(option))) {
        const text = args.slice(index + 1).map(arg => arg.text).join(' ')
        return text === '' ? undefined : { text, isPowerShell: true }
      }
    }
    return undefined
  }
  if (name === 'cmd') {
    const index = args.findIndex(arg => /^\/{1,2}[ck]$/iu.test(arg.text))
    if (index < 0) return undefined
    // cmd 的反斜線是路徑字元，以不把它當跳脫字元的規則切段。
    return { text: args.slice(index + 1).map(arg => arg.text).join(' '), isPowerShell: true }
  }
  return undefined
}

// -login、-posix 與 -norc 這類單破折號的長選項沒有值。
const BASH_VALUE_OPTION = /^(?!-(?:login|posix|no[a-z]+)$)(?:[-+][a-z]*o[a-z]*|--rcfile|--init-file)$/u

/** 這個命令把標準輸入當命令執行時，回傳它的語法。 */
function stdinShell(name: string, args: Arg[]): { isPowerShell: boolean } | undefined {
  const rest = args.slice(1).map(arg => arg.text.toLowerCase())
  if (name === 'bash' || name === 'sh') {
    if (rest.some(text => /^-[a-z]*c$/u.test(text))) return undefined
    if (rest.includes('-s') || rest.includes('-')) return { isPowerShell: false }
    // -o 可以與其他旗標併寫（-euo pipefail、-eou pipefail），這些選項後面的值不是腳本檔。
    const hasScript = rest.some((text, index) => !text.startsWith('-') && !text.startsWith('+') && !BASH_VALUE_OPTION.test(rest[index - 1] ?? ''))
    return hasScript ? undefined : { isPowerShell: false }
  }
  if (name !== 'pwsh' && name !== 'powershell') return undefined
  const at = rest.findIndex(text => text === '-c' || text === '-f' || text === '-file' || (text.length > 3 && '-command'.startsWith(text)))
  if (at >= 0) return rest[at + 1] === '-' ? { isPowerShell: true } : undefined
  const hasScript = rest.some((text, index) => !text.startsWith('-') && !PWSH_VALUE_OPTIONS.has(rest[index - 1] ?? ''))
  return hasScript ? undefined : { isPowerShell: true }
}

function parseNested(text: string, isPowerShell: boolean, from: Context, report: Context): void {
  if (from.depth >= MAX_DEPTH) { report.isComplete = false; return }
  // 新行程沒有 pushd 的堆疊；前一個目錄只有 Bash 之間經 OLDPWD 傳遞。
  const previous = from.isPowerShell || isPowerShell ? undefined : from.previous
  const child: Context = { ...from, isPowerShell, depth: from.depth + 1, isComplete: true, stack: [], previous }
  new Scanner(text, child, true).run('')
  report.isComplete = report.isComplete && child.isComplete
}

/** 子 shell 內的目錄切換不影響外層，回傳還原目前狀態的函式。 */
function saveDirectory(context: Context): () => void {
  const { cwd, isDirectoryLost, stack, previous } = context
  const saved = [...stack]
  return () => Object.assign(context, { cwd, isDirectoryLost, stack: saved, previous })
}

function changeDirectory(name: string, args: Arg[], context: Context, isPiped: boolean): void {
  const target = args.slice(1).find(arg => !/^(-(path|literalpath|passthru|p|l|e)?|--|\/d)$/iu.test(arg.text))
  const current: Directory = { cwd: context.cwd, isDirectoryLost: context.isDirectoryLost }
  const { previous } = context
  const isPush = PUSH_DIRECTORY.has(name)
  if (args.slice(1).some(arg => PREVIOUS_DIRECTORY.test(arg.text))) {
    if (isPush) context.stack.push(current)
    Object.assign(context, previous ?? { cwd: undefined, isDirectoryLost: true })
    // PowerShell 連續 cd - 會繼續往前退，只推算一步。
    context.previous = context.isPowerShell ? undefined : current
    return
  }
  // PowerShell 的 cd + 依瀏覽紀錄前進，結果不推算。
  if (context.isPowerShell && args.slice(1).some(arg => arg.text === '+')) {
    Object.assign(context, { cwd: undefined, isDirectoryLost: true, previous: undefined })
    return
  }
  // PowerShell 的 Push-Location 是否計入 cd - 的紀錄不推算。
  context.previous = isPush && context.isPowerShell ? undefined : current
  if (isPush) {
    // Bash 的 pushd 不帶引數時對調目前目錄與堆疊頂端。
    if (target === undefined && !context.isPowerShell) {
      const top = context.stack.pop()
      if (top === undefined) { context.previous = previous; return }
      context.stack.push(current)
      Object.assign(context, top)
      return
    }
    context.stack.push(current)
    if (target === undefined && !isPiped) return
  }
  // 不帶引數的 cd 回到家目錄；PowerShell 由管線傳入目錄時視同變數。
  if (target === undefined) { Object.assign(context, { cwd: isPiped ? undefined : context.home, isDirectoryLost: false }); return }
  // pushd +1 輪替堆疊、pushd -n 不切換目錄，結果不推算。
  const isRotated = isPush && /^[+-](\d+|n)$/u.test(target.text)
  if (isRotated) context.stack = []
  context.cwd = target.hasVariable || isRotated ? undefined : resolvePath(target.text, current.cwd, context.home)
  // 相對路徑接在遺失的目錄後面，仍然是遺失的目錄。
  context.isDirectoryLost = isRotated || (!target.hasVariable && context.cwd === undefined && current.isDirectoryLost)
}

function leaveDirectory(args: Arg[], context: Context): void {
  // popd +1 之類的寫法輪替堆疊，結果不推算。
  const top = args.slice(1).some(arg => /^[+-](\d+|n)$/u.test(arg.text)) ? undefined : context.stack.pop()
  const current: Directory = { cwd: context.cwd, isDirectoryLost: context.isDirectoryLost }
  Object.assign(context, top ?? { cwd: undefined, isDirectoryLost: true })
  context.previous = context.isPowerShell ? undefined : current
}

function emitSegment(args: Arg[], hasRedirect: boolean, context: Context, isNested: boolean, pipeInput: Arg[]): StdinShell | undefined {
  const rest = stripPrefixes(args, context.isPowerShell)
  const first = rest[0]
  if (first === undefined) return undefined
  const name = first.hasVariable ? '' : commandName(first.text)
  context.segments.push({ args: rest, name, cwd: context.cwd, isDirectoryLost: context.isDirectoryLost, hasRedirect, isNested, isPowerShell: context.isPowerShell, pipeInput })

  if (CHANGE_DIRECTORY.has(name)) { changeDirectory(name, rest, context, context.isPowerShell && pipeInput.length > 0); return undefined }
  if (LEAVE_DIRECTORY.has(name)) { leaveDirectory(rest, context); return undefined }

  const inner = nestedCommand(name, rest)
  if (inner !== undefined) parseNested(inner.text, inner.isPowerShell, context, context)
  const shell = stdinShell(name, rest)
  return shell === undefined ? undefined : { ...shell, cwd: context.cwd, isDirectoryLost: context.isDirectoryLost }
}

export function parseCommand(tool: string, command: string, cwd: string | undefined, home: string): ParseResult {
  const context: Context = { isPowerShell: tool === 'PowerShell', home, depth: 0, segments: [], isComplete: true, cwd, isDirectoryLost: false, stack: [], previous: undefined }
  new Scanner(command, context, false).run('')
  return { segments: context.segments, isComplete: context.isComplete }
}
