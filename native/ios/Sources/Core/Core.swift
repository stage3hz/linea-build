import Foundation

/// The shared core (Rust), as Swift sees it.
enum Core {
    /// Takes a text the core handed out, and gives the memory back to it.
    private static func take(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { invizent_string_free(pointer) }
        return String(cString: pointer)
    }

    static var version: String { take(invizent_core_version()) ?? "?" }

    struct Device: Encodable {
        let userId: String
        let deviceId: String
        let identityKey: String
        let registrationId: Int
    }

    /// The code two people compare for a pair of devices; nil if the pair is not valid.
    static func safetyCode(own: Device, other: Device) -> String? {
        struct Pair: Encodable { let own: Device; let other: Device }
        guard let data = try? JSONEncoder().encode(Pair(own: own, other: other)), let json = String(data: data, encoding: .utf8) else { return nil }
        return json.withCString { take(invizent_safety_code($0)) }
    }

    /// A JSON value as text, and back.
    static func text(_ value: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func value(_ text: String?) -> Any? {
        guard let data = text?.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// The headers and the time limit (seconds) of one request.
    /// Offline: `tier` ("slow" / "medium" / "fast", Sources/Offline/ServerPool.swift) stretches the time limit on a slow link.
    static func prepare(method: String, path: String, jsonBody: Bool, token: String?, proof: String?, tier: String? = nil) -> (headers: [(String, String)], timeout: TimeInterval)? {
        var request: [String: Any] = ["method": method, "path": path, "jsonBody": jsonBody, "platform": "ios",
                                      "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                                      "nowMs": Int(Date().timeIntervalSince1970 * 1000)]
        if !attestKey.isEmpty { request["attestKey"] = attestKey }
        if let token { request["token"] = token }
        if let proof { request["proof"] = proof }
        if let tier { request["tier"] = tier }
        guard let json = text(request), let made = value(json.withCString { take(invizent_http_prepare($0)) }) as? [String: Any],
              let list = made["headers"] as? [[String]], let limit = made["timeoutMs"] as? Double else { return nil }
        return (list.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }, limit / 1000)
    }

    /// What the server's answer means (see `invizent_http_read`).
    static func read(status: Int, body: String) -> [String: Any] {
        let answer = body.withCString { take(invizent_http_read(UInt16(clamping: status), $0)) }
        return value(answer) as? [String: Any] ?? [:]
    }

    /// The request of a server operation by its name: method, path and JSON body.
    static func call(_ op: String, _ args: [Any]) -> (method: String, path: String, body: String?)? {
        guard let argsText = text(args), let device = text(Account.deviceFields) else { return nil }
        let answer = op.withCString { op in argsText.withCString { args in device.withCString { take(invizent_api_call(op, args, $0)) } } }
        guard let made = value(answer) as? [String: Any], let method = made["method"] as? String, let path = made["path"] as? String else { return nil }
        return (method, path, made["body"] as? String)
    }

    /// Keep the exact Rust replyPreview implementation (including UTF-16 spoiler masking), but do not
    /// JSON-encode the encrypted attachment's preview, keys, reactions or the whole message to get 200 units.
    /// The fields below are precisely those read by chat_view.rs::reply_preview and attachment_label.
    static func replyPreview(_ message: [String: Any]) -> String? {
        var compact: [String: Any] = [:]
        compact["text"] = message["text"]
        if let meta = message["meta"] as? [String: Any] {
            var fields: [String: Any] = [:]
            fields["entities"] = meta["entities"]
            if let poll = meta["poll"] as? [String: Any] {
                fields["poll"] = poll.filter { $0.key == "question" }
            } else {
                fields["poll"] = meta["poll"]
            }
            if let action = meta["action"] as? [String: Any] {
                fields["action"] = action.filter { $0.key == "type" }
            } else {
                fields["action"] = meta["action"]
            }
            compact["meta"] = fields
        }
        if let file = message["attachment"] as? [String: Any] {
            var fields = file.filter { $0.key == "name" || $0.key == "mimeType" }
            if let media = file["media"] as? [String: Any] {
                fields["media"] = media.filter { $0.key == "durationMs" }
            }
            compact["attachment"] = fields
        } else {
            compact["attachment"] = message["attachment"]
        }
        return view("replyPreview", [compact]) as? String
    }

    /// A pure function of the core by its name (see `invizent_view`); nil when it has no answer.
    static func view(_ name: String, _ args: [Any]) -> Any? {
        guard let argsText = text(args) else { return nil }
        return value(name.withCString { name in argsText.withCString { take(invizent_view(name, $0)) } })
    }
}
