//
//  StartupLogoModel.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Combine

/// アプリの初回起動だけ、ロゴの最小表示時間を管理する。
/// バックグラウンド復帰やログイン状態の変化では再表示しない。
@MainActor
final class StartupLogoModel: ObservableObject {
    @Published private(set) var minimumTimeElapsed = false
    private let minimumDuration: Duration
    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?

    init(minimumDuration: Duration = .seconds(1)) {
        self.minimumDuration = minimumDuration
    }

    func waitForMinimumDuration() async {
        guard !minimumTimeElapsed, !Task.isCancelled else { return }
        // sceneの状態が途中で変わっても初回の期限を保持する。
        let end = deadline ?? clock.now.advanced(by: minimumDuration)
        deadline = end
        if clock.now < end {
            do {
                try await clock.sleep(until: end)
            } catch {
                return
            }
        }
        guard !Task.isCancelled else { return }
        minimumTimeElapsed = true
    }
}
