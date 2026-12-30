import Foundation
import Security

// MARK: - 通用工具

enum PBUtils {
    static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func isoString(_ date: Date?) -> String? {
        guard let date = date else { return nil }
        return isoFormatter.string(from: date)
    }

    /// PHAsset.localIdentifier 含有 "/" 等字符，作为 URL path 必须完整百分号编码。
    static func pathEncode(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func queryEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        allowed.remove(charactersIn: "+&=/?")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func randomToken(byteCount: Int = 16) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - API 错误

enum APIError: Error, CustomStringConvertible {
    case badRequest(String)
    case unauthorized
    case forbidden(String)
    case notFound(String)
    case unsupportedMediaType(String)
    case internalError(String)
    case serviceUnavailable(String)

    var statusCode: Int {
        switch self {
        case .badRequest: return 400
        case .unauthorized: return 401
        case .forbidden: return 403
        case .notFound: return 404
        case .unsupportedMediaType: return 415
        case .internalError: return 500
        case .serviceUnavailable: return 503
        }
    }

    var code: String {
        switch self {
        case .badRequest: return "BAD_REQUEST"
        case .unauthorized: return "UNAUTHORIZED"
        case .forbidden: return "FORBIDDEN"
        case .notFound: return "NOT_FOUND"
        case .unsupportedMediaType: return "UNSUPPORTED_MEDIA_TYPE"
        case .internalError: return "INTERNAL_ERROR"
        case .serviceUnavailable: return "SERVICE_UNAVAILABLE"
        }
    }

    var description: String {
        switch self {
        case .badRequest(let m), .forbidden(let m), .notFound(let m),
             .unsupportedMediaType(let m), .internalError(let m), .serviceUnavailable(let m):
            return m
        case .unauthorized:
            return "缺少或错误的 API Token，请检查 Authorization: Bearer <token> 或 X-API-Token"
        }
    }
}

// MARK: - 响应模型

struct HealthResponse: Codable {
    let status: String
    let service: String
    let version: String
    let timestamp: String
}

struct StatusResponse: Codable {
    let authorization: String
    let authorizationDetail: String
    let canReadPhotos: Bool
    let canWriteAlbums: Bool
    let photoCount: Int
    let videoCount: Int
    let albumCount: Int
    let serverPort: Int
    let lanURLs: [String]
    let bonjourService: String
    let tokenRequired: Bool
    let platform: String
}

struct PhotoDTO: Codable {
    let id: String
    let filename: String
    let creationDate: String?
    let modificationDate: String?
    let mediaType: String
    let mediaSubtype: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: Double
    let isFavorite: Bool
    let isHidden: Bool
    let latitude: Double?
    let longitude: Double?
    let thumbnailURL: String
    let mediumURL: String
    let originalURL: String
}

struct PhotoListResponse: Codable {
    let total: Int
    let limit: Int
    let offset: Int
    let hasMore: Bool
    let items: [PhotoDTO]
}

struct AlbumDTO: Codable {
    let id: String
    let name: String
    let assetCount: Int
    let creationDate: String?
    let startDate: String?
    let endDate: String?
    let isUserAlbum: Bool
}

struct AlbumListResponse: Codable {
    let total: Int
    let items: [AlbumDTO]
}

struct AlbumMutationResponse: Codable {
    let album: AlbumDTO
    let created: Bool
}

struct MovePhotosResponse: Codable {
    let album: AlbumDTO
    let requested: Int
    let addedToAlbum: Int
    let removedFromAlbums: [String: Int]
    let note: String
}

struct ErrorResponse: Codable {
    let error: String
    let code: String
}

// MARK: - 请求模型

struct CreateAlbumRequest: Codable {
    let name: String
    let ifExists: Bool?
}

struct MovePhotosRequest: Codable {
    let assetIds: [String]
    /// "move" = 加入目标相簿，并从 removeFromAlbumIds 指定的相簿移除；"copy" = 只加入目标相簿
    let mode: String?
    let removeFromAlbumIds: [String]?
}

struct RemovePhotosRequest: Codable {
    let assetIds: [String]
}
