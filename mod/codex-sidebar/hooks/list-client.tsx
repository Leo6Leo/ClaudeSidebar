import type { ClientModule, ClientPointerEvent, ClientSurface } from 'claude-code'

import type { ListMessage, ListProps, Row } from '../types'

// Draws the sidebar's lines, one row each, and turns the pointer into clicks
// and drags: a press and release on one line is a click, a press that moves
// to another line drags the line it started on (folders and section headers).

type Drag = { from: number; over: number; below: boolean }
type State = { hover?: number; down?: { row: number; x: number }; drag?: Drag; ready?: true }

const ADD_COLUMNS = 3
// Translucent grays read the same on light and dark themes.
const HOVER_BG = 'rgba(128, 128, 128, 0.12)'
const DROP_BG = 'rgba(128, 128, 128, 0.28)'

// The pointer listener is set once; it reads the newest props and surface here.
let latest: { props: ListProps; surface: ClientSurface<State> } | undefined

function rowAt(y: number) {
  const rows = latest?.props.rows ?? []
  return y >= 0 && y < rows.length ? y : undefined
}

function set(patch: Partial<State>) {
  if (!latest) return
  const { surface } = latest
  surface.setState({ ...(surface.state ?? {}), ...patch })
}

function send(message: ListMessage) {
  latest?.surface.post(message)
}

// The last pointer events, sent with each release so a drag that does nothing
// can be read back from the hooks module's debug log.
const trace: string[] = []

function onPointer(e: ClientPointerEvent) {
  if (!latest) return
  const { props, surface } = latest
  const state = surface.state ?? {}
  const y = Math.floor(e.y)
  const row = rowAt(y)
  trace.push(`${e.type} x=${e.x} y=${e.y} b=${e.button ?? '-'} rows=${surface.rows}/${props.rows.length}`)
  if (trace.length > 40) trace.shift()

  if (e.type === 'leave') return set({ hover: undefined })
  if (e.type === 'down' && e.button !== 'right' && row !== undefined) {
    return set({ down: { row, x: e.x }, drag: undefined })
  }
  if (e.type === 'move') {
    // Some surfaces report no button on a held move: a press not yet released is enough.
    if (state.down) {
      const from = props.rows[state.down.row]
      if (!from?.draggable) return
      const over = Math.max(0, Math.min(props.rows.length - 1, y))
      if (over === state.down.row && !state.drag) return
      return set({ drag: { from: state.down.row, over, below: false } })
    }
    if (row !== state.hover) set({ hover: row })
    return
  }
  if (e.type === 'up') {
    const { down, drag } = state
    set({ down: undefined, drag: undefined })
    // One post per frame wins, so the trace rides on whatever this release sends.
    const events = trace.slice()
    if (drag) {
      const from = props.rows[drag.from]
      const over = props.rows[drag.over]
      if (from && over && from.key !== over.key) {
        return send({ type: 'drop', from: from.key, over: over.key, below: drag.over > drag.from, events })
      }
    } else if (down && row !== undefined && row === down.row) {
      const hit = props.rows[row]
      if (hit) {
        const onAdd = hit.canAdd === true && e.x >= surface.columns - ADD_COLUMNS
        return send({ type: 'click', key: hit.key, onAdd, events })
      }
    }
    send({ type: 'trace', events })
  }
}

const List: ClientModule<ListProps, State> = (props, surface) => {
  latest = { props, surface }
  if (!surface.state?.ready) {
    surface.onPointer(onPointer)
    surface.setState({ ready: true })
  }
  const { Box, Text } = surface.elements
  const state = surface.state ?? {}
  const drag = state.drag
  const dragged = drag ? props.rows[drag.from] : undefined

  return (
    <Box flexDirection="column" width="100%">
      {props.rows.map((row: Row, i: number) => {
        const isDragged = drag?.from === i
        const isTarget = drag !== undefined && drag.over === i && drag.from !== i
        const isHover = !drag && state.hover === i && !row.key.startsWith('x:')
        const showAdd = row.canAdd && (isHover || row.accent)
        return (
          <Box
            flexDirection="row"
            justifyContent="space-between"
            width="100%"
            height={1}
            paddingLeft={row.indent}
            paddingRight={1}
            backgroundColor={isTarget ? DROP_BG : isHover ? HOVER_BG : undefined}
          >
            <Text
              wrap="truncate-end"
              dimColor={row.dim || isDragged}
              weight={row.bold ? 'semibold' : undefined}
            >
              {isTarget && dragged ? `↳ ${row.text || '放到这里'}` : row.text}
            </Text>
            <Text dimColor={!row.accent} color={row.accent ? 'claude' : undefined}>
              {showAdd ? ' + ' : row.right ?? ''}
            </Text>
          </Box>
        )
      })}
    </Box>
  )
}

export default List
