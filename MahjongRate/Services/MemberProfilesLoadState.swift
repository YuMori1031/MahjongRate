//
//  MemberProfilesLoadState.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// One current record request. Late, cancelled, or different-session responses cannot change its status.
struct MemberProfilesLoadState: Equatable {
    enum Status: Equatable { case idle, loading, loaded, failed }
    enum Presentation: Equatable {
        case loading, failed, empty, rows(missing: Int)
    }

    private(set) var scope: String?
    private(set) var generation = UUID()
    private(set) var status: Status = .idle

    mutating func begin(recordID: String) -> UUID {
        scope = recordID
        generation = UUID()
        status = .loading
        return generation
    }

    mutating func reset() {
        self = Self()
    }

    @discardableResult
    mutating func complete(recordID: String, token: UUID, succeeded: Bool,
                           sameSession: Bool, cancelled: Bool) -> Bool {
        guard scope == recordID, generation == token, status == .loading,
              sameSession, !cancelled else { return false }
        status = succeeded ? .loaded : .failed
        return true
    }

    func presentation(for recordID: String, expectedIDs: [String], loadedIDs: [String]) -> Presentation {
        guard scope == recordID else { return .loading }
        switch status {
        case .idle, .loading: return .loading
        case .failed: return .failed
        case .loaded:
            let expected = Set(expectedIDs)
            let loaded = Set(loadedIDs).intersection(expected)
            if expected.isEmpty { return .empty }
            if loaded.isEmpty { return .failed }
            return .rows(missing: expected.subtracting(loaded).count)
        }
    }
}
