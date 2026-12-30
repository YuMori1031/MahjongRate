//
//  ProfileImageUploadPolicy.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// Deterministic policy, deliberately independent of the device's actual SCA service.
/// No result or setting is serialized to a server.
enum ProfileImageUploadPolicy {
    enum Result: Equatable, CaseIterable { case permitted, sensitive, unavailable, failed }

    static func resolve(beforeAvailable: Bool, afterAvailable: Bool, cancelled: Bool,
                        analysis: Result) -> Result {
        guard !cancelled else { return .failed }
        // 既存画像についても、既に得た検知/失敗を設定変更で許可へ逆転させない。
        if analysis == .sensitive || analysis == .failed { return analysis }
        guard beforeAvailable, afterAvailable else { return .unavailable }
        return analysis
    }

    static func mayUpload(beforeAvailable: Bool, afterAvailable: Bool, cancelled: Bool,
                          analysis: Result) -> Bool {
        resolve(beforeAvailable: beforeAvailable, afterAvailable: afterAvailable,
                cancelled: cancelled, analysis: analysis) == .permitted
    }

    static func mayDisplay(_ result: Result) -> Bool {
        result == .permitted || result == .unavailable
    }
}
