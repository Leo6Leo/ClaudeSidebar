import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'

import type { Config, ListMessage, Row, Section, Session, Tab } from '../types'

const PANE = 'codex-sidebar'
// A session reports its own turns the moment they start and end (`reportTurn`);
// this timer only catches what no turn announces, such as a new title.
const REFRESH_MS = 10000
// With nothing running, the sessions are listed only this often.
const IDLE_REFRESH_MS = 60000
// The app's list lags a turn's start or end slightly; list once it has caught up.
const AFTER_TURN_MS = 1500
// What the app asks for (archive, rename, pin) is picked up sooner than that.
const COMMAND_MS = 4000
// How long the session that last listed the others keeps that job without
// doing it again; past this, another session's mod takes over.
const LEASE_MS = 25000
const SESSIONS_PER_FOLDER = 5
const RECENT_MS = 30 * 60000
const SCRATCH = '/scratch-workspaces/'
const NO_FOLDER = '(No folder)'
const OTHERS = '__others'
const SERVER = 'ccd_session_mgmt'
// Files shared with the standalone sidebar app, in ~/.claude/mods. `bridge`:
// the session list as this mod sees it, which the app reads. `commands`: where
// the app asks for archive / rename / pin. `results`: how those went.
// `debug`: why the last refresh failed. `leader`: which session's mod lists the
// sessions for all of them, and when it last did. `focus`: the session Claude's
// window shows focused, written apart from the bridge and more often, so the
// app's highlight follows a switch in Claude within a second. `search`: where
// the app's search box asks for a search of conversation contents, and
// `search-results`: the sessions that matched.
type FileName = 'debug' | 'bridge' | 'commands' | 'results' | 'leader' | 'focus' | 'search' | 'search-results'
let modsDir: string | undefined
async function file($: EngineInterface, name: FileName): Promise<string> {
  modsDir ??= `${(await $.env.get('HOME')) ?? ''}/.claude/mods`
  return `${modsDir}/codex-sidebar-${name}.json`
}
// One short-lived file per session whose turn just started or ended.
async function liveDir($: EngineInterface): Promise<string> {
  return (await file($, 'bridge')).replace(/bridge\.json$/, 'live')
}
const BRIDGE_SCHEMA = 4
const FOCUS_MS = 1000
// Checked four times a second: a search waits on this before it starts.
const SEARCH_POLL_MS = 250

// No sections until you make some; every folder starts under 其他 (Others).
const DEFAULT_CONFIG: Config = { sections: [] }

const sessions = atom({ plugin: 'codex-sidebar', key: 'sessions' } as const, [], {
  shape: 'sessions-1',
})
const config = atom({ plugin: 'codex-sidebar', key: 'config' } as const, DEFAULT_CONFIG, {
  shape: 'config-1',
})
const seen = atom({ plugin: 'codex-sidebar', key: 'seen' } as const, {}, { shape: 'seen-1' })
const tab = atom({ plugin: 'codex-sidebar', key: 'tab' } as const, 'projects' as Tab)
const expanded = atom({ plugin: 'codex-sidebar', key: 'expanded' } as const, [] as string[])
const collapsed = atom({ plugin: 'codex-sidebar', key: 'collapsed' } as const, [] as string[])
const selfId = atom({ plugin: 'codex-sidebar', key: 'selfId' } as const, '')
const error = atom({ plugin: 'codex-sidebar', key: 'error' } as const, '')

// Values kept across sessions, so every session's sidebar agrees.
const PERSISTED = { config: 'config', collapsed: 'collapsed', seen: 'seen' } as const

type Raw = {
  sessionId: string
  title?: string
  cwd?: string
  isRunning?: boolean
  isArchived?: boolean
  lastActivityAt?: string
  link?: string
  pinned?: boolean
  startedBy?: string
  // The app holds a Claude Code process for it (idle or working), and its id.
  live?: boolean
  pid?: number
}

type Attempt = { via: string; ok: boolean; text: string }

function toSession(raw: Raw): Session {
  return {
    id: raw.sessionId,
    title: raw.title || 'Untitled',
    cwd: raw.cwd ?? '',
    isRunning: raw.isRunning === true,
    lastActivityAt: raw.lastActivityAt ?? '',
    link: raw.link,
    pinned: raw.pinned === true,
    startedBy: raw.startedBy,
    live: raw.live === true,
    pid: typeof raw.pid === "number" ? raw.pid : undefined,
  }
}

// Requests the sidebar app leaves in the commands file; each runs once, by whichever
// session's mod reads it first, and its outcome goes back in the bridge.
type Command = {
  id: string
  action: 'archive' | 'rename' | 'pin'
  sessionId: string
  title?: string
  pinned?: boolean
  at: string
}

// `pending` while an archive waits on approval in session `askedIn`.
type CommandResult = { ok: boolean; text: string; at: string; pending?: boolean; askedIn?: string }

const COMMAND_TTL_MS = 5 * 60000

// Archiving goes through Claude's own permission check, as a tool call the
// model made would: Claude asks the person to approve it rather than the
// plugin deciding alone.
async function archiveWithApproval($: EngineInterface, sessionId: string): Promise<CommandResult> {
  const at = new Date().toISOString()
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const input: any = {
    tool: 'mcp__ccd_session_mgmt__archive_session',
    session_id: sessionId,
    reason: 'Archived from Claude Sidebar',
  }
  // @ts-ignore: a tool input built as a plain object makes the per-tool result type recurse
  const reply: { deny?: string; text?: string; isError?: boolean } = await $.tool.call(input)
  if (reply.deny) return { ok: false, text: reply.deny.slice(0, 300), at }
  return { ok: reply.isError !== true, text: (reply.text ?? '').slice(0, 300), at }
}

// Whether any request was run.
async function runCommands($: EngineInterface): Promise<boolean> {
  const text = await $.fs.read(await file($, 'commands')).catch(() => '')
  const commands = parse<{ commands?: Command[] }>(text)?.commands ?? []
  if (commands.length === 0) return false
  const done = ((await $.store.get('processedCommands')) as string[] | undefined) ?? []
  const fresh = commands.filter(
    c => !done.includes(c.id) && Date.now() - Date.parse(c.at) < COMMAND_TTL_MS,
  )
  if (fresh.length === 0) return false
  await $.store.set('processedCommands', [...done, ...fresh.map(c => c.id)].slice(-300))
  const failed = (err: unknown): CommandResult => ({
    ok: false,
    text: String(err).slice(0, 300),
    at: new Date().toISOString(),
  })
  for (const c of fresh) {
    if (c.action === 'archive') {
      // Say which session shows the approval, so the app can take the person there.
      await recordResult($, c.id, {
        ok: false,
        pending: true,
        askedIn: await read($, selfId),
        text: '',
        at: new Date().toISOString(),
      })
      // The approval can wait on the person for a while: don't hold the refresh loop.
      void archiveWithApproval($, c.sessionId)
        .catch(failed)
        .then(result => recordResult($, c.id, result))
      continue
    }
    try {
      const reply =
        c.action === 'rename'
          ? await $.mcp.call(SERVER, 'set_session_title', { session_id: c.sessionId, title: c.title ?? '' })
          : await $.mcp.call('ccd_sidebar', 'set_pinned', { session_id: c.sessionId, pinned: c.pinned === true })
      await recordResult($, c.id, { ok: !reply.isError, text: textOf(reply).slice(0, 300), at: new Date().toISOString() })
    } catch (err) {
      await recordResult($, c.id, failed(err))
    }
  }
  return true
}

async function recordResult($: EngineInterface, id: string, result: CommandResult) {
  const results = ((await $.store.get('commandResults')) as Record<string, CommandResult> | undefined) ?? {}
  results[id] = result
  const recent = Object.fromEntries(
    Object.entries(results).filter(([, r]) => Date.now() - Date.parse(r.at) < COMMAND_TTL_MS),
  )
  await $.store.set('commandResults', recent)
  // A file of its own: sessions still on an older copy of this mod rewrite the
  // bridge without results, but never touch this one.
  await $.fs.write(await file($, 'results'), JSON.stringify(recent)).catch(() => {})
}

function textOf(result: { content: { type: string }[] }): string {
  return result.content
    .filter(b => b.type === 'text')
    .map(b => (b as { text?: string }).text ?? '')
    .join('')
}

// A result past the engine's size limit comes back as an error naming the file
// it was saved to; read that file instead.
async function unwrap($: EngineInterface, text: string): Promise<string> {
  const saved = /Output has been saved to (\S+?\.txt)/.exec(text)?.[1]
  if (!saved) return text
  const full = await $.fs.read(saved).catch(() => undefined)
  if (full === undefined) return text
  // Nothing else reads this copy and nothing cleans it up: left behind, a
  // polled call fills the disk. Only files of the server this mod polls go.
  if (/\/tool-results\/mcp-ccd_session_mgmt-[^/]+\.txt$/.test(saved)) await $.fs.remove(saved).catch(() => {})
  return full
}

function parse<T>(text: string): T | undefined {
  try {
    return JSON.parse(text) as T
  } catch {
    return undefined
  }
}

async function callJson<T>(
  $: EngineInterface,
  tool: string,
  args: Record<string, unknown>,
  attempts: Attempt[],
): Promise<T | undefined> {
  try {
    const text = await unwrap($, textOf(await $.mcp.call(SERVER, tool, args)))
    const value = parse<T>(text)
    attempts.push({ via: `mcp.call ${tool}`, ok: value !== undefined, text: text.slice(0, 500) })
    return value
  } catch (err) {
    attempts.push({ via: `mcp.call ${tool}`, ok: false, text: String(err).slice(0, 500) })
    return undefined
  }
}

// Folders Claude knows without a recent session in them: its recent project
// folders and the places saved presets point at. Asked once a minute.
let foldersCache: { at: number; folders: string[] } = { at: 0, folders: [] }

async function knownFolders($: EngineInterface): Promise<string[]> {
  if (Date.now() - foldersCache.at < 60000) return foldersCache.folders
  foldersCache = { at: Date.now(), folders: foldersCache.folders }
  try {
    const text = textOf(await $.mcp.call('ccd_session', 'list_start_targets', {}))
    // The reply is a line of prose, then the JSON.
    const json = parse<{
      thisComputer?: { recentFolders?: string[] } | null
      presets?: { kind?: string; where?: string }[]
    }>(text.slice(text.indexOf('{')))
    const recent = json?.thisComputer?.recentFolders ?? []
    const presets = (json?.presets ?? []).filter(p => p.kind === 'local' && p.where).map(p => p.where as string)
    foldersCache.folders = [...new Set([...recent, ...presets])]
  } catch (err) {
    // Keep the last list; say why in the debug log.
    await $.fs.write(await file($, 'debug'), JSON.stringify({ knownFolders: String(err).slice(0, 500) })).catch(() => {})
  }
  return foldersCache.folders
}

// This copy of the mod, as the leader file names it.
const ME = `${Date.now()}-${Math.random().toString(36).slice(2)}`

type Marks = Record<string, string>

function latestMarks(a: Marks, b: Marks): Marks {
  const out = { ...a }
  for (const [id, at] of Object.entries(b)) if (!out[id] || at > out[id]) out[id] = at
  return out
}

type Leader = { owner?: string; at?: number; listedAt?: number }

// When this session last listed the others, and which listing it last took over.
let listedAt = 0
let followedAt = 0

// Tells the sidebar app at once that this session's turn started or ended, in
// a file of its own so sessions never overwrite each other's news.
let reports: Promise<void> = Promise.resolve()
let reportCount = 0
function reportTurn($: EngineInterface, isRunning: boolean) {
  const at = new Date().toISOString()
  const mine = ++reportCount
  reports = reports
    .then(async () => {
      let id = await read($, selfId)
      if (!id) {
        const self = await callJson<Raw>($, 'get_session', { session_id: 'self' }, [])
        if (!self?.sessionId) return
        id = self.sessionId
        await update($, selfId, () => self.sessionId)
      }
      const path = `${await liveDir($)}/${id}.json`
      await $.fs.write(path, JSON.stringify({ id, isRunning, at }))
      // Read within moments; the list carries the state from then on.
      $.clock.after(AFTER_TURN_MS, () => void refresh($, true))
      $.clock.after(10000, () => {
        if (mine === reportCount) void $.fs.remove(path).catch(() => {})
      })
    })
    .catch(() => {})
}

// Takes the list another session's mod wrote, when one is doing that job.
async function follow($: EngineInterface): Promise<boolean> {
  const leader = parse<Leader>(await $.fs.read(await file($, 'leader')).catch(() => ''))
  if (!leader?.owner || leader.owner === ME || Date.now() - (leader.at ?? 0) > LEASE_MS) return false
  if (leader.listedAt && leader.listedAt === followedAt) return true
  const shared = parse<{ sessions?: Session[]; seen?: Marks }>(await $.fs.read(await file($, 'bridge')).catch(() => ''))
  if (!Array.isArray(shared?.sessions)) return false
  const next = shared.sessions
  await update($, sessions, prev => (JSON.stringify(prev) === JSON.stringify(next) ? prev : next))
  await update($, seen, m => latestMarks(m, shared.seen ?? {}))
  await update($, error, () => '')
  if (!(await read($, selfId))) {
    const mine = await callJson<Raw>($, 'get_session', { session_id: 'self' }, [])
    if (mine?.sessionId) await update($, selfId, () => mine.sessionId)
  }
  followedAt = leader.listedAt ?? 0
  return true
}

// Nothing runs and the last list is recent: keep the job without listing.
async function rest($: EngineInterface): Promise<boolean> {
  if (Date.now() - listedAt >= IDLE_REFRESH_MS) return false
  if ((await read($, sessions)).some(s => s.isRunning)) return false
  const leader = parse<Leader>(await $.fs.read(await file($, 'leader')).catch(() => ''))
  if (leader?.owner !== ME) return false
  await $.fs.write(await file($, 'leader'), JSON.stringify({ owner: ME, at: Date.now(), listedAt })).catch(() => {})
  return true
}

async function checkCommands($: EngineInterface) {
  // Show what a rename or a pin changed without waiting for the next refresh.
  if (await runCommands($).catch(() => false)) await refresh($, true)
}

let refreshing = false

// `now` lists the sessions from here even while another session has the job.
async function refresh($: EngineInterface, now = false) {
  if (refreshing) return
  refreshing = true
  try {
    if (!now && ((await follow($).catch(() => false)) || (await rest($).catch(() => false)))) return
    await listSessions($)
  } finally {
    refreshing = false
  }
}

async function listSessions($: EngineInterface) {
  const attempts: Attempt[] = []
  const rows = await callJson<Raw[]>($, 'list_sessions', { limit: 150 }, attempts)
  if (!Array.isArray(rows)) {
    const last = attempts.at(-1)
    await update($, error, () => `读取会话失败：${(last?.text ?? '').slice(0, 160)}`)
    await $.fs.write(await file($, 'debug'), JSON.stringify({ attempts }, null, 2)).catch(() => {})
    return
  }
  await $.fs.write(await file($, 'leader'), JSON.stringify({ owner: ME, at: Date.now(), listedAt })).catch(() => {})
  const live = rows.filter(r => !r.isArchived)
  // list_sessions leaves out the session asking, so fetch this one each time.
  const mine = await callJson<Raw>($, 'get_session', { session_id: 'self' }, attempts)
  if (mine?.sessionId) {
    if ((await read($, selfId)) !== mine.sessionId) await update($, selfId, () => mine.sessionId)
    if (!live.some(r => r.sessionId === mine.sessionId)) live.push(mine)
  }
  const next = live.map(toSession)
  await update($, sessions, prev => (JSON.stringify(prev) === JSON.stringify(next) ? prev : next))
  await update($, error, () => '')

  // Marks made in other sessions are in the store, not in this one's state.
  const stored = ((await $.store.get(PERSISTED.seen)) as Marks | undefined) ?? {}
  await update($, seen, m => latestMarks(m, stored))

  // The first load counts everything as already seen, so only what finishes
  // from now on asks for attention.
  const marks = await read($, seen)
  if (Object.keys(marks).length === 0) {
    await saveSeen($, () => Object.fromEntries(next.map(s => [s.id, s.lastActivityAt])))
  }

  const bridge = {
    version: 1,
    // Raised whenever the bridge gains something; the app trusts the highest it
    // has seen lately over sessions still running an older copy of this mod.
    schema: BRIDGE_SCHEMA,
    updatedAt: new Date().toISOString(),
    sessions: next,
    config: await read($, config),
    seen: await read($, seen),
    commandResults: ((await $.store.get('commandResults')) as Record<string, CommandResult> | undefined) ?? {},
    folders: await knownFolders($),
  }
  await $.fs.write(await file($, 'bridge'), JSON.stringify(bridge)).catch(() => {})
  // Only now is there a new list for the others to take.
  listedAt = Date.now()
  await $.fs.write(await file($, 'leader'), JSON.stringify({ owner: ME, at: listedAt, listedAt })).catch(() => {})
}

type WindowLayout = {
  main_window?: { tab?: string; panes?: { kind?: string; session_id?: string; focused?: boolean }[] }
}

let lastFocus = { key: '', at: 0 }

async function writeFocus($: EngineInterface) {
  let focused: string | null = null
  let tab: string | null = null
  try {
    const text = textOf(await $.mcp.call('ccd_window', 'get_window_layout', {}))
    const layout = parse<WindowLayout>(text.slice(text.indexOf('{')))
    if (!layout) return
    tab = layout.main_window?.tab ?? null
    const pane = layout.main_window?.panes?.find(p => p.focused && p.kind === 'session')
    focused = tab === 'code' ? (pane?.session_id ?? null) : null
  } catch {
    return
  }
  // Rewritten when it changes, and every few seconds so the app can tell a
  // live answer from one left by a closed session.
  const key = `${focused}|${tab}`
  if (key === lastFocus.key && Date.now() - lastFocus.at < 3000) return
  lastFocus = { key, at: Date.now() }
  await $.fs.write(await file($, 'focus'), JSON.stringify({ focused, tab, updatedAt: new Date().toISOString() })).catch(() => {})
}

type SearchHit = { sessionId?: string; snippet?: string }

let searchingId = ''

// Runs the search the app last asked for, once: an answer already written for
// that request (by this or another session's copy of the mod) is left alone.
async function answerSearch($: EngineInterface) {
  const ask = parse<{ id?: string; query?: string }>(await $.fs.read(await file($, 'search')).catch(() => ''))
  const query = ask?.query?.trim() ?? ''
  if (!ask?.id || query.length < 2 || ask.id === searchingId) return
  const done = parse<{ id?: string }>(await $.fs.read(await file($, 'search-results')).catch(() => ''))
  if (done?.id === ask.id) return
  searchingId = ask.id
  let hits: { sessionId: string; snippet: string }[] = []
  let error: string | undefined
  try {
    const text = await unwrap($, textOf(await $.mcp.call(SERVER, 'search_session_transcripts', { query, limit: 30 })))
    // The reply is a line of prose, then the JSON.
    const json = parse<SearchHit[]>(text.slice(text.indexOf('[')))
    if (!json) error = text.slice(0, 200)
    hits = (json ?? []).filter(h => h.sessionId).map(h => ({ sessionId: h.sessionId as string, snippet: h.snippet ?? '' }))
  } catch (err) {
    error = String(err).slice(0, 200)
  }
  await $.fs.write(await file($, 'search-results'), JSON.stringify({ id: ask.id, query, hits, error })).catch(() => {})
}

async function persist($: EngineInterface, key: keyof typeof PERSISTED, value: unknown) {
  await $.store.set(PERSISTED[key], value)
}

async function saveConfig($: EngineInterface, fn: (c: Config) => Config) {
  await persist($, 'config', await update($, config, fn))
}

async function saveSeen($: EngineInterface, fn: (m: Record<string, string>) => Record<string, string>) {
  await persist($, 'seen', await update($, seen, fn))
}

async function markSeen($: EngineInterface, ids: string[]) {
  const all = await read($, sessions)
  const stamp = new Date().toISOString()
  await saveSeen($, m => {
    const out = { ...m }
    for (const id of ids) out[id] = all.find(s => s.id === id)?.lastActivityAt || stamp
    return out
  })
}

function folderKey(cwd: string) {
  if (cwd.includes(SCRATCH)) return NO_FOLDER
  // A worktree session belongs with the project it was cut from.
  const at = cwd.indexOf('/.claude/worktrees/')
  return at >= 0 ? cwd.slice(0, at) : cwd
}

function baseName(path: string) {
  if (path === NO_FOLDER) return 'No folder'
  return path.split('/').filter(Boolean).at(-1) ?? path
}

function ago(iso: string) {
  const ms = Date.now() - Date.parse(iso)
  if (!Number.isFinite(ms)) return ''
  const min = Math.floor(ms / 60000)
  if (min < 1) return 'now'
  if (min < 60) return `${min}m`
  const hr = Math.floor(min / 60)
  if (hr < 24) return `${hr}h`
  const day = Math.floor(hr / 24)
  if (day < 7) return `${day}d`
  return `${Math.floor(day / 7)}w`
}

function byRecency(a: Session, b: Session) {
  return Date.parse(b.lastActivityAt) - Date.parse(a.lastActivityAt)
}

function needsAttention(s: Session, marks: Record<string, string>, self: string) {
  if (s.isRunning || s.id === self) return false
  const mark = marks[s.id]
  return !mark || Date.parse(s.lastActivityAt) > Date.parse(mark)
}

// Places `folder` in `toSection` just before `beforeFolder` (or last); a null
// section takes it out of every section.
function placeFolder(c: Config, folder: string, toSection: string | null, beforeFolder?: string): Config {
  return {
    sections: c.sections.map(s => {
      const without = s.folders.filter(f => f !== folder)
      if (s.id !== toSection) return { ...s, folders: without }
      const at = beforeFolder ? without.indexOf(beforeFolder) : -1
      const folders = at < 0 ? [...without, folder] : [...without.slice(0, at), folder, ...without.slice(at)]
      return { ...s, folders }
    }),
  }
}

function placeSection(c: Config, id: string, beforeId: string, after: boolean): Config {
  const moving = c.sections.find(s => s.id === id)
  if (!moving || id === beforeId) return c
  const rest = c.sections.filter(s => s.id !== id)
  const at = rest.findIndex(s => s.id === beforeId)
  if (at < 0) return { sections: [...rest, moving] }
  const index = after ? at + 1 : at
  return { sections: [...rest.slice(0, index), moving, ...rest.slice(index)] }
}

type Layout = { sections: Section[]; byFolder: Map<string, Session[]> }

function layout(all: Session[], conf: Config): Layout {
  const byFolder = new Map<string, Session[]>()
  for (const s of all) {
    const key = folderKey(s.cwd)
    byFolder.set(key, [...(byFolder.get(key) ?? []), s])
  }
  const latest = (f: string) =>
    Math.max(0, ...(byFolder.get(f) ?? []).map(s => Date.parse(s.lastActivityAt) || 0))
  const assigned = new Set(conf.sections.flatMap(s => s.folders))
  const others: Section = {
    id: OTHERS,
    name: '其他',
    folders: [...byFolder.keys()]
      .filter(f => !assigned.has(f))
      .sort((a, b) => (a === NO_FOLDER ? 1 : b === NO_FOLDER ? -1 : latest(b) - latest(a))),
  }
  return { sections: [...conf.sections, others], byFolder }
}

function sessionRow(s: Session, indent: number, showFolder: boolean, flagged: boolean): Row {
  const where = showFolder ? `  ${baseName(folderKey(s.cwd))}` : ''
  return {
    key: `s:${s.id}`,
    text: `${s.isRunning ? '● ' : flagged ? '◆ ' : ''}${s.title}${where}`,
    right: ago(s.lastActivityAt),
    indent,
    accent: s.isRunning || flagged,
  }
}

function projectRows(view: Layout, open: string[], folded: string[], marks: Record<string, string>, self: string) {
  const rows: Row[] = []
  let previous = ''
  for (const section of view.sections) {
    if (section.id === OTHERS && section.folders.length === 0) continue
    const isFolded = folded.includes(section.id)
    // The gap after a section is its end: a folder dropped there goes last in it.
    if (previous) rows.push({ key: `x:${previous}`, text: '', indent: 0 })
    previous = section.id
    rows.push({
      key: `h:${section.id}`,
      text: `${isFolded ? '›' : '⌄'}  ${section.name}`,
      right: isFolded ? `${section.folders.length}` : '',
      indent: 1,
      dim: true,
      draggable: section.id !== OTHERS,
    })
    if (isFolded) continue
    if (section.folders.length === 0) {
      rows.push({ key: `e:${section.id}`, text: '拖文件夹到这里', indent: 4, dim: true })
    }
    for (const folder of section.folders) {
      const list = (view.byFolder.get(folder) ?? []).slice().sort(byRecency)
      const isOpen = open.includes(folder)
      const busy = list.some(s => s.isRunning)
      const flagged = list.some(s => needsAttention(s, marks, self))
      rows.push({
        key: `f:${section.id}:${folder}`,
        text: `${isOpen ? '▾' : '▸'} ${baseName(folder)}`,
        right: busy ? '●' : flagged ? '◆' : '',
        indent: 2,
        bold: isOpen,
        accent: busy || flagged,
        draggable: folder !== NO_FOLDER,
        canAdd: folder !== NO_FOLDER,
      })
      if (!isOpen) continue
      if (list.length === 0) rows.push({ key: `e:${folder}`, text: '没有会话', indent: 6, dim: true })
      for (const s of list.slice(0, SESSIONS_PER_FOLDER)) {
        rows.push(sessionRow(s, 6, false, needsAttention(s, marks, self)))
      }
      if (list.length > SESSIONS_PER_FOLDER) {
        rows.push({ key: `e:more:${folder}`, text: `还有 ${list.length - SESSIONS_PER_FOLDER} 个`, indent: 6, dim: true })
      }
    }
  }
  return rows
}

function activityRows(all: Session[], marks: Record<string, string>, self: string) {
  const attention = all.filter(s => needsAttention(s, marks, self)).sort(byRecency)
  const running = all.filter(s => s.isRunning).sort(byRecency)
  const rows: Row[] = []
  const group = (key: string, title: string, list: Session[], empty: string, right = '') => {
    if (rows.length) rows.push({ key: `x:${rows.length}`, text: '', indent: 0 })
    rows.push({ key, text: title, right, indent: 1, dim: true })
    if (list.length === 0) rows.push({ key: `e:${key}`, text: empty, indent: 3, dim: true })
    for (const s of list) rows.push(sessionRow(s, 3, true, needsAttention(s, marks, self)))
  }
  const recent = all
    .filter(s => !s.isRunning && Date.now() - Date.parse(s.lastActivityAt) < RECENT_MS)
    .sort(byRecency)
  group('a:attention', `需要你查看  ${attention.length || ''}`, attention, '都看过了', attention.length ? '全部已读' : '')
  group('a:running', '运行中', running, '没有正在运行的会话')
  group('a:recent', '最近 30 分钟停下的', recent, '无')
  return rows
}

async function openSession($: EngineInterface, id: string) {
  const s = (await read($, sessions)).find(x => x.id === id)
  if (!s?.link) return
  await markSeen($, [id])
  const { exitCode, stderr } = await $.process.run(['open', s.link])
  if (exitCode !== 0) await update($, error, () => `打不开会话：${stderr.slice(0, 120)}`)
}

// The app's own "New Claude Code Session Here" link, with the folder chosen.
async function newChat($: EngineInterface, folder: string) {
  const url = `claude://code/new?folder=${encodeURIComponent(folder)}&source=services`
  const { exitCode, stderr } = await $.process.run(['open', url])
  if (exitCode !== 0) await update($, error, () => `新建对话失败：${stderr.slice(0, 120)}`)
}

async function onClick($: EngineInterface, key: string, onAdd: boolean) {
  const [kind, ...rest] = key.split(':')
  const value = rest.join(':')
  if (kind === 's') return openSession($, value)
  if (kind === 'h') {
    const next = await update($, collapsed, xs =>
      xs.includes(value) ? xs.filter(x => x !== value) : [...xs, value],
    )
    return persist($, 'collapsed', next)
  }
  if (kind === 'f') {
    const folder = value.slice(value.indexOf(':') + 1)
    if (onAdd) return newChat($, folder)
    await update($, expanded, xs => (xs.includes(folder) ? xs.filter(x => x !== folder) : [...xs, folder]))
    return
  }
  if (key === 'a:attention') {
    const all = await read($, sessions)
    const marks = await read($, seen)
    const self = await read($, selfId)
    return markSeen($, all.filter(s => needsAttention(s, marks, self)).map(s => s.id))
  }
}

// Which section, and before which folder, a line stands for as a drop target.
function targetOf(key: string, view: Layout): { section: string; before?: string } | undefined {
  const [kind, ...rest] = key.split(':')
  const value = rest.join(':')
  if (kind === 'x') {
    return view.sections.some(s => s.id === value) ? { section: value } : undefined
  }
  if (kind === 'h' || kind === 'e') {
    const section = view.sections.find(s => s.id === value)
    if (section) return { section: section.id, before: section.folders[0] }
    // A note under a folder ("no sessions", "n more") stands just below that folder.
    const folder = value.replace(/^more:/, '')
    const owner = view.sections.find(s => s.folders.includes(folder))
    if (!owner) return undefined
    return { section: owner.id, before: owner.folders[owner.folders.indexOf(folder) + 1] }
  }
  if (kind === 'f') {
    const cut = value.indexOf(':')
    return { section: value.slice(0, cut), before: value.slice(cut + 1) }
  }
  if (kind === 's') {
    for (const [folder, list] of view.byFolder) {
      if (list.some(s => s.id === value)) {
        const section = view.sections.find(s => s.folders.includes(folder))
        return section ? { section: section.id, before: folder } : undefined
      }
    }
  }
  return undefined
}

// Applies a drop and says what it did, for the pointer log.
async function onDrop($: EngineInterface, from: string, over: string, below: boolean): Promise<string> {
  const view = layout(await read($, sessions), await read($, config))
  const [kind, ...rest] = from.split(':')
  const value = rest.join(':')
  const target = targetOf(over, view)
  if (!target) return `no target for ${over}`
  if (kind === 'h') {
    if (target.section === OTHERS) return 'sections stay above 其他'
    await saveConfig($, c => placeSection(c, value, target.section, below || over.startsWith('x:')))
    return `section ${value} -> near ${target.section}`
  }
  if (kind === 'f') {
    const folder = value.slice(value.indexOf(':') + 1)
    const section = target.section === OTHERS ? null : target.section
    // Dropped below its start, a folder lands after the line it was dropped on.
    const list = view.sections.find(s => s.id === target.section)?.folders ?? []
    const at = target.before ? list.indexOf(target.before) : -1
    const before = below && at >= 0 && over.startsWith('f:') ? list[at + 1] : target.before
    await saveConfig($, c => placeFolder(c, folder, section, before === folder ? undefined : before))
    return `folder ${baseName(folder)} -> ${target.section} before ${before ? baseName(before) : 'end'}`
  }
  return `not draggable: ${from}`
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const stored = (await $.store.get(PERSISTED.config)) as Config | undefined
    if (stored?.sections) await update($, config, () => stored)
    const folded = (await $.store.get(PERSISTED.collapsed)) as string[] | undefined
    if (Array.isArray(folded)) await update($, collapsed, () => folded)
    const marks = (await $.store.get(PERSISTED.seen)) as Record<string, string> | undefined
    if (marks && typeof marks === 'object') await update($, seen, () => marks)

    await $.command.register({
      name: 'codex-sidebar',
      description: 'Open the Codex-style project sidebar',
    })
    await runCommands($).catch(() => {})
    await refresh($)
    // The standalone Claude Sidebar app shows this now; the pane opens only on /codex-sidebar.
    $.clock.every(REFRESH_MS, () => void refresh($))
    $.clock.every(COMMAND_MS, () => void checkCommands($))
    $.clock.every(FOCUS_MS, () => void writeFocus($))
    $.clock.every(SEARCH_POLL_MS, () => void answerSearch($))

    return next(e)
  })

  on('command.run', { command: 'codex-sidebar' }, async $ => {
    await $.ui.open({ id: PANE, title: 'Projects' })
    void refresh($)

    return { text: 'Projects sidebar opened.' }
  })

  // Typing in a session means its latest result has been seen.
  on('prompt.submit', async ($, e, next) => {
    const self = await read($, selfId)
    if (self) void markSeen($, [self])
    return next(e)
  })

  on('turn.start', ($, e, next) => {
    if (e.agentId === undefined) reportTurn($, true)
    return next(e)
  })

  on('turn.complete', ($, e, next) => {
    if (e.agentId === undefined) reportTurn($, false)
    return next(e)
  })

  on('ui.message', { element: 'list' }, async ($, e) => {
    const message = e.data as ListMessage
    if (message.type === 'click') await onClick($, message.key, message.onAdd)
    if (message.type === 'drop') await onDrop($, message.from, message.over, message.below)
    return {}
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const els = $.ui.resolve(e)
    const { Box, Text, Button } = els
    const Client = 'Client' in els ? els.Client : undefined
    const all = await read($, sessions)
    const conf = await read($, config)
    const current = await read($, tab)
    const open = await read($, expanded)
    const folded = await read($, collapsed)
    const marks = await read($, seen)
    const self = await read($, selfId)
    const err = await read($, error)

    const attention = all.filter(s => needsAttention(s, marks, self)).length
    const running = all.filter(s => s.isRunning).length
    const rows =
      current === 'activity'
        ? activityRows(all, marks, self)
        : projectRows(layout(all, conf), open, folded, marks, self)

    const tabButton = (id: Tab, label: string, badge: number) => (
      <Button key={`tab-${id}`} plain dimColor={current !== id} onPress={() => update($, tab, () => id)}>
        <Text weight={current === id ? 'semibold' : undefined}>{label}</Text>
        {badge ? <Text color="claude">{` ${badge}`}</Text> : ''}
      </Button>
    )

    return (
      <Box flexDirection="column" gap={1}>
        <Box flexDirection="row" gap={3} paddingX={1}>
          {tabButton('projects', '项目', 0)}
          {tabButton('activity', 'Activity', attention + running)}
        </Box>
        {err ? (
          <Box paddingX={1}>
            <Text color="error" wrap="truncate-end">
              {err}
            </Text>
          </Box>
        ) : null}
        {Client ? (
          <Client key="list" module="./list-client.tsx" props={{ rows }} width="100%" height={rows.length} />
        ) : (
          <Box paddingX={1}>
            <Text dimColor>这个面板需要在桌面端或终端里使用</Text>
          </Box>
        )}
      </Box>
    )
  })
}
