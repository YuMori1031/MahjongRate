//
//  ProfileViewModel.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/03.
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import Combine
import FirebaseAuth

/// プロフィール編集の状態と処理を管理するViewModel
@MainActor
final class ProfileViewModel: ObservableObject {
    /// 認証ViewModel
    private let auth: AuthViewModel

    /// 入力中の表示名
    @Published var newDisplayName: String = ""

    /// 選択中のPhotosPickerアイテム
    @Published var selectedItem: PhotosPickerItem? = nil
    /// 選択中の画像
    @Published var selectedImage: UIImage? = nil
    /// 表示中のプロフィール画像
    @Published var profileImage: UIImage? = nil
    /// プロフィール画像の読み込み中フラグ
    @Published var isProfileImageLoading: Bool = false
    /// 画像削除の予約フラグ
    @Published var isImageMarkedForDeletion: Bool = false
    // 遅い分析結果で、新しい選択や削除予約を上書きしない。
    private var imageSelectionRevision = UUID()
    @Published private(set) var profileAvatar: PresetAvatar?
    @Published private(set) var pendingAvatar: PresetAvatar?
    @Published private(set) var hasPendingAvatarChange = false
    @Published private(set) var isSelectingImage = false
    @Published private(set) var photoUploadAvailable = false

    func refreshPhotoAvailability() { photoUploadAvailable = ProfileImageSafety.isAnalysisAvailable }

    var displayedAvatar: PresetAvatar? {
        if selectedImage != nil || isImageMarkedForDeletion { return nil }
        return hasPendingAvatarChange ? pendingAvatar : profileAvatar
    }

    /// 画像選択方法のシート表示フラグ
    @Published var showingSourceSheet: Bool = false
    /// 写真ライブラリのピッカー表示フラグ
    @Published var showingPhotosPicker: Bool = false
    /// ファイル選択の表示フラグ
    @Published var showingFileImporter: Bool = false

    /// 保存処理中フラグ
    @Published var isSaving: Bool = false

    /// アラート表示フラグ
    @Published var isShowingAlert: Bool = false
    /// アラートメッセージ
    @Published var alertMessage: String? = nil

    /// 共有認証ViewModelを使って初期化する
    init() {
        self.auth = .shared
    }

    /// 任意の認証ViewModelで初期化する
    init(auth: AuthViewModel) {
        self.auth = auth
    }

    /// 保存可能かどうかを判定する
    var canSave: Bool {
        let trimmed = newDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)

        let nameChanged = !trimmed.isEmpty && trimmed != auth.displayName

        let imageChanged = selectedImage != nil || isImageMarkedForDeletion || hasPendingAvatarChange

        return (nameChanged || imageChanged) && !isSaving && !isSelectingImage && !isProfileImageLoading
    }

    /// 画面表示時の初期化を行う
    func onAppear() {
        refreshPhotoAvailability()
        newDisplayName = auth.displayName

        Task {
            await loadProfileImageIfNeeded()
        }
    }

    /// 写真選択/固定アバター/削除は相互排他。新たな選択に以前の画像を流用しない。
    private func beginImageSelection() -> UUID {
        imageSelectionRevision = UUID()
        selectedImage = nil
        pendingAvatar = nil
        hasPendingAvatarChange = false
        isImageMarkedForDeletion = false
        isSelectingImage = true
        return imageSelectionRevision
    }

    func handleSelectedItemChange(_ newItem: PhotosPickerItem?) {
        guard !isSaving, let item = newItem else { return }
        let revision = beginImageSelection()
        Task {
            defer { if imageSelectionRevision == revision { isSelectingImage = false } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    if imageSelectionRevision == revision { showError("画像の読み込みに失敗しました。") }
                    return
                }
                let permitted = await ProfileImageSafety.mayUpload(image)
                guard !Task.isCancelled, !isSaving, imageSelectionRevision == revision, selectedItem == item else { return }
                guard permitted else { showPhotoRejected(); return }
                selectedImage = image
            } catch {
                if imageSelectionRevision == revision { showError("画像の読み込みに失敗しました。") }
            }
        }
    }

    func handleFileImportResult(_ result: Result<[URL], Error>) {
        guard !isSaving else { return }
        do {
            guard let url = try result.get().first else { return }
            let revision = beginImageSelection()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let image = UIImage(data: try Data(contentsOf: url)) else {
                isSelectingImage = false; showError("画像ファイルではありません。"); return
            }
            Task {
                defer { if imageSelectionRevision == revision { isSelectingImage = false } }
                let permitted = await ProfileImageSafety.mayUpload(image)
                guard !Task.isCancelled, !isSaving, imageSelectionRevision == revision else { return }
                guard permitted else { showPhotoRejected(); return }
                selectedImage = image
            }
        } catch {
            isSelectingImage = false
            if (error as? CocoaError)?.code != .userCancelled { showError("ファイルの読み込みに失敗しました。") }
        }
    }

    func chooseFromPhotos() {
        guard !isSaving else { return }
        refreshPhotoAvailability()
        guard photoUploadAvailable else { showPhotoRejected(); return }
        showingSourceSheet = false
        showingPhotosPicker = true
    }

    func chooseFromFiles() {
        guard !isSaving else { return }
        refreshPhotoAvailability()
        guard photoUploadAvailable else { showPhotoRejected(); return }
        showingSourceSheet = false
        showingFileImporter = true
    }

    func selectAvatar(_ avatar: PresetAvatar?) {
        guard !isSaving else { return }
        imageSelectionRevision = UUID()
        selectedImage = nil
        isSelectingImage = false
        isImageMarkedForDeletion = false
        pendingAvatar = avatar
        hasPendingAvatarChange = true
        showingSourceSheet = false
    }

    func markImageForDeletion() {
        guard !isSaving else { return }
        imageSelectionRevision = UUID()
        selectedImage = nil
        isSelectingImage = false
        pendingAvatar = nil
        hasPendingAvatarChange = false
        isImageMarkedForDeletion = true
        showingSourceSheet = false
    }

    private func showPhotoRejected() {
        showError("写真の安全性を確認できませんでした。固定アバターを選択してください。")
    }

    /// 既存のプロフィール画像を読み込む
    private func loadProfileImageIfNeeded() async {
        guard selectedImage == nil, !isImageMarkedForDeletion,
              !hasPendingAvatarChange, !isProfileImageLoading,
              let current = Auth.auth().currentUser else { return }
        let revision = imageSelectionRevision
        isProfileImageLoading = true
        defer { isProfileImageLoading = false }
        do {
            let store = FirestoreStorage()
            let avatar = try await store.fetchOwnAvatar()
            guard !Task.isCancelled, Auth.auth().currentUser === current,
                  imageSelectionRevision == revision else { return }
            profileAvatar = avatar
            if avatar != nil { profileImage = nil; return }
            guard let data = try await store.fetchOwnProfileImage(),
                  let image = UIImage(data: data), await ProfileImageSafety.mayDisplay(image),
                  !Task.isCancelled, Auth.auth().currentUser === current,
                  imageSelectionRevision == revision else { return }
            profileImage = image
        } catch {
            let failure = error as NSError
            print("プロフィール画像取得失敗", failure.domain, failure.code)
        }
    }

    /// 表示名と画像の保存を行う
    func saveAll() {
        guard canSave, let current = Auth.auth().currentUser else { return }
        isSaving = true
        let revision = imageSelectionRevision
        let image = selectedImage
        let avatar = pendingAvatar
        let changesAvatar = hasPendingAvatarChange
        let deletesImage = isImageMarkedForDeletion
        let trimmed = newDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isSaving = false }
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && Auth.auth().currentUser === current && imageSelectionRevision == revision
            }
            if !trimmed.isEmpty && trimmed != auth.displayName && !ContentSafety.accepts(trimmed) {
                showError(ContentSafety.RejectedText().localizedDescription); return
            }
            if let image {
                guard await ProfileImageSafety.mayUpload(image), isCurrent() else {
                    if isCurrent() { showPhotoRejected() }; return
                }
            }
            do {
                guard isCurrent() else { return }
                if !trimmed.isEmpty && trimmed != auth.displayName { try await auth.updateDisplayName(to: trimmed) }
                guard isCurrent() else { return }

                if let image {
                    guard await ProfileImageSafety.mayUpload(image), isCurrent() else {
                        if isCurrent() { showPhotoRejected() }; return
                    }
                    guard let bytes = ([0.8, 0.65, 0.5, 0.35, 0.2] as [CGFloat]).lazy
                        .compactMap({ image.jpegData(compressionQuality: $0) })
                        .first(where: { $0.count <= ProfileImagePath.maximumBytes }) else {
                        showError("画像サイズが5MBを超えています。"); return
                    }
                    try await auth.updateProfileImageData(bytes)
                    guard isCurrent() else { return }
                    profileImage = image
                    profileAvatar = nil
                    selectedImage = nil
                    hasPendingAvatarChange = false
                    pendingAvatar = nil
                    isImageMarkedForDeletion = false
                } else if changesAvatar {
                    try await auth.updatePresetAvatar(avatar)
                    guard isCurrent() else { return }
                    profileAvatar = avatar
                    profileImage = nil
                    pendingAvatar = nil
                    hasPendingAvatarChange = false
                    if avatar == nil { await loadProfileImageIfNeeded() }
                } else if deletesImage {
                    try await auth.deleteProfileImage()
                    guard isCurrent() else { return }
                    profileImage = nil
                    profileAvatar = nil
                    isImageMarkedForDeletion = false
                }
            } catch {
                if isCurrent() { showError(AuthErrorMapper.message(for: error)) }
            }
        }
    }

    /// エラーを表示する
    private func showError(_ message: String) {
        alertMessage = message
        isShowingAlert = true
    }
}
