# 広告4形式のローカル設定と試験
対象：雀レートの既存GMA 12.14.0 / UMP 3.1.0。AdMob設定・配信・実課金とは独立したコード変更。

- 無料と本人のサーバー文書で確認でき、認証済み・同意済みの場合のみ広告要求。購読中・未確認・購読処理中・ログアウト中は広告を要求/表示しない。ATT拒否時はnpa=1。最大レーティングはG。
- バナー：安全な記録一覧下部、SDKの実広告取得時だけ高さを確保。ネイティブ：3件以上の記録一覧末尾に独立した広告カード、広告ラベル・AdChoices・SDKクリック。両者は同じ画面で重ならない。取得失敗はバナーへ。記録を編集/追加/退出中は非表示。
- インタースティシャル：15秒以上の記録閲覧を3回完了し一覧へ戻る遷移に限定、既ロードでモーダル/キーボードがない場合だけ。App Open：30分以上のバックグラウンドから一覧へ復帰、同一UID・新しい無料判定・同意/ATT・既ロードの確認が0.8秒以内に成立した場合だけ。初回のロゴ・終了・広告ロード待ち中の表示なし。
- 全画面型共通：閉じた/失敗時から5分間休止、1アプリプロセスでインタースティシャル3回、App Open 1回。UID変更では回数をリセットしない。表示直前に条件を再確認し、既に開いているSDK画面は通常の閉じる操作に任せる。リワード型は報酬がないため採用しない。
- DebugはGoogle公式のiOS試験ユニットを使用。Releaseは元のADMOB_ID/BANNER_IDに加え、任意で実登録済み形式別ユニットのNATIVE_ID / INTERSTITIAL_ID / APP_OPEN_IDを既存のGit管理外のRelease.xcconfigに設定する。未設定/同一ID流用/別publisher/Google試験publisher/書式不正は追加形式だけ無効。AdMobで形式が正しいことは登録時に確認する（ID文字列から形式を判定できない）。新しい実IDの作成や設定はここでは行わない。
- ローカル決定的試験：`sh Tests/run-ad-consent-tests.sh`。実際の広告の取得・表示は別途許可済みの専用Simulatorへ公式テストIDのみで確認する。実課金広告はクリックしない。審査前に広告の年齢・データ取扱い・既存サイト説明を実際の実装と照合する。

公式資料：
https://developers.google.com/admob/ios/test-ads
https://developers.google.com/admob/ios/native/advanced
https://developers.google.com/admob/ios/interstitial
https://developers.google.com/admob/ios/app-open
https://support.google.com/admob/answer/6201362
