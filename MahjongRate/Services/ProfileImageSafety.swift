//
//  ProfileImageSafety.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import UIKit
import SensitiveContentAnalysis

/// 画像は端末内で確認する。分析の状態/結果は外部へ送信しない。
@MainActor
enum ProfileImageSafety {
    typealias Result = ProfileImageUploadPolicy.Result

    static var isAnalysisAvailable: Bool { SCSensitivityAnalyzer().analysisPolicy != .disabled }

    static func inspect(_ image: UIImage) async -> Result {
        let analyzer = SCSensitivityAnalyzer()
        let before = analyzer.analysisPolicy != .disabled
        guard before else { return .unavailable }
        guard !Task.isCancelled, let cgImage = image.cgImage else { return .failed }
        let result: Result
        do {
            let analysis = try await analyzer.analyzeImage(cgImage)
            result = analysis.isSensitive ? .sensitive : .permitted
        } catch {
            result = .failed
        }
        // 同じanalyzerと新しいインスタンスのポリシーを再確認。
        return ProfileImageUploadPolicy.resolve(
            beforeAvailable: before,
            afterAvailable: analyzer.analysisPolicy != .disabled && isAnalysisAvailable,
            cancelled: Task.isCancelled, analysis: result
        )
    }

    /// 新規選択・保存・最終JPEGの送信前は明確に安全と判定できた場合のみ許可。
    static func mayUpload(_ image: UIImage) async -> Bool {
        let before = isAnalysisAvailable
        guard before, !Task.isCancelled else { return false }
        let result = await inspect(image)
        return ProfileImageUploadPolicy.mayUpload(
            beforeAvailable: before, afterAvailable: isAnalysisAvailable,
            cancelled: Task.isCancelled, analysis: result
        )
    }

    /// 既存写真は無効設定により削除しない。検出結果・分析エラーでは表示しない。
    static func mayDisplay(_ image: UIImage) async -> Bool {
        let result = await inspect(image)
        return !Task.isCancelled && ProfileImageUploadPolicy.mayDisplay(result)
    }
}
