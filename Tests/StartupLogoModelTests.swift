//
//  StartupLogoModelTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// ローカルのSwift実行のみ。Firebaseや実機は使用しない。
import Foundation

@main
struct StartupLogoModelTests {
    @MainActor
    static func main() async throws {
        let clock = ContinuousClock()
        let ordinary = StartupLogoModel()
        let start = clock.now
        await ordinary.waitForMinimumDuration()
        let elapsed = start.duration(to: clock.now)
        precondition(ordinary.minimumTimeElapsed && elapsed >= .seconds(1))
        print("PASS minimum: \(elapsed)")
        let again = clock.now
        await ordinary.waitForMinimumDuration()
        precondition(again.duration(to: clock.now) < .milliseconds(100))
        print("PASS completed timer does not reappear on resume")

        let interrupted = StartupLogoModel()
        let first = clock.now
        let task = Task { await interrupted.waitForMinimumDuration() }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        await task.value
        precondition(!interrupted.minimumTimeElapsed)
        try await Task.sleep(for: .milliseconds(150))
        await interrupted.waitForMinimumDuration()
        let resumed = first.duration(to: clock.now)
        precondition(interrupted.minimumTimeElapsed && resumed >= .seconds(1))
        precondition(resumed < .milliseconds(1250))
        print("PASS cancellation preserves deadline: \(resumed)")

        let afterDeadline = StartupLogoModel(minimumDuration: .milliseconds(150))
        let other = Task { await afterDeadline.waitForMinimumDuration() }
        try await Task.sleep(for: .milliseconds(30))
        other.cancel()
        await other.value
        try await Task.sleep(for: .milliseconds(180))
        let resume = clock.now
        await afterDeadline.waitForMinimumDuration()
        precondition(afterDeadline.minimumTimeElapsed && resume.duration(to:clock.now) < .milliseconds(100))
        print("PASS elapsed deadline does not add another delay")
    }
}
