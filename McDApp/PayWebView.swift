import SwiftUI
import WebKit

struct PayWebView: UIViewRepresentable {
    let url: URL
    var onFail: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(onFail: onFail) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onFail: () -> Void
        init(onFail: @escaping () -> Void) { self.onFail = onFail }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "http" || scheme == "https" {
                let s = url.absoluteString.lowercased()
                let host = (url.host ?? "").lowercased()
                let appJump = host.hasPrefix("app.") || host.hasPrefix("a.")
                    || s.contains("openapp") || s.contains("applink")
                    || s.contains("universallink") || s.contains("/download")
                decisionHandler(appJump ? .cancel : .allow)
                return
            }
            if scheme == "weixin" || scheme == "alipays" || scheme == "alipay" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            // 其他 scheme（包括唤起麦当劳 App 的）一律拦下，留在支付页内
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onFail()
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onFail()
        }
    }
}

struct PaySheetView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    let url: URL
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle).foregroundStyle(.orange)
                        Text("支付页在 App 内没打开").font(.headline)
                        Text("改用浏览器打开支付链接，可能会跳转到麦当劳 App 付款。")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("用浏览器打开") { openURL(url) }
                            .buttonStyle(.borderedProminent).tint(.orange)
                    }
                    .padding()
                } else {
                    PayWebView(url: url) { failed = true }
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
    }
}
