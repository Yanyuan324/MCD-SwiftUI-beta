import SwiftUI
import UIKit

struct CheckUpdateView: View {
    @AppStorage("autoCheckUpdate") private var autoCheckUpdate = true
    @AppStorage("defaultSigner") private var defaultSigner = ""
    @State private var latestVersion = ""
    @State private var changelog = ""
    @State private var ipaURL = ""
    @State private var checking = false
    @State private var checked = false
    @State private var statusText: String?
    @State private var showSignerChoice = false
    @State private var shareURL: URL?
    @State private var downloadedURL: URL?
    @State private var cacheText = "无"

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.6"
    }
    var hasUpdate: Bool {
        !latestVersion.isEmpty && Self.isNewer(latestVersion, than: currentVersion)
    }
    static func isNewer(_ latest: String, than current: String) -> Bool {
        let a = latest.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    struct Signer: Identifiable {
        let id: String
        let name: String
        let scheme: String
        var installed: Bool {
            URL(string: "\(scheme)://").map { UIApplication.shared.canOpenURL($0) } ?? false
        }
        func url(ipa: String) -> URL? {
            let enc = ipa.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ipa
            switch id {
            case "lcsign": return URL(string: "loadcontroller://import?url=\(enc)&name=McDApp-unsigned.ipa")
            case "altstore": return URL(string: "altstore://install?url=\(enc)")
            default: return URL(string: "sidestore://install?url=\(enc)")
            }
        }
    }
    var signers: [Signer] {
        [Signer(id: "lcsign", name: "LCsign", scheme: "loadcontroller"),
         Signer(id: "altstore", name: "AltStore", scheme: "altstore"),
         Signer(id: "sidestore", name: "SideStore", scheme: "sidestore")]
    }
    var installedSigners: [Signer] { signers.filter { $0.installed } }

    // 只查版本，不跳转签名软件；没更新就停在本页提示已是最新
    func check() {
        guard !checking else { return }
        checking = true
        statusText = nil
        Task {
            defer { checking = false }
            do {
                let url = URL(string: "https://raw.githubusercontent.com/Yanyuan324/MCD-SwiftUI-beta/main/version.json")!
                var req = URLRequest(url: url)
                req.cachePolicy = .reloadIgnoringLocalCacheData
                let (data, _) = try await URLSession.shared.data(for: req)
                let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                latestVersion = obj?["version"] as? String ?? ""
                changelog = obj?["changelog"] as? String ?? ""
                ipaURL = obj?["ipa"] as? String ?? ""
                checked = true
                if !hasUpdate {
                    statusText = "已是最新版（\(currentVersion)）"
                }
            } catch {
                checked = true
                statusText = "检查更新失败：\(error.localizedDescription)"
            }
        }
    }

    func updateNow() {
        guard hasUpdate, !ipaURL.isEmpty else { return }
        let installed = installedSigners
        if let def = installed.first(where: { $0.id == defaultSigner }) {
            openSigner(def)
        } else if installed.count == 1 {
            openSigner(installed[0])
        } else if !installed.isEmpty {
            showSignerChoice = true
        } else {
            Task { await downloadAndShare() }
        }
    }
    func openSigner(_ signer: Signer) {
        defaultSigner = signer.id
        guard let url = signer.url(ipa: ipaURL) else { return }
        UIApplication.shared.open(url) { ok in
            if !ok {
                Task { await downloadAndShare() }
            } else {
                statusText = "已打开 \(signer.name) 导入新版 \(latestVersion)"
            }
        }
    }
    func downloadAndShare() async {
        guard let remote = URL(string: ipaURL) else { return }
        do {
            statusText = "正在下载新版 \(latestVersion)…"
            let (tmp, _) = try await URLSession.shared.download(from: remote)
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("McDApp-\(latestVersion).ipa")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            downloadedURL = dest
            shareURL = dest
            statusText = "新版 \(latestVersion) 已下载，选个签名软件打开"
            refreshCache()
        } catch {
            statusText = "下载失败：\(error.localizedDescription)"
        }
    }


    func refreshCache() {
        let tmp = FileManager.default.temporaryDirectory
        var total: Int64 = 0
        if let files = try? FileManager.default.contentsOfDirectory(
            at: tmp, includingPropertiesForKeys: [.fileSizeKey]) {
            for f in files where f.lastPathComponent.hasPrefix("McDApp-") && f.pathExtension == "ipa" {
                total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        cacheText = total == 0 ? "无" : String(format: "%.1f MB", Double(total) / 1024 / 1024)
    }

    var latestText: String {
        if checking && latestVersion.isEmpty { return "检查中…" }
        if !checked { return "还没检查" }
        if latestVersion.isEmpty { return "没查到" }
        return hasUpdate ? "有更新" : "已是最新"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 0) {
                    HStack {
                        Text("当前版本").foregroundStyle(.secondary)
                        Spacer()
                        Text(currentVersion).font(.headline)
                    }
                    .padding(.vertical, 14)
                    Divider()
                    HStack {
                        Text("最新版本").foregroundStyle(.secondary)
                        Spacer()
                        Text(latestText)
                            .font(.headline)
                            .foregroundStyle(hasUpdate ? Color.red : Color.secondary)
                    }
                    .padding(.vertical, 14)
                    if hasUpdate {
                        Divider()
                        HStack {
                            Text("新版本号").foregroundStyle(.secondary)
                            Spacer()
                            Text(latestVersion).font(.headline).foregroundStyle(.red)
                        }
                        .padding(.vertical, 14)
                    }
                }
                .padding(.horizontal, 18)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 24))

                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "list.bullet.rectangle")
                        Text("更新内容").font(.headline)
                    }
                    Text(changelog.isEmpty ? (checked ? "暂无更新说明" : "点下面检查更新后显示") : changelog)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(18)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 24))

                Button { check() } label: {
                    HStack(spacing: 8) {
                        if checking { ProgressView() }
                        else { Image(systemName: "arrow.clockwise") }
                        Text(checking ? "检查中…" : "检查更新").font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Design.brandYellow.opacity(0.35), in: RoundedRectangle(cornerRadius: 24))
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .disabled(checking)

                Button { updateNow() } label: {
                    Text("立即更新")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(hasUpdate ? Design.brandYellow : Color.gray.opacity(0.25),
                                    in: RoundedRectangle(cornerRadius: 24))
                        .foregroundStyle(hasUpdate ? Color.black : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!hasUpdate)

                if let statusText {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("自动检查更新").font(.headline)
                        Text("打开 App 时自动检查，有新版弹窗提醒。暂不更新会跳过该版本，下个版本再提醒。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("", isOn: $autoCheckUpdate)
                        .labelsHidden()
                }
                .padding(18)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 24))

                VStack(spacing: 0) {
                    HStack {
                        Text("默认签名软件").font(.headline)
                        Spacer()
                        Picker("默认签名软件", selection: $defaultSigner) {
                            Text("未设置").tag("")
                            ForEach(signers) { signer in
                                Text(signer.installed ? signer.name : "\(signer.name)（未安装）").tag(signer.id)
                            }
                        }
                        .labelsHidden()
                    }
                    .padding(.vertical, 8)
                    Divider()
                    HStack {
                        Text("更新包缓存").font(.headline)
                        Spacer()
                        Text(cacheText).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 14)
                }
                .padding(.horizontal, 18)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 24))
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("检查更新")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshCache(); if !checked { check() } }
        .confirmationDialog("选个签名软件打开新版", isPresented: $showSignerChoice, titleVisibility: .visible) {
            ForEach(installedSigners) { signer in
                Button(signer.name) { openSigner(signer) }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(item: Binding(
            get: { shareURL.map { ShareItem(url: $0) } },
            set: { shareURL = $0?.url }
        ), onDismiss: {
            if let u = downloadedURL {
                try? FileManager.default.removeItem(at: u)
                downloadedURL = nil
            }
            refreshCache()
        }) { item in
            ShareSheet(url: item.url) { _ in
                statusText = "分享结束，更新包已删除"
                refreshCache()
            }
        }
    }
}
