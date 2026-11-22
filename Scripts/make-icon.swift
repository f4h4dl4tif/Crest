import AppKit
let out = CommandLine.arguments[1]
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(calibratedRed: 0.62, green: 0.58, blue: 0.98, alpha: 1),
                    NSColor(calibratedRed: 0.42, green: 0.36, blue: 0.86, alpha: 1)])!.draw(in: path, angle: -90)
// The notch: a black tab hanging from the top edge with two eyes.
NSColor(white: 0.07, alpha: 1).setFill()
let notch = NSBezierPath(roundedRect: NSRect(x: 292, y: 470, width: 440, height: 380), xRadius: 90, yRadius: 90)
notch.fill()
NSRect(x: 292, y: 700, width: 440, height: 150).fill()
NSColor(calibratedRed: 0.70, green: 0.68, blue: 1.0, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: 382, y: 560, width: 80, height: 130), xRadius: 40, yRadius: 40).fill()
NSBezierPath(roundedRect: NSRect(x: 562, y: 560, width: 80, height: 130), xRadius: 40, yRadius: 40).fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
