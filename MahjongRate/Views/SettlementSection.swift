import SwiftUI

/// 新規作成と編集で同じ精算条件を使用する。
struct SettlementSection: View {
    @Binding var rule: SettlementRule?
    let base: Int
    let players: Int

    var body: some View {
        Section("精算ルール") {
            Toggle("戦ごとに精算", isOn: Binding(
                get: { rule != nil },
                set: { rule = $0 ? SettlementRule(returnPoints: base) : nil }
            ))
            if let binding = Binding($rule) {
                RuleFields(rule: binding, base: base, players: players)
            } else {
                Text("従来方式 · 参加した全戦の合計を千点単位に丸めて精算します。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct RuleFields: View {
    @Binding var rule: SettlementRule
    let base: Int
    let players: Int

    private var presets: [[Int]] {
        rule.seats == 3 ? [[0,0,0], [10,0,-10], [20,0,-20], [30,0,-30]] :
            [[0,0,0,0], [10,5,-5,-10], [20,10,-10,-20], [30,10,-10,-30], [30,20,-20,-30]]
    }

    var body: some View {
        Picker("麻雀形式", selection: Binding(get: { rule.seats }, set: {
            rule.uma = Array(repeating: 0, count: $0)
        })) {
            Text("四麻").tag(4)
            Text("三麻").tag(3)
        }
        Stepper("返し点  \(rule.returnPoints)点", value: $rule.returnPoints, in: base...max(base, 50000), step: 1000)
            .onChange(of: base) { _, value in rule.returnPoints = value }
        LabeledContent("オカ", value: rule.oka(base: base).formatted())
        Menu {
            ForEach(presets, id: \.self) { values in
                let label = SettlementRule(returnPoints: base, uma: values).description
                let name = values.count == 4 && values[0] != 0 ? "\(values[1])-\(values[0])  " : ""
                Button(name + label) { rule.uma = values }
            }
        } label: {
            LabeledContent("ウマ", value: rule.description)
        }
        DisclosureGroup("ウマを個別に設定") {
            ForEach(Array(rule.uma.enumerated()), id: \.offset) { index, value in
                // 四麻から三麻に切り替えた直後は、旧4位の操作を無視する。
                Stepper("\(index + 1)位  \(value)", value: Binding(
                    get: { rule.uma.indices.contains(index) ? rule.uma[index] : value },
                    set: { if rule.uma.indices.contains(index) { rule.uma[index] = $0 } }
                ), in: -100...100)
            }
        }
        if !rule.isValid {
            Text("ウマの合計を0にしてください。").foregroundStyle(.red)
        }
        if players < rule.seats {
            Text("プレイヤーを\(rule.seats)人以上選択してください。").foregroundStyle(.secondary)
        }
        Text("休みを除く各戦の得点を百点単位のまま精算します。同点は順位点を均等に分け、同点首位はオカも分けます。")
            .font(.caption).foregroundStyle(.secondary)
    }
}
