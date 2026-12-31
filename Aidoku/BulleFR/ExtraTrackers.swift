//
//  ExtraTrackers.swift
//  Yomibulle
//
//  Suivi sur MangaUpdates et Comick, et suivi privé sur les services qui le proposent.
//

import AidokuRunner
import CryptoKit
import UIKit

/// Service auquel on se connecte avec un nom et un mot de passe. Seul le jeton reçu est gardé.
protocol PasswordTracker: Tracker {
    func login(username: String, password: String) async throws
}

/// Service où un titre peut être suivi sans que les autres le voient.
protocol PrivateTracker: Tracker {
    func isPrivate(trackId: String) async throws -> Bool
    func setPrivate(_ value: Bool, trackId: String) async throws
}

enum PrivateTracking {
    static let key = "Yomibulle.suiviPrive"
    /// Les nouveaux suivis sont privés dès l'ajout.
    static var isDefault: Bool { UserDefaults.standard.bool(forKey: key) }
}

private struct TrackerProblem: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Pastille dessinée ici : les logos des services ne sont pas recopiés.
private func trackerIcon(_ text: String, _ color: UIColor) -> UIImage {
    let size = CGSize(width: 126, height: 126)
    return UIGraphicsImageRenderer(size: size).image { context in
        color.setFill()
        context.fill(CGRect(origin: .zero, size: size))
        let label = NSAttributedString(
            string: text,
            attributes: [.font: UIFont.systemFont(ofSize: 58, weight: .heavy), .foregroundColor: UIColor.white]
        )
        let box = label.size()
        label.draw(at: CGPoint(x: (size.width - box.width) / 2, y: (size.height - box.height) / 2))
    }
}

/// Envoie une demande JSON et vérifie la réponse.
private struct TrackerRequest {
    let name: String
    var token: String?

    @discardableResult
    func send(_ method: String, _ url: String, _ body: Any? = nil) async throws -> Data {
        guard let url = URL(string: url) else { throw TrackerProblem("Adresse illisible.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard 200..<300 ~= status else { throw Status(code: status, name: name) }
        return data
    }

    func object<T: Decodable>(_ method: String = "GET", _ url: String, _ body: Any? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await send(method, url, body))
    }

    struct Status: LocalizedError {
        let code: Int
        let name: String
        var errorDescription: String? {
            switch code {
                case 401, 403: "\(name) demande de te reconnecter dans Paramètres, Suivi."
                case 429: "\(name) demande d'attendre un peu avant de continuer."
                default: "\(name) a répondu avec l'erreur \(code)."
            }
        }
    }
}

// MARK: - MangaUpdates
final class MangaUpdatesTracker: PasswordTracker {
    let id = "mangaupdates"
    let name = "MangaUpdates"
    let icon: PlatformImage? = trackerIcon("MU", UIColor(red: 0.36, green: 0.44, blue: 0.55, alpha: 1))

    private static let base = "https://api.mangaupdates.com/v1"
    private var tokenKey: String { "Tracker.\(id).token" }
    private var token: String? { UserDefaults.standard.string(forKey: tokenKey) }
    private var request: TrackerRequest { .init(name: name, token: token) }

    var isLoggedIn: Bool { token != nil }

    private struct Login: Decodable {
        struct Context: Decodable { let session_token: String }
        let context: Context
    }
    private struct Record: Decodable {
        struct Image: Decodable {
            struct Links: Decodable { let original: String?, thumb: String? }
            let url: Links?
        }
        let series_id: Int64?
        let title: String?
        let url: String?
        let description: String?
        let image: Image?
        let type: String?
    }
    private struct Search: Decodable {
        struct Result: Decodable { let record: Record }
        let results: [Result]
    }
    private struct Entry: Decodable {
        struct Status: Decodable { let volume: Int?, chapter: Int? }
        let list_id: Int?
        let status: Status?
    }
    private struct Rating: Decodable { let rating: Double? }

    func login(username: String, password: String) async throws {
        do {
            let login: Login = try await TrackerRequest(name: name).object(
                "PUT", "\(Self.base)/account/login", ["username": username, "password": password]
            )
            UserDefaults.standard.set(login.context.session_token, forKey: tokenKey)
        } catch let status as TrackerRequest.Status where [400, 401, 403].contains(status.code) {
            throw TrackerProblem("Nom d'utilisateur ou mot de passe refusé.")
        }
    }

    func logout() { UserDefaults.standard.removeObject(forKey: tokenKey) }

    func getTrackerInfo() -> TrackerInfo {
        .init(supportedStatuses: [.reading, .planning, .completed, .paused, .dropped], scoreType: .tenPointDecimal)
    }

    /// Listes de MangaUpdates : 0 en cours, 1 à lire, 2 terminé, 3 abandonné, 4 en pause.
    private static let lists: [Int: TrackStatus] = [0: .reading, 1: .planning, 2: .completed, 3: .dropped, 4: .paused]

    private func list(for status: TrackStatus) -> Int { Self.lists.first { $0.value == status }?.key ?? 0 }

    private func entry(_ trackId: String) async throws -> Entry? {
        do {
            return try await request.object("GET", "\(Self.base)/lists/series/\(trackId)")
        } catch let status as TrackerRequest.Status where status.code == 404 {
            return nil
        }
    }

    private func save(_ trackId: String, list: Int, chapter: Int?, volume: Int?, isNew: Bool) async throws {
        guard let id = Int64(trackId) else { throw TrackerProblem("Titre introuvable.") }
        var item: [String: Any] = ["series": ["id": id], "list_id": list]
        var status: [String: Any] = [:]
        if let chapter { status["chapter"] = chapter }
        if let volume { status["volume"] = volume }
        if !status.isEmpty { item["status"] = status }
        try await request.send("POST", "\(Self.base)/lists/series\(isNew ? "" : "/update")", [item])
    }

    func register(trackId: String, highestChapterRead: Float?, earliestReadDate: Date?) async throws -> String? {
        guard try await entry(trackId) == nil else { return nil }
        try await save(trackId, list: highestChapterRead == nil ? 1 : 0, chapter: nil, volume: nil, isNew: true)
        if let highestChapterRead { try await save(trackId, list: 0, chapter: Int(highestChapterRead), volume: nil, isNew: false) }
        return nil
    }

    func update(trackId: String, update: TrackUpdate) async throws {
        if update.status != nil || update.lastReadChapter != nil || update.lastReadVolume != nil {
            let current = try await entry(trackId)
            try await save(
                trackId,
                list: update.status.map(list) ?? current?.list_id ?? 0,
                chapter: update.lastReadChapter.map { Int($0) } ?? current?.status?.chapter,
                volume: update.lastReadVolume ?? current?.status?.volume,
                isNew: current == nil
            )
        }
        if let score = update.score {
            let url = "\(Self.base)/series/\(trackId)/rating"
            if score > 0 {
                try await request.send("PUT", url, ["rating": Double(max(score, 10)) / 10])
            } else {
                try await request.send("DELETE", url)
            }
        }
    }

    func getState(trackId: String) async throws -> TrackState {
        guard let entry = try await entry(trackId) else { return TrackState(status: TrackStatus.none) }
        let rating: Rating? = try? await request.object("GET", "\(Self.base)/series/\(trackId)/rating")
        return TrackState(
            score: rating?.rating.map { Int(($0 * 10).rounded()) },
            status: Self.lists[entry.list_id ?? 0] ?? .reading,
            lastReadChapter: entry.status?.chapter.map { Float($0) },
            lastReadVolume: entry.status?.volume
        )
    }

    func getUrl(trackId: String) async -> URL? {
        let record: Record? = try? await request.object("GET", "\(Self.base)/series/\(trackId)")
        return record?.url.flatMap { URL(string: $0) }
    }

    func search(for manga: AidokuRunner.Manga, includeNsfw: Bool) async throws -> [TrackSearchItem] {
        try await search(title: manga.title, includeNsfw: includeNsfw)
    }

    func search(title: String, includeNsfw: Bool) async throws -> [TrackSearchItem] {
        var body: [String: Any] = ["search": title, "filter_types": ["drama cd", "novel"]]
        if !includeNsfw { body["exclude_genre"] = ["Hentai"] }
        let found: Search = try await request.object("POST", "\(Self.base)/series/search", body)
        return found.results.compactMap { result in
            guard let id = result.record.series_id else { return nil }
            let type: MediaType? = switch result.record.type?.lowercased() {
                case "manga": .manga
                case "manhwa": .manhwa
                case "manhua": .manhua
                default: nil
            }
            return TrackSearchItem(
                id: String(id),
                title: result.record.title.map(Self.plain),
                coverUrl: result.record.image?.url?.original,
                description: result.record.description.map(Self.plain),
                status: nil,
                type: type,
                tracked: false
            )
        }
    }

    private static func plain(_ text: String) -> String {
        [("&amp;", "&"), ("&quot;", "\""), ("&#039;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}

// MARK: - Comick
/// Comick demande que chaque app ait son propre identifiant, créé sur son site. Il n'est pas secret, mais il est à toi.
final class ComickTracker: OAuthTracker {
    let id = "comick"
    let name = "Comick"
    let icon: PlatformImage? = trackerIcon("CK", UIColor(red: 0.16, green: 0.47, blue: 0.84, alpha: 1))

    static let clientKey = "Yomibulle.comick.app"
    static let scheme = "fr.yomibulle.app"
    static let callback = "fr.yomibulle.app:/oauth/comick"
    static let registration = URL(string: "https://comick.dev/docs/register-app")!
    private static let resource = "https://api.comick.dev/integrations/v1"
    private static let auth = "https://comick.dev/api/auth/oauth2"

    static var client: String? {
        UserDefaults.standard.string(forKey: clientKey).flatMap { $0.isEmpty ? nil : $0 }
    }

    let callbackHost = "comick-auth"
    let oauthClient = OAuthClient(id: "comick", clientId: "", baseUrl: "https://comick.dev/api/auth/oauth2", challengeMethod: .s256)
    private let session = Session()

    private actor Session {
        var verifier = ""
        var state = ""
        var refreshing: Task<String?, Never>?

        func start() -> (state: String, challenge: String) {
            func random() -> String { Self.base64(Data((0..<32).map { _ in UInt8.random(in: 0...255) })) }
            verifier = random()
            state = random()
            return (state, Self.base64(Data(SHA256.hash(data: Data(verifier.utf8)))))
        }

        static func base64(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }

        /// Un seul renouvellement à la fois : l'ancien jeton ne sert qu'une fois.
        func refresh(_ work: @escaping @Sendable () async -> String?) async -> String? {
            if let refreshing { return await refreshing.value }
            let task = Task { await work() }
            refreshing = task
            defer { refreshing = nil }
            return await task.value
        }
    }

    // MARK: Connexion

    func getAuthenticationUrl() async -> URL? {
        guard let client = Self.client else { return nil }
        let (state, challenge) = await session.start()
        var components = URLComponents(string: Self.auth + "/authorize")
        components?.queryItems = [
            "response_type": "code", "client_id": client, "redirect_uri": Self.callback, "resource": Self.resource,
            "scope": "library:read library:write offline_access", "state": state,
            "code_challenge": challenge, "code_challenge_method": "S256"
        ].map { URLQueryItem(name: $0.key, value: $0.value) }
        return components?.url
    }

    func handleAuthenticationCallback(url: URL) async {
        guard
            let client = Self.client, let query = url.queryParameters,
            let code = query["code"], await query["state"] == session.state
        else { return }
        _ = await exchange([
            "grant_type": "authorization_code", "client_id": client, "code": code,
            "redirect_uri": Self.callback, "code_verifier": await session.verifier, "resource": Self.resource
        ])
    }

    private func exchange(_ form: [String: String]) async -> String? {
        var request = URLRequest(url: URL(string: Self.auth + "/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncoded()
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200,
            var tokens = try? JSONDecoder().decode(OAuthResponse.self, from: data), let access = tokens.accessToken
        else { return nil }
        if tokens.refreshToken == nil { tokens.refreshToken = form["refresh_token"] }
        token = access
        await oauthClient.setTokens(tokens)
        // la date de fin n'est pas gardée avec le jeton
        UserDefaults.standard.set(Date().addingTimeInterval(TimeInterval(tokens.expiresIn ?? 3600) - 60), forKey: "Yomibulle.comick.fin")
        return access
    }

    private func refresh() async -> String? {
        await session.refresh { [self] in
            await oauthClient.loadTokens()
            guard let client = Self.client, let old = await oauthClient.tokens?.refreshToken else { return nil }
            return await exchange(["grant_type": "refresh_token", "client_id": client, "refresh_token": old, "resource": Self.resource])
        }
    }

    private func perform<T>(_ work: (TrackerRequest) async throws -> T) async throws -> T {
        var access = token
        let end = UserDefaults.standard.object(forKey: "Yomibulle.comick.fin") as? Date ?? .distantFuture
        if end < Date() { access = await refresh() ?? access }
        do {
            return try await work(.init(name: name, token: access))
        } catch let status as TrackerRequest.Status where status.code == 401 {
            guard let fresh = await refresh() else {
                await oauthClient.showReloginAlert(trackerName: name)
                throw status
            }
            return try await work(.init(name: name, token: fresh))
        }
    }

    // MARK: Titres

    private struct Title: Decodable {
        let hid: String
        let title: String?
        let description: String?
        let status: Int?
        let cover_url: String?
        let country: String?
    }
    private struct Found: Decodable { let data: [Title] }
    private struct Entry: Decodable {
        struct Progress: Decodable { let number: String?, volume: String? }
        let status: Int?
        let progress: Progress?
        let rating: Double?
        let total_units: Double?
        let url: String?
    }
    private struct Wrapped: Decodable { let data: Entry }

    private static let statuses: [Int: TrackStatus] = [1: .reading, 2: .completed, 3: .paused, 4: .dropped, 5: .planning]

    private func url(_ trackId: String) -> String { "\(Self.resource)/me/library/\(trackId)" }

    private func entry(_ trackId: String) async throws -> Entry? {
        do {
            let wrapped: Wrapped = try await perform { try await $0.object("GET", url(trackId)) }
            return wrapped.data
        } catch let status as TrackerRequest.Status where status.code == 404 {
            return nil
        }
    }

    func getTrackerInfo() -> TrackerInfo {
        .init(supportedStatuses: [.reading, .planning, .completed, .paused, .dropped], scoreType: .tenPoint)
    }

    private func number(_ value: Float) -> String { value == value.rounded() ? String(Int(value)) : String(value) }

    func register(trackId: String, highestChapterRead: Float?, earliestReadDate: Date?) async throws -> String? {
        guard try await entry(trackId) == nil else { return nil }
        var body: [String: Any] = ["status": highestChapterRead == nil ? 5 : 1]
        if let highestChapterRead { body["progress"] = ["number": number(highestChapterRead)] }
        let sent = body
        _ = try await perform { try await $0.send("PUT", url(trackId), sent) }
        return nil
    }

    func update(trackId: String, update: TrackUpdate) async throws {
        var body: [String: Any] = [:]
        if let status = update.status { body["status"] = Self.statuses.first { $0.value == status }?.key ?? 1 }
        if let score = update.score { body["rating"] = score > 0 ? min(score, 10) : NSNull() }
        if update.lastReadChapter != nil || update.lastReadVolume != nil {
            let current = update.lastReadChapter == nil ? try await entry(trackId)?.progress?.number : nil
            if let chapter = update.lastReadChapter.map(number) ?? current {
                var progress: [String: Any] = ["number": chapter]
                if let volume = update.lastReadVolume { progress["volume"] = String(volume) }
                body["progress"] = progress
            }
        }
        guard !body.isEmpty else { return }
        let sent = body
        _ = try await perform { try await $0.send("PATCH", url(trackId), sent) }
    }

    func getState(trackId: String) async throws -> TrackState {
        guard let entry = try await entry(trackId) else { return TrackState(status: TrackStatus.none) }
        return TrackState(
            score: entry.rating.map { Int($0.rounded()) },
            status: entry.status.flatMap { Self.statuses[$0] } ?? .reading,
            lastReadChapter: entry.progress?.number.flatMap { Float($0) },
            lastReadVolume: entry.progress?.volume.flatMap { Int($0) }
        )
    }

    func getUrl(trackId: String) async -> URL? { try? await entry(trackId)?.url.flatMap { URL(string: $0) } }

    func search(for manga: AidokuRunner.Manga, includeNsfw: Bool) async throws -> [TrackSearchItem] {
        try await search(title: manga.title, includeNsfw: includeNsfw)
    }

    func search(title: String, includeNsfw: Bool) async throws -> [TrackSearchItem] {
        let query = String(title.trimmingCharacters(in: .whitespaces).prefix(100))
        guard query.count >= 2 else { return [] }
        var components = URLComponents(string: "\(Self.resource)/titles")
        components?.queryItems = [.init(name: "q", value: query), .init(name: "media_type", value: "manga"), .init(name: "limit", value: "20")]
        guard let address = components?.url?.absoluteString else { return [] }
        let found: Found = try await perform { try await $0.object("GET", address) }
        return found.data.map { title in
            let status: PublishingStatus? = switch title.status {
                case 1: .ongoing
                case 2: .completed
                case 3: .cancelled
                case 4: .hiatus
                default: nil
            }
            let type: MediaType = switch title.country {
                case "kr": .manhwa
                case "cn": .manhua
                default: .manga
            }
            return TrackSearchItem(
                id: title.hid,
                title: title.title,
                coverUrl: title.cover_url,
                description: title.description,
                status: status,
                type: type,
                tracked: false
            )
        }
    }
}

// MARK: - Suivi privé
extension AniListTracker: PrivateTracker {
    func isPrivate(trackId: String) async throws -> Bool { try await api.isPrivate(trackId) }
    func setPrivate(_ value: Bool, trackId: String) async throws { try await api.setPrivate(value, trackId) }
}

extension AniListApi {
    private struct Reply: Decodable {
        struct Container: Decodable {
            struct Media: Decodable {
                struct Entry: Decodable { let `private`: Bool? }
                let mediaListEntry: Entry?
            }
            let Media: Media?
        }
        let data: Container?
    }

    private func ask(_ query: String, _ variables: [String: Any]) async throws -> Data {
        var request = await oauth.authorizedRequest(for: URL(string: "https://graphql.anilist.co")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TrackerProblem("AniList n'a pas accepté le changement.") }
        return data
    }

    fileprivate func isPrivate(_ trackId: String) async throws -> Bool {
        guard let id = Int(trackId) else { return false }
        let data = try await ask("query($id: Int) { Media(id: $id) { mediaListEntry { private } } }", ["id": id])
        return try JSONDecoder().decode(Reply.self, from: data).data?.Media?.mediaListEntry?.private ?? false
    }

    fileprivate func setPrivate(_ value: Bool, _ trackId: String) async throws {
        guard let id = Int(trackId) else { return }
        _ = try await ask(
            "mutation($id: Int, $private: Boolean) { SaveMediaListEntry(mediaId: $id, private: $private) { id } }",
            ["id": id, "private": value]
        )
    }
}

extension MangaBakaTracker: PrivateTracker {
    private struct Reply: Decodable {
        struct Entry: Decodable { let is_private: Bool? }
        let data: Entry?
    }

    private func request(_ trackId: String) async -> URLRequest {
        await api.oauth.authorizedRequest(for: URL(string: "https://api.mangabaka.org/v1/my/library/\(trackId)")!)
    }

    func isPrivate(trackId: String) async throws -> Bool {
        let (data, _) = try await URLSession.shared.data(for: await request(trackId))
        return try JSONDecoder().decode(Reply.self, from: data).data?.is_private ?? false
    }

    func setPrivate(_ value: Bool, trackId: String) async throws {
        var request = await request(trackId)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["is_private": value])
        let (_, response) = try await URLSession.shared.data(for: request)
        guard 200..<300 ~= (response as? HTTPURLResponse)?.statusCode ?? 0 else { throw TrackerProblem("MangaBaka n'a pas accepté le changement.") }
    }
}
