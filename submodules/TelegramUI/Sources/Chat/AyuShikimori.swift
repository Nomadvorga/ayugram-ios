import Foundation

enum AyuShikimori {
    enum Mode { case anime, manga, schedule, profile, list, random }
    struct Row: Equatable {
        let title: String
        let draft: String
    }

    static func mode(_ command: String, read: (String) -> String) -> Mode? {
        let bindings: [(Mode, String, String)] = [(.schedule, "schedule", ".c"), (.profile, "info", ".i"), (.anime, "search", ".s"), (.manga, "manga", ".m"), (.random, "random", ".r")]
        for (mode, key, fallback) in bindings {
            var name = read("shikimori_search.cmd_" + key).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if name.isEmpty { name = fallback }
            if !name.hasPrefix(".") { name = "." + name }
            if name == command { return mode }
        }
        return nil
    }

    struct Filters {
        var planned = false
        var minimum = 0.0
        var words: [String] = []

        init(_ argument: String) {
            for token in argument.lowercased().split(whereSeparator: { $0.isWhitespace }) {
                let word = token.trimmingCharacters(in: CharacterSet(charactersIn: ",;"))
                let numeric = word.trimmingCharacters(in: CharacterSet(charactersIn: ">=≥+")).replacingOccurrences(of: ",", with: ".")
                if let score = Double(numeric), score > 0 && score <= 10 { self.minimum = score }
                else if word.hasPrefix("план") || word == "planned" || word == "plan" { self.planned = true }
                else if !word.isEmpty { self.words.append(word) }
            }
        }

        func genres(_ rows: [[String: Any]]) -> String? {
            func find(_ name: String) -> String? {
                for row in rows where row["kind"] as? String != "manga" {
                    if ["name", "russian"].contains(where: { (row[$0] as? String)?.lowercased() == name }), let id = row["id"] as? Int, id > 0 { return String(id) }
                }
                return nil
            }
            if let match = find(self.words.joined(separator: " ")) { return match }
            let ids = self.words.prefix(3).compactMap(find)
            return ids.count == self.words.count ? ids.joined(separator: ",") : nil
        }
    }

    static func url(_ mode: Mode, input: String, nickname: String, genre: String? = nil, page: Int = 1) -> URL? {
        var path: String
        var query: [URLQueryItem] = []
        func add(_ name: String, _ value: String) { query.append(URLQueryItem(name: name, value: value)) }
        let filters = Filters(input)
        switch mode {
        case .schedule: path = "calendar"
        case .anime, .manga:
            guard !input.isEmpty else { return nil }
            path = mode == .anime ? "animes" : "mangas"
            add("search", input)
            add("limit", "20")
        case .random where !filters.planned:
            path = "animes"
            add("order", "random")
            add("status", "ongoing,released")
            add("limit", "20")
            if let genre { add("genre", genre) }
            if filters.minimum >= 1 { add("score", String(Int(filters.minimum))) }
        case .profile, .list, .random:
            guard !nickname.isEmpty, nickname != ".", nickname != "..", !nickname.contains("/"),
                  let nick = nickname.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
            path = "users/" + nick
            add("is_nickname", "1")
            if mode != .profile {
                path += "/anime_rates"
                add("limit", "100")
                add("page", String(page))
                if mode == .random { add("status", "planned") }
            }
        }
        guard var components = URLComponents(string: "https://shikimori.one/api/" + path) else { return nil }
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url
    }

    static func rows(_ mode: Mode, data: Data, minimum: Double = 0, now: Date = Date(), calendar: Calendar = .current) -> [Row]? {
        guard data.count <= 2_097_152, let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if mode == .profile {
            guard let user = json as? [String: Any], let id = user["id"] as? Int, id > 0, let nickname = user["nickname"] as? String, !nickname.isEmpty else { return nil }
            let name = String(nickname.prefix(64))
            return [Row(title: name, draft: "\(name) https://shikimori.one/users/\(id)")]
        }
        guard let items = json as? [[String: Any]] else { return nil }
        let dates = ISO8601DateFormatter()
        let time = DateFormatter()
        time.timeZone = calendar.timeZone
        time.dateFormat = "dd.MM HH:mm"
        let end = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: now)) ?? now
        var results: [(Date, Row)] = []
        for item in items {
            let anime = item["anime"] as? [String: Any] ?? item
            guard let id = anime["id"] as? Int, id > 0, let name = anime["name"] as? String else { continue }
            let russian = anime["russian"] as? String ?? ""
            let title = String((russian.isEmpty ? name : russian).prefix(256))
            let score = (anime["score"] as? Double) ?? Double(anime["score"] as? String ?? "") ?? 0
            guard !title.isEmpty, score >= minimum else { continue }
            var date = now
            var label = title
            if mode == .schedule {
                guard let value = item["next_episode_at"] as? String, let air = dates.date(from: value), air >= now, air < end else { continue }
                date = air
                label = time.string(from: air) + " · " + title
            } else if mode == .list, let status = item["status"] as? String {
                let names = ["planned": "В планах", "watching": "Смотрю", "rewatching": "Пересматриваю", "completed": "Просмотрено", "on_hold": "Отложено", "dropped": "Брошено"]
                if let text = names[status] { label = text + " · " + title }
            }
            let path = mode == .manga ? "mangas" : "animes"
            results.append((date, Row(title: label, draft: "\(mode == .schedule ? label : title) https://shikimori.one/\(path)/\(id)")))
        }
        if mode == .schedule { results.sort { $0.0 < $1.0 } }
        return results.map { $0.1 }
    }

    private static func fetch(_ url: URL) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("AyuGram-iOS-Chat", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 2_097_152 else { throw URLError(.badServerResponse) }
        return data
    }

    enum Failure: Error { case nickname, genre }

    #if targetEnvironment(simulator)
    static func behaviorProbe() -> Bool {
        let data = Data(#"[{"id":7,"name":"Moon","russian":"Луна","score":"7.5"},{"id":0,"name":"x"},{"id":9,"name":"Earth","score":7.4}]"#.utf8)
        let filters = Filters("≥7,5 боевые искусства")
        let genres = filters.genres([["id": 6, "russian": "Боевые искусства"]])
        let random = rows(.random, data: data, minimum: filters.minimum)
        let schedule = Data(#"[{"anime":{"id":2,"name":"B"},"next_episode_at":"1970-01-02T12:00:00Z"},{"anime":{"id":3,"name":"A"},"next_episode_at":"1970-01-01T10:00:00Z"},{"anime":{"id":4,"name":"C"},"next_episode_at":"1970-01-08T00:00:00Z"}]"#.utf8)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let week = rows(.schedule, data: schedule, now: Date(timeIntervalSince1970: 0), calendar: utc)
        guard week?.count == 2, week?.first?.title.hasSuffix(" · A") == true, genres == "6", filters.minimum == 7.5,
              random == [Row(title: "Луна", draft: "Луна https://shikimori.one/animes/7")],
              rows(.manga, data: data)?.first?.draft == "Луна https://shikimori.one/mangas/7",
              url(.anime, input: "A+B & C", nickname: "")?.absoluteString.contains("A%2BB%20%26%20C") == true,
              url(.profile, input: "", nickname: "../bad") == nil,
              url(.random, input: "план", nickname: "Test")?.path == "/api/users/Test/anime_rates",
              rows(.list, data: Data(#"[{"status":"planned","anime":{"id":7,"name":"Moon"}}]"#.utf8))?.first?.title == "В планах · Moon" else { return false }
        let settings = ["shikimori_search.cmd_search": " Найти "]
        return mode(".найти", read: { settings[$0] ?? "" }) == .anime && mode(".s", read: { settings[$0] ?? "" }) == nil && mode(".m", read: { _ in "" }) == .manga
    }
    #endif

    static func load(_ mode: Mode, input: String, nickname: String, page: Int) async throws -> [Row] {
        let filters = Filters(input)
        var genre: String?
        if mode == .random && !filters.words.isEmpty {
            guard !filters.planned else { throw Failure.genre }
            let data = try await fetch(URL(string: "https://shikimori.one/api/genres")!)
            guard let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], let ids = filters.genres(items) else { throw Failure.genre }
            genre = ids
        }
        guard let url = url(mode, input: input, nickname: nickname, genre: genre, page: page) else { throw Failure.nickname }
        let data = try await fetch(url)
        guard let results = rows(mode, data: data, minimum: mode == .random ? filters.minimum : 0) else { throw URLError(.cannotParseResponse) }
        if mode == .random { return results.randomElement().map { [$0] } ?? [] }
        return results
    }
}
