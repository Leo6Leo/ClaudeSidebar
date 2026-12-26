import SwiftUI

/// The right-click menu of a session row, drawn by the sidebar so that a
/// single key runs an item: A archives, R renames, C copies the link.
struct RowMenuOverlay: View {
    @EnvironmentObject var store: SidebarStore
    let session: Session
    /// Where the click was, in window points from the top left.
    let point: CGPoint
    @State private var size: CGSize = .zero
    @State private var highlighted: String?
    @FocusState private var focused: Bool

    var body: some View {
        let groups = store.actions(for: session)
        let flat = groups.flatMap { $0 }
        GeometryReader { g in
            let origin = g.frame(in: .global).origin
            let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            // Kept inside the panel: shifted left at the edge, opened upward near the bottom.
            let x = min(max(6, local.x), max(6, g.size.width - size.width - 6))
            let y = local.y + size.height + 6 > g.size.height ? max(6, local.y - size.height) : local.y
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.001)
                    .onTapGesture { store.closeRowMenu() }
                card(groups)
                    .background(GeometryReader { c in
                        Color.clear.onAppear { size = c.size }.onChange(of: c.size) { _, s in size = s }
                    })
                    .offset(x: x, y: y)
                    .opacity(size == .zero ? 0 : 1)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress { press in
            if press.key == .escape { store.closeRowMenu(); return .handled }
            if press.key == .upArrow || press.key == .downArrow {
                let index = flat.firstIndex { $0.id == highlighted }
                let step = press.key == .downArrow ? 1 : -1
                let next = index.map { ($0 + step + flat.count) % flat.count } ?? (step > 0 ? 0 : flat.count - 1)
                highlighted = flat[next].id
                return .handled
            }
            if press.key == .return, let action = flat.first(where: { $0.id == highlighted }) {
                run(action); return .handled
            }
            guard press.modifiers.isEmpty, let c = press.characters.lowercased().first,
                  let action = flat.first(where: { $0.key == c })
            else { return .ignored }
            run(action)
            return .handled
        }
    }

    private func run(_ action: SessionAction) {
        action.run()
        store.closeRowMenu()
    }

    private func card(_ groups: [[SessionAction]]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(groups.indices, id: \.self) { i in
                if i > 0 {
                    Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5).padding(.vertical, 4).padding(.horizontal, 6)
                }
                ForEach(groups[i]) { action in item(action) }
            }
        }
        .padding(5)
        .fixedSize()
        .background(Theme.background.opacity(GlassPanel.veil))
        .clipShape(shape)
        .background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }

    private func item(_ action: SessionAction) -> some View {
        let on = highlighted == action.id
        return HStack(spacing: 18) {
            Text(action.title)
                .font(.system(size: 13))
                .foregroundStyle(on ? Color.white : Theme.text)
            Spacer(minLength: 0)
            if let key = action.key {
                Text(String(key).uppercased())
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(on ? Color.white.opacity(0.85) : Theme.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .frame(minWidth: 170, minHeight: 24, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { highlighted = action.id } else if highlighted == action.id { highlighted = nil }
        }
        .onTapGesture { run(action) }
    }
}
