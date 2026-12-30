# 1.1.0 広告同意の検証

## ローカル自動テスト
`sh Tests/run-ad-consent-tests.sh` は実際の AdConsentFlow を合成UMP/ATTクライアントで確認します。外部通信・広告リクエスト・Firebaseアクセスはありません。

## iOS シミュレーター
Debug構成はGoogleサンプル広告ID/既存Firebase TESTを使用。Releaseの広告ID・本番Firebase設定には触れません。
初回同意を再現する必要がある時のみ、Debugの起動引数に `-UMPResetConsent` を指定します。規制地域を強制する必要がある場合は `-UMPForceEEA` を指定します（シミュレーターはUMPテスト端末扱い）。
Googleサンプル広告IDでは開発者のプライバシーメッセージを再現できないことがあります。

確認項目:
- 初回の同意が未取得時は広告初期化/表示なし。フォーム通信の失敗でアプリの操作は妨げられない。
- UMPが広告リクエストを許可した時のみSDKを一度初期化する。
- ATT拒否時は非パーソナライズ指定。UMPの地域別同意は引き続きSDKが適用する。
- 同意更新失敗時はUMPが返す既存の有効な状態に従う。
- UMPが必要とする時は広告プライバシー設定入口が表示され、変更後に広告を再評価する。
- Firebaseのテストアカウントでログイン後、テスト広告表示を確認する。本番アカウントは使用しない。
- iOS 17実機を含む配信前の確認は別途行う。

公式資料: https://developers.google.com/admob/ios/privacy

## 2026-12-29 検証結果
- 合成クライアントによる自動テスト14件成功。
- Debugシミュレーター向けビルド成功。生成済みInfo.plistでサンプル広告ID、1.1.0/1.1.0.1、最低iOS17、iPhoneのみを確認。
- iPhone 17 / iOS 27.2の専用シミュレーターでEEA強制テスト: Publisher Test Ads同意フォームが表示されたことを確認。非同意を選択、ATT拒否、ログイン画面に復帰。プライバシー設定入口が有効になり、再度フォームを表示・非同意選択して戻れることも確認した。
- 安全に使用できるFirebase TESTの合成ログイン情報が確認できなかったため、ログイン後の実バナー表示と本番アプリIDの同意フォームは未検証。実端末や本番データは操作していない。
- Release arm64 iOS Simulator向けビルドも成功。生成済みInfo.plistで1.1.0/1.1.0.1・最低iOS17・iPhoneのみ・既存のRelease広告設定を確認。バイナリにDEBUG専用同意リセット・EEA強制引数が含まれないことを確認。Releaseアプリは起動していない。

## 1.1.0 回帰検証（ローカルのみ）
- iPhone 15 Pro / iOS 17.0 の専用シミュレーターと Firebase Local Emulator Suite（CLI 16.0.1、Auth/Firestore）を利用。実TEST/PRODプロジェクト・本番ルール・デプロイなし。
- `RegressionQAView.swift` は隔離アプリにコピーする検証ハーネスであり、正式アプリに組み込まない。実サービス・ViewModel・画面メソッドの検証用bridgeは一時コピーだけに追加する。認証済み合成A/B/Cユーザー・合成データのみ、Firestore設定はループバック限定で、保護された実アプリ設定は一切コピーしない。
- 回帰35件合格：作成/編集/読込、月別履歴、障害/旧形式データ、旧精算・ウマオカ・同点・不完全局除外、統計、招待重複防止、承認、別ユーザー更新、最新参加者の維持、管理者退会と同時承認、最終退会の関連申請削除、他記録保全、認証エラー分類。修正前は古い画面からの退会で直近承認メンバー消失・孤立申請を再現。修正前の同じ版でアプリ再起動後のAuth/保存レコード復元も確認済み。
- 同時退会/承認の共有記録更新は最新状態をトランザクションで再確認する。単独参加の場合の親・多数サブコレクション全件削除は従来の段階的処理であり、全ツリーの完全原子性や途中の新規承認との競合を保証するものではない。実データや実ルールの変更が必要な大規模な見直しは別途検討する。

## リリースゲート: Firebase Functions
- 変更した `deleteUserDataAndAuth` は親記録全削除時に pendingMembers も削除し、他記録に残る退会者本人の申請を削除する。既存の共有記録・他者申請は残す。実callableハンドラーをローカルAuth/Firestore Emulatorで検証し13件成功。索引取得失敗の模擬テストでは削除を一切開始しないことを確認。TypeScriptコンパイル、変更ファイルESLint成功。
- 実サーバーに Functions を配備する前に、Firestoreの **pendingMembers / memberID / collection group scope / ascending（単一フィールド）索引** を管理者が確認し、未作成なら承認後に作成して READY になるまで待つ。検索は破壊的処理の前に行う。公式参考: https://firebase.google.com/docs/firestore/query-data/index-overview
- 公式エミュレータでは本番索引の有無や既存アクセスルールとの完全同等性は保証できない。既存の本番索引/ルールは未参照・未変更。Cloud Functionsの配備、Storageのプロファイル画像削除、実本番認証/データの検証は行っていない。
- 再検証: Firebase Auth/Firestore をデモプロジェクト（`demo-` 接頭辞）かつ `127.0.0.1` のみで起動し、Functionsの依存導入・`npm run build` 後、`GCLOUD_PROJECT=demo-mahjongrate-regression FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:19099 FIRESTORE_EMULATOR_HOST=127.0.0.1:18080 node tests/account-cleanup-regression.cjs` を FirebaseFunctions ディレクトリで実行する。テスト自体もローカル以外の接続先を拒否する。

## 既存局スコアの異常時保全
- 修正前にiOS17・実ScoreSheetViewで再現：保存済み実点[35,000,30,000,20,000,15,000]の局を空キャッシュ・通信切断で開くと、0点初期値のまま保存可能となり、再接続で全員0点に上書きされた。
- 修正：既存局はサーバーのスコアを全件変換できた場合だけ入力/保存可能。通信・デコードエラー時は再試行でき、直接saveを呼んでも未読込なら書き込まない。新規局は0点の初期値から入力可能。旧形式で欠けた任意のupdatedAtのみ読み取り時に補い、必須得点が不正なら変換エラーのまま扱う。通常取得・購読・統計・スコア編集で同一のデコーダを利用。
- `ScoreSheetQAHost.swift` と `ScoreSheetQAHook.swift.txt` は実際の画面の隔離検証ハーネス。正式製品コードに組み込まない。隔離アプリのみ、-ScoreSheetQA 起動引数で ScoreSheetQAHost を表示し、ScoreSheetViewの `.navigationTitle(round == nil ? …)` の直前にテスト用hookを挿入する。前提はローカル専用の認証済み regression-a@example.invalid 合成ユーザーがログイン済み、記録ID score-guard-record / resultID score-session、旧精算 rate=50/basePoints=25000、参加者ID score-p1...score-p4。roundID score-existing と score-bad の各4スコアを350,300,200,150（百点単位）で用意し、各2人目のupdatedAtを欠落、score-badの1人目のpointsを非数値文字列にする。新規roundNumber=3は存在しない状態で開始する。
- スコア保存は従来の複数書き込みのままで、局・全員分を完全に原子的に書き込む方式への変更は別課題。保存後のクラウド書き込み監視や、他端末との同時スコア編集の全面的な競合解決は未検証。
- 最終スコアQA 10件合格（iOS17）：オフラインUI/直接保存拒否、生サーバー値保持、旧updatedAt欠落をfetchScores/subscribeScoresで全4件取得、再読込と正常編集保存、変換失敗時の保存禁止、破損値保全、通常取得の必須値異常検出、新規局作成。最終版も再起動後の認証復元・保存済み対局再読込に成功。
- 画面ハーネスはScoreSheetViewの実状態・保存処理を実行したが、キーボードの実操作（IMEや実端末タップ）については今回の自動試験の対象外。

## 1.1.0 権限・同時更新候補（配備禁止のローカル検証）

2026-12-29 の本番/TEST Rules の読み取り確認で、認証済み利用者に全 Firestore 文書の read/write が許可されていた。実データへの検証やクラウド設定変更は行っていない。候補は `firestore.rules`、`storage.rules`、Functions の記録・参加・アカウント処理、Swift の保存/取得変更を一体として扱う。

### 互換性の制約
公開済み `v1.0.0` のコードは、(1) gameRecords の inviteCode 全体検索で新規コードを生成・参加、(2) members 全件（メール含む）取得/購読、(3) 直接の参加・承認・退会/親削除、(4) 個別点数書き込み（局更新revisionなし）、(5) scores collection group検索、を利用している。
これらを旧版のまま全て動かす権限ルールは、記録・個人情報の機密性および完全な同時編集保護と両立しない。Firestore Rules は結果を後からフィルタする機能ではない。旧版へ全件読み取り権限を例外的に残す回避策は採用しない。

候補1.1.0で:
- 新規作成・招待申請・申請者/所属メンバーの表示名と本人画像URLの取得はCallableで行う。旧記録・既存招待コードはそのまま参照し、メールは本人のみ。新コードの予約と記録作成を同じtransactionで行う。重複する旧招待コードは誤申請を防ぐため拒否する。
- 承認/却下/強制退出/本人退出、アカウント削除は検証済Callable・削除ロックで管理する。クライアントからの権限昇格やロック改変を拒否。画像削除は認証UIDから本人パスのみを決定する。
- 局/得点保存はサーバー確定まで画面を閉じず、親revisionと既存の生データを比較して衝突を拒否し、既存ID・旧形式の任意updatedAt欠落を保持する。
- 以前の画像配信URLはFirebase Storageのbearer token付きURLであり、URL保有者の閲覧をRulesで取り消せない。候補のCallableは所属確認後に本人UIDのバケット内パスのURLのみ返す。直接Storage SDKの読み取り/書き込みは認証済み本人画像に限定する。削除ロックをStorage RulesからFirestoreで参照するため、クラウド配備前に公式のcross-service Rules用サービスエージェント権限・対象データベースを要確認（勝手に権限追加しない）。
- 旧データの移行・再採番・一括書き換えは不要だが、既存の破損/欠落データや重複招待コードは今回のルールで安全側に拒否される場合がある。事前に件数を匿名集計する移行監査が必要な場合、別途明示承認を得る。

### テスト（合成デモプロジェクト、ループバックのみ）

旧RegressionQAViewは権限強化前の直接Firestore操作を使う歴史的検証ハーネスであり、厳格Rules下の候補とは非互換。候補の操作ルートに合わせたRules/Callable試験およびScoreAtomicQAViewで主要な変更経路を検証した。旧ハーネスが今回も全件合格したという意味ではない。
- Firestore/Storage Rules: `Tests/firestore-rules-regression.cjs`（`@firebase/rules-unit-testing` と `firebase` を隔離した一時 npm 環境にインストール）。本番の認証情報は使わない。
- Functions: `FirebaseFunctions/tests/record-access-regression.cjs`、`account-cleanup-regression.cjs`、`membership-race-regression.cjs`。Admin SDKはローカル emulators のみ。`callable-wire-regression.cjs` は実Firebase SDKから認証トークン付きHTTP callable経由で同様の操作を試す。
- テストの demo project = `demo-mahjongrate-secure`; Firestore `127.0.0.1:18080`、Auth `127.0.0.1:19099`、Storage `127.0.0.1:19199`。公式Firebase CLIのAuth/Firestore/Storage/Functions emulatorを明示的に起動する（例: `firebase emulators:start --project demo-mahjongrate-secure --only auth,firestore,storage,functions`）。候補firebase.jsonのポートはループバック固定。Rules試験は専用のローカル環境のみにルールをロードする。試験終了後はエミュレータ停止・合成データ破棄。
- 通常操作の整合: server ACK/同時編集保護は候補クライアント＋候補Rulesの同時導入が必要。Rulesだけでは任意の子文書数の完全性、親のみ削除による孤児、改造された参加済みクライアントによる不正なラウンド番号等を全て保証できない。通常候補アプリではtransactionで保護する。将来の強化にサーバー側score/result/round操作を検討し、既存レコードの整合テストは継続する。

### 本番展開はまだしない
1. ローカル合格後、別承認のもと TEST のRules/Functionsを一体で検証（本番の個人情報・対局データは使わない）。Firebaseの本番 collection group pendingMembers/memberID ASC index が READY であること、FunctionsとStorageのIAM、cross-service Storage Rulesの前提を確認する。
2. 旧版と候補版の混在期間を前提にする。候補版を先に配信できる状態にし、旧版の一部機能停止を説明した計画的な利用者更新・切り替えを行う。セキュリティ問題を放置して全件アクセスを維持し続けることも、アプリ更新なしに全ての本番Rulesを突然強化して既存ユーザーを止めることも避ける。具体的な順序・切替時刻・通知はユーザー承認を得る。
3. 適用前のRules/Functions・既存データのバックアップ方針と復旧手順を準備し、対象プロジェクトを明示的に照合する。問題発生時は安全な限定Rulesと候補版の修正を優先する。以前の全件read/writeを無条件に戻すrollbackは機密性を損なうため、標準の復旧手順にしない。旧データ保全を優先し、無承認のデータ削除/変換禁止。
4. 実デプロイは担当者の明示承認、手順と対象の再確認を必要とする。このブランチ作成・検証では PROD/TEST の変更、GitHub push/main変更、App Store Connect操作を一切実施していない。

### 最新ローカル確認結果
- Rules 52、Record Access 19、Account/Membership 22、HTTP Callable 12、実iOS17 score regression 20、広告同意 14。合計139チェック。すべて合格。過去の73件をこの件数に重複加算しない。
- iOS17の厳格Rules下で実Swiftアプリの標準Authログインから入力・書込みサービスを実行し、旧updatedAt欠落、競合、オフライン、同時新規・重複保存、20戦上限、削除後の復活拒否、Rulesによる原子バッチ拒否を確認。画面の全タップを自動操作した試験とは区別する。
- 未確認：旧公開版の互換切替を実配信で実施すること、実クラウドIAM/索引Ready、既存データ全件の完全性、全UI/実機、全参加者の意図的な不正操作によるグループ内データ破壊の防止。既知範囲の安全性と全機能の無欠陥は同義ではない。

## 無料限定クラウド配備見送り・追加検証
検証用Firebaseへ配備した場合の追加料金を保証できないため、TESTクラウドを配備せず、公式Local Emulator Suiteの4サービスのみで最終候補を再テストした。詳細は `Tests/Deployment/mahjongrate-test-before/FREE_ONLY_PLAN.md`。実行リソース上限設定の再検証、実HTTPのアカウント削除追加2件、実iOS17本体の記録/招待/画像/退出統合22件が合格。重複する再試験を数えず計163チェック。旧本番ルールの不備はクラウド未変更のため未解消。

## 集計・対局/プレイヤー保存・異常数値の追加修正（無料ローカル候補）
- 旧形式でも局の期待参加者IDと得点IDを照合し、不足・重複・異常値を表示/集計から除外する。休みは明示的な記録を持つ場合に有効。過去の点数を修復目的で書き換えない。新規局はその時点のplayerIDsを記録し、旧局のhistorical rosterはメンバー追加時に保持する。既存の局で期待・参照されるIDを外して集計を成立させる変更は拒否し、使用歴のないIDの変更を許容する。
- 対局・プレイヤー新規作成はサーバーACKまで入力画面を保持し、同じ画面の再試行は同じIDで扱う。記録のcatalogRevisionを使い、所持プレイヤー/結果の上限・参照競合をトランザクションで再確認する。プレイヤーは物理削除せずに一覧から退避し、既存参照名を維持。現行結果や旧スコアで使用中なら通常削除を拒否する。
- 既存結果の編集と得点同時保存はrevisionとサーバーsnapshotで比較し、既存履歴の確定は一括処理。ユーザーが新規保存を途中でアプリごと閉じ、別フォームを作成した場合のプロセス横断exactly-onceまでは保証しない。
- Rulesの有限数値/レート・配点/ウマオカ・期待参加者・catalog revisionの制限により、極端数値によるInt変換クラッシュを防ぐ。数値表示も防御的に扱う。既に存在する異常値を勝手にデフォルト値へ置換しない。
- Rulesのアクセス数制限により、任意の子文書集合・全プレイヤー参照をRules単独で列挙して保証することはできない。候補アプリの通常操作はtransactionで実施するが、改造された正規グループメンバーによる意図的なグループ内データ改変まで完全に防止するものではない。部外者/未承認者への権限昇格は別の境界で拒否。新規Functionsを増設せず利用費用を抑制。
- Google広告本番設定不正時は広告だけを無効にし、Googleサンプル広告へfallbackしない。Debugも本番広告を読まない。GoogleService-Info-Prod/Testの反対環境の配布物梱包を除外する候補設定。
- 公式ローカルRules 72/72（従来52の再試験と追加20）、既存HTTP Callable 14/14再合格、実集計ソース25/25、同意制御14/14再合格・広告設定9/9。再試験を新規件数として機械的に合算しない。
- iOS17実SDK＋公式エミュレータの候補処理: 履歴/集計10/10、対局/プレイヤー17/17。独立Admin SDKで旧生スコアと保存済み参加者の保持、不完全/重複データ未変更、上限、並行操作後の参照整合性を確認。以前のScoreAtomic20件の全件再試験は今回行わず、変更経路に絞った試験を実施した。全画面のタップ/実機試験ではない。専用合成データ・QAアプリを除去しローカルエミュレータ4種を停止済み。
- 正式候補のDebug/Releaseシミュレータビルド成功。生成物を検査し、DebugはTest plistのみ＋Googleサンプル広告、ReleaseはProd plistのみ＋正規広告設定（サンプル完全ID/QAコードなし）。バージョン1.1.0、ビルド1.1.0.1、iOS17.0、iPhone対象を両設定で確認。正式候補はクラウド接続起動していない。署名済み配布アーカイブ・実TEST/PROD・実機は別のリリースゲート。

ユーザー決定により現候補は2.0.0（build 2.0.0.1）、ローカルbranch release/2.0.0。過去の1.1.0試験・Archiveは当時の証跡。新規配信は未実施。
