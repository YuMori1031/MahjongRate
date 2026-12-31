//
//  AdMobBannerView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI
import GoogleMobileAds

/// 記録一覧の下部に配置するアンカー型アダプティブバナー。
/// 取得失敗・未取得時は高さ0。ネイティブ広告とは同時に表示しない。
struct AdMobBannerView: View {
    @EnvironmentObject private var admob: AdmobController
    @State private var width: CGFloat = 0
    @State private var loaded = false
    let isEligible: () -> Bool

    var body: some View {
        let size = width >= 320 ? currentOrientationAnchoredAdaptiveBanner(width: floor(width)) : AdSizeInvalid
        Group {
            if admob.canLoadBanner, isEligible(), isAdSizeValid(size: size),
               let unit = AdConfiguration.current?.bannerID {
                BannerRepresentable(size: size, unit: unit, loaded: $loaded, isEligible: isEligible)
                    .id("\(unit)-\(Int(width))-\(admob.bannerRevision)")
                    .frame(width: cgSize(for: size).width, height: loaded ? cgSize(for: size).height : 0)
                    .clipped()
                    .allowsHitTesting(loaded)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { newWidth in
            if floor(width) != floor(newWidth) { loaded = false; width = newWidth }
        }
        .onChange(of: admob.bannerRevision) { _, _ in loaded = false }
    }
}

private struct BannerRepresentable: UIViewRepresentable {
    @EnvironmentObject private var admob: AdmobController
    @EnvironmentObject private var additionalAds: AdPresentationCoordinator
    let size: AdSize
    let unit: String
    @Binding var loaded: Bool
    let isEligible: () -> Bool

    func makeUIView(context: Context) -> BannerView {
        let view = BannerView(adSize: size)
        view.adUnitID = unit
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: BannerView, context: Context) {
        context.coordinator.eligible = { admob.canLoadBanner && isEligible() }
        context.coordinator.loaded = { value in
            // UIView更新処理の中から状態を書き換えない。
            Task { @MainActor in loaded = value && admob.canLoadBanner && isEligible() }
        }
        guard admob.canLoadBanner, isEligible(), let presenter = AdPresentationCoordinator.presenter else {
            view.isHidden = true
            return
        }
        view.isHidden = false
        view.rootViewController = presenter
        if !context.coordinator.didRequest && additionalAds.reserveBannerRequest() {
            context.coordinator.didRequest = true
            view.load(AdRequests.make(personalized: admob.allowPersonalizedAds))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleUIView(_ uiView: BannerView, coordinator: Coordinator) {
        coordinator.eligible = { false }
        coordinator.loaded = { _ in }
        uiView.delegate = nil
        uiView.rootViewController = nil
        uiView.isHidden = true
    }

    final class Coordinator: NSObject, BannerViewDelegate {
        var didRequest = false
        var eligible: () -> Bool = { false }
        var loaded: (Bool) -> Void = { _ in }
        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            bannerView.isHidden = !eligible()
            loaded(eligible())
        }
        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            loaded(false)
        }
    }
}
