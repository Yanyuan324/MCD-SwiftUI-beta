import Foundation

public enum McdSessionRefreshError: LocalizedError, Sendable {
    case refreshTokenMissing
    case transportUnknown
    case invalidResponse(status: Int)
    case rejected(status: Int, code: String?, message: String?)
    case invalidRotation

    public var errorDescription: String? {
        switch self {
        case .refreshTokenMissing:
            return "此会话没有刷新凭据，请用短信重新登录"
        case .transportUnknown:
            return "刷新结果未知，旧刷新凭据可能已轮换；不要重复提交，请用短信重新登录"
        case .invalidResponse(let status):
            return "会话刷新响应无法解析（HTTP \(status)），请用短信重新登录"
        case .rejected(let status, let code, let message):
            let codeText = code ?? "-"
            let detail = message ?? "无说明"
            return "会话刷新被拒绝（HTTP \(status)，code \(codeText)）：\(detail)"
        case .invalidRotation:
            return "会话刷新响应缺少有效的新凭据，请用短信重新登录"
        }
    }
}

/// One-shot rotation of the official session. The caller must persist the
/// returned candidate before any other work, and must not resend a refresh
/// request whose transport outcome is unknown.
public actor McdSessionRefresher {
    public static let path = "/bff/passport/login/session/refresh"
    private let material: McdSigningMaterial
    private let http: URLSession

    public init(material: McdSigningMaterial) {
        self.material = material
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 30
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.http = URLSession(configuration: configuration, delegate: McdRefreshNoRedirect(), delegateQueue: nil)
    }

    public func refresh(_ session: McdOfficialSession) async throws -> McdOfficialSession {
        guard let token = session.refreshToken, !token.isEmpty else {
            throw McdSessionRefreshError.refreshTokenMissing
        }
        let body = try JSONSerialization.data(withJSONObject: ["refreshToken": token], options: [])
        let now = Date()
        let seconds = now.timeIntervalSince1970
        var headers: [String: String] = [
            "User-Agent": "McdApp (iOS)",
            "Accept": "application/json",
            "Content-Type": "application/json; charset=utf-8",
            "sid": session.sid,
            "token": session.deviceToken,
            "sv": "v4",
            "st": String(Int(seconds.rounded())),
            "nonce": String(Int(seconds * 1000)) + String(Int.random(in: 0..<1_000_000)),
            "ct": session.ct,
            "v": session.v,
            "language": session.language,
            "biz_from": "1006",
            "biz_scenario": "500",
            "x-mcd-gw-v": "1",
            "meddyid": session.meddyId,
        ]
        if let value = session.routingId, !value.isEmpty { headers["routingid"] = value }
        if let value = session.tid, !value.isEmpty { headers["tid"] = value }
        if let value = session.riskDeviceId, !value.isEmpty { headers["d"] = value }
        let signed = McdV4Signer.sign(
            headers: headers, material: material, moment: now,
            method: "POST", path: Self.path, query: "", body: body
        )
        headers["authorization"] = signed.authorization
        headers["x-hmac-digest"] = signed.hmacDigest
        guard let url = URL(string: "https://api.mcd.cn" + Self.path) else {
            throw McdSessionRefreshError.transportUnknown
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 25
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.data(for: request)
        } catch {
            throw McdSessionRefreshError.transportUnknown
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode,
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw McdSessionRefreshError.invalidResponse(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try Self.parse(payload: payload, status: status, original: session)
    }

    /// Pure response validation, kept separate so rotation rules are testable
    /// without any real refresh credential.
    public nonisolated static func parse(
        payload: [String: Any], status: Int, original: McdOfficialSession
    ) throws -> McdOfficialSession {
        let code = (payload["code"] as? String) ?? (payload["code"] as? NSNumber)?.stringValue
        guard status == 200, (payload["success"] as? Bool) == true else {
            throw McdSessionRefreshError.rejected(
                status: status, code: code,
                message: (payload["message"] as? String) ?? (payload["msg"] as? String)
            )
        }
        guard let data = payload["data"] as? [String: Any],
              let sid = data["sid"] as? String, !sid.isEmpty,
              let refresh = data["refreshToken"] as? String, !refresh.isEmpty else {
            throw McdSessionRefreshError.invalidRotation
        }
        guard sid.utf8.count <= 16_384, refresh.utf8.count <= 16_384,
              !sid.contains("\r"), !sid.contains("\n"),
              !refresh.contains("\r"), !refresh.contains("\n") else {
            throw McdSessionRefreshError.invalidRotation
        }
        if let returned = data["meddyId"] as? String, returned != original.meddyId {
            throw McdSessionRefreshError.invalidRotation
        }
        return McdOfficialSession(
            sid: sid, deviceToken: original.deviceToken, meddyId: original.meddyId,
            routingId: original.routingId, tid: original.tid, riskDeviceId: original.riskDeviceId,
            ct: original.ct, v: original.v, language: original.language, refreshToken: refresh
        )
    }
}

private final class McdRefreshNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
