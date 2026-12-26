export type Session = {
  id: string
  title: string
  cwd: string
  isRunning: boolean
  lastActivityAt: string
  link?: string
  pinned?: boolean
  // The session this one was started from, for a side session.
  startedBy?: string
  // A Claude Code process is held for it, idle or working; the process id.
  live?: boolean
  pid?: number
}

export type Section = { id: string; name: string; folders: string[] }

export type Config = { sections: Section[] }

export type Tab = 'projects' | 'activity'

// One line the list client draws. `key` says what the line is:
// `h:<section>`, `f:<section>:<folder>`, `s:<session>`, `a:<action>`, `x:<n>`.
export type Row = {
  key: string
  text: string
  right?: string
  indent: number
  dim?: boolean
  bold?: boolean
  accent?: boolean
  draggable?: boolean
  // A `+` drawn at the line's right edge; a click there starts a new chat.
  canAdd?: boolean
}

export type ListProps = { rows: Row[] }

export type ListMessage =
  | { type: 'click'; key: string; onAdd: boolean; events?: string[] }
  | { type: 'drop'; from: string; over: string; below: boolean; events?: string[] }
  | { type: 'trace'; events: string[] }

declare module 'claude-code' {
  interface PluginState {
    'codex-sidebar': {
      sessions: Shaped<Session[]>
      config: Shaped<Config>
      tab: Tab
      expanded: string[]
      collapsed: string[]
      seen: Shaped<Record<string, string>>
      selfId: string
      error: string
    }
  }
}
