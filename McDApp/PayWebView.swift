import SwiftUI
import CoreImage.CIFilterBuiltins
import UIKit
import WebKit

func qrImage(from text: String) -> UIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
    let context = CIContext()
    guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
    return UIImage(cgImage: cg)
}

/// 官方 jumpToApp 页面里的跳转 scheme，openCashierDesk=1 直达该订单收银台。
func mcdCashierURL(orderId: String) -> URL? {
    guard !orderId.isEmpty else { return nil }
    let params = "{\"orderId\":\"\(orderId)\",\"openCashierDesk\":\"1\"}"
    let encoded = params.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? params
    return URL(string: "mcdapp://page?iosPageName=MCDOrderDetailViewController&androidPageName=ComponentOrder&androidPageAction=order_detail&harmonyPageName=OrderDetailPage&parameters=\(encoded)")
}

/// 立即打开麦当劳 App 该订单收银台；没装 App 或打不开时走 fallback（二维码页）。
@MainActor
func openMcdCashier(orderId: String, fallback: @escaping @MainActor () -> Void) {
    guard let url = mcdCashierURL(orderId: orderId),
          UIApplication.shared.canOpenURL(url) else {
        fallback()
        return
    }
    UIApplication.shared.open(url, options: [:]) { ok in
        if !ok { Task { @MainActor in fallback() } }
    }
}

func orderIdFromPayURL(_ url: URL) -> String {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "orderId" })?.value ?? ""
}

struct PaySheetView: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    let url: URL
    @State private var notice: String?

    var jumpURL: URL {
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let orderId = comps.queryItems?.first(where: { $0.name == "orderId" })?.value,
           !orderId.isEmpty,
           let jump = URL(string: "https://m.mcd.cn/mcp/jumpToApp?orderId=\(orderId)") {
            return jump
        }
        return url
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("扫码付款").font(.title2.bold())
                if let img = qrImage(from: jumpURL.absoluteString) {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 260, height: 260)
                        .padding(16)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(radius: 4)
                }
                Text("点下面按钮直接去麦当劳 App 付款。\n不行就保存二维码，用微信扫一扫选相册图片，或用麦当劳 App 扫码付款。订单 15 分钟内付款有效。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Button("打开麦当劳 App 付款") {
                    openMcdCashier(orderId: orderIdFromPayURL(url)) { openURL(jumpURL) }
                }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .controlSize(.large)
                HStack(spacing: 12) {
                    Button("保存二维码到相册") {
                        if let img = qrImage(from: jumpURL.absoluteString) {
                            UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
                            notice = "已保存到相册，去微信扫一扫选这张图"
                        }
                    }
                    .buttonStyle(.bordered)
                    Button("复制链接") {
                        UIPasteboard.general.string = jumpURL.absoluteString
                        notice = "链接已复制"
                    }
                    .buttonStyle(.bordered)
                }
                if let notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.top, 24)
            .navigationTitle("付款")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}


/// 临时测试：App 内 WebView 打开原始 payH5Url，看旧 H5 支付还能不能用。
struct H5PaySheetView: View {
    @Environment(\.dismiss) var dismiss
    let url: URL
    var body: some View {
        NavigationStack {
            H5WebView(url: url)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("H5支付（测试）")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
        }
    }
}

struct H5WebView: UIViewRepresentable {
    let url: URL
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let u = navigationAction.request.url,
                  let scheme = u.scheme?.lowercased() else {
                decisionHandler(.allow); return
            }
            if scheme == "http" || scheme == "https" || scheme == "about" {
                decisionHandler(.allow)
            } else {
                // 微信/支付宝/麦当劳 App 等外部 scheme 交给系统打开，页面留在原地
                UIApplication.shared.open(u, options: [:], completionHandler: nil)
                decisionHandler(.cancel)
            }
        }
    }
}
