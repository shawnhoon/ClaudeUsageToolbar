import Foundation
import Security

// One rate-limit bucket as reported by Anthropic's OAuth usage endpoint.
struct OfficialLimit: Identifiable, Codable {
    let kind: String       // "session" | "weekly_all" | "weekly_scoped"
    let label: String
    let percent: Double
    let severity: String   // "normal" | "warning" | "critical" ...
    let resetsAt: Date?
    var id: String { kind + label }
}

enum OfficialUsageError: LocalizedError {
    case noToken
    case tokenExpired
    case rateLimited(retryAfter: TimeInterval?)
    case http(Int)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .noToken: return "No Claude Code sign-in found in Keychain"
        case .tokenExpired: return "Sign-in expired — open Claude Code to refresh"
        case .rateLimited: return "Usage API rate-limited — showing last values"
        case .http(let code): return code == 401
            ? "Sign-in expired — open Claude Code to refresh"
            : "Usage API error (HTTP \(code))"
        case .badResponse: return "Unexpected usage API response"
        }
    }
}

enum OfficialUsage {
    /// Reads Claude Code's OAuth access token from the macOS Keychain.
    /// The `security` CLI path is tried first — it reads Claude Code's item
    /// without triggering a per-app Keychain authorization prompt; the
    /// Security-framework path is the fallback.
    static func keychainToken() throws -> String {
        if let raw = cliRead() ?? frameworkRead(),
           let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
           let oauth = obj["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String {
            if let expiresAt = oauth["expiresAt"] as? Double,
               Date(timeIntervalSince1970: expiresAt / 1000) < Date() {
                throw OfficialUsageError.tokenExpired
            }
            return token
        }
        throw OfficialUsageError.noToken
    }

    private static func frameworkRead() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func cliRead() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch { return nil }
    }

    static func fetchLimits() async throws -> [OfficialLimit] {
        let token = try keychainToken()
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            if http.statusCode == 429 {
                let retryAfter = http.value(forHTTPHeaderField: "retry-after")
                    .flatMap(TimeInterval.init)
                throw OfficialUsageError.rateLimited(retryAfter: retryAfter)
            }
            throw OfficialUsageError.http(http.statusCode)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = obj["limits"] as? [[String: Any]]
        else { throw OfficialUsageError.badResponse }

        return limits.compactMap { limit in
            guard let kind = limit["kind"] as? String else { return nil }
            let percent = (limit["percent"] as? Double) ?? Double(limit["percent"] as? Int ?? 0)
            let severity = limit["severity"] as? String ?? "normal"
            let resetsAt = (limit["resets_at"] as? String).flatMap(parseDate)

            var label: String
            switch kind {
            case "session": label = "Session (5h)"
            case "weekly_all": label = "Week · all models"
            case "weekly_scoped":
                let scoped = ((limit["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
                label = "Week · \(scoped ?? "scoped")"
            default: label = kind
            }
            return OfficialLimit(kind: kind, label: label, percent: percent,
                                 severity: severity, resetsAt: resetsAt)
        }
    }

    /// The endpoint returns microsecond fractions, which ISO8601DateFormatter
    /// rejects — trim to milliseconds first.
    private static func parseDate(_ raw: String) -> Date? {
        let trimmed = raw.replacingOccurrences(
            of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fmt.date(from: trimmed) { return d }
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.date(from: trimmed)
    }
}
