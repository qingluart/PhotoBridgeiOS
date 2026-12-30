import Foundation
import Photos

/// 将 REST 请求路由到 PhotoLibraryService，统一处理鉴权、CORS、错误与日志。
final class APIRouter: @unchecked Sendable {
    private let photos: any PhotoLibraryServing
    var tokenProvider: @Sendable () -> String?
    var tokenRequiredProvider: @Sendable () -> Bool
    var logHandler: @Sendable (String) -> Void

    init(
        photos: any PhotoLibraryServing,
        tokenProvider: @escaping @Sendable () -> String?,
        tokenRequiredProvider: @escaping @Sendable () -> Bool,
        logHandler: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.photos = photos
        self.tokenProvider = tokenProvider
        self.tokenRequiredProvider = tokenRequiredProvider
        self.logHandler = logHandler
    }

    func handle(_ request: HTTPRequest) async -> HTTPResponse {
        let response: HTTPResponse
        do {
            if request.method == "OPTIONS" {
                response = .empty(status: 204)
            } else {
                try authorize(request)
                response = try await route(request)
            }
        } catch let error as APIError {
            response = .apiError(error)
        } catch {
            response = .apiError(.internalError(error.localizedDescription))
        }

        let stamp = PBUtils.isoFormatter.string(from: Date())
        logHandler("[\(stamp)] \(request.method) \(request.path) -> \(response.status)")
        return response
    }

    private func authorize(_ request: HTTPRequest) throws {
        guard tokenRequiredProvider() else { return }
        let openPath = request.path
        if openPath == "/" || openPath == "/console" || openPath == "/health" || openPath == "/api/v1/endpoints" {
            return
        }
        let expected = tokenProvider() ?? ""
        guard !expected.isEmpty else { return }
        let provided = request.headers["authorization"]?.hasPrefix("Bearer ") == true
            ? String(request.headers["authorization"]!.dropFirst(7)).trimmingCharacters(in: .whitespaces)
            : (request.headers["x-api-token"] ?? "")
        guard !provided.isEmpty, provided == expected else {
            throw APIError.unauthorized
        }
    }

    private func route(_ request: HTTPRequest) async throws -> HTTPResponse {
        let seg = request.pathSegments
        let method = request.method

        // 内置控制台与健康检查、接口清单不需要鉴权
        if (seg.isEmpty || seg == [""] || seg == ["console"]) && method == "GET" {
            return .html(ConsoleHTML.html)
        }
        if seg == ["health"] && method == "GET" {
            return .json(HealthResponse(
                status: "ok",
                service: "PhotoBridge",
                version: "1.0.0 (iOS 27)",
                timestamp: PBUtils.isoFormatter.string(from: Date())
            ))
        }
        if seg == ["api", "v1", "endpoints"] && method == "GET" {
            return .json(endpointCatalog)
        }
        if seg == ["api", "v1", "status"] && method == "GET" {
            let counts = photos.counts()
            let status = photos.authorizationStatus
            return .json(StatusResponse(
                authorization: authName(status),
                authorizationDetail: photos.statusDescription(status),
                canReadPhotos: photos.canReadPhotos,
                canWriteAlbums: photos.canWriteAlbums,
                photoCount: counts.photos,
                videoCount: counts.videos,
                albumCount: counts.albums,
                serverPort: Int(currentPort),
                lanURLs: currentLANURLs,
                bonjourService: "_photobridge._tcp",
                tokenRequired: tokenRequiredProvider(),
                platform: "iOS 27"
            ))
        }
        if seg == ["api", "v1", "permission", "request"] && method == "POST" {
            let status = await photos.requestAuthorization()
                return .json(PermissionResponse(authorization: authName(status), detail: photos.statusDescription(status)))
        }

        // 照片
        if seg == ["api", "v1", "photos"] && method == "GET" {
            let limit = Int(request.query["limit"] ?? "50") ?? 50
            let offset = Int(request.query["offset"] ?? "0") ?? 0
            let albumId = request.query["albumId"]
            let mediaType = request.query["mediaType"]
            let startDate = parseDate(request.query["startDate"])
            let endDate = parseDate(request.query["endDate"])
            let result = try photos.fetchPhotos(
                limit: limit, offset: offset, albumId: albumId,
                startDate: startDate, endDate: endDate, mediaType: mediaType
            )
            return try jsonResponse(result)
        }
        if seg.count == 4 && seg[0] == "api" && seg[1] == "v1" && seg[2] == "photos" && method == "GET" {
            return try jsonResponse(photos.photoDTO(withIdentifier: seg[3]))
        }
        if seg.count == 5 && seg[0] == "api" && seg[1] == "v1" && seg[2] == "photos" && seg[4] == "image" && method == "GET" {
            let size = ImageSize.parse(request.query["size"] ?? request.query["w"])
            let (data, mime) = try await photos.imageData(for: seg[3], size: size)
            return .data(data, mimeType: mime)
        }

        // 相簿
        if seg == ["api", "v1", "albums"] {
            switch method {
            case "GET":
                let items = photos.userAlbumDTOs()
                return try jsonResponse(AlbumListResponse(total: items.count, items: items))
            case "POST":
                let body = try request.decodeJSON(CreateAlbumRequest.self)
                let result = try await photos.createAlbum(name: body.name, ifExists: body.ifExists ?? true)
                return try jsonResponse(result, status: result.created ? 201 : 200)
            default:
                throw APIError.badRequest("不支持的方法：\(method)")
            }
        }
        if seg.count == 4 && seg[0] == "api" && seg[1] == "v1" && seg[2] == "albums" {
            let albumId = seg[3]
            switch method {
            case "GET":
                guard let album = photos.albumDTO(withIdentifier: albumId) else {
                    throw APIError.notFound("相簿不存在：\(albumId)")
                }
                return try jsonResponse(album)
            case "DELETE":
                try await photos.deleteAlbum(albumId: albumId)
                return .json(DeleteAlbumResponse(deleted: true, albumId: albumId))
            default:
                throw APIError.badRequest("不支持的方法：\(method)")
            }
        }
        if seg.count == 5 && seg[0] == "api" && seg[1] == "v1" && seg[2] == "albums" && seg[4] == "photos" {
            let albumId = seg[3]
            switch method {
            case "GET":
                let limit = Int(request.query["limit"] ?? "50") ?? 50
                let offset = Int(request.query["offset"] ?? "0") ?? 0
                let result = try photos.fetchPhotos(limit: limit, offset: offset, albumId: albumId, startDate: nil, endDate: nil, mediaType: nil)
                return try jsonResponse(result)
            case "POST":
                let body = try request.decodeJSON(MovePhotosRequest.self)
                let mode = (body.mode ?? "move").lowercased()
                let sources = mode == "move" ? (body.removeFromAlbumIds ?? []) : []
                let result = try await photos.moveAssets(body.assetIds, toAlbum: albumId, removeFromAlbumIds: sources)
                return try jsonResponse(result)
            case "DELETE":
                let body = try request.decodeJSON(RemovePhotosRequest.self)
                try await photos.removeAssets(body.assetIds, fromAlbum: albumId)
                return .json(RemovePhotosResponse(removed: body.assetIds.count, albumId: albumId))
            default:
                throw APIError.badRequest("不支持的方法：\(method)")
            }
        }

        throw APIError.notFound("未找到接口：\(method) \(request.path)")
    }

    // MARK: - 注入项（由 AppStore / MacValidation 设置）

    var currentPort: UInt16 = 8088
    var currentLANURLs: [String] = []

    // MARK: - 辅助

    private func jsonResponse<T: Encodable>(_ object: T, status: Int = 200) throws -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return .rawJSON(try encoder.encode(object), status: status)
    }

    private func authName(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .limited: return "limited"
        case .authorized: return "authorized"
        @unknown default: return "unknown"
        }
    }

    private func parseDate(_ value: String?) -> Date? {
        guard let value = value, !value.isEmpty else { return nil }
        if let time = Double(value) { return Date(timeIntervalSince1970: time) }
        let f = PBUtils.isoFormatter
        return f.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private var endpointCatalog: EndpointCatalogResponse {
        EndpointCatalogResponse(
            baseURL: "http://<局域网IP>:8088",
            auth: "Authorization: Bearer <token> 或 X-API-Token（可在 App 内关闭）",
            endpoints: [
                "GET /health",
                "GET /",
                "GET /api/v1/status",
                "GET /api/v1/endpoints",
                "GET /api/v1/photos?limit=50&offset=0&albumId=&mediaType=image&startDate=&endDate=",
                "GET /api/v1/photos/{id}",
                "GET /api/v1/photos/{id}/image?size=thumbnail|medium|original|w800",
                "GET /api/v1/albums",
                "POST /api/v1/albums  {\"name\":\"相簿名\",\"ifExists\":true}",
                "GET /api/v1/albums/{id}",
                "DELETE /api/v1/albums/{id}",
                "GET /api/v1/albums/{id}/photos?limit=50&offset=0",
                "POST /api/v1/albums/{id}/photos  {\"assetIds\":[\"...\"],\"mode\":\"move\",\"removeFromAlbumIds\":[\"...\"]}",
                "DELETE /api/v1/albums/{id}/photos  {\"assetIds\":[\"...\"]}",
                "POST /api/v1/permission/request"
            ],
            moveNote: "iOS Photos 不允许从「所有照片/相机胶卷」移除资源；move 语义=加入目标相簿 + 从指定来源相簿移除，原图永不删除。"
        )
    }
}

struct EndpointCatalogResponse: Codable {
    let baseURL: String
    let auth: String
    let endpoints: [String]
    let moveNote: String
}

struct PermissionResponse: Codable {
    let authorization: String
    let detail: String
}

struct DeleteAlbumResponse: Codable {
    let deleted: Bool
    let albumId: String
}

struct RemovePhotosResponse: Codable {
    let removed: Int
    let albumId: String
}
