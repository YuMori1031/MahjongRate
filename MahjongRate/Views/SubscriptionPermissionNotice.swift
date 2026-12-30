//
//  SubscriptionPermissionNotice.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI
import FirebaseAuth

struct SubscriptionPermissionNotice: View {
    var ownerUID: String? = nil
    @EnvironmentObject private var subscription: SubscriptionEntitlementReader
    @ObservedObject private var auth = AuthViewModel.shared
    @State private var showingPlan = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SubscriptionPermissions.notice(uid: auth.user?.uid, owner: ownerUID, state: subscription.state(for: auth.user?.uid)))
                .font(.footnote).foregroundStyle(.secondary)
            if ownerUID == nil || ownerUID == auth.user?.uid {
                Button("管理者プランを確認") { showingPlan = true }
                    .font(.footnote)
            }
        }
        .sheet(isPresented: $showingPlan) {
            NavigationStack { SubscriptionDraftView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { showingPlan = false } } } }
        }
    }
}
