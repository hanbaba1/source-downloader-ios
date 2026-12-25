import AppKit

let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)
image.lockFocus()
let gradient = NSGradient(colors: [
    NSColor(red: 0.35, green: 0.20, blue: 0.85, alpha: 1),
    NSColor(red: 0.05, green: 0.60, blue: 0.95, alpha: 1),
])!
gradient.draw(in: NSRect(origin: .zero, size: size), angle: -45)

// Down arrow
NSColor.white.setFill()
let shaft = NSBezierPath(roundedRect: NSRect(x: 432, y: 470, width: 160, height: 330), xRadius: 40, yRadius: 40)
shaft.fill()
let head = NSBezierPath()
head.move(to: NSPoint(x: 282, y: 520))
head.line(to: NSPoint(x: 742, y: 520))
head.line(to: NSPoint(x: 512, y: 250))
head.close()
head.fill()
// Tray
let tray = NSBezierPath(roundedRect: NSRect(x: 232, y: 170, width: 560, height: 70), xRadius: 35, yRadius: 35)
tray.fill()

image.unlockFocus()
let out = CommandLine.arguments[1]
if let tiff = image.tiffRepresentation,
   let rep = NSBitmapImageRep(data: tiff),
   let png = rep.representation(using: .png, properties: [:]) {
    try! png.write(to: URL(fileURLWithPath: out))
    print("icon written")
}
