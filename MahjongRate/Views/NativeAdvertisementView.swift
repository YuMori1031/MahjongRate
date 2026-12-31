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
    let ad: NativeAd
    let isEligible: () -> Bool

    func makeUIView(context: Context) -> Card {
        Card(frame: .zero)
    }

    func updateUIView(_ view: Card, context: Context) {
        guard isEligible(), let presenter = AdPresentationCoordinator.presenter else {
            view.nativeAd = nil
            view.isHidden = true
            return
        }
        view.isHidden = false
        if view.nativeAd !== ad {
            ad.rootViewController = presenter
            view.render(ad)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Card, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return uiView.systemLayoutSizeFitting(CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                                              withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    }

    static func dismantleUIView(_ uiView: Card, coordinator: ()) {
        uiView.nativeAd = nil
        uiView.isHidden = true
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
        }

        required init?(coder: NSCoder) { nil }

        func render(_ ad: NativeAd) {
            nativeAd = nil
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
            media.mediaContent = ad.mediaContent
            nativeAd = ad
        }
    }
}
