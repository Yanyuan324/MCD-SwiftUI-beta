import CryptoKit
import Foundation

/// The four values recovered from the verified official client build.
///
/// These are deliberately not embedded in source control. Put them in the
/// Keychain on the device, or inject them from an xcconfig that is not checked
/// in. The values must come from the same official build that produced the
/// session sample.
public struct McdSigningMaterial: Codable, Sendable {
    public let hmacKeyID: String
    public let hmacSecret: String
    public let walletAppID: String
    public let walletVersion: String
    public let walletSignKey: String

    public init(
        hmacKeyID: String,
        hmacSecret: String,
        walletAppID: String,
        walletVersion: String,
        walletSignKey: String
    ) {
        self.hmacKeyID = hmacKeyID
        self.hmacSecret = hmacSecret
        self.walletAppID = walletAppID
        self.walletVersion = walletVersion
        self.walletSignKey = walletSignKey
    }
}

/// Session fields from the member's own authorized official-client request.
///
/// `sid` and `deviceToken` are private session values. Never log them or ship
/// them in the app bundle. The three values in `McdSigningMaterial` are client
/// configuration, not a substitute for the member session.
public struct McdOfficialSession: Codable, Sendable {
    public let sid: String
    public let deviceToken: String
    public let meddyId: String
    public let routingId: String?
    public let tid: String?
    public let riskDeviceId: String?
    public let ct: String
    public let v: String
    public let language: String
    /// Present when the session came from a direct login or a sampled login response.
    /// It is a private session value: store only in the Keychain and never log it.
    public let refreshToken: String?

    public init(
        sid: String,
        deviceToken: String,
        meddyId: String,
        routingId: String? = nil,
        tid: String? = nil,
        riskDeviceId: String? = nil,
        ct: String = "101",
        v: String,
        language: String,
        refreshToken: String? = nil
    ) {
        self.sid = sid
        self.deviceToken = deviceToken
        self.meddyId = meddyId
        self.routingId = routingId
        self.tid = tid
        self.riskDeviceId = riskDeviceId
        self.ct = ct
        self.v = v
        self.language = language
        self.refreshToken = refreshToken
    }
}

public struct McdSignedAuthorization: Equatable, Sendable {
    public let authorization: String
    public let hmacDigest: String
    public let timestamp: String
}

/// The v4 request signature used by the cashier, order and wallet-token APIs.
///
/// Wire format reproduced from EzMcDonalds `protocol/signing.py` (MIT) and
/// cross-checked against its fixed synthetic vectors in
/// `tests/test_project_protocol.py`.
public enum McdV4Signer {
    public static let signedHeaderNames = [
        "ct", "language", "p", "sid", "sv", "token", "v", "x-mcd-gw-v",
    ]

    public static func sign(
        headers: [String: String],
        material: McdSigningMaterial,
        moment: Date,
        method: String,
        path: String,
        query: String = "",
        body: Data = Data()
    ) -> McdSignedAuthorization {
        let names = signedHeaderNames.filter { name in
            guard let value = headers[name] else { return false }
            return !value.isEmpty
        }
        let headerText = names.map { "\($0):\(headers[$0] ?? "")" }.joined(separator: "\n")
        let timestamp = httpDate(moment)
        let raw = [
            method.uppercased(), path, query, material.hmacKeyID, timestamp, headerText, "",
        ].joined(separator: "\n")
        let rawSignature = hmacBase64(Data(raw.utf8), secret: material.hmacSecret)
        let authorization = [
            "hmac-auth-v1", material.hmacKeyID, rawSignature, "hmac-sha256", timestamp,
            names.joined(separator: ";"),
        ].joined(separator: "#")
        return McdSignedAuthorization(
            authorization: authorization,
            hmacDigest: hmacBase64(body, secret: material.hmacSecret),
            timestamp: timestamp
        )
    }

    /// China UMS wallet consume signature.
    ///
    /// It is a plain lowercase hex SHA-256 over
    /// `version + timestamp + appId + asciiBody + signKey`.
    public static func walletSignature(
        material: McdSigningMaterial,
        timestampMilliseconds: String,
        asciiBody: String
    ) -> String {
        let input = material.walletVersion + timestampMilliseconds + material.walletAppID
            + asciiBody + material.walletSignKey
        return hex(SHA256.hash(data: Data(input.utf8)))
    }

    /// Percent encoding compatible with Python's `urllib.parse.quote` default:
    /// RFC 3986 unreserved bytes plus `/` remain literal.
    public static func percentEncode(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            switch byte {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E, 0x2F:
                result.append(Character(UnicodeScalar(byte)))
            default:
                result += String(format: "%%%02X", byte)
            }
        }
        return result
    }

    /// Query encoding that matches `urlencode(sorted(params.items()), quote_via=quote)`.
    public static func encodedQuery(_ params: [(String, String)]) -> String {
        params.sorted { $0.0 < $1.0 }
            .map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }
            .joined(separator: "&")
    }

    static func httpDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: date)
    }

    static func hmacBase64(_ data: Data, secret: String) -> String {
        let key = SymmetricKey(data: Data(secret.utf8))
        let code = HMAC<SHA256>.authenticationCode(for: data, using: key)
        return Data(code).base64EncodedString()
    }

    static func hex<D: Sequence>(_ digest: D) -> String where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
