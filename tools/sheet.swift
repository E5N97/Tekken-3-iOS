// Contact sheet: swift tools/sheet.swift <out.jpg> <cols> <thumbwidth> <images...>
import AppKit
let a = CommandLine.arguments
let out = a[1], cols = Int(a[2])!, tw = CGFloat(Double(a[3])!)
let files = Array(a.dropFirst(4))
let imgs = files.compactMap { NSImage(contentsOfFile: $0) }
guard let first = imgs.first else { exit(1) }
let th = tw * first.size.height / first.size.width
let rows = (imgs.count + cols - 1) / cols
let W = Int(tw) * cols, H = Int(th + 16) * rows
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor.black.setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
for (i, img) in imgs.enumerated() {
    let c = i % cols, r = i / cols
    let y = CGFloat(H) - CGFloat(r + 1) * (th + 16)
    img.draw(in: NSRect(x: CGFloat(c) * tw, y: y, width: tw, height: th))
    let name = (files[i] as NSString).lastPathComponent
    (name as NSString).draw(at: NSPoint(x: CGFloat(c) * tw + 4, y: y + th + 2),
        withAttributes: [.foregroundColor: NSColor.yellow, .font: NSFont.systemFont(ofSize: 11)])
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75])!.write(to: URL(fileURLWithPath: out))
