# 雀レート 2.0.0 リリースゲート（追加費用なしの準備）

## 実機検証の段取り（未実施・その都度許可）
- 現行公開アプリ／TestFlightを上書きしない。分離したローカル作業コピーで、QA専用bundle ID・表示名を使用し、正式候補のsource/Info plist/署名設定を変更しない。
- QAビルドは本番・TESTのFirebase plistを除去し、FirebaseOptionsをdemo-mahjongrate-secureの合成構成に固定。Auth/Firestore/Storage/Functionsの全てを公式ローカルエミュレータへ向ける。起動時に接続先とdemo projectを確認し、違えば処理停止。外部へのfallback禁止。Google sample広告のみ。
- 端末がloopbackに接続できないため、隔離されたLANでMacの限定ローカルIPを明示指定する。公開インターフェイス・ポート転送・外部アクセス・本番VPNは使わない。必要なネットワーク設定やLocal Network許可は別途ユーザー承認。エミュレータ設定変更は隔離コピーのみ、終了後は元に戻す。既存署名profileがQA bundle IDをカバーしない場合は停止し、新profile発行は別途確認。実機操作は都度ユーザー許可を確認。
- 新規合成のメール認証済みユーザーと対局データのみ。既存アカウント/データは使用せず、広告同意・試験用バナー（クリックしない）、招待/承認/退出、得点同時保存、履歴、入力中のネットワーク断、画像・退会の主要画面を確認。実機にしかないKeyboard/ATT/UIも確認。終了後はQAアプリ・合成データ・エミュレータ・一時ネットワーク設定のみ除去。
- 実機QAはクラウド統合、App Review、正式配信の代替ではない。デバイスの操作・設定変更はここでは行わない。

## クラウド移行（未実施・追加費用保証不能）
- 正式2.0.0はCallableと新Rulesを前提。現在の1.0.0は広域query・直接writeに依存し、同じルールで機密性と完全な旧版互換を両立できない。広域許可を恒久的に残さない。新クライアント未配信のまま本番Rulesを厳格化すると既存版が動かなくなる。
- まず別承認のTESTで、一体でFunctions/必要索引/Storage cross-service権限/Firestore Rulesを検証。索引Ready、Callable認証、実サービスのIAM、両正常拒否操作を合成アカウントで確認。既存TESTデータは保持。課金・IAM追加・CLI認証は別承認。詳細は既存 FREE_ONLY_PLAN.md。
- 次に本番前バックアップ（ルール・索引・Functions設定・データと復元方法。実データexportの費用と権限確認）、旧データの欠落/重複招待コード/孤児の件数監査。実データ処理は別途承認。既存UID、記録ID、履歴を移行で変更しない。
- 配信前に対象Functions/索引を準備して互換切替を計画。審査時に新候補のサービスへ実接続できることを保証する必要がある。旧版互換を長期維持する設計は未成立のため、旧版利用終了・更新/メンテナンス案内（必要なら別バージョンで更新導線を用意）と厳格化時点を決定。新機能を動かすためだけに未承認アクセスを許可しない。旧1.0.0との互換切替とレビュー可否の条件を満たすまでは提出・本番公開を行わない。単純な旧wildcardルール復帰は重大な情報露出の再発なので通常のrollbackとしない。
- App Reviewは実際にアクセスできる合成レビュー専用の認証済みアカウント＋非個人の合成グループ／履歴、操作説明、メール送信不要のログイン手順（正規認証）を用意。無料のローカルdemoはAppleの審査端末から利用できない。

## Apple提出前（現時点で未提出）
- Version 2.0.0/build 2.0.0.1、同一bundle ID、iPhone/iOS17。既存広告型・共有データを維持。
- 最終Archiveの実plist、PrivacyInfo、SDK signature、署名とentitlementを検証する。Development署名は配信IPAではない。Distribution署名・AppleのValidate/Uploadは別途確認。
- App Store Connect既存ドラフト・2.0.0バージョン/ビルド番号、年齢質問への最新回答、Privacy labelsと現行SDK/広告/アカウント削除の整合、プライバシーポリシー/サポートURL、審査用情報とスクリーンショット、配信地域・公開方法を確認。未確認の記載を承認済み扱いしない。
- 実サービス・実機・App Reviewを通過するまで「公開準備完了」とは判定しない。今回クラウド変更・実機操作・費用・アップロード・提出なし。

## 2026-12-29 ローカル実機向けArchive検査結果
- Xcode Organizerに1.1.0(1.1.0.1) Release iPhoneOS27.2 arm64のiOS App Archiveを保存済み。既存Apple Development署名と既存profile（get-task-allow true）のみ、codesign --verify --deep --strict 合格。Apple Distribution署名はローカルにないので配信用署名済みIPAではない。新規証明書/profile・uploadなし。
- バンドルID dev.yumori.MahjongRate、iOS17.0、iPhone、Firebase SDK 12.19.3、実生成物Prod Firebase plistのみ・本番広告IDのみ・サンプル広告の完全ID/QA/demoマーカーなし。25個のPrivacyInfo manifest構文検査と11件のローカルvendor XCFramework厳格署名検査に合格。
- Organizer Generate Privacy ReportによるPDF生成を実施し、Archiveと同じフォルダに保存。広告SDKの概略位置、Device ID（tracking/linked）、広告/操作/診断、Firebase Auth User ID等を確認。広告同意拒否時の非個人化と実際の収集内容も考慮し、SDK PDFだけでApp Privacy labelを決めず、アプリのメール/名前/プロフィール画像/共有対局情報等の実際の収集と用途を照合する。
- ASC既存Safariセッションは認証期限切れでログイン画面。年齢回答/既存ドラフト/Privacy labels/Review情報・配信地域は今回未確認。ユーザーのログイン後に読み取り確認する。

## バージョン決定（2026-12-29）
大幅アップデートとして2.0.0/build 2.0.0.1に確定。ローカル作業ブランチをrelease/2.0.0へ移動（worktreeパスは既存名のまま）。過去1.1.0.1のビルド・試験証跡は当時の事実として維持。新しいAppIconと青紫LaunchBackgroundを同時梱包して再検証する。

2.0.0/build 2.0.0.1: Debug/Release実生成物のInfo.plist/Assets.carに#9D70E4単一色、透明LaunchPeacock 128/256/384と新AppIcon 1024を確認。既存開発署名のiPhone arm64 Archive成功、strict署名、Prodのみ、QA/sample広告なし、25 privacy manifests構文OK。実機/クラウド/ASC/アップロードは未実施。

## 2026-12-30 footer layout repair and final archive
- 実iOS27.2のスクリーンショット作成で、広告プライバシー設定帯が追加ボタン下部と重なったためRootViewの独立VStack行（44pt）に変更。ContentView/GameSessionListViewにスクロール下端104pt余白。実iOS27.2で記録追加・対局結果追加・対局追加・既存点数編集・統計・プライバシー設定再表示/拒否復帰を確認、iOS17.0でも記録一覧/対局結果一覧/対局詳細のボタン全体表示と第4戦入力遷移確認。広告条件・同意処理を変更せず。
- 新しい正式Debug/Releaseシミュレータビルド、既存Apple Development署名のiPhone arm64 Archive成功、strict署名、バージョン2.0.0.1・min17・iPhone、青紫icon/Launch、Prodのみ・QA/sampleマーカーなし検査済み。以前の2.0.0.1 archiveは修正前。最新はFooter-FinalのArchive。
- 専用QA sim2台・合成記録/Auth・4エミュレータ・専用コピー削除済み。公開用スクショはテスト広告なしの再撮影とASC確認が必要。実機、クラウド、ASC、GitHub、追加費用なし。

## 2026-12-30 初回ロゴ最低1秒表示
- Insterm同様のContinuousClockによる非ブロッキング最小表示時間。既存青紫LaunchBackgroundと128pt透過LaunchPeacockを使用。ログイン復元は並行、通常Root表示後のみ既存UMP/ATTフロー開始。完了後はbackground復帰/認証状態変化で再表示しない。
- 実StartupLogoModel単体4/4合格（最低1.041秒、完了後再待機なし、取消後期限保持、期限経過後即復帰）。iOS27.2 light1.0119秒/dark1.0498秒、iOS17 light1.0496秒/dark1.0583秒の実SDK隔離アプリ計測。全てroot表示→ad prepareを確認、27の同PID foreground復帰で再表示なし。両OSの実Google sample UMPは通常画面上に表示、darkでATT前置説明も確認。iOS17 dark signed-out LoginView復帰、合成ログイン時は記録一覧。Macロックにより今回は同意フォームの実タップ後のATT/バナー/全操作未再検証、既存同意14+設定9再合格。
- 正式2.0.0.1 Debug/Release・既存Development署名Archive成功、strict署名、Prodのみ、QAフラグなし、青紫アイコン/Launch資産同一。最新版はStartup-Final Archive。専用sim2台/公式エミュレータ4種/合成Auth/fixture/一時コピー後片付け済み。クラウド・実機・App Store Connect・upload・追加費用なし。

## 2026-12-30 アップデート案内
- 2.0.0以後に固定サイトJSONでの推奨/必須版判定を追加。初期JSON・公開/設定の手順は Tests/Deployment/APP_UPDATE_POLICY_2_0_0.md。公開済み1.0.0に後付け不可。サイトJSONは未公開、通信失敗時は通常画面。最低版の変更は実配信確認後のみ。Firebaseのアクセス制御や移行とは別。
- Swift 44/44、起動ロゴ4/4、同意/広告設定23/23再合格。実UIコンポーネントの隔離iOS17/27.2 fixtureを7画面目視（実Firebase/広告なし）。新規App自身のPrivacyInfo.xcprivacy CA92.1/35F9.1を梱包し計26 manifest文法正常。Development署名 Update-Final-013629 Archive成功、strict codesign合格、前回Startup-FinalとAssets.car完全一致、2.0.0.1/Prodのみ/QAマーカーなし。実クラウド・実機・ASC・配信・サイト公開は未実施。

最終の通信セッション修正後のDebug/Release Simulator両方成功。

## 2026-12-31 subscription review isolation integration (not deployed)
- Final strict Rules at repo root are for the **post-cutover** state ONLY. Do not run a generic Firebase deploy; the explicitly selected and reviewed temporary compatibility files under ReviewBridgeRules/ are for the pre-cutover period. Production project has not been changed by this integration.
- Ordinary root records require server-owned reviewQA=false before final cutover; existing missing fields must be migrated with reviewed metadata-only preconditions, count checks and backup. Review accounts require signed/live claim + server-owned marker, all review subscription ledgers use a separate namespace and Sandbox-only verification. Ordinary Production verification never grants Sandbox rights. Legacy 1.0.0 global reads still expose synthetic root metadata during the bridge; ensure only fictitious QA root content and no real names, emails, images, secrets, transaction identifiers or ordinary-user membership in these records. Never expose existing real data to QA. Ordinary legacy writes and new strict paid restrictions cannot safely coexist indefinitely. Disable/revoke review access before retiring isolated fixtures; never convert a review account to ordinary.
- Old 1.0.0 has no built-in update prompt and cannot receive one retroactively. Manual release, advance notice if feasible, documented maintenance/cutover and rollback are required. Never restore permissive legacy writes after public paid purchases; freeze writes and roll back only to compatible strict revision.
- PurchaseIntent.intents is observed without initiating a purchase. Supported products only, in-memory request expires after ten minutes, bound UID is invalidated on account change, authenticated user must explicitly choose the purchase after seeing price and intended account. No unbound transaction is granted. Apple official: https://developer.apple.com/help/app-store-connect/manage-subscriptions/manage-streamlined-purchasing/ and https://developer.apple.com/documentation/storekit/purchaseintent . No actual external StoreKit intent redemption exercised. Streamlined Purchasing remains ON; after compatible build approval, verify it can be saved OFF before manual public release. No outside-app offer code/promotions/win-back configuration until ownership-bounded flow tested.
- Before release: shared content deletion/anonymization, retention minimization for original transaction anti-replay ownership, privacy and terms accuracy, actual production key/settings and review Sandbox route, signed Distribution archive/Validate, final strict cutover and genuine App Review/TestFlight gates remain open. Never bulk-delete shared scores or histories. Production/test configuration, secrets and actual QA evidence are excluded from source integration.

## 2026-12-31 user-approved shared record and retention policy
- Preserve numeric shared history for remaining group members. On deletion, transfer group ownership where necessary and remove deleted member UID, profile, image and Auth. The author UID is removed from authored results and rounds; titles, dates, player names and numeric scores are not automatically changed. The user explicitly declined blanket title renaming to preserve the appearance of shared history. Titles and free-text names/descriptions may still identify a person; offer a specific support anonymization/deletion procedure instead of inferring authorship or destroying unrelated data. Apple shared user-generated content deletion remains a review gate.
- Subscription owner mappings and states are removed in the same transaction as profile removal after deletion lock; a separate scoped SHA256 replay tombstone stores no raw UID/token/transaction ID. It is pseudonymous security data, not necessarily anonymous personal data. Proposed minimum security retention is 30 days after later of retirement and last trusted expiry, not a statutory requirement; documented exceptional preservation (refund/dispute/legal requirement) must be handled separately. No new secret. Existing older deleted-account ledger needs a separate approved inventory/migration. Bounded safety failures (inconsistent mappings, excessive chain count) require individual verified support recovery rather than deletion of another account.
- Both tombstone and completed-lock clean-up helpers are local candidates, not scheduled in production or TEST. Actual bounded sweep/TTL deployment, costs/monitoring and legacy exceptions require separate explicit approval before policy claims finite automatic retention. Do not automatically delete pending/error/legacy locks without trustworthy completion; verify Auth absent and all related cleanup complete. Do not reuse deleted Firebase UIDs through Admin/import/custom-token workflows.
- Account deletion is not Apple subscription cancellation. Immediate account deletion remains available free; provide manage-subscriptions link. A purchased subscription cannot be transferred silently to a different Firebase UID. Apple account deletion: https://developer.apple.com/jp/help/app-review/guideline-reference/5-1-1-account-deletion/ ; personal data retention guidance: https://www.ppc.go.jp/all_faq_index/faq1-q5-2/ ; Firebase ID/refresh token lifetime: https://firebase.google.com/docs/auth/admin/manage-sessions?hl=ja .
- 2026-12-31 latest local integrated regression (actual demo Auth/Firestore/Storage, no live project): completed-account-lock17/17, replay-retention10/10, ordinary account-cleanup22/22, QA account-cleanup13/13, ingestion13/13, expiry/restore-race12/12. Tests assert ordinary and QA result titles are unchanged, author UID and profile/account data are removed, peer and legacy state and history are preserved. Final Functions TypeScript/lint passed with 0 warnings/errors. The local emulator was shut down normally. PurchaseIntent request policy 26/26 assertions; genuine external Apple intent is not yet tested. Prior genuine monthly/yearly Sandbox purchase/restore/expiry device evidence is separate from this local candidate.
- Explicit owner decision: when an account departs a shared group, do not alter title, description, date, rankings, scores, number of rounds, rules, arbitrary player name, or aggregate history. Only account membership, author UID, owner transfer, and administrative modification metadata may change. Existing last-member departure deletes an otherwise ownerless group and descendants; this is distinct from preserving data for remaining participants and was not changed by this work. User-generated identifying text remains a case-by-case support and review obligation.

## 2026-12-31 TEST-only limited deployment (not production)
- Approved TEST-only deployment: 13 existing target Functions updated; original scheduler remains PAUSED, no reviewer notification endpoint deployed in TEST, existing Sandbox purchase secret/version and endpoint unchanged. Firestore+Storage Rules active bytes match final strict candidate. One additive compound gameRecords index (memberIDs CONTAINS + reviewQA ASC) is READY; all older two composites and three field overrides preserved.
- Existing nine ordinary TEST root records had no scope field and no overlap with the two retained orphan review record markers. An atomic preconditioned metadata-only migration set reviewQA=false on exactly nine documents; no business fields, IDs, scores or marker contents were written. Original metadata, rollback receipts, config and exact prior Functions archives are retained privately, not in this source repository.
- Real TEST SDK: ordinary explicit scope query and approved membership succeed; old unfiltered query is denied under final strict; ordinary TEST Sandbox token issuer configured, malformed JWS does not grant rights, review claim cannot access ordinary or issue TEST purchase token. Paid entitlement in this QA is synthetic Admin fixture, not a genuine new Apple purchase. Prior genuine monthly/annual Sandbox evidence is separate.
- Real TEST SDK client 48 passed checks, read-only postcondition 13/13, plus an independently prepared two-account verification with exact canonical before/after of 23 synthetic documents (13/13). No automatic shared business-field changes, scores and timestamps exact, retiring author UID removed only, other/legacy authored docs untouched, remaining-owner transfer. Last-member direct leave and last-member account deletion remove complete descendant trees including pending requests. Both exact fixtures used newly generated synthetic accounts only, no email delivery or device operation. Initial combined comparison was indeterminate due transient assertion, not treated as pass; separate exact persisted comparison resolves the requested behavior.
- No actual PROD change; legacy 1.0.0 still requires the separately approved migration/bridge strategy. Cleanup helper code is present but actual automatic expiry sweep is not enabled; separate operations gate and approval. No new key, project, IAM, scheduler, purchase, or Apple notification configuration; possible service charges were explicitly accepted for TEST only. Current actual billing amount is not established.

## 2026-12-31 改訂方針：購読は広告の非表示のみ（従来の管理者課金方針より優先）
- メール認証済み利用者の記録作成・管理・編集等は購読有無ではなく、所属、管理者、記録作成者の役割に基づく。所属外の利用者、申請中利用者、一般参加者に管理者権限を追加しない。従来の共同対局履歴の保全、最後の承認済み参加者の退出時の削除、削除ロック、原子書込・同時編集ガードは維持する。
- 購読の特典は広告非表示のみ。購読中・権利判定未確定・購入確認中・未ログインの場合は新しい広告のロードと表示を禁止。無料確定時もUMPの広告リクエスト許可・ATT・foreground・安全な画面条件を満たす。無料機能を広告同意や広告ロード成功に依存させない。
- バナー、ネイティブ、自然な操作終了時のインタースティシャル、長い背景復帰時のアプリ起動時広告を対象とする。報酬型広告は実際の報酬がないため対象外。広告のロード失敗や未設定は本体動作に影響させず、広告のために起動・保存・認証・購読・退出・通報を待たせない。
- DebugではGoogle公式サンプル広告IDのみ、本番用新規ユニットは正式な登録と設定が完了するまで表示しない。4+年齢レーティングに合わせ広告コンテンツ上限G、AdChoicesと不適切広告の問い合わせ導線を備える。実機・同意拒否・無料／有料切替、ネットワーク断、画面遷移・広告重複、頻度上限と安全な閉じ方は改めて検証する。
- 本番の審査専用ReviewBridgeと最終strict Rules/Functionsには現行との差分がある。無料owner対応のTEST検証を完了してから、別承認・バックアップ・限定配備・旧版互換確認を行う。現行公開1.0.0や実データを変更せず、旧版との橋渡しの期間は一般ユーザーへの新しい有料・無料機能の開放をしない。最終strict/ordinaryへの移行は別工程。レビューへの提出は新しい広告ID・公開規約/Privacy・App Store商品/レビュー文言・Archiveと実機検証の整合が取れた後。既存購入検証・審査Sandbox隔離・取引保全の処理は残す。
- 過去の記録は当時の方針と試験結果である。旧方針の「有料管理者」記述は今回の改訂以降のリリースには適用しない。

## 2026-12-31 15:13 JST 改訂：無料体験なし
- 月額500円・年額5,000円の自動更新購読（広告非表示）の価格、商品ID、グループ、既存の取引検証・復元・更新・失効処理は変更しない。無料体験の新設を取りやめ、両商品の未提出紹介オファー削除、公開する販売条件・アプリ説明も試用なしに整合する。旧試験・Sandbox取引の有効期限や履歴を改変しない。
- 固定の7日間試用の案内をなくし、実StoreKitから取得された実際の料金・期間とApple確認画面を案内する。Apple側設定の伝播中や過去の有効なオファーで実StoreKitが試用条件を返す場合は、誤案内を避けるため実条件のみを表示する。審査提出前に月額/年額とも紹介オファーなしを確認する。
