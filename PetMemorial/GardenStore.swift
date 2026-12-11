import SwiftUI
import UIKit
import ImageIO

@MainActor
final class GardenStore: ObservableObject {
    @Published private(set) var state = SavedState()
    @Published private(set) var isSyncing = false
    @Published var notice: String?
    @Published var error: String?
    private var revision = 0
    private var pendingSync = false
    private var canWrite = true
    private let client: BackupClient
    private var file: URL
    var garden: MemorialGarden? { state.garden }
    init(fileURL: URL? = nil, client: BackupClient = BackupClient()) {
        self.client = client
        let dir = fileURL?.deletingLastPathComponent() ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PetMemorial", isDirectory: true)
        let account = fileURL == nil ? (try? AccountVault.read()) : nil
        file = fileURL ?? dir.appendingPathComponent(account.map { "account-\($0.userId).json" } ?? "garden.json")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                state = try Self.readState(from: file)
                if account == nil && state.accountId != nil {
                    state = SavedState()
                } else if state.garden?.photos.contains(where: { !$0.imageBase64.isEmpty }) == true {
                    persist()
                }
            }
        } catch {
            canWrite = false
            self.error = L("本机资料读取失败。为保护原有记录，暂不覆盖，请保留应用并联系支持。")
        }
    }
    func setGarden(_ garden: MemorialGarden) {
        guard canWrite else { return }
        do { try saveGarden(garden) }
        catch { self.error = L("本机保存失败，请检查设备存储空间后重试。") }
    }
    private func saveGarden(_ garden: MemorialGarden) throws {
        var next = state
        next.garden = garden
        next.hasUnbackedChanges = true
        try commit(next)
        revision += 1
        if state.cloudEnabled { Task { await backup() } }
    }
    func update(_ edit: (inout MemorialGarden) -> Void) {
        guard var garden = garden else { return }
        edit(&garden)
        setGarden(garden)
    }
    func addPhoto(data: Data, caption: String) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw MemorialError(message: L("这张照片无法读取，请换一张。")) }
        try addPhoto(source: source, caption: caption)
    }
    func addPhoto(file: URL, caption: String) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw MemorialError(message: L("这张照片无法读取，请换一张。")) }
        try addPhoto(source: source, caption: caption)
    }
    private func addPhoto(source: CGImageSource, caption: String) throws {
        guard canWrite, var garden else {
            throw MemorialError(message: L("本机保存失败，请检查设备存储空间后重试。"))
        }
        for edge in [900, 600, 400, 240] {
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge
            ] as CFDictionary) else { break }
            let image = UIImage(cgImage: thumbnail)
            for quality in [0.7, 0.55, 0.4, 0.25, 0.12] {
                if let encoded = image.jpegData(compressionQuality: quality), encoded.count <= 145_000 {
                    garden.photos.append(MemoryPhoto(imageBase64: encoded.base64EncodedString(), caption: String(caption.prefix(80))))
                    do { try saveGarden(garden) }
                    catch { throw MemorialError(message: L("本机保存失败，请检查设备存储空间后重试。")) }
                    return
                }
            }
        }
        throw MemorialError(message: L("这张照片无法读取，请换一张。"))
    }
    func addLetter(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 2000, (garden?.letters.count ?? 0) < 100 else { error = L("信件需为 1–2000 字，最多保存 100 封。"); return }
        update { $0.letters.insert(MemoryLetter(text: value), at: 0) }
    }
    func markLetterSubmission(_ id: String, submitted: Bool) throws {
        guard let garden, let index = garden.letters.firstIndex(where: { $0.id == id }), canWrite else {
            throw MemorialError(message: L("本机保存失败，请检查设备存储空间后重试。"))
        }
        var updated = garden
        updated.letters[index].boardSubmitted = submitted ? true : nil
        try saveGarden(updated)
    }
    func offerFlower() { update { $0.flowerCount = min(9999, $0.flowerCount + 1) }; notice = L("一束花，替你说想念。") }
    func lightCandle() { update { $0.candleCount = min(9999, $0.candleCount + 1) }; notice = L("留一盏灯，温暖这份记忆。") }
    func enableCloud() async {
        state.cloudEnabled = true
        persist()
        await backup()
    }
    func backup() async {
        guard state.cloudEnabled, garden != nil, canWrite else { return }
        pendingSync = true
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            let key = try BackupKey.read()
            while pendingSync, let snapshot = garden {
                pendingSync = false
                let sentRevision = revision
                let body = try client.backupBody(BackupEnvelope(version: state.version, garden: snapshot))
                let version = try await client.save(body, key: key)
                state.version = version
                state.lastBackup = Date()
                state.hasUnbackedChanges = revision != sentRevision
                persist()
                if revision != sentRevision { pendingSync = true }
            }
        } catch { pendingSync = false; self.error = error.localizedDescription }
    }
    func deleteGarden() async {
        guard !isSyncing, canWrite else { return }
        isSyncing = true
        defer { isSyncing = false }
        do {
            if state.cloudEnabled || state.accountId != nil || garden?.letters.contains(where: { $0.boardSubmitted == true }) == true {
                try await LetterBoardClient.withdrawAll()
            }
            if state.garden?.plotIndex != nil { _ = try await ParkClient.request("DELETE") }
            if state.cloudEnabled { _ = try await client.request(method: "DELETE", key: BackupKey.read()) }
            else if state.avatarSubmitted == true { _ = try await ParkClient.request("DELETE",path:"photo") }
            try commit(SavedState(accountId:state.accountId))
            revision += 1
            notice = L("本机纪念资料及已开启的云备份已删除。")
        } catch { self.error = L("删除未完成，资料仍保留。{0}", error.localizedDescription) }
    }
    func noteAvatarSubmission() {
        state.avatarSubmitted = true
        persist()
    }
    static func restoredAccountState(from backup: BackupEnvelope, cached: SavedState) throws -> SavedState {
        if let localGarden = cached.garden {
            guard backup.version > cached.version else { return cached }
            // Older manifests don't record whether a local edit was uploaded.
            let pendingChanges = cached.hasUnbackedChanges ?? true
            if pendingChanges {
                throw MemorialError(message: L("云端有更新，本机也有尚未确认备份的改动，已保留本机资料。"))
            }
            if localGarden.id != backup.garden.id {
                throw MemorialError(message: L("云端花园与本机花园不同，已保留本机资料。"))
            }
        }

        var restored = cloudGarden(backup.garden)
        if let local = cached.garden {
            let remoteIDs = Set(restored.photos.map(\.id))
            let localPhotos = Dictionary(local.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            restored.photos = restored.photos.map { cloudPhoto in
                guard var localPhoto = localPhotos[cloudPhoto.id], localPhoto.imageData != nil else { return cloudPhoto }
                localPhoto.caption = cloudPhoto.caption
                return localPhoto
            } + local.photos.filter { !remoteIDs.contains($0.id) }
        }
        var next = cached
        next.garden = restored
        next.version = backup.version
        next.cloudEnabled = true
        next.hasUnbackedChanges = false
        return next
    }

    func activateAccount(_ session: AccountSession, adoptGuest: Bool) async throws {
        guard !isSyncing,canWrite else { throw MemorialError(message:L("正在保存资料，请稍后重试")) }
        isSyncing=true; defer { isSyncing=false }
        let directory=file.deletingLastPathComponent()
        let nextFile=directory.appendingPathComponent("account-\(session.userId).json")
        var next: SavedState
        var restoreError: String?
        if adoptGuest && state.accountId == nil {
            // Prefer guest edits if a previous adoption was interrupted after writing the account copy.
            next = state
        } else {
            let cached = FileManager.default.fileExists(atPath: nextFile.path)
                ? try Self.readState(from: nextFile) : SavedState()
            next = cached
            do {
                let backup = try await client.load(key: BackupKey.read(), accountToken: session.token)
                next = try Self.restoredAccountState(from: backup, cached: cached)
            } catch let error as MemorialError where error.status == 404 {
                next.version = 0
                next.lastBackup = nil
            } catch {
                guard cached.garden != nil else { throw error }
                restoreError = error.localizedDescription
            }
        }
        next.accountId=session.userId
        next = try Self.writeState(next, to: nextFile)
        let guestFile=directory.appendingPathComponent("garden.json")
        let originalGuest=try? Data(contentsOf:guestFile)
        if adoptGuest {
            var marker=SavedState();marker.accountId=session.userId
            try MemorialCoding.encoder.encode(marker).write(to:guestFile,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        }
        do { try AccountVault.save(session) }
        catch {
            if adoptGuest,let originalGuest { try? originalGuest.write(to:guestFile,options:.atomic) }
            throw error
        }
        if adoptGuest && file == guestFile {
            Self.removePhotos(Self.photoFiles(in: state))
        }
        file=nextFile;state=next;revision+=1;pendingSync=false;error=restoreError
        notice=adoptGuest ? L("已登录，本机纪念资料和碑位已关联账号") : L("已进入账号的纪念花园；游客资料保持独立")
    }
    func requestAccountDeletion(_ session: AccountSession, code: String, requestID: String) async throws {
        guard !isSyncing else { throw MemorialError(message: L("正在保存资料，请稍后重试")) }
        isSyncing = true
        defer { isSyncing = false }
        try await AccountAPI().deleteAccount(session, code: code, requestID: requestID)
    }

    func finishAccountDeletion(_ session: AccountSession) throws {
        let accountFile = file.deletingLastPathComponent().appendingPathComponent("account-\(session.userId).json")
        let photos = Self.photoDirectory(for: accountFile)
        do {
            for path in [photos, accountFile] where FileManager.default.fileExists(atPath: path.path) {
                try FileManager.default.removeItem(at: path)
            }
            let defaults = UserDefaults.standard
            let reminderPrefix = "memorial.reminders.\(session.userId)."
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(reminderPrefix) {
                defaults.removeObject(forKey: key)
            }
            try switchToGuest(notice: L("账号已注销"))
        } catch {
            throw MemorialError(message: L("账号已注销，本机清理未完成，请解锁设备后重试。"))
        }
    }

    func deactivateAccount() throws {
        guard !isSyncing,canWrite else { throw MemorialError(message:L("资料正在同步，请稍后退出")) }
        try switchToGuest(notice: L("已退出账号，账号资料仍然保留"))
    }

    private func switchToGuest(notice: String) throws {
        let guestFile=file.deletingLastPathComponent().appendingPathComponent("garden.json")
        var guest=FileManager.default.fileExists(atPath:guestFile.path) ? try Self.readState(from:guestFile) : SavedState()
        if guest.accountId != nil {
            // Bound capability keys must never be reused by the logged-out guest.
            let newKey=(UUID().uuidString+UUID().uuidString).replacingOccurrences(of:"-",with:"").lowercased()
            try BackupKey.write(newKey)
            guest=SavedState()
            try MemorialCoding.encoder.encode(guest).write(to:guestFile,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        }
        try AccountVault.clear()
        file = guestFile
        state = guest
        canWrite = true
        revision += 1
        pendingSync = false
        error = nil
        self.notice = notice
    }
    private func persist() {
        do { try commit(state) }
        catch { self.error = L("本机保存失败，请检查设备存储空间后重试。") }
    }

    private func commit(_ next: SavedState) throws {
        let saved = try Self.writeState(next, to: file)
        let obsolete = Self.photoFiles(in: state).subtracting(Self.photoFiles(in: saved))
        state = saved
        Self.removePhotos(obsolete)
    }

    private static func cloudGarden(_ garden: MemorialGarden) -> MemorialGarden {
        var result = garden
        for index in result.photos.indices {
            result.photos[index].localImageID = nil
            result.photos[index].imageFileURL = nil
        }
        return result
    }

    private static func readState(from file: URL) throws -> SavedState {
        var saved = try MemorialCoding.decoder.decode(SavedState.self, from: Data(contentsOf: file))
        if var garden = saved.garden {
            for index in garden.photos.indices {
                guard let id = garden.photos[index].localImageID else { continue }
                garden.photos[index].imageFileURL = photoURL(id, for: file)
            }
            saved.garden = garden
        }
        return saved
    }

    private static func writeState(_ proposed: SavedState, to file: URL) throws -> SavedState {
        var saved = proposed
        var created: [URL] = []
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        do {
            if var garden = saved.garden {
                for index in garden.photos.indices {
                    var photo = garden.photos[index]
                    let id = photo.localImageID ?? UUID()
                    let destination = photoURL(id, for: file)
                    if photo.imageFileURL == destination && photo.imageBase64.isEmpty { continue }
                    // Keep unrecognized legacy data in the manifest so a failed migration cannot erase it.
                    if !FileManager.default.fileExists(atPath: destination.path) {
                        guard let image = photo.imageData, !image.isEmpty else {
                            if photo.imageFileURL != nil {
                                throw MemorialError(message: L("这张照片无法读取，请换一张。"))
                            }
                            continue
                        }
                        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try image.write(to: destination, options: options)
                        created.append(destination)
                    }
                    photo.localImageID = id
                    photo.imageFileURL = destination
                    photo.imageBase64 = ""
                    garden.photos[index] = photo
                }
                saved.garden = garden
            }
            try MemorialCoding.encoder.encode(saved).write(to: file, options: options)
            return saved
        } catch {
            removePhotos(created)
            throw error
        }
    }

    private static func photoURL(_ id: UUID, for file: URL) -> URL {
        photoDirectory(for: file).appendingPathComponent(id.uuidString + ".jpg", isDirectory: false)
    }

    private static func photoDirectory(for file: URL) -> URL {
        file.deletingLastPathComponent()
            .appendingPathComponent(file.deletingPathExtension().lastPathComponent + "-photos", isDirectory: true)
    }

    private static func photoFiles(in state: SavedState) -> Set<URL> {
        Set(state.garden?.photos.compactMap(\.imageFileURL) ?? [])
    }

    private static func removePhotos(_ files: some Sequence<URL>) {
        for file in files { try? FileManager.default.removeItem(at: file) }
    }
}
