//
//  AppUpdatePolicy.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation
import Combine

/// App Storeのmarketing versionを整数の3要素として比較する。
struct AppVersion: Comparable, Equatable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard (1...3).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  part.count == 1 || part.first != "0", let number = Int(part), number <= 999 else { return nil }
            numbers.append(number)
        }
        guard numbers[0] > 0 else { return nil }
        major = numbers[0]; minor = numbers[1]; patch = numbers[2]
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    var description: String { "\(major).\(minor).\(patch)" }
}

struct AppUpdatePolicy: Equatable {
    static let endpoint = URL(string: "https://www.yumori.dev/updates/mahjongrate.json")!
    static let appStoreURL = URL(string: "https://apps.apple.com/jp/app/id6757226979")!
    static let maximumResponseBytes = 4_096
    let latest: AppVersion
    let minimum: AppVersion

    private struct Payload: Decodable {
        let schemaVersion: Int
        let latestVersion: String
        let minimumSupportedVersion: String
    }

    enum PolicyError: Error { case invalid }

    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= maximumResponseBytes else { throw PolicyError.invalid }
        let decoded = try JSONDecoder().decode(Payload.self, from: data)
        guard decoded.schemaVersion == 1,
              let latest = AppVersion(decoded.latestVersion),
              let minimum = AppVersion(decoded.minimumSupportedVersion),
              minimum <= latest else { throw PolicyError.invalid }
        return Self(latest: latest, minimum: minimum)
    }

    enum Notice: Equatable {
        case none
        case recommended(AppVersion)
        case required(latest: AppVersion, minimum: AppVersion)
    }

    func notice(for current: AppVersion) -> Notice {
        if current < minimum { return .required(latest: latest, minimum: minimum) }
        if current < latest { return .recommended(latest) }
        return .none
    }

    /// Cookie・認証データを送らない、固定HTTPS URLへの短い読み取りのみ。
    static func fetch(session: URLSession? = nil) async throws -> Self {
        let actualSession = session ?? makeSession()
        defer { if session == nil { actualSession.finishTasksAndInvalidate() } }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await actualSession.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == endpoint, http.mimeType == "application/json" else { throw PolicyError.invalid }
        return try decode(data)
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 5
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}

/// ネットワーク状態・既存画面に依存しない更新方針。失敗時は通常画面を維持する。
@MainActor
final class AppUpdateModel: ObservableObject {
    @Published private(set) var notice: AppUpdatePolicy.Notice = .none
    @Published private(set) var isChecking = false

    private let current: AppVersion?
    private let defaults: UserDefaults
    private let fetchPolicy: () async throws -> AppUpdatePolicy
    private let now: () -> TimeInterval
    private var lastAttempt: TimeInterval?
    private var lastSuccess = false
    private let dismissalKey = "appUpdate.dismissedMarketingVersion"

    init(currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         defaults: UserDefaults = .standard,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         fetchPolicy: @escaping () async throws -> AppUpdatePolicy = { try await AppUpdatePolicy.fetch() }) {
        current = currentVersion.flatMap(AppVersion.init)
        self.defaults = defaults
        self.now = now
        self.fetchPolicy = fetchPolicy
    }

    /// 成功後15分、失敗後60秒、利用者の再確認でも5秒以内の再通信は抑制する。
    func check(manual: Bool = false) async {
        guard let current, !isChecking else { return }
        let interval: TimeInterval = manual ? 5 : (lastSuccess ? 900 : 60)
        let timestamp = now()
        if let lastAttempt, timestamp - lastAttempt < interval { return }
        lastAttempt = timestamp
        isChecking = true
        defer { isChecking = false }
        do {
            let policy = try await fetchPolicy()
            try Task.checkCancellation()
            lastSuccess = true
            let next = policy.notice(for: current)
            if case let .recommended(version) = next,
               defaults.string(forKey: dismissalKey) == version.description {
                notice = .none
            } else {
                notice = next
            }
        } catch {
            // 取得不能・不正JSONで利用を止めない。再確認も失敗なら強制画面を解除。
            // 実データのアクセス制御は引き続きFirebase側で行う。
            lastSuccess = false
            notice = .none
        }
    }

    func dismissRecommendation() {
        guard case let .recommended(version) = notice else { return }
        defaults.set(version.description, forKey: dismissalKey)
        notice = .none
    }

    var requiresUpdate: Bool {
        if case .required = notice { return true }
        return false
    }
}
