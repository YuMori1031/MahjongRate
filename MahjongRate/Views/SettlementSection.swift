import SwiftUI

/// 新規作成と編集で同じ精算条件を使用する。
struct SettlementSection: View {
    @Binding var draft: SettlementDraft
    let base: Int
    let players: Int

    var body: some View {
        Section("精算ルール") {
            RuleFields(rule: $draft.values, base: base)
            if draft.savedRule(base: base) != nil {
                if players < draft.values.seats {
                    Text("プレイヤーを\(draft.values.seats)人以上選択してください。")
                        .foregroundStyle(.secondary)
                }
                Text("各戦の収支を合計します。同点の場合はウマを、同点首位の場合はオカも均等に分けます。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("ウマ・オカを解除して従来方式に戻す") {
                    draft = SettlementDraft(base: base)
                }
            } else {
                Text("ウマ・オカなし。参加した全戦の合計を千点単位に丸めます。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct RuleFields: View {
    @Binding var rule: SettlementRule
    let base: Int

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
        if (0...GameResult.maximumBasePoints).contains(base) {
            let upper = max(base, 50000)
            if (base...upper).contains(rule.returnPoints) {
                Stepper("返し点  \(rule.returnPoints)点", value: $rule.returnPoints, in: base...upper, step: 1000)
            } else {
                Text("保存済みの返し点を確認してください。").foregroundStyle(.orange)
                Button("返し点を持ち点に戻す") { rule.returnPoints = base }
            }
            if rule.isValid { LabeledContent("オカ", value: rule.oka(base: base).formatted()) }
        } else {
            Text("持ち点を選び直してください。").foregroundStyle(.orange)
        }
        Color.clear.frame(height: 0)
            .onChange(of: base) { _, value in
                if (0...GameResult.maximumBasePoints).contains(value) { rule.returnPoints = value }
            }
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
    }
}
