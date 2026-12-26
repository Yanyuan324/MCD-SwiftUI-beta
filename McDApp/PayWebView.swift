import SwiftUI
import CoreImage.CIFilterBuiltins
import McdPayKit
import UIKit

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
func openMcdCashier(orderId: String, onOpened: (@MainActor () -> Void)? = nil, fallback: @escaping @MainActor () -> Void) {
    guard let url = mcdCashierURL(orderId: orderId),
          UIApplication.shared.canOpenURL(url) else {
        fallback()
        return
    }
    UIApplication.shared.open(url, options: [:]) { ok in
        Task { @MainActor in
            if ok { onOpened?() } else { fallback() }
        }
    }
}

func orderIdFromPayURL(_ url: URL) -> String {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "orderId" })?.value ?? ""
}

func payIdFromPayURL(_ url: URL) -> String {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "payId" })?.value ?? ""
}

struct PaySheetView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    @StateObject private var nativeWallet = McdNativeWalletBridge.shared
    let url: URL
    @State private var notice: String?
    @State private var showProvisioning = false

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
            VStack(spacing: 14) {
                Text("扫码付款").font(.title2.bold())
                if let img = qrImage(from: jumpURL.absoluteString) {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 205, height: 205)
                        .padding(16)
                        .background(Design.card)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(radius: 4)
                }
                Text("点下面按钮直接去麦当劳 App 付款。\n不行就保存二维码，用微信扫一扫选相册图片，或用麦当劳 App 扫码付款。订单 15 分钟内付款有效。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                if nativeWallet.configured {
                    Button {
                        let orderId = orderIdFromPayURL(url)
                        let payId = payIdFromPayURL(url)
                        Task { await nativeWallet.pay(orderId: orderId, payId: payId) }
                    } label: {
                        if nativeWallet.isPaying {
                            ProgressView()
                        } else {
                            if let cents = nativeWallet.walletBalanceCents {
                                Text("麦钱包余额支付（\(String(format: "¥%.2f", Double(cents) / 100.0))）")
                            } else {
                                Text("App 内用麦钱包支付")
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .foregroundStyle(.white)
                    .controlSize(.large)
                    .disabled(nativeWallet.isPaying || payIdFromPayURL(url).isEmpty || nativeWallet.walletBalanceCents == 0)
                    Button {
                        let orderId = orderIdFromPayURL(url)
                        let payId = payIdFromPayURL(url)
                        Task { await nativeWallet.payWithAlipay(orderId: orderId, payId: payId) }
                    } label: {
                        if nativeWallet.isPaying {
                            ProgressView()
                        } else {
                            Text("App 内用支付宝付款")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.0, green: 0.67, blue: 0.96))
                    .foregroundStyle(.white)
                    .controlSize(.large)
                    .disabled(nativeWallet.isPaying || payIdFromPayURL(url).isEmpty)
                    if let status = nativeWallet.statusText {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                }
                Button(nativeWallet.configured ? "管理本机支付配置" : "导入本机支付配置") {
                    showProvisioning = true
                }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Button("打开麦当劳 App 付款") {
                    openMcdCashier(orderId: orderIdFromPayURL(url), onOpened: { store.markPayJump() }) { openURL(jumpURL) }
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
            .task {
                await nativeWallet.loadConfiguration()
                if nativeWallet.configured { await nativeWallet.refreshWalletBalance() }
            }
            .onChange(of: nativeWallet.refreshToken) { _, _ in
                store.loadOrders()
            }
            .sheet(isPresented: $showProvisioning) {
                McdNativePayProvisioningView(wallet: nativeWallet)
            }
        }
    }
}
