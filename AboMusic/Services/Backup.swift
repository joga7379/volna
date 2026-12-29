import SwiftUI
import UniformTypeIdentifiers

/// Резервная копия: избранное, плейлисты, история, скрытые и места в книгах — одним файлом.
/// Ключи API и сами аудиофайлы в копию не попадают.
struct BackupFile: Codable {
    static let currentVersion = 1

    var app = "AboMusic"
    var version = BackupFile.currentVersion
    var created = Date()
    var tracks: [String: Track]
    var favorites: [String]
    var recents: [String]
    var playlists: [Library.Playlist]
    var hidden: [String]
    var positions: [String: Double]
    var settings: Prefs?
    var stats: PlayStats.Store?

    struct Prefs: Codable {
        var appleMusicEnabled: Bool
        var autoplaySimilar: Bool
        var speakReplies: Bool
        var crossfade: Int?
        var eqEnabled: Bool?
        var eqGains: [Double]?
    }

    struct Summary {
        var favorites = 0, playlists = 0, recents = 0, missingFiles = 0
        var text: String {
            var s = "Избранное: +\(favorites) · плейлисты: +\(playlists) · история: +\(recents)"
            if missingFiles > 0 { s += "\nСвоих файлов нет на этом iPhone: \(missingFiles). Добавь их заново через «Добавить свои файлы»." }
            return s
        }
    }

    enum Failure: LocalizedError {
        case notBackup, newer
        var errorDescription: String? {
            switch self {
            case .notBackup: return "Это не копия АбоМьюзик, или файл повреждён."
            case .newer: return "Копия сделана в более новой версии приложения. Обнови его и попробуй снова."
            }
        }
    }

    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    static func decode(_ data: Data) throws -> BackupFile {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        struct Head: Codable { var app: String; var version: Int }
        guard let h = try? d.decode(Head.self, from: data), h.app == "AboMusic" else { throw Failure.notBackup }
        guard h.version <= currentVersion else { throw Failure.newer }
        guard let f = try? d.decode(BackupFile.self, from: data) else { throw Failure.notBackup }
        return f
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Раздел настроек «Резервная копия».
struct BackupSection: View {
    @EnvironmentObject private var library: Library
    @State private var document: BackupDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var message: String?

    private static var fileName: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return "AboMusic-\(f.string(from: Date()))"
    }

    var body: some View {
        Section {
            Button {
                do {
                    document = BackupDocument(data: try library.makeBackup().encoded())
                    exporting = true
                } catch { message = "Не удалось собрать копию: \(error.localizedDescription)" }
            } label: { Label("Сохранить копию", systemImage: "square.and.arrow.up") }
            .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: Self.fileName) { r in
                switch r {
                case .success: message = "Копия сохранена."
                case .failure(let e): message = "Не сохранилось: \(e.localizedDescription)"
                }
            }
            Button { importing = true } label: { Label("Восстановить из копии", systemImage: "arrow.counterclockwise") }
                .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
                    switch r {
                    case .success(let url): restore(url)
                    case .failure(let e): message = e.localizedDescription
                    }
                }
        } header: { Text("Резервная копия") } footer: {
            Text("Избранное, плейлисты, история и статистика одним файлом. Сохрани его в iCloud Drive: пригодится, если сертификат отзовут и приложение придётся ставить заново. Восстановление ничего не удаляет, а добавляет к тому, что есть. Ключи и скачанные треки в копию не входят.")
        }
        .alert("Резервная копия", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func restore(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try BackupFile.decode(Data(contentsOf: url))
            message = library.restore(file).text
        } catch { message = error.localizedDescription }
    }
}
