import CommonCrypto
import CoreFoundation
import Foundation

/// Client fields from the user's own initialized official installation.
///
/// `deviceToken` is the SDK/OpenUDID installation identifier and `riskDeviceId`
/// is the ShuMei SDK `d` value. They are device context, not something a
/// third-party app can invent. The pinned public reference uses these client
/// headers for direct mobile login.
public struct McdLoginDeviceContext: Codable, Sendable {
    public let deviceToken: String
    public let riskDeviceId: String
    public let clientVersion: String
    public let language: String
    public let ct: String

    public init(
        deviceToken: String,
        riskDeviceId: String,
        clientVersion: String = "7.0.44.0",
        language: String = "cn",
        ct: String = "101"
    ) {
        self.deviceToken = deviceToken
        self.riskDeviceId = riskDeviceId
        self.clientVersion = clientVersion
        self.language = language
        self.ct = ct
    }
}

/// A synthetic test can initialize this directly. Production code should load
/// the 16 raw key bytes from the user's pinned official binary and keep them in
/// the Keychain.
public struct McdLoginKeyMaterial: Codable, Sendable {
    public let keyHex: String
    public init(keyHex: String) { self.keyHex = keyHex }
}

public struct McdSMSReceipt: Sendable {
    public let requestedAt: Date
    public let expiresAt: Date
}

public struct McdLoginResult: Sendable {
    public let session: McdOfficialSession
    public let refreshToken: String?
}

public enum McdLoginError: LocalizedError, Sendable {
    case invalidPhoneNumber
    case invalidSMSCodeFormat
    case invalidLoginKey
    case invalidLoginField
    case incompleteDeviceContext
    case smsNotRequested
    case smsAlreadySubmitted
    case smsExpired
    case smsCooldown
    case cryptoFailure(Int32)
    case transportUnknown(stage: String)
    case invalidResponse(stage: String, status: Int)
    case apiRejected(stage: String, status: Int, code: String?, message: String?)
    case officialActionRequired(String?)
    case officialVerificationRequired
    case existingMemberLoginOnly
    case phoneBindingMismatch
    case sessionFieldsMissing

    public var errorDescription: String? {
        switch self {
        case .invalidPhoneNumber:
            return "请输入中国大陆 11 位手机号，可带 +86"
        case .invalidSMSCodeFormat:
            return "验证码应为 4–8 位数字"
        case .invalidLoginKey:
            return "登录字段加密密钥不是 16 字节"
        case .invalidLoginField:
            return "登录字段为空、超长或密钥长度错误"
        case .incompleteDeviceContext:
            return "缺少本人官方设备上下文（deviceToken / riskDeviceId），不能直接用短信接口登录"
        case .smsNotRequested:
            return "尚未请求短信验证码"
        case .smsAlreadySubmitted:
            return "本次验证码已经提交过；结果未知或失败时不要重复提交，请重新发起登录"
        case .smsExpired:
            return "本次短信验证码尝试已超过本地 5 分钟窗口，请重新获取"
        case .smsCooldown:
            return "发送过于频繁：本地保护要求至少间隔 60 秒，且不会自动重发"
        case .cryptoFailure(let status):
            return "AES-128-ECB 加密失败（CommonCrypto \(status)）"
        case .transportUnknown(let stage):
            return "\(stage)网络结果未知，不能自动重试；只有确实收到验证码才提交，登录响应未知时只查原会话"
        case .invalidResponse(let stage, let status):
            return "\(stage)返回无法解析（HTTP \(status)）"
        case .apiRejected(let stage, let status, let code, let message):
            return "\(stage)被拒绝（HTTP \(status)，code \(code ?? "-")）：\(message ?? "无说明")"
        case .officialActionRequired(let code):
            return "官方安全验证要求到官方 App 完成验证（code \(code ?? "-")），不要换设备或号码反复重发"
        case .officialVerificationRequired:
            return "官方要求额外安全验证，本次停止，请到官方 App 完成验证"
        case .existingMemberLoginOnly:
            return "该号码不是已注册会员；此流程只登录已有会员"
        case .phoneBindingMismatch:
            return "官方登录响应没有绑定本次请求的密文手机号，拒绝保存会话"
        case .sessionFieldsMissing:
            return "登录响应缺少 sid 或 meddyId"
        }
    }
}

/// AES-128-ECB + PKCS#7, lowercase hex. This is the legacy field encryption
/// used by the researched direct mobile-login requests.
public enum McdLoginCipher {
    public static func encryptField(_ value: String, key: Data) throws -> String {
        guard !value.isEmpty, value.count <= 128, key.count == 16 else {
            throw McdLoginError.invalidLoginField
        }
        let input = Data(value.utf8)
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var moved = 0
        let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
            input.withUnsafeBytes { inputBytes in
                output.withUnsafeMutableBytes { outputBytes in
                    CCCrypt(
                        CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, key.count, nil,
                        inputBytes.baseAddress, input.count,
                        outputBytes.baseAddress, outputCapacity, &moved
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw McdLoginError.cryptoFailure(status) }
        output.removeSubrange(moved..<output.count)
        return output.map { String(format: "%02x", $0) }.joined()
    }

    public static func key(fromHex hex: String) throws -> Data {
        guard hex.count == 32, let data = Data(hexString: hex), data.count == 16 else {
            throw McdLoginError.invalidLoginKey
        }
        return data
    }
}

private extension Data {
    init?(hexString: String) {
        let chars = Array(hexString)
        guard chars.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let byte = UInt8(String(chars[index...index + 1]), radix: 16) else { return nil }
            bytes.append(byte)
            index += 2
        }
        self.init(bytes)
    }
}

/// Direct mainland-China SMS login for an existing member using the device's
/// own official SDK context. No automatic send/login retry. Captcha and
/// additional verification challenges are not handled here: stop and return
/// to the official app.
public actor McdLoginClient {
    public static let smsSendPath = "/bff/passport/verifyCode/sms/send"
    public static let mobileLoginPath = "/bff/passport/login/mobile"

    private let material: McdSigningMaterial
    private let key: Data
    private let device: McdLoginDeviceContext
    private let http: URLSession
    private var pending: Pending?
    private var lastSendAt: Date?

    private struct Pending {
        let cipherPhone: String
        let expiresAt: Date
        var submitted: Bool
    }

    public init(material: McdSigningMaterial, loginKey: McdLoginKeyMaterial, device: McdLoginDeviceContext) throws {
        guard !material.hmacKeyID.isEmpty, !material.hmacSecret.isEmpty,
              material.hmacSecret.allSatisfy({ $0.isASCII }) else {
            throw McdNativePayError.invalidSigningMaterial
        }
        guard !device.deviceToken.isEmpty, !device.riskDeviceId.isEmpty,
              !device.clientVersion.isEmpty, !device.language.isEmpty, !device.ct.isEmpty else {
            throw McdLoginError.incompleteDeviceContext
        }
        self.material = material
        self.key = try McdLoginCipher.key(fromHex: loginKey.keyHex)
        self.device = device
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.http = URLSession(configuration: configuration, delegate: McdLoginNoRedirect(), delegateQueue: nil)
    }

    /// Normalizes an 11-digit mainland number or +86 form to 11 digits.
    public static func normalizePhone(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "")
        if value.hasPrefix("+86") { value.removeFirst(3) }
        return value.range(of: "^1[3-9][0-9]{9}$", options: .regularExpression) != nil ? value : nil
    }

    /// Sends at most one SMS per explicit call. The caller must not retry an
    /// unknown outcome automatically.
    public func requestSMS(phone: String) async throws -> McdSMSReceipt {
        guard let normalized = Self.normalizePhone(phone) else { throw McdLoginError.invalidPhoneNumber }
        let now = Date()
        if let lastSendAt, now.timeIntervalSince(lastSendAt) < 60 {
            throw McdLoginError.smsCooldown
        }
        let cipherPhone = try McdLoginCipher.encryptField(normalized, key: key)
        let expiresAt = now.addingTimeInterval(300)
        // Record the attempt before dispatch, including an unknown outcome.
        pending = Pending(cipherPhone: cipherPhone, expiresAt: expiresAt, submitted: false)
        lastSendAt = now

        let body = "{\"tel\":\"\(cipherPhone)\",\"type\":1,\"regionCode\":\"86\"}"
        do {
            let result = try await post(path: Self.smsSendPath, business: ("1011", "500"), rawBody: Data(body.utf8))
            try Self.check(result, stage: "短信发送")
            return McdSMSReceipt(requestedAt: now, expiresAt: expiresAt)
        } catch let error as McdLoginError {
            if case .transportUnknown = error {
                // Outcome unknown: keep the pending attempt, but never resend.
            } else {
                // Explicit rejection means no usable SMS attempt is outstanding.
                pending = nil
            }
            throw error
        }
    }

    /// Submits the received 4-8 digit SMS code exactly once for the most recent
    /// request. A success returns the member's new official session.
    public func submitCode(_ code: String) async throws -> McdLoginResult {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "^[0-9]{4,8}$", options: .regularExpression) != nil else {
            throw McdLoginError.invalidSMSCodeFormat
        }
        guard var current = pending else { throw McdLoginError.smsNotRequested }
        guard !current.submitted else { throw McdLoginError.smsAlreadySubmitted }
        guard Date() < current.expiresAt else { throw McdLoginError.smsExpired }
        let encryptedCode = try McdLoginCipher.encryptField(trimmed, key: key)

        // Mark before the write so actor reentrancy or a timeout cannot submit
        // the same OTP twice.
        current.submitted = true
        pending = current

        let body = "{\"tel\":\"\(current.cipherPhone)\",\"code\":\"\(encryptedCode)\","
            + "\"citicRegister\":false,\"regionCode\":\"86\",\"secondPhoneFlag\":false}"
        let result = try await post(path: Self.mobileLoginPath, business: ("1004", "500"), rawBody: Data(body.utf8))
        let data = try Self.check(result, stage: "短信登录")
        guard let user = data as? [String: Any] else { throw McdLoginError.sessionFieldsMissing }
        if !loginIsFalsy(user["newUser"]) { throw McdLoginError.existingMemberLoginOnly }
        guard let returnedPhone = loginText(user["tel"]), returnedPhone.lowercased() == current.cipherPhone else {
            throw McdLoginError.phoneBindingMismatch
        }
        guard let sid = loginText(user["sid"]), !sid.isEmpty,
              let meddyId = loginText(user["meddyId"]), !meddyId.isEmpty else {
            throw McdLoginError.sessionFieldsMissing
        }
        let refreshToken = loginNonEmpty(user["refreshToken"])
        let session = McdOfficialSession(
            sid: sid, deviceToken: device.deviceToken, meddyId: meddyId,
            routingId: loginNonEmpty(user["routingId"]), tid: loginNonEmpty(user["tid"]),
            riskDeviceId: device.riskDeviceId, ct: device.ct, v: device.clientVersion,
            language: device.language, refreshToken: refreshToken
        )
        pending = nil
        return McdLoginResult(session: session, refreshToken: refreshToken)
    }

    // MARK: - Wire

    private struct LoginHTTPResult {
        let status: Int
        let payload: [String: Any]
    }

    private func post(path: String, business: (String, String), rawBody: Data) async throws -> LoginHTTPResult {
        guard let url = URL(string: "https://api.mcd.cn" + path) else {
            throw McdLoginError.transportUnknown(stage: "登录请求")
        }
        let now = Date()
        let seconds = now.timeIntervalSince1970
        var headers: [String: String] = [
            "ct": device.ct,
            "v": device.clientVersion,
            "language": device.language,
            "sv": "v4",
            "x-mcd-gw-v": "1",
            // Deliberately no sid/meddyId/routingId/tid from any existing account.
            "token": device.deviceToken,
            "d": device.riskDeviceId,
            "User-Agent": "McdApp (iOS)",
            "Accept": "application/json",
            "Content-Type": "application/json; charset=utf-8",
            "st": String(Int(seconds.rounded())),
            "nonce": String(Int(seconds * 1000)) + String(Int.random(in: 0..<1_000_000)),
            "biz_from": business.0,
            "biz_scenario": business.1,
        ]
        let signed = McdV4Signer.sign(
            headers: headers, material: material, moment: now,
            method: "POST", path: path, query: "", body: rawBody
        )
        headers["authorization"] = signed.authorization
        headers["x-hmac-digest"] = signed.hmacDigest

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = rawBody
        request.timeoutInterval = 25
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch {
            throw McdLoginError.transportUnknown(stage: "网络")
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw McdLoginError.transportUnknown(stage: "HTTP")
        }
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw McdLoginError.invalidResponse(stage: "登录接口", status: status)
        }
        return LoginHTTPResult(status: status, payload: payload)
    }

    private static func check(_ result: LoginHTTPResult, stage: String) throws -> Any {
        let payload = result.payload
        let code = loginText(payload["code"])
        let content = payload["data"]
        if code == "707053" {
            throw McdLoginError.officialActionRequired(code)
        }
        if code == "420" {
            throw McdLoginError.officialVerificationRequired
        }
        if let dict = content as? [String: Any],
           !loginIsFalsy(dict["securityContext"]) || !loginIsFalsy(dict["needVerify"]) {
            throw McdLoginError.officialVerificationRequired
        }
        guard result.status == 200, (payload["success"] as? Bool) == true else {
            throw McdLoginError.apiRejected(
                stage: stage, status: result.status, code: code,
                message: loginText(payload["message"]) ?? loginText(payload["msg"])
            )
        }
        return content ?? [String: Any]()
    }
}

private final class McdLoginNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private func loginText(_ value: Any?) -> String? {
    if let string = value as? String { return string }
    if let number = value as? NSNumber { return number.stringValue }
    return nil
}

private func loginNonEmpty(_ value: Any?) -> String? {
    guard let string = value as? String, !string.isEmpty else { return nil }
    return string
}

private func loginIsFalsy(_ value: Any?) -> Bool {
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
