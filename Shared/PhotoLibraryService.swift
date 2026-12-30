import Foundation
import Photos
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(UIKit)
typealias PBPlatformImage = UIImage
#else
typealias PBPlatformImage = NSImage
#endif

enum ImageSize: Equatable {
    case thumbnail
    case medium
    case original
    case width(Int)

    static func parse(_ value: String?) -> ImageSize {
        guard let value = value?.lowercased(), !value.isEmpty else { return .medium }
        switch value {
        case "thumb", "thumbnail", "small": return .thumbnail
        case "medium", "preview": return .medium
        case "original", "full", "raw": return .original
        default:
            if let w = Int(value), w > 0 { return .width(min(w, 4096)) }
            return .medium
        }
    }
}

/// 相册服务抽象，便于本机联调时使用内存实现验证完整 API 链路。
protocol PhotoLibraryServing: AnyObject {
    var authorizationStatus: PHAuthorizationStatus { get }
    var canReadPhotos: Bool { get }
    var canWriteAlbums: Bool { get }
    func statusDescription(_ status: PHAuthorizationStatus?) -> String
    func requestAuthorization() async -> PHAuthorizationStatus
    func counts() -> (photos: Int, videos: Int, albums: Int)
    func fetchPhotos(limit: Int, offset: Int, albumId: String?, startDate: Date?, endDate: Date?, mediaType: String?) throws -> PhotoListResponse
    func photoDTO(withIdentifier id: String) throws -> PhotoDTO
    func imageData(for assetId: String, size: ImageSize) async throws -> (data: Data, mimeType: String)
    func userAlbumDTOs() -> [AlbumDTO]
    func albumDTO(withIdentifier id: String) -> AlbumDTO?
    func createAlbum(name: String, ifExists: Bool) async throws -> AlbumMutationResponse
    func deleteAlbum(albumId: String) async throws
    func moveAssets(_ assetIds: [String], toAlbum albumId: String, removeFromAlbumIds: [String]) async throws -> MovePhotosResponse
    func removeAssets(_ assetIds: [String], fromAlbum albumId: String) async throws
}

/// 相册权限、照片读取、相簿创建与图片移动的核心服务。
/// 仅依赖 Photos / Foundation，可在 iOS 27 与 macOS 联调版之间共用。
final class PhotoLibraryService: PhotoLibraryServing, @unchecked Sendable {

    // MARK: - 权限

    var authorizationStatus: PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    var canReadPhotos: Bool {
        let s = authorizationStatus
        return s == .authorized || s == .limited
    }

    var canWriteAlbums: Bool {
        let s = authorizationStatus
        return s == .authorized || s == .limited
    }

    func statusDescription(_ status: PHAuthorizationStatus? = nil) -> String {
        switch status ?? authorizationStatus {
        case .notDetermined: return "尚未申请权限"
        case .restricted: return "受系统限制（如屏幕使用时间/ supervision）"
        case .denied: return "已拒绝访问，请在「设置 > 隐私与安全性 > 照片」中改为完整访问"
        case .limited: return "有限访问（仅授权部分照片），可点「管理有限访问」补充或升级为完整访问"
        case .authorized: return "完整访问（读写照片与相簿）"
        @unknown default: return "未知状态"
        }
    }

    /// iOS 27 使用 requestAuthorization(for: .readWrite)，旧的无参版本已弃用。
    func requestAuthorization() async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }

    func counts() -> (photos: Int, videos: Int, albums: Int) {
        guard canReadPhotos else { return (0, 0, 0) }
        let imageOptions = PHFetchOptions()
        imageOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        let videoOptions = PHFetchOptions()
        videoOptions.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        return (
            PHAsset.fetchAssets(with: imageOptions).count,
            PHAsset.fetchAssets(with: videoOptions).count,
            userAlbums().count
        )
    }

    // MARK: - 照片查询

    func fetchPhotos(
        limit: Int = 50,
        offset: Int = 0,
        albumId: String? = nil,
        startDate: Date? = nil,
        endDate: Date? = nil,
        mediaType: String? = nil
    ) throws -> PhotoListResponse {
        guard canReadPhotos else { throw APIError.forbidden("尚无照片读取权限：\(statusDescription())") }

        let safeLimit = max(1, min(limit, 200))
        let safeOffset = max(0, offset)
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        var predicates: [NSPredicate] = []
        if let mediaType = mediaType?.lowercased() {
            switch mediaType {
            case "image", "photo": predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue))
            case "video": predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue))
            case "audio": predicates.append(NSPredicate(format: "mediaType == %d", PHAssetMediaType.audio.rawValue))
            default: throw APIError.badRequest("mediaType 仅支持 image / video / audio")
            }
        }
        if let startDate = startDate {
            predicates.append(NSPredicate(format: "creationDate >= %@", startDate as NSDate))
        }
        if let endDate = endDate {
            predicates.append(NSPredicate(format: "creationDate <= %@", endDate as NSDate))
        }
        if !predicates.isEmpty {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }

        let result: PHFetchResult<PHAsset>
        if let albumId = albumId, !albumId.isEmpty {
            guard let album = album(withIdentifier: albumId) else {
                throw APIError.notFound("相簿不存在：\(albumId)")
            }
            result = PHAsset.fetchAssets(in: album, options: options)
        } else {
            result = PHAsset.fetchAssets(with: options)
        }

        let total = result.count
        let start = min(safeOffset, total)
        let end = min(start + safeLimit, total)
        let indexSet = IndexSet(integersIn: start..<end)
        let assets = result.objects(at: indexSet)
        let items = assets.map { photoDTO(for: $0) }
        return PhotoListResponse(
            total: total,
            limit: safeLimit,
            offset: safeOffset,
            hasMore: end < total,
            items: items
        )
    }

    func asset(withIdentifier id: String) throws -> PHAsset {
        guard canReadPhotos else { throw APIError.forbidden(statusDescription()) }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        guard let asset = result.firstObject else {
            throw APIError.notFound("照片不存在或未被授权访问：\(id)")
        }
        return asset
    }

    func photoDTO(withIdentifier id: String) throws -> PhotoDTO {
        photoDTO(for: try asset(withIdentifier: id))
    }

    func photoDTO(for asset: PHAsset) -> PhotoDTO {
        let enc = PBUtils.pathEncode(asset.localIdentifier)
        #if canImport(UIKit)
        let filename = asset.originalFilename ?? ""
        #else
        let filename = ""
        #endif
        return PhotoDTO(
            id: asset.localIdentifier,
            filename: filename,
            creationDate: PBUtils.isoString(asset.creationDate),
            modificationDate: PBUtils.isoString(asset.modificationDate),
            mediaType: mediaTypeString(asset.mediaType),
            mediaSubtype: Int(asset.mediaSubtypes.rawValue),
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: asset.duration,
            isFavorite: asset.isFavorite,
            isHidden: asset.isHidden,
            latitude: asset.location?.coordinate.latitude,
            longitude: asset.location?.coordinate.longitude,
            thumbnailURL: "/api/v1/photos/\(enc)/image?size=thumbnail",
            mediumURL: "/api/v1/photos/\(enc)/image?size=medium",
            originalURL: "/api/v1/photos/\(enc)/image?size=original"
        )
    }

    private func mediaTypeString(_ type: PHAssetMediaType) -> String {
        switch type {
        case .image: return "image"
        case .video: return "video"
        case .audio: return "audio"
        case .unknown: return "unknown"
        @unknown default: return "unknown"
        }
    }

    // MARK: - 图片数据

    func imageData(for assetId: String, size: ImageSize) async throws -> (data: Data, mimeType: String) {
        let asset = try asset(withIdentifier: assetId)

        if size == .original {
            let result = await requestOriginalImageData(for: asset)
            switch result {
            case .success(let data, let uti):
                let mime = UTType(uti ?? "")?.preferredMIMEType ?? "application/octet-stream"
                return (data, mime)
            case .failure(let error):
                throw APIError.internalError("读取原图失败：\(error.localizedDescription)")
            }
        }

        let target: CGSize
        switch size {
        case .thumbnail: target = CGSize(width: 240, height: 240)
        case .medium: target = CGSize(width: 1024, height: 1024)
        case .width(let w): target = CGSize(width: w, height: w)
        case .original: target = .zero
        }

        let result = await requestResizedImage(for: asset, targetSize: target)
        switch result {
        case .success(let image):
            guard let jpeg = encodeJPEG(image, quality: 0.86) else {
                throw APIError.internalError("图片编码失败")
            }
            return (jpeg, "image/jpeg")
        case .failure(let error):
            throw APIError.internalError("读取图片失败：\(error.localizedDescription)")
        }
    }

    private enum ImageResult {
        case success(Data, String?)
        case failure(Error)
    }

    private func requestOriginalImageData(for asset: PHAsset) async -> ImageResult {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            let lock = NSLock()
            var finished = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, uti, _, info in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                if let data = data {
                    finished = true
                    continuation.resume(returning: .success(data, uti))
                } else if let error = info?[PHImageErrorKey] as? Error {
                    finished = true
                    continuation.resume(returning: .failure(error))
                } else if info?[PHImageResultIsInCloudKey] as? Bool == true {
                    finished = true
                    continuation.resume(returning: .failure(APIError.serviceUnavailable("图片在 iCloud 中，暂时无法下载")))
                }
            }
        }
    }

    private enum ResizedResult {
        case success(PBPlatformImage)
        case failure(Error)
    }

    private func requestResizedImage(for asset: PHAsset, targetSize: CGSize) async -> ResizedResult {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.isSynchronous = false
            let lock = NSLock()
            var finished = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                if let image = image, !(info?[PHImageResultIsDegradedKey] as? Bool ?? false) {
                    finished = true
                    continuation.resume(returning: .success(image))
                } else if let error = info?[PHImageErrorKey] as? Error {
                    finished = true
                    continuation.resume(returning: .failure(error))
                } else if let image = image {
                    // 只有低清版本可用时接受它，避免挂起
                    finished = true
                    continuation.resume(returning: .success(image))
                }
            }
        }
    }

    private func encodeJPEG(_ image: PBPlatformImage, quality: CGFloat) -> Data? {
        #if canImport(UIKit)
        return image.jpegData(compressionQuality: quality)
        #else
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        #endif
    }

    // MARK: - 相簿查询

    func userAlbums() -> [PHAssetCollection] {
        guard canReadPhotos else { return [] }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
        var items: [PHAssetCollection] = []
        result.enumerateObjects { collection, _, _ in items.append(collection) }
        return items
    }

    func album(withIdentifier id: String) -> PHAssetCollection? {
        guard canReadPhotos else { return nil }
        return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    func albumDTO(for collection: PHAssetCollection) -> AlbumDTO {
        let count = PHAsset.fetchAssets(in: collection, options: nil).count
        #if canImport(UIKit)
        let created = PBUtils.isoString(collection.creationDate)
        #else
        let created: String? = nil
        #endif
        return AlbumDTO(
            id: collection.localIdentifier,
            name: collection.localizedTitle ?? "未命名相簿",
            assetCount: count,
            creationDate: created,
            startDate: PBUtils.isoString(collection.startDate),
            endDate: PBUtils.isoString(collection.endDate),
            isUserAlbum: collection.assetCollectionSubtype == .albumRegular
        )
    }

    func userAlbumDTOs() -> [AlbumDTO] {
        userAlbums().map { albumDTO(for: $0) }
    }

    func albumDTO(withIdentifier id: String) -> AlbumDTO? {
        guard let collection = album(withIdentifier: id) else { return nil }
        return albumDTO(for: collection)
    }

    func listAlbums() -> AlbumListResponse {
        let items = userAlbumDTOs()
        return AlbumListResponse(total: items.count, items: items)
    }

    // MARK: - 创建 / 删除相簿

    func createAlbum(name: String, ifExists: Bool = true) async throws -> AlbumMutationResponse {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIError.badRequest("相簿名称不能为空") }
        guard canWriteAlbums else { throw APIError.forbidden(statusDescription()) }

        if ifExists, let existing = userAlbums().first(where: { $0.localizedTitle == trimmed }) {
            return AlbumMutationResponse(album: albumDTO(for: existing), created: false)
        }

        var placeholderID: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: trimmed)
            placeholderID = request.placeholderForCreatedAssetCollection.localIdentifier
        }

        guard let placeholderID = placeholderID,
              let created = album(withIdentifier: placeholderID) else {
            throw APIError.internalError("相簿已提交但无法读取，请刷新后查看")
        }
        return AlbumMutationResponse(album: albumDTO(for: created), created: true)
    }

    func deleteAlbum(albumId: String) async throws {
        guard canWriteAlbums else { throw APIError.forbidden(statusDescription()) }
        guard let collection = album(withIdentifier: albumId) else {
            throw APIError.notFound("相簿不存在：\(albumId)")
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.deleteAssetCollections(NSArray(object: collection))
        }
    }

    // MARK: - 添加 / 移动照片到相簿

    /// iOS 照片库中「相机胶卷 / 所有照片」不是一个可移除资源的普通相簿，
    /// 因此「移动」采用：加入目标相簿 + 从调用方指定的来源相簿移除，绝不删除原图。
    func moveAssets(
        _ assetIds: [String],
        toAlbum albumId: String,
        removeFromAlbumIds: [String] = []
    ) async throws -> MovePhotosResponse {
        guard canWriteAlbums else { throw APIError.forbidden(statusDescription()) }
        guard !assetIds.isEmpty else { throw APIError.badRequest("assetIds 不能为空") }
        guard let target = album(withIdentifier: albumId) else {
            throw APIError.notFound("目标相簿不存在：\(albumId)")
        }

        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: assetIds, options: nil)
        guard fetchResult.count > 0 else {
            throw APIError.notFound("未找到任何可访问的照片，请检查 ID 或相册授权范围")
        }
        let uniqueSources = Array(Set(removeFromAlbumIds).filter { $0 != albumId })
        let requestedSet = Set(assetIds)
        var sources: [(id: String, collection: PHAssetCollection, existingCount: Int)] = []
        for sourceId in uniqueSources {
            if let col = album(withIdentifier: sourceId) {
                let existing = PHAsset.fetchAssets(in: col, options: nil)
                var matched = 0
                for i in 0..<existing.count {
                    if requestedSet.contains(existing.object(at: i).localIdentifier) { matched += 1 }
                }
                sources.append((sourceId, col, matched))
            }
        }

        try await PHPhotoLibrary.shared().performChanges {
            if let addRequest = PHAssetCollectionChangeRequest(for: target) {
                addRequest.addAssets(fetchResult)
            }
            for source in sources {
                if let removeRequest = PHAssetCollectionChangeRequest(for: source.collection) {
                    removeRequest.removeAssets(fetchResult)
                }
            }
        }

        var removed: [String: Int] = [:]
        for source in sources {
            removed[source.id] = source.existingCount
        }

        return MovePhotosResponse(
            album: albumDTO(for: target),
            requested: assetIds.count,
            addedToAlbum: fetchResult.count,
            removedFromAlbums: removed,
            note: "已加入目标相簿并从指定来源相簿移除；iOS 不允许从「所有照片/相机胶卷」删除原图，原图始终保留。"
        )
    }

    func removeAssets(_ assetIds: [String], fromAlbum albumId: String) async throws {
        guard canWriteAlbums else { throw APIError.forbidden(statusDescription()) }
        guard !assetIds.isEmpty else { throw APIError.badRequest("assetIds 不能为空") }
        guard let collection = album(withIdentifier: albumId) else {
            throw APIError.notFound("相簿不存在：\(albumId)")
        }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: assetIds, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            if let request = PHAssetCollectionChangeRequest(for: collection) {
                request.removeAssets(fetchResult)
            }
        }
    }
}
