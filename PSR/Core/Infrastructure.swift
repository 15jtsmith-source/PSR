import Foundation
import Security

// MARK: - Errors

enum AppError: LocalizedError, Equatable {
    case notConfigured(String)
    case network(String)
    case http(status: Int, message: String)
    case rateLimited(retryAfter: TimeInterval?)
    case unauthorized(String)
    case decoding(String)
    case unavailable(String)
    case timeout
    case radio(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured(let s): return s
        case .network(let s): return "Network error: \(s)"
        case .http(let status, let message):
            return message.isEmpty ? "Server returned HTTP \(status)." : "Server returned HTTP \(status): \(message)"
        case .rateLimited(let after):
            if let after { return "Rate limited by the data provider. Try again in \(Int(after)) s." }
            return "Rate limited by the data provider. Try again shortly."
        case .unauthorized(let s): return s
        case .decoding(let s): return "Unexpected data from provider: \(s)"
        case .unavailable(let s): return s
        case .timeout: return "The request timed out."
        case .radio(let s): return s
        }
    }

    static func wrap(_ error: Error) -> AppError {
        if let e = error as? AppError { return e }
        if let u = error as? URLError {
            if u.code == .timedOut { return .timeout }
            return .network(u.localizedDescription)
        }
        if let d = error as? DecodingError { return .decoding(String(describing: d).prefix(200).description) }
        return .network(error.localizedDescription)
    }
}

// MARK: - JSON file storage

/// Stores Codable values as JSON files in Application Support/PSR.
enum JSONStore {
    private static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("PSR", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func url(for name: String) -> URL {
        directory.appendingPathComponent("\(name).json")
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        let url = url(for: name)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to name: String) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(value)
            try data.write(to: url(for: name), options: [.atomic])
        } catch {
            #if DEBUG
            print("JSONStore save failed for \(name): \(error)")
            #endif
        }
    }

    static func modificationDate(of name: String) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url(for: name).path)
        return attrs?[.modificationDate] as? Date
    }
}

// MARK: - Keychain (API credentials)

enum KeychainStore {
    private static let service = "com.psr.PublicSafetyRadio.credentials"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    enum Keys {
        static let repeaterBookToken = "repeaterbook.token"
    }
}

// MARK: - HTTP

/// Refuses HTTP redirects so credentials are never forwarded to an unexpected host.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct HTTPClient {
    let session: URLSession

    static let shared = HTTPClient(session: {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .useProtocolCachePolicy
        config.urlCache = URLCache(memoryCapacity: 8 << 20, diskCapacity: 64 << 20)
        return URLSession(configuration: config)
    }())

    static let noRedirect = HTTPClient(session: {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }())

    func data(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: url)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AppError.wrap(error)
        }
        guard let http = response as? HTTPURLResponse else { return data }
        switch http.statusCode {
        case 200..<300:
            return data
        case 300..<400:
            throw AppError.http(status: http.statusCode, message: "Unexpected redirect was refused for safety.")
        case 401, 403:
            throw AppError.unauthorized(Self.snippet(data) ?? "Access denied by provider (HTTP \(http.statusCode)).")
        case 429:
            let after = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init)
            throw AppError.rateLimited(retryAfter: after)
        default:
            throw AppError.http(status: http.statusCode, message: Self.snippet(data) ?? "")
        }
    }

    func json<T: Decodable>(_ type: T.Type, from url: URL, headers: [String: String] = [:],
                            decoder: JSONDecoder = JSONDecoder()) async throws -> T {
        let data = try await data(url, headers: headers)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw AppError.wrap(error)
        }
    }

    private static func snippet(_ data: Data) -> String? {
        guard !data.isEmpty, let s = String(data: data.prefix(300), encoding: .utf8) else { return nil }
        // Pull "detail"/"message"/"error" out of JSON error bodies when present.
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["detail", "message", "error", "title"] {
                if let v = obj[key] as? String { return v }
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Formatting helpers

enum Fmt {
    static func mhz(_ v: Double) -> String { String(format: "%.4f", v) }

    static func hzToMHz(_ hz: Int) -> String { String(format: "%.5f", Double(hz) / 1_000_000) }

    static func distance(_ meters: Double) -> String {
        let miles = meters / 1609.344
        if miles < 0.1 { return String(format: "%.0f ft", meters * 3.28084) }
        return miles < 10 ? String(format: "%.1f mi", miles) : String(format: "%.0f mi", miles)
    }

    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static let dateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func relativeString(_ date: Date?) -> String {
        guard let date else { return "—" }
        return relative.localizedString(for: date, relativeTo: Date())
    }
}

/// ISO-8601 date parsing that tolerates fractional seconds.
enum ISODate {
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func parse(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        return plain.date(from: s) ?? fractional.date(from: s)
    }
}
