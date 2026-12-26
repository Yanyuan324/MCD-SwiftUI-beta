import SwiftUI

@main
struct McDApp: App {
    @UIApplicationDelegateAdaptor(McDAppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore()

    init() {
        AppLog.log("app", "麦当当启动")
        // 启动时清理临时目录里残留的旧安装包
        let tmp = FileManager.default.temporaryDirectory
        if let files = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for f in files where f.lastPathComponent.hasPrefix("McDApp-") && f.pathExtension == "ipa" {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(store)
        }
    }
}
