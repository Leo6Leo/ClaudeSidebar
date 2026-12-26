import AppKit
import SwiftUI

/// Colors and sizes taken from Codex's sidebar.
enum Theme {
    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static let background = dynamic(light: NSColor(white: 0.965, alpha: 1), dark: NSColor(white: 0.115, alpha: 1))
    static let text = dynamic(light: NSColor(white: 0.17, alpha: 1), dark: NSColor(white: 0.92, alpha: 1))
    static let secondary = dynamic(light: NSColor(white: 0.55, alpha: 1), dark: NSColor(white: 0.58, alpha: 1))
    static let tertiary = dynamic(light: NSColor(white: 0.63, alpha: 1), dark: NSColor(white: 0.46, alpha: 1))
    static let icon = dynamic(light: NSColor(white: 0.36, alpha: 1), dark: NSColor(white: 0.72, alpha: 1))

    static let hover = dynamic(light: NSColor(white: 0, alpha: 0.04), dark: NSColor(white: 1, alpha: 0.055))
    static let selected = dynamic(light: NSColor(white: 0, alpha: 0.058), dark: NSColor(white: 1, alpha: 0.085))
    static let pressed = dynamic(light: NSColor(white: 0, alpha: 0.085), dark: NSColor(white: 1, alpha: 0.12))
    static let dropTarget = Color.accentColor.opacity(0.13)

    static let fontSize: CGFloat = 14
    static let sectionFontSize: CGFloat = 13
    static let rowHeight: CGFloat = 31
    static let rowRadius: CGFloat = 8
    static let rowPadding: CGFloat = 8
    static let iconWidth: CGFloat = 16
    static let iconGap: CGFloat = 8
    /// Where a folder's name starts, so its sessions line up under it.
    static var childIndent: CGFloat { iconWidth + iconGap }

    static let hoverFade = Animation.easeOut(duration: 0.1)
    static let disclose = Animation.spring(response: 0.28, dampingFraction: 0.9)
}

/// Codex's outline folder, closed or open, drawn on a 24-point grid.
struct FolderIcon: View {
    var isOpen: Bool
    var size: CGFloat = 15

    var body: some View {
        (isOpen ? AnyShape(OpenFolderShape()) : AnyShape(ClosedFolderShape()))
            .stroke(Theme.icon, style: StrokeStyle(lineWidth: 1.7 * 24 / 24 * size / 15, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .frame(width: Theme.iconWidth)
    }
}

private extension CGPoint {
    func scaled(_ r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + x / 24 * r.width, y: r.minY + y / 24 * r.height)
    }
}

private struct ClosedFolderShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).scaled(r) }
        p.move(to: P(4, 20))
        p.addLine(to: P(20, 20))
        p.addQuadCurve(to: P(22, 18), control: P(22, 20))
        p.addLine(to: P(22, 8.5))
        p.addQuadCurve(to: P(20, 6.5), control: P(22, 6.5))
        p.addLine(to: P(12.1, 6.5))
        p.addQuadCurve(to: P(10.4, 5.6), control: P(11, 6.5))
        p.addLine(to: P(9.6, 4.4))
        p.addQuadCurve(to: P(7.9, 3.5), control: P(9, 3.5))
        p.addLine(to: P(4, 3.5))
        p.addQuadCurve(to: P(2, 5.5), control: P(2, 3.5))
        p.addLine(to: P(2, 18))
        p.addQuadCurve(to: P(4, 20), control: P(2, 20))
        p.closeSubpath()
        p.move(to: P(2, 10))
        p.addLine(to: P(22, 10))
        return p
    }
}

private struct OpenFolderShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).scaled(r) }
        p.move(to: P(5.6, 14.2))
        p.addLine(to: P(7.3, 11))
        p.addQuadCurve(to: P(9.1, 10), control: P(7.8, 10))
        p.addLine(to: P(20.2, 10))
        p.addQuadCurve(to: P(21.9, 12.4), control: P(22.4, 10.3))
        p.addLine(to: P(20.4, 18.5))
        p.addQuadCurve(to: P(18.4, 20), control: P(20, 20))
        p.addLine(to: P(4, 20))
        p.addQuadCurve(to: P(2, 18), control: P(2, 20))
        p.addLine(to: P(2, 5.5))
        p.addQuadCurve(to: P(4, 3.5), control: P(2, 3.5))
        p.addLine(to: P(7.9, 3.5))
        p.addQuadCurve(to: P(9.6, 4.4), control: P(9, 3.5))
        p.addLine(to: P(10.4, 5.6))
        p.addQuadCurve(to: P(12.1, 6.5), control: P(11, 6.5))
        p.addLine(to: P(18, 6.5))
        p.addQuadCurve(to: P(20, 8.5), control: P(20, 6.5))
        p.addLine(to: P(20, 10))
        return p
    }
}

/// One line of text that fades out at the trailing edge when it does not fit,
/// the way Codex cuts long titles, instead of an ellipsis.
struct FadingText: View {
    let text: String
    var color: Color = Theme.text
    var weight: Font.Weight = .regular
    @State private var textWidth: CGFloat = 0
    @State private var boxWidth: CGFloat = 0

    var body: some View {
        Text(text)
            .font(.system(size: Theme.fontSize, weight: weight))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .background(GeometryReader { g in
                Color.clear.onAppear { textWidth = g.size.width }.onChange(of: g.size.width) { _, w in textWidth = w }
            })
            // minWidth 0 lets the box shrink below the text, so a long title never widens the row.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { g in
                Color.clear.onAppear { boxWidth = g.size.width }.onChange(of: g.size.width) { _, w in boxWidth = w }
            })
            .clipped()
            .mask {
                if textWidth > boxWidth + 0.5 {
                    LinearGradient(
                        stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, 1 - 28 / max(boxWidth, 1))), .init(color: .clear, location: 1)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                } else {
                    Rectangle()
                }
            }
    }
}

/// A small icon button that appears on row hover (… menus, compose).
struct HoverIconButton: View {
    let systemName: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.icon)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

extension AnyTransition {
    /// Rows appearing under a folder or section: they fade in once the space has
    /// opened, and fade out at once on collapse, so they never slide over the row above.
    static var disclosure: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.06)),
            removal: .opacity.animation(.easeOut(duration: 0.06))
        )
    }
}

/// The sidebar's body: a floating Liquid Glass panel with one even corner
/// radius, on a window that is otherwise transparent.
struct GlassPanel: ViewModifier {
    static let radius: CGFloat = 18
    /// How much of the sidebar's own color lies over the glass. Glass alone
    /// takes the color of what is behind it, so dark content behind would sink
    /// dark text into it; this keeps the text on the theme's surface.
    static let veil: CGFloat = 0.72

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .background(Theme.background.opacity(Self.veil))
                .clipShape(shape)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}
