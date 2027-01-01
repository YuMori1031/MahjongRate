//
//  ContentView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI
import FirebaseAuth
import FirebaseCore

/// 対局記録の一覧を表示するメイン画面
struct ContentView: View {
    /// ストレージViewModel
    @StateObject private var vm = StorageViewModel.shared
    @ObservedObject private var auth = AuthViewModel.shared
    @EnvironmentObject private var additionalAds: AdPresentationCoordinator
    @EnvironmentObject private var admob: AdmobController
    var advertisingAllowed = false
    var onAdvertisingSurfaceChanged: (Bool, Bool) -> Void = { _, _ in }
    var onAdvertisingInteraction: () -> Void = {}
    @State private var isRecordListVisible = false
    @State private var suppressAdsAfterExit = false
    @State private var searchText = ""
    @State private var isSearchPresented = false
    @State private var sortOrder: LocalListSortOrder = .newestFirst
    @State private var isShowingSortMenu = false

    private var localAdSurfaceSafe: Bool {
        isRecordListVisible && path.isEmpty && vm.recordsState == .confirmed &&
        !showingAddGameView && !showingDeleteAlert && !showingJoinGameView &&
        !showingRecordLimitAlert && !vm.leaveOperationFailed && !suppressAdsAfterExit &&
        !LocalListQuery.blocksAdvertising(searchPresented: isSearchPresented, query: searchText, sortPresented: isShowingSortMenu)
    }

    private var wantsNativeAd: Bool { vm.gameRecords.count >= 3 && AdConfiguration.current?.nativeID != nil }
    private var nativeCardVisible: Bool {
        advertisingAllowed && localAdSurfaceSafe && wantsNativeAd &&
        admob.canLoadBanner && additionalAds.nativeAd != nil
    }

    /// ナビゲーションのパス
    @Binding var path: [GameRecord]

    /// 新規記録シート表示フラグ
    @State private var showingAddGameView = false
    /// 退出アラート表示フラグ
    @State private var showingDeleteAlert = false
    /// 退出対象の記録ID
    @State private var gameRecordToDeleteID: String?
    /// 招待参加シート表示フラグ
    @State private var showingJoinGameView = false
    /// 記録上限アラート表示フラグ
    @State private var showingRecordLimitAlert = false

    init(path: Binding<[GameRecord]>, advertisingAllowed: Bool = false,
         onAdvertisingSurfaceChanged: @escaping (Bool, Bool) -> Void = { _, _ in },
         onAdvertisingInteraction: @escaping () -> Void = {}) {
        self._path = path
        self.advertisingAllowed = advertisingAllowed
        self.onAdvertisingSurfaceChanged = onAdvertisingSurfaceChanged
        self.onAdvertisingInteraction = onAdvertisingInteraction
    }

    /// 現在のユーザーID
    private var currentUserID: String? {
        #if DEBUG
        let isPreview = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        if isPreview {
            return "preview-user"
        }
        #endif
        return auth.verifiedRecordUID
    }

    /// 画面の本体
    var body: some View {
        recordListView
            .searchable(text: $searchText, isPresented: $isSearchPresented,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "検索")
            .onChange(of: isSearchPresented) { _, _ in onAdvertisingInteraction() }
            .onChange(of: searchText) { _, _ in onAdvertisingInteraction() }
            .onAppear { isRecordListVisible = true }
            .onDisappear { isRecordListVisible = false; onAdvertisingSurfaceChanged(false, false) }
            .onChange(of: localAdSurfaceSafe, initial: true) { _, safe in
                onAdvertisingSurfaceChanged(safe, wantsNativeAd)
            }
            .onChange(of: wantsNativeAd) { _, native in
                onAdvertisingSurfaceChanged(localAdSurfaceSafe, native)
            }
            .onChange(of: path.isEmpty) { _, empty in
                if !empty { suppressAdsAfterExit = false }
            }
            // 行の標準NavigationLinkを妨げないよう、スクロール操作のみ監視する。
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in onAdvertisingInteraction() })
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // ネイティブの実広告が表示された時だけバナーを外す。失敗時はバナーへ。
                if advertisingAllowed && localAdSurfaceSafe && !nativeCardVisible && admob.canLoadBanner {
                    AdMobBannerView(isEligible: { advertisingAllowed && localAdSurfaceSafe && !nativeCardVisible })
                        .padding(.horizontal, 12)
                        .background(Color(.systemBackground))
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("記録")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if path.isEmpty && !vm.gameRecords.isEmpty {
                        Button {
                            onAdvertisingInteraction()
                            isShowingSortMenu = true
                        } label: { Image(systemName: "arrow.up.arrow.down") }
                        .accessibilityLabel("記録を並べ替え")
                        .accessibilityValue(sortOrder.label)
                    }
                    if path.isEmpty && (vm.recordsState == .confirmed || !vm.gameRecords.isEmpty) {
                        addRecordMenu
                    }
                    AppMenuButton()
                }
            }
            .task {
                let isPreview = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
                if !isPreview { vm.startMyGameRecords() }
            }
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("記録の並べ替え", isPresented: $isShowingSortMenu, titleVisibility: .visible) {
            ForEach(LocalListSortOrder.allCases, id: \.self) { order in
                Button(order.label + (sortOrder == order ? "（選択中）" : "")) {
                    onAdvertisingInteraction()
                    sortOrder = order
                }
            }
            Button("キャンセル", role: .cancel) { onAdvertisingInteraction() }
        } message: {
            Text("更新日時またはタイトルで並べ替えます。")
        }
        .sheet(isPresented: $showingAddGameView) {
            AddGameRecordView()
        }
        .sheet(isPresented: $showingJoinGameView) {
            NavigationStack {
                JoinGameRecordView()
            }
        }
        .alert("上限に達しました", isPresented: $showingRecordLimitAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("記録は最大50件まで作成できます。")
        }
        .alert("この記録から退出しますか？", isPresented: $showingDeleteAlert) {
            Button("退出", role: .destructive) {
                if let id = gameRecordToDeleteID,
                   let record = vm.gameRecords.first(where: { $0.id == id }) {
                    suppressAdsAfterExit = true
                    onAdvertisingInteraction()
                    vm.leaveOrDeleteGameRecord(record)
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            if let id = gameRecordToDeleteID,
               let record = vm.gameRecords.first(where: { $0.id == id }) {
                Text(deleteAlertMessage(for: record))
            } else {
                Text("この操作を行うと、記録一覧からこの項目が削除されます。")
            }
        }
        .alert("退出を完了できませんでした", isPresented: $vm.leaveOperationFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("通信状況をご確認ください。記録が一覧に残っている場合は再度退出してください。")
        }
    }

    /// 「記録なし」はサーバーで0件と確認できた場合だけ表示する。
    @ViewBuilder
    private var recordListView: some View {
        if vm.recordsState == .loading {
            ProgressView("読み込み中…")
        } else if vm.recordsState == .failed || (vm.recordsState == .cached && vm.gameRecords.isEmpty) {
            ContentUnavailableView {
                Label(vm.recordsState == .failed ? "記録を取得できません" : "サーバーに確認中…",
                      systemImage: "arrow.triangle.2.circlepath")
            } description: {
                Text("通信環境を確認してください。")
            } actions: {
                Button("再試行") { onAdvertisingInteraction(); vm.startMyGameRecords() }
            }
        } else if vm.gameRecords.isEmpty, case .unreadable(let count) = vm.recordsState {
            ContentUnavailableView {
                Label("記録を読み込めません", systemImage: "exclamationmark.triangle")
            } actions: {
                unreadableNotice(count)
            }
        } else if vm.gameRecords.isEmpty {
            emptyStateView
        } else {
            List {
                if case .unreadable(let count) = vm.recordsState {
                    unreadableNotice(count)
                }
                let records = sortedRecords
                if records.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label(vm.recordsState == .confirmed ? "一致する記録がありません" : "取得済みの記録に一致するものがありません",
                                  systemImage: "magnifyingglass")
                        } description: {
                            Text("検索欄の「×」で条件を解除できます。")
                        }
                    }
                } else if sortOrder.groupsByMonth {
                    let groups = Dictionary(grouping: records) { LocalListQuery.monthKey(for: recordDate($0)) }
                    let keys = groups.keys.sorted { sortOrder == .newestFirst ? $0 > $1 : $0 < $1 }
                    ForEach(keys, id: \.self) { key in
                        Section(header: Text(key)) {
                            ForEach(groups[key] ?? []) { record in
                                recordRow(record)
                            }
                        }
                    }
                } else {
                    ForEach(records) { record in
                        recordRow(record)
                    }
                }
                if nativeCardVisible, let advertisement = additionalAds.nativeAd {
                    Section {
                        NativeAdvertisementView(ad: advertisement,
                            isEligible: { advertisingAllowed && localAdSurfaceSafe && admob.canLoadBanner })
                            .listRowSeparator(.hidden)
                    } header: {
                        Text("広告").font(.caption)
                    }
                }
            }
            .animation(.default, value: vm.gameRecords)
        }
    }

    private func unreadableNotice(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(count)件の記録を読み込めませんでした。")
                .font(.subheadline)
            Button("再試行") { onAdvertisingInteraction(); vm.startMyGameRecords() }
                .buttonStyle(.bordered)
        }
    }

    /// 検索・並べ替え後も元の記録オブジェクトと退出対象IDを保持する。
    private func recordRow(_ record: GameRecord) -> some View {
        NavigationLink(value: record) {
            rowView(for: record)
        }
        .swipeActions(edge: .trailing) {
            Button {
                onAdvertisingInteraction()
                gameRecordToDeleteID = record.id
                showingDeleteAlert = true
            } label: {
                Label("退出", systemImage: "person.fill.xmark")
            }
            .tint(.red)
        }
    }

    /// 記録行の表示
    @ViewBuilder
    private func rowView(for record: GameRecord) -> some View {
        let uid = currentUserID
        let isCreator = (record.createdBy == uid)

        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(isCreator ? Color.yellow : Color.blue)

                VStack(spacing: 2) {
                    Image(systemName: isCreator ? "crown.fill" : "person.2.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.white)

                    Text(isCreator ? "管理者" : "メンバー")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(isCreator ? .red : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 2)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text(record.title.isEmpty ? "タイトルなし" : record.title)
                    .font(.headline)
                    .foregroundColor(.primary)
                    .lineLimit(1)

                if let desc = record.description, !desc.isEmpty {
                    Text(desc)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                if let updatedAt = record.updatedAt {
                    let updatedDate = updatedAt.dateValue()
                    Text("最終更新: \(updatedDate, formatter: DateFormatter.japaneseShortFormat)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("対局結果なし")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text("参加者")
                    .font(.caption2)
                    .foregroundColor(.secondary)

                Text("\(record.memberIDs.count)人")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(Color.gray.opacity(0.15))
                    )
                    .foregroundColor(.primary)
            }
        }
        .padding(.vertical, 6)
    }

    /// 作成と参加の選択肢をiOS標準の追加メニューにまとめる。
    private var addRecordMenu: some View {
        Menu {
            Button("新しく記録を作成") {
                onAdvertisingInteraction()
                guard RecordPermissions.canCreate(verifiedUID: currentUserID) else { return }
                if vm.gameRecords.count >= 50 {
                    showingRecordLimitAlert = true
                } else {
                    showingAddGameView = true
                }
            }
            .disabled(!RecordPermissions.canCreate(verifiedUID: currentUserID))
            Button("招待コードで参加") {
                onAdvertisingInteraction()
                guard RecordPermissions.canCreate(verifiedUID: currentUserID) else { return }
                showingJoinGameView = true
            }
            .disabled(!RecordPermissions.canCreate(verifiedUID: currentUserID))
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("記録を追加")
    }

    /// 記録未作成時の表示
    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 48))
                .foregroundColor(.secondary)

            Text("まだ記録がありません")
                .font(.headline)

            Text(
                """
                右上の ＋ ボタンから
                記録の作成や参加ができます。
                """
            )
            .font(.subheadline)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 退出アラートの文言を生成する
    private func deleteAlertMessage(for record: GameRecord) -> String {
        let title = record.title.isEmpty ? "タイトルなし" : record.title
        let uid = currentUserID

        guard let uid else {
            return """
            タイトル: \(title)

            記録一覧から削除されます。
            """
        }

        let isCreator = (record.createdBy == uid)
        let otherMembers = record.memberIDs.filter { $0 != uid }
        let hasOthers = !otherMembers.isEmpty

        if !hasOthers {
            return """
            タイトル: \(title)

            記録一覧から削除されます。
            他のメンバーがいないため、
            この記録は完全に削除されます。
            """
        }

        if isCreator {
            return """
            タイトル: \(title)

            記録一覧から削除されます。
            退出すると管理者の役割は、
            残っているメンバーに引き継がれます。
            """
        }

        return """
        タイトル: \(title)

        記録一覧から削除されます。
        ほかのメンバーの記録には影響しません。
        """
    }

    /// 既存の表示順と同様、更新日時がない記録は記録日を使う。
    private func recordDate(_ record: GameRecord) -> Date {
        record.updatedAt?.dateValue() ?? record.date
    }

    private var sortedRecords: [GameRecord] {
        let terms = LocalListQuery.terms(for: searchText)
        let records = vm.gameRecords.filter { record in
            guard !terms.isEmpty else { return true }
            let title = record.title.isEmpty ? "タイトルなし" : record.title
            let role = record.createdBy == currentUserID ? "管理者" : "メンバー"
            let fields = [title, record.description ?? "", role, "参加者 \(record.memberIDs.count)人"]
                + LocalListQuery.dateFields(for: recordDate(record))
                + LocalListQuery.dateFields(for: record.date)
            return LocalListQuery.matches(terms: terms, fields: fields)
        }
        return LocalListQuery.ordered(records, by: sortOrder, date: recordDate) {
            $0.title.isEmpty ? "タイトルなし" : $0.title
        }
    }

}

#Preview {
    let vm = StorageViewModel.shared
    vm.gameRecords = PreviewData.gameRecords

    return NavigationStack {
        ContentView(path: .constant([]))
    }
    .environmentObject(AdmobController())
    .environmentObject(AdPresentationCoordinator())
}
