import AppKit
// Draws the app icon: two overlapping cards on a gradient.
let dir = CommandLine.arguments[1]
for (n, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let s = CGFloat(px)
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rad: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x*s, y: y*s, width: w*s, height: h*s), xRadius: rad*s, yRadius: rad*s)
    }
    NSGradient(starting: .systemIndigo, ending: .systemTeal)!.draw(in: rect(0.1, 0.1, 0.8, 0.8, 0.18), angle: 60)
    NSColor.white.withAlphaComponent(0.45).setFill(); rect(0.34, 0.42, 0.40, 0.28, 0.05).fill()
    NSColor.white.setFill(); rect(0.26, 0.30, 0.40, 0.28, 0.05).fill()
    NSColor.systemIndigo.setFill()
    rect(0.31, 0.45, 0.07, 0.07, 0.035).fill(); rect(0.42, 0.465, 0.18, 0.04, 0.02).fill(); rect(0.31, 0.37, 0.29, 0.04, 0.02).fill()
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/icon_\(n).png"))
}
