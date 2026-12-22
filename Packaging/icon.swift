// アイコンを描く: swift icon.swift <出力先.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(pixels) / 1024
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: s, y: s)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    tile.addClip()
    NSGradient(colors: [NSColor(red: 0.10, green: 0.12, blue: 0.27, alpha: 1), NSColor(red: 0.24, green: 0.27, blue: 0.50, alpha: 1)])!
        .draw(in: tile, angle: 90)
    // 音の波形の形に並んだ、光る棒
    let warm = NSColor(red: 1, green: 0.80, blue: 0.48, alpha: 1)
    for (i, height) in [190, 360, 560, 300, 150].enumerated() {
        let bar = NSRect(x: 512 + CGFloat(i - 2) * 124 - 30, y: 512 - CGFloat(height) / 2, width: 60, height: CGFloat(height))
        for blur in [120.0, 50.0] {
            c.saveGState()
            c.setShadow(offset: .zero, blur: blur * s, color: warm.withAlphaComponent(0.8).cgColor)
            warm.setFill()
            NSBezierPath(roundedRect: bar, xRadius: 30, yRadius: 30).fill()
            c.restoreGState()
        }
        NSColor(red: 1, green: 0.95, blue: 0.85, alpha: 1).setFill()
        NSBezierPath(roundedRect: bar.insetBy(dx: 10, dy: 10), xRadius: 20, yRadius: 20).fill()
    }
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
