import AppKit
// Draws the Naxus icon (black rounded square, white N) into build/AppIcon.icns.
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func png(_ px: Int, _ name: String) {
    let img = NSImage(size: NSSize(width: px, height: px))
    img.lockFocus()
    let s = CGFloat(px), r = NSRect(x: s * 0.06, y: s * 0.06, width: s * 0.88, height: s * 0.88)
    let path = NSBezierPath(roundedRect: r, xRadius: s * 0.2, yRadius: s * 0.2)
    NSColor(white: 0.04, alpha: 1).setFill(); path.fill()
    NSColor(white: 0.25, alpha: 1).setStroke(); path.lineWidth = s * 0.012; path.stroke()
    let a = NSAttributedString(string: "N", attributes: [.font: NSFont.systemFont(ofSize: s * 0.56, weight: .heavy),
                                                          .foregroundColor: NSColor.white, .kern: -s * 0.015])
    let z = a.size(); a.draw(at: NSPoint(x: (s - z.width) / 2, y: (s - z.height) / 2 - s * 0.005))
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name))
}
for (n, px) in [("16", 16), ("32", 32), ("128", 128), ("256", 256), ("512", 512)] {
    png(px, "icon_\(n)x\(n).png"); png(px * 2, "icon_\(n)x\(n)@2x.png")
}
