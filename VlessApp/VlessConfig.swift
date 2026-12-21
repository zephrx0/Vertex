import Foundation

struct VlessProfile: Codable {
    var name: String
    var uuid: String
    var address: String
    var port: Int
    var encryption: String        // обычно "none"
    var network: String           // tcp / ws / grpc ...
    var flow: String? = nil
    var security: String          // none / tls / reality
    var sni: String?
    var fingerprint: String?
    var publicKey: String?        // reality pbk
    var shortId: String?          // reality sid
    var path: String?             // ws path / grpc serviceName
    var allowInsecure: Bool = false

    var hostLabel: String { return "\(address):\(port)" }

    /// Приводит UUID без дефисов к каноничному формату 8-4-4-4-12 для Xray.
    var normalizedUUID: String {
        let clean = uuid.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "").lowercased()
        guard clean.count == 32 else { return uuid }
        let s = Array(clean)
        return String(s[0..<8]) + "-" + String(s[8..<12]) + "-" +
               String(s[12..<16]) + "-" + String(s[16..<20]) + "-" + String(s[20..<32])
    }
}

enum VlessParser {

    static func parse(_ uri: String) -> VlessProfile? {
        guard uri.lowercased().hasPrefix("vless://"),
              let url = URL(string: uri) else { return nil }

        let uuid = url.user ?? ""
        let host = url.host ?? ""
        let port = url.port ?? 443
        guard !uuid.isEmpty, !host.isEmpty else { return nil }

        var profile = VlessProfile(
            name: url.queryParameters["name"] ?? (url.fragment ?? host),
            uuid: uuid, address: host, port: port,
            encryption: url.queryParameters["encryption"] ?? "none",
            network: url.queryParameters["type"] ?? "tcp",
            security: url.queryParameters["security"] ?? "none"
        )
        profile.sni = url.queryParameters["sni"] ?? url.queryParameters["peer"]
        profile.fingerprint = url.queryParameters["fp"]
        profile.flow = url.queryParameters["flow"]
        profile.publicKey = url.queryParameters["pbk"]
        profile.shortId = url.queryParameters["sid"]
        profile.path = url.queryParameters["path"] ?? url.queryParameters["serviceName"]
        profile.allowInsecure = url.queryParameters["allowInsecure"] == "1"
        return profile
    }
}

extension VlessProfile {

    /// Обратная сборка ссылки vless:// (для «Поделиться»).
    var url: String {
        var components = URLComponents()
        components.scheme = "vless"
        components.user = uuid
        components.host = address
        components.port = port

        var items: [(String, String)] = [("type", network), ("security", security)]
        if let flow = flow { items.append(("flow", flow)) }
        if let sni = sni { items.append(("sni", sni)) }
        if let fp = fingerprint { items.append(("fp", fp)) }
        if security == "reality" {
            if let pbk = publicKey { items.append(("pbk", pbk)) }
            if let sid = shortId { items.append(("sid", sid)) }
        }
        if let path = path, !path.isEmpty {
            let key = network == "grpc" ? "serviceName" : "path"
            items.append((key, path))
        }
        if allowInsecure { items.append(("allowInsecure", "1")) }
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        components.fragment = name
        return components.string ?? ""
    }

    /// Accepts URI lists, base64 subscriptions, Clash/Mihomo YAML, and common Xray/Sing-box JSON.
    static func parseSubscription(_ body: String) -> [VlessProfile] {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        let links = parseLinks(text)
        if !links.isEmpty { return links }

        let jsonProfiles = parseJSONSubscription(text)
        if !jsonProfiles.isEmpty { return jsonProfiles }

        let yamlProfiles = parseClashYAML(text)
        if !yamlProfiles.isEmpty { return yamlProfiles }

        guard let decoded = decodeBase64(text), decoded != text else { return [] }
        return parseSubscription(decoded)
    }

    private static func parseLinks(_ text: String) -> [VlessProfile] {
        text.components(separatedBy: .newlines).compactMap { line in
            var value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("- ") { value = String(value.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            if value.count >= 2, value.first == "\"", value.last == "\"" {
                value = String(value.dropFirst().dropLast())
            }
            guard value.lowercased().hasPrefix("vless://") else { return nil }
            return VlessParser.parse(value)
        }
    }

    private static func decodeBase64(_ text: String) -> String? {
        var value = text.components(separatedBy: .whitespacesAndNewlines).joined()
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value += "=" }
        guard let data = Data(base64Encoded: value),
              let decoded = String(data: data, encoding: .utf8),
              !decoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return decoded
    }

    private static func parseClashYAML(_ text: String) -> [VlessProfile] {
        var profiles: [VlessProfile] = []
        var current: [String: String]?
        var parents: [(indent: Int, key: String)] = []
        var inProxies = false

        func finishCurrent() {
            guard let values = current else { return }
            current = nil
            guard let profile = profile(from: values) else { return }
            profiles.append(profile)
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let indent = rawLine.prefix { $0 == " " }.count

            if indent == 0 {
                if line == "proxies:" || line.hasPrefix("proxies: ") {
                    inProxies = true
                    continue
                }
                if inProxies {
                    finishCurrent()
                    break
                }
            }
            guard inProxies else { continue }

            if line == "-" || line.hasPrefix("- ") {
                finishCurrent()
                current = [:]
                parents = []
                let mapping = line == "-" ? "" : String(line.dropFirst(2))
                if !mapping.isEmpty {
                    var values = current ?? [:]
                    addYAMLMapping(mapping, indent: indent + 2, values: &values, parents: &parents)
                    current = values
                }
                continue
            }

            if var values = current {
                addYAMLMapping(line, indent: indent, values: &values, parents: &parents)
                current = values
            }
        }
        finishCurrent()
        return profiles
    }

    private static func addYAMLMapping(_ source: String,
                                       indent: Int,
                                       values: inout [String: String],
                                       parents: inout [(indent: Int, key: String)]) {
        guard let colon = source.firstIndex(of: ":") else { return }
        let key = String(source[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let rawValue = String(source[source.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)

        while let last = parents.last, last.indent >= indent { parents.removeLast() }
        let path = (parents.map { $0.key } + [key]).joined(separator: ".")
        if rawValue.isEmpty || rawValue == "{}" {
            parents.append((indent: indent, key: key))
        } else {
            values[path] = yamlScalar(rawValue)
        }
    }

    private static func yamlScalar(_ rawValue: String) -> String {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.first == "\"", value.last == "\"" {
            value = String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        } else if value.count >= 2, value.first == "'", value.last == "'" {
            value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        } else if let comment = value.range(of: " #") {
            value = String(value[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    private static func profile(from values: [String: String]) -> VlessProfile? {
        func first(_ keys: [String]) -> String? {
            for key in keys {
                if let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        guard first(["type", "protocol"])?.lowercased() == "vless",
              let address = first(["server", "address"]),
              let uuid = first(["uuid", "id"]) else { return nil }
        let port = Int(first(["port", "server_port"]) ?? "443") ?? 443
        let network = first(["network", "transport.type"]) ?? "tcp"
        let publicKey = first(["reality-opts.public-key", "reality-opts.public_key",
                               "tls.reality.public-key", "tls.reality.public_key",
                               "realitySettings.publicKey", "realitySettings.public_key", "pbk"])
        let tlsEnabled = ["tls", "tls.enabled", "tlsSettings.enabled"].contains {
            values[$0]?.lowercased() == "true"
        }
        let declaredSecurity = first(["security", "streamSettings.security"])?.lowercased()
        let security = publicKey != nil ? "reality" : (tlsEnabled ? "tls" : (declaredSecurity ?? "none"))
        let sni = first(["servername", "server-name", "sni", "tls.server-name", "tls.server_name",
                         "tls.servername", "tlsSettings.serverName", "realitySettings.serverName"])
        let fingerprint = first(["client-fingerprint", "fingerprint", "tls.fingerprint", "tls.utls.fingerprint",
                                 "realitySettings.fingerprint", "fp"])
        let shortId = first(["reality-opts.short-id", "reality-opts.short_id",
                             "tls.reality.short-id", "tls.reality.short_id",
                             "realitySettings.shortId", "realitySettings.short_id", "sid"])
        let path = first(["ws-opts.path", "ws.path", "transport.path", "grpc-opts.grpc-service-name",
                          "grpc.service_name", "grpcSettings.serviceName", "path", "serviceName"])
        let insecure = ["skip-cert-verify", "allowInsecure", "tls.insecure", "tlsSettings.allowInsecure"]
            .contains { values[$0]?.lowercased() == "true" || values[$0] == "1" }

        return VlessProfile(name: first(["name"]) ?? address,
                            uuid: uuid,
                            address: address,
                            port: port,
                            encryption: first(["encryption"]) ?? "none",
                            network: network,
                            flow: first(["flow"]),
                            security: security,
                            sni: sni,
                            fingerprint: fingerprint,
                            publicKey: publicKey,
                            shortId: shortId,
                            path: path,
                            allowInsecure: insecure)
    }

    private static func parseJSONSubscription(_ text: String) -> [VlessProfile] {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
        let candidates = extractJSONProfiles(from: root, fallbackName: nil)
        var profiles: [VlessProfile] = []
        for candidate in candidates where !profiles.contains(where: { $0.url == candidate.url }) {
            profiles.append(candidate)
        }
        return profiles
    }

    private static func extractJSONProfiles(from value: Any,
                                            fallbackName: String?,
                                            depth: Int = 0) -> [VlessProfile] {
        guard depth < 12 else { return [] }
        if let object = value as? [String: Any] {
            let name = (object["remarks"] as? String) ?? (object["name"] as? String) ?? fallbackName
            if let xrayProfile = profile(fromXrayOutbound: object, fallbackName: name) {
                return [xrayProfile]
            }
            if let directProfile = profile(fromJSON: object) {
                return [directProfile]
            }
            return object.values.flatMap { extractJSONProfiles(from: $0, fallbackName: name, depth: depth + 1) }
        }
        if let array = value as? [Any] {
            return array.flatMap { extractJSONProfiles(from: $0, fallbackName: fallbackName, depth: depth + 1) }
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().contains("vless://") { return parseLinks(trimmed) }
            if trimmed.first == "{" || trimmed.first == "[",
               let data = trimmed.data(using: .utf8),
               let nested = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                return extractJSONProfiles(from: nested, fallbackName: fallbackName, depth: depth + 1)
            }
            let encoded = trimmed.hasPrefix("base64:") ? String(trimmed.dropFirst("base64:".count)) : trimmed
            guard let decoded = decodeBase64(encoded), decoded != encoded else { return [] }
            let body = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.lowercased().contains("vless://") { return parseLinks(body) }
            if let data = body.data(using: .utf8),
               let nested = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                return extractJSONProfiles(from: nested, fallbackName: fallbackName, depth: depth + 1)
            }
        }
        return []
    }

    static func jsonSubscriptionOutline(_ text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }

        func keys(_ value: Any?) -> String? {
            guard let object = value as? [String: Any] else { return nil }
            return object.keys.sorted().prefix(12).joined(separator: ", ")
        }

        if let object = root as? [String: Any] {
            var summary = "Поля: \(object.keys.sorted().prefix(12).joined(separator: ", "))"
            for key in ["outbounds", "proxies", "servers", "nodes", "configs", "data"] {
                if let values = object[key] as? [Any], let first = values.first, let firstKeys = keys(first) {
                    summary += "; \(key)[0]: \(firstKeys)"
                    break
                }
            }
            return summary
        }
        if let array = root as? [Any] {
            let firstKeys = array.first.flatMap { keys($0) } ?? "нет полей"
            return "Массив JSON (\(array.count)); первый элемент: \(firstKeys)"
        }
        return "Корень JSON: \(type(of: root))"
    }

    private static func profile(fromJSON object: [String: Any]) -> VlessProfile? {
        var values: [String: String] = [:]
        flattenJSON(object, prefix: "", into: &values)
        if let type = object["type"] as? String { values["type"] = type }
        if let protocolName = object["protocol"] as? String { values["protocol"] = protocolName }
        if values["name"] == nil, let tag = object["tag"] as? String { values["name"] = tag }
        return profile(from: values)
    }

    private static func profile(fromXrayOutbound object: [String: Any],
                                fallbackName: String? = nil) -> VlessProfile? {
        guard (object["protocol"] as? String)?.lowercased() == "vless",
              let settings = object["settings"] as? [String: Any],
              let node = (settings["vnext"] as? [[String: Any]])?.first,
              let user = (node["users"] as? [[String: Any]])?.first else { return nil }

        var values: [String: String] = ["type": "vless"]
        if let value = object["tag"] as? String,
           !["proxy", "out", "vless-out"].contains(value.lowercased()) {
            values["name"] = value
        } else if let fallbackName = fallbackName, !fallbackName.isEmpty {
            values["name"] = fallbackName
        }
        if let value = node["address"] as? String { values["server"] = value }
        if let value = node["port"] { values["port"] = jsonScalar(value) ?? "443" }
        if let value = user["id"] as? String { values["uuid"] = value }
        if let value = user["encryption"] as? String { values["encryption"] = value }
        if let value = user["flow"] as? String { values["flow"] = value }

        let stream = object["streamSettings"] as? [String: Any] ?? [:]
        values["network"] = stream["network"] as? String ?? "tcp"
        values["security"] = stream["security"] as? String ?? "none"
        let tls = stream["tlsSettings"] as? [String: Any] ?? [:]
        let reality = stream["realitySettings"] as? [String: Any] ?? [:]
        values["sni"] = (reality["serverName"] as? String) ?? (tls["serverName"] as? String)
        values["fingerprint"] = (reality["fingerprint"] as? String) ?? (tls["fingerprint"] as? String)
        values["pbk"] = reality["publicKey"] as? String
        values["sid"] = reality["shortId"] as? String
        if let insecure = tls["allowInsecure"] as? Bool { values["allowInsecure"] = insecure ? "true" : "false" }
        let ws = stream["wsSettings"] as? [String: Any] ?? [:]
        let grpc = stream["grpcSettings"] as? [String: Any] ?? [:]
        values["path"] = ws["path"] as? String ?? grpc["serviceName"] as? String
        return profile(from: values)
    }

    private static func flattenJSON(_ object: [String: Any],
                                    prefix: String,
                                    into values: inout [String: String]) {
        for (key, item) in object {
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let nested = item as? [String: Any] {
                flattenJSON(nested, prefix: path, into: &values)
            } else if let scalar = jsonScalar(item) {
                values[path] = scalar
                if prefix.isEmpty { values[key] = scalar }
            }
        }
    }

    private static func jsonScalar(_ value: Any) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if String(cString: number.objCType) == "c" { return number.boolValue ? "true" : "false" }
            return number.stringValue
        }
        return nil
    }
}

private extension URL {
    var queryParameters: [String: String] {
        var result: [String: String] = [:]
        guard let query = URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems?
            .map({ ($0.name, $0.value ?? "") }) else { return result }
        // iOS 12: Dictionary(uniqueKeysWithValues:) падает на дублях
        for (key, value) in query { result[key] = value }
        return result
    }
}
