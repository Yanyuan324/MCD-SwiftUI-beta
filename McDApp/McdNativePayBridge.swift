import Foundation
import McdPayKit
import SwiftUI
import UIKit

private struct McdProvisioningBundle: Codable {
    let session: McdOfficialSession
    let material: McdSigningMaterial
}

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
    @Published var provisioningMessage: String?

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

    /// Stores the two private records in this app's Keychain. Input is never
    /// logged or persisted outside Keychain. Extra fields in the source JSON
    /// (for example a diagnostic note) are ignored by Codable.
    func importProvisioning(_ json: String) async -> Bool {
        do {
            guard let data = json.data(using: .utf8), !data.isEmpty else {
                provisioningMessage = "配置内容为空"
                return false
            }
            let bundle = try JSONDecoder().decode(McdProvisioningBundle.self, from: data)
            try McdKeychain.save(bundle.session, account: "official-session")
            do {
                try McdKeychain.save(bundle.material, account: "signing-material")
            } catch {
                try? McdKeychain.delete(account: "official-session")
                throw error
            }
            await loadConfiguration()
            if configured {
                provisioningMessage = "已保存到本机 Keychain，原生支付入口已启用"
                return true
            }
            provisioningMessage = "已保存，但配置校验未通过：\(statusText ?? "字段不完整")"
            return false
        } catch {
            provisioningMessage = "导入失败：配置不是有效的 JSON 或字段不完整"
            return false
        }
    }

    func clearProvisioning() async {
        try? McdKeychain.delete(account: "signing-material")
        try? McdKeychain.delete(account: "official-session")
        client = nil
        configured = false
        statusText = nil
        provisioningMessage = "本机配置已清除"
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

/// Owner-only configuration screen. It accepts the provisioning JSON through
/// the local clipboard, stores it in this app's Keychain, and never sends it
/// over the network or prints it to logs.
struct McdNativePayProvisioningView: View {
    @ObservedObject var wallet: McdNativeWalletBridge
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("仅用于本人设备。把本机生成的配置 JSON 粘贴到下方并保存；内容只写入 App 自己的 Keychain，不上传、不打印。请勿分享配置文件。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("本机配置 JSON") {
                    Button("从剪贴板粘贴") {
                        if let value = UIPasteboard.general.string, !value.isEmpty {
                            text = value
                            message = "已读取剪贴板内容"
                        } else {
                            message = "剪贴板里没有文本"
                        }
                    }
                    TextEditor(text: $text)
                        .font(.system(.caption, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(minHeight: 190)
                }
                Section {
                    Button("保存到本机 Keychain") {
                        Task {
                            let ok = await wallet.importProvisioning(text)
                            message = wallet.provisioningMessage
                            if ok { text = "" }
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("清除本机配置", role: .destructive) {
                        Task {
                            await wallet.clearProvisioning()
                            text = ""
                            message = wallet.provisioningMessage
                        }
                    }
                }
                if let message {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(wallet.configured ? Color.green : Color.secondary)
                    }
                }
            }
            .navigationTitle("本机支付配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
