// SPDX-License-Identifier: GPL-3.0-or-later
// Render the Finder document family offline, using an unregistered private font.
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let data = try Data(contentsOf: assets.appendingPathComponent("Seti.ttf"))
let seti = CTFontCreateWithGraphicsFont(CGFont(CGDataProvider(data: data as CFData)!)!, 100, nil, nil)

func color(_ rgb: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

func glyph(_ code: String) -> CGPath {
    var scalar = UInt16("E" + code, radix: 16)!
    var id: CGGlyph = 0
    precondition(CTFontGetGlyphsForCharacters(seti, &scalar, &id, 1), code)
    return CTFontCreatePathForGlyph(seti, id, nil)!
}

func text(_ string: String, weight: NSFont.Weight) -> CGPath {
    let font = NSFont.systemFont(ofSize: 100, weight: weight)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        let face = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
        for index in 0..<CTRunGetGlyphCount(run) {
            var id: CGGlyph = 0
            var pos = CGPoint.zero
            let range = CFRange(location: index, length: 1)
            CTRunGetGlyphs(run, range, &id)
            CTRunGetPositions(run, range, &pos)
            path.addPath(CTFontCreatePathForGlyph(face, id, nil)!,
                         transform: CGAffineTransform(translationX: pos.x, y: pos.y))
        }
    }
    return path
}

func draw(_ path: CGPath, in ctx: CGContext, center: CGFloat, width: CGFloat, height: CGFloat, ink: Int) {
    let box = path.boundingBoxOfPath
    let scale = min(width / box.width, height / box.height)
    ctx.saveGState()
    ctx.translateBy(x: 256, y: center)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -box.midX, y: -box.midY)
    ctx.addPath(path)
    ctx.setFillColor(color(ink))
    ctx.fillPath()
    ctx.restoreGState()
}

func sheet(_ ctx: CGContext) {
    let paper = CGMutablePath()
    paper.move(to: CGPoint(x: 114, y: 32))
    paper.addArc(center: CGPoint(x: 398, y: 62), radius: 30, startAngle: -.pi/2, endAngle: 0, clockwise: false)
    paper.addLine(to: CGPoint(x: 428, y: 400))
    paper.addLine(to: CGPoint(x: 348, y: 480))
    paper.addArc(center: CGPoint(x: 114, y: 450), radius: 30, startAngle: .pi/2, endAngle: .pi, clockwise: false)
    paper.addArc(center: CGPoint(x: 114, y: 62), radius: 30, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: false)
    paper.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 12,
                  color: CGColor(gray: 0, alpha: 0.23))
    ctx.addPath(paper)
    ctx.setFillColor(color(0xFEFEFF))
    ctx.setStrokeColor(color(0xD4D6DB))
    ctx.setLineWidth(1.5)
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(paper)
    ctx.clip()
    ctx.setShadow(offset: CGSize(width: -3, height: -4), blur: 9,
                  color: CGColor(gray: 0, alpha: 0.23))
    ctx.move(to: CGPoint(x: 348, y: 480))
    ctx.addArc(center: CGPoint(x: 367, y: 419), radius: 19, startAngle: .pi, endAngle: 1.5 * .pi, clockwise: false)
    ctx.addLine(to: CGPoint(x: 428, y: 400))
    ctx.setFillColor(color(0xF5F6F9))
    ctx.fillPath()
    ctx.restoreGState()
}

// Keep large silhouettes legible when Finder suppresses the extension.
func symbol(_ ext: String, _ mark: CGPath, _ ink: Int, _ ctx: CGContext, small: Bool) {
    let y: CGFloat = small ? 246 : 265
    let size: CGFloat = small ? 258 : 198
    let center = CGPoint(x: 256, y: y)
    ctx.setFillColor(color(ink))
    switch ext {
    case "ts", "cts", "js", "cjs":
        let js = ext == "js" || ext == "cjs"
        ctx.fill(CGRect(x: 256-size/2, y: y-size/2, width: size, height: size))
        ctx.saveGState()
        ctx.translateBy(x: size * 0.094, y: -size * 0.232)
        draw(text(js ? "JS" : "TS", weight: .bold), in: ctx, center: y,
             width: size * 0.69, height: size * 0.385, ink: js ? 0x252628 : 0xFFFFFF)
        ctx.restoreGState()
    case "cpp", "cs", "c":
        for index in 0..<6 {
            let a = CGFloat(index) * .pi / 3
            let p = CGPoint(x: center.x + size * 0.52 * sin(a), y: y + size * 0.52 * cos(a))
            if index == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
        }
        ctx.fillPath()
        draw(mark, in: ctx, center: y, width: size * 0.72, height: size * 0.56, ink: 0xFFFFFF)
    case "py", "pyi":
        // The two snakes are separate contours, with a circular counter in each.
        var part = CGMutablePath()
        let box = mark.boundingBoxOfPath
        let scale = size / box.height
        ctx.saveGState()
        ctx.translateBy(x: 256, y: y)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -box.midX, y: -box.midY)
        mark.applyWithBlock { element in
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: part.move(to: points[0])
            case .addLineToPoint: part.addLine(to: points[0])
            case .addQuadCurveToPoint: part.addQuadCurve(to: points[1], control: points[0])
            case .addCurveToPoint: part.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closeSubpath:
                part.closeSubpath()
                let b = part.boundingBoxOfPath
                ctx.addPath(part)
                ctx.setFillColor(color(b.height < box.height / 4 ? 0xFEFEFF : (b.midY > box.midY ? ink : 0xFFCA32)))
                ctx.fillPath()
                part = CGMutablePath()
            @unknown default: break
            }
        }
        ctx.restoreGState()
    default:
        draw(mark, in: ctx, center: y, width: small ? 274 : 236, height: size, ink: ink)
    }
}

func png(_ ext: String, _ pixels: Int, small: Bool, mark: CGPath, label: CGPath, ink: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 512
    ctx.scaleBy(x: scale, y: scale)
    sheet(ctx)
    symbol(ext, mark, ink, ctx, small: small)
    if !small {
        draw(label, in: ctx, center: 86, width: 264, height: 29, ink: 0x747780)
    }
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

// ICNS records have a four-character type and an inclusive big-endian length.
func record(_ type: String, _ bytes: Data) -> Data {
    var count = UInt32(bytes.count + 8).bigEndian
    return Data(type.utf8) + Data(bytes: &count, count: 4) + bytes
}

let slots = [("icp4",16), ("ic11",32), ("icp5",32), ("ic12",64), ("icp6",64),
             ("ic07",128), ("ic13",256), ("ic08",256), ("ic14",512), ("ic09",512), ("ic10",1024)]
let catalog = try String(contentsOf: assets.appendingPathComponent("types.txt"), encoding: .utf8)
for line in catalog.split(separator: "\n") where !line.hasPrefix("#") {
    try autoreleasepool {
        let fields = line.components(separatedBy: "|")
        let ext = String(fields[1].split(separator: " ")[0])
        let code = fields[3]
        let mark = code.hasPrefix("=") ? text(String(code.dropFirst()), weight: .bold) : glyph(code)
        let label = text(ext.uppercased(), weight: .semibold)
        let ink = Int(fields[4], radix: 16)!
        var icons = Data()
        var images: [Int: Data] = [:]
        for (type, pixels) in slots {
            if images[pixels] == nil {
                images[pixels] = png(ext, pixels, small: pixels <= 64, mark: mark, label: label, ink: ink)
            }
            icons += record(type, images[pixels]!)
        }
        try record("icns", icons).write(to: output.appendingPathComponent("Source-\(ext).icns"), options: .atomic)
    }
}
