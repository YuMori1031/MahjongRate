//
//  ProfileView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/02/04.
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// プロフィール編集画面
struct ProfileView: View {
    /// プロフィール編集の状態を保持するViewModel
    @StateObject private var vm: ProfileViewModel
    @Environment(\.scenePhase) private var scenePhase

    /// 既定のViewModelで初期化する
    init() {
        _vm = StateObject(wrappedValue: ProfileViewModel())
    }

    /// テスト用のViewModelで初期化する
    init(viewModel: ProfileViewModel) {
        _vm = StateObject(wrappedValue: viewModel)
    }

    /// プロフィール編集画面
    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                Text("プロフィール画像")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Divider()

                HStack {
                    Spacer()
                    avatarView
                        .onTapGesture {
                            if !vm.isSaving { vm.showingSourceSheet = true }
                        }
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("ユーザー名")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Divider()

                ZStack(alignment: .trailing) {
                    TextField("ユーザー名", text: $vm.newDisplayName)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(8)
                        .disableAutocorrection(true)
                        .textInputAutocapitalization(.none)

                    if !vm.newDisplayName.isEmpty {
                        Button {
                            vm.newDisplayName = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.gray)
                                .padding(.trailing, 8)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Spacer()
                Button {
                    vm.saveAll()
                } label: {
                    Text("保存")
                        .font(.headline)
                        .padding(.horizontal, 40)
                        .padding(.vertical, 12)
                        .background(vm.canSave ? Color.accentColor : Color.gray.opacity(0.3))
                        .foregroundColor(.white)
                        .cornerRadius(24)
                        .shadow(radius: vm.canSave ? 3 : 0)
                }
                .disabled(!vm.canSave)
                Spacer()
            }

            Spacer(minLength: 24)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        .navigationTitle("プロフィール")
        .navigationBarTitleDisplayMode(.inline)

        .onAppear {
            vm.onAppear()
        }

        .onChange(of: scenePhase) { _, phase in
            if phase == .active { vm.refreshPhotoAvailability() }
        }

        .onChange(of: vm.selectedItem) { _, newItem in
            vm.handleSelectedItemChange(newItem)
        }

        .sheet(isPresented: $vm.showingSourceSheet) {
            ScrollView {
            VStack(spacing: 16) {
                Text("画像の選択方法")
                    .font(.headline)
                    .padding(.top, 12)

                Text("固定アバターなら写真の安全確認は不要です。")
                    .font(.footnote).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 14) {
                    ForEach(PresetAvatar.allCases) { avatar in
                        Button {
                            vm.selectAvatar(avatar)
                        } label: {
                            VStack(spacing: 4) {
                                PresetAvatarView(avatar: avatar)
                                    .frame(width: 54, height: 54)
                                Text(avatar.label).font(.caption2)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("presetAvatar.\(avatar.rawValue)")
                    }
                }
                if vm.profileAvatar != nil {
                    Button("アバターを解除して以前の写真に戻す") { vm.selectAvatar(nil) }
                        .font(.footnote)
                }
                Divider()
                Text("写真は端末で安全性が確認できる場合のみ設定できます。確認できない場合は固定アバターを選んでください。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if vm.photoUploadAvailable {
                Button {
                    vm.chooseFromPhotos()
                } label: {
                    Label("写真ライブラリから選択", systemImage: "photo")
                        .font(.body)
                        .padding()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    vm.chooseFromFiles()
                } label: {
                    Label("ファイルから選択", systemImage: "folder")
                        .font(.title3)
                        .padding()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                } else {
                    Label("写真の安全確認が利用できないため、固定アバターを選択してください。", systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Button(role: .destructive) {
                    vm.markImageForDeletion()
                } label: {
                    Label("画像を削除", systemImage: "trash")
                        .font(.title3)
                        .padding()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Divider().padding(.horizontal)

                Button("キャンセル") {
                    vm.showingSourceSheet = false
                }
                .font(.title3)
                .padding(.bottom, 12)
            }
            .padding(.horizontal, 16)
            }
            .onAppear { vm.refreshPhotoAvailability() }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }

        .photosPicker(
            isPresented: $vm.showingPhotosPicker,
            selection: $vm.selectedItem,
            matching: .images
        )

        .fileImporter(
            isPresented: $vm.showingFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            vm.handleFileImportResult(result)
        }

        .alert("エラー", isPresented: $vm.isShowingAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(vm.alertMessage ?? "エラーが発生しました。")
        }

        .loadingOverlay(isPresented: vm.isSaving, message: "保存中…")
    }

    /// プロフィール画像の表示
    private var avatarView: some View {
        Group {
            if let avatar = vm.displayedAvatar {
                PresetAvatarView(avatar: avatar)
            } else if !vm.isImageMarkedForDeletion, let uiImage = vm.selectedImage ?? vm.profileImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else if vm.isProfileImageLoading {
                ProgressView()
                    .scaleEffect(1.4)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundColor(.gray)
            }
        }
        .frame(width: 120, height: 120)
        .clipShape(Circle())
        .overlay(
            Circle().stroke(Color.gray.opacity(0.3), lineWidth: 1)
        )
    }
}

#Preview {
    NavigationStack {
        ProfileView()
    }
}
