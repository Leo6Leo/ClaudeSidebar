// Draws the app icon at 1024 px, in its light or dark palette:
//   swift icon/make-icon.swift light icon/icon-light-1024.png
//   swift icon/make-icon.swift dark icon/icon-dark-1024.png
// A tile holding a sidebar of three sessions, their dots in the colors
// Activity uses (needs a look, running, stopped), beside a faint main window.
import AppKit

let dark = CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "dark"
let out = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "icon-\(dark ? "dark" : "light")-1024.png"

let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
// Top-left origin, like the sketch.
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
func gray(_ white: CGFloat, _ a: CGFloat) -> CGColor { CGColor(gray: white, alpha: a) }
/// White over the dark tile, black over the light one.
func ink(_ onDark: CGFloat, _ onLight: CGFloat) -> CGColor { dark ? gray(1, onDark) : gray(0, onLight) }
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}
func fill(_ r: CGRect, _ radius: CGFloat, _ color: CGColor) {
    ctx.addPath(rounded(r, radius)); ctx.setFillColor(color); ctx.fillPath()
}
func stroke(_ r: CGRect, _ radius: CGFloat, _ color: CGColor, _ width: CGFloat) {
    ctx.addPath(rounded(r.insetBy(dx: width / 2, dy: width / 2), radius - width / 2))
    ctx.setStrokeColor(color); ctx.setLineWidth(width); ctx.strokePath()
}
func gradient(_ top: UInt32, _ bottom: UInt32, in r: CGRect, radius: CGFloat) {
    ctx.saveGState()
    ctx.addPath(rounded(r, radius)); ctx.clip()
    let g = CGGradient(colorsSpace: space, colors: [rgb(top), rgb(bottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: r.minY), end: CGPoint(x: 0, y: r.maxY), options: [])
    ctx.restoreGState()
}
let space = CGColorSpaceCreateDeviceRGB()

// The tile, on the macOS icon grid: 824 pt with a soft shadow under it.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: gray(0, dark ? 0.35 : 0.22))
fill(tile, 186, rgb(dark ? 0x1B1C20 : 0xF2F2F4))
ctx.restoreGState()
gradient(dark ? 0x34363E : 0xFCFCFD, dark ? 0x16171A : 0xE4E5EA, in: tile, radius: 186)
// A warm glow behind the sidebar, so the panel has something to sit on.
ctx.saveGState()
ctx.addPath(rounded(tile, 186)); ctx.clip()
let glow = CGGradient(colorsSpace: space, colors: [rgb(0xFF9F0A, dark ? 0.30 : 0.22), rgb(0xFF9F0A, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 300, y: 560), startRadius: 0,
                       endCenter: CGPoint(x: 300, y: 560), endRadius: 420, options: [])
ctx.restoreGState()
stroke(tile, 186, ink(0.10, 0.08), 3)

// The main window it docks to: faint, on the right.
let window = CGRect(x: 508, y: 232, width: 318, height: 560)
fill(window, 52, gray(1, dark ? 0.045 : 0.55))
stroke(window, 52, ink(0.10, 0.09), 3)
for (i, w) in [190.0, 230.0, 150.0].enumerated() {
    fill(CGRect(x: 552, y: 300 + CGFloat(i) * 62, width: w, height: 22), 11, ink(0.10, 0.09))
}

// The sidebar: a panel a little taller than the window and over its edge.
let panel = CGRect(x: 182, y: 196, width: 356, height: 632)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: dark ? 30 : 34, color: gray(0, dark ? 0.45 : 0.20))
fill(panel, 64, rgb(dark ? 0x3A3C45 : 0xFFFFFF))
ctx.restoreGState()
gradient(dark ? 0x565963 : 0xFFFFFF, dark ? 0x2E3037 : 0xF3F4F7, in: panel, radius: 64)
stroke(panel, 64, ink(0.22, 0.10), dark ? 4 : 3)

// Three sessions; the middle one is the one open.
let dots: [UInt32] = [0x3B8BFF, 0xFF9F0A, 0x30D158]
let widths: [CGFloat] = [150, 158, 116]
for i in 0..<3 {
    let y = 322 + CGFloat(i) * 148
    if i == 1 { fill(CGRect(x: 208, y: y - 22, width: 304, height: 128), 34, ink(0.13, 0.065)) }
    let center = CGPoint(x: 268, y: y + 42)
    if i == 1 {
        // The running one's ring, as in Activity.
        ctx.setStrokeColor(rgb(dots[i], 0.45)); ctx.setLineWidth(7)
        ctx.strokeEllipse(in: CGRect(x: center.x - 44, y: center.y - 44, width: 88, height: 88))
    }
    ctx.setFillColor(rgb(dots[i]))
    ctx.fillEllipse(in: CGRect(x: center.x - 28, y: center.y - 28, width: 56, height: 56))
    let bar = dark ? gray(1, i == 1 ? 0.92 : 0.6) : gray(0.12, i == 1 ? 0.82 : 0.32)
    fill(CGRect(x: 330, y: y + 26, width: widths[i], height: 32), 16, bar)
}

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
