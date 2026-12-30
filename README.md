## プロジェクト名
### 雀レート（MahjongRate）

---

## 概要
麻雀の対局記録と成績を、メンバーで共有しながら管理できるiOSアプリです。

招待コードやQRコードで参加し、管理者の承認後にメンバーとして記録の閲覧・編集ができます。  
対局結果は月ごとに整理され、局ごとのスコア入力まで対応しています。

Firebaseをバックエンドとして使用し、複数ユーザーでリアルタイムにデータ共有が可能です。

[![appstore-logo](https://github.com/user-attachments/assets/9d4462eb-8b41-4b8d-a1b0-7ee947911ebf)](https://apps.apple.com/jp/app/%E9%9B%80%E3%83%AC%E3%83%BC%E3%83%88/id6757226979?itscg=30200&itsct=apps_box_link&mttnsubad=6757226979)

---

## 環境構築

### 1. リポジトリをclone
```bash
git clone https://github.com/YuMori1031/MahjongRate.git
cd MahjongRate
```

---

### 2. Firebase設定ファイルを用意
```text
MahjongRate/GoogleService-Info-Test.plist   （検証用）
MahjongRate/GoogleService-Info-Prod.plist   （本番用）
```

---

### 3. AdMobのアプリID / バナーIDを設定
```text
MahjongRate/Config/Debug.xcconfig   （検証用）
MahjongRate/Config/Release.xcconfig （本番用）
```

---

### 4. Firebase のローカル検証（実環境へのデプロイは行わない）

Node.js 24 と Firebase CLI を用意し、リポジトリ直下で実行します。

```bash
npm --prefix FirebaseFunctions ci
npm --prefix FirebaseFunctions run lint
npm --prefix FirebaseFunctions run build
firebase emulators:start --project demo-mahjongrate-subscription --only auth,firestore,storage,functions
```

実際の認証情報、Apple IAP秘密鍵、環境別設定はバージョン管理対象外です。
テスト用のローカル設定は、本番環境へ接続されないことを確認してから用意してください。

**実環境への展開は別途承認・移行計画が必要です。** 旧版の動作を壊す厳格なアクセス制御と購入権利確認を含むため、自動・一括デプロイはしません。
特に `firestore.indexes.json` は必要な索引のドラフトです。対象プロジェクトを明示し、既存索引を比較・統合したうえで、削除や上書きがないことを確認してください。追加索引が READY になり、対象の Functions と実クライアントの検証が完了してから Rules 切替を判断します。Apple のサーバー検証用設定・秘密鍵は Firebase Secret Manager に限定し、秘密鍵をリポジトリへ置かないでください。
既存スケジューラ・データ・Storage Rules を不用意に変更しないでください。

---

### 5. Xcodeでビルド
```bash
open MahjongRate.xcodeproj
```

---

## 開発情報

| 項目 | バージョン |
| ---- | ---- |
| Xcode | 16.2 |
| Swift | 6.0.3 |
| iOS | 17.0以上 |

---

## 使用ライブラリ

- **FirebaseAuth**  
  メール / パスワード認証

- **FirebaseFirestore**  
  対局記録・プレイヤー・結果データ保存

- **FirebaseStorage**  
  プロフィール画像保存

- **FirebaseFunctions**  
  アカウント削除・未認証ユーザー削除

- **GoogleMobileAds (AdMob)**  
  バナー広告表示

- **UserMessagingPlatform**  
  広告同意管理

- **AVFoundation**  
  QRコードスキャナー

- **PhotosUI / UniformTypeIdentifiers**  
  プロフィール画像選択

---

## Firebase構成

### Authentication
- Email / Password 認証のみ

---

### Firestore構造
```text
members/
  └ ユーザー基本情報

gameRecords/
  ├ players/
  ├ gameResults/
  │    └ gameRounds/
  │         └ scores/
  └ pendingMembers/
```

---

### Firebase Functions

リージョン：`asia-northeast2`

#### ✔ deleteMyAccount
ユーザー自身のアカウント削除  
削除対象：
- Firebase Auth
- Firestore関連データ
- Storage画像

#### ✔ deleteUnverifiedUsers
未認証ユーザー自動削除  

仕様：
- メール登録後1時間以内に認証されないユーザーを削除

---

## デザインパターン
- MVVM（View + ViewModel）
- SwiftUI + UIKit Bridge

---

## バージョン管理
GitHub

---

## デモ画面
<img width="300" src="https://github.com/user-attachments/assets/69df0dd1-77bd-416b-a7f8-bb0147407eae" />
<img width="300" src="https://github.com/user-attachments/assets/2857967e-1b2d-4f4f-951c-8adacb4995cd" />
<img width="300" src="https://github.com/user-attachments/assets/676e0590-5da8-4d20-9167-2ce3ae69f69c" />

---

## 2.0.0 開発候補の補足

- StoreKit 2 のサブスクリプションと、Apple の署名検証を使用したサーバー側の権利確認を準備しています。公開・審査通過や実購入の完了を示すものではありません。
- `Tests/`、`FirebaseFunctions/tests/` の検証は合成データを使用するローカル専用です。既存の移行・旧版回帰資料も保存していますが、過去の資料や旧Rules用テストを現行版の配備手順・合格証明として扱わないでください。
- `Tests/Subscriptions-LOCAL-ONLY.storekit` はローカル開発専用であり、実際のStoreKit Sandboxや本番の購入ではありません。
