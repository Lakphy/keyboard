import AppKit

// Regenerate with xcrun swift Packaging/DMG/Background.swift.
// Coordinates match the two Finder icon centres in Layout.py.
let size = NSSize(width: 620, height: 330)
let bounds = NSRect(origin: .zero, size: size)
let image = NSImage(size: size)

func rgb(_ value: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1)
}

func caption(_ title: String, centerY: CGFloat, size: CGFloat, weight: NSFont.Weight, color: Int) {
    let text = NSAttributedString(string: title, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: rgb(color)
    ])
    let frame = text.size()
    text.draw(at: NSPoint(x: (bounds.midX - frame.width / 2).rounded(),
                          y: (bounds.height - centerY - frame.height / 2).rounded()))
}

for scale in [1, 2] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
        pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!

    NSGradient(colors: [rgb(0xE3F0FF), rgb(0xF8FBFF), rgb(0xFFFFFF)])!.draw(in: bounds, angle: 90)
    caption("将 keyboard 拖到「应用程序」", centerY: 51, size: 24, weight: .semibold, color: 0x152F52)

    let middle = size.height - 150
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 277, y: middle))
    arrow.line(to: NSPoint(x: 343, y: middle))
    arrow.move(to: NSPoint(x: 327, y: middle + 16))
    arrow.line(to: NSPoint(x: 343, y: middle))
    arrow.line(to: NSPoint(x: 327, y: middle - 16))
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    rgb(0x2876EC).setStroke()
    arrow.stroke()

    caption("从「应用程序」打开 keyboard，点按「安装并启用」",
            centerY: 286, size: 16, weight: .medium, color: 0x254A7A)
    NSGraphicsContext.restoreGraphicsState()
    image.addRepresentation(rep)
}

let output = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Background.tiff")
try image.tiffRepresentation(using: .lzw, factor: 1)!.write(to: output, options: .atomic)
