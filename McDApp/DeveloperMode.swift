import SwiftUI
import UIKit

/// 开发者模式软件日志：开启后自动记录 App 运行日志到本机，
/// 可一键打包 zip 分享。日志只记工具名、耗时、成功/失败和错误摘要，
/// 不记 Token、会话、手机号、地址、订单号和接口原文。
enum AppLog {
    static let enabledKey = "developerModeEnabled"

    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    private static let queue = DispatchQueue(label: "com.yanyuan.mcd.applog")

    static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("DeveloperLogs", isDirectory: true)
    }

    static func log(_ category: String, _ message: String) {
        guard enabled else { return }
        let line = "[\(timestamp())] [\(category)] \(sanitize(message))\n"
        queue.async {
            let dir = directory
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("app-\(dayText()).log")
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                handle.write(Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: file)
            }
            prune()
        }
    }

    static func logFiles() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "log" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func totalSizeText() -> String {
        let bytes = logFiles().reduce(0) { sum, url in
            sum + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }

    static func latestTail(lines: Int = 80) -> String {
        guard let file = logFiles().first,
              let text = try? String(contentsOf: file, encoding: .utf8) else {
            return "还没有日志。开启开发者模式后，操作 App 就会自动记录。"
        }
        return text.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }

    static func clear() {
        queue.sync {
            for file in logFiles() { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// 把全部日志 + 设备信息打成 zip，返回临时文件地址，分享完由 ShareSheet 删除。
    static func makeZip() -> URL? {
        log("developer", "生成日志压缩包")
        queue.sync {}
        var entries: [(name: String, data: Data)] = [
            ("device-info.txt", Data(deviceInfo().utf8))
        ]
        for file in logFiles() {
            if let data = try? Data(contentsOf: file) {
                entries.append((file.lastPathComponent, data))
            }
        }
        if entries.count == 1 {
            entries.append(("app.log", Data("还没有日志。开启开发者模式后，操作 App 就会自动记录。\n".utf8)))
        }
        let zip = ZipWriter.make(entries: entries)
        let name = "麦当当日志-\(fileTimestamp()).zip"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try zip.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private static func deviceInfo() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return """
        麦当当 \(version) (\(build))
        系统：\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)
        设备：\(UIDevice.current.model)
        生成时间：\(timestamp())
        登录模式开关：订单 \(LoginMode.enabled(LoginMode.ordersKey)) / 头像昵称 \(LoginMode.enabled(LoginMode.profileKey)) / 地址 \(LoginMode.enabled(LoginMode.addressesKey)) / 菜单 \(LoginMode.enabled(LoginMode.menuKey)) / 优惠券 \(LoginMode.enabled(LoginMode.couponsKey)) / 徽章 \(LoginMode.enabled(LoginMode.badgesKey)) / 收藏 \(LoginMode.enabled(LoginMode.favoritesKey)) / 钱包积分 \(LoginMode.enabled(LoginMode.walletKey))
        """
    }

    private static func sanitize(_ text: String) -> String {
        var out = text.replacingOccurrences(of: "\n", with: " ")
        if let regex = try? NSRegularExpression(
            pattern: "(?i)(bearer|token|authorization|cookie|session)[^\\s,;]*[:= ]+[^\\s,;]+") {
            out = regex.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "$1 ***")
        }
        if let range = out.range(of: "返回摘要") {
            out = String(out[..<range.lowerBound]) + "返回摘要 ***"
        }
        for pattern in ["\\b1[3-9]\\d{9}\\b", "\\b\\d{12,}\\b",
                        "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}",
                        "eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{5,}"] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                out = regex.stringByReplacingMatches(
                    in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "***")
            }
        }
        if let regex = try? NSRegularExpression(pattern: "\\b1[3-9]\\d{9}\\b") {
            out = regex.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "1**********")
        }
        return String(out.prefix(500))
    }

    private static func prune() {
        // 只留最近 7 天，单文件超 2MB 就截断保留后半
        let files = logFiles()
        for file in files.dropFirst(7) { try? FileManager.default.removeItem(at: file) }
        if let latest = files.first,
           let size = try? latest.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > 2 * 1024 * 1024,
           let data = try? Data(contentsOf: latest) {
            var tail = data.suffix(1024 * 1024)
            if let newline = tail.firstIndex(of: 0x0A) {
                tail = tail[tail.index(after: newline)...]
            }
            try? Data(tail).write(to: latest)
        }
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f.string(from: Date())
    }

    private static func dayText() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private static func fileTimestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

/// 最小 zip 写入（store 不压缩），够装文本日志，不用引第三方库。
enum ZipWriter {
    static func make(entries: [(name: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(out.count)
            out.appendLE(UInt32(0x04034b50))
            out.appendLE(UInt16(20))
            out.appendLE(UInt16(0x0800)) // UTF-8 文件名
            out.appendLE(UInt16(0)) // store
            out.appendLE(UInt16(0))
            out.appendLE(UInt16(0x21))
            out.appendLE(crc)
            out.appendLE(UInt32(entry.data.count))
            out.appendLE(UInt32(entry.data.count))
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0))
            out.append(nameData)
            out.append(entry.data)

            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(UInt32(entry.data.count))
            central.appendLE(UInt32(entry.data.count))
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(0)) // extra
            central.appendLE(UInt16(0)) // comment
            central.appendLE(UInt16(0)) // disk
            central.appendLE(UInt16(0)) // internal attrs
            central.appendLE(UInt32(0)) // external attrs
            central.appendLE(offset)
            central.append(nameData)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(entries.count))
        out.appendLE(UInt16(entries.count))
        out.appendLE(UInt32(central.count))
        out.appendLE(centralOffset)
        out.appendLE(UInt16(0))
        return out
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1)))
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        append(Data(bytes: &v, count: 2))
    }
    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        append(Data(bytes: &v, count: 4))
    }
}

struct DeveloperModeView: View {
    @AppStorage(AppLog.enabledKey) private var enabled = false
    @State private var shareURL: URL?
    @State private var tailText = ""
    @State private var sizeText = ""
    @State private var hint: String?

    var body: some View {
        Form {
            Section {
                Toggle("开启开发者模式", isOn: $enabled)
                    .onChange(of: enabled) { _, on in
                        if on { AppLog.log("developer", "开发者模式已开启") }
                        refresh()
                    }
                Text("开启后自动记录软件运行日志（接口调用、耗时、错误），存在手机本地。日志不记 Token、手机号、地址和订单号。")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("软件日志")
            }
            Section {
                LabeledContent("日志大小", value: sizeText.isEmpty ? "0 B" : sizeText)
                Button {
                    if let url = AppLog.makeZip() {
                        shareURL = url
                    } else {
                        hint = "打包失败，再试一次"
                    }
                    refresh()
                } label: {
                    Label("生成日志压缩包并分享", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    AppLog.clear()
                    hint = "日志已清空"
                    refresh()
                } label: {
                    Label("清空日志", systemImage: "trash")
                }
                if let hint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("导出")
            }
            Section("最近日志") {
                Text(tailText.isEmpty ? "还没有日志" : tailText)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("开发者模式")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
        .sheet(item: Binding(
            get: { shareURL.map { ShareItem(url: $0) } },
            set: { shareURL = $0?.url }
        )) { item in
            ShareSheet(url: item.url) { _ in }
        }
    }

    private func refresh() {
        sizeText = AppLog.totalSizeText()
        tailText = AppLog.latestTail()
    }
}
