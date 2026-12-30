import SwiftUI
import Photos
import UIKit

@main
struct PhotoBridgeApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        store.refreshPhotosLibrary()
                        if store.serverWanted { store.startServer() }
                    case .inactive, .background:
                        // iOS 进入后台后系统很快挂起 NWListener，主动停止避免 clients 卡住
                        store.stopServer(keepWanted: true)
                    @unknown default:
                        break
                    }
                }
        }
    }
}
