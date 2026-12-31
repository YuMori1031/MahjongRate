//
//  GameResultObservationScope.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// 共有結果配列へ別の記録やログアウト前の購読結果が遅れて反映されることを防ぐ。
struct GameResultObservationScope {
    private(set) var recordID: String?
    private var uid: String?
    private var generation = UUID()

    func isCurrent(recordID: String, uid: String) -> Bool {
        self.recordID == recordID && self.uid == uid
    }

    mutating func begin(recordID: String, uid: String) -> UUID {
        self.recordID = recordID
        self.uid = uid
        generation = UUID()
        return generation
    }

    func accepts(recordID: String, uid: String, generation: UUID) -> Bool {
        isCurrent(recordID: recordID, uid: uid) && self.generation == generation
    }

    mutating func reset() {
        recordID = nil
        uid = nil
        generation = UUID()
    }
}
