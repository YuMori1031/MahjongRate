//
//  RecordPermissionNotice.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI

/// 記録の権限案内。広告非表示の契約へ誘導しない。
struct RecordPermissionNotice: View {
    let ownerUID: String?
    let memberIDs: [String]
    @ObservedObject private var auth = AuthViewModel.shared

    var body: some View {
        Text(RecordPermissions.notice(verifiedUID: auth.verifiedRecordUID, owner: ownerUID, memberIDs: memberIDs))
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
