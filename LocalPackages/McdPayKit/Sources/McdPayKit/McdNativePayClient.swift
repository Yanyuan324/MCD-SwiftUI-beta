import CoreFoundation
import CryptoKit
import Foundation

#if canImport(Darwin)
import Darwin
#endif

public enum McdNativePayError: LocalizedError, Sendable {
    case invalidSigningMaterial
    case invalidSession
    case invalidOrderOrPayID
    case invalidWalletSequence
    case anotherPaymentInProgress
    case journalFailure
    case transport(method: String, path: String)
    case invalidResponse(status: Int)
    case sessionExpired
    case apiRejected(status: Int, code: String?, message: String?)
    case walletMemberMismatch
    case walletBalanceUnavailable
    case orderIdentityChanged
    case orderSchemaChanged
    case orderNotPayable
    case amountChanged(expectedCents: Int, actualCents: Int)
    case insufficientWalletBalance(requiredCents: Int, availableCents: Int)
    case cashierAmountOrChannelChanged
    case walletRequiresOfficialAction(String?)
    case officialPaymentVerificationRequired
    case walletTokenUnavailable
    case deviceRuntimeUnavailable

    public var errorDescription: String? {
        switch self {
        case .invalidSigningMaterial:
            return "官方客户端签名材料不完整"
        case .invalidSession:
            return "官方会员会话字段不完整"
        case .invalidOrderOrPayID:
            return "订单号或支付单号格式不正确"
        case .invalidWalletSequence:
            return "预支付返回的钱包流水号格式不正确"
        case .anotherPaymentInProgress:
            return "已有一笔支付正在处理中，请勿重复点击"
        case .journalFailure:
            return "无法写入本机支付尝试日志，已停止，不会发送扣款"
        case .transport:
            return "网络异常或响应不完整；写请求结果未知时只能查询原单，不能重试扣款"
        case .invalidResponse(let status):
            return "服务返回了无法解析的内容（HTTP \(status)）"
        case .sessionExpired:
            return "官方会话无效或已过期，需要重新获取本人官方客户端会话"
        case .apiRejected(let status, let code, let message):
            return "麦当劳接口拒绝请求（HTTP \(status)，code \(code ?? "-")）：\(message ?? "无错误说明")"
        case .walletMemberMismatch:
            return "钱包响应的会员与当前导入会话不一致"
        case .walletBalanceUnavailable:
            return "无法从钱包响应读取余额"
        case .orderIdentityChanged:
            return "官方返回的订单号或 payId 与待支付订单不一致"
        case .orderSchemaChanged:
            return "订单或收银台字段结构无法识别，已停止"
        case .orderNotPayable:
            return "订单当前不是可支付状态，或已接近支付超时"
        case .amountChanged(let expected, let actual):
            return "应付金额发生变化（确认 \(expected) 分，官方当前 \(actual) 分）"
        case .insufficientWalletBalance(let required, let available):
            return "麦钱包余额不足：需要 \(required) 分，可用 \(available) 分；请在官方入口充值或换支付方式"
        case .cashierAmountOrChannelChanged:
            return "收银台金额或麦钱包渠道状态发生变化，已停止"
        case .walletRequiresOfficialAction(let status):
            return "麦钱包当前需要官方端处理（freePayStatus=\(status ?? "nil")），请回官方 App"
        case .officialPaymentVerificationRequired:
            return "官方要求支付密码或风险验证，请回官方 App 完成"
        case .walletTokenUnavailable:
            return "未能取得麦钱包消费令牌，未发起扣款"
        case .deviceRuntimeUnavailable:
            return "无法取得当前设备时间元数据，未发起预支付"
        }
    }
}

/// A reconciled view of the official order, cashier and wallet balance.
public struct McdPaymentSnapshot: Sendable {
    public let orderId: String
    public let payId: String
    public let orderStatusTitle: String
    public let cashierPayStatus: String
    public let amountCents: Int
    public let walletCents: Int
    public let leftPaySecond: Int?
    public let paymentChannel: String?
}

public enum McdNativePaymentOutcome: Sendable {
    /// Cashier says PAID; channel is ARCHCARD; paid amount and wallet delta match.
    case paid(amountCents: Int, walletDeltaCents: Int)
    /// Official cashier says PAID, but this attempt could not be fully bound to it.
    case officialPaidButNotReconciled(orderStatus: String?, cashierStatus: String?)
    /// A write may have happened. Query the original order; never resend it.
    case pending(orderStatus: String?, cashierStatus: String?, walletCents: Int?)
    /// The official backend asked for password/risk verification. No consume was sent.
    case officialVerificationRequired
    /// The result is unknown or the follow-up status read failed. Query only.
    case unknown(String)
}

/// One-time external wallet channels verified against the official iOS cashier.
public enum McdExternalChannel: String, Codable, Sendable {
    case alipay = "ALI"
    case wechat = "WX"
}

/// Decoded `channelPayData` for `payChannel="WX"`.
/// Feed these values to the WeChat OpenSDK `PayReq` in the calling app.
public struct McdWeChatPayRequest: Codable, Equatable, Sendable {
    public let appID: String
    public let partnerID: String
    public let prepayID: String
    public let packageValue: String
    public let nonceStr: String
    public let timestamp: String
    public let sign: String

    enum CodingKeys: String, CodingKey {
        case appID = "appid", partnerID = "partnerid", prepayID = "prepayid"
        case packageValue = "package", nonceStr = "noncestr", timestamp, sign
    }
}

/// Decoded `channelPayData` for `payChannel="ALI"`.
/// `orderInfo` is the URL-encoded, signed `alipay.trade.app.pay` request string
/// normally handed to Alipay SDK `payV2`.
public struct McdAlipayAppPayPayload: Codable, Equatable, Sendable {
    public let appID: String
    public let bizContent: String
    public let charset: String
    public let format: String
    public let method: String
    public let notifyURL: String
    public let sign: String
    public let signType: String
    public let timestamp: String
    public let version: String

    enum CodingKeys: String, CodingKey {
        case appID = "app_id", bizContent = "biz_content", charset, format, method
        case notifyURL = "notify_url", sign, signType = "sign_type", timestamp, version
    }

    public var orderInfo: String {
        let pairs = [
            ("app_id", appID), ("biz_content", bizContent), ("charset", charset),
            ("format", format), ("method", method), ("notify_url", notifyURL),
            ("sign", sign), ("sign_type", signType), ("timestamp", timestamp),
            ("version", version),
        ]
        return pairs.sorted { $0.0 < $1.0 }
            .map { "\($0.0)=\(Self.encode($0.1))" }
            .joined(separator: "&")
    }

    /// RFC 3986 unreserved bytes only. In particular `/`, `+`, `=` and `:`
    /// inside `notify_url`, `sign` and `biz_content` must be percent-encoded.
    private static func encode(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E:
                out.append(Character(UnicodeScalar(byte)))
            default:
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }
}

public enum McdExternalPayInstruction: Sendable {
    case alipay(McdAlipayAppPayPayload)
    case wechat(McdWeChatPayRequest)
    /// Official password / risk challenge; no external payment request is valid.
    case officialVerificationRequired
    /// This order was already attempted. The associated value is read-only.
    case alreadyAttempted(McdNativePaymentOutcome)
    /// The preorder write may or may not have reached the server. Query only.
    case unknown(String)
}

/// Native McWallet settlement for an order already created by the official MCP.
///
/// This type deliberately has no generic path/method escape hatch. Only the
/// researched cashier, token, balance and wallet-consume operations exist.
public actor McdNativePayClient {
    private let session: McdOfficialSession
    private let material: McdSigningMaterial
    private let http: URLSession
    private let journalURL: URL
    private var records: [String: McdPaymentRecord]
    private var inFlightOrderID: String?

    public init(
        session: McdOfficialSession,
        material: McdSigningMaterial,
        journalDirectory: URL? = nil
    ) throws {
        guard !material.hmacKeyID.isEmpty, !material.hmacSecret.isEmpty,
              material.hmacSecret.allSatisfy({ $0.isASCII }),
              !material.walletAppID.isEmpty, !material.walletVersion.isEmpty,
              !material.walletSignKey.isEmpty else {
            throw McdNativePayError.invalidSigningMaterial
        }
        guard !session.sid.isEmpty, !session.deviceToken.isEmpty, !session.meddyId.isEmpty,
              !session.ct.isEmpty, !session.v.isEmpty, !session.language.isEmpty else {
            throw McdNativePayError.invalidSession
        }
        self.session = session
        self.material = material

        let fileManager = FileManager.default
        let base = journalDirectory ?? fileManager.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0].appendingPathComponent("McdNativePay", isDirectory: true)
        try fileManager.createDirectory(
            at: base, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let journal = base.appendingPathComponent("attempts.json")
        self.journalURL = journal
        self.records = try Self.loadJournal(journal)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.http = URLSession(
            configuration: configuration,
            delegate: McdNoRedirectDelegate(),
            delegateQueue: nil
        )
    }

    // MARK: - Public read-only surface

    public func walletBalanceCents() async throws -> Int {
        let value = try await api(
            method: "GET", path: "/bff/member/mwallet/balance", business: ("1006", "501")
        )
        guard let data = value as? [String: Any] else {
            throw McdNativePayError.walletBalanceUnavailable
        }
        if let member = text(data["userId"]), member != session.meddyId {
            throw McdNativePayError.walletMemberMismatch
        }
        guard let balance = moneyCents(data["balance"]) else {
            throw McdNativePayError.walletBalanceUnavailable
        }
        return balance
    }

    public func snapshot(orderId: String, payId: String) async throws -> McdPaymentSnapshot {
        try validateIDs(orderId: orderId, payId: payId)
        return try await fetchState(orderId: orderId, payId: payId).summary
    }

    /// Some MCP payment links only carry `orderId`. Resolve the cashier's
    /// `payId` from the signed-in member's own official order before enabling
    /// a payment button; never guess an identifier from another order.
    public func resolvePayId(orderId: String) async throws -> String {
        guard isValidID(orderId) else { throw McdNativePayError.invalidOrderOrPayID }
        let value = try await api(
            method: "GET", path: "/bff/order/orders/\(orderId)", business: ("1023", "202")
        )
        guard let order = value as? [String: Any],
              let actualOrderID = text(order["orderId"]), actualOrderID == orderId,
              let payId = text(order["payId"]), isValidID(payId) else {
            throw McdNativePayError.orderSchemaChanged
        }
        return payId
    }

    /// Read-only reconciliation for a previous native attempt, if this device
    /// has a journal entry for the order.
    public func reconcileRemembered(orderId: String, payId: String) async -> McdNativePaymentOutcome? {
        guard let record = records[orderId] else { return nil }
        guard record.payId == payId else {
            return .unknown("本机该订单号关联了不同的 payId，请到官方 App 核对")
        }
        return await reconcile(record: record)
    }

    // MARK: - Official one-time Alipay / WeChat Pay preorder

    /// Ask the official cashier to prepare an `alipay.trade.app.pay` or WeChat
    /// App Pay transaction for an existing unpaid order.
    ///
    /// Verified against official iOS traffic on 2026-12-26:
    /// - `payChannel`: `"ALI"` or `"WX"` (not `"ALIPAY"` / `"WECHAT"`)
    /// - one-time payment uses `freePayFlg: false`, `source: 0`
    /// - response `data.channelPayData` is a JSON string, not an object
    ///
    /// The official signed payload is checkout-bound and short-lived. This
    /// method never retries the financial POST. Passwordless contracts are a
    /// separate `/bff/cashier/freepay/*` flow and are deliberately not touched.
    public func beginExternalPayment(
        orderId: String,
        payId: String,
        channel: McdExternalChannel,
        expectedAmountCents: Int? = nil
    ) async throws -> McdExternalPayInstruction {
        try validateIDs(orderId: orderId, payId: payId)
        if let expectedAmountCents, expectedAmountCents <= 0 {
            throw McdNativePayError.amountChanged(expectedCents: expectedAmountCents, actualCents: 0)
        }
        guard inFlightOrderID == nil else { throw McdNativePayError.anotherPaymentInProgress }
        inFlightOrderID = orderId
        defer { inFlightOrderID = nil }

        if let existing = records[orderId] {
            guard existing.payId == payId else {
                return .unknown("本机该订单号关联了不同的 payId，请到官方 App 核对")
            }
            return .alreadyAttempted(await reconcile(record: existing))
        }

        // Read-only gates before the single financial write.
        let state = try await fetchState(orderId: orderId, payId: payId)
        let summary = state.summary
        guard summary.cashierPayStatus != "PAID" else {
            return .alreadyAttempted(.officialPaidButNotReconciled(
                orderStatus: summary.orderStatusTitle, cashierStatus: summary.cashierPayStatus
            ))
        }
        guard summary.orderStatusTitle == "待支付",
              (summary.leftPaySecond ?? 0) > 30,
              isFalsy(state.order["realPayAmount"]),
              summary.cashierPayStatus == "PAYING" else {
            throw McdNativePayError.orderNotPayable
        }
        if let expectedAmountCents, expectedAmountCents != summary.amountCents {
            throw McdNativePayError.amountChanged(
                expectedCents: expectedAmountCents, actualCents: summary.amountCents
            )
        }

        // On iOS this reads the same two metadata paths as the captured client.
        let deviceMetadata = try McdDeviceRuntime.updateMetadata()
        let record = McdPaymentRecord(
            orderId: orderId, payId: payId, amountCents: summary.amountCents,
            walletBeforeCents: summary.walletCents, stage: .externalPreorderSending,
            updatedAt: Date(), note: channel.rawValue
        )
        do {
            try claim(record)
        } catch {
            throw McdNativePayError.journalFailure
        }

        // Exact wire shape observed from the official iOS client:
        // {"freePayFlg":false,"devSysUpdt":"…","source":0,"payChannel":"ALI|WX","payId":"…"}
        let rawBody = "{\"freePayFlg\":false,\"devSysUpdt\":\"\(deviceMetadata)\","
            + "\"source\":0,\"payChannel\":\"\(channel.rawValue)\",\"payId\":\"\(payId)\"}"
        let value: Any
        do {
            value = try await api(
                method: "POST", path: "/bff/cashier/preorder",
                business: ("1002", "501"), body: Data(rawBody.utf8)
            )
        } catch {
            return await markExternalUnknown(orderId: orderId, note: "external_preorder_result_unknown")
        }
        guard let data = value as? [String: Any] else {
            return await markExternalUnknown(orderId: orderId, note: "external_preorder_shape_unknown")
        }
        if !isFalsy(data["securityContext"]) {
            try? setStage(orderId: orderId, stage: .verificationRequired, note: channel.rawValue)
            return .officialVerificationRequired
        }
        guard text(data["responseCode"]) == "SUCCESS",
              text(data["payStatus"]) == "PAYING",
              text(data["channelPayDestination"]) == channel.rawValue,
              text(data["orderId"]) == orderId,
              text(data["payId"]) == payId,
              let encoded = text(data["channelPayData"]),
              let decoded = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any] else {
            return await markExternalUnknown(orderId: orderId, note: "external_preorder_not_accepted")
        }

        let instruction: McdExternalPayInstruction
        switch channel {
        case .wechat:
            guard let appID = text(decoded["appid"]), !appID.isEmpty,
                  let partnerID = text(decoded["partnerid"]), !partnerID.isEmpty,
                  let prepayID = text(decoded["prepayid"]), !prepayID.isEmpty,
                  let packageValue = text(decoded["package"]), !packageValue.isEmpty,
                  let nonceStr = text(decoded["noncestr"]), !nonceStr.isEmpty,
                  let timestamp = text(decoded["timestamp"]), !timestamp.isEmpty,
                  let sign = text(decoded["sign"]), !sign.isEmpty else {
                return await markExternalUnknown(orderId: orderId, note: "wechat_payload_invalid")
            }
            instruction = .wechat(McdWeChatPayRequest(
                appID: appID, partnerID: partnerID, prepayID: prepayID,
                packageValue: packageValue, nonceStr: nonceStr, timestamp: timestamp, sign: sign
            ))
        case .alipay:
            guard let appID = text(decoded["app_id"]), !appID.isEmpty,
                  let bizContent = text(decoded["biz_content"]), !bizContent.isEmpty,
                  let charset = text(decoded["charset"]), !charset.isEmpty,
                  let format = text(decoded["format"]), !format.isEmpty,
                  let method = text(decoded["method"]), method == "alipay.trade.app.pay",
                  let notifyURL = text(decoded["notify_url"]), !notifyURL.isEmpty,
                  let sign = text(decoded["sign"]), !sign.isEmpty,
                  let signType = text(decoded["sign_type"]), signType == "RSA2",
                  let timestamp = text(decoded["timestamp"]), !timestamp.isEmpty,
                  let version = text(decoded["version"]), !version.isEmpty else {
                return await markExternalUnknown(orderId: orderId, note: "alipay_payload_invalid")
            }
            instruction = .alipay(McdAlipayAppPayPayload(
                appID: appID, bizContent: bizContent, charset: charset, format: format,
                method: method, notifyURL: notifyURL, sign: sign, signType: signType,
                timestamp: timestamp, version: version
            ))
        }
        try? setStage(orderId: orderId, stage: .externalPreorderAccepted, note: channel.rawValue)
        return instruction
    }

    private func markExternalUnknown(orderId: String, note: String) async -> McdExternalPayInstruction {
        try? setStage(orderId: orderId, stage: .unknown, note: note)
        return .unknown("外部支付预下单结果未知；请仅查询原订单，不要重复发起支付")
    }

    // MARK: - The only financial operation

    /// Pay an existing unpaid official order from the member's stored-value
    /// McWallet balance. There are no automatic retries.
    ///
    /// If any financial write was claimed for this `orderId` earlier, the call
    /// becomes read-only and never sends preorder/consume again.
    public func pay(
        orderId: String,
        payId: String,
        expectedAmountCents: Int? = nil
    ) async throws -> McdNativePaymentOutcome {
        try validateIDs(orderId: orderId, payId: payId)
        if let expectedAmountCents, expectedAmountCents <= 0 {
            throw McdNativePayError.amountChanged(expectedCents: expectedAmountCents, actualCents: 0)
        }
        guard inFlightOrderID == nil else { throw McdNativePayError.anotherPaymentInProgress }
        inFlightOrderID = orderId
        defer { inFlightOrderID = nil }

        // Never retry preorder/consume for an order this app already touched.
        if let existing = records[orderId] {
            guard existing.payId == payId else {
                return .unknown("本机该订单号关联了不同的 payId，请到官方 App 核对")
            }
            return await reconcile(record: existing)
        }

        // ---- Read-only gates before any financial write. ----
        let state = try await fetchState(orderId: orderId, payId: payId)
        let summary = state.summary
        guard summary.cashierPayStatus != "PAID" else {
            return .officialPaidButNotReconciled(
                orderStatus: summary.orderStatusTitle, cashierStatus: summary.cashierPayStatus
            )
        }
        guard summary.orderStatusTitle == "待支付",
              (summary.leftPaySecond ?? 0) > 30,
              isFalsy(state.order["realPayAmount"]),
              summary.cashierPayStatus == "PAYING" else {
            throw McdNativePayError.orderNotPayable
        }
        if let expectedAmountCents, expectedAmountCents != summary.amountCents {
            throw McdNativePayError.amountChanged(
                expectedCents: expectedAmountCents, actualCents: summary.amountCents
            )
        }
        guard summary.walletCents >= summary.amountCents else {
            throw McdNativePayError.insufficientWalletBalance(
                requiredCents: summary.amountCents, availableCents: summary.walletCents
            )
        }

        let channelsValue = try await api(
            method: "GET", path: "/bff/cashier/channels",
            params: [
                ("payId", payId), ("orderId", orderId),
                ("mcdId", session.meddyId), ("source", "0"),
            ],
            business: ("1001", "501")
        )
        guard let channels = channelsValue as? [String: Any],
              let channelRows = channels["channelInfos"] as? [[String: Any]],
              let cashierTotal = integer(channels["realTotalAmount"]),
              cashierTotal == summary.amountCents else {
            throw McdNativePayError.cashierAmountOrChannelChanged
        }
        let walletChannels = channelRows.filter { text($0["code"]) == "ARCHCARD" }
        guard walletChannels.count == 1 else {
            throw McdNativePayError.cashierAmountOrChannelChanged
        }
        let freePayStatus = text(walletChannels[0]["freePayStatus"])
        guard freePayStatus == "1" || freePayStatus == "4" else {
            throw McdNativePayError.walletRequiresOfficialAction(freePayStatus)
        }
        let freePayFlag = freePayStatus == "4"

        // On iOS this reads the same two metadata paths as the researched
        // client. A sandbox that cannot stat either path must fall back to the
        // official app instead of inventing a value.
        let deviceMetadata = try McdDeviceRuntime.updateMetadata()

        // Persist the claim BEFORE the first financial write. If this fails,
        // nothing is sent.
        let initial = McdPaymentRecord(
            orderId: orderId, payId: payId, amountCents: summary.amountCents,
            walletBeforeCents: summary.walletCents, stage: .preorderSending,
            updatedAt: Date(), note: nil
        )
        do {
            try claim(initial)
        } catch {
            throw McdNativePayError.journalFailure
        }

        // ---- POST /bff/cashier/preorder (write #1) ----
        let preorderJSON = "{\"payId\":\"\(payId)\",\"payChannel\":\"ARCHCARD\","
            + "\"freePayFlg\":\(freePayFlag ? "true" : "false"),"
            + "\"devSysUpdt\":\"\(deviceMetadata)\",\"source\":\"0\"}"
        let preorderValue: Any
        do {
            preorderValue = try await api(
                method: "POST", path: "/bff/cashier/preorder",
                business: ("1002", "501"), body: Data(preorderJSON.utf8)
            )
        } catch {
            return await markUnknownAndReconcile(orderId: orderId, note: "preorder_result_unknown")
        }
        guard let preorder = preorderValue as? [String: Any] else {
            return await markUnknownAndReconcile(orderId: orderId, note: "preorder_shape_unknown")
        }

        // Password / risk challenge is owned by the official app. No consume
        // request has been sent at this point.
        if !isFalsy(preorder["securityContext"]) {
            try? setStage(orderId: orderId, stage: .verificationRequired, note: nil)
            return .officialVerificationRequired
        }
        guard text(preorder["responseCode"]) == "SUCCESS",
              text(preorder["payStatus"]) == "PAYING",
              text(preorder["channelPayDestination"]) == "ARCHCARD",
              text(preorder["orderId"]) == orderId else {
            return await markUnknownAndReconcile(orderId: orderId, note: "preorder_not_accepted")
        }

        // ---- Read-only checks between the two writes. ----
        let sequence: String
        do {
            guard let encoded = text(preorder["channelPayData"]),
                  let decoded = try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any],
                  let value = text(decoded["bizSeqNo"]), isValidWalletSequence(value) else {
                return await markUnknownAndReconcile(orderId: orderId, note: "sequence_invalid")
            }
            sequence = value
            try setStage(orderId: orderId, stage: .preorderAccepted, note: nil)

            let cashier = try await cashierStatus(payId: payId, orderId: orderId)
            guard text(cashier["payStatus"]) == "PAYING" else {
                return await markUnknownAndReconcile(orderId: orderId, note: "cashier_changed_after_preorder")
            }

            // The wallet token is fetched AFTER preorder, as in the researched
            // client. Earlier tokens may be invalidated by preorder.
        } catch {
            return await markUnknownAndReconcile(orderId: orderId, note: "preorder_followup_unknown")
        }

        let walletToken: String
        do {
            let tokenValue = try await api(
                method: "GET", path: "/bff/member/mwallet/token", business: ("1005", "501")
            )
            guard let value = tokenValue as? String, !value.isEmpty else {
                return await markUnknownAndReconcile(orderId: orderId, note: "wallet_token_missing")
            }
            walletToken = value
        } catch {
            return await markUnknownAndReconcile(orderId: orderId, note: "wallet_token_read_failed")
        }

        // Claim the second and final write before dispatch.
        do {
            try setStage(orderId: orderId, stage: .consumeSending, note: nil)
        } catch {
            return await markUnknownAndReconcile(orderId: orderId, note: "consume_claim_failed")
        }

        // ---- China UMS stored-value wallet consume (write #2) ----
        let consumeResult: (status: Int, payload: [String: Any])
        do {
            consumeResult = try await consume(sequence: sequence, walletToken: walletToken)
        } catch {
            return await markUnknownAndReconcile(orderId: orderId, note: "consume_result_unknown")
        }
        guard consumeResult.status == 200, text(consumeResult.payload["code"]) == "0" else {
            return await markUnknownAndReconcile(
                orderId: orderId, note: "consume_http_\(consumeResult.status)_code_\(text(consumeResult.payload["code"]) ?? "nil")"
            )
        }
        try? setStage(orderId: orderId, stage: .consumeAccepted, note: nil)

        // The consume response can precede the settled order/cashier view.
        // From here on: read-only confirmation only, never resend consume.
        return await confirmWithReadOnlyPolling(orderId: orderId)
    }

    // MARK: - Reconciliation

    private func confirmWithReadOnlyPolling(orderId: String) async -> McdNativePaymentOutcome {
        guard let record = records[orderId] else {
            return .unknown("缺少本机支付尝试记录，请只读查询官方订单")
        }
        var outcome = await reconcile(record: record)
        for delay in [1.0, 2.0, 4.0] {
            switch outcome {
            case .pending, .unknown:
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let latest = records[orderId] else { break }
                outcome = await reconcile(record: latest)
            default:
                break
            }
            if case .pending = outcome { continue }
            if case .unknown = outcome { continue }
            break
        }
        return outcome
    }

    private func markUnknownAndReconcile(orderId: String, note: String) async -> McdNativePaymentOutcome {
        try? setStage(orderId: orderId, stage: .unknown, note: note)
        guard let record = records[orderId] else {
            return .unknown("支付结果未知，请只读查询官方订单，不要重试扣款")
        }
        return await reconcile(record: record)
    }

    private func reconcile(record: McdPaymentRecord) async -> McdNativePaymentOutcome {
        do {
            let state = try await fetchState(orderId: record.orderId, payId: record.payId)
            let cashierStatus = state.summary.cashierPayStatus
            if cashierStatus == "PAID" {
                let delta = (record.walletBeforeCents ?? state.summary.walletCents) - state.summary.walletCents
                let paidCents = moneyCents(state.order["realPayAmount"])
                if text(state.order["paymentChannel"]) == "ARCHCARD",
                   paidCents == record.amountCents,
                   record.walletBeforeCents != nil,
                   delta == record.amountCents {
                    try? setStage(orderId: record.orderId, stage: .paid, note: nil)
                    return .paid(amountCents: record.amountCents, walletDeltaCents: delta)
                }
                try? setStage(orderId: record.orderId, stage: .officialPaidNotReconciled, note: nil)
                return .officialPaidButNotReconciled(
                    orderStatus: state.summary.orderStatusTitle, cashierStatus: cashierStatus
                )
            }
            return .pending(
                orderStatus: state.summary.orderStatusTitle,
                cashierStatus: cashierStatus,
                walletCents: state.summary.walletCents
            )
        } catch {
            return .unknown("状态核对失败：\(error.localizedDescription)。只读查询官方订单，不要重试扣款")
        }
    }

    // MARK: - Fixed-origin API operations

    private struct FetchedState {
        let summary: McdPaymentSnapshot
        let order: [String: Any]
        let cashier: [String: Any]
    }

    private func fetchState(orderId: String, payId: String) async throws -> FetchedState {
        let orderValue = try await api(
            method: "GET", path: "/bff/order/orders/\(orderId)", business: ("1023", "202")
        )
        guard let order = orderValue as? [String: Any],
              let actualOrderID = text(order["orderId"]),
              let actualPayID = text(order["payId"]) else {
            throw McdNativePayError.orderSchemaChanged
        }
        guard actualOrderID == orderId, actualPayID == payId else {
            throw McdNativePayError.orderIdentityChanged
        }

        let cashier = try await cashierStatus(payId: payId, orderId: orderId)
        let wallet = try await walletBalanceCents()
        guard let amount = moneyCents(order["realTotalAmount"]),
              let title = text(order["orderStatusTitle"]),
              let payStatus = text(cashier["payStatus"]) else {
            throw McdNativePayError.orderSchemaChanged
        }
        let summary = McdPaymentSnapshot(
            orderId: orderId, payId: payId, orderStatusTitle: title,
            cashierPayStatus: payStatus, amountCents: amount, walletCents: wallet,
            leftPaySecond: integer(order["leftPaySecond"]),
            paymentChannel: text(order["paymentChannel"])
        )
        return FetchedState(summary: summary, order: order, cashier: cashier)
    }

    private func cashierStatus(payId: String, orderId: String) async throws -> [String: Any] {
        let value = try await api(
            method: "GET", path: "/bff/cashier/\(payId)/status",
            params: [("source", "0")], business: ("1003", "501")
        )
        guard let cashier = value as? [String: Any] else {
            throw McdNativePayError.orderSchemaChanged
        }
        if let actualOrderID = text(cashier["orderId"]), actualOrderID != orderId {
            throw McdNativePayError.orderIdentityChanged
        }
        if let actualPayID = text(cashier["payId"]), actualPayID != payId {
            throw McdNativePayError.orderIdentityChanged
        }
        return cashier
    }

    /// Only the fixed API origin is reachable through this function.
    func api(
        method: String,
        path: String,
        params: [(String, String)] = [],
        business: (String, String)?,
        body: Data? = nil
    ) async throws -> Any {
        let query = McdV4Signer.encodedQuery(params)
        let urlString = "https://api.mcd.cn" + path + (query.isEmpty ? "" : "?" + query)
        guard let url = URL(string: urlString) else {
            throw McdNativePayError.transport(method: method, path: path)
        }
        let moment = Date()
        let headers = requestHeaders(
            method: method, path: path, query: query, business: business,
            body: body ?? Data(), moment: moment
        )
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 25
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch {
            throw McdNativePayError.transport(method: method, path: path)
        }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw McdNativePayError.transport(method: method, path: path)
        }
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw McdNativePayError.invalidResponse(status: httpResponse.statusCode)
        }
        let code = text(payload["code"])
        if httpResponse.statusCode == 401 || code == "401" {
            throw McdNativePayError.sessionExpired
        }
        guard httpResponse.statusCode == 200, (payload["success"] as? Bool) == true else {
            throw McdNativePayError.apiRejected(
                status: httpResponse.statusCode, code: code, message: text(payload["message"])
            )
        }
        return payload["data"] ?? [String: Any]()
    }

    private func consume(sequence: String, walletToken: String) async throws -> (status: Int, payload: [String: Any]) {
        let timestamp = String(Int(Date().timeIntervalSince1970) * 1000)
        let bodyString = "{\"bizSeqNo\":\"\(sequence)\"}"
        let signature = McdV4Signer.walletSignature(
            material: material, timestampMilliseconds: timestamp, asciiBody: bodyString
        )
        // Parameter order and percent encoding mirror the researched client.
        let query = [
            ("appId", material.walletAppID), ("version", material.walletVersion),
            ("signKey", material.walletSignKey), ("timestamp", timestamp),
            ("sign", signature), ("token", walletToken),
        ].map { "\(McdV4Signer.percentEncode($0.0))=\(McdV4Signer.percentEncode($0.1))" }
            .joined(separator: "&")
        guard let url = URL(string: "https://spurcard.chinaums.com/v1/h5/front/consume/transConsume?" + query) else {
            throw McdNativePayError.transport(method: "POST", path: "/wallet/consume")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(bodyString.utf8)
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch {
            // Do not surface the underlying error: the URL contains the wallet
            // token and signature.
            throw McdNativePayError.transport(method: "POST", path: "/wallet/consume")
        }
        guard let httpResponse = response as? HTTPURLResponse,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw McdNativePayError.transport(method: "POST", path: "/wallet/consume")
        }
        return (httpResponse.statusCode, payload)
    }

    private func requestHeaders(
        method: String,
        path: String,
        query: String,
        business: (String, String)?,
        body: Data,
        moment: Date
    ) -> [String: String] {
        let seconds = moment.timeIntervalSince1970
        let nonce = String(Int(seconds * 1000)) + String(Int.random(in: 0..<1_000_000))
        var headers: [String: String] = [
            "User-Agent": "McdApp (iOS)",
            "Accept": "application/json",
            "Content-Type": "application/json; charset=utf-8",
            "sid": session.sid,
            "token": session.deviceToken,
            "sv": "v4",
            "st": String(Int(seconds.rounded())),
            "nonce": nonce,
            "ct": session.ct,
            "v": session.v,
            "language": session.language,
            "x-mcd-gw-v": "1",
        ]
        if let business {
            headers["biz_from"] = business.0
            headers["biz_scenario"] = business.1
        }
        if !session.meddyId.isEmpty { headers["meddyid"] = session.meddyId }
        if let value = session.routingId, !value.isEmpty { headers["routingid"] = value }
        if let value = session.tid, !value.isEmpty { headers["tid"] = value }
        if let value = session.riskDeviceId, !value.isEmpty { headers["d"] = value }
        let signed = McdV4Signer.sign(
            headers: headers, material: material, moment: moment,
            method: method, path: path, query: query, body: body
        )
        headers["authorization"] = signed.authorization
        headers["x-hmac-digest"] = signed.hmacDigest
        return headers
    }

    // MARK: - Journal

    private enum McdPaymentStage: String, Codable {
        case preorderSending, preorderAccepted, consumeSending, consumeAccepted
        case externalPreorderSending, externalPreorderAccepted
        case verificationRequired, unknown, paid, officialPaidNotReconciled
    }

    private struct McdPaymentRecord: Codable {
        let orderId: String
        let payId: String
        let amountCents: Int
        let walletBeforeCents: Int?
        var stage: McdPaymentStage
        var updatedAt: Date
        var note: String?
    }

    private static func loadJournal(_ url: URL) throws -> [String: McdPaymentRecord] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode([String: McdPaymentRecord].self, from: data)
        } catch {
            // A damaged journal must never silently authorize another write.
            throw McdNativePayError.journalFailure
        }
    }

    private func persist(_ next: [String: McdPaymentRecord]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(next)
        try data.write(to: journalURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journalURL.path)
    }

    private func claim(_ record: McdPaymentRecord) throws {
        var next = records
        next[record.orderId] = record
        try persist(next)
        records = next
    }

    private func setStage(orderId: String, stage: McdPaymentStage, note: String?) throws {
        guard var record = records[orderId] else { throw McdNativePayError.journalFailure }
        record.stage = stage
        record.updatedAt = Date()
        record.note = note
        var next = records
        next[orderId] = record
        try persist(next)
        records = next
    }

    // MARK: - Validation

    private func validateIDs(orderId: String, payId: String) throws {
        guard isValidID(orderId), isValidID(payId) else {
            throw McdNativePayError.invalidOrderOrPayID
        }
    }
}

/// Generates the `devSysUpdt` value from the two metadata files used by the
/// researched official build. It only reads timestamps through the platform
/// file API, stays within the app sandbox, and returns unavailable when both
/// paths are unreadable instead of fabricating a value.
public enum McdDeviceRuntime {
    public static func updateMetadata() throws -> String {
        #if canImport(Darwin)
        let paths = [
            "/System/Library/CoreServices/SystemVersion.plist",
            "/var/mobile/Library/UserConfigurationProfiles/PublicInfo/MCMeta.plist",
        ]
        var values: [String] = []
        for path in paths {
            var info = stat()
            if stat(path, &info) == 0 {
                let modified = info.st_mtimespec
                let changed = info.st_ctimespec
                values.append("\(modified.tv_sec).\(modified.tv_nsec),\(changed.tv_sec).\(changed.tv_nsec)")
            } else {
                values.append("null")
            }
        }
        guard values.contains(where: { $0 != "null" }) else {
            throw McdNativePayError.deviceRuntimeUnavailable
        }
        return values.joined(separator: "|")
        #else
        throw McdNativePayError.deviceRuntimeUnavailable
        #endif
    }
}

// MARK: - Small JSON / money helpers

private final class McdNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private func text(_ value: Any?) -> String? {
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

private func integer(_ value: Any?) -> Int? {
    if let number = value as? NSNumber { return number.intValue }
    if let string = value as? String { return Int(string) }
    return nil
}

private func isFalsy(_ value: Any?) -> Bool {
    guard let value, !(value is NSNull) else { return true }
    if let string = value as? String { return string.isEmpty }
    if let number = value as? NSNumber {
        if CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID() { return !number.boolValue }
        return number.doubleValue == 0
    }
    if let dictionary = value as? [String: Any] { return dictionary.isEmpty }
    if let array = value as? [Any] { return array.isEmpty }
    return false
}

/// Exact positive decimal yuan string -> integer cents. No binary floating point.
private func moneyCents(_ value: Any?) -> Int? {
    guard let raw = text(value) else { return nil }
    let string = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = string.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 1 || parts.count == 2,
          let whole = parts.first, !whole.isEmpty,
          whole.allSatisfy({ $0.isASCII && $0.isNumber }),
          let wholeValue = Int(whole) else { return nil }
    var fraction = 0
    if parts.count == 2 {
        let part = parts[1]
        guard part.count == 1 || part.count == 2, part.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        fraction = Int(part) ?? 0
        if part.count == 1 { fraction *= 10 }
    }
    let (multiplied, overflow) = wholeValue.multipliedReportingOverflow(by: 100)
    guard !overflow else { return nil }
    let (total, addOverflow) = multiplied.addingReportingOverflow(fraction)
    return addOverflow ? nil : total
}

private func isValidID(_ value: String) -> Bool {
    value.range(of: "^[A-Za-z0-9_-]{1,80}$", options: .regularExpression) != nil
}

private func isValidWalletSequence(_ value: String) -> Bool {
    value.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil
}
