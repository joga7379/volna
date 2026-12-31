import SwiftUI

/// Эквалайзер.
struct EqualizerView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var player: Player

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Toggle("Эквалайзер", isOn: $settings.eqEnabled)
                    .font(.headline)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))

                HStack(spacing: 0) {
                    ForEach(EQ.frequencies.indices, id: \.self) { i in
                        EQBand(label: EQ.labels[i], value: Binding(
                            get: { settings.eqGains[i] },
                            set: { settings.eqGains[i] = $0; if !settings.eqEnabled { settings.eqEnabled = true } }))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 280)
                .opacity(settings.eqEnabled ? 1 : 0.45)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 14).fill(Theme.card))

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                    ForEach(EQ.presets) { p in
                        let on = settings.eqEnabled && settings.eqGains == p.gains
                        Button {
                            Haptics.tap()
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                settings.eqGains = p.gains
                                settings.eqEnabled = true
                            }
                        } label: {
                            Text(p.name)
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Capsule().fill(on ? Theme.accent : Theme.cardHi))
                                .foregroundStyle(on ? .black : .white)
                        }
                        .buttonStyle(PressScale())
                    }
                }

                Text(player.usingAM
                     ? "Сейчас играет Apple Music: на неё эквалайзер не действует, iOS не даёт приложениям её звук. Для неё есть системный: Настройки iOS → Музыка → Эквалайзер."
                     : "Работает для Audius, Internet Archive, подкастов и своих файлов. На Apple Music и часть радиостанций не действует.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .background(Color.black)
        .navigationTitle("Эквалайзер")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Вертикальный ползунок одной полосы.
private struct EQBand: View {
    let label: String
    @Binding var value: Double
    @State private var start: Double?
    @GestureState private var touching = false

    var body: some View {
        VStack(spacing: 10) {
            Text(value == 0 ? "0" : String(format: "%+.0f", value))
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(value == 0 ? Theme.secondary : Theme.accent)
            GeometryReader { g in
                let h = g.size.height
                let y = h * (1 - (value - EQ.range.lowerBound) / (EQ.range.upperBound - EQ.range.lowerBound))
                ZStack(alignment: .top) {
                    Capsule().fill(.white.opacity(0.12)).frame(width: 6)
                    Capsule().fill(Theme.accent).frame(width: 6, height: abs(y - h / 2)).offset(y: min(y, h / 2))
                    Circle().fill(.white).frame(width: start == nil ? 22 : 28).offset(y: y - (start == nil ? 11 : 14))
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2)
                    .updating($touching) { _, on, _ in on = true }
                    .onChanged { v in
                        let s = start ?? value
                        if start == nil { start = value }
                        let next = s - Double(v.translation.height / max(h, 1)) * 24
                        let r = min(max(next.rounded(), EQ.range.lowerBound), EQ.range.upperBound)
                        if r != value { value = r; Haptics.tap() }
                    }
                    .onEnded { _ in start = nil })
                .onChange(of: touching) { _, on in if !on { start = nil } }
                .onTapGesture(count: 2) { withAnimation { value = 0 } }
            }
            Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel("\(label) герц")
        .accessibilityValue("\(Int(value)) децибел")
        .accessibilityAdjustableAction { d in
            value = min(max(value + (d == .increment ? 1 : -1), EQ.range.lowerBound), EQ.range.upperBound)
        }
    }
}

/// Раздел настроек «Звук».
struct SoundSection: View {
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        Section {
            Toggle("Похожие после конца очереди", isOn: $settings.autoplaySimilar)
            Picker("Плавный переход", selection: $settings.crossfade) {
                Text("Выкл").tag(0)
                ForEach([3, 5, 8, 12], id: \.self) { Text("\($0) с").tag($0) }
            }
            NavigationLink { EqualizerView() } label: {
                LabeledContent("Эквалайзер", value: settings.eqEnabled ? (EQ.presets.first { $0.gains == settings.eqGains }?.name ?? "Свой") : "Выкл")
            }
        } header: { Text("Воспроизведение") } footer: {
            Text("Переход и эквалайзер работают для Audius, Internet Archive и своих файлов. На Apple Music не действуют: iOS не даёт приложениям её звук.")
        }
    }
}
