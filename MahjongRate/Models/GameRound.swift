//
//  GameRound.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import Foundation
import FirebaseFirestore

/// 1局分のラウンド情報を表すデータモデル
struct GameRound: Identifiable, Codable {
    /// FirestoreのドキュメントID
    @DocumentID var id: String?
    /// 親となる対局記録ID
    var gameRecordID: String
    /// 親となるセッションID
    var gameResultID: String
    /// 作成者UID。旧形式ではnilのままとする。
    let createdBy: String?
    /// 局番号
    var roundNumber: Int
    /// この局の保存時点の参加候補。旧形式は結果のplayerIDsで読み取る。
    var playerIDs: [String]? = nil

    init(id: String? = nil, gameRecordID: String, gameResultID: String,
         roundNumber: Int, playerIDs: [String]? = nil, createdBy: String? = nil) {
        self.id = id
        self.gameRecordID = gameRecordID
        self.gameResultID = gameResultID
        self.roundNumber = roundNumber
        self.playerIDs = playerIDs
        self.createdBy = createdBy
    }
}
