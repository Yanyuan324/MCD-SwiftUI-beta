import Foundation
import UIKit
import AlipaySDK

/// Thin bridge to the official Alipay SDK. Order information is produced and
/// signed by the official McDonald's cashier; this app never holds a merchant
/// private key and never treats the SDK callback alone as proof of payment.
enum McdAlipayLauncher {
    static let callbackScheme = "yanyuanmcd"

    static func pay(orderInfo: String) {
        guard let service = AlipaySDK.defaultService() else { return }
        service.payOrder(orderInfo, fromScheme: callbackScheme) { result in
            let status = (result?["resultStatus"] as? String) ?? ""
            let memo = result?["memo"] as? String
            Task { @MainActor in
                McdNativeWalletBridge.shared.receiveAlipayResult(status: status, memo: memo)
            }
        }
    }

    static func handleReturnURL(_ url: URL) -> Bool {
        guard url.host?.lowercased() == "safepay" else { return false }
        AlipaySDK.defaultService().processOrder(withPaymentResult: url, standbyCallback: { result in
            let status = (result?["resultStatus"] as? String) ?? ""
            let memo = result?["memo"] as? String
            Task { @MainActor in
                McdNativeWalletBridge.shared.receiveAlipayResult(status: status, memo: memo)
            }
        })
        return true
    }
}

final class McDAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey: Any] = [:]
    ) -> Bool {
        McdAlipayLauncher.handleReturnURL(url)
    }
}
