import Foundation

public struct HTTPDataResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(
        statusCode: Int,
        headers: [String: String] = [:],
        body: Data
    ) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public enum HTTPDataTransportError: Error, Sendable, Equatable {
    case invalidResponse
    case timedOut
    case transportFailure(String)
}

public protocol HTTPDataTransport: Sendable {
    func send(_ request: URLRequest) async throws -> HTTPDataResponse
}

/// Default non-streaming HTTP transport backed by an ephemeral `URLSession`.
/// Automatically redacts request header secrets from transport error messages.
public final class URLSessionHTTPDataTransport: HTTPDataTransport, Sendable {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.session = URLSession(configuration: configuration)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func send(_ request: URLRequest) async throws -> HTTPDataResponse {
        let secrets = Array((request.allHTTPHeaderFields ?? [:]).values)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .timedOut {
            throw HTTPDataTransportError.timedOut
        } catch {
            throw HTTPDataTransportError.transportFailure(
                SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)
            )
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw HTTPDataTransportError.invalidResponse
        }

        var normalizedHeaders: [String: String] = [:]
        for (key, value) in httpResponse.allHeaderFields {
            normalizedHeaders[String(describing: key)] = String(describing: value)
        }

        return HTTPDataResponse(
            statusCode: httpResponse.statusCode,
            headers: normalizedHeaders,
            body: data
        )
    }
}
