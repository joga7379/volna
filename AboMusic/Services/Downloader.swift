import Foundation

/// Загрузки с настоящим прогрессом (делегат URLSession сообщает о каждом полученном куске).
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = Downloader()

    private struct Job {
        let onProgress: @Sendable (Double) -> Void
        let done: CheckedContinuation<(URL, URLResponse), Error>
        var lastSent: Double = 0
    }

    private var jobs: [Int: Job] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private let lock = NSLock()
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpMaximumConnectionsPerHost = 3
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()

    /// Возвращает временный файл (его нужно перенести) и ответ сервера.
    func download(_ req: URLRequest, key: String, onProgress: @escaping @Sendable (Double) -> Void) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { c in
            let task = session.downloadTask(with: req)
            lock.withLock {
                jobs[task.taskIdentifier] = Job(onProgress: onProgress, done: c)
                tasks[key] = task
            }
            task.taskDescription = key
            task.resume()
        }
    }

    func cancel(_ key: String) { lock.withLock { tasks[key] }?.cancel() }

    private func take(_ task: URLSessionTask) -> Job? {
        lock.withLock {
            if let k = task.taskDescription { tasks[k] = nil }
            return jobs.removeValue(forKey: task.taskIdentifier)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        // Не чаще чем раз в процент, иначе интерфейс захлебнётся обновлениями.
        let report: (@Sendable (Double) -> Void)? = lock.withLock {
            guard var j = jobs[downloadTask.taskIdentifier], p - j.lastSent >= 0.01 || p >= 1 else { return nil }
            j.lastSent = p
            jobs[downloadTask.taskIdentifier] = j
            return j.onProgress
        }
        report?(min(p, 1))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Файл живёт только до выхода из этого метода — сразу переносим.
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: keep)
            let resp = downloadTask.response ?? URLResponse()
            take(downloadTask)?.done.resume(returning: (keep, resp))
        } catch {
            take(downloadTask)?.done.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        take(task)?.done.resume(throwing: error ?? URLError(.unknown))
    }

    /// Имя файла из id трека: без «/», «:» и прочего, что ломает путь, и не слишком длинное.
    static func fileName(source: String, id: String, ext: String) -> String {
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        if id.count <= 60, id.unicodeScalars.allSatisfy(ok.contains) { return "\(source)-\(id).\(ext)" }
        var h: UInt64 = 0xcbf29ce484222325
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let clean = String(id.unicodeScalars.map { ok.contains($0) ? Character($0) : "_" }.suffix(40))
        return "\(source)-\(clean)-\(String(h, radix: 16)).\(ext)"
    }
}
