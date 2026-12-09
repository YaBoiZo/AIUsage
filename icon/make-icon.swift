// Renders the AI Usage app icon to a .icns.
// Usage: swiftc -parse-as-library make-icon.swift -o make-icon && ./make-icon <outdir>
import SwiftUI
import AppKit

/// Four-point spark, the "AI" mark in the middle of the rings.
struct Spark: Shape {
    func path(in r: CGRect) -> Path {
        let c = CGPoint(x: r.midX, y: r.midY)
        let R = min(r.width, r.height) / 2
        let k = R * 0.22 // waist: how pinched the curves are
        var p = Path()
        p.move(to: CGPoint(x: c.x, y: c.y - R))
        p.addQuadCurve(to: CGPoint(x: c.x + R, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + R), control: CGPoint(x: c.x + k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x - R, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - R), control: CGPoint(x: c.x - k, y: c.y - k))
        return p
    }
}

struct IconRing: View {
    let color: Color
    let fraction: Double
    let width: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.14), lineWidth: width)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(AngularGradient(colors: [color.opacity(0.55), color],
                                        center: .center, startAngle: .degrees(0),
                                        endAngle: .degrees(360 * fraction)),
                        style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.8), radius: width * 0.55)
        }
    }
}

struct Icon: View {
    var body: some View {
        // Apple's macOS grid: 824pt rounded square centred on a 1024 canvas.
        let tile = RoundedRectangle(cornerRadius: 185, style: .continuous)
        ZStack {
            tile.fill(LinearGradient(colors: [Color(red: 0.13, green: 0.14, blue: 0.20),
                                              Color(red: 0.04, green: 0.045, blue: 0.06)],
                                     startPoint: .top, endPoint: .bottom))
            // Soft colour bloom behind the rings.
            RadialGradient(colors: [Color(red: 0.55, green: 0.40, blue: 1.0).opacity(0.35), .clear],
                           center: .center, startRadius: 0, endRadius: 380)
                .clipShape(tile)
            // Top sheen.
            tile.fill(LinearGradient(colors: [.white.opacity(0.10), .clear],
                                     startPoint: .top, endPoint: .center))
            tile.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.03)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 3)

            ZStack {
                IconRing(color: Color(red: 1.00, green: 0.54, blue: 0.30), fraction: 0.78, width: 54)
                    .frame(width: 560, height: 560)
                IconRing(color: Color(red: 0.29, green: 0.62, blue: 1.00), fraction: 0.62, width: 54)
                    .frame(width: 416, height: 416)
                IconRing(color: Color(red: 0.69, green: 0.49, blue: 1.00), fraction: 0.45, width: 54)
                    .frame(width: 272, height: 272)
                Spark()
                    .fill(LinearGradient(colors: [.white, Color(red: 0.86, green: 0.84, blue: 1.0)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 118, height: 118)
                    .shadow(color: .white.opacity(0.7), radius: 18)
                Spark()
                    .fill(.white.opacity(0.9))
                    .frame(width: 38, height: 38)
                    .offset(x: 70, y: -66)
            }
        }
        .frame(width: 824, height: 824)
        .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
        .frame(width: 1024, height: 1024)
    }
}

@main struct Make {
    @MainActor static func main() throws {
        let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
        let set = out.appendingPathComponent("AppIcon.iconset")
        try? FileManager.default.removeItem(at: set)
        try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

        let renderer = ImageRenderer(content: Icon())
        renderer.scale = 1
        guard let master = renderer.cgImage else { fatalError("render failed") }
        let png = NSBitmapImageRep(cgImage: master).representation(using: .png, properties: [:])!
        try png.write(to: out.appendingPathComponent("AppIcon-1024.png"))

        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                           isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSGraphicsContext.current?.imageInterpolation = .high
                NSImage(cgImage: master, size: .zero)
                    .draw(in: NSRect(x: 0, y: 0, width: px, height: px))
                NSGraphicsContext.restoreGraphicsState()
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try rep.representation(using: .png, properties: [:])!
                    .write(to: set.appendingPathComponent(name))
            }
        }
    }
}
