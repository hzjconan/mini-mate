import Foundation
import MMAudio

enum DoubaoSingModeProbe {
    static func makeRequest(
        endpoint: URL,
        apiKey: String,
        resourceID: String,
        speaker: String,
        text: String,
        bpm: Int,
        singMode: String,
        requestID: UUID
    ) throws -> URLRequest {
        let additionsObject: [String: Any] = [
            "bpm": bpm,
            "sing_mode": singMode,
        ]
        let additionsData = try JSONSerialization.data(
            withJSONObject: additionsObject,
            options: [.sortedKeys]
        )
        guard let additionsString = String(data: additionsData, encoding: .utf8) else {
            throw SingProbeError.invalidResponse
        }

        let payload: [String: Any] = [
            "user": [
                "uid": "minimate-probe",
            ],
            "req_params": [
                "text": text,
                "speaker": speaker,
                "audio_params": [
                    "format": "pcm",
                    "sample_rate": 24_000,
                    "emotion": "sing",
                    "enable_emotion": true,
                ],
                "additions": additionsString,
            ],
        ]
        let body = try JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys]
        )

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(requestID.uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func parseChunkedBody(_ body: Data) throws -> [Int16] {
        guard let text = String(data: body, encoding: .utf8) else {
            throw SingProbeError.invalidResponse
        }

        var pcmBytes = Data()
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("data:") {
                line = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
            }

            guard let lineData = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
            else {
                throw SingProbeError.invalidResponse
            }

            let code: Int
            if let rawCode = object["code"] {
                guard let number = rawCode as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID()
                else {
                    throw SingProbeError.invalidResponse
                }
                let intVal = number.intValue
                guard Double(intVal) == number.doubleValue else {
                    throw SingProbeError.invalidResponse
                }
                code = intVal
            } else {
                code = 0
            }

            if code == 20_000_000 {
                break
            } else if code == 0 {
                if let b64 = object["data"] as? String, !b64.isEmpty {
                    guard let decoded = Data(base64Encoded: b64) else {
                        throw SingProbeError.invalidResponse
                    }
                    pcmBytes.append(decoded)
                }
            } else {
                let message = (object["message"] as? String) ?? ""
                throw SingProbeError.serviceError(code: code, message: message)
            }
        }

        guard !pcmBytes.isEmpty else {
            throw SingProbeError.emptyAudio("route b")
        }
        return AudioChunk(pcmData: pcmBytes, sampleRate: 24_000).samples
    }
}
