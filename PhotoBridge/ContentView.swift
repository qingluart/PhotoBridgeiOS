import SwiftUI
import Photos
import UIKit

// MARK: - 线程安全的鉴权状态（供网络线程同步读取）

final class ServerAuthState: @unchecked Sendable {
    private let lock = NSLock()
    private var _token: String
    private var _tokenRequired: Bool

    init(token: String, tokenRequired: Bool) {
        self._token = token
        self._tokenRequired = tokenRequired
    }

    var token: String {
        lock.lock(); defer { lock.unlock() }
        return _token
    }

    var tokenRequired: Bool {
        lock.lock(); defer { lock.unlock() }
        return _tokenRequired
    }

    func update(token: String? = nil, tokenRequired: Bool? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let token { _token = token }
        if let tokenRequired { _tokenRequired = tokenRequired }
    }
}

// MARK: - 状态中心

@MainActor
final class AppStore: ObservableObject {
    let photos = PhotoLibraryService()
    let router: APIRouter
    let thumbnailCache = ThumbnailCache()
    let authState: ServerAuthState

    @Published var authorization: PHAuthorizationStatus
    @Published var serverStatus: ServerStatus = .idle
    @Published var lanURLs: [String] = []
    @Published var serverWanted = true
    @Published var portText = "8088"
    @Published var token: String = "" {
        didSet { authState.update(token: token) }
    }
    @Published var tokenRequired: Bool = true {
        didSet { authState.update(tokenRequired: tokenRequired) }
    }
    @Published var logs: [String] = []
    @Published var albums: [AlbumDTO] = []
    @Published var recentPhotos: [PhotoDTO] = []
    @Published var newAlbumName = ""
    @Published var alertMessage: String?

    private var server: LANHTTPServer?

    init() {
        let photos = PhotoLibraryService()
        self.photos = photos
        let auth = ServerAuthState(token: PBUtils.randomToken(), tokenRequired: true)
        self.authState = auth
        let router = APIRouter(
            photos: photos,
            tokenProvider: { auth.token },
            tokenRequiredProvider: { auth.tokenRequired }
        )
        self.router = router
        self.authorization = photos.authorizationStatus
        self.token = auth.token
        router.logHandler = { [weak self] line in
            Task { @MainActor in
                self?.logs.insert(line, at: 0)
                if self?.logs.count ?? 0 > 80 { self?.logs.removeLast() }
            }
        }
    }

    var permissionTitle: String {
        switch authorization {
        case .authorized: return "完整相册访问权限"
        case .limited: return "有限相册访问"
        case .denied: return "相册权限被拒绝"
        case .restricted: return "相册访问受限制"
        case .notDetermined: return "尚未申请相册权限"
        @unknown default: return "未知权限状态"
        }
    }

    var permissionColor: Color {
        switch authorization {
        case .authorized: return .green
        case .limited: return .orange
        default: return .red
        }
    }

    func requestPhotosPermission() async {
        let status = await photos.requestAuthorization()
        authorization = status
        refreshPhotosLibrary()
    }

    func refreshPhotosLibrary() {
        authorization = photos.authorizationStatus
        albums = photos.listAlbums().items
        recentPhotos = (try? photos.fetchPhotos(limit: 30).items) ?? []
    }

    func createAlbum() async {
        let name = newAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            _ = try await photos.createAlbum(name: name, ifExists: true)
            newAlbumName = ""
            refreshPhotosLibrary()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func deleteAlbum(_ album: AlbumDTO) async {
        do {
            try await photos.deleteAlbum(albumId: album.id)
            refreshPhotosLibrary()
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    func startServer() {
        guard let port = UInt16(portText.trimmingCharacters(in: .whitespaces)), port > 0 else {
            alertMessage = "请输入 1–65535 之间的端口号"
            serverWanted = false
            return
        }
        stopServer(keepWanted: false)
        serverWanted = true
        router.currentPort = port
        let newServer = LANHTTPServer(
            port: port,
            bonjourName: "PhotoBridge",
            requestHandler: { [weak self] req in
                guard let self = self else { return .empty(status: 503) }
                return await self.router.handle(req)
            },
            statusHandler: { [weak self] status, urls in
                Task { @MainActor in
                    self?.serverStatus = status
                    self?.lanURLs = urls
                    self?.router.currentLANURLs = urls
                    if case .failed(let msg) = status { self?.alertMessage = msg }
                }
            }
        )
        server = newServer
        newServer.start()
        logs.insert("[\(PBUtils.isoFormatter.string(from: Date()))] 启动局域网服务 :\(port)", at: 0)
    }

    func stopServer(keepWanted: Bool = false) {
        server?.stop()
        server = nil
        lanURLs = []
        router.currentLANURLs = []
        if !keepWanted { serverStatus = .idle }
    }

    func toggleServer(_ on: Bool) {
        serverWanted = on
        if on { startServer() } else { stopServer() }
    }

    func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - 缩略图缓存

@MainActor
final class ThumbnailCache: ObservableObject {
    private let service = PhotoLibraryService()
    private var cache: [String: UIImage] = [:]

    func image(for id: String) async -> UIImage? {
        if let cached = cache[id] { return cached }
        guard let (data, _) = try? await service.imageData(for: id, size: .thumbnail),
              let image = UIImage(data: data) else { return nil }
        cache[id] = image
        return image
    }
}

// MARK: - 主界面

struct ContentView: View {
    @ObservedObject var store: AppStore
    @EnvironmentObject var thumbnails: ThumbnailCache
    @State private var selectedTab = 0

    var body: some View {
        NavigationStack {
            TabView(selection: $selectedTab) {
                serviceTab.tag(0)
                albumsTab.tag(1)
                photosTab.tag(2)
                logsTab.tag(3)
            }
            .navigationTitle("相册桥接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.refreshPhotosLibrary()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .alert("提示", isPresented: Binding(
                get: { store.alertMessage != nil },
                set: { if !$0 { store.alertMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(store.alertMessage ?? "")
            }
        }
        .environmentObject(store.thumbnailCache)
        .onAppear { store.refreshPhotosLibrary() }
    }

    // MARK: 服务与权限

    private var serviceTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                card {
                    HStack {
                        Image(systemName: permissionIcon)
                            .foregroundColor(store.permissionColor)
                            .font(.title2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.permissionTitle).font(.headline)
                            Text(store.photos.statusDescription(store.authorization))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        if store.authorization == .notDetermined {
                            Button("申请相册管理权限") {
                                Task { await store.requestPhotosPermission() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        if store.authorization == .limited {
                            Button("管理有限访问") { LimitedLibraryPicker.present() }
                                .buttonStyle(.borderedProminent)
                            Button("升级为完整访问") { store.openSystemSettings() }
                                .buttonStyle(.bordered)
                        }
                        if store.authorization == .denied || store.authorization == .restricted {
                            Button("前往系统设置") { store.openSystemSettings() }
                                .buttonStyle(.borderedProminent)
                        }
                        if store.authorization == .authorized {
                            Label("已就绪，可读写相册与相簿", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(.green)
                        }
                    }
                }

                card {
                    Toggle(isOn: Binding(
                        get: { store.serverWanted },
                        set: { store.toggleServer($0) }
                    )) {
                        VStack(alignment: .leading) {
                            Text("局域网 HTTP 服务").font(.headline)
                            Text("Bonjour: _photobridge._tcp · 前台运行")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Text("服务状态")
                        Spacer()
                        statusBadge
                    }
                    .font(.subheadline)
                    .padding(.top, 4)

                    HStack {
                        Text("端口")
                        TextField("8088", text: $store.portText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                            .textFieldStyle(.roundedBorder)
                        Button("应用并重启") { store.startServer() }
                            .buttonStyle(.bordered)
                            .font(.caption)
                    }
                    .font(.subheadline)
                    .padding(.top, 6)

                    if !store.lanURLs.isEmpty {
                        Divider().padding(.vertical, 6)
                        Text("局域网访问地址").font(.caption).foregroundStyle(.secondary)
                        ForEach(store.lanURLs, id: \.self) { url in
                            HStack {
                                Text(url).font(.footnote).monospaced().lineLimit(1)
                                Spacer()
                                Button {
                                    store.copyToPasteboard(url)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        if let first = store.lanURLs.first {
                            Link("在浏览器打开 API 控制台", destination: URL(string: first + "/")!)
                                .font(.subheadline)
                                .padding(.top, 4)
                        }
                    }

                    Divider().padding(.vertical, 6)
                    Toggle("要求 API Token 鉴权", isOn: $store.tokenRequired)
                        .font(.subheadline)
                    HStack {
                        Text(store.token).font(.caption2).monospaced().lineLimit(1)
                        Spacer()
                        Button("复制") { store.copyToPasteboard(store.token) }
                            .buttonStyle(.borderless).font(.caption)
                        Button("重新生成") { store.token = PBUtils.randomToken() }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }

                card {
                    Text("使用说明").font(.headline)
                    Text("""
                    1. iPhone 与电脑连接同一 Wi-Fi，点击「申请相册管理权限」并选择「所有照片」。
                    2. 开启服务后，在电脑浏览器打开上方局域网地址，即可使用内置 API 控制台。
                    3. 支持获取照片缩略图/原图、创建相簿、把照片移动（加入目标相簿 + 从指定来源相簿移除）到相簿。
                    4. iOS 切到后台后系统会挂起监听，回到前台会自动恢复；照片仅在本机局域网内传输，不经过任何外部服务器。
                    """)
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding()
        }
    }

    private var permissionIcon: String {
        switch store.authorization {
        case .authorized: return "checkmark.shield.fill"
        case .limited: return "shield.lefthalf.filled"
        default: return "lock.shield.fill"
        }
    }

    private var statusBadge: some View {
        let text: String
        let color: Color
        switch store.serverStatus {
        case .idle: text = "已停止"; color = .secondary
        case .starting: text = "启动中"; color = .orange
        case .running: text = "运行中"; color = .green
        case .failed(let msg): text = "失败：\(msg)"; color = .red
        }
        return Text(text).font(.caption).foregroundStyle(color)
    }

    // MARK: 相簿

    private var albumsTab: some View {
        List {
            Section("新建相簿") {
                HStack {
                    TextField("相簿名称", text: $store.newAlbumName)
                    Button("创建") {
                        Task { await store.createAlbum() }
                    }
                    .disabled(store.newAlbumName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("我的相簿（\(store.albums.count)）") {
                ForEach(store.albums, id: \.id) { album in
                    HStack {
                        Image(systemName: "folder.fill").foregroundStyle(.orange)
                        VStack(alignment: .leading) {
                            Text(album.name)
                            Text("\(album.assetCount) 张 · \(album.id)")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task { await store.deleteAlbum(album) }
                        } label: {
                            Label("删除相簿", systemImage: "trash")
                        }
                    }
                }
                if store.albums.isEmpty {
                    Text("暂无相簿，或尚未获得相册权限").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: 照片预览

    private var photosTab: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 4)], spacing: 4) {
                ForEach(store.recentPhotos, id: \.id) { photo in
                    PhotoThumbView(id: photo.id)
                        .frame(height: 108)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(4)
            if store.recentPhotos.isEmpty {
                ContentUnavailableView("暂无照片", systemImage: "photo.on.rectangle",
                                       description: Text("请先在「服务」页授予相册访问权限"))
                    .padding(.top, 60)
            }
        }
    }

    // MARK: 日志

    private var logsTab: some View {
        List {
            if store.logs.isEmpty {
                Text("暂无 API 请求日志").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(Array(store.logs.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption2).monospaced()
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("清空") { store.logs.removeAll() }
            }
        }
    }

    @ViewBuilder
    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.25), lineWidth: 1))
    }
}

struct PhotoThumbView: View {
    let id: String
    @EnvironmentObject var cache: ThumbnailCache
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image = image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ProgressView()
            }
        }
        .task {
            image = await cache.image(for: id)
        }
    }
}
