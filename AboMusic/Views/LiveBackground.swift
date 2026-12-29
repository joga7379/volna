import SwiftUI
import UIKit

struct RGB: Equatable {
    var r: Double, g: Double, b: Double
    var color: Color { Color(red: r, green: g, blue: b) }

    static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
        RGB(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t)
    }
    func distance(_ o: RGB) -> Double { abs(r - o.r) + abs(g - o.g) + abs(b - o.b) }
}

/// Главные цвета обложки.
enum Palette {
    static let fallback = [RGB(r: 0.32, g: 0.20, b: 0.05), RGB(r: 0.10, g: 0.08, b: 0.16), RGB(r: 0.20, g: 0.10, b: 0.06), RGB(r: 0.04, g: 0.04, b: 0.06)]

    /// Обычные RGBA-пиксели → 4 разных цвета, приглушённых так, чтобы белый текст читался.
    static func extract(rgba: [UInt8]) -> [RGB] {
        var buckets: [Int: (n: Double, r: Double, g: Double, b: Double)] = [:]
        for i in stride(from: 0, to: rgba.count - 3, by: 4) {
            let r = Double(rgba[i]) / 255, g = Double(rgba[i + 1]) / 255, b = Double(rgba[i + 2]) / 255
            let key = Int(r * 5.99) * 36 + Int(g * 5.99) * 6 + Int(b * 5.99)
            // Насыщенные цвета важнее серых: они и задают настроение обложки.
            let sat = max(r, g, b) - min(r, g, b)
            let w = 0.35 + sat
            var x = buckets[key] ?? (0, 0, 0, 0)
            x.n += w; x.r += r * w; x.g += g * w; x.b += b * w
            buckets[key] = x
        }
        let ranked = buckets.sorted { $0.value.n != $1.value.n ? $0.value.n > $1.value.n : $0.key < $1.key }
            .map { RGB(r: $0.value.r / $0.value.n, g: $0.value.g / $0.value.n, b: $0.value.b / $0.value.n) }
        var out: [RGB] = []
        for need in [0.45, 0.25, 0.0] {
            for c in ranked where out.count < 4 && out.allSatisfy({ $0.distance(c) > need }) { out.append(c) }
        }
        guard let first = out.first else { return fallback }
        while out.count < 4 {
            let k = 1 - 0.25 * Double(out.count)
            out.append(RGB(r: first.r * k, g: first.g * k, b: first.b * k))
        }
        return out.map(calm)
    }

    /// Ограничиваем яркость.
    static func calm(_ c: RGB) -> RGB {
        let lum = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        guard lum > 0.38 else { return c }
        let k = 0.38 / lum
        return RGB(r: c.r * k, g: c.g * k, b: c.b * k)
    }

    static func load(_ url: URL) async -> [RGB]? {
        guard let (data, _) = try? await URLSession.shared.data(from: url), let img = UIImage(data: data)?.cgImage else { return nil }
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        return ok ? extract(rgba: px) : nil
    }
}

/// Живой фон плеера: цвета обложки медленно перетекают друг в друга.
struct LiveBackground: View {
    let url: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var from = Palette.fallback
    @State private var to = Palette.fallback
    @State private var changed = Date.distantPast
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        // Движение медленное, 20 кадров в секунду хватает; в энергосбережении фон стоит.
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion || lowPower)) { ctx in
            let still = reduceMotion || lowPower
            let k = still ? 1 : min(max(ctx.date.timeIntervalSince(changed) / 1.4, 0), 1)
            let colors = zip(from, to).map { RGB.mix($0, $1, k * k * (3 - 2 * k)) }
            let t = still ? 0 : ctx.date.timeIntervalSinceReferenceDate
            if #available(iOS 18.0, *) {
                MeshGradient(width: 3, height: 3, points: Self.points(t), colors: Self.mesh(colors, t).map(\.color))
            } else {
                blobs(colors, t)
            }
        }
        .task(id: url) {
            let next: [RGB]
            if let url { next = await Palette.load(url) ?? Palette.fallback } else { next = Palette.fallback }
            guard !Task.isCancelled, next != to else { return }
            from = to
            to = next
            changed = Date()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityHidden(true)
    }

    /// Углы сетки стоят на месте, середины и центр плавают.
    static func points(_ t: Double) -> [SIMD2<Float>] {
        func w(_ speed: Double, _ phase: Double, _ amp: Double) -> Float { Float(sin(t * speed + phase) * amp) }
        return [
            [0, 0], [0.5 + w(0.21, 0, 0.22), 0], [1, 0],
            [0, 0.5 + w(0.17, 1, 0.20)], [0.5 + w(0.26, 2, 0.24), 0.5 + w(0.19, 3, 0.22)], [1, 0.5 + w(0.23, 4, 0.20)],
            [0, 1], [0.5 + w(0.18, 5, 0.22), 1], [1, 1]
        ]
    }

    /// Цвет каждого узла медленно идёт по палитре.
    static func mesh(_ c: [RGB], _ t: Double) -> [RGB] {
        let start = [0, 1, 2, 3, 0, 1, 2, 3, 1]
        return start.map { i in
            let pos = t / 14 + Double(i)
            let a = Int(pos.rounded(.down)), f = pos - pos.rounded(.down)
            return RGB.mix(c[((a % 4) + 4) % 4], c[(((a + 1) % 4) + 4) % 4], f * f * (3 - 2 * f))
        }
    }

    private func blobs(_ c: [RGB], _ t: Double) -> some View {
        GeometryReader { g in
            ZStack {
                c[3].color
                ForEach(0..<3, id: \.self) { i in
                    let d = max(g.size.width, g.size.height) * 0.9
                    Circle().fill(c[i].color).frame(width: d, height: d)
                        .position(x: g.size.width * (0.5 + 0.4 * sin(t * 0.17 + Double(i) * 2.1)),
                                  y: g.size.height * (0.5 + 0.4 * cos(t * 0.13 + Double(i) * 2.1)))
                        .blur(radius: 80)
                }
            }
        }
        .clipped()
    }
}
