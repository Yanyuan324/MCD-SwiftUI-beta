import SwiftUI
import CoreImage.CIFilterBuiltins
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
                Text("点下面按钮试着直接打开支付（可能唤起麦当劳 App 或微信）。\n不行就保存二维码，用微信扫一扫选相册图片，或用麦当劳 App 扫码付款。订单 15 分钟内付款有效。")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Button("打开支付链接") { openURL(jumpURL) }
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
