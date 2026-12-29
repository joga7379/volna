import Foundation

/// Музыкальный ассистент: LLM с инструментами, которые реально управляют плеером и медиатекой.
@MainActor
final class Assistant: ObservableObject {
    static let shared = Assistant()

    struct Message: Identifiable, Equatable {
        enum Role { case user, assistant, action }
        let id = UUID()
        let role: Role
        var text: String
    }

    @Published private(set) var messages: [Message] = [
        Message(role: .assistant, text: "Привет! Скажи, что включить: настроение, жанр, артиста или «сет на 30 минут для пробежки».")
    ]
    @Published private(set) var isThinking = false

    /// История в формате выбранного API.
    private var history: [[String: Any]] = []
    private var historyProvider: AppSettings.AIProvider?
    /// Треки, которые ассистент видел в результатах инструментов (id → трек).
    private var seen: [String: Track] = [:]

    func reset() {
        history = []
        seen = [:]
        messages = [Message(role: .assistant, text: "Начнём заново. Что поставить?")]
    }

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking else { return }
        let settings = AppSettings.shared
        messages.append(Message(role: .user, text: trimmed))
        guard !settings.effectiveAIKey.isEmpty else {
            messages.append(Message(role: .assistant, text: "Добавь ключ API в Настройках (вкладка «Ещё»), и я заработаю."))
            return
        }
        if historyProvider != settings.aiProvider { history = []; historyProvider = settings.aiProvider }
        isThinking = true
        defer { isThinking = false }

        do {
            let reply: String
            switch settings.aiProvider {
            case .anthropic: reply = try await runAnthropic(user: trimmed)
            case .openai: reply = try await runOpenAI(user: trimmed, url: "https://api.openai.com/v1/chat/completions")
            case .gemini: reply = try await runGemini(user: trimmed)
            }
            let final = reply.isEmpty ? "Готово." : reply
            messages.append(Message(role: .assistant, text: final))
            if settings.speakReplies { Voice.shared.speak(final) }
        } catch {
            messages.append(Message(role: .assistant, text: "Ошибка: \(error.localizedDescription)"))
        }
        trimHistory()
    }

    private func trimHistory() {
        // Держим контекст коротким: последние ~30 сообщений,
        // начинаем всегда с обычной реплики пользователя.
        guard history.count > 30 else { return }
        var cut = history.count - 30
        while cut < history.count {
            let m = history[cut]
            let geminiText = ((m["parts"] as? [[String: Any]])?.first?["text"]) is String
            let isUserText = (m["role"] as? String) == "user" && ((m["content"] is String) || geminiText)
            if isUserText { break }
            cut += 1
        }
        history.removeFirst(cut)
    }

    // MARK: Системная подсказка

    private var systemPrompt: String {
        let p = Player.shared
        var now = "Сейчас ничего не играет."
        if let t = p.current {
            now = "Сейчас: «\(t.title)» — \(t.artist) (\(t.source.title)), \(p.isPlaying ? "играет" : "пауза"). В очереди дальше: \(p.upNext.count)."
        }
        return """
        Ты — музыкальный ассистент в iOS-плеере «АбоМьюзик». Отвечай по-русски, коротко (1–2 предложения), дружелюбно.
        Каталоги: Audius (независимые артисты, много хип-хопа, электроники, битов), интернет-радио (тысячи живых станций по жанрам) и личные файлы пользователя.
        \(AppSettings.shared.appleMusicEnabled
            ? "Подключён Apple Music (полный каталог, в том числе российский и западный мейнстрим) — для известных артистов ищи в нём (source=apple_music)."
            : "Мейнстримных артистов с крупных лейблов в каталогах обычно нет — если не нашёл, честно скажи и предложи похожее по настроению.")
        Всегда используй инструменты, чтобы найти и включить музыку, а не просто советуй. Для «сета» или «плейлиста» ищи несколькими запросами,
        собирай 10–20 треков и учитывай длительность, если пользователь назвал время. Включай только треки с id из результатов инструментов.
        \(now)
        """
    }

    // MARK: Инструменты

    private struct Tool {
        let name: String
        let description: String
        let properties: [String: Any]
        let required: [String]

        var schema: [String: Any] {
            ["type": "object", "properties": properties, "required": required]
        }
    }

    private let tools: [Tool] = [
        Tool(name: "search_tracks",
             description: "Поиск треков в Apple Music и Audius (или живых радиостанций, source=radio) по запросу: название, артист, жанр, настроение (лучше на английском: 'lofi', 'phonk', 'trap beat').",
             properties: [
                "query": ["type": "string"],
                "source": ["type": "string", "enum": ["all", "apple_music", "audius", "radio"]] as [String: Any]
             ],
             required: ["query"]),
        Tool(name: "get_trending",
             description: "Популярные сейчас треки (source=apple_music — чарт России в Apple Music). genre для Audius: Electronic, Hip-Hop/Rap, Lo-Fi, Pop, Rock, Ambient, House, Techno, Trap, R&B/Soul, Alternative и др.",
             properties: [
                "source": ["type": "string", "enum": ["audius", "apple_music"]] as [String: Any],
                "genre": ["type": "string"]
             ],
             required: ["source"]),
        Tool(name: "get_library",
             description: "Треки пользователя: избранное, недавние, скачанные/свои файлы, или список плейлистов.",
             properties: ["kind": ["type": "string", "enum": ["favorites", "recent", "offline", "playlists"]] as [String: Any]],
             required: ["kind"]),
        Tool(name: "play_tracks",
             description: "Включить треки по id. mode: replace — заменить очередь и начать; next — сразу после текущего; append — в конец очереди.",
             properties: [
                "track_ids": ["type": "array", "items": ["type": "string"]] as [String: Any],
                "mode": ["type": "string", "enum": ["replace", "next", "append"]] as [String: Any]
             ],
             required: ["track_ids"]),
        Tool(name: "start_radio",
             description: "Бесконечное радио из похожих треков на основе текущего трека (или указанного track_id).",
             properties: ["track_id": ["type": "string"]],
             required: []),
        Tool(name: "control",
             description: "Управление плеером.",
             properties: ["action": ["type": "string", "enum": ["pause", "resume", "next", "previous", "shuffle_on", "shuffle_off", "repeat_one", "repeat_all", "repeat_off", "like", "clear_queue"]] as [String: Any]],
             required: ["action"]),
        Tool(name: "sleep_timer",
             description: "Таймер сна: музыка плавно стихнет и остановится. minutes — через сколько минут; end_of_track=true — в конце текущего трека; minutes=0 — выключить таймер.",
             properties: ["minutes": ["type": "integer"], "end_of_track": ["type": "boolean"]],
             required: []),
        Tool(name: "create_playlist",
             description: "Сохранить плейлист в медиатеку.",
             properties: [
                "name": ["type": "string"],
                "track_ids": ["type": "array", "items": ["type": "string"]] as [String: Any]
             ],
             required: ["name", "track_ids"]),
        Tool(name: "now_playing",
             description: "Что играет сейчас и что дальше в очереди.",
             properties: [:],
             required: [])
    ]

    private func summarize(_ tracks: [Track], limit: Int = 25) -> [[String: Any]] {
        tracks.prefix(limit).map { t in
            seen[t.id] = t
            return t.assistantSummary
        }
    }

    private func lookup(_ id: String) -> Track? {
        seen[id] ?? Library.shared.track(id) ?? Player.shared.queue.first { $0.id == id }
    }

    private func runTool(_ name: String, _ input: [String: Any]) async -> String {
        let player = Player.shared
        let library = Library.shared
        var result: [String: Any]

        switch name {
        case "search_tracks":
            let q = input["query"] as? String ?? ""
            let src = input["source"] as? String ?? "all"
            if src == "radio" {
                let list = ((try? await Catalog.radio.byTag(q)) ?? []) + ((try? await Catalog.radio.search(q)) ?? [])
                result = ["tracks": summarize(list)]
            } else {
                let sources: Set<TrackSource> = src == "audius" ? [.audius]
                    : src == "apple_music" ? [.appleMusic] : [.appleMusic, .audius]
                let r = await Catalog.search(q, sources: sources)
                result = ["tracks": summarize(r.tracks), "errors": r.errors]
            }

        case "get_trending":
            let genre = input["genre"] as? String
            do {
                let list: [Track]
                if (input["source"] as? String) == "apple_music" {
                    list = try await Catalog.appleMusic.chart("ru", limit: 50)
                } else {
                    list = try await Catalog.audius.trending(genre: genre)
                }
                result = ["tracks": summarize(list)]
            } catch {
                result = ["error": error.localizedDescription]
            }

        case "get_library":
            switch input["kind"] as? String {
            case "favorites": result = ["tracks": summarize(library.favoriteTracks, limit: 50)]
            case "recent": result = ["tracks": summarize(library.recentTracks, limit: 30)]
            case "offline": result = ["tracks": summarize(library.offlineTracks, limit: 50)]
            default:
                result = ["playlists": library.playlists.map { p in
                    ["name": p.name, "tracks": summarize(library.tracks(in: p), limit: 50)] as [String: Any]
                }]
            }

        case "play_tracks":
            let ids = input["track_ids"] as? [String] ?? []
            let list = ids.compactMap(lookup)
            if list.isEmpty {
                result = ["error": "Неизвестные id. Сначала найди треки через search_tracks."]
            } else {
                switch input["mode"] as? String {
                case "next": for t in list.reversed() { player.playNext(t) }
                case "append": player.enqueue(list)
                default: player.play(list)
                }
                messages.append(Message(role: .action, text: "▶︎ \(list.count == 1 ? "«\(list[0].title)»" : "\(list.count) треков")"))
                result = ["ok": true, "count": list.count]
            }

        case "start_radio":
            if let id = input["track_id"] as? String, let t = lookup(id) {
                if player.current?.id != t.id { player.play(t) }
                player.extendWithSimilar(seed: t)
                result = ["ok": true]
            } else if let t = player.current {
                player.extendWithSimilar(seed: t)
                result = ["ok": true]
            } else {
                result = ["error": "Ничего не играет — сначала включи трек."]
            }
            messages.append(Message(role: .action, text: "📻 Радио по похожим"))

        case "control":
            let action = input["action"] as? String ?? ""
            switch action {
            case "pause": player.pause()
            case "resume": player.resume()
            case "next": player.next()
            case "previous": player.previous()
            case "shuffle_on": player.shuffle = true
            case "shuffle_off": player.shuffle = false
            case "repeat_one": player.repeatMode = .one
            case "repeat_all": player.repeatMode = .all
            case "repeat_off": player.repeatMode = .off
            case "like": if let t = player.current, !library.isFavorite(t) { library.toggleFavorite(t) }
            case "clear_queue": player.clearUpNext()
            default: break
            }
            result = ["ok": true]

        case "sleep_timer":
            let minutes = (input["minutes"] as? NSNumber)?.intValue ?? 0
            if input["end_of_track"] as? Bool == true {
                SleepTimer.shared.start(.endOfTrack)
                messages.append(Message(role: .action, text: "🌙 Таймер: до конца трека"))
            } else if minutes > 0 {
                SleepTimer.shared.start(.minutes(min(minutes, 600)))
                messages.append(Message(role: .action, text: "🌙 Таймер: \(minutes) мин"))
            } else {
                SleepTimer.shared.cancel()
                messages.append(Message(role: .action, text: "🌙 Таймер выключен"))
            }
            result = ["ok": true]

        case "create_playlist":
            let ids = input["track_ids"] as? [String] ?? []
            let list = ids.compactMap(lookup)
            let p = library.createPlaylist(input["name"] as? String ?? "Плейлист", tracks: list)
            messages.append(Message(role: .action, text: "💾 Плейлист «\(p.name)» · \(list.count)"))
            result = ["ok": true, "saved": list.count]

        case "now_playing":
            result = [
                "current": player.current.map { summarize([$0]).first as Any } ?? NSNull(),
                "playing": player.isPlaying,
                "up_next": summarize(player.upNext, limit: 15)
            ]

        default:
            result = ["error": "Нет такого инструмента"]
        }

        let data = (try? JSONSerialization.data(withJSONObject: result)) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    // MARK: Anthropic

    private func runAnthropic(user: String) async throws -> String {
        let s = AppSettings.shared
        history.append(["role": "user", "content": user])
        let toolDefs = tools.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] as [String: Any] }

        for _ in 0..<8 {
            let body: [String: Any] = [
                "model": s.aiModel,
                "max_tokens": 1024,
                "system": systemPrompt,
                "tools": toolDefs,
                "messages": history
            ]
            let resp = try await post("https://api.anthropic.com/v1/messages", body: body, headers: [
                "x-api-key": s.effectiveAIKey,
                "anthropic-version": "2023-06-01"
            ])
            let content = resp["content"] as? [[String: Any]] ?? []
            history.append(["role": "assistant", "content": content])

            let toolUses = content.filter { ($0["type"] as? String) == "tool_use" }
            let text = content.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            if toolUses.isEmpty { return text }

            var results: [[String: Any]] = []
            for use in toolUses {
                let out = await runTool(use["name"] as? String ?? "", use["input"] as? [String: Any] ?? [:])
                results.append(["type": "tool_result", "tool_use_id": use["id"] as? String ?? "", "content": out])
            }
            history.append(["role": "user", "content": results])
        }
        return "Готово."
    }

    // MARK: OpenAI

    /// OpenAI Chat Completions; Gemini работает через совместимый с OpenAI адрес.
    private func runOpenAI(user: String, url: String) async throws -> String {
        let s = AppSettings.shared
        history.append(["role": "user", "content": user])
        let toolDefs = tools.map {
            ["type": "function", "function": ["name": $0.name, "description": $0.description, "parameters": $0.schema] as [String: Any]] as [String: Any]
        }

        for _ in 0..<8 {
            let body: [String: Any] = [
                "model": s.aiModel,
                "messages": [["role": "system", "content": systemPrompt]] + history,
                "tools": toolDefs
            ]
            let resp = try await post(url, body: body, headers: [
                "Authorization": "Bearer \(s.effectiveAIKey)"
            ])
            guard let choice = (resp["choices"] as? [[String: Any]])?.first,
                  let msg = choice["message"] as? [String: Any] else { throw APIError.message("Пустой ответ модели") }
            var stored: [String: Any] = ["role": "assistant", "content": msg["content"] ?? NSNull()]
            let calls = msg["tool_calls"] as? [[String: Any]] ?? []
            if !calls.isEmpty { stored["tool_calls"] = calls }
            history.append(stored)
            if calls.isEmpty { return msg["content"] as? String ?? "" }

            for call in calls {
                let fn = call["function"] as? [String: Any] ?? [:]
                let argsString = fn["arguments"] as? String ?? "{}"
                let args = (try? JSONSerialization.jsonObject(with: Data(argsString.utf8))) as? [String: Any] ?? [:]
                let out = await runTool(fn["name"] as? String ?? "", args)
                history.append(["role": "tool", "tool_call_id": call["id"] as? String ?? "", "content": out])
            }
        }
        return "Готово."
    }

    // MARK: Gemini (родной протокол: ключи AQ.… не принимаются OpenAI-совместимым адресом)

    /// JSON Schema → схема Gemini (типы в верхнем регистре).
    private func geminiSchema(_ v: Any) -> Any {
        if let d = v as? [String: Any] {
            var out: [String: Any] = [:]
            for (k, val) in d {
                if k == "type", let t = val as? String { out[k] = t.uppercased() }
                else if k == "required", let r = val as? [String], r.isEmpty { continue }
                else { out[k] = geminiSchema(val) }
            }
            return out
        }
        if let a = v as? [Any] { return a.map(geminiSchema) }
        return v
    }

    private func runGemini(user: String) async throws -> String {
        let s = AppSettings.shared
        history.append(["role": "user", "parts": [["text": user]]])
        let decls: [[String: Any]] = tools.map { t in
            var d: [String: Any] = ["name": t.name, "description": t.description]
            if !t.properties.isEmpty { d["parameters"] = geminiSchema(t.schema) }
            return d
        }
        let chosen = s.aiModel.trimmingCharacters(in: .whitespaces)
        // Запасные модели на случай перегрузки (503) или исчерпанного лимита (429).
        var models: [String] = []
        for m in [chosen, "gemini-flash-latest", "gemini-flash-lite-latest", "gemini-pro-latest"] where !m.isEmpty && !models.contains(m) { models.append(m) }

        for _ in 0..<8 {
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": systemPrompt]]],
                "contents": history,
                "tools": [["functionDeclarations": decls]]
            ]
            let resp = try await geminiPost(body: body, key: s.effectiveAIKey, models: models)
            guard let cand = (resp["candidates"] as? [[String: Any]])?.first,
                  let content = cand["content"] as? [String: Any] else {
                let reason = ((resp["promptFeedback"] as? [String: Any])?["blockReason"] as? String) ?? "пустой ответ"
                throw APIError.message("Gemini: \(reason)")
            }
            // Сохраняем ответ целиком: в нём бывают thoughtSignature, их надо вернуть модели.
            var stored = content
            stored["role"] = "model"
            history.append(stored)
            let parts = content["parts"] as? [[String: Any]] ?? []
            let calls = parts.compactMap { $0["functionCall"] as? [String: Any] }
            if calls.isEmpty {
                return parts.compactMap { p in (p["thought"] as? Bool) == true ? nil : p["text"] as? String }
                    .joined(separator: "\n")
            }
            var responses: [[String: Any]] = []
            for call in calls {
                let name = call["name"] as? String ?? ""
                let out = await runTool(name, call["args"] as? [String: Any] ?? [:])
                let parsed = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) ?? ["result": out]
                var fr: [String: Any] = ["name": name, "response": ["result": parsed]]
                if let id = call["id"] { fr["id"] = id }
                responses.append(["functionResponse": fr])
            }
            history.append(["role": "user", "parts": responses])
        }
        return "Готово."
    }

    /// Повторы с паузой и переход на запасную модель при 503/429/500.
    private func geminiPost(body: [String: Any], key: String, models: [String]) async throws -> [String: Any] {
        var lastError: Error = APIError.message("Gemini недоступен")
        for model in models {
            let url = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
            for attempt in 0..<2 {
                do {
                    return try await post(url, body: body, headers: ["x-goog-api-key": key])
                } catch let e as HTTPStatusError where [429, 500, 503].contains(e.status) {
                    lastError = e
                    if attempt == 0 { try await Task.sleep(for: .milliseconds(1200)) }
                } catch let e as HTTPStatusError where e.status == 404 {
                    lastError = e
                    break   // такой модели нет — сразу следующая
                }
            }
        }
        if let e = lastError as? HTTPStatusError, [429, 500, 503].contains(e.status) {
            throw APIError.message("Gemini сейчас перегружен. Попробуй через минуту или переключись на Claude/OpenAI в настройках.")
        }
        throw lastError
    }

    // MARK: HTTP

    private func post(_ url: String, body: [String: Any], headers: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: url)!, timeoutInterval: 60)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if [404, 429, 500, 503].contains(http.statusCode) {
                let e = (json["error"] as? [String: Any])?["message"] as? String
                throw HTTPStatusError(status: http.statusCode, message: e ?? "код \(http.statusCode)")
            }
            let errObj = (json["error"] as? [String: Any]) ?? ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]])?.first?["error"] as? [String: Any]
            let err = errObj
            let msg = err?["message"] as? String ?? "код \(http.statusCode)"
            throw APIError.message(msg)
        }
        return json
    }
}

/// Ошибка HTTP с кодом — чтобы решать, повторять ли запрос.
struct HTTPStatusError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}
