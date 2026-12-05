import Foundation

/// Client for acquisition + feedback Edge Functions. Failures are silent — never block the UI.
actor InsightsService {
    static let shared = InsightsService()
    nonisolated static let pendingAcquisitionKey = "jojo.pendingAcquisition"
    private var acquisitionFlushInProgress = false

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    /// Tells the server this device couldn't play a clip so the catalog can retire it.
    func reportPlaybackFailure(videoId: String, clipId: String, code: Int, appUserId: String) async -> Bool {
        let body: [String: Any] = ["videoId": videoId, "clipId": clipId, "code": code]
        return await send(method: "POST", path: "functions/v1/report-playback", appUserId: appUserId, body: body) != nil
    }

    func submitAcquisition(source: String, detail: String?, appUserId: String) async -> Bool {
        var body: [String: Any] = ["source": source]
        if let detail {
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { body["source_detail"] = trimmed }
        }
        return await send(method: "POST", path: "functions/v1/submit-acquisition", appUserId: appUserId, body: body) != nil
    }

    func flushPendingAcquisition() async {
        guard !acquisitionFlushInProgress else { return }
        guard let pending = UserDefaults.standard.dictionary(forKey: Self.pendingAcquisitionKey),
              let source = pending["source"] as? String,
              let appUserId = pending["appUserId"] as? String else { return }
        acquisitionFlushInProgress = true
        defer { acquisitionFlushInProgress = false }
        let detail = pending["detail"] as? String
        if await submitAcquisition(source: source, detail: detail, appUserId: appUserId) {
            UserDefaults.standard.removeObject(forKey: Self.pendingAcquisitionKey)
        }
    }

    /// Private feedback. Anonymous notes can receive replies in a conversation that
    /// does not expose the learner's account to the developer.
    func submitFeedback(
        enjoyed: Bool?,
        category: String?,
        message: String,
        appUserId: String,
        source: String = "manual",
        anonymous: Bool = false,
        deviceClass: String = "phone"
    ) async -> Bool {
        var body: [String: Any] = [
            "message": message,
            "source": source,
            "anonymous": anonymous,
            "allow_reply": enjoyed != true,
            "app_version": AnalyticsContext.appVersion,
            "build": AnalyticsContext.build,
            "os_version": AnalyticsContext.osVersion,
            "device_class": deviceClass,
        ]
        if let enjoyed { body["enjoyed"] = enjoyed }
        if let category, !category.isEmpty { body["category"] = category }
        return await send(
            method: "POST", path: "functions/v1/submit-feedback", appUserId: appUserId, body: body,
            requiresSession: enjoyed != true
        ) != nil
    }

    func loadFeedbackBoard(appUserId: String) async -> [FeedbackPost]? {
        guard let data = await send(method: "GET", path: "functions/v1/feedback-board", appUserId: appUserId, body: nil) else {
            return nil
        }
        return try? Self.decoder.decode(FeedbackBoardList.self, from: data).posts
    }

    /// One page of the public board. `sort` is top / newest / trending.
    func loadFeedbackBoardPage(sort: String, search: String, offset: Int, appUserId: String) async -> FeedbackBoardPage? {
        var query = [
            URLQueryItem(name: "sort", value: sort),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { query.append(URLQueryItem(name: "q", value: String(trimmed.prefix(80)))) }
        guard let data = await send(
            method: "GET", path: "functions/v1/feedback-board", appUserId: appUserId, query: query, body: nil
        ) else { return nil }
        return try? Self.decoder.decode(FeedbackBoardPage.self, from: data)
    }

    /// Flags a public post for review. Three independent reports hide it until a moderator looks.
    func reportFeedbackPost(id: Int, reason: String, appUserId: String) async -> Bool {
        await send(
            method: "POST",
            path: "functions/v1/feedback-board",
            appUserId: appUserId,
            body: ["action": "report", "id": id, "reason": reason]
        ) != nil
    }

    /// Flags one comment. Two independent reports hide it.
    func reportFeedbackComment(id: Int, reason: String, appUserId: String) async -> Bool {
        await send(
            method: "POST",
            path: "functions/v1/feedback-board",
            appUserId: appUserId,
            body: ["action": "report_comment", "comment_id": id, "reason": reason]
        ) != nil
    }

    /// Hides everything the author of this post (or comment) wrote, for this viewer only.
    func blockFeedbackAuthor(postId: Int?, commentId: Int?, appUserId: String) async -> Bool {
        var body: [String: Any] = ["action": "block"]
        if let commentId { body["comment_id"] = commentId } else if let postId { body["id"] = postId }
        return await send(method: "POST", path: "functions/v1/feedback-board", appUserId: appUserId, body: body) != nil
    }

    /// The server's explanation for the last rejected request (e.g. the board's language filter).
    func lastErrorMessage() -> String? { lastServerError }

    func loadFeedbackPost(id: Int, appUserId: String) async -> FeedbackPostDetail? {
        guard let data = await send(
            method: "GET",
            path: "functions/v1/feedback-board",
            appUserId: appUserId,
            query: [URLQueryItem(name: "id", value: String(id))],
            body: nil
        ) else { return nil }
        return try? Self.decoder.decode(FeedbackPostDetail.self, from: data)
    }

    func createFeedbackPost(category: String, title: String, body: String, appUserId: String) async -> FeedbackPost? {
        guard let data = await send(
            method: "POST",
            path: "functions/v1/feedback-board",
            appUserId: appUserId,
            body: ["action": "create", "category": category, "title": title, "body": body]
        ) else { return nil }
        return try? Self.decoder.decode(FeedbackPostEnvelope.self, from: data).post
    }

    func toggleFeedbackVote(id: Int, appUserId: String) async -> (count: Int, voted: Bool)? {
        guard let data = await send(
            method: "POST",
            path: "functions/v1/feedback-board",
            appUserId: appUserId,
            body: ["action": "vote", "id": id]
        ) else { return nil }
        guard let payload = try? Self.decoder.decode(FeedbackVoteResult.self, from: data) else { return nil }
        return (payload.voteCount, payload.voted)
    }

    func addFeedbackComment(postId: Int, body: String, appUserId: String) async -> (comment: FeedbackComment, count: Int)? {
        guard let data = await send(
            method: "POST",
            path: "functions/v1/feedback-board",
            appUserId: appUserId,
            body: ["action": "comment", "id": postId, "body": body]
        ) else { return nil }
        guard let payload = try? Self.decoder.decode(FeedbackCommentResult.self, from: data) else { return nil }
        return (payload.comment, payload.commentCount)
    }

    func loadDirectMessages(appUserId: String) async -> [DirectMessage]? {
        guard let data = await send(
            method: "GET", path: "functions/v1/direct-messages", appUserId: appUserId, body: nil,
            requiresSession: true
        ) else {
            return nil
        }
        return try? Self.decoder.decode(DirectMessageList.self, from: data).messages
    }

    func sendDirectMessage(body: String, appUserId: String, feedbackId: Int? = nil) async -> DirectMessage? {
        var payload: [String: Any] = ["body": body]
        if let feedbackId { payload["feedback_id"] = feedbackId }
        guard let data = await send(
            method: "POST",
            path: "functions/v1/direct-messages",
            appUserId: appUserId,
            body: payload,
            requiresSession: true
        ) else { return nil }
        return try? Self.decoder.decode(DirectMessageEnvelope.self, from: data).message
    }

    private var lastServerError: String?

    private func send(
        method: String,
        path: String,
        appUserId: String,
        query: [URLQueryItem] = [],
        body: [String: Any]?,
        requiresSession: Bool = false
    ) async -> Data? {
        guard Secrets.isSupabaseConfigured,
              let base = URL(string: Secrets.supabaseURL) else { return nil }
        guard var components = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false) else {
            return nil
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Secrets.supabaseAnonKey, forHTTPHeaderField: "apikey")
        // The anonymous session (when one exists) lets the server verify who votes and posts;
        // the legacy app id header stays for older servers and session-less installs.
        let token: String
        if requiresSession {
            guard let session = try? await SupabaseAuth.shared.validSession() else { return nil }
            token = session.accessToken
        } else {
            token = await SupabaseAuth.shared.existingSession()?.accessToken ?? Secrets.supabaseAnonKey
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(await AnalyticsContext.environment(), forHTTPHeaderField: "x-jojo-environment")
        request.setValue(appUserId, forHTTPHeaderField: "x-app-user-id")
        do {
            if let body {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            lastServerError = nil
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let message = object["error"] as? String,
                   (response as? HTTPURLResponse)?.statusCode == 422 {
                    lastServerError = message
                }
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

struct FeedbackPost: Identifiable, Codable, Hashable, Sendable {
    var id: Int
    var category: String
    var title: String
    var body: String
    var voteCount: Int
    var commentCount: Int
    var createdAt: Date
    var voted: Bool
    /// under_review / planned / in_progress / completed / declined. Optional for older payloads.
    var status: String?
    var fromJojo: Bool?
}

struct FeedbackBoardPage: Codable, Sendable {
    var posts: [FeedbackPost]
    var hasMore: Bool
    var nextOffset: Int
}

struct FeedbackComment: Identifiable, Codable, Hashable, Sendable {
    var id: Int
    var body: String
    var createdAt: Date
    var fromJojo: Bool?
}

struct FeedbackPostDetail: Codable, Sendable {
    var post: FeedbackPost
    var comments: [FeedbackComment]
}

private struct FeedbackBoardList: Codable {
    var posts: [FeedbackPost]
}

private struct FeedbackPostEnvelope: Codable {
    var post: FeedbackPost
}

private struct FeedbackVoteResult: Codable {
    var voteCount: Int
    var voted: Bool
}

private struct FeedbackCommentResult: Codable {
    var comment: FeedbackComment
    var commentCount: Int
}

struct DirectMessage: Identifiable, Codable, Hashable, Sendable {
    var id: Int
    var sender: String
    var body: String
    var createdAt: Date
    var feedbackId: Int?
}

private struct DirectMessageList: Codable {
    var messages: [DirectMessage]
}

private struct DirectMessageEnvelope: Codable {
    var message: DirectMessage
}
