//
//  ScoreSheetView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/04.
//

import SwiftUI
import FirebaseFirestore

/// 局のスコア入力を行う画面
struct ScoreSheetView: View {
    /// 対象の記録ID
    let recordID: String
    /// 対象の対局情報
    let result: GameResult
    /// 対局の参加者
    let players: [Player]
    /// 編集対象の局
    let round: GameRound?
    /// 次の局番号
    let nextRoundNumber: Int
    /// 保存完了時のコールバック
    let onSaved: () -> Void

    /// 画面を閉じるための環境値
    @Environment(\.dismiss) private var dismiss

    private static let maxInput = Int.max / 100

    /// 入力中のスコア
    @State private var scores: [Score] = []
    // 変換できない入力も表示に残し、修正前に直前の有効値を保存するのを防ぐ。
    @State private var invalidInputs: [String: String] = [:]
    /// 符号選択の状態
    @State private var signSelection: [String: Bool] = [:]
    /// 休みの状態
    @State private var isResting: [String: Bool] = [:]
    /// キーボードフォーカス対象
    @FocusState private var focusedField: String?
    /// 既存スコアを読み込んだかどうか
    @State private var didLoadExistingScores = false
    /// 既存スコアの読み込み中かどうか
    @State private var isLoadingExistingScores = false
    /// 保存応答が返るまで閉じたり再送したりしない。
    @State private var isSaving = false
    @State private var existingSnapshot: ScoreTransactionStore.Existing?
    // 通信エラー後の再試行でも同じ新規局IDを使う。
    @State private var pendingNewRoundID = UUID().uuidString
    /// エラー表示の状態
    @State private var showAlert = false
    /// エラーメッセージ
    @State private var alertMessage = ""

    /// プレビュー実行中かどうか
    private var isPreview: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }

    /// 新規局は初期値から編集できる。既存局はサーバーの保存値が
    /// 全件読み込めた時だけ入力・保存を許可する。
    private var canSave: Bool {
        !isSaving && !isLoadingExistingScores && (round == nil || didLoadExistingScores)
    }

    private var activeScores: [Score] {
        scores.filter { isResting[$0.playerID] != true }
    }

    private var enteredTotal: Decimal {
        activeScores.reduce(Decimal.zero) { sum, score in
            let points = Decimal(score.points.magnitude) * 100
            return sum + (signSelection[score.playerID] == false ? -points : points)
        }
    }

    private var validationMessage: String? {
        guard let rule = result.settlementRule else { return nil }
        if activeScores.count != rule.seats { return "休みを除いて\(rule.seats)人にしてください。" }
        let difference = enteredTotal - Decimal(result.basePoints) * Decimal(rule.seats)
        return difference == 0 ? nil : "持ち点合計との差 \(difference.formatted())点"
    }

    /// スコア入力画面
    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if isLoadingExistingScores {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("保存済みスコアを読み込み中…")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }

                if round != nil && !didLoadExistingScores && !isLoadingExistingScores {
                    VStack(spacing: 6) {
                        Text("保存済みスコアを読み込んでください。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("再試行") {
                            Task { await loadExistingScoresIfNeeded() }
                        }
                    }
                }

                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(players) { player in
                            let pid = player.id ?? ""
                            if !pid.isEmpty {
                                playerRow(player: player, pid: pid)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .background(dismissArea)
                }
                .background(dismissArea)
                .disabled(!canSave)

                if result.settlementRule != nil {
                    Text("合計 \(enteredTotal, format: .number)点").monospacedDigit().allowsHitTesting(false)
                    if let message = validationMessage {
                        Text(message).font(.caption).foregroundStyle(.orange).allowsHitTesting(false)
                    }
                }

                Button(isSaving ? "保存中…" : "保存") {
                    focusedField = nil
                    Task { await save() }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .foregroundColor(.white)
                .background(canSave ? Color.blue : Color.gray)
                .disabled(!canSave)
                .cornerRadius(10)
            }
            .padding()
            .background(dismissArea)
            .onAppear {
                seedInitialScores()

                if round != nil {
                    Task { await loadExistingScoresIfNeeded() }
                }
            }
            .navigationTitle(round == nil ? "第\(nextRoundNumber)戦のスコアを入力" : "第\(round!.roundNumber)戦のスコアを編集")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }.disabled(isSaving)
                }
            }
            .interactiveDismissDisabled(isSaving)
            .alert("エラー", isPresented: $showAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage)
            }
        }
    }

    /// 背景だけでタップを受け取り、別の点数欄へのフォーカス移動を妨げない。
    private var dismissArea: some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture { focusedField = nil }
            .accessibilityHidden(true)
    }

    /// プレイヤーごとの入力行を作る
    private func playerRow(player: Player, pid: String) -> some View {
        // 初期値の0はプレースホルダーで見せ、最初の数字をそのまま入力できるようにする。
        // 全桁を消したら保存値は0に戻す。符号は入力欄とは別に選択する。
        let scoreBinding = Binding<String>(
            get: {
                if let text = invalidInputs[pid] { return text }
                let value = scores.first(where: { $0.playerID == pid })?.points.magnitude ?? 0
                return value == 0 ? "" : String(value)
            },
            set: { text in
                // 百点単位で入力できる範囲は従来と同じ。
                guard let newValue = Int(text.isEmpty ? "0" : text),
                      (0...Self.maxInput).contains(newValue) else {
                    invalidInputs[pid] = text
                    return
                }
                invalidInputs[pid] = nil
                if let idx = scores.firstIndex(where: { $0.playerID == pid }) {
                    let plus = signSelection[pid] ?? true
                    scores[idx].points = plus ? newValue : -newValue
                } else {
                    let plus = signSelection[pid] ?? true
                    let signed = plus ? newValue : -newValue

                    scores.append(
                        Score(
                            id: pid,
                            gameRecordID: recordID,
                            gameResultID: result.id ?? "",
                            gameRoundID: round?.id ?? "",
                            playerID: pid,
                            points: signed,
                            isResting: isResting[pid] ?? false
                        )
                    )
                }
            }
        )

        return VStack(alignment: .leading, spacing: 10) {
            Text(player.name)
                .allowsHitTesting(false)
                .font(.subheadline.weight(.semibold))

            HStack(spacing: 12) {
                Picker("", selection: Binding(
                    get: { signSelection[pid] ?? true },
                    set: { focusedField = nil; signSelection[pid] = $0 }
                )) {
                    Text("+").tag(true)
                    Text("-").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 90)

                HStack(spacing: 6) {
                    TextField("0", text: scoreBinding)
                        .accessibilityLabel("\(player.name)のスコア（百点単位）")
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                        .focused($focusedField, equals: pid)
                        .frame(width: 90)

                    Text("00点")
                        .allowsHitTesting(false)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer()

                Button {
                    focusedField = nil
                    isResting[pid, default: false].toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isResting[pid, default: false] ? "checkmark.square.fill" : "square")
                            .foregroundColor(.blue)
                            .font(.title3)
                        Text("休み")
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
                .overlay(dismissArea)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(.separator), lineWidth: 0.5)
        )
    }

    /// 初期状態のスコア配列を用意する
    private func seedInitialScores() {
        guard scores.isEmpty else { return }

        let rid = round?.id ?? ""

        scores = players.compactMap { p in
            guard let pid = p.id, !pid.isEmpty else { return nil }

            signSelection[pid] = true
            isResting[pid] = false

            return Score(
                id: pid,
                gameRecordID: recordID,
                gameResultID: result.id ?? "",
                gameRoundID: rid,
                playerID: pid,
                points: 0,
                isResting: false
            )
        }
    }

    /// 既存スコアの読み込みを行う
    @MainActor
    private func loadExistingScoresIfNeeded() async {
        guard let round, let roundID = round.id else { return }
        if isPreview {
            didLoadExistingScores = true
            return
        }
        guard !didLoadExistingScores, !isLoadingExistingScores else { return }

        isLoadingExistingScores = true
        defer { isLoadingExistingScores = false }

        do {
            guard let resultDocID = result.id else { return }

            let store = ScoreTransactionStore(recordID: recordID, resultID: resultDocID)
            let snapshot = try await store.loadExisting(roundID: roundID)
            let fetched = snapshot.scoresByPlayer
            let expected = round.playerIDs ?? result.playerIDs
            guard Set(players.compactMap(\.id)) == Set(expected),
                  Set(expected) == Set(fetched.keys) else {
                throw ScoreTransactionStore.Failure.malformed
            }

            await MainActor.run {
                for p in players {
                    guard let pid = p.id else { continue }
                    guard let sc = fetched[pid] else { continue }

                    if let idx = scores.firstIndex(where: { $0.playerID == pid }) {
                        scores[idx].points = sc.points
                        scores[idx].isResting = sc.isResting
                    } else {
                        scores.append(sc)
                    }

                    signSelection[pid] = (sc.points >= 0)
                    isResting[pid] = sc.isResting
                }
                // 部分的な取得や変換失敗の状態では保存可能にしない。
                existingSnapshot = snapshot
                didLoadExistingScores = true
            }
        } catch {
            await MainActor.run {
                alertMessage = "保存済みスコアの読み込みに失敗しました: \(error.localizedDescription)"
                showAlert = true
            }
        }
    }

    /// スコアを保存する
    @MainActor
    private func save() async {
        guard let resultDocID = result.id else { return }
        // UIの無効化に加えて、保存ルートでも未ロードの既存局を拒否する。
        guard canSave else {
            alertMessage = "保存済みスコアの読み込みを完了してから保存してください。"
            showAlert = true
            return
        }

        // 局を作成する前に全員分を確認する。既存データがInt.minの場合も絶対値に変換できない。
        guard invalidInputs.isEmpty, scores.allSatisfy({ $0.points.magnitude <= UInt(Self.maxInput) }) else {
            alertMessage = "点数欄には0〜\(Self.maxInput)の数字を入力し、符号は＋／−で選択してください。"
            showAlert = true
            return
        }

        guard result.hasValidCalculationSettings else {
            alertMessage = "レート・持ち点・精算設定が不正です。対局設定を確認してください。"
            showAlert = true
            return
        }

        if let message = validationMessage {
            alertMessage = message
            showAlert = true
            return
        }

        guard !isPreview else {
            onSaved()
            dismiss()
            return
        }

        isSaving = true
        defer { isSaving = false }
        do {
            let roundID = round?.id ?? pendingNewRoundID
            if round != nil && (round?.id == nil || existingSnapshot == nil) {
                throw ScoreTransactionStore.Failure.missing
            }
            let normalized = scores.map { sc in
                let pid = sc.playerID
                let resting = isResting[pid] ?? false
                let signed = (signSelection[pid] ?? true) ? abs(sc.points) : -abs(sc.points)
                return Score(
                    id: pid,
                    gameRecordID: recordID,
                    gameResultID: resultDocID,
                    gameRoundID: roundID,
                    playerID: pid,
                    points: resting ? 0 : signed,
                    isResting: resting
                )
            }
            let store = ScoreTransactionStore(recordID: recordID, resultID: resultDocID)
            try await store.save(result: result, roundID: roundID, expectedRoundNumber: nextRoundNumber,
                                 loaded: existingSnapshot, scores: normalized)
            // サーバーが全件のコミットを確認した場合だけ画面を閉じる。
            onSaved()
            dismiss()
        } catch {
            // 失敗した場合も入力、符号、休みを維持する。
            alertMessage = "保存できませんでした: " + error.localizedDescription
            showAlert = true
        }
    }
}

#Preview("新規局（round=nil）") {
    let recordID = "record123"
    let resultID = "session1"

    let result = GameResult(
        id: resultID,
        gameRecordID: recordID,
        date: Date(),
        title: "半荘1回目",
        rate: 50.0,
        basePoints: 25000,
        playerIDs: ["p1", "p2", "p3", "p4"],
        updatedAt: nil
    )

    let players: [Player] = [
        Player(id: "p1", name: "A"),
        Player(id: "p2", name: "B"),
        Player(id: "p3", name: "C"),
        Player(id: "p4", name: "D")
    ]

    return ScoreSheetView(
        recordID: recordID,
        result: result,
        players: players,
        round: nil,
        nextRoundNumber: 1,
        onSaved: {}
    )
}

#Preview("既存局編集（roundあり：初期は0→Firestore注入）") {
    let recordID = "record123"
    let resultID = "session1"

    let result = GameResult(
        id: resultID,
        gameRecordID: recordID,
        date: Date(),
        title: "半荘1回目",
        rate: 50.0,
        basePoints: 25000,
        playerIDs: ["p1", "p2", "p3", "p4"],
        updatedAt: nil
    )

    let players: [Player] = [
        Player(id: "p1", name: "A"),
        Player(id: "p2", name: "B"),
        Player(id: "p3", name: "C"),
        Player(id: "p4", name: "D")
    ]

    let round = GameRound(
        id: "round1",
        gameRecordID: recordID,
        gameResultID: resultID,
        roundNumber: 3
    )

    return ScoreSheetView(
        recordID: recordID,
        result: result,
        players: players,
        round: round,
        nextRoundNumber: 4,
        onSaved: {}
    )
}
