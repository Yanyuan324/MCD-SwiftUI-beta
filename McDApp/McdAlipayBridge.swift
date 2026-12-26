import Foundation
import UIKit
import AlipaySDK

/// Thin bridge to the official Alipay SDK. Order information is produced and
/// signed by the official McDonald's cashier; this app never holds a merchant
/// private key and never treats the SDK callback alone as proof of payment.
@MainActor
enum McdAlipayLauncher {
    static let callbackScheme = "yanyuanmcd"

    static func pay(orderInfo: String) {
        guard let service = AlipaySDK.defaultService() else { return }
        // Required by the pinned SDK with Xcode 26+ so window-backed payment
        // presentation has a host. Prefer the key window of the active scene.
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let active = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        service.targetWindow = active?.windows.first(where: { $0.isKeyWindow }) ?? active?.windows.first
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
