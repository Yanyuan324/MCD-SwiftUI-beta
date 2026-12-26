import SwiftUI
import WebKit
import Vision
import Photos
import UIKit

/// 麦当劳 MCP 开放平台扫码登录：
/// App 内打开官网，自动点登录、识别页面二维码并尝试跳微信；
/// 直跳不了就把二维码存相册并打开微信扫一扫。二维码内容只在内存里用，不记录、不上传。
@MainActor
final class McpLoginModel: ObservableObject {
    @Published var status = "正在打开开放平台…"
    @Published var hasQRCode = false

    private var qrImage: UIImage?
    private var lastAttemptedPayload: String?
    private var saving = false

    func pageLoaded() {
        if !hasQRCode {
            status = "正在找登录二维码…"
        }
    }

    func resetAttempt() {
        lastAttemptedPayload = nil
        status = "正在重新找登录二维码…"
    }

    func handle(payload: String, image: UIImage) {
        let payload = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != lastAttemptedPayload else { return }
        lastAttemptedPayload = payload
        qrImage = image
        hasQRCode = true
        status = "找到二维码了，正在跳微信…"

        guard let url = URL(string: payload), let scheme = url.scheme?.lowercased() else {
            saveAndOpenWeChatScan()
            return
        }

        let host = url.host?.lowercased() ?? ""
        if scheme == "weixin" || host == "wxaurl.cn" || host == "wxmpurl.cn" {
            UIApplication.shared.open(url, options: [:]) { [weak self] ok in
                Task { @MainActor in
                    if ok {
                        self?.status = "已跳到微信，点同意登录后回来复制 Token"
                    } else {
                        self?.saveAndOpenWeChatScan()
                    }
                }
            }
        } else if scheme == "https" || scheme == "http" {
            // 只走通用链接：能被微信/麦当劳 App 接住才跳，不会误开 Safari。
            UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] ok in
                Task { @MainActor in
                    if ok {
                        self?.status = "已跳过去，点同意登录后回来复制 Token"
                    } else {
                        self?.saveAndOpenWeChatScan()
                    }
                }
            }
        } else if UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url, options: [:]) { [weak self] ok in
                Task { @MainActor in
                    if ok {
                        self?.status = "已跳过去，点同意登录后回来复制 Token"
                    } else {
                        self?.saveAndOpenWeChatScan()
                    }
                }
            }
        } else {
            saveAndOpenWeChatScan()
        }
    }

    func saveAndOpenWeChatScan() {
        guard let image = qrImage, !saving else {
            if qrImage == nil { status = "还没找到二维码，等页面出码后再试" }
            return
        }
        saving = true
        status = "直跳不了，正在把二维码存到相册…"
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] auth in
            Task { @MainActor in
                guard let self else { return }
                guard auth == .authorized || auth == .limited else {
                    self.saving = false
                    self.status = "相册权限没开，允许后点下面按钮，或截图用微信扫"
                    return
                }
                PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                } completionHandler: { success, _ in
                    Task { @MainActor in
                        self.saving = false
                        if success {
                            self.status = "二维码已存相册，去微信扫一扫选最新一张图"
                            self.openWeChatScan()
                        } else {
                            self.status = "存相册失败，截图后用微信扫一扫选图吧"
                        }
                    }
                }
            }
        }
    }

    private func openWeChatScan() {
        let candidates = ["weixin://dl/scan", "weixin://"].compactMap(URL.init(string:))
        guard let url = candidates.first(where: { UIApplication.shared.canOpenURL($0) }) else {
            status = "二维码已存相册，打开微信扫一扫选最新一张图"
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] ok in
            Task { @MainActor in
                if !ok {
                    self?.status = "二维码已存相册，打开微信扫一扫选最新一张图"
                }
            }
        }
    }
}

struct McpLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = McpLoginModel()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                McpLoginWebView(model: model)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        if !model.hasQRCode {
                            ProgressView()
                        } else {
                            Image(systemName: "qrcode.viewfinder")
                                .foregroundStyle(.green)
                        }
                        Text(model.status)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 12) {
                        Button {
                            model.resetAttempt()
                        } label: {
                            Label("重新提取", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        Button {
                            model.saveAndOpenWeChatScan()
                        } label: {
                            Label("存相册去微信扫", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!model.hasQRCode)
                        Spacer(minLength: 0)
                    }
                    Text("登录成功后在这个页面进控制台复制 Token，再回来粘贴。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .background(Design.card)
            }
            .navigationTitle("扫码登录获取 Token")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct McpLoginWebView: UIViewRepresentable {
    let model: McpLoginModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.webView = webView
        if let url = URL(string: "https://open.mcd.cn/mcp") {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.startPolling()
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stopPolling()
        webView.stopLoading()
        webView.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let model: McpLoginModel
        weak var webView: WKWebView?
        private var timer: Timer?
        private var decoding = false

        init(model: McpLoginModel) {
            self.model = model
        }

        func startPolling() {
            stopPolling()
            let timer = Timer(timeInterval: 1.2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.poll()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stopPolling() {
            timer?.invalidate()
            timer = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.pageLoaded()
            poll()
        }

        private func poll() {
            guard let webView, !webView.isLoading || webView.url != nil else { return }
            autoClickLogin(in: webView)
            detectQRCode(in: webView)
        }

        private func autoClickLogin(in webView: WKWebView) {
            let js = """
            (() => {
              if (window.__mcdLoginClicked) return 'done';
              const wanted = ['登录', '微信登录', '扫码登录', '微信扫码登录', '立即登录'];
              const els = Array.from(document.querySelectorAll('button,a,[role="button"],div,span'));
              const el = els.find(e => wanted.includes((e.innerText || e.textContent || '').trim()));
              if (el) {
                window.__mcdLoginClicked = true;
                el.click();
                return 'clicked';
              }
              return 'noop';
            })()
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        private func detectQRCode(in webView: WKWebView) {
            guard !decoding, webView.bounds.width > 10, webView.bounds.height > 10 else { return }
            decoding = true
            let config = WKSnapshotConfiguration()
            config.rect = webView.bounds
            config.afterScreenUpdates = false
            webView.takeSnapshot(with: config) { [weak self] image, _ in
                guard let self else { return }
                guard let image, let cgImage = image.cgImage else {
                    Task { @MainActor in self.decoding = false }
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let found = Self.decodeQRCode(in: cgImage)
                    Task { @MainActor in
                        self.decoding = false
                        if let found {
                            let qrImage = Self.crop(image: image, cgImage: cgImage, boundingBox: found.boundingBox) ?? image
                            self.model.handle(payload: found.payload, image: qrImage)
                        }
                    }
                }
            }
        }

        private nonisolated static func decodeQRCode(in cgImage: CGImage) -> (payload: String, boundingBox: CGRect)? {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return nil
            }
            guard let observation = request.results?.first(where: {
                ($0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            }), let payload = observation.payloadStringValue else {
                return nil
            }
            return (payload, observation.boundingBox)
        }

        private nonisolated static func crop(image: UIImage, cgImage: CGImage, boundingBox: CGRect) -> UIImage? {
            let width = CGFloat(cgImage.width)
            let height = CGFloat(cgImage.height)
            var rect = CGRect(
                x: boundingBox.minX * width,
                y: (1 - boundingBox.maxY) * height,
                width: boundingBox.width * width,
                height: boundingBox.height * height
            )
            let pad = max(rect.width, rect.height) * 0.18
            rect = rect.insetBy(dx: -pad, dy: -pad)
                .intersection(CGRect(x: 0, y: 0, width: width, height: height))
            guard rect.width > 20, rect.height > 20,
                  let cropped = cgImage.cropping(to: rect) else {
                return nil
            }
            return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
        }
    }
}
