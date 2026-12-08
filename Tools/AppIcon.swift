import AppKit

let size = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
let frame = CGRect(x: 96, y: 100, width: 832, height: 832)
let bezel = CGPath(roundedRect: frame, cornerWidth: 188, cornerHeight: 188, transform: nil)
let top = NSColor(srgbRed: 0.21, green: 0.30, blue: 0.26, alpha: 1)
let bottom = NSColor(srgbRed: 0.085, green: 0.13, blue: 0.12, alpha: 1)
let light = NSColor(srgbRed: 0.94, green: 0.97, blue: 0.95, alpha: 1)
let accent = NSColor(srgbRed: 1, green: 0.55, blue: 0.28, alpha: 1)

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: NSColor.black.withAlphaComponent(0.35).cgColor)
context.addPath(bezel)
context.setFillColor(bottom.cgColor)
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(bezel)
context.clip()
let gradient = CGGradient(colorsSpace: colorSpace, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 190, y: 900), end: CGPoint(x: 860, y: 175),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
context.setStrokeColor(light.withAlphaComponent(0.24).cgColor)
context.setLineWidth(4)
context.addPath(bezel)
context.strokePath()
context.restoreGState()

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
let label = NSAttributedString(string: "md", attributes: [
    .font: NSFont.systemFont(ofSize: 345, weight: .heavy),
    .foregroundColor: light
])
let bounds = label.boundingRect(with: CGSize(width: 850, height: 600), options: [.usesLineFragmentOrigin])
let groupWidth = 97 + bounds.width
let start = (1024 - groupWidth) / 2
label.draw(at: CGPoint(x: start + 97, y: 308))
accent.setFill()
NSBezierPath(ovalIn: CGRect(x: start + 4, y: 378, width: 70, height: 70)).fill()
NSGraphicsContext.restoreGraphicsState()

let image = NSBitmapImageRep(cgImage: context.makeImage()!)
try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
