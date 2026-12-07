// Draws Mavka's retro-80s app icon (synthwave sun, neon grid, forest) as a 1024 px PNG.
// Usage: swift icon/make-icon.swift <output.png>
import AppKit

let S: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
func gradient(_ stops: [(UInt32, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
               colors: stops.map { rgb($0.0) } as CFArray, locations: stops.map { $0.1 })!
}

let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Top-down coordinates.
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

// macOS icon grid: 824 px rounded square centred in 1024, with a soft drop shadow.
let tile = CGRect(x: 100, y: 92, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: rgb(0x000000, 0.45))
ctx.addPath(tilePath); ctx.setFillColor(rgb(0x0b0425)); ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()

let horizon: CGFloat = 640
let sky = gradient([(0x0b0425, 0), (0x2a0a52, 0.45), (0x7a1470, 0.8), (0xe0337f, 1)])
func drawSky() {
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: horizon), options: [])
}
drawSky()

// Stars.
let stars: [(CGFloat, CGFloat, CGFloat)] = [(190, 190, 4), (300, 140, 3), (420, 210, 2.5), (640, 150, 3.5),
    (760, 220, 3), (840, 170, 2.5), (250, 300, 2.5), (860, 320, 3), (560, 115, 2.5), (150, 400, 2)]
ctx.setFillColor(rgb(0xffffff, 0.85))
for (x, y, r) in stars { ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)) }

// Sun with synthwave stripes.
let sunC = CGPoint(x: 512, y: 470), sunR: CGFloat = 215
let sunRect = CGRect(x: sunC.x - sunR, y: sunC.y - sunR, width: 2 * sunR, height: 2 * sunR)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 60, color: rgb(0xff5fa2, 0.9))
ctx.setFillColor(rgb(0xff8a3d)); ctx.fillEllipse(in: sunRect)
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: sunRect); ctx.clip()
ctx.drawLinearGradient(gradient([(0xfff275, 0), (0xffb347, 0.4), (0xff5e62, 0.72), (0xff2d95, 1)]),
                       start: CGPoint(x: 0, y: sunRect.minY), end: CGPoint(x: 0, y: sunRect.maxY), options: [])
// Gaps get thicker toward the bottom; refill them with sky.
var y: CGFloat = sunC.y + 10, gap: CGFloat = 6
var bands: [CGRect] = []
while y < sunRect.maxY { bands.append(CGRect(x: sunRect.minX, y: y, width: 2 * sunR, height: gap)); y += gap + 26; gap += 5 }
ctx.addRects(bands); ctx.clip()
drawSky()
ctx.restoreGState()

// Neon record ring (halo) above the horizon.
ctx.saveGState()
ctx.clip(to: CGRect(x: 0, y: 0, width: S, height: horizon))
ctx.setShadow(offset: .zero, blur: 28, color: rgb(0xff2d95))
ctx.setStrokeColor(rgb(0xff4fa8)); ctx.setLineWidth(12)
ctx.strokeEllipse(in: sunRect.insetBy(dx: -42, dy: -42))
ctx.restoreGState()

// Ground.
ctx.saveGState()
ctx.clip(to: CGRect(x: 0, y: horizon, width: S, height: S - horizon))
ctx.drawLinearGradient(gradient([(0x1c0438, 0), (0x07010f, 1)]),
                       start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: tile.maxY), options: [])
// Neon perspective grid.
ctx.setShadow(offset: .zero, blur: 14, color: rgb(0x2de2ff))
ctx.setStrokeColor(rgb(0x5ff0ff)); ctx.setLineWidth(5)
let vp = CGPoint(x: 512, y: horizon - 40)
for i in -9...9 {
    let bottomX = 512 + CGFloat(i) * 150
    // Start each line at the horizon, on its path toward the vanishing point.
    let t = (horizon - vp.y) / (tile.maxY + 40 - vp.y)
    ctx.move(to: CGPoint(x: vp.x + (bottomX - vp.x) * t, y: horizon))
    ctx.addLine(to: CGPoint(x: bottomX, y: tile.maxY + 40))
}
ctx.strokePath()
for k in 1...8 {
    let d = CGFloat(k)
    let gy = horizon + 6 * d * d + 8 * d
    ctx.move(to: CGPoint(x: 0, y: gy)); ctx.addLine(to: CGPoint(x: S, y: gy))
}
ctx.strokePath()
ctx.restoreGState()

// Horizon glow line.
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 20, color: rgb(0xff2d95))
ctx.setStrokeColor(rgb(0xff7ac0)); ctx.setLineWidth(5)
ctx.move(to: CGPoint(x: 0, y: horizon)); ctx.addLine(to: CGPoint(x: S, y: horizon)); ctx.strokePath()
ctx.restoreGState()

// Pine forest silhouettes on the horizon (Mavka's forest).
func pine(x: CGFloat, h: CGFloat) {
    let w = h * 0.46
    let tiers = 4
    for t in 0..<tiers {
        let top = horizon - h + CGFloat(t) * h * 0.2
        let bottom = top + h * 0.42
        let half = w * (0.45 + 0.55 * CGFloat(t + 1) / CGFloat(tiers)) / 2
        ctx.move(to: CGPoint(x: x, y: top))
        ctx.addLine(to: CGPoint(x: x + half, y: bottom))
        ctx.addLine(to: CGPoint(x: x - half, y: bottom))
        ctx.closePath()
    }
    ctx.addRect(CGRect(x: x - h * 0.03, y: horizon - h * 0.2, width: h * 0.06, height: h * 0.2))
}
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 10, color: rgb(0xff2d95, 0.6))
ctx.setFillColor(rgb(0x14032a))
for (x, h) in [(150, 200), (215, 300), (290, 210), (345, 140), (690, 150), (745, 230), (820, 320), (890, 190)] as [(CGFloat, CGFloat)] {
    pine(x: x, h: h)
}
ctx.fillPath()
ctx.restoreGState()

ctx.restoreGState() // end tile clip

// Thin neon rim.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 3, dy: 3), cornerWidth: 182, cornerHeight: 182, transform: nil))
ctx.setStrokeColor(rgb(0xff7ac0, 0.55)); ctx.setLineWidth(4); ctx.strokePath()
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("Wrote \(out)")
