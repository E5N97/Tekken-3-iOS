// Extract frames from a video: swift tools/frames.swift <video> <outdir> <every-seconds> [max]
import AVFoundation
import AppKit
let a = CommandLine.arguments
let asset = AVURLAsset(url: URL(fileURLWithPath: a[1]))
let out = a[2]; let step = Double(a[3])!; let maxN = a.count > 4 ? Int(a[4])! : 200
let gen = AVAssetImageGenerator(asset: asset)
gen.appliesPreferredTrackTransform = true
gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
gen.maximumSize = CGSize(width: 900, height: 900)
let dur = CMTimeGetSeconds(asset.duration)
print("duration", dur)
var t = 0.0; var i = 0
while t < dur && i < maxN {
    if let img = try? gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil) {
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7])!
            .write(to: URL(fileURLWithPath: String(format: "%@/f%03d_%05.1f.jpg", out, i, t)))
    }
    t += step; i += 1
}
