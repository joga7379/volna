import AVFoundation
import MediaToolbox
import os

/// Эквалайзер: 6 полос, ±12 дБ. Работает там, где звук играет само приложение
/// (Audius, Internet Archive, подкасты, свои файлы). До Apple Music iOS не допускает.
enum EQ {
    static let frequencies: [Double] = [60, 150, 400, 1000, 2400, 12000]
    static let labels = ["60", "150", "400", "1K", "2,4K", "12K"]
    static let range: ClosedRange<Double> = -12...12

    struct Preset: Identifiable, Hashable {
        let name: String
        let gains: [Double]
        var id: String { name }
    }

    static let presets: [Preset] = [
        .init(name: "Ровно", gains: [0, 0, 0, 0, 0, 0]),
        .init(name: "Бас", gains: [7, 5, 1, 0, 0, 1]),
        .init(name: "Вокал", gains: [-3, -1, 2, 4, 3, 0]),
        .init(name: "Рок", gains: [5, 3, -1, 1, 3, 4]),
        .init(name: "Электроника", gains: [6, 3, -1, 0, 2, 5]),
        .init(name: "Хип-хоп", gains: [6, 4, 0, 1, -1, 2]),
        .init(name: "Акустика", gains: [2, 2, 1, 1, 2, 3])
    ]

    static func isFlat(_ g: [Double]) -> Bool { g.allSatisfy { abs($0) < 0.1 } }
}

/// Один фильтр эквалайзера (peaking EQ, формулы из RBJ Audio EQ Cookbook).
struct Biquad: Equatable {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    static func peaking(frequency: Double, gain: Double, rate: Double, q: Double = 0.9) -> Biquad {
        guard abs(gain) >= 0.1, rate > 0, frequency < rate * 0.45 else { return Biquad() }
        let a = pow(10, gain / 40), w = 2 * Double.pi * frequency / rate
        let alpha = sin(w) / (2 * q), c = cos(w)
        let n = 1 + alpha / a
        return Biquad(b0: Float((1 + alpha * a) / n), b1: Float(-2 * c / n), b2: Float((1 - alpha * a) / n),
                      a1: Float(-2 * c / n), a2: Float((1 - alpha / a) / n))
    }
}

/// Обработка звука в потоке аудиодвижка: без выделения памяти и без ожидания замков.
final class EQKernel: @unchecked Sendable {
    static let maxChannels = 8
    static let bands = EQ.frequencies.count

    private struct Params { var gains = [Double](repeating: 0, count: EQKernel.bands); var version = 0 }
    private let params = OSAllocatedUnfairLock(initialState: Params())

    // Всё ниже трогает только звуковой поток.
    private var seen = -1
    private var rate: Double = 44100
    private var channels = 2
    private var interleaved = false
    private var usable = false
    private var preamp: Float = 1
    private let filters = UnsafeMutablePointer<Biquad>.allocate(capacity: EQKernel.bands)
    private let state = UnsafeMutablePointer<Float>.allocate(capacity: EQKernel.bands * EQKernel.maxChannels * 2)

    init() {
        filters.initialize(repeating: Biquad(), count: Self.bands)
        state.initialize(repeating: 0, count: Self.bands * Self.maxChannels * 2)
    }

    deinit {
        filters.deallocate()
        state.deallocate()
    }

    func set(_ gains: [Double]) {
        guard gains.count == Self.bands else { return }
        params.withLock { $0.gains = gains; $0.version += 1 }
    }

    func prepare(_ f: AudioStreamBasicDescription) {
        rate = f.mSampleRate
        channels = min(Int(f.mChannelsPerFrame), Self.maxChannels)
        interleaved = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        usable = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
            && Int(f.mChannelsPerFrame) <= Self.maxChannels
        seen = -1
        state.update(repeating: 0, count: Self.bands * Self.maxChannels * 2)
    }

    private func refresh() {
        // Если замок занят, подхватим новые значения на следующем куске.
        _ = params.withLockIfAvailable { p in
            guard p.version != seen else { return }
            seen = p.version
            var top = 0.0
            for i in 0..<Self.bands {
                filters[i] = .peaking(frequency: EQ.frequencies[i], gain: p.gains[i], rate: rate)
                top = max(top, p.gains[i])
            }
            // Запас, чтобы поднятые полосы не хрипели.
            preamp = Float(pow(10, -top * 0.7 / 20))
        }
    }

    func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard usable, frames > 0 else { return }
        refresh()
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        if interleaved {
            guard let b = buffers.first, let data = b.mData?.assumingMemoryBound(to: Float.self) else { return }
            let n = min(frames, Int(b.mDataByteSize) / (4 * max(channels, 1)))
            for ch in 0..<channels { run(data + ch, stride: channels, frames: n, channel: ch) }
        } else {
            for (ch, b) in buffers.enumerated() where ch < channels {
                guard let data = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                run(data, stride: 1, frames: min(frames, Int(b.mDataByteSize) / 4), channel: ch)
            }
        }
    }

    private func run(_ x: UnsafeMutablePointer<Float>, stride s: Int, frames: Int, channel: Int) {
        let g = preamp
        if g != 1 { for i in 0..<frames { x[i * s] *= g } }
        for band in 0..<Self.bands {
            let f = filters[band]
            if f.b0 == 1 && f.b1 == 0 && f.a1 == 0 { continue }
            let z = state + (channel * Self.bands + band) * 2
            var z1 = z[0], z2 = z[1]
            for i in 0..<frames {
                let v = x[i * s]
                let y = f.b0 * v + z1
                z1 = f.b1 * v - f.a1 * y + z2
                z2 = f.b2 * v - f.a2 * y
                x[i * s] = y
            }
            z[0] = z1.isFinite ? z1 : 0
            z[1] = z2.isFinite ? z2 : 0
        }
        for i in 0..<frames { x[i * s] = min(max(x[i * s], -1), 1) }
    }
}

/// Подключает эквалайзер к дорожке AVPlayer.
enum EQTap {
    static func mix(for track: AVAssetTrack, kernel: EQKernel) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(kernel).toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in
                Unmanaged<EQKernel>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<EQKernel>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                Unmanaged<EQKernel>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(buffers, frames: Int(framesOut.pointee))
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else {
            Unmanaged.passUnretained(kernel).release()
            return nil
        }
        let p = AVMutableAudioMixInputParameters(track: track)
        p.audioTapProcessor = tap
        let m = AVMutableAudioMix()
        m.inputParameters = [p]
        return m
    }
}
