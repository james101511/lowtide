import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Lowtide icon：月亮牽引潮汐，退潮後露出的金色價值點。
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func draw(size: Int, mac: Bool) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: s); ctx.scaleBy(x: 1, y: -1)   // 左上為原點

    // macOS：圓角方形 + 外框留白 + 陰影；iOS：滿版（系統自己裁圓角）
    var rect = CGRect(x: 0, y: 0, width: s, height: s)
    if mac {
        let inset = s * 100 / 1024
        rect = rect.insetBy(dx: inset, dy: inset)
        let path = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.225, cornerHeight: rect.width * 0.225, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: s * 0.012), blur: s * 0.03, color: color(0x000000, 0.35))
        ctx.addPath(path); ctx.setFillColor(color(0x0B2545)); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path); ctx.clip()
    }
    let w = rect.width, x0 = rect.minX, y0 = rect.minY
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x0 + x * w, y: y0 + y * w) }

    // 背景：深夜藍 → 潮汐藍綠
    let bg = CGGradient(colorsSpace: nil, colors: [color(0x0A1F3D), color(0x0E4A6B), color(0x13798C)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: p(0.5, 0), end: p(0.5, 1), options: [])

    // 幾顆小星星
    for (x, y, r) in [(0.10, 0.10, 0.006), (0.40, 0.33, 0.004), (0.09, 0.44, 0.004), (0.88, 0.52, 0.005), (0.48, 0.10, 0.004)] as [(CGFloat, CGFloat, CGFloat)] {
        ctx.addEllipse(in: CGRect(x: p(x, y).x - w * r, y: p(x, y).y - w * r, width: w * r * 2, height: w * r * 2))
    }
    ctx.setFillColor(color(0xFFFFFF, 0.7)); ctx.fillPath()

    // 月亮：柔光 + 本體
    let moon = p(0.68, 0.28)
    let glow = CGGradient(colorsSpace: nil, colors: [color(0xFFE7A8, 0.45), color(0xFFE7A8, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: moon, startRadius: 0, endCenter: moon, endRadius: w * 0.27, options: [])
    let moonBody = CGGradient(colorsSpace: nil, colors: [color(0xFFF3CF), color(0xF4C766)] as CFArray, locations: [0, 1])!
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: moon.x - w * 0.11, y: moon.y - w * 0.11, width: w * 0.22, height: w * 0.22)); ctx.clip()
    ctx.drawLinearGradient(moonBody, start: CGPoint(x: moon.x - w * 0.1, y: moon.y - w * 0.12), end: CGPoint(x: moon.x + w * 0.1, y: moon.y + w * 0.13), options: [])
    ctx.restoreGState()

    // 字母 L：圓頭粗筆畫，和 App 裡的圓體字一致
    let letter = CGMutablePath()
    letter.move(to: p(0.25, 0.17))
    letter.addLine(to: p(0.25, 0.55))
    letter.addLine(to: p(0.47, 0.55))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: w * 0.008), blur: w * 0.03, color: color(0x000000, 0.25))
    ctx.addPath(letter)
    ctx.setLineWidth(w * 0.095); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(color(0xFFF7E6)); ctx.strokePath()
    ctx.restoreGState()

    // 退潮後露出的沙灘
    func wave(baseline: CGFloat, amplitude: CGFloat, phase: CGFloat, periods: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        path.move(to: p(0, 1.05))
        let steps = 120
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let y = baseline + amplitude * sin((t * periods + phase) * 2 * .pi)
            path.addLine(to: p(t, y))
        }
        path.addLine(to: p(1, 1.05)); path.closeSubpath()
        return path
    }
    let sand = CGGradient(colorsSpace: nil, colors: [color(0xE9C98A), color(0xC99A52)] as CFArray, locations: [0, 1])!
    ctx.saveGState(); ctx.addPath(wave(baseline: 0.69, amplitude: 0.016, phase: 0.1, periods: 0.8)); ctx.clip()
    ctx.drawLinearGradient(sand, start: p(0.5, 0.66), end: p(0.5, 1), options: []); ctx.restoreGState()

    // 沙灘上閃光：退潮才看得到的價值
    let gem = p(0.29, 0.745)
    let gemGlow = CGGradient(colorsSpace: nil, colors: [color(0xFFFFFF, 0.85), color(0xFFE7A8, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(gemGlow, startCenter: gem, startRadius: 0, endCenter: gem, endRadius: w * 0.07, options: [])
    let long = w * 0.05, short = w * 0.011
    let star = CGMutablePath()
    star.move(to: CGPoint(x: gem.x, y: gem.y - long))
    star.addQuadCurve(to: CGPoint(x: gem.x + long * 0.75, y: gem.y), control: CGPoint(x: gem.x + short, y: gem.y - short))
    star.addQuadCurve(to: CGPoint(x: gem.x, y: gem.y + long), control: CGPoint(x: gem.x + short, y: gem.y + short))
    star.addQuadCurve(to: CGPoint(x: gem.x - long * 0.75, y: gem.y), control: CGPoint(x: gem.x - short, y: gem.y + short))
    star.addQuadCurve(to: CGPoint(x: gem.x, y: gem.y - long), control: CGPoint(x: gem.x - short, y: gem.y - short))
    ctx.addPath(star); ctx.setFillColor(color(0xFFFFFF)); ctx.fillPath()

    // 兩層退去的海浪
    ctx.addPath(wave(baseline: 0.825, amplitude: 0.028, phase: 0.35, periods: 1.15)); ctx.setFillColor(color(0x2BB5B0, 0.92)); ctx.fillPath()
    ctx.addPath(wave(baseline: 0.895, amplitude: 0.024, phase: 0.75, periods: 1.4)); ctx.setFillColor(color(0x0E5C78)); ctx.fillPath()
    // 浪花白線
    let foam = CGMutablePath()
    for i in 0...120 {
        let t = CGFloat(i) / 120
        let pt = p(t, 0.825 + 0.028 * sin((t * 1.15 + 0.35) * 2 * .pi))
        i == 0 ? foam.move(to: pt) : foam.addLine(to: pt)
    }
    ctx.addPath(foam); ctx.setStrokeColor(color(0xFFFFFF, 0.75)); ctx.setLineWidth(w * 0.008); ctx.strokePath()

    return ctx.makeImage()!
}

func save(_ image: CGImage, _ path: String) {
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil); CGImageDestinationFinalize(dest)
}

// 用法：swift Design/AppIcon.swift <輸出資料夾>，再把 PNG 放進 App/Lowtide/Assets.xcassets/AppIcon.appiconset
let out = CommandLine.arguments[1]
save(draw(size: 1024, mac: false), "\(out)/ios-1024.png")
for size in [16, 32, 64, 128, 256, 512, 1024] {
    save(draw(size: size, mac: true), "\(out)/mac-\(size).png")
}
print("ok")
