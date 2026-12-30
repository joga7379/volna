import XCTest
import AVFoundation
@testable import AboMusic

final class EqualizerTests: XCTestCase {
    private let rate = 44100.0

    private func level(_ freq: Double, gains: [Double]) -> Double {
        let k = EQKernel()
        k.set(gains)
        k.prepare(AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved, mBytesPerPacket: 4, mFramesPerPacket: 1,
            mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0))
        let n = 44100
        let step: Double = 2.0 * Double.pi * freq / rate
        var x = [Float]()
        for i in 0..<n { x.append(Float(0.1 * sin(step * Double(i)))) }
        x.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            k.process(&list, frames: n)
        }
        XCTAssertTrue(x.allSatisfy(\.isFinite))
        var sum: Double = 0
        for v in x[(n / 2)...] { sum += Double(v) * Double(v) }
        let rms: Double = (sum / Double(n / 2)).squareRoot()
        return 20 * log10(rms / (0.1 / 2.0.squareRoot()))
    }

    func testFlatDoesNothing() {
        for f in [60.0, 1000, 10000] { XCTAssertEqual(level(f, gains: [0, 0, 0, 0, 0, 0]), 0, accuracy: 0.05) }
    }

    func testBandBoostsItsFrequencyOnly() {
        let g = [0.0, 0, 0, 10, 0, 0]
        XCTAssertEqual(level(1000, gains: g) - level(30, gains: g), 10, accuracy: 0.7)
    }

    func testCut() {
        XCTAssertEqual(level(60, gains: [-12, 0, 0, 0, 0, 0]), -12, accuracy: 0.7)
    }

    func testExtremeSettingsStayStable() {
        for f in EQ.frequencies { XCTAssertLessThan(level(f, gains: [12, 12, 12, 12, 12, 12]), 21) }
        XCTAssertTrue(EQ.presets.allSatisfy { $0.gains.count == EQ.frequencies.count })
    }
}

@MainActor
final class StatsTests: XCTestCase {
    private func make() -> PlayStats {
        PlayStats(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }
    private func date(_ s: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func testMonthAndYear() {
        let s = make()
        s.add(makeTrack("1", artist: "А"), seconds: 600, date: date("2027-01-10 12:00"))
        s.add(makeTrack("2", artist: "Б"), seconds: 900, date: date("2027-01-11 12:00"))
        s.add(makeTrack("1", artist: "А"), seconds: 1200, date: date("2027-02-01 12:00"))
        s.add(makeTrack("r", .radio, artist: "Станция"), seconds: 3600, date: date("2027-02-01 13:00"))
        XCTAssertEqual(s.report("2027-01").artists.map(\.name), ["Б", "А"])
        let y = s.report("2027")
        XCTAssertEqual(y.artists.map(\.name), ["А", "Б"], "радиостанции в артисты не попадают")
        XCTAssertEqual(y.total, 6300)
        XCTAssertEqual(y.days, 3)
    }

    func testTicksIgnoreGaps() {
        let s = make(), t = makeTrack("1"), d = date("2027-01-10 12:00")
        s.tick(t, now: d)
        s.tick(t, now: d.addingTimeInterval(0.5))
        s.tick(t, now: d.addingTimeInterval(500))
        s.tick(t, now: d.addingTimeInterval(500.5))
        XCTAssertEqual(s.report("2027").total, 1, accuracy: 0.01)
    }

    func testMergeTwiceDoesNotDouble() {
        let a = make(), b = make()
        a.add(makeTrack("1"), seconds: 100, date: date("2027-01-10 12:00"))
        b.merge(a.store); b.merge(a.store)
        XCTAssertEqual(b.report("2027").total, 100)
    }

    func testText() {
        XCTAssertEqual(StatsView.time(3900), "1 ч 5 мин")
        XCTAssertEqual([1, 2, 5, 11, 21, 22].map { StatsView.plural($0, "день", "дня", "дней") }, ["день", "дня", "дней", "дней", "день", "дня"])
    }
}

@MainActor
final class CrossfadeTests: XCTestCase {
    func testRules() {
        let a = makeTrack("a"), b = makeTrack("b")
        XCTAssertTrue(Player.canCrossfade(from: a, to: b, duration: 180, seconds: 5))
        XCTAssertFalse(Player.canCrossfade(from: a, to: b, duration: 180, seconds: 0))
        XCTAssertFalse(Player.canCrossfade(from: a, to: b, duration: 12, seconds: 5))
        XCTAssertFalse(Player.canCrossfade(from: a, to: makeTrack("c", .appleMusic), duration: 180, seconds: 5))
        XCTAssertFalse(Player.canCrossfade(from: a, to: makeTrack("r", .radio), duration: 180, seconds: 5))
        var x = a, y = b
        x.album = "Альбом"; y.album = "Альбом"
        XCTAssertFalse(Player.canCrossfade(from: x, to: y, duration: 180, seconds: 5))
    }

    /// Настоящий переход между двумя файлами, с включённым эквалайзером.
    func testCrossfadeMovesToNextTrackAndKeepsPlaying() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cf.wav")
        var tone = [Int16]()
        let step: Double = 2.0 * Double.pi * 440.0 / 44100.0
        for i in 0..<(44100 * 20) { tone.append(Int16(3000.0 * sin(step * Double(i)))) }
        try WAV.make(samples: tone, rate: 44100).write(to: url)
        let s = AppSettings.shared
        s.crossfade = 3; s.eqGains = EQ.presets[1].gains; s.eqEnabled = true
        defer { s.crossfade = 0; s.eqEnabled = false }
        let p = Player.shared
        p.apply(.init(queue: [makeTrack("c1", stream: url, duration: 20), makeTrack("c2", stream: url, duration: 20), makeTrack("c3", stream: url, duration: 20)],
                      index: 0, time: 12, contextID: nil, shuffle: false, repeatMode: "off", rate: 1))
        p.togglePlay()
        let end = Date().addingTimeInterval(30)
        while p.current?.sourceID == "c1", Date() < end { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(p.current?.sourceID, "c2")
        try await Task.sleep(for: .seconds(6))
        XCTAssertEqual(p.current?.sourceID, "c2", "переход должен случиться один раз")
        XCTAssertTrue(p.isPlaying)
        XCTAssertGreaterThan(p.currentTime, 3)
        p.pause()
        try await Task.sleep(for: .seconds(1))
        XCTAssertFalse(p.isPlaying)
    }
}
