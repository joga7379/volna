import XCTest
@testable import AboMusic

func makeTrack(_ id: String, _ source: TrackSource = .audius, artist: String = "Артист", genre: String? = "Lo-Fi",
               stream: URL? = nil, duration: TimeInterval = 180) -> Track {
    Track(id: Track.makeID(source, id), source: source, sourceID: id, title: "Трек \(id)", artist: artist, album: nil,
          duration: duration, artworkURL: nil, streamURL: stream ?? URL(string: "https://example.com/\(id).mp3"),
          downloadAllowed: true, genre: genre, mood: nil, bpm: nil, localFileName: nil)
}

@MainActor
final class QueueLogicTests: XCTestCase {
    private func snap(stopped: Bool = false, paused: Bool = false, item: Bool = true, index: Int? = 0,
                      time: Double = 10, duration: Double = 200) -> AMQueueLogic.Snapshot {
        .init(stopped: stopped, paused: paused, hasItem: item, index: index, time: time, duration: duration)
    }

    func testRunStopsAtOtherSource() {
        let q = [makeTrack("1", .appleMusic), makeTrack("2", .appleMusic), makeTrack("x"), makeTrack("3", .appleMusic)]
        XCTAssertEqual(AMQueueLogic.run(queue: q, from: 0), ["1", "2"])
        XCTAssertEqual(AMQueueLogic.run(queue: q, from: 2), [])
        XCTAssertEqual(AMQueueLogic.run(queue: q, from: 3), ["3"])
    }

    func testLibraryOnlyTrackPlaysAlone() {
        let q = [makeTrack("lib-77", .appleMusic), makeTrack("2", .appleMusic)]
        XCTAssertEqual(AMQueueLogic.run(queue: q, from: 0), ["lib-77"])
        XCTAssertEqual(AMLibraryID.persistentID("lib-77"), 77)
        XCTAssertNil(AMLibraryID.persistentID("12345"))
    }

    func testUserPauseIsNotTheEnd() {
        XCTAssertEqual(AMQueueLogic.step(snap(paused: true, time: 50), lastIndex: 0, lastTime: 50, lastDuration: 200, runCount: 1), .none)
        XCTAssertEqual(AMQueueLogic.step(snap(paused: true, time: 0), lastIndex: 0, lastTime: 50, lastDuration: 200, runCount: 1), .none)
    }

    func testEndOfChain() {
        XCTAssertEqual(AMQueueLogic.step(snap(paused: true, time: 199.5), lastIndex: 0, lastTime: 199, lastDuration: 200, runCount: 1), .ended)
        XCTAssertEqual(AMQueueLogic.step(snap(paused: true, time: 0), lastIndex: 0, lastTime: 199, lastDuration: 200, runCount: 1), .ended)
        XCTAssertEqual(AMQueueLogic.step(snap(stopped: true), lastIndex: 0, lastTime: 5, lastDuration: 200, runCount: 3), .ended)
    }

    func testMoveToNext() {
        XCTAssertEqual(AMQueueLogic.step(snap(index: 1, time: 0), lastIndex: 0, lastTime: 199, lastDuration: 200, runCount: 3), .moved(1))
    }

    func testPositionSurvivesDroppedTracks() {
        // Система выбросила «b»: сообщает позицию 1, но играет «c».
        XCTAssertEqual(AMQueueLogic.position(storeID: "c", reported: 1, run: ["a", "b", "c"], lastIndex: 0), 2)
        XCTAssertEqual(AMQueueLogic.position(storeID: "a", reported: 0, run: ["a", "b", "a"], lastIndex: 2), 2)
        XCTAssertEqual(AMQueueLogic.position(storeID: nil, reported: 1, run: ["a", "b"], lastIndex: 0), 1)
        XCTAssertNil(AMQueueLogic.position(storeID: nil, reported: NSNotFound, run: ["a"], lastIndex: 0))
    }

    func testTargetDetectsEditedQueue() {
        let q = [makeTrack("1", .appleMusic), makeTrack("9", .appleMusic), makeTrack("2", .appleMusic)]
        XCTAssertNil(AMQueueLogic.target(queue: q, index: 0, movedTo: "2", delta: 1))
        XCTAssertEqual(AMQueueLogic.target(queue: q, index: 0, movedTo: "9", delta: 1), 1)
    }
}

@MainActor
final class PlayerStateTests: XCTestCase {
    func testStateRoundTripKeepsPlace() throws {
        let q = (0..<5).map { makeTrack("s\($0)") }
        let s = Player.SavedState(queue: q, index: 3, time: 42, contextID: "mix", shuffle: false, repeatMode: "all", rate: 1.25)
        let back = try JSONDecoder().decode(Player.SavedState.self, from: JSONEncoder().encode(s))
        let p = Player.shared
        p.apply(back)
        XCTAssertEqual(p.current?.sourceID, "s3")
        XCTAssertEqual(p.currentTime, 42)
        XCTAssertFalse(p.isPlaying, "после запуска музыка не должна включаться сама")
        XCTAssertEqual(p.repeatMode, .all)
        p.seek(to: 60)
        let again = p.makeState()
        XCTAssertEqual(again.time, 60)
        XCTAssertEqual(again.queue[again.index].sourceID, "s3")
    }

    func testLongQueueIsTrimmedAroundCurrent() {
        let q = (0..<1000).map { makeTrack("l\($0)") }
        Player.shared.apply(.init(queue: q, index: 500, time: 0, contextID: nil, shuffle: false, repeatMode: "off", rate: 1))
        let s = Player.shared.makeState()
        XCTAssertLessThanOrEqual(s.queue.count, 350)
        XCTAssertEqual(s.queue[s.index].sourceID, "l500")
    }

    func testBrokenIndexIsIgnored() {
        Player.shared.apply(.init(queue: [makeTrack("ok")], index: 0, time: 0, contextID: nil, shuffle: false, repeatMode: "off", rate: 1))
        Player.shared.apply(.init(queue: [makeTrack("bad")], index: 7, time: 0, contextID: nil, shuffle: false, repeatMode: "off", rate: 1))
        XCTAssertEqual(Player.shared.current?.sourceID, "ok")
    }

    /// Настоящее воспроизведение: восстановленный трек продолжается с сохранённого места,
    /// голосовая команда его приостанавливает и возвращает.
    func testRestoreThenVoiceHoldResumes() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tone.wav")
        try WAV.make(samples: [Int16](repeating: 0, count: 8000 * 40), rate: 8000).write(to: url)
        let p = Player.shared
        p.apply(.init(queue: [makeTrack("tone", stream: url, duration: 40)], index: 0, time: 20, contextID: nil,
                      shuffle: false, repeatMode: "one", rate: 1))
        p.togglePlay()
        try await wait("заиграл") { p.isPlaying && p.currentTime >= 20 }
        XCTAssertLessThan(p.currentTime, 30)
        p.beginVoiceHold()
        try await wait("замолчал") { !p.isPlaying }
        p.endVoiceHold()
        try await wait("вернулся") { p.isPlaying }
        p.pause()
        try await wait("пауза") { !p.isPlaying }
        p.beginVoiceHold()
        p.endVoiceHold()
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(p.isPlaying, "музыка стояла на паузе и должна остаться на паузе")
    }

    func wait(_ what: String, _ seconds: Double = 15, _ cond: @escaping @MainActor () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !cond() {
            if Date() > end { XCTFail("Не дождались: \(what)"); return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

final class DownloaderTests: XCTestCase {
    func testFileNames() {
        XCTAssertEqual(Downloader.fileName(source: "audius", id: "AbC1", ext: "mp3"), "audius-AbC1.mp3")
        let a = Downloader.fileName(source: "archive", id: "album.id/01 - Трек.mp3", ext: "mp3")
        let b = Downloader.fileName(source: "archive", id: "album.id/02 - Трек.mp3", ext: "mp3")
        XCTAssertFalse(a.contains("/"))
        XCTAssertNotEqual(a, b)
        XCTAssertLessThan(Downloader.fileName(source: "podcast", id: String(repeating: "https://x.y/", count: 50), ext: "mp3").utf8.count, 200)
    }

    func testDownloadReportsProgressAndDeliversFile() async throws {
        let url = URL(string: "https://raw.githubusercontent.com/joga7379/volna/main/AboMusic/Assets.xcassets/AppIcon.appiconset/icon.png")!
        final class Box: @unchecked Sendable { var v: [Double] = []; let l = NSLock() }
        let box = Box()
        let (file, _) = try await Downloader.shared.download(URLRequest(url: url), key: "t") { p in box.l.withLock { box.v.append(p) } }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(box.l.withLock { box.v }, box.l.withLock { box.v }.sorted())
    }
}
