import SwiftUI
import Charts

/// 記録全体を一度に取得し、プレイヤーを切り替えるときは再通信せず手元の集計を表示する。
struct PlayerStatisticsView: View {
    let recordID: String
    @State private var players: [PlayerStatistics] = []
    @State private var selectedID: String?
    @State private var loading = true
    @State private var failed = false
    @State private var excluded = 0
    @State private var reload = 0

    var body: some View {
        Group {
            if loading {
                ProgressView("成績を集計中…")
            } else if failed {
                ContentUnavailableView {
                    Label("統計を読み込めませんでした", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("再試行") { reload += 1 }
                }
            } else if let player = players.first(where: { $0.id == selectedID }) ?? players.first {
                ScrollViewReader { proxy in
                    List {
                        if excluded > 0 {
                            Text("スコアの不足・重複・不正な設定がある\(excluded)戦を除外しました。対局結果を確認してください。")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        Section {
                            Picker("プレイヤー", selection: Binding(
                                get: { player.id }, set: { selectedID = $0 }
                            )) {
                                ForEach(players) { item in
                                    Text(item.name).tag(item.id)
                                }
                            }
                            .id("selection")
                            summary(player)
                        }
                        Section("累計収支の推移") {
                            trend(player)
                        }
                        Section {
                            distribution(player)
                        } header: {
                            Text("順位分布")
                        } footer: {
                            Text("休みを除き、各戦の得点が高い順に集計します。同点は同順位です。")
                        }
                        Section("参加プレイヤーの合計収支") {
                            ForEach(players) { item in
                                Button {
                                    selectedID = item.id
                                    withAnimation { proxy.scrollTo("selection", anchor: .top) }
                                } label: {
                                    HStack {
                                        Image(systemName: item.id == player.id ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(Color.accentColor)
                                        Text(item.name)
                                        Spacer()
                                        Text(item.total, format: .number.precision(.fractionLength(0...2)))
                                            .monospacedDigit()
                                    }
                                    .foregroundStyle(Color.primary)
                                }
                            }
                        }
                    }
                    .refreshable { await load(showProgress: false) }
                }
            } else if excluded > 0 {
                ContentUnavailableView("精算できる対局がありません", systemImage: "exclamationmark.triangle",
                                       description: Text("対局結果でスコアと精算設定を確認してください。"))
            } else {
                ContentUnavailableView("まだ成績がありません", systemImage: "chart.bar",
                                       description: Text("対局のスコアを保存すると統計が表示されます。"))
            }
        }
        .navigationTitle("プレイヤー統計")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("更新", systemImage: "arrow.clockwise") { reload += 1 }
                    .disabled(loading)
                AppMenuButton()
            }
        }
        .task(id: reload) { await load() }
    }

    private func summary(_ player: PlayerStatistics) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("合計収支").font(.subheadline).foregroundStyle(.secondary)
            Text(player.total, format: .number.precision(.fractionLength(0...2)))
                .font(.largeTitle.bold()).monospacedDigit()
                .foregroundStyle(player.total < 0 ? Color.red : Color.primary)
            LabeledContent("参加対局数", value: "\(player.count)戦")
            LabeledContent("平均順位") {
                Text(player.average, format: .number.precision(.fractionLength(2)))
            }
            LabeledContent("トップ率") {
                Text(player.firstRate, format: .percent.precision(.fractionLength(1)))
            }
        }
        .padding(.vertical, 6)
    }

    private func trend(_ player: PlayerStatistics) -> some View {
        Chart {
            RuleMark(y: .value("基準", 0)).foregroundStyle(.secondary.opacity(0.4))
            ForEach(player.history) { entry in
                LineMark(x: .value("参加順", entry.id), y: .value("累計収支", entry.balance))
                    .foregroundStyle(Color.accentColor)
                    .symbol(.circle)
                    .accessibilityLabel(entry.title)
            }
        }
        .chartXAxis {
            // 参加順は1始まり。対局数を5で割って切り上げ、横軸の目盛りを最大5個に抑える。
            AxisMarks(values: Array(stride(from: 1, through: player.history.count,
                                          by: max(1, (player.history.count + 4) / 5))))
        }
        .chartXAxisLabel("対局結果（参加順）")
        .frame(height: 200)
        .padding(.vertical, 8)
    }

    private func distribution(_ player: PlayerStatistics) -> some View {
        // 4位までは該当局がなくても表示し、5位以下の記録があればその順位まで広げる。
        Chart(1...max(4, player.ranks.keys.max() ?? 1), id: \.self) { rank in
            let count = player.ranks[rank, default: 0]
            BarMark(x: .value("順位", "\(rank)位"), y: .value("対局数", count))
                .foregroundStyle(rank == 1 ? Color.teal : Color.accentColor)
                .cornerRadius(5)
                .annotation(position: .top) { Text("\(count)").font(.caption) }
        }
        .chartYScale(domain: 0...((player.ranks.values.max() ?? 0) + 1))
        .chartYAxis(.hidden)
        .frame(height: 150)
        .padding(.vertical, 8)
    }

    @MainActor
    private func load(showProgress: Bool = true) async {
        // 引っ張って更新するときは、操作中のリストが消えないよう全画面の進捗表示を省く。
        loading = showProgress
        defer { loading = false }
        do {
            let result = try await FirestoreStorage().fetchPlayerStatistics(for: recordID)
            players = result.players
            excluded = result.excluded
            failed = false
        } catch {
            failed = !Task.isCancelled
        }
    }
}
