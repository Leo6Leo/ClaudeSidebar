import { expect, test } from 'claude-code/testing'

const PANE = {
  plugin: 'codex-sidebar',
  component: 'Pane',
  requestId: 'codex-sidebar',
  props: {
    title: 'Projects',
    isFocused: false,
    bodyColumns: 40,
    placement: 'dock',
    scroll: { offset: 0, bodyRows: 40 },
    view: {},
  },
} as const

const DEMO_SHOP = '/Users/me/code/demo-shop'
const now = new Date().toISOString()
const LIST = [
  {
    sessionId: 'local_a',
    title: 'Fix flicker',
    cwd: DEMO_SHOP,
    isRunning: true,
    lastActivityAt: now,
    link: 'claude://claude.ai/epitaxy/local_a',
  },
  {
    sessionId: 'local_b',
    title: 'Random repo',
    cwd: '/Users/me/elsewhere/newproj',
    isRunning: false,
    lastActivityAt: now,
    link: 'claude://claude.ai/epitaxy/local_b',
  },
]

function mockEngine(on: any, listReply = JSON.stringify(LIST), calls: string[] = []) {
  // Two sections saved from an earlier run; the mod starts with none.
  const store = new Map<string, unknown>([
    [
      'config',
      {
        sections: [
          { id: 'favorites', name: 'Favorites', folders: [DEMO_SHOP] },
          { id: 'school', name: 'School', folders: [] },
        ],
      },
    ],
  ])
  on('command.register', () => ({ value: { command: 'codex-sidebar' } }))
  on('ui.open', () => ({ value: { isPlaced: true } }))
  on('store.get', (_: unknown, e: any) => ({ value: store.get(e.key) }))
  on('store.set', (_: unknown, e: any) => {
    store.set(e.key, e.value)
    return { value: undefined }
  })
  on('clock.every', () => ({ value: {} }))
  on('env.get', () => ({ value: '/Users/me' }))
  on('mcp.call', (_: unknown, e: any) => (calls.push(e.tool), {
    value: {
      content: [
        {
          type: 'text',
          text: e.tool === 'list_sessions' ? listReply : JSON.stringify({ sessionId: 'local_self' }),
        },
      ],
      isError: false,
    },
  }))
  on('session.start', (_: unknown, e: any) => ({ cwd: e.cwd }))
  return store
}

async function rowsOf(ui: any): Promise<{ key: string }[]> {
  const client = await ui.find({ type: 'Client' })
  return client?.props?.props?.rows ?? client?.props?.rows ?? []
}

test('projects list holds sections, their folders, and others', async ($, on) => {
  mockEngine(on)
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const keys = (await rowsOf(ui)).map(r => r.key)
  expect(keys).toContain('h:favorites')
  expect(keys).toContain(`f:favorites:${DEMO_SHOP}`)
  expect(keys).toContain('f:__others:/Users/me/elsewhere/newproj')
  await ui.unmount()
})

test('dragging a folder onto another section moves it there', async ($, on) => {
  const store = mockEngine(on)
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  const keys = (await rowsOf(ui)).map(r => r.key)
  const from = keys.indexOf(`f:favorites:${DEMO_SHOP}`)
  const to = keys.indexOf('h:school')
  await ui.resize({ columns: 40, rows: keys.length })
  await ui.pointer({ type: 'down', x: 5, y: from, button: 'left' })
  await ui.pointer({ type: 'move', x: 5, y: to, button: 'left' })
  await ui.pointer({ type: 'up', x: 5, y: to, button: 'left' })

  const saved = store.get('config') as { sections: { id: string; folders: string[] }[] }
  expect(saved.sections.find(s => s.id === 'school')?.folders).toContain(DEMO_SHOP)
  expect(saved.sections.find(s => s.id === 'favorites')?.folders).not.toContain(DEMO_SHOP)
  await ui.unmount()
})

test('dropping on the gap after a section puts the folder last in it', async ($, on) => {
  const store = mockEngine(on)
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.post({ type: 'drop', from: `f:favorites:${DEMO_SHOP}`, over: 'x:school', below: true })

  const saved = store.get('config') as { sections: { id: string; folders: string[] }[] }
  expect(saved.sections.find(s => s.id === 'school')?.folders.at(-1)).toBe(DEMO_SHOP)
  await ui.unmount()
})

test('clicking a section header folds it', async ($, on) => {
  mockEngine(on)
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.post({ type: 'click', key: 'h:favorites', onAdd: false })
  const keys = (await rowsOf(ui)).map(r => r.key)
  expect(keys).toContain('h:favorites')
  expect(keys).not.toContain(`f:favorites:${DEMO_SHOP}`)
  await ui.unmount()
})

test('activity lists needs-attention and running groups', async ($, on) => {
  mockEngine(on)
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })

  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.press({ key: 'tab-activity' })
  const keys = (await rowsOf(ui)).map(r => r.key)
  expect(keys).toContain('a:attention')
  expect(keys).toContain('a:running')
  expect(keys).toContain('a:recent')
  expect(keys).toContain('s:local_a')
  expect(keys).toContain('s:local_b')
  await ui.unmount()
})

const SAVED = '/tmp/x/tool-results/mcp-ccd_session_mgmt-list_sessions-1-a.txt'

// Files in memory, and `list_sessions` answering as it does past the size limit.
function mockFiles(on: any, leader?: { owner: string; at: number }) {
  const files = new Map<string, string>([[SAVED, JSON.stringify(LIST)]])
  const removed: string[] = []
  const calls: string[] = []
  const writes: { path: string; text: string }[] = []
  mockEngine(on, `Error: Output has been saved to ${SAVED}`, calls)
  on('fs.read', (_: unknown, e: any) => {
    if (leader && e.path.endsWith('codex-sidebar-leader.json')) return { value: JSON.stringify(leader) }
    if (leader && e.path.endsWith('codex-sidebar-bridge.json'))
      return { value: JSON.stringify({ sessions: [{ ...LIST[0], id: 'local_shared', title: 'Shared' }], seen: {} }) }
    return { value: files.get(e.path) ?? '' }
  })
  on('fs.write', (_: unknown, e: any) => {
    files.set(e.path, e.text)
    writes.push({ path: e.path, text: e.text })
    return { value: undefined }
  })
  on('fs.remove', (_: unknown, e: any) => {
    removed.push(e.path)
    return { value: undefined }
  })
  return { files, removed, calls, writes }
}

async function startAndClose($: any) {
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.unmount()
}

const bridgeOf = (files: Map<string, string>) =>
  JSON.parse([...files].find(([path]) => path.endsWith('codex-sidebar-bridge.json'))?.[1] ?? '{}')

test('a saved session list is read, then deleted', async ($, on) => {
  const { files, removed } = mockFiles(on)
  await startAndClose($)
  expect(bridgeOf(files).sessions.map((s: any) => s.id)).toContain('local_a')
  // The test clock may run more refreshes; each deletes only its own saved file.
  expect([...new Set(removed)]).toEqual([SAVED])
})

test('while another session lists, this one only follows', async ($, on) => {
  const { files, calls } = mockFiles(on, { owner: 'other', at: Date.now() })
  await startAndClose($)
  expect(calls).not.toContain('list_sessions')
  expect(bridgeOf(files).sessions).toBe(undefined)
})

test('a leader gone quiet is replaced', async ($, on) => {
  const { files, calls } = mockFiles(on, { owner: 'other', at: Date.now() - 60000 })
  await startAndClose($)
  expect(calls).toContain('list_sessions')
  expect([...files.keys()].some(path => path.endsWith('codex-sidebar-leader.json'))).toBe(true)
})

test('a turn reports its start and end at once', async ($, on) => {
  const { writes } = mockFiles(on, { owner: 'other', at: Date.now() })
  const seen = () =>
    writes.filter(w => w.path.endsWith('codex-sidebar-live/local_self.json')).map(w => JSON.parse(w.text).isRunning)
  on('turn.start', (_: unknown, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', () => ({ text: '' }))
  await startAndClose($)
  await $.turn.start({ text: 'hi', turnId: 't1' })
  await $.turn.complete({ answer: 'done', durationMs: 1, isAborted: false, turnId: 't1', reason: 'answer' })
  const ui = await $.ui.mount({ ...PANE, surface: 'desktop' })
  await ui.unmount()
  expect(seen()).toEqual([true, false])
})
