import SwiftUI
import PhotosUI
import ImageIO
import AVFoundation
import NaturalLanguage
import UniformTypeIdentifiers

private struct AlbumImagePicker: UIViewControllerRepresentable {
    let onSelection: (NSItemProvider?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onSelection: (NSItemProvider?) -> Void

        init(onSelection: @escaping (NSItemProvider?) -> Void) {
            self.onSelection = onSelection
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onSelection(results.first?.itemProvider)
        }
    }
}

private struct ImportedMemoryPhoto {
    let file: URL
    let preview: UIImage

    static func load(from provider: NSItemProvider) async throws -> Self {
        let type = provider.registeredTypeIdentifiers.first {
            UTType($0)?.conforms(to: .image) == true
        } ?? UTType.image.identifier
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                provider.loadFileRepresentation(forTypeIdentifier: type) { source, error in
                    continuation.resume(with: Result {
                        guard let source else {
                            throw error ?? MemorialError(message: L("这张照片无法读取，请换一张。"))
                        }
                        try FileManager.default.copyItem(at: source, to: file)
                    })
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: file)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                    continuation.resume(with: Result {
                        guard let data else {
                            throw error ?? MemorialError(message: L("这张照片无法读取，请换一张。"))
                        }
                        try data.write(to: file, options: .atomic)
                    })
                }
            }
        }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 420
              ] as CFDictionary) else {
            try? FileManager.default.removeItem(at: file)
            throw MemorialError(message: L("这张照片无法读取，请换一张。"))
        }
        return Self(file: file, preview: UIImage(cgImage: image))
    }
}

struct EmptyMemoryView: View {
    var symbol: String
    var title: String
    var detail: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol).font(.system(size: 42, weight: .light)).foregroundStyle(Palette.green).padding(28).background(.white, in: Circle())
            Text(title).font(.title3.weight(.medium))
            Text(detail).font(.subheadline).foregroundStyle(Palette.muted).multilineTextAlignment(.center).lineSpacing(5)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(30).background(Palette.cream)
    }
}
struct PhotosView: View {
    @Environment(\.dynamicTypeSize) private var textSize

    private func columns(for width: CGFloat) -> [GridItem] {
        let count = textSize.isAccessibilitySize ? (width >= 760 ? 2 : 1)
            : width >= 960 ? 4 : width >= 650 ? 3 : width >= 330 ? 2 : 1
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
    }

    private struct AvatarPresentation {
        let identity: String
        let review: PhotoReview
        let image: UIImage?
    }

    @EnvironmentObject private var store: GardenStore
    @State private var showPicker = false
    @State private var pickedImage: NSItemProvider?
    @State private var importError: String?
    @State private var saveError: String?
    @State private var draft: ImportedMemoryPhoto?
    @State private var caption = ""
    @State private var isLoading = false
    @State private var selected: MemoryPhoto?
    @State private var showAdd = false
    @State private var avatarPresentation: AvatarPresentation?
    @State private var avatarRequest = UUID()
    @State private var avatarRequestFailed = false
    @State private var avatarSubmission: (identity: String, request: UUID)?
    @State private var confirmAvatar = false
    @State private var avatarError: String?

    private var avatarIdentity: String? {
        store.garden.map { "\(store.state.accountId ?? "guest")|\($0.id)" }
    }

    private var currentAvatar: AvatarPresentation? {
        guard avatarPresentation?.identity == avatarIdentity else { return nil }
        return avatarPresentation
    }
    private var avatarBusy: Bool {
        guard let avatarSubmission else { return false }
        return avatarSubmission.identity == avatarIdentity
    }
    var body: some View {
        NavigationStack {
            Group {
                if store.garden == nil { EmptyMemoryView(symbol: "photo", title: L("先为它留一个位置"), detail: L("在花园页创建纪念资料，\n就能珍藏你们的照片。")) }
                else {
                    GeometryReader { viewport in
                        ScrollView {
                            VStack(spacing: 0) {
                                avatarSection
                                if store.garden?.photos.isEmpty == true && (store.garden?.archivedPhotoCaptions ?? []).isEmpty {
                                    EmptyMemoryView(symbol: "photo.on.rectangle.angled", title: L("把最喜欢的瞬间留下"), detail: L("点击右上角添加照片。\n第一张照片也会出现在 3D 花园中。"))
                                        .padding(18)
                                }
                                LazyVGrid(columns: columns(for: min(viewport.size.width, 1160)), spacing: 14) {
                                    ForEach(store.garden?.photos ?? []) { photo in
                                        Button { selected = photo } label: {
                                            VStack(alignment: .leading, spacing: 10) {
                                                GeometryReader { geometry in
                                                    PhotoImage(photo: photo, contentMode: .fill)
                                                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .center)
                                                }.aspectRatio(viewport.size.width >= 650 ? 1.15 : 0.88, contentMode: .fit).background(Palette.cream).clipShape(RoundedRectangle(cornerRadius: 16))
                                                Text(photo.caption.isEmpty ? L("关于你的记忆") : photo.caption).font(.subheadline).lineLimit(2).foregroundStyle(Palette.ink)
                                                Text(photo.createdAt, style: .date).font(.caption2).foregroundStyle(Palette.muted)
                                            }.padding(10).background(.white, in: RoundedRectangle(cornerRadius: 22))
                                        }.buttonStyle(.plain)
                                    }
                                }.padding(18)
                                let localIDs = Set((store.garden?.photos ?? []).map(\.id))
                                let archived = (store.garden?.archivedPhotoCaptions ?? []).filter { !localIDs.contains($0.id) && !$0.caption.isEmpty }
                                if !archived.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(L("已备份的照片说明")).font(.headline)
                                        ForEach(archived) { Text($0.caption).foregroundStyle(Palette.muted) }
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18)
                                }
                            }.frame(maxWidth: 1160).frame(maxWidth: .infinity)
                        }.background(Palette.cream)
                    }
                }
            }.navigationTitle(L("珍藏相册"))
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: openPicker) {
                            if isLoading { ProgressView() } else { Image(systemName: "plus").frame(width: 44, height: 44) }
                        }.disabled(isLoading).accessibilityLabel(L("添加照片"))
                    }
                }
                .sheet(isPresented: $showPicker, onDismiss: importPickedImage) {
                    AlbumImagePicker { provider in
                        pickedImage = provider
                        showPicker = false
                    }
                }
                .alert(L("添加照片"), isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                    Button(L("知道了"), role: .cancel) { importError = nil }
                } message: { Text(importError ?? "") }
                .alert(L("纪念头像"), isPresented: $avatarRequestFailed) {
                    Button(L("知道了"), role: .cancel) { avatarError = nil }
                } message: { Text(avatarError ?? "") }
                .sheet(isPresented: $showAdd, onDismiss: discardDraft) {
                    NavigationStack {
                        Form {
                            if let image = draft?.preview { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 280) }
                            TextField(L("写一句照片背后的故事"), text: $caption).onChange(of: caption) { value in caption = String(value.prefix(80)) }
                            Text(L("照片会压缩为适合手机显示的副本，原照片不受影响。")).font(.footnote).foregroundStyle(.secondary)
                        }.navigationTitle(L("珍藏这一刻")).navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { showAdd = false } }
                                ToolbarItem(placement: .confirmationAction) { Button(L("保存")) {
                                    do { if let draft { try store.addPhoto(file: draft.file, caption: caption) }; showAdd = false }
                                    catch { saveError = error.localizedDescription }
                                } }
                            }
                            .alert(L("温馨提示"), isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                                Button(L("知道了"), role: .cancel) { saveError = nil }
                            } message: { Text(saveError ?? "") }
                    }
                }
                .sheet(item: $selected) { photo in PhotoDetail(photo: photo) }
                .task(id: avatarIdentity) {
                    await loadAvatar()
                }

        }
    }
    private var avatarSection: some View {
        HStack(alignment: .top, spacing: 12) {
            avatarImage
            VStack(alignment: .leading, spacing: 4) {
                Text(L("纪念头像")).font(.headline)
                Text(currentAvatar?.review.message ?? " ")
                    .font(.caption).foregroundStyle(Palette.muted)
                    .accessibilityHidden(currentAvatar == nil)
                Button(L("提交首张照片审核")) { confirmAvatar = true }
                    .disabled(avatarBusy || (store.garden?.photos.isEmpty ?? true))
                    .confirmationDialog(L("提交头像审核？"), isPresented: $confirmAvatar, titleVisibility: .visible) {
                        Button(L("提交审核")) { Task { await submitAvatar() } }
                    } message: {
                        Text(L("相册中的第一张照片将上传审核，通过后显示为纪念头像。公开纪念碑时，仍需单独确认发布。"))
                    }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { Task { await loadAvatar(reportFailure: true) } } label: {
                Image(systemName: "arrow.clockwise").frame(width: 44, height: 48)
            }
            .accessibilityLabel(L("刷新审核状态")).disabled(avatarBusy)
        }
        .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 18).padding(.top, 18)
    }
    private var avatarImage: some View {
        Circle()
            .fill(Palette.cream)
            .frame(width: 48, height: 48)
            .overlay {
                if let image = currentAvatar?.image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "pawprint.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Palette.green)
                }
            }
            .clipShape(Circle())
            .accessibilityHidden(true)
    }
    private func openPicker() {
        guard store.garden != nil else {
            importError = L("在花园页创建纪念资料，\n就能珍藏你们的照片。")
            return
        }
        pickedImage = nil
        showPicker = true
    }

    private func importPickedImage() {
        guard let provider = pickedImage else { return }
        pickedImage = nil
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                draft = try await ImportedMemoryPhoto.load(from: provider)
                caption = ""
                showAdd = true
            } catch {
                importError = L("这张照片无法读取，请换一张。")
            }
        }
    }

    private func discardDraft() {
        if let draft { try? FileManager.default.removeItem(at: draft.file) }
        draft = nil
    }
    private func loadAvatar(reportFailure: Bool = false) async {
        guard let identity = avatarIdentity, !avatarBusy else { return }
        let request = UUID()
        avatarRequest = request
        do {
            let data = try await ParkClient.request("GET", path: "photo")
            guard acceptsAvatarResponse(request, for: identity) else { return }
            try presentAvatar(from: data, for: identity)
        } catch {
            if reportFailure && acceptsAvatarResponse(request, for: identity) {
                showAvatarError(error)
            }
        }
    }
    private func submitAvatar() async {
        guard let identity = avatarIdentity, let first = store.garden?.photos.first, !avatarBusy else { return }
        let request = UUID()
        avatarRequest = request
        avatarSubmission = (identity, request)
        defer {
            if avatarSubmission?.request == request { avatarSubmission = nil }
        }
        do {
            let data = try await ParkClient.request("PUT", body: Data(first.uploadCopy().imageBase64.utf8), path: "photo")
            guard acceptsAvatarResponse(request, for: identity) else { return }
            store.noteAvatarSubmission()
            try presentAvatar(from: data, for: identity)
        } catch {
            if acceptsAvatarResponse(request, for: identity) { showAvatarError(error) }
        }
    }

    private func acceptsAvatarResponse(_ request: UUID, for identity: String) -> Bool {
        !Task.isCancelled && avatarRequest == request && avatarIdentity == identity
    }

    private func presentAvatar(from data: Data, for identity: String) throws {
        let review = try JSONDecoder().decode(PhotoReview.self, from: data)
        var image: UIImage?
        if review.status == "approved" {
            guard let photo = review.photo, let bytes = Data(base64Encoded: photo), let approved = UIImage(data: bytes) else {
                throw MemorialError(message: L("这张照片无法读取，请换一张。"))
            }
            image = approved
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            avatarPresentation = AvatarPresentation(identity: identity, review: review, image: image)
        }
    }

    private func showAvatarError(_ error: Error) {
        avatarError = error.localizedDescription
        avatarRequestFailed = true
    }
}
struct PhotoImage: View {
    let photo: MemoryPhoto
    var contentMode: ContentMode = .fit

    var body: some View {
        if let data = photo.imageData, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
        } else { Rectangle().fill(Palette.cream).overlay(Image(systemName: "photo")) }
    }
}
struct PhotoDetail: View {
    @EnvironmentObject private var store: GardenStore
    @Environment(\.dismiss) private var dismiss
    let photo: MemoryPhoto
    @State private var confirm = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let data = photo.imageData, let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 22)) }
                    Text(photo.caption).font(.body).lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading)
                    Text(photo.createdAt, style: .date).font(.caption).foregroundStyle(.secondary)
                }.padding(22).frame(maxWidth: 760).frame(maxWidth: .infinity)
            }.background(Palette.cream).navigationTitle(L("珍藏照片")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("关闭")) { dismiss() } }
                    ToolbarItem(placement: .navigationBarTrailing) { Button(role: .destructive) { confirm = true } label: { Image(systemName: "trash") }.accessibilityLabel(L("删除照片")) }
                if store.garden?.photos.first?.id != photo.id {
                    ToolbarItem(placement: .bottomBar) {
                        Button(L("设为相册首图")) {
                            store.update { garden in
                                guard let index = garden.photos.firstIndex(where: { $0.id == photo.id }) else { return }
                                garden.photos.insert(garden.photos.remove(at: index), at: 0)
                            }
                            dismiss()
                        }
                    }
                }
                }
                .confirmationDialog(L("删除这张纪念照片？不会删除系统相册中的原图。"), isPresented: $confirm, titleVisibility: .visible) {
                    Button(L("删除照片"), role: .destructive) {
                        store.update {
                            $0.photos.removeAll { $0.id == photo.id }
                            $0.archivedPhotoCaptions?.removeAll { $0.id == photo.id }
                        }
                        dismiss()
                    }
                }
        }
    }
}
struct LettersView: View {
    @EnvironmentObject private var store: GardenStore
    var embedded = false
    @State private var compose = false
    @State private var selectedLetterID: MemoryLetter.ID?

    private var letters: [MemoryLetter] { store.garden?.letters ?? [] }

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad && !embedded {
                NavigationSplitView {
                    letterList
                } detail: {
                    if let letter = letters.first(where: { $0.id == selectedLetterID }) {
                        LetterDetail(letter: letter).id(letter.id)
                    } else {
                        EmptyMemoryView(symbol: "envelope", title: L("写给你的信"),
                                        detail: L("选择一封信，在这里阅读。"))
                            .navigationTitle(L("写给你的信"))
                    }
                }
            } else if embedded {
                letterList
            } else {
                NavigationStack { letterList }
            }
        }
        .sheet(isPresented: $compose) { LetterComposer() }
        .onChange(of: store.garden?.id) { _ in selectedLetterID = nil }
        .onChange(of: letters.map(\.id)) { ids in
            if let selectedLetterID, !ids.contains(selectedLetterID) { self.selectedLetterID = nil }
        }
    }

    private var letterList: some View {
        Group {
            if store.garden == nil {
                EmptyMemoryView(symbol: "envelope", title: L("有些话，想慢慢对你说"),
                                detail: L("先在花园页创建纪念资料，\n再写下属于你们的故事。"))
            } else if letters.isEmpty {
                EmptyMemoryView(symbol: "envelope.open", title: L("第一封信，从这里开始"),
                                detail: L("今天发生了什么？又想起了哪个瞬间？\n写下来，留给心里的它。"))
            } else if UIDevice.current.userInterfaceIdiom == .pad && !embedded {
                List(selection: $selectedLetterID) {
                    ForEach(letters) { letter in
                        NavigationLink(value: letter.id) { letterRow(letter) }
                            .listRowBackground(selectedLetterID == letter.id ? Palette.green.opacity(0.14) : Color.white)
                    }
                }.scrollContentBackground(.hidden).background(Palette.cream)
            } else {
                List {
                    ForEach(letters) { letter in
                        NavigationLink { LetterDetail(letter: letter) } label: { letterRow(letter) }
                            .listRowBackground(Color.white)
                    }
                }.scrollContentBackground(.hidden).background(Palette.cream)
            }
        }
        .navigationTitle(L("写给你的信"))
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { compose = true } label: {
                    Image(systemName: "square.and.pencil").frame(width: 44, height: 44)
                }.disabled(store.garden == nil || letters.count >= 100)
                    .accessibilityLabel(L("写一封信"))
            }
        }
    }

    private func letterRow(_ letter: MemoryLetter) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "envelope").foregroundStyle(Palette.green)
                Text(letter.createdAt, style: .date).font(.caption).foregroundStyle(Palette.muted)
            }
            Text(letter.text).font(.system(size: 17, design: .serif)).lineSpacing(5).lineLimit(4)
                .foregroundStyle(Palette.ink)
        }.padding(.vertical, 12)
    }
}
struct LetterComposer: View {
    @EnvironmentObject private var store: GardenStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text(L("亲爱的{0}：", store.garden?.name ?? L("你"))).font(.title2.weight(.medium))
                TextEditor(text: $text).scrollContentBackground(.hidden).font(.body).lineSpacing(7).onChange(of: text) { value in text = String(value.prefix(2000)) }
                    .overlay(alignment: .topLeading) { if text.isEmpty { Text(L("想你的时候，就写一封信吧……")).foregroundStyle(.secondary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false) } }
                Text(L("{0}/2000 · 仅你可见", text.count)).font(.caption).foregroundStyle(Palette.muted)
            }.padding(24).frame(maxWidth: 690).frame(maxWidth: .infinity)
                .background(Palette.cream).navigationTitle(L("把想念写下来")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(L("存入信箱")) { store.addLetter(text); dismiss() }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                }.interactiveDismissDisabled(!text.isEmpty)
        }
    }
}
struct LetterDetail: View {
    @EnvironmentObject private var store: GardenStore
    @Environment(\.dismiss) private var dismiss
    let letter: MemoryLetter
    @State private var confirm = false
    @State private var confirmSubmit = false
    @State private var confirmWithdraw = false
    @State private var confirmAvatarShare = false
    @State private var status: LetterBoardStatus?
    @State private var busy = false
    @State private var boardError: String?
    private var hasSubmission: Bool {
        if let status { return status.status != "none" }
        return store.garden?.letters.first(where: { $0.id == letter.id })?.boardSubmitted == true
    }
    private var canShareAvatar: Bool {
        status?.status == "published" || status?.status == "pending"
    }
    private var avatarActionTitle: String {
        L(status?.avatarAttached == true ? "更新公告栏头像" : "公开宠物头像")
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(L("亲爱的{0}：", store.garden?.name ?? L("你"))).font(.title2)
                LetterReadAloudButton(text: letter.text)
                Text(letter.text).font(.system(size: 18, design: .serif)).lineSpacing(9).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                Text(letter.createdAt, style: .date).font(.caption).foregroundStyle(Palette.muted)
                Divider()
                if let message = status?.message { Text(message).font(.subheadline).foregroundStyle(Palette.muted) }
                if let boardError { Text(boardError).font(.caption).foregroundStyle(.red) }
                if busy { ProgressView() }
                if hasSubmission {
                    if canShareAvatar {
                        Button(avatarActionTitle) { confirmAvatarShare = true }
                            .disabled(busy)
                            .accessibilityIdentifier("letterAvatarShare")
                        if status?.avatarAttached == true {
                            Button(L("移除公告栏头像")) { Task { await changeAvatarSharing(false) } }.disabled(busy)
                        }
                    }
                    Button(L("撤回公告栏投稿"), role: .destructive) { confirmWithdraw = true }.disabled(busy)
                    Button(L("刷新投稿状态")) { Task { await refreshSubmission() } }.disabled(busy)
                } else {
                    Button(L("匿名投稿到公告栏")) { confirmSubmit = true }.buttonStyle(PillButton(filled: false)).disabled(busy)
                }
            }.padding(26).frame(maxWidth: 690).frame(maxWidth: .infinity)
        }.background(Palette.cream).navigationTitle(L("一封想念")).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(role: .destructive) { confirm = true } label: { Image(systemName: "trash") }.accessibilityLabel(L("删除信件")).disabled(busy) }
            .confirmationDialog(L("删除这封信？此操作不可撤销。"), isPresented: $confirm, titleVisibility: .visible) {
                Button(L("删除"), role: .destructive) { Task { await removeLetter() } }
            }
            .confirmationDialog(L("匿名投稿到公告栏"), isPresented: $confirmSubmit, titleVisibility: .visible) {
                Button(L("提交审核")) { Task { await submitLetter() } }
            } message: {
                Text(L("将发送信件正文供人工审核，精选后会匿名公开。请确认正文不含可识别个人身份的信息。"))
            }
            .confirmationDialog(L("撤回公告栏投稿"), isPresented: $confirmWithdraw, titleVisibility: .visible) {
                Button(L("撤回公告栏投稿"), role: .destructive) { Task { await withdrawLetter() } }
            }
            .confirmationDialog(avatarActionTitle, isPresented: $confirmAvatarShare, titleVisibility: .visible) {
                Button(avatarActionTitle) { Task { await changeAvatarSharing(true) } }
            } message: {
                Text(L("将当前已通过审核的头像与这封信一起公开。更换头像后需要重新确认。"))
            }
            .task(id: letter.id) { await refreshSubmission() }
    }

    private func refreshSubmission() async {
        await perform {
            let response = try await LetterBoardClient.status(letter.id)
            guard !Task.isCancelled else { return }
            status = response
            let submitted = response.status != "none"
            if submitted != (store.garden?.letters.first(where: { $0.id == letter.id })?.boardSubmitted == true) {
                try store.markLetterSubmission(letter.id, submitted: submitted)
            }
        }
    }

    private func submitLetter() async {
        await perform {
            try store.markLetterSubmission(letter.id, submitted: true)
            status = nil
            status = try await LetterBoardClient.submit(letter)
        }
    }

    private func withdrawLetter() async {
        await perform {
            try await LetterBoardClient.withdraw(letter.id)
            try store.markLetterSubmission(letter.id, submitted: false)
            status = LetterBoardStatus(status: "none", reason: nil)
        }
    }

    private func changeAvatarSharing(_ share: Bool) async {
        await perform {
            if share {
                let data = try await ParkClient.request("GET", path: "photo", cachePolicy: .reloadIgnoringLocalCacheData)
                let review = try JSONDecoder().decode(PhotoReview.self, from: data)
                guard review.status == "approved" else {
                    throw MemorialError(message: review.message)
                }
            }
            status = try await LetterBoardClient.shareAvatar(letter.id, share: share)
        }
    }

    private func removeLetter() async {
        await perform {
            if hasSubmission { try await LetterBoardClient.withdraw(letter.id) }
            store.update { $0.letters.removeAll { $0.id == letter.id } }
            if store.garden?.letters.contains(where: { $0.id == letter.id }) == false { dismiss() }
        }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        boardError = nil
        defer { busy = false }
        do { try await operation() }
        catch { boardError = error.localizedDescription }
    }
}

struct BoardLetter: Decodable, Identifiable {
    let id: String
    let text: String
    let author: String
    let publishedAt: Date
    let hasAvatar: Bool?

    var avatarURL: URL? {
        guard hasAvatar == true else { return nil }
        return URL(string: "https://www.cjym123.cn:8066/api/petmemorial/letters/\(id)/avatar")
    }
}

struct LetterBoardStatus: Decodable {
    let status: String
    let reason: String?
    var avatarAttached: Bool? = nil
    var avatarAvailable: Bool? = nil

    var message: String? {
        switch status {
        case "pending": L("信件已投稿，等待审核")
        case "published": L("信件已精选公开")
        case "rejected", "hidden": L("信件未在公告栏展示。{0}", reason ?? "")
        default: nil
        }
    }
}

enum LetterBoardClient {
    static func feed() async throws -> [BoardLetter] {
        let data = try await ParkClient.request("GET", path: "letters", cachePolicy: .reloadIgnoringLocalCacheData)
        return try MemorialCoding.decoder.decode([BoardLetter].self, from: data)
    }

    static func avatarData(at url: URL) async throws -> Data? {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.mimeType == "image/jpeg",
              !data.isEmpty,
              data.count <= 100_000 else { return nil }
        return data
    }
    static func plazaAvatars() async throws -> [Data] {
        let letters = try await feed()
        var authors = Set<String>()
        var urls: [URL] = []
        for letter in letters {
            guard let url = letter.avatarURL, authors.insert(letter.author).inserted else { continue }
            urls.append(url)
            if urls.count == 3 { break }
        }
        return await withTaskGroup(of: (Int, Data?).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    (index, try? await avatarData(at: url))
                }
            }
            var avatars = [Data?](repeating: nil, count: urls.count)
            for await (index, data) in group { avatars[index] = data }
            return avatars.compactMap { $0 }
        }
    }
    static func status(_ id: String) async throws -> LetterBoardStatus {
        try JSONDecoder().decode(LetterBoardStatus.self, from: await ParkClient.request("GET", path: "letters/mine/\(id)"))
    }
    static func submit(_ letter: MemoryLetter) async throws -> LetterBoardStatus {
        struct Submission: Encodable { let text: String; let consent = true }
        let data = try JSONEncoder().encode(Submission(text: letter.text))
        return try JSONDecoder().decode(LetterBoardStatus.self, from: await ParkClient.request("PUT", body: data, path: "letters/mine/\(letter.id)"))
    }
    static func withdraw(_ id: String) async throws {
        _ = try await ParkClient.request("DELETE", path: "letters/mine/\(id)")
    }
    static func shareAvatar(_ id: String, share: Bool) async throws -> LetterBoardStatus {
        let body = try JSONEncoder().encode(["share": share])
        let data = try await ParkClient.request("PUT", body: body, path: "letters/mine/\(id)/avatar")
        return try JSONDecoder().decode(LetterBoardStatus.self, from: data)
    }
    static func withdrawAll() async throws {
        _ = try await ParkClient.request("DELETE", path: "letters/mine")
    }
    static func report(_ id: String) async throws {
        _ = try await ParkClient.request("POST", path: "letters/\(id)/report")
    }
}

struct LetterBoardView: View {
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("letterBoardBlockedAuthors") private var blockedAuthors = ""
    @State private var letters: [BoardLetter] = []
    @State private var loading = true
    @State private var avatarRevision = 0
    @State private var failure: String?
    @State private var reportTarget: BoardLetter?
    @State private var feedback: String?

    private var blocked: Set<String> { Set(blockedAuthors.split(separator: ",").map(String.init)) }
    private var visibleLetters: [BoardLetter] { letters.filter { !blocked.contains($0.author) } }

    var body: some View {
        if embedded { board }
        else { NavigationStack { board } }
    }

    private var board: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    Image(systemName: "envelope.open")
                        .font(.system(size: 26, weight: .light))
                        .frame(width: 56, height: 56)
                        .background(.white.opacity(0.13), in: Circle())
                    Text(TownPlace.board.detail)
                        .font(.system(.title2, design: .serif, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.white)
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.green, in: RoundedRectangle(cornerRadius: 22))

                if loading && letters.isEmpty { ProgressView().frame(maxWidth: .infinity).padding(28) }
                else if let failure {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(failure).font(.subheadline)
                        Button(L("重试")) { Task { await reload() } }
                    }.padding(16)
                } else if visibleLetters.isEmpty {
                    Label(L("暂无精选信件"), systemImage: "envelope")
                        .foregroundStyle(Palette.muted).frame(maxWidth: .infinity).padding(28)
                }

                LazyVStack(spacing: 14) {
                    ForEach(visibleLetters) { letter in letterCard(letter) }
                }
            }.padding(20)
        }
        .background(Palette.cream)
        .navigationTitle(TownPlace.board.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded { ToolbarItem(placement: .cancellationAction) { Button(L("关闭")) { dismiss() } } }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button(L("刷新")) { Task { await reload() } }
                    if !blocked.isEmpty { Button(L("取消屏蔽所有作者")) { blockedAuthors = "" } }
                } label: { Image(systemName: "ellipsis.circle").accessibilityLabel(TownPlace.board.title) }
            }
        }
        .task { await reload() }
        .refreshable { await reload() }
        .confirmationDialog(L("举报信件"), isPresented: Binding(get: { reportTarget != nil }, set: { if !$0 { reportTarget = nil } }), titleVisibility: .visible, presenting: reportTarget) { letter in
            Button(L("举报信件"), role: .destructive) { Task { await report(letter) } }
        }
        .alert(L("温馨提示"), isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })) {
            Button(L("知道了"), role: .cancel) { feedback = nil }
        } message: { Text(feedback ?? "") }
    }

    private func letterCard(_ letter: BoardLetter) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                BoardPetAvatar(url: letter.avatarURL, size: 40)
                    .id(avatarRevision)
                Text(letter.publishedAt, style: .date).font(.caption).foregroundStyle(Palette.muted)
                Spacer()
                Menu {
                    Button(L("举报信件"), role: .destructive) { reportTarget = letter }
                    Button(L("屏蔽这位作者"), role: .destructive) {
                        blockedAuthors = blocked.union([letter.author]).sorted().joined(separator: ",")
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 36).accessibilityLabel(L("信件选项")) }
            }
            NavigationLink {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 12) {
                            BoardPetAvatar(url: letter.avatarURL, size: 56)
                            Text(letter.publishedAt, style: .date).font(.caption).foregroundStyle(Palette.muted)
                        }
                        LetterReadAloudButton(text: letter.text)
                        Text(verbatim: letter.text)
                            .font(.system(.body, design: .serif)).lineSpacing(8).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(24)
                }
                .background(Palette.cream)
                .navigationTitle(L("一封想念")).navigationBarTitleDisplayMode(.inline)
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: letter.text).font(.system(.body, design: .serif)).lineSpacing(6).lineLimit(4)
                    Label(L("阅读全文"), systemImage: "arrow.forward").font(.caption.weight(.semibold)).foregroundStyle(Palette.green)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 18))
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            let refreshedLetters = try await LetterBoardClient.feed()
            guard !Task.isCancelled else { return }
            letters = refreshedLetters
            avatarRevision += 1
            failure = nil
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    private func report(_ letter: BoardLetter) async {
        do {
            try await LetterBoardClient.report(letter.id)
            feedback = L("已收到举报")
        } catch { feedback = error.localizedDescription }
    }
}

private struct LetterReadAloudButton: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var speech = LetterSpeechPlayer()
    let text: String

    var body: some View {
        Button {
            if speech.isReading {
                speech.stop()
            } else {
                speech.read(text)
            }
        } label: {
            Label(speech.isReading ? L("停止朗读") : L("朗读信件"),
                  systemImage: speech.isReading ? "stop.fill" : "speaker.wave.2.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.green)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Palette.cream, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("letterReadAloud")
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .onDisappear { speech.stop() }
        .onChange(of: text) { _ in speech.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { speech.stop() }
        }
    }
}

@MainActor
private final class LetterSpeechPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isReading = false
    private let synthesizer = AVSpeechSynthesizer()
    private var currentUtterance: AVSpeechUtterance?

    override init() {
        super.init()
        synthesizer.usesApplicationAudioSession = false
        synthesizer.delegate = self
    }

    func read(_ text: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.voice(for: text)
        currentUtterance = utterance
        isReading = true
        synthesizer.speak(utterance)
    }

    func stop() {
        guard currentUtterance != nil else { return }
        currentUtterance = nil
        isReading = false
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    private nonisolated func finish(_ utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance === utterance else { return }
            self.currentUtterance = nil
            self.isReading = false
        }
    }

    private static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
            ?? Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        let locale: String
        switch language {
        case "zh-Hans": locale = "zh-CN"
        case "zh-Hant": locale = "zh-TW"
        case "zh-Hant-HK": locale = "zh-HK"
        default: locale = language
        }

        let systemVoice = AVSpeechSynthesisVoice(language: locale)
        if systemVoice?.gender == .female { return systemVoice }

        let languageCode = locale.split(separator: "-").first
        let matchingVoices = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.gender == .female && $0.language.split(separator: "-").first == languageCode
        }
        let preferredLocale = systemVoice?.language ?? locale
        return matchingVoices.first { $0.language == preferredLocale && $0.quality == .default }
            ?? matchingVoices.first { $0.language == preferredLocale }
            ?? matchingVoices.first
            ?? systemVoice
    }
}

private struct BoardPetAvatar: View {
    let url: URL?
    let size: CGFloat
    @State private var photo: UIImage?

    var body: some View {
        Circle().fill(Palette.cream)
            .frame(width: size, height: size)
            .overlay {
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill()
                        .frame(width: size, height: size)
                } else { placeholder }
            }
            .clipShape(Circle())
            .accessibilityHidden(true)
            .task(id: url) {
                photo = nil
                guard let url, let data = try? await LetterBoardClient.avatarData(at: url),
                      !Task.isCancelled else { return }
                photo = UIImage(data: data)
            }
    }

    private var placeholder: some View {
        Image(systemName: "pawprint.fill").font(.system(size: size * 0.43)).foregroundStyle(Palette.green)
    }
}
