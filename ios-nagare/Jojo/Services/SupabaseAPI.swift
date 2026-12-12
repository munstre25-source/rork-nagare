import Foundation

nonisolated enum SupabaseError: Error {
    case notConfigured
    case http(Int)
    case function(Int, String?)
    case invalidResponse
}

/// Minimal Supabase REST client over URLSession. No SDK.
nonisolated struct SupabaseAPI: Sendable {
    let baseURL: URL?
    let anonKey: String

    static let shared = SupabaseAPI(
        baseURL: Secrets.isSupabaseConfigured ? URL(string: Secrets.supabaseURL) : nil,
        anonKey: Secrets.supabaseAnonKey
    )

    /// OpenRouter can legitimately use most of the Edge Function's model timeout.
    /// Leave enough transport headroom for the function to return its response.
    private static let explainSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 25
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private static let librarySession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    var isConfigured: Bool { baseURL != nil }

    private func authorized(_ request: inout URLRequest) {
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(anonKey)", forHTTPHeaderField: "Authorization")
    }

    /// POST /functions/v1/explain-word. Returns the raw payload for caching.
    func explainWord(kind: String, word: String, sentence: String, appUserId: String, question: String? = nil) async throws -> Data {
        guard let baseURL else { throw SupabaseError.notConfigured }
        var request = URLRequest(url: baseURL.appending(path: "functions/v1/explain-word"))
        request.httpMethod = "POST"
        authorized(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(appUserId, forHTTPHeaderField: "x-app-user-id")
        var body: [String: String] = ["kind": kind, "word": word, "sentence": sentence]
        if let question { body["question"] = question }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.explainSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SupabaseError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            struct ErrorPayload: Decodable { let error: String? }
            let detail = try? JSONDecoder().decode(ErrorPayload.self, from: data).error
            throw SupabaseError.function(http.statusCode, detail)
        }
        return data
    }

    /// POST /rest/v1/rpc/<name>. Word and grammar search over the whole catalog.
    func rpcLineHits(_ name: String, _ params: [String: Any]) async throws -> [LineHitRow] {
        guard let baseURL else { throw SupabaseError.notConfigured }
        var request = URLRequest(url: baseURL.appending(path: "rest/v1/rpc/\(name)"))
        request.httpMethod = "POST"
        authorized(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: params)
        let (data, response) = try await Self.librarySession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SupabaseError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw SupabaseError.http(http.statusCode) }
        return try JSONDecoder().decode([LineHitRow].self, from: data)
    }

    /// Kiku-style search: every published clip's transcript, not just what's on the phone.
    func searchLines(query: String, maxResults: Int = 24) async throws -> [SearchHit] {
        let rows = try await rpcLineHits("search_clip_lines", [
            "p_query": query,
            "p_max_results": maxResults,
            "p_offset": 0,
        ])
        return rows.compactMap { row in
            guard let clip = row.clip?.clip,
                  clip.isStudyReady,
                  clip.lines.indices.contains(row.lineIndex) else { return nil }
            return SearchHit(clip: clip, lineIndex: row.lineIndex)
        }
    }

    /// Grammar-pattern search: lines that use e.g. 〜たい or 〜てしまう.
    func searchGrammar(patternId: String, maxResults: Int = 24) async throws -> [SearchHit] {
        let rows = try await rpcLineHits("search_grammar_lines", [
            "p_pattern_id": patternId,
            "p_max_results": maxResults,
            "p_offset": 0,
        ])
        return rows.compactMap { row in
            guard let clip = row.clip?.clip,
                  clip.isStudyReady,
                  clip.lines.indices.contains(row.lineIndex) else { return nil }
            return SearchHit(clip: clip, lineIndex: row.lineIndex)
        }
    }

    /// Canonical bytes let unchanged catalog pages skip disk writes and feed rebuilds.
    static func decodePublishedPage(_ data: Data) throws -> (rowCount: Int, clips: [(clip: Clip, json: Data)]) {
        let rows = try JSONDecoder().decode([LossyRow].self, from: data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoded = rows.compactMap { row -> (clip: Clip, json: Data)? in
            guard let clip = row.value?.clip, clip.isStudyReady,
                  let json = try? encoder.encode(clip) else { return nil }
            return (clip, json)
        }
        // An invalid response must never be interpreted as a retired catalog.
        if !rows.isEmpty && decoded.isEmpty { throw SupabaseError.invalidResponse }
        return (rows.count, decoded)
    }

    /// GET /rest/v1/clips?published=eq.true&select=*
    func fetchPublishedClips(
        onFirstPage: (@Sendable ([(clip: Clip, json: Data)]) async -> Void)? = nil
    ) async throws -> [(clip: Clip, json: Data)] {
        guard let baseURL else { throw SupabaseError.notConfigured }
        guard var components = URLComponents(url: baseURL.appending(path: "rest/v1/clips"), resolvingAgainstBaseURL: false) else {
            throw SupabaseError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "published", value: "eq.true"),
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "order", value: "id.asc")
        ]
        guard let url = components.url else { throw SupabaseError.invalidResponse }
        var request = URLRequest(url: url)
        authorized(&request)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        var result: [(clip: Clip, json: Data)] = []
        let pageSize = 200
        var offset = 0
        var total: Int?
        while true {
            var pageRequest = request
            pageRequest.setValue("\(offset)-\(offset + pageSize - 1)", forHTTPHeaderField: "Range")
            if offset == 0 { pageRequest.setValue("count=exact", forHTTPHeaderField: "Prefer") }
            let (data, response) = try await Self.librarySession.data(for: pageRequest)
            guard let http = response as? HTTPURLResponse else { throw SupabaseError.invalidResponse }
            if http.statusCode == 416 && offset > 0 && total == nil { return result }
            guard (200..<300).contains(http.statusCode) else { throw SupabaseError.http(http.statusCode) }
            if offset == 0, let range = http.value(forHTTPHeaderField: "Content-Range") {
                total = range.split(separator: "/").last.flatMap { Int($0) }
            }
            // Large transcript pages must not compete with scrolling or karaoke on
            // the UI actor. Return complete pages only; cancellation never retires clips.
            let page = try await Task.detached(priority: .utility) {
                try Self.decodePublishedPage(data)
            }.value
            try Task.checkCancellation()
            result += page.clips
            if offset == 0, !page.clips.isEmpty, page.rowCount < (total ?? Int.max) {
                await onFirstPage?(page.clips)
            }
            offset += page.rowCount
            if let total {
                if offset >= total { return result }
                guard page.rowCount > 0 else { throw SupabaseError.invalidResponse }
            } else if page.rowCount < pageSize {
                return result
            }
        }
    }

    /// Approved virtual lessons from the shared education catalogue.
    func fetchPublishedEducationActivities(maxResults: Int = 24) async throws -> [PublishedEducationActivity] {
        guard let baseURL else { throw SupabaseError.notConfigured }
        guard var components = URLComponents(url: baseURL.appending(path: "rest/v1/published_education_activities"), resolvingAgainstBaseURL: false) else {
            throw SupabaseError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "select", value: "id,kind,segment_id,clip_id,source_video_id,source_start_ms,source_end_ms,clip_start_ms,clip_end_ms,line_indexes,japanese_text,english_translation,jlpt_level,learning_objective,practice_types,speech_register,target_vocabulary,target_grammar"),
            URLQueryItem(name: "order", value: "published_at.desc"),
            URLQueryItem(name: "limit", value: String(min(max(maxResults, 1), 100))),
        ]
        guard let url = components.url else { throw SupabaseError.invalidResponse }
        var request = URLRequest(url: url)
        authorized(&request)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await Self.librarySession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SupabaseError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw SupabaseError.http(http.statusCode) }
        return try JSONDecoder().decode([PublishedEducationActivity].self, from: data)
    }
}

nonisolated struct PublishedEducationActivity: Decodable, Sendable, Identifiable {
    let id: UUID
    let kind: String
    let segment_id: UUID
    let clip_id: String
    let source_video_id: String
    let source_start_ms: Int64
    let source_end_ms: Int64
    let clip_start_ms: Int64
    let clip_end_ms: Int64
    let line_indexes: [Int]
    let japanese_text: String
    let english_translation: String?
    let jlpt_level: String?
    let learning_objective: String?
    let practice_types: [String]
    let speech_register: String?
}

/// A row of the Supabase `clips` table.
nonisolated struct ClipRow: Decodable, Sendable {
    var id: String
    var videoId: String?
    var title: String
    var channelName: String?
    var category: String?
    var difficulty: String?
    var sourceStartSec: Double?
    var durationSec: Double?
    var lines: [Line]
    var published: Bool?
    var channelAvatarColor: String?
    var thumbnailGradient: [String]?
    var videoOrientation: String?
    var reviewTier: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, category, difficulty, lines, published
        case videoId = "video_id"
        case channelName = "channel_name"
        case sourceStartSec = "source_start_sec"
        case durationSec = "duration_sec"
        case channelAvatarColor = "channel_avatar_color"
        case thumbnailGradient = "thumbnail_gradient"
        case videoOrientation = "video_orientation"
        case reviewTier = "review_tier"
    }

    var clip: Clip {
        let palette: [[String]] = [["#0B1030", "#2B2F7A", "#F29E4C"], ["#10261A", "#2E7D4F", "#F6E27F"], ["#2B1405", "#9C3D10", "#F2B134"]]
        // Swift's hashValue changes across launches; cached fallback artwork must not.
        let stableHash = id.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        let index = Int(stableHash % UInt32(palette.count))
        return Clip(
            id: id,
            videoId: videoId ?? "",
            title: title,
            channelName: channelName ?? "Jojo",
            channelAvatarColor: channelAvatarColor ?? "#8E5C9C",
            category: category ?? ClipCategory.drama.rawValue,
            difficulty: Difficulty(rawValue: difficulty ?? "")?.rawValue ?? "Unrated",
            sourceStartSec: sourceStartSec ?? 0,
            durationSec: durationSec ?? (lines.last?.end ?? 20) + 1.5,
            lines: lines,
            thumbnailGradient: thumbnailGradient ?? palette[index],
            videoOrientation: videoOrientation,
            reviewTier: reviewTier
        )
    }
}

/// One row of a search RPC: the clip plus which transcript line matched.
nonisolated struct LineHitRow: Decodable, Sendable {
    let clip: ClipRow?
    let lineIndex: Int

    enum CodingKeys: String, CodingKey {
        case clip = "clip_row"
        case lineIndex = "line_index"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clip = try? c.decode(ClipRow.self, forKey: .clip)
        lineIndex = (try? c.decodeIfPresent(Int.self, forKey: .lineIndex)) ?? 0
    }
}

/// Skips malformed rows instead of failing the whole library fetch.
nonisolated struct LossyRow: Decodable, Sendable {
    let value: ClipRow?
    init(from decoder: Decoder) throws {
        value = try? ClipRow(from: decoder)
    }
}
