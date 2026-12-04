import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: gen_icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> NSBitmapImageRep {
    let size = NSSize(width: pixelSize, height: pixelSize)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = size

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext

    let s = CGFloat(pixelSize)
    cg.clear(CGRect(x: 0, y: 0, width: s, height: s))

    let inset = s * 0.098
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = cardRect.width * 0.225
    let squircle = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    // Drop shadow
    cg.saveGState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.42)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.018)
    shadow.shadowBlurRadius = s * 0.032
    shadow.set()
    NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.20, alpha: 1.0).setFill()
    squircle.fill()
    cg.restoreGState()

    cg.saveGState()
    squircle.addClip()

    // Deep studio navy-indigo-violet backdrop
    let bgGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.18, alpha: 1.0),
        NSColor(calibratedRed: 0.11, green: 0.16, blue: 0.40, alpha: 1.0),
        NSColor(calibratedRed: 0.24, green: 0.15, blue: 0.52, alpha: 1.0),
    ], atLocations: [0.0, 0.55, 1.0], colorSpace: .deviceRGB)!
    bgGrad.draw(in: cardRect, angle: -50)

    // Cyan radial highlight top-left
    let cyanGlow = [
        NSColor(calibratedRed: 0.18, green: 0.82, blue: 0.98, alpha: 0.30).cgColor,
        NSColor(calibratedRed: 0.18, green: 0.82, blue: 0.98, alpha: 0.0).cgColor,
    ] as CFArray
    if let radial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cyanGlow, locations: [0.0, 1.0]) {
        let center = CGPoint(x: cardRect.minX + cardRect.width * 0.24, y: cardRect.maxY - cardRect.height * 0.20)
        cg.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: cardRect.width * 0.62, options: [])
    }

    // Warm Colab-amber glow bottom-right
    let warmGlow = [
        NSColor(calibratedRed: 0.99, green: 0.66, blue: 0.18, alpha: 0.30).cgColor,
        NSColor(calibratedRed: 0.99, green: 0.66, blue: 0.18, alpha: 0.0).cgColor,
    ] as CFArray
    if let warmRadial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: warmGlow, locations: [0.0, 1.0]) {
        let center = CGPoint(x: cardRect.maxX - cardRect.width * 0.22, y: cardRect.minY + cardRect.height * 0.22)
        cg.drawRadialGradient(warmRadial, startCenter: center, startRadius: 0, endCenter: center, endRadius: cardRect.width * 0.55, options: [])
    }

    // Glass inner border
    NSColor(calibratedWhite: 1.0, alpha: 0.18).setStroke()
    squircle.lineWidth = max(1.0, s * 0.012)
    squircle.stroke()

    // Stylized Studio "C" + Multi-GPU Compute Matrix (4 rounded tiles inside)
    let cx = cardRect.midX
    let cy = cardRect.midY
    let arcR = cardRect.width * 0.305
    let arcStroke = cardRect.width * 0.088

    // Glowing Colab-amber & cyan open "C" ring framing the GPU cluster
    let cArc = NSBezierPath()
    cArc.appendArc(withCenter: CGPoint(x: cx, y: cy), radius: arcR, startAngle: 42, endAngle: 318, clockwise: false)
    cArc.lineWidth = arcStroke
    cArc.lineCapStyle = .round

    cg.saveGState()
    let arcShadow = NSShadow()
    arcShadow.shadowColor = NSColor(calibratedRed: 0.99, green: 0.68, blue: 0.22, alpha: 0.45)
    arcShadow.shadowBlurRadius = s * 0.04
    arcShadow.set()
    let strokedArc = CGPath(__byStroking: cArc.cgPath, transform: nil, lineWidth: arcStroke, lineCap: .round, lineJoin: .round, miterLimit: 4)!
    cg.addPath(strokedArc)
    cg.clip()
    let arcGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.30, green: 0.88, blue: 1.0, alpha: 1.0),
        NSColor(calibratedRed: 0.99, green: 0.76, blue: 0.24, alpha: 1.0),
        NSColor(calibratedRed: 0.98, green: 0.47, blue: 0.18, alpha: 1.0),
    ], atLocations: [0.0, 0.52, 1.0], colorSpace: .deviceRGB)!
    arcGrad.draw(in: strokedArc.boundingBox, angle: -45)
    cg.restoreGState()

    // 2x2 GPU/Model Core Cluster in center
    let tileSize = cardRect.width * 0.125
    let gap = cardRect.width * 0.042
    let gridW = tileSize * 2 + gap
    let ox = cx - gridW / 2
    let oy = cy - gridW / 2
    let tileRadius = tileSize * 0.28

    let tileColors: [(Int, Int, NSColor)] = [
        (0, 1, NSColor(calibratedWhite: 0.98, alpha: 0.94)),
        (1, 1, NSColor(calibratedRed: 0.36, green: 0.90, blue: 1.0, alpha: 0.96)),
        (0, 0, NSColor(calibratedRed: 0.99, green: 0.74, blue: 0.24, alpha: 0.96)),
        (1, 0, NSColor(calibratedWhite: 0.98, alpha: 0.88)),
    ]

    for (gx, gy, col) in tileColors {
        let tx = ox + CGFloat(gx) * (tileSize + gap)
        let ty = oy + CGFloat(gy) * (tileSize + gap)
        let rect = CGRect(x: tx, y: ty, width: tileSize, height: tileSize)
        col.setFill()
        NSBezierPath(roundedRect: rect, xRadius: tileRadius, yRadius: tileRadius).fill()
    }

    cg.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, px) in specs {
    let rep = renderIcon(pixelSize: px)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: outDir.appendingPathComponent(name))
}
print("Generated iconset at \(outDir.path)")
