import XCTest
@testable import AboMusic

final class PaletteTests: XCTestCase {
    private func pixels(_ c: [(UInt8, UInt8, UInt8)], each: Int = 100) -> [UInt8] {
        var out: [UInt8] = []
        for p in c { for _ in 0..<each { out += [p.0, p.1, p.2, 255] } }
        return out
    }

    func testAlwaysFourReadableColors() {
        for set in [[(255, 255, 255)], [(0, 0, 0)], [(255, 0, 0), (0, 0, 255)], [(250, 240, 10), (10, 200, 80), (30, 30, 30), (240, 0, 120), (90, 90, 90)]] as [[(UInt8, UInt8, UInt8)]] {
            let p = Palette.extract(rgba: pixels(set))
            XCTAssertEqual(p.count, 4)
            for c in p { XCTAssertLessThanOrEqual(0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b, 0.39) }
        }
        XCTAssertEqual(Palette.extract(rgba: []), Palette.fallback)
    }

    func testKeepsMainColors() {
        let p = Palette.extract(rgba: pixels([(255, 0, 0), (0, 0, 255)]))
        XCTAssertTrue(p.contains { $0.r > 0.8 && $0.b < 0.1 })
        XCTAssertTrue(p.contains { $0.b > 0.8 && $0.r < 0.1 })
    }

    func testMeshStaysInBounds() {
        for t in stride(from: 0.0, to: 500, by: 3.7) {
            XCTAssertEqual(LiveBackground.points(t).count, 9)
            XCTAssertTrue(LiveBackground.points(t).allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
            XCTAssertEqual(LiveBackground.mesh(Palette.fallback, t).count, 9)
        }
    }
}

@MainActor
final class BackupTests: XCTestCase {
    func testRoundTripMergesWithoutLosing() throws {
        let lib = Library.shared
        let mark = UUID().uuidString.prefix(6)
        let a = makeTrack("b1-\(mark)"), b = makeTrack("b2-\(mark)")
        lib.toggleFavorite(a)
        let pl = lib.createPlaylist("Тест \(mark)", tracks: [a, b])
        let data = try lib.makeBackup().encoded()
        XCTAssertNil(String(data: data, encoding: .utf8)?.range(of: "apiKey", options: .caseInsensitive))

        lib.toggleFavorite(a)
        lib.deletePlaylist(pl.id)
        let mine = lib.createPlaylist("Моё \(mark)", tracks: [b])

        let file = try BackupFile.decode(data)
        lib.restore(file)
        XCTAssertTrue(lib.isFavorite(a))
        XCTAssertEqual(lib.playlists.first { $0.id == pl.id }?.trackIDs, [a.id, b.id])
        XCTAssertNotNil(lib.playlists.first { $0.id == mine.id }, "свои плейлисты не должны пропадать")

        let before = lib.favorites.count, count = lib.playlists.count
        lib.restore(file)
        XCTAssertEqual(lib.favorites.count, before, "повторное восстановление не должно дублировать")
        XCTAssertEqual(lib.playlists.count, count)
        lib.deletePlaylist(pl.id); lib.deletePlaylist(mine.id); lib.toggleFavorite(a)
    }

    func testMissingLocalFilesAreReported() {
        var t = makeTrack("ghost", .local)
        t.localFileName = "local-ghost.mp3"
        let f = BackupFile(tracks: [t.id: t], favorites: [t.id], recents: [], playlists: [], hidden: [], positions: [:])
        XCTAssertEqual(Library.shared.restore(f).missingFiles, 1)
        XCTAssertFalse(Library.shared.isFavorite(t))
    }

    func testRejectsForeignFiles() {
        XCTAssertThrowsError(try BackupFile.decode(Data("{\"a\":1}".utf8)))
        XCTAssertThrowsError(try BackupFile.decode(Data("мусор".utf8)))
        XCTAssertThrowsError(try BackupFile.decode(Data("{\"app\":\"AboMusic\",\"version\":99}".utf8)))
    }
}

@MainActor
final class SleepTimerTests: XCTestCase {
    func testGainIsSmooth() {
        XCTAssertEqual(SleepTimer.gain(remaining: 30, fade: 20), 1)
        XCTAssertEqual(SleepTimer.gain(remaining: 0, fade: 20), 0)
        var last: Float = 1
        for r in stride(from: 20.0, through: 0, by: -0.5) {
            let g = SleepTimer.gain(remaining: r, fade: 20)
            XCTAssertLessThanOrEqual(g, last)
            last = g
        }
    }

    func testEndOfTrackStopsBeforeNext() async throws {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("short.wav")
        try WAV.make(samples: [Int16](repeating: 0, count: 8000 * 14), rate: 8000).write(to: url)
        let p = Player.shared
        p.apply(.init(queue: [makeTrack("n1", stream: url, duration: 14), makeTrack("n2", stream: url, duration: 14)], index: 0,
                      time: 8, contextID: nil, shuffle: false, repeatMode: "off", rate: 1))
        p.togglePlay()
        let end = Date().addingTimeInterval(10)
        while !p.isPlaying, Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        SleepTimer.shared.start(.endOfTrack)
        while SleepTimer.shared.mode != nil, Date() < end.addingTimeInterval(15) { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(SleepTimer.shared.mode)
        XCTAssertFalse(p.isPlaying)
        XCTAssertEqual(p.current?.sourceID, "n1", "следующий трек не должен включиться")
    }
}
