//
//  GameResult.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import Foundation
import FirebaseFirestore

/// 対局セッションの結果情報を表すデータモデル
struct GameResult: Identifiable, Codable {
    /// FirestoreのドキュメントID
    @DocumentID var id: String?
    /// 親となる対局記録ID
    var gameRecordID: String
    /// 対局日
    var date: Date
    /// セッション名
    var title: String
    /// レート
    var rate: Double
    /// 原点
    var basePoints: Int
    /// 参加プレイヤーID一覧
    var playerIDs: [String] = []
    /// 更新日時
    var updatedAt: Timestamp?

    /// 対局結果を生成する
    init(
        id: String? = nil,
        gameRecordID: String,
        date: Date,
        title: String,
        rate: Double,
        basePoints: Int,
        playerIDs: [String] = [],
        updatedAt: Timestamp? = nil
    ) {
        self.id = id
        self.gameRecordID = gameRecordID
        self.date = date
        self.title = title
        self.rate = rate
        self.basePoints = basePoints
        self.playerIDs = playerIDs
        self.updatedAt = updatedAt
    }
}

extension GameResult {
    /// 対局ごとに合計点を千点単位に丸めてから収支を計算する。
    func balance(for playedScores: [Score]) -> Double {
        let points = playedScores.reduce(0) { $0 + $1.points * 100 }
        let remainder = points % 1000
        let rounded = points - remainder + (remainder >= 500 ? 1000 : 0)
        return Double(rounded - basePoints * playedScores.count) * (rate / 1000)
    }
}
