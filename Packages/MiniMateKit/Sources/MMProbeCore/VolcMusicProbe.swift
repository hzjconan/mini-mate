import Foundation
import MMConversation

// Re-export shared VolcMusic types from MMConversation so existing MMProbeCore callers & SingProbeTests remain unchanged.
public typealias VolcMusicBillingMode = MMConversation.VolcMusicBillingMode
typealias VolcMusicSubmitResult = MMConversation.VolcMusicSubmitResult
typealias VolcMusicTaskStatus = MMConversation.VolcMusicTaskStatus

enum VolcMusicSigner {
    static let defaultHost = VolcMusicProtocol.defaultHost
    static let region = VolcMusicProtocol.region
    static let service = VolcMusicProtocol.service
    static let apiVersion = VolcMusicProtocol.apiVersion

    static func sha256Hex(_ data: Data) -> String {
        VolcMusicProtocol.sha256Hex(data)
    }

    static func hmacSHA256(key: Data, message: Data) -> Data {
        VolcMusicProtocol.hmacSHA256(key: key, message: message)
    }

    static func formatUTCDate(_ date: Date) -> (xDate: String, shortDate: String) {
        VolcMusicProtocol.formatUTCDate(date)
    }

    static func makeSignedPostRequest(
        endpointBase: URL,
        action: String,
        version: String = apiVersion,
        body: Data,
        accessKey: String,
        secretKey: String,
        date: Date
    ) throws -> URLRequest {
        do {
            return try VolcMusicProtocol.makeSignedPostRequest(
                endpointBase: endpointBase,
                action: action,
                version: version,
                body: body,
                accessKey: accessKey,
                secretKey: secretKey,
                date: date
            )
        } catch {
            throw mapProtocolError(error)
        }
    }
}

enum VolcMusicProbe {
    static let defaultEndpoint = VolcMusicProtocol.defaultEndpoint

    static func formatLyrics(_ lines: [String]) -> String {
        VolcMusicProtocol.formatLyrics(lines)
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
        do {
            return try VolcMusicProtocol.makeSubmitRequest(
                endpointBase: endpointBase,
                billing: billing,
                lyrics: lyrics,
                prompt: prompt,
                modelVersion: modelVersion,
                duration: duration,
                lang: lang,
                gender: gender,
                timbre: timbre,
                genre: genre,
                genreExtra: genreExtra,
                mood: mood,
                instrument: instrument,
                scene: scene,
                key: key,
                kmode: kmode,
                tempo: tempo,
                accessKey: accessKey,
                secretKey: secretKey,
                date: date
            )
        } catch {
            throw mapProtocolError(error)
        }
    }

    static func makeQueryRequest(
        endpointBase: URL,
        taskID: String,
        accessKey: String,
        secretKey: String,
        date: Date
    ) throws -> URLRequest {
        do {
            return try VolcMusicProtocol.makeQueryRequest(
                endpointBase: endpointBase,
                taskID: taskID,
                accessKey: accessKey,
                secretKey: secretKey,
                date: date
            )
        } catch {
            throw mapProtocolError(error)
        }
    }

    static func parseSubmitResponse(_ body: Data) throws -> VolcMusicSubmitResult {
        do {
            return try VolcMusicProtocol.parseSubmitResponse(body)
        } catch {
            throw mapProtocolError(error)
        }
    }

    static func parseQueryResponse(_ body: Data) throws -> VolcMusicTaskStatus {
        do {
            return try VolcMusicProtocol.parseQueryResponse(body)
        } catch {
            throw mapProtocolError(error)
        }
    }
}

private func mapProtocolError(_ error: Error) -> SingProbeError {
    if let protoError = error as? VolcMusicProtocolError {
        switch protoError {
        case .invalidEndpoint, .invalidResponse:
            return .invalidResponse
        case .serviceError(let code, let message):
            return .serviceError(code: code, message: message)
        }
    }
    return .invalidResponse
}
