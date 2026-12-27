import Foundation
import AppKit
import CoreGraphics

func renderFanIcon(pixelSize: Int) -> Data {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS icon safe inset (~10% padding around squircle so it matches standard Apple icons)
    let inset = s * 0.095
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Subtle outer drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.04, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.12, green: 0.15, blue: 0.20, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Background metallic cool-slate gradient inside squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.22, green: 0.26, blue: 0.33, alpha: 1.0),
            CGColor(red: 0.11, green: 0.13, blue: 0.18, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: s * 0.5, y: rect.maxY),
        end: CGPoint(x: s * 0.5, y: rect.minY),
        options: []
    )

    // Subtle top specular glow
    let topGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.45, green: 0.78, blue: 1.0, alpha: 0.16),
            CGColor(red: 0.45, green: 0.78, blue: 1.0, alpha: 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        topGlow,
        startCenter: CGPoint(x: s * 0.5, y: rect.maxY * 0.92),
        startRadius: 0,
        endCenter: CGPoint(x: s * 0.5, y: rect.maxY * 0.92),
        endRadius: rect.width * 0.65,
        options: []
    )

    // Inner housing border highlight
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.strokePath()

    // 4 machined corner mounting screws
    let screwOffset = rect.width * 0.125
    let screwRadius = rect.width * 0.038
    let corners = [
        CGPoint(x: rect.minX + screwOffset, y: rect.minY + screwOffset),
        CGPoint(x: rect.maxX - screwOffset, y: rect.minY + screwOffset),
        CGPoint(x: rect.minX + screwOffset, y: rect.maxY - screwOffset),
        CGPoint(x: rect.maxX - screwOffset, y: rect.maxY - screwOffset)
    ]
    for pt in corners {
        ctx.setFillColor(CGColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 0.9))
        ctx.fillEllipse(in: CGRect(x: pt.x - screwRadius, y: pt.y - screwRadius, width: screwRadius * 2, height: screwRadius * 2))
        ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.18))
        ctx.setLineWidth(max(0.5, s * 0.004))
        ctx.strokeEllipse(in: CGRect(x: pt.x - screwRadius, y: pt.y - screwRadius, width: screwRadius * 2, height: screwRadius * 2))
    }

    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    let shroudRadius = rect.width * 0.415

    // Recessed fan cavity (dark circular chamber)
    let cavityRect = CGRect(x: center.x - shroudRadius, y: center.y - shroudRadius, width: shroudRadius * 2, height: shroudRadius * 2)
    let cavityGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1.0),
            CGColor(red: 0.10, green: 0.14, blue: 0.21, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.saveGState()
    ctx.addEllipse(in: cavityRect)
    ctx.clip()
    ctx.drawRadialGradient(
        cavityGrad,
        startCenter: center,
        startRadius: shroudRadius * 0.1,
        endCenter: center,
        endRadius: shroudRadius,
        options: []
    )

    // 7 sculpted aerodynamic fan blades
    let bladeCount = 7
    let bladeOuter = shroudRadius * 0.92
    let bladeInner = shroudRadius * 0.27

    let bladeGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.90, green: 0.95, blue: 1.0, alpha: 0.98),
            CGColor(red: 0.52, green: 0.72, blue: 0.92, alpha: 0.95),
            CGColor(red: 0.28, green: 0.44, blue: 0.66, alpha: 0.95)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!

    for i in 0..<bladeCount {
        let angle = CGFloat(i) * (2.0 * .pi / CGFloat(bladeCount))
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)

        // Swept curved turbine blade shape
        let blade = CGMutablePath()
        blade.move(to: CGPoint(x: bladeInner * 0.9, y: -bladeInner * 0.15))
        blade.addCurve(
            to: CGPoint(x: bladeOuter * 0.95, y: bladeOuter * 0.30),
            control1: CGPoint(x: bladeOuter * 0.35, y: -bladeOuter * 0.08),
            control2: CGPoint(x: bladeOuter * 0.76, y: bladeOuter * 0.02)
        )
        blade.addArc(
            center: .zero,
            radius: bladeOuter,
            startAngle: atan2(bladeOuter * 0.30, bladeOuter * 0.95),
            endAngle: atan2(bladeOuter * 0.66, bladeOuter * 0.75),
            clockwise: false
        )
        blade.addCurve(
            to: CGPoint(x: bladeInner * 0.65, y: bladeInner * 0.62),
            control1: CGPoint(x: bladeOuter * 0.52, y: bladeOuter * 0.42),
            control2: CGPoint(x: bladeOuter * 0.26, y: bladeOuter * 0.28)
        )
        blade.closeSubpath()

        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02, color: CGColor(gray: 0, alpha: 0.45))
        ctx.addPath(blade)
        ctx.clip()
        ctx.drawLinearGradient(
            bladeGrad,
            start: CGPoint(x: bladeInner, y: bladeOuter * 0.6),
            end: CGPoint(x: bladeOuter, y: -bladeOuter * 0.1),
            options: []
        )
        ctx.restoreGState()
    }
    ctx.restoreGState()

    // Machined metallic shroud bezel ring + cool cyan accent ring
    ctx.setStrokeColor(CGColor(red: 0.35, green: 0.76, blue: 1.0, alpha: 0.55))
    ctx.setLineWidth(max(1.0, s * 0.015))
    ctx.strokeEllipse(in: cavityRect)

    let outerRing = cavityRect.insetBy(dx: -s * 0.012, dy: -s * 0.012)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.20))
    ctx.setLineWidth(max(0.8, s * 0.008))
    ctx.strokeEllipse(in: outerRing)

    // Center hub (brushed dark metal with cyan ring)
    let hubRadius = shroudRadius * 0.31
    let hubRect = CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2)
    let hubGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(red: 0.36, green: 0.42, blue: 0.52, alpha: 1.0),
            CGColor(red: 0.14, green: 0.17, blue: 0.23, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.025, color: CGColor(gray: 0, alpha: 0.6))
    ctx.addEllipse(in: hubRect)
    ctx.setFillColor(CGColor(red: 0.2, green: 0.24, blue: 0.3, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: hubRect)
    ctx.clip()
    ctx.drawLinearGradient(
        hubGrad,
        start: CGPoint(x: center.x, y: hubRect.maxY),
        end: CGPoint(x: center.x, y: hubRect.minY),
        options: []
    )
    ctx.restoreGState()

    ctx.setStrokeColor(CGColor(red: 0.45, green: 0.85, blue: 1.0, alpha: 0.85))
    ctx.setLineWidth(max(1.0, s * 0.014))
    ctx.strokeEllipse(in: hubRect.insetBy(dx: s * 0.014, dy: s * 0.014))

    ctx.restoreGState() // end squircle clip

    let cgImage = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let specs: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    let png = renderFanIcon(pixelSize: spec.px)
    try png.write(to: outDir.appendingPathComponent(spec.name))
}
print("Generated iconset in \(outDir.path)")
