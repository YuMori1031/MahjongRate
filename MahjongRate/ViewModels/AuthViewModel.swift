//
//  AuthViewModel.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import Foundation
import Combine
import UIKit

import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import FirebaseFunctions
import FirebaseStorage

/// 認証状態とアカウント操作を管理するViewModel
@MainActor
final class AuthViewModel: ObservableObject {
    /// 共有インスタンス
    static let shared = AuthViewModel()

    /// 現在のログインユーザー
    @Published var user: User? = nil
    enum SessionState {
        case checking, ready, retry
    }
    @Published private(set) var sessionState: SessionState = .checking
    private var handle: AuthStateDidChangeListenerHandle?
    private var verification: Task<Void, Never>?
    private var setup: Task<Void, Never>?

    private init() {}

    /// 初回通知もリスナーから受け取り、起動時の二重照会を防ぐ。
    func start() {
        guard handle == nil, FirebaseApp.app() != nil else { return }
        handle = Auth.auth().addStateDidChangeListener { [weak self] auth, current in
            guard let self, self.handle != nil, auth.currentUser === current else { return }
            self.restore(current)
        }
    }

    func retrySession() {
        restore(Auth.auth().currentUser)
    }

    private func restore(_ current: User?) {
        verification?.cancel()
        setup?.cancel()
        if user !== current {
            StorageViewModel.shared.reset()
            user = nil
        }
        guard let current else {
            sessionState = .ready
            return
        }

        sessionState = .checking
        verification = Task {
            do {
                try await reloadUser(current)
                // 別のログインやログアウト後に古い応答を反映しない。
                guard !Task.isCancelled, Auth.auth().currentUser === current else { return }
                guard current.isEmailVerified else {
                    try signOut()
                    return
                }
                user = current
                sessionState = .ready
                runPostLoginSetup(for: current)
            } catch {
                guard !Task.isCancelled, Auth.auth().currentUser === current else { return }
                let failure = error as NSError
                print("認証の再確認に失敗", failure.domain, failure.code)
                // 通信障害などでは認証情報を消さず、再確認が済むまで記録を表示しない。
                sessionState = .retry
                if Self.requiresSignOut(failure) {
                    try? signOut()
                }
            }
        }
    }

    static func requiresSignOut(_ error: NSError) -> Bool {
        guard error.domain == AuthErrors.domain else { return false }
        switch AuthErrorCode(rawValue: error.code) {
        case .userDisabled, .userNotFound, .invalidUserToken, .userTokenExpired:
            return true
        default:
            return false
        }
    }

    func stopListening() {
        verification?.cancel()
        setup?.cancel()
        if let handle {
            Auth.auth().removeStateDidChangeListener(handle)
            self.handle = nil
        }
    }

    deinit {
        if let h = handle {
            Auth.auth().removeStateDidChangeListener(h)
        }
    }

    /// 表示用のユーザー名
    var displayName: String {
        user?.displayName ?? "ゲスト"
    }

    /// 新規登録と認証メール送信を行う
    func signUp(email: String, password: String, username: String) async throws {
        stopListening()
        defer { start() }

        let result = try await Auth.auth().createUser(withEmail: email, password: password)
        let newUser = result.user

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let req = newUser.createProfileChangeRequest()
            req.displayName = username
            req.commitChanges { error in
                if let e = error { cont.resume(throwing: e) }
                else { cont.resume(returning: ()) }
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            newUser.sendEmailVerification { error in
                if let e = error { cont.resume(throwing: e) }
                else { cont.resume(returning: ()) }
            }
        }

        try Auth.auth().signOut()
        user = nil
    }

    /// ログイン処理を行う
    func signIn(email: String, password: String) async throws {
        let result = try await Auth.auth().signIn(withEmail: email, password: password)
        let loggedIn = result.user

        guard Auth.auth().currentUser === loggedIn else { return }
        if !loggedIn.isEmailVerified {
            try Auth.auth().signOut()
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "メール認証が完了していません。メール内のリンクをクリックしてください。"
                ]
            )
        }

        // 認証後の画面遷移と初期化はリスナーに一本化する。
    }

    /// ログアウトする
    func signOut() throws {
        try Auth.auth().signOut()
        verification?.cancel()
        setup?.cancel()
        StorageViewModel.shared.reset()
        user = nil
        sessionState = .ready
    }

    /// 再認証を行う
    private func reauthenticate(password: String) async throws {
        guard let email = Auth.auth().currentUser?.email else {
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "メールアドレスが取得できませんでした。"]
            )
        }
        let credential = EmailAuthProvider.credential(withEmail: email, password: password)
        _ = try await Auth.auth().currentUser!.reauthenticate(with: credential)
    }

    /// アカウントを削除する
    func deleteAccount(password: String) async throws {
        try await reauthenticate(password: password)

        let functions = Functions.functions(region: "asia-northeast2")
        let callable = functions.httpsCallable("deleteMyAccount")

        _ = try await callable.call(["confirm": "DELETE"])

        StorageViewModel.shared.reset()

        try? Auth.auth().signOut()

        self.user = nil
    }

    /// メールアドレス変更の確認メールを送信する
    func requestEmailUpdate(to newEmail: String, currentPassword: String) async throws {
        guard let currentUser = Auth.auth().currentUser else {
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "ログイン中のユーザーが見つかりません。再ログインしてください。"
                ]
            )
        }

        let oldEmail = currentUser.email ?? ""
        let credential = EmailAuthProvider.credential(
            withEmail: oldEmail,
            password: currentPassword
        )
        try await currentUser.reauthenticate(with: credential)

        try await currentUser.sendEmailVerification(beforeUpdatingEmail: newEmail)
    }

    /// 現在ユーザーを再読み込みする
    func reloadUser() async throws {
        try await Auth.auth().currentUser?.reload()
        self.user = Auth.auth().currentUser
    }

    /// パスワードを変更する
    func changePassword(currentPassword: String, newPassword: String) async throws {
        guard let currentUser = Auth.auth().currentUser,
              let email = currentUser.email
        else {
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "ログイン中のユーザー情報が取得できません。再ログインしてください。"
                ]
            )
        }

        let credential = EmailAuthProvider.credential(
            withEmail: email,
            password: currentPassword
        )

        try await currentUser.reauthenticate(with: credential)

        try await currentUser.updatePassword(to: newPassword)
    }

    /// パスワード再設定メールを送信する
    func sendPasswordResetEmail(to email: String) async throws {
        try await Auth.auth().sendPasswordReset(withEmail: email)
    }

    /// 表示名を更新する
    func updateDisplayName(to newName: String) async throws {
        guard let current = Auth.auth().currentUser else {
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "ユーザーが取得できませんでした。再ログインしてください。"
                ]
            )
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let req = current.createProfileChangeRequest()
            req.displayName = newName
            req.commitChanges { error in
                if let e = error {
                    cont.resume(throwing: e)
                } else {
                    self.user = Auth.auth().currentUser
                    cont.resume(returning: ())
                }
            }
        }
    }

    /// プロフィール画像をデータで更新する
    func updateProfileImageData(_ data: Data) async throws {
        guard let current = Auth.auth().currentUser else {
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "ユーザーが取得できませんでした。再ログインしてください。"]
            )
        }

        let objectPath = "profileImages/\(current.uid).jpg"

        let ref = Storage.storage().reference().child(objectPath)

        _ = try await ref.putDataAsync(data, metadata: nil)

        let url = try await ref.downloadURL()

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let req = current.createProfileChangeRequest()
            req.photoURL = url
            req.commitChanges { err in
                if let e = err { cont.resume(throwing: e) }
                else { cont.resume(returning: ()) }
            }
        }

        self.user = Auth.auth().currentUser

        do {
            try await FirestoreStorage().updateMyMemberIcon(
                iconURL: url.absoluteString,
                iconPath: objectPath
            )
        } catch {
            print("❌ updateMyMemberIcon error:", error)
        }
    }

    /// プロフィール画像を更新する
    func updateProfileImage(_ image: UIImage) async throws {
        guard let data = image.jpegData(compressionQuality: 0.8) else {
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "画像データの変換に失敗しました。"
                ]
            )
        }
        try await updateProfileImageData(data)
    }

    /// プロフィール画像を削除する
    func deleteProfileImage() async throws {
        guard let current = Auth.auth().currentUser else {
            throw NSError(
                domain: "AuthViewModel",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "ユーザーが取得できませんでした。再ログインしてください。"]
            )
        }

        let ref = Storage.storage()
            .reference()
            .child("profileImages/\(current.uid).jpg")

        do {
            try await ref.delete()
        } catch {
            let nsErr = error as NSError
            if nsErr.domain == StorageErrorDomain,
               let code = StorageErrorCode(rawValue: nsErr.code),
               code == .objectNotFound {
            } else {
                throw error
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let req = current.createProfileChangeRequest()
            req.photoURL = nil
            req.commitChanges { err in
                if let e = err { cont.resume(throwing: e) }
                else { cont.resume(returning: ()) }
            }
        }

        self.user = Auth.auth().currentUser

        do {
            try await FirestoreStorage().updateMyMemberIcon(iconURL: nil, iconPath: nil)
        } catch {
            print("❌ updateMyMemberIcon(nil,nil) error:", error)
        }
    }

    /// ログイン後の初期化処理を実行する
    private func runPostLoginSetup(for user: User) {
        setup = Task { [weak self] in
            guard let self, !Task.isCancelled, Auth.auth().currentUser === user else { return }
            do {

                _ = try await self.getIDToken(user)

                guard !Task.isCancelled, Auth.auth().currentUser === user else { return }
                try await self.ensureMemberWithRetry()

                guard !Task.isCancelled, Auth.auth().currentUser === user else { return }
                if StorageViewModel.shared.members.isEmpty {
                    StorageViewModel.shared.startMembers()
                }
            } catch {
                print("❌ runPostLoginSetup error:", error)
            }
        }
    }

    /// ユーザー情報を再読み込みする
    private func reloadUser(_ user: User) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            user.reload { error in
                if let e = error { cont.resume(throwing: e) }
                else { cont.resume(returning: ()) }
            }
        }
    }

    /// IDトークンを取得する
    private func getIDToken(_ user: User) async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            user.getIDTokenForcingRefresh(true) { token, error in
                if let e = error { cont.resume(throwing: e) }
                else { cont.resume(returning: token ?? "") }
            }
        }
    }

    /// メンバー情報の作成をリトライ付きで実行する
    private func ensureMemberWithRetry() async throws {
        let storage = FirestoreStorage()
        var lastError: Error?

        for attempt in 1...5 {
            try Task.checkCancellation()
            do {
                try await storage.ensureCurrentUserMemberExists()
                return
            } catch {
                lastError = error
                let delay = UInt64(250_000_000 * attempt)
                try await Task.sleep(nanoseconds: delay)
            }
        }

        if let lastError { throw lastError }
    }
}
