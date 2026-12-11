import Foundation

struct MemoryPhoto: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var imageBase64: String
    var caption: String
    var createdAt = Date()
    var localImageID: UUID?
    var imageFileURL: URL? = nil

    private enum CodingKeys: String, CodingKey {
        case id, imageBase64, caption, createdAt, localImageID
    }

    var imageData: Data? {
        if let imageFileURL { return try? Data(contentsOf: imageFileURL) }
        guard !imageBase64.isEmpty else { return nil }
        return Data(base64Encoded: imageBase64)
    }

    func uploadCopy() throws -> Self {
        guard let imageData, !imageData.isEmpty else {
            throw MemorialError(message: L("这张照片无法读取，请换一张。"))
        }
        return Self(id: id, imageBase64: imageData.base64EncodedString(), caption: caption, createdAt: createdAt)
    }
}
struct MemoryPhotoCaption: Codable, Identifiable, Equatable {
    var id: String
    var caption: String
    var createdAt: Date

    init(_ photo: MemoryPhoto) {
        id = photo.id
        caption = photo.caption
        createdAt = photo.createdAt
    }
}
struct MemoryLetter: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var text: String
    var createdAt = Date()
    var boardSubmitted: Bool?
}
struct MemorialGarden: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var name: String
    var species: String
    var story: String
    var birthday: Date?
    var memorialDate: Date?
    var plotIndex: Int?
    var theme = "sage"
    var flowerCount = 0
    var candleCount = 0
    var createdAt = Date()
    var photos: [MemoryPhoto] = []
    var archivedPhotoCaptions: [MemoryPhotoCaption]?
    var letters: [MemoryLetter] = []
    var daysTogetherInMemory: Int {
        max(0, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: memorialDate ?? createdAt), to: Calendar.current.startOfDay(for: Date())).day ?? 0)
    }
}
struct BackupEnvelope: Codable {
    var version: Int
    var garden: MemorialGarden
}
struct SavedState: Codable {
    var accountId: String?
    var garden: MemorialGarden?
    var version = 0
    var cloudEnabled = false
    var lastBackup: Date?
    var avatarSubmitted: Bool?
    var hasUnbackedChanges: Bool?
}
enum MemorialCoding {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
