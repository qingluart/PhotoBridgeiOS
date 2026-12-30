import Foundation
import Photos
import AppKit

// 1x1 透明 PNG，仅用于联调时返回真实二进制图片数据
let samplePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==") ?? Data()

final class MockPhotoLibraryService: PhotoLibraryServing, @unchecked Sendable {
    private let lock = NSLock()
    private var assets: [String: PhotoDTO] = [:]
    private var albums: [String: (name: String, assetIds: [String])] = [:]
    private let order: [String]

    init() {
        let now = Date()
        var ids: [String] = []
        for i in 1...8 {
            // 故意使用含 "/" 的 ID，验证 URL 编码 / 解码链路
            let id = "MOCK/2026/\(String(format: "%03d", i))"
            ids.append(id)
            assets[id] = PhotoDTO(
                id: id,
                filename: "作品_\(i).jpg",
                creationDate: PBUtils.isoString(now.addingTimeInterval(Double(-i) * 86400)),
                modificationDate: PBUtils.isoString(now),
                mediaType: "image",
                mediaSubtype: 0,
                pixelWidth: 3024,
                pixelHeight: 4032,
                duration: 0,
                isFavorite: i == 1,
                isHidden: false,
                latitude: 30.2741,
                longitude: 120.1551,
                thumbnailURL: "/api/v1/photos/\(PBUtils.pathEncode(id))/image?size=thumbnail",
                mediumURL: "/api/v1/photos/\(PBUtils.pathEncode(id))/image?size=medium",
                originalURL: "/api/v1/photos/\(PBUtils.pathEncode(id))/image?size=original"
            )
        }
        order = ids
        albums["ALBUM/SOURCE"] = (name: "原始相簿", assetIds: Array(ids.prefix(4)))
        albums["ALBUM/TARGET"] = (name: "2026春季班作品", assetIds: [])
    }

    var authorizationStatus: PHAuthorizationStatus { .authorized }
    var canReadPhotos: Bool { true }
    var canWriteAlbums: Bool { true }
    func statusDescription(_ status: PHAuthorizationStatus? = nil) -> String { "完整访问（联调模拟数据）" }
    func requestAuthorization() async -> PHAuthorizationStatus { .authorized }

    func counts() -> (photos: Int, videos: Int, albums: Int) {
        lock.lock(); defer { lock.unlock() }
        return (assets.count, 0, albums.count)
    }

    func fetchPhotos(limit: Int, offset: Int, albumId: String?, startDate: Date?, endDate: Date?, mediaType: String?) throws -> PhotoListResponse {
        lock.lock(); defer { lock.unlock() }
        var candidates: [PhotoDTO]
        if let albumId = albumId, !albumId.isEmpty {
            guard let album = albums[albumId] else { throw APIError.notFound("相簿不存在：\(albumId)") }
            candidates = album.assetIds.compactMap { assets[$0] }
        } else {
            candidates = order.compactMap { assets[$0] }
        }
        if let mediaType = mediaType?.lowercased(), mediaType != "image" {
            candidates = candidates.filter { $0.mediaType == mediaType }
        }
        if let startDate = startDate {
            candidates = candidates.filter { p in
                guard let s = p.creationDate, let d = PBUtils.isoFormatter.date(from: s) else { return false }
                return d >= startDate
            }
        }
        if let endDate = endDate {
            candidates = candidates.filter { p in
                guard let s = p.creationDate, let d = PBUtils.isoFormatter.date(from: s) else { return false }
                return d <= endDate
            }
        }
        let safeLimit = max(1, min(limit, 200))
        let start = min(max(0, offset), candidates.count)
        let end = min(start + safeLimit, candidates.count)
        return PhotoListResponse(total: candidates.count, limit: safeLimit, offset: offset,
                                 hasMore: end < candidates.count, items: Array(candidates[start..<end]))
    }

    func photoDTO(withIdentifier id: String) throws -> PhotoDTO {
        lock.lock(); defer { lock.unlock() }
        guard let p = assets[id] else { throw APIError.notFound("照片不存在：\(id)") }
        return p
    }

    func imageData(for assetId: String, size: ImageSize) async throws -> (data: Data, mimeType: String) {
        _ = try photoDTO(withIdentifier: assetId)
        return (samplePNG, "image/png")
    }

    func userAlbumDTOs() -> [AlbumDTO] {
        lock.lock(); defer { lock.unlock() }
        return albums.keys.sorted().compactMap { albumDTOLocked($0) }
    }

    func albumDTO(withIdentifier id: String) -> AlbumDTO? {
        lock.lock(); defer { lock.unlock() }
        return albumDTOLocked(id)
    }

    private func albumDTOLocked(_ id: String) -> AlbumDTO? {
        guard let album = albums[id] else { return nil }
        return AlbumDTO(id: id, name: album.name, assetCount: album.assetIds.count,
                        creationDate: PBUtils.isoString(Date()), startDate: nil, endDate: nil, isUserAlbum: true)
    }

    func createAlbum(name: String, ifExists: Bool) async throws -> AlbumMutationResponse {
        try createAlbumSync(name: name)
    }

    private func createAlbumSync(name: String) throws -> AlbumMutationResponse {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIError.badRequest("相簿名称不能为空") }
        lock.lock(); defer { lock.unlock() }
        if let existing = albums.first(where: { $0.value.name == trimmed }) {
            return AlbumMutationResponse(album: albumDTOLocked(existing.key)!, created: false)
        }
        let id = "ALBUM/\(PBUtils.randomToken(byteCount: 4))"
        albums[id] = (name: trimmed, assetIds: [])
        return AlbumMutationResponse(album: albumDTOLocked(id)!, created: true)
    }

    func deleteAlbum(albumId: String) async throws {
        try deleteAlbumSync(albumId: albumId)
    }

    private func deleteAlbumSync(albumId: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard albums.removeValue(forKey: albumId) != nil else { throw APIError.notFound("相簿不存在：\(albumId)") }
    }

    func moveAssets(_ assetIds: [String], toAlbum albumId: String, removeFromAlbumIds: [String]) async throws -> MovePhotosResponse {
        try moveAssetsSync(assetIds, toAlbum: albumId, removeFromAlbumIds: removeFromAlbumIds)
    }

    private func moveAssetsSync(_ assetIds: [String], toAlbum albumId: String, removeFromAlbumIds: [String]) throws -> MovePhotosResponse {
        lock.lock(); defer { lock.unlock() }
        guard var target = albums[albumId] else { throw APIError.notFound("目标相簿不存在：\(albumId)") }
        let valid = assetIds.filter { assets[$0] != nil }
        for id in valid where !target.assetIds.contains(id) { target.assetIds.append(id) }
        albums[albumId] = target
        var removed: [String: Int] = [:]
        for sourceId in Set(removeFromAlbumIds).subtracting([albumId]) {
            guard var source = albums[sourceId] else { continue }
            let before = source.assetIds.count
            source.assetIds.removeAll { valid.contains($0) }
            removed[sourceId] = before - source.assetIds.count
            albums[sourceId] = source
        }
        return MovePhotosResponse(album: albumDTOLocked(albumId)!, requested: assetIds.count,
                                  addedToAlbum: valid.count, removedFromAlbums: removed,
                                  note: "联调模拟：加入目标相簿并从指定来源相簿移除，原图保留。")
    }

    func removeAssets(_ assetIds: [String], fromAlbum albumId: String) async throws {
        try removeAssetsSync(assetIds, fromAlbum: albumId)
    }

    private func removeAssetsSync(_ assetIds: [String], fromAlbum albumId: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard var album = albums[albumId] else { throw APIError.notFound("相簿不存在：\(albumId)") }
        album.assetIds.removeAll { assetIds.contains($0) }
        albums[albumId] = album
    }
}

// MARK: - 启动

let args = CommandLine.arguments
let useMock = args.contains("--mock") || ProcessInfo.processInfo.environment["PHOTOBRIDGE_MODE"] == "mock"
let port = UInt16(ProcessInfo.processInfo.environment["PHOTOBRIDGE_PORT"] ?? "8088") ?? 8088
let required = (ProcessInfo.processInfo.environment["PHOTOBRIDGE_TOKEN_REQUIRED"] ?? "0") == "1"
let token = ProcessInfo.processInfo.environment["PHOTOBRIDGE_TOKEN"] ?? PBUtils.randomToken()

let service: any PhotoLibraryServing = useMock ? MockPhotoLibraryService() : PhotoLibraryService()
let router = APIRouter(
    photos: service,
    tokenProvider: { token },
    tokenRequiredProvider: { required },
    logHandler: { print($0) }
)
router.currentPort = port

let server = LANHTTPServer(
    port: port,
    bonjourName: "PhotoBridge-MacValidation",
    requestHandler: { await router.handle($0) },
    statusHandler: { status, urls in
        switch status {
        case .running:
            print("RUNNING urls=\(urls.joined(separator: ", ")) bonjour=_photobridge._tcp token=\(token) tokenRequired=\(required)")
        case .failed(let msg):
            print("FAILED: \(msg)")
        default:
            print("STATUS: \(status)")
        }
    }
)
router.currentLANURLs = LANAddress.ipv4Addresses().map { "http://\($0):\(port)" }
server.start()

signal(SIGINT) { _ in server.stop(); exit(0) }
signal(SIGTERM) { _ in server.stop(); exit(0) }
RunLoop.main.run()
