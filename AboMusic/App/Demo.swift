#if DEBUG
import UIKit

/// Данные для автоматической проверки экранов. В обычную сборку не попадают.
@MainActor
enum Demo {
    static func seed() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo.wav")
        try? WAV.make(samples: [Int16](repeating: 0, count: 8000 * 200), rate: 8000).write(to: url)
        let art = FileManager.default.temporaryDirectory.appendingPathComponent("demo.png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { c in
            for (i, color) in [UIColor.systemPink, .systemIndigo, .systemTeal, .systemOrange].enumerated() {
                color.setFill()
                c.fill(CGRect(x: (i % 2) * 300, y: (i / 2) * 300, width: 300, height: 300))
            }
        }
        try? image.pngData()?.write(to: art)
        let names = [("Ночной рейс", "Северный ветер", "Electronic"), ("Тёплый асфальт", "Комната 12", "Hip-Hop/Rap"), ("Окна", "Мята", "Pop"), ("Дальний свет", "Северный ветер", "Electronic")]
        let tracks = names.enumerated().map { i, n in
            Track(id: "audius:demo\(i)", source: .audius, sourceID: "demo\(i)", title: n.0, artist: n.1, album: nil, duration: 200,
                  artworkURL: art, streamURL: url, downloadAllowed: true, genre: n.2, mood: nil, bpm: nil, localFileName: nil)
        }
        if PlayStats.shared.store.entries.isEmpty {
            for (i, t) in tracks.enumerated() { PlayStats.shared.add(t, seconds: Double(9000 - i * 1700), date: Date()) }
        }
        Player.shared.apply(.init(queue: tracks, index: 0, time: 73, contextID: nil, shuffle: false, repeatMode: "off", rate: 1))
    }
}
#endif
