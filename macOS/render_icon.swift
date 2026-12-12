// Рисует базовую иконку 1024×1024 → base_icon.png (squircle + символ антенны).
import AppKit

let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()

let rect = NSRect(x: 0, y: 0, width: size, height: size)
let radius = 224.0
let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
path.addClip()

// градиент фона (Apple-синий)
let top = NSColor(calibratedRed: 0.29, green: 0.56, blue: 0.99, alpha: 1)
let bottom = NSColor(calibratedRed: 0.13, green: 0.39, blue: 0.92, alpha: 1)
let grad = NSGradient(starting: top, ending: bottom)!
grad.draw(in: rect, angle: -90)

// символ антенны по центру, белый
let cfg = NSImage.SymbolConfiguration(pointSize: 560, weight: .semibold)
if let base = NSImage(systemSymbolName: "antenna.radiowaves.left.and.right", accessibilityDescription: nil),
   let sym = base.withSymbolConfiguration(cfg) {
    let s = sym.size
    // тонируем символ в белый ВНУТРИ его собственного изображения,
    // чтобы заливка пришлась только на форму глифа, а не на фон
    let white = NSImage(size: s)
    white.lockFocus()
    sym.draw(at: .zero, from: NSRect(origin: .zero, size: s), operation: .sourceOver, fraction: 1)
    NSColor.white.set()
    NSRect(origin: .zero, size: s).fill(using: .sourceAtop)
    white.unlockFocus()

    let origin = NSPoint(x: (size - s.width) / 2, y: (size - s.height) / 2 - 10)
    white.draw(at: origin, from: NSRect(origin: .zero, size: s), operation: .sourceOver, fraction: 1)
}

img.unlockFocus()

if let tiff = img.tiffRepresentation,
   let rep = NSBitmapImageRep(data: tiff),
   let png = rep.representation(using: .png, properties: [:]) {
    let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "base_icon.png"
    try? png.write(to: URL(fileURLWithPath: out))
    print("written \(out)")
}
