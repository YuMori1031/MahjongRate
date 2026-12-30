//
//  ProfileImagePath.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// Its output is only a validated object path. Legacy token URLs are never fetched.
enum ProfileImagePath {
    static let maximumBytes = 5 * 1024 * 1024

    static func validated(_ path: String?, uid: String) -> String? {
        guard !uid.isEmpty, !uid.contains("/"), let path,
              ["jpg", "jpeg", "png"].contains(where: { path == "profileImages/\(uid).\($0)" })
        else { return nil }
        return path
    }

    static func path(from legacyURL: String?, uid: String, bucket: String) -> String? {
        guard let legacyURL, let components = URLComponents(string: legacyURL),
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil else { return nil }
        let encoded = components.percentEncodedPath
        let path: String?
        switch components.scheme {
        case "gs" where components.host == bucket:
            path = String(encoded.dropFirst()).removingPercentEncoding
        case "https" where components.host == "firebasestorage.googleapis.com":
            let prefix = "/v0/b/\(bucket)/o/"
            guard encoded.hasPrefix(prefix) else { return nil }
            path = String(encoded.dropFirst(prefix.count)).removingPercentEncoding
        default:
            return nil
        }
        return validated(path, uid: uid)
    }
}
