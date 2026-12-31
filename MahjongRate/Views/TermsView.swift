//
//  TermsView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI

/// 利用規約の表示画面
struct TermsView: View {
    @Environment(\.dismiss) private var dismiss

    private let termsText = """
    利用規約（雀レート）

    この利用規約（以下「本規約」）は、雀レート（以下「本アプリ」）の利用条件を定めるものです。

    第1条（適用）
    本規約は、ユーザーと開発者との間の本アプリ利用に関する一切の関係に適用されます。

    第2条（利用登録）
    本アプリの一部機能はアカウント登録が必要です。登録情報は正確に入力してください。

    第3条（禁止事項）
    ユーザーは、以下の行為をしてはなりません。
    ・法令または公序良俗に違反する行為
    ・不正アクセスまたはそれを助長する行為
    ・他者になりすます行為
    ・本アプリの運営を妨げる行為
    ・嫌がらせ、脅迫、不適切な画像の掲載、他者の個人情報の無断入力
    ・その他、開発者が不適切と判断する行為

    第4条（ユーザーコンテンツ）
    ユーザーが本アプリに保存した記録・内容について、その責任はユーザー自身が負うものとします。
    不適切な内容はアプリ内から通報できます。開発者は通報内容を確認し、必要に応じて内容の削除または利用制限を行います。

    第5条（免責事項）
    本サービスの利用により生じた損害について、開発者は適用法令に従い責任を負います。本条は利用者の法令上の権利を制限するものではありません。

    第6条（サービスの変更・終了）
    開発者は保守、安全確保その他合理的な理由によりサービス内容を変更、一時停止または終了することがあります。重要な変更・終了は原則として事前にアプリ内またはウェブサイト等で告知します。緊急の場合は事後速やかに告知します。変更・終了に関して適用法令が認める利用者の権利を制限しません。

    第7条（利用規約の変更）
    利用規約の変更は適用法令に従い、必要な周知・同意取得を行います。

    第8条（お問い合わせ）
    お問い合わせは以下までご連絡ください。
    Web: https://www.yumori.dev/support/#contact
    """

    var body: some View {
        ScrollView {
            Text(termsText)
                .font(.footnote)
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            Link("販売条件・特定商取引法に基づく表記", destination: URL(string: "https://www.yumori.dev/terms/mahjongrate/")!)
                .padding([.horizontal, .bottom], 16)
        }
        .navigationTitle("利用規約")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("閉じる") { dismiss() }
            }
        }
    }
}
