//
//  NativeAdvertisementView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI
import GoogleMobileAds
import UIKit

/// ネイティブ広告専用カード。通常の記録行と見分けられるよう広告表示を固定し、
/// SDKのAdChoicesと登録済みアセットのみからクリック・インプレッションを扱う。
struct NativeAdvertisementView: UIViewRepresentable {
    @EnvironmentObject private var additionalAds: AdPresentationCoordinator
    let ad: NativeAd
    let isEligible: () -> Bool

    func makeUIView(context: Context) -> Card {
        Card(frame: .zero)
    }

    func updateUIView(_ view: Card, context: Context) {
        // View value captureは更新のたび差し替え、Coordinatorを弱く参照して
        // SDK登録の直前にも本物の現在の認可・アセット一致を確かめる。
        let coordinator = additionalAds
        view.prepare(ad, eligible: { [weak coordinator] in
            isEligible() && coordinator?.canRenderNative(ad) == true
        }, onRetired: { [weak coordinator] retired in
            // SwiftUIのupdateUIView/layout実行中に公開stateを直接変更しない。
            Task { @MainActor in coordinator?.discardRenderedNative(retired) }
        })
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Card, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return uiView.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                              withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    }

    static func dismantleUIView(_ uiView: Card, coordinator: ()) {
        uiView.removeAdvertisement()
    }

    final class Card: NativeAdView {
        private let stack = UIStackView()
        private let headline = UILabel()
        private let advertiser = UILabel()
        private let body = UILabel()
        private let callToAction = UILabel()
        private let icon = UIImageView()
        private let media = MediaView()
        private let choices = AdChoicesView()
        private let price = UILabel()
        private let store = UILabel()
        private let rating = UILabel()
        private var pendingAd: NativeAd?
        private weak var retiredAd: NativeAd?
        private var stillEligible: () -> Bool = { false }
        private var onRetired: ((NativeAd) -> Void)?
        private var wasInWindow = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            let attribution = UILabel()
            attribution.text = "広告"
            attribution.font = .preferredFont(forTextStyle: .caption1)
            attribution.textColor = .secondaryLabel
            attribution.accessibilityLabel = "広告"
            let top = UIStackView(arrangedSubviews: [attribution, UIView(), choices])
            top.axis = .horizontal
            top.alignment = .center
            choices.widthAnchor.constraint(equalToConstant: 24).isActive = true
            choices.heightAnchor.constraint(equalToConstant: 24).isActive = true
            let titleAndIcon = UIStackView(arrangedSubviews: [icon, headline])
            titleAndIcon.axis = .horizontal
            titleAndIcon.spacing = 10
            titleAndIcon.alignment = .center
            icon.widthAnchor.constraint(equalToConstant: 44).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 44).isActive = true
            icon.contentMode = .scaleAspectFit
            headline.font = .preferredFont(forTextStyle: .headline)
            [headline, advertiser, body, callToAction, price, store, rating].forEach {
                $0.numberOfLines = 0
                $0.adjustsFontForContentSizeCategory = true
                $0.isUserInteractionEnabled = false
            }
            [advertiser, body, price, store, rating].forEach { $0.font = .preferredFont(forTextStyle: .subheadline) }
            callToAction.font = .preferredFont(forTextStyle: .headline)
            callToAction.textColor = .systemBlue
            callToAction.textAlignment = .center
            media.heightAnchor.constraint(equalToConstant: 160).isActive = true
            stack.axis = .vertical
            stack.spacing = 8
            [top, titleAndIcon, advertiser, body, media, price, store, rating, callToAction].forEach { stack.addArrangedSubview($0) }
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
            ])
            headlineView = headline
            advertiserView = advertiser
            bodyView = body
            mediaView = media
            callToActionView = callToAction
            iconView = icon
            priceView = price
            storeView = store
            starRatingView = rating
            adChoicesView = choices
            // まだ広告をSDKに登録できていないレイアウト中は表示・クリックしない。
            stack.alpha = 0
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        func prepare(_ ad: NativeAd, eligible: @escaping () -> Bool,
                     onRetired: @escaping (NativeAd) -> Void) {
            stillEligible = eligible
            self.onRetired = onRetired
            guard stillEligible(), retiredAd !== ad else {
                clearAdvertisement()
                stillEligible = { false }
                self.onRetired = nil
                isHidden = true
                return
            }
            isHidden = false
            if nativeAd === ad { setNeedsLayout(); return }
            if pendingAd !== ad {
                clearAdvertisement()
                isHidden = false
                pendingAd = ad
                populateAssets(ad)
                invalidateIntrinsicContentSize()
            }
            setNeedsLayout()
        }

        private func populateAssets(_ ad: NativeAd) {
            func set(_ label: UILabel, _ value: String?) {
                label.text = value
                label.isHidden = value?.isEmpty != false
            }
            set(headline, ad.headline)
            set(advertiser, ad.advertiser)
            set(body, ad.body)
            set(callToAction, ad.callToAction)
            set(price, ad.price)
            set(store, ad.store)
            set(rating, ad.starRating.map { "評価: \($0)/5" })
            icon.image = ad.icon?.image
            icon.isHidden = icon.image == nil
            // メディアは実サイズの確定後に接続する。見出し等は高さ計算のみ。
            media.mediaContent = nil
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard stillEligible() else {
                if pendingAd != nil || nativeAd != nil {
                    clearAdvertisement()
                    stillEligible = { false }
                    onRetired = nil
                }
                return
            }
            let mediaFrame = media.convert(media.bounds, to: self)
            let qualifies = AdPlacementPolicy.canAttachNative(
                inWindow: window != nil, eligible: stillEligible(), cardWidth: Double(bounds.width),
                cardHeight: Double(bounds.height), mediaWidth: Double(media.bounds.width),
                mediaHeight: Double(media.bounds.height), mediaFitsCard: bounds.insetBy(dx: -0.5, dy: -0.5).contains(mediaFrame))
            if nativeAd != nil {
                if !qualifies {
                    clearAdvertisement()
                    stillEligible = { false }
                    onRetired = nil
                }
                return
            }
            guard qualifies, let ad = pendingAd, let presenter = AdPresentationCoordinator.presenter,
                  stillEligible(), retiredAd !== ad else { return }
            pendingAd = nil
            ad.rootViewController = presenter
            media.mediaContent = ad.mediaContent
            stack.alpha = 1
            nativeAd = ad
            isUserInteractionEnabled = true
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                wasInWindow = true
                setNeedsLayout()
            } else if wasInWindow {
                removeAdvertisement()
            }
        }

        /// SDKへの登録解除、表示素材/クリック/保留の消去を必ずまとめて行う。
        private func clearAdvertisement() {
            let registered = nativeAd
            nativeAd = nil
            pendingAd = nil
            media.mediaContent = nil
            icon.image = nil
            [headline, advertiser, body, callToAction, price, store, rating].forEach { $0.text = nil }
            stack.alpha = 0
            isUserInteractionEnabled = false
            if let registered {
                retiredAd = registered
                onRetired?(registered)
            }
        }

        func removeAdvertisement() {
            clearAdvertisement()
            stillEligible = { false }
            onRetired = nil
            isHidden = true
        }
    }
}
