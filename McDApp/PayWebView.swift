import SwiftUI
import WebKit

struct PayWebView: UIViewRepresentable {
    let url: URL
    var reloadToken: Int = 0
    var onFail: (String) -> Void = { _ in }
    var onLoadOK: () -> Void = {}
    var onLoading: (Bool) -> Void = { _ in }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFail: onFail, onLoadOK: onLoadOK, onLoading: onLoading)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        context.coordinator.lastReloadToken = reloadToken
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let onFail: (String) -> Void
        let onLoadOK: () -> Void
        let onLoading: (Bool) -> Void
        var lastReloadToken = 0

        init(onFail: @escaping (String) -> Void,
             onLoadOK: @escaping () -> Void,
             onLoading: @escaping (Bool) -> Void) {
            self.onFail = onFail
            self.onLoadOK = onLoadOK
            self.onLoading = onLoading
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = (url.scheme ?? "").lowercased()
            // 网页跳转一律放行，包括支付页自身的重定向链，不再按域名猜测拦截
            if ["http", "https", "about", "data", "blob"].contains(scheme) {
                decisionHandler(.allow)
                return
            }
            // 微信/支付宝唤起放行
            if scheme == "weixin" || scheme == "alipays" || scheme == "alipay" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            // 其他 scheme（包括唤起麦当劳 App 的）只取消这一次跳转，留在支付页，不关窗口
            decisionHandler(.cancel)
        }

        // 支付页用 window.open / target=_blank 开新窗口时，改在当前页打开，避免弹窗闪一下就没
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                let scheme = (url.scheme ?? "").lowercased()
                if scheme == "http" || scheme == "https" {
                    webView.load(URLRequest(url: url))
                } else if scheme == "weixin" || scheme == "alipays" || scheme == "alipay" {
                    UIApplication.shared.open(url)
                }
            }
            return nil
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            onLoading(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onLoading(false)
            onLoadOK()
        }

        private func report(_ error: Error) {
            onLoading(false)
            let ns = error as NSError
            // 拦截跳转、重复加载等引起的取消不是真失败，忽略，别把支付页切成失败页
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
            onFail(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            report(error)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            report(error)
        }
    }
}

struct PaySheetView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    let url: URL
    @State private var failText: String?
    @State private var loading = true
    @State private var reloadToken = 0

    var body: some View {
        NavigationStack {
            ZStack {
                // WebView 始终挂载，失败只叠加提示，不卸载、不关窗口
                PayWebView(url: url, reloadToken: reloadToken,
                           onFail: { failText = $0 },
                           onLoadOK: { failText = nil },
                           onLoading: { loading = $0 })
                if loading && failText == nil {
                    VStack(spacing: 12) {
                        ProgressView().scaleEffect(1.3)
                        Text("正在打开支付页…").foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
                if let failText {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle).foregroundStyle(.orange)
                        Text("支付页没打开").font(.headline)
                        Text(failText)
                            .font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Text("可以重新加载，或改用浏览器打开支付链接（可能会跳转到麦当劳 App 付款）。订单还在，15 分钟内付款有效。")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            Button("重新加载") {
                                self.failText = nil
                                reloadToken += 1
                            }
                            .buttonStyle(.bordered)
                            Button("用浏览器打开") { openURL(url) }
                                .buttonStyle(.borderedProminent).tint(.orange)
                        }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding()
                }
            }
            .navigationTitle("付款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("浏览器打开") { openURL(url) }
                }
            }
        }
        // 只能点「关闭」关掉，下滑和状态变化都不会把支付页冲掉
        .interactiveDismissDisabled(true)
    }
}
