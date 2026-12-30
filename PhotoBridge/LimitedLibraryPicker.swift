import SwiftUI
import Photos
import PhotosUI
import UIKit

/// 直接由当前顶层 UIViewController 调起系统「管理有限访问」选择器，
/// 避免 SwiftUI sheet 叠加导致的多层 present 问题。
enum LimitedLibraryPicker {
    @MainActor
    static func present() {
        guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var top = root
        while let next = top.presentedViewController { top = next }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top) { _ in
            // 用户完成选择后由 Photos 自动关闭选择器
        }
    }
}
