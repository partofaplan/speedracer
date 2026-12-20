// Draws the app icon and writes it as a 1024-pixel PNG. Usage: swift make-icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let space = CGColorSpaceCreateDeviceRGB()
guard CommandLine.arguments.count > 1,
      let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.png>\n".utf8))
    exit(2)
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, a])!
}

// Background: the standard macOS icon shape, inset from the canvas edge.
let inset: CGFloat = 100
let tile = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.35))
context.addPath(tilePath)
context.setFillColor(color(20, 24, 48))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(tilePath)
context.clip()
let gradient = CGGradient(colorsSpace: space, colors: [color(34, 40, 92), color(16, 122, 138)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
context.restoreGState()

// A speech bubble with a tail at the lower left.
let bubble = CGRect(x: 250, y: 340, width: 524, height: 400)
let bubblePath = CGMutablePath()
bubblePath.addRoundedRect(in: bubble, cornerWidth: 110, cornerHeight: 110)
bubblePath.move(to: CGPoint(x: 330, y: 360))
bubblePath.addLine(to: CGPoint(x: 300, y: 250))
bubblePath.addLine(to: CGPoint(x: 450, y: 345))
bubblePath.closeSubpath()
context.addPath(bubblePath)
context.setFillColor(color(255, 255, 255, 0.96))
context.fillPath()

// A lightning bolt inside the bubble.
let bolt = CGMutablePath()
let points: [(CGFloat, CGFloat)] = [(548, 690), (430, 520), (506, 520), (476, 392), (598, 568), (520, 568)]
bolt.move(to: CGPoint(x: points[0].0, y: points[0].1))
for point in points.dropFirst() { bolt.addLine(to: CGPoint(x: point.0, y: point.1)) }
bolt.closeSubpath()
context.addPath(bolt)
context.setFillColor(color(18, 110, 130))
context.fillPath()

guard let image = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
