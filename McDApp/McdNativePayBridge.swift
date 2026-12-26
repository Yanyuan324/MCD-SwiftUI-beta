import Foundation
import McdPayKit
import SwiftUI

/// UI state bridge for the native McWallet payment path.
///
/// Provisioning writes two Keychain records (not UserDefaults, not source):
///   account "official-session"   -> McdOfficialSession
///   account "signing-material"   -> McdSigningMaterial
/// Until both exist the existing official-app jump remains the only path.
@MainActor
final class McdNativeWalletBridge: ObservableObject {
    @Published var configured = false
    @Published var isPaying = false
    @Published var statusText: String?
    @Published var refreshToken = 0

    private var client: McdNativePayClient?

    func loadConfiguration() async {
        do {
            guard let session = try McdKeychain.load(McdOfficialSession.self, account: "official-session"),
                  let material = try McdKeychain.load(McdSigningMaterial.self, account: "signing-material") else {
                configured = false
                return
            }
            client = try McdNativePayClient(session: session, material: material)
            configured = true
        } catch {
            client = nil
            configured = false
            statusText = error.localizedDescription
        }
    }

    func pay(orderId: String, payId: String, expectedAmountCents: Int? = nil) async {
        guard let client else {
            statusText = "尚未导入本人官方客户端会话"
            return
        }
        guard !isPaying else { return }
        isPaying = true
        statusText = "正在核对订单、收银台和麦钱包余额…"
        defer { isPaying = false }
        do {
            let outcome = try await client.pay(
                orderId: orderId, payId: payId, expectedAmountCents: expectedAmountCents
            )
            switch outcome {
            case .paid(let amountCents, let walletDeltaCents):
                statusText = "麦钱包支付成功：\(yuan(amountCents))，余额减少 \(yuan(walletDeltaCents))"
                refreshToken += 1
            case .officialPaidButNotReconciled:
                statusText = "官方收银台显示已支付；请刷新官方订单确认，不要重复支付"
                refreshToken += 1
            case .pending(let orderStatus, let cashierStatus, _):
                statusText = "支付结果确认中（订单：\(orderStatus ?? "-")，收银台：\(cashierStatus ?? "-")）。不要重复支付，稍后刷新订单。"
                refreshToken += 1
            case .officialVerificationRequired:
                statusText = "官方要求支付密码或风险验证，本次未发起扣款。请用下方官方 App 完成。"
            case .unknown(let reason):
                statusText = "结果未知：\(reason)"
                refreshToken += 1
            }
        } catch {
            statusText = error.localizedDescription
        }
    }

    private func yuan(_ cents: Int) -> String {
        String(format: "¥%.2f", Double(cents) / 100.0)
    }
}
