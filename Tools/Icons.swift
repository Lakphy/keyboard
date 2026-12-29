import AppKit

// The input menu uses an 18 pt template. The app icon is a separate
// Icon Composer document, compiled by actool during packaging.
let output = URL(filePath: CommandLine.arguments[1])
let size = NSSize(width: 18, height: 18)
let bounds = NSRect(origin: .zero, size: size)
let image = NSImage(size: size)
guard let keyboard = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)?
    .withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) else {
    fatalError("系统未提供 keyboard 菜单符号")
}

let frame = NSRect(x: (size.width - keyboard.size.width) / 2, y: (size.height - keyboard.size.height) / 2,
                   width: keyboard.size.width, height: keyboard.size.height)
for scale in [1, 2] {
    // Draw the symbol at native scale for each representation. Reusing the
    // Retina raster at 1x blurs the individual keys and the space bar.
    let pixels = Int(size.width) * scale
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
        fatalError("无法创建菜单图标位图")
    }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    keyboard.draw(in: frame)
    NSColor.black.setFill()
    bounds.fill(using: .sourceIn)
    NSGraphicsContext.restoreGraphicsState()
    image.addRepresentation(rep)
}
image.isTemplate = true
guard let tiff = image.tiffRepresentation else { fatalError("无法编码菜单图标") }
try tiff.write(to: output, options: .atomic)
