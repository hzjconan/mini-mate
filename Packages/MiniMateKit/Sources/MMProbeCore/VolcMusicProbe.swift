import CryptoKit
import Foundation

public enum VolcMusicBillingMode: String, Sendable, Equatable, CaseIterable {
    case postpaid
    case prepaid

    var submitAction: String {
        switch self {
        case .postpaid: "GenSongForTime"
        case .prepaid: "GenSongV4"
        }
    }
}

struct VolcMusicSubmitResult: Sendable, Equatable {
    let taskID: String
    let predictedWaitTime: Int
}

enum VolcMusicTaskStatus: Sendable, Equatable {
    case pending(status: Int, progress: Int)
    case succeeded(audioURL: URL, durationSeconds: Double)
    case failed(code: Int, message: String)
}

enum VolcMusicSigner {
    static let defaultHost = "open.volcengineapi.com"
    static let region = "cn-beijing"
    static let service = "imagination"
    static let apiVersion = "2024-08-12"

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func hmacSHA256(key: Data, message: Data) -> Data {
        let symmetricKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: symmetricKey)
        return Data(mac)
    }

    static func formatUTCDate(_ date: Date) -> (xDate: String, shortDate: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let shortDate = String(format: "%04d%02d%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
        let xDate = String(
            format: "%@T%02d%02d%02dZ",
            shortDate,
            c.hour ?? 0,
            c.minute ?? 0,
            c.second ?? 0
        )
        return (xDate, shortDate)
    }

    /// Signs a Volcengine OpenAPI V4 POST JSON request using raw SK key derivation:
    /// `kDate = HMAC(sk, shortDate)` -> `kRegion = HMAC(kDate, region)` -> `kService = HMAC(kRegion, service)` -> `kSigning = HMAC(kService, "request")`.
    static func makeSignedPostRequest(
        endpointBase: URL,
        action: String,
        version: String = apiVersion,
        body: Data,
        accessKey: String,
        secretKey: String,
        date: Date
    ) throws -> URLRequest {
        guard let host = endpointBase.host, !host.isEmpty else {
            throw SingProbeError.invalidResponse
        }
        let canonicalURI = endpointBase.path.isEmpty ? "/" : endpointBase.path
        let queryPairs = [("Action", action), ("Version", version)].sorted { $0.0 < $1.0 }
        let canonicalQuery = queryPairs
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")

        var components = URLComponents(url: endpointBase, resolvingAgainstBaseURL: false)
        components?.path = canonicalURI
        components?.percentEncodedQuery = canonicalQuery
        guard let fullURL = components?.url else {
            throw SingProbeError.invalidResponse
        }

        let contentType = "application/json"
        let (xDate, shortDate) = formatUTCDate(date)
        let xContentSha256 = sha256Hex(body)
        let signedHeaders = "content-type;host;x-content-sha256;x-date"
        let canonicalHeaders =
            "content-type:\(contentType)\n" +
            "host:\(host)\n" +
            "x-content-sha256:\(xContentSha256)\n" +
            "x-date:\(xDate)\n"

        let canonicalRequest =
            "POST\n" +
            "\(canonicalURI)\n" +
            "\(canonicalQuery)\n" +
            "\(canonicalHeaders)\n" +
            "\(signedHeaders)\n" +
            "\(xContentSha256)"

        let credentialScope = "\(shortDate)/\(region)/\(service)/request"
        let stringToSign =
            "HMAC-SHA256\n" +
            "\(xDate)\n" +
            "\(credentialScope)\n" +
            "\(sha256Hex(Data(canonicalRequest.utf8)))"

        let kDate = hmacSHA256(key: Data(secretKey.utf8), message: Data(shortDate.utf8))
        let kRegion = hmacSHA256(key: kDate, message: Data(region.utf8))
        let kService = hmacSHA256(key: kRegion, message: Data(service.utf8))
        let kSigning = hmacSHA256(key: kService, message: Data("request".utf8))
        let signatureBytes = hmacSHA256(key: kSigning, message: Data(stringToSign.utf8))
        let signature = signatureBytes.map { String(format: "%02x", $0) }.joined()

        let authorization =
            "HMAC-SHA256 Credential=\(accessKey)/\(credentialScope), " +
            "SignedHeaders=\(signedHeaders), " +
            "Signature=\(signature)"

        var request = URLRequest(url: fullURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue(host, forHTTPHeaderField: "Host")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(xDate, forHTTPHeaderField: "X-Date")
        request.setValue(xContentSha256, forHTTPHeaderField: "X-Content-Sha256")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.httpBody = body
        return request
    }
}

enum VolcMusicProbe {
    static let defaultEndpoint = "https://open.volcengineapi.com"

    static func formatLyrics(_ lines: [String]) -> String {
        guard lines.count >= 4 else {
            return "[verse]\n" + lines.joined(separator: "\n")
        }
        let split = lines.count / 2
        let verse = lines[0..<split].joined(separator: "\n")
        let chorus = lines[split...].joined(separator: "\n")
        return "[verse]\n\(verse)\n[chorus]\n\(chorus)"
    }

    static func makeSubmitRequest(
        endpointBase: URL,
        billing: VolcMusicBillingMode,
        lyrics: [String],
        prompt: String? = nil,
        modelVersion: String,
        duration: Int,
        lang: String = "Chinese",
        gender: String?,
        timbre: String?,
        genre: String?,
        genreExtra: String? = nil,
        mood: String?,
        instrument: String?,
        scene: String? = nil,
        key: String? = nil,
        kmode: String? = nil,
        tempo: String? = nil,
        accessKey: String,
        secretKey: String,
        date: Date
    ) throws -> URLRequest {
        var payload: [String: Any] = [
            "Lyrics": formatLyrics(lyrics),
            "ModelVersion": modelVersion,
            "Duration": duration,
            "SkipCopyCheck": false,
        ]
        if let prompt, !prompt.isEmpty {
            payload["Prompt"] = prompt
        }
        if modelVersion != "v4.0" {
            payload["Lang"] = lang
            payload["VodFormat"] = "wav"
        }
        if modelVersion != "v5.0" {
            if let gender, !gender.isEmpty { payload["Gender"] = gender }
            if let timbre, !timbre.isEmpty { payload["Timbre"] = timbre }
            if let genre, !genre.isEmpty { payload["Genre"] = genre }
            if let mood, !mood.isEmpty { payload["Mood"] = mood }
        }
        if modelVersion == "v4.3" {
            if let genreExtra, !genreExtra.isEmpty { payload["GenreExtra"] = genreExtra }
            if let instrument, !instrument.isEmpty { payload["Instrument"] = instrument }
            if let scene, !scene.isEmpty { payload["Scene"] = scene }
            if let key, !key.isEmpty { payload["Key"] = key }
            if let kmode, !kmode.isEmpty { payload["Kmode"] = kmode }
            if let tempo, !tempo.isEmpty { payload["Tempo"] = tempo }
        }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return try VolcMusicSigner.makeSignedPostRequest(
            endpointBase: endpointBase,
            action: billing.submitAction,
            body: body,
            accessKey: accessKey,
            secretKey: secretKey,
            date: date
        )
    }

    static func makeQueryRequest(
        endpointBase: URL,
        taskID: String,
        accessKey: String,
        secretKey: String,
        date: Date
    ) throws -> URLRequest {
        let body = try JSONSerialization.data(withJSONObject: ["TaskID": taskID], options: [.sortedKeys])
        return try VolcMusicSigner.makeSignedPostRequest(
            endpointBase: endpointBase,
            action: "QuerySong",
            body: body,
            accessKey: accessKey,
            secretKey: secretKey,
            date: date
        )
    }

    static func parseSubmitResponse(_ body: Data) throws -> VolcMusicSubmitResult {
        let root = try decodeRootJSON(body)
        try checkTopLevelError(root)
        guard let result = root["Result"] as? [String: Any],
              let taskID = result["TaskID"] as? String,
              !taskID.isEmpty
        else {
            throw SingProbeError.invalidResponse
        }
        let waitTime = (result["PredictedWaitTime"] as? NSNumber)?.intValue ?? 0
        return VolcMusicSubmitResult(taskID: taskID, predictedWaitTime: waitTime)
    }

    static func parseQueryResponse(_ body: Data) throws -> VolcMusicTaskStatus {
        let root = try decodeRootJSON(body)
        try checkTopLevelError(root)
        guard let result = root["Result"] as? [String: Any],
              let statusNum = result["Status"] as? NSNumber
        else {
            throw SingProbeError.invalidResponse
        }
        let status = statusNum.intValue
        let progress = (result["Progress"] as? NSNumber)?.intValue ?? 0

        switch status {
        case 0, 1:
            return .pending(status: status, progress: progress)
        case 2:
            guard let detail = result["SongDetail"] as? [String: Any],
                  let urlString = detail["AudioUrl"] as? String,
                  let audioURL = URL(string: urlString),
                  audioURL.scheme?.lowercased() == "https" || audioURL.scheme?.lowercased() == "http"
            else {
                throw SingProbeError.invalidResponse
            }
            let duration = (detail["Duration"] as? NSNumber)?.doubleValue ?? 0
            return .succeeded(audioURL: audioURL, durationSeconds: duration)
        case 3:
            let failure = result["FailureReason"] as? [String: Any]
            let code = (failure?["Code"] as? NSNumber)?.intValue ?? -1
            let msg = (failure?["Msg"] as? String) ?? "generation failed"
            return .failed(code: code, message: msg)
        default:
            throw SingProbeError.invalidResponse
        }
    }

    private static func decodeRootJSON(_ body: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw SingProbeError.invalidResponse
        }
        return object
    }

    private static func checkTopLevelError(_ root: [String: Any]) throws {
        if let meta = root["ResponseMetadata"] as? [String: Any],
           let err = meta["Error"] as? [String: Any]
        {
            let codeN = (err["CodeN"] as? NSNumber)?.intValue ?? -1
            let codeStr = (err["Code"] as? String) ?? ""
            let msg = (err["Message"] as? String) ?? codeStr
            throw SingProbeError.serviceError(code: codeN, message: msg)
        }
        if let codeNum = root["Code"] as? NSNumber, codeNum.intValue != 0 {
            let msg = (root["Message"] as? String) ?? ""
            throw SingProbeError.serviceError(code: codeNum.intValue, message: msg)
        }
    }
}
