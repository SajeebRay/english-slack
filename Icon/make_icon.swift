// Draws the English Slack app icon (original artwork) to Icon/icon_1024.png
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon shape: rounded square with margin
let inset: CGFloat = 100
let tile = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

// soft drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(tilePath); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()

// background gradient: indigo -> teal
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
let colors = [NSColor(red: 0.27, green: 0.20, blue: 0.75, alpha: 1).cgColor,
              NSColor(red: 0.10, green: 0.62, blue: 0.72, alpha: 1).cgColor] as CFArray
let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
// subtle top highlight
ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
ctx.fillEllipse(in: CGRect(x: tile.minX - 150, y: tile.midY + 40, width: tile.width + 300, height: 500))
ctx.restoreGState()

// speech bubble
let bubble = CGRect(x: 205, y: 395, width: 614, height: 380)
let bubblePath = CGMutablePath()
bubblePath.addRoundedRect(in: bubble, cornerWidth: 110, cornerHeight: 110)
bubblePath.move(to: CGPoint(x: 300, y: 410))
bubblePath.addLine(to: CGPoint(x: 255, y: 320))
bubblePath.addLine(to: CGPoint(x: 400, y: 400))
bubblePath.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: NSColor.black.withAlphaComponent(0.25).cgColor)
ctx.addPath(bubblePath); ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
ctx.restoreGState()

func draw(_ text: String, font: NSFont, color: NSColor, center: CGPoint, kern: CGFloat = 0) {
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern]
    let s = NSAttributedString(string: text, attributes: attrs)
    let b = s.size()
    s.draw(at: CGPoint(x: center.x - b.width / 2, y: center.y - b.height / 2))
}

let jp = NSFont(name: "HiraginoSans-W7", size: 210) ?? NSFont.boldSystemFont(ofSize: 210)
let latin = NSFont.systemFont(ofSize: 220, weight: .heavy)
let mid = bubble.midY + 4
draw("あ", font: jp, color: NSColor(red: 0.85, green: 0.25, blue: 0.45, alpha: 1), center: CGPoint(x: 345, y: mid))
draw("→", font: NSFont.systemFont(ofSize: 150, weight: .bold), color: NSColor(white: 0.55, alpha: 1), center: CGPoint(x: 512, y: mid + 8))
draw("A", font: latin, color: NSColor(red: 0.27, green: 0.20, blue: 0.75, alpha: 1), center: CGPoint(x: 680, y: mid))

// ENGLISH label
draw("ENGLISH", font: NSFont.systemFont(ofSize: 132, weight: .black), color: .white,
     center: CGPoint(x: size / 2, y: 228), kern: 6)

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
