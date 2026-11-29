// Draws the app icon: swift tools/make-icon.swift <out.png>
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Lime tile with near-black faders, the colours of enricofranke.com.
let ink = NSColor(red: 0.047, green: 0.047, blue: 0.043, alpha: 1)
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
NSGradient(colors: [NSColor(red: 0.83, green: 0.92, blue: 0.24, alpha: 1),
                    NSColor(red: 0.71, green: 0.82, blue: 0.09, alpha: 1)])!.draw(in: shape, angle: -90)

// Three mixer faders at different heights.
let knobs: [CGFloat] = [0.70, 0.32, 0.55]
let trackHeight: CGFloat = 470
let trackBottom = tile.midY - trackHeight / 2
for (index, level) in knobs.enumerated() {
    let x = tile.minX + tile.width * (0.27 + 0.23 * CGFloat(index))
    ink.withAlphaComponent(0.26).setFill()
    NSBezierPath(roundedRect: NSRect(x: x - 14, y: trackBottom, width: 28, height: trackHeight),
                 xRadius: 14, yRadius: 14).fill()
    ink.setFill()
    let y = trackBottom + trackHeight * level
    NSBezierPath(roundedRect: NSRect(x: x - 62, y: y - 38, width: 124, height: 76),
                 xRadius: 30, yRadius: 30).fill()
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
