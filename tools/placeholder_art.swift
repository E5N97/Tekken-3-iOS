// Renders the placeholder app icon / cover used until you supply your own (port/ios/LauncherArt.png).
// swift tools/placeholder_art.swift <out.png> [size]
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "placeholder.png"
let size = CommandLine.arguments.count > 2 ? CGFloat(Double(CommandLine.arguments[2]) ?? 1024) : 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let rect = NSRect(x: 0, y: 0, width: size, height: size)
NSGradient(colors: [NSColor(red: 0.95, green: 0.55, blue: 0.10, alpha: 1),
                    NSColor(red: 0.45, green: 0.04, blue: 0.05, alpha: 1),
                    NSColor(red: 0.05, green: 0.05, blue: 0.07, alpha: 1)])!.draw(in: rect, angle: 120)
let para = NSMutableParagraphStyle(); para.alignment = .center
func draw(_ s: String, _ font: NSFont, _ y: CGFloat, _ h: CGFloat, _ alpha: CGFloat = 1) {
    (s as NSString).draw(in: NSRect(x: 0, y: y, width: size, height: h),
                         withAttributes: [.font: font, .foregroundColor: NSColor(white: 1, alpha: alpha),
                                          .paragraphStyle: para, .kern: size * 0.006])
}
draw("T3", NSFont.systemFont(ofSize: size * 0.42, weight: .heavy), size * 0.30, size * 0.5)
draw("TEKKEN 3", NSFont.systemFont(ofSize: size * 0.085, weight: .bold), size * 0.20, size * 0.12)
draw("PLACEHOLDER", NSFont.systemFont(ofSize: size * 0.055, weight: .semibold), size * 0.07, size * 0.09, 0.75)
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
