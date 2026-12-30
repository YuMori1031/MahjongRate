//
//  AuthProfilePhotoREST.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// Firebase AuthのIDトークンで、本人のプロフィール写真属性だけを明示的に削除する。
/// Firebase iOS SDK 12.19.3 の nil の profile change は PHOTO_URL の削除指定を
/// 送らないため、ローカル表示だけ消えてサーバーにURLが残る経路を避ける。
/// 公式API: https://docs.cloud.google.com/identity-platform/docs/use-rest-api
enum AuthProfilePhotoREST {
    struct Failure: LocalizedError {
        var errorDescription: String? {
            "プロフィール画像情報の削除を確認できませんでした。再試行してください。"
        }
    }

    static func clearPhotoURL(
        idToken: String, apiKey: String, uid: String,
        bundleID: String? = Bundle.main.bundleIdentifier,
        endpoint: URL = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:update")!,
        session: URLSession = .shared
    ) async throws {
        // 実アプリは既定のGoogle HTTPS APIを使用。ローカル試験時のみloopbackを明示注入。
        let googleEndpoint = endpoint.scheme == "https"
            && endpoint.host == "identitytoolkit.googleapis.com" && endpoint.path == "/v1/accounts:update"
        #if DEBUG
        let trustedEndpoint = googleEndpoint || (endpoint.scheme == "http"
            && endpoint.host == "127.0.0.1" && endpoint.path == "/identitytoolkit.googleapis.com/v1/accounts:update")
        #else
        let trustedEndpoint = googleEndpoint
        #endif
        guard trustedEndpoint, !idToken.isEmpty, !apiKey.isEmpty, !uid.isEmpty,
              var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        else { throw Failure() }
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let url = components.url else { throw Failure() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bundleID {
            request.setValue(bundleID, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        request.timeoutInterval = 30
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "idToken": idToken,
            "deleteAttribute": ["PHOTO_URL"],
            "returnSecureToken": false
        ])
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["localId"] as? String == uid,
              (payload["photoUrl"] as? String ?? "").isEmpty else {
            // トークン、キー、レスポンス本文等をログに残さない。
            throw Failure()
        }
    }
}
