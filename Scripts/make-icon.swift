// Draws the app icon: swift Scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
func draw(_ size: Int) -> Data {
    let s = CGFloat(size) / 1024
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: s, y: s)
    context.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil))
    context.setFillColor(CGColor(srgbRed: 0.10, green: 0.12, blue: 0.15, alpha: 1))
    context.fillPath()
    context.setLineCap(.round)
    context.setLineJoin(.round)
    // Focus frame
    context.setStrokeColor(CGColor(gray: 1, alpha: 1))
    context.setLineWidth(44)
    for (x, y) in [(1.0, 1.0), (1, -1), (-1, 1), (-1, -1)] {
        context.move(to: CGPoint(x: 512 + x * 230, y: 512 + y * 110))
        context.addLine(to: CGPoint(x: 512 + x * 230, y: 512 + y * 230))
        context.addLine(to: CGPoint(x: 512 + x * 110, y: 512 + y * 230))
    }
    context.strokePath()
    // The picked photo
    context.setStrokeColor(CGColor(srgbRed: 1, green: 0.72, blue: 0.20, alpha: 1))
    context.setLineWidth(60)
    context.move(to: CGPoint(x: 408, y: 512))
    context.addLine(to: CGPoint(x: 482, y: 436))
    context.addLine(to: CGPoint(x: 620, y: 592))
    context.strokePath()
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon-\(points)@\(scale)x.png"
        try draw(points * scale).write(to: folder.appending(path: name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: folder.appending(path: "Contents.json"))
