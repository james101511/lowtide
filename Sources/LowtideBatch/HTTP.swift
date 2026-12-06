import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum HTTPError: Error, CustomStringConvertible {
    case status(Int, URL)
    case empty(URL)

    var description: String {
        switch self {
        case let .status(code, url): return "HTTP \(code)：\(url.host ?? url.absoluteString)\(url.path)"
        case let .empty(url): return "空回應：\(url.host ?? url.absoluteString)\(url.path)"
        }
    }
}

enum HTTP {
    /// 以 callback 版本包成 async，Linux 上的 Foundation 也能用。
    static func get(_ url: URL, timeout: TimeInterval = 60) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("lowtide-batch", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        return try await withCheckedThrowingContinuation { continuation in
            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    continuation.resume(throwing: HTTPError.status(status, url))
                    return
                }
                guard let data, !data.isEmpty else {
                    continuation.resume(throwing: HTTPError.empty(url))
                    return
                }
                continuation.resume(returning: data)
            }.resume()
        }
    }

    /// 失敗時重試，間隔遞增。
    static func get(_ url: URL, retries: Int) async throws -> Data {
        var lastError: Error?
        for attempt in 0...retries {
            do {
                return try await get(url)
            } catch {
                lastError = error
                if attempt < retries {
                    try await Task.sleep(nanoseconds: UInt64(2 + attempt * 3) * 1_000_000_000)
                }
            }
        }
        throw lastError!
    }
}
