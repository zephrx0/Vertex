import Foundation
import CoreFoundation
#if canImport(VlessCore)
import VlessCore
#endif

struct VlessProfile: Codable {
    var name: String
    var uuid: String
    var address: String
    var port: Int
    var encryption: String        // обычно "none"
    var network: String           // tcp / ws / grpc / http (h2)
    var flow: String? = nil
    var security: String          // none / tls / reality
    var sni: String?
    var fingerprint: String?
    var publicKey: String?        // reality pbk
    var shortId: String?          // reality sid
    var path: String?             // ws/http path или grpc serviceName
    var allowInsecure: Bool = false
    var hostHeader: String? = nil // ws/http Host header
    var alpn: String? = nil       // tls ALPN ("h2,http/1.1")
    var spx: String? = nil        // reality spiderX
    var headerType: String? = nil // tcp headerType ("http")

    var hostLabel: String {
        let host = VlessProfile.cleanHost(address)
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    var normalizedUUID: String {
        return VlessProfile.canonicalUUID(uuid)
    }

    var isUnsupportedTransport: Bool {
        let net = network.lowercased()
        return net == "xhttp" || net == "splithttp" || net == "httpupgrade" || net == "kcp" || net == "mkcp" || net == "quic"
    }

    var isDummyInfoEntry: Bool {
        let h = VlessProfile.cleanHost(address).lowercased()
        return port <= 1 && !h.contains(".") && !h.contains(":")
    }

    func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSONString(_ json: String) -> VlessProfile? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(VlessProfile.self, from: data)
    }

    static func cleanHost(_ raw: String) -> String {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("[") && h.hasSuffix("]") && h.count > 2 {
            h.removeFirst()
            h.removeLast()
        }
        return h
    }

    static func canonicalUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = trimmed.replacingOccurrences(of: "-", with: "").lowercased()
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        guard compact.count == 32, compact.rangeOfCharacter(from: hex.inverted) == nil else {
            return trimmed
        }
        let s = Array(compact)
        return String(s[0..<8]) + "-" + String(s[8..<12]) + "-" +
               String(s[12..<16]) + "-" + String(s[16..<20]) + "-" + String(s[20..<32])
    }

    static func parseBool(_ raw: String?) -> Bool {
        guard let val = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !val.isEmpty else { return false }
        return val == "1" || val == "true" || val == "yes" || val == "on"
    }
}

enum VlessParser {

    /// Парсинг vless:// с учётом строгого URL(string:) на iOS 12 (RFC 2396 не принимает
    /// пробелы, кириллицу и эмодзи в #fragment) и всех строковых/числовых форм allowInsecure.
    static func parse(_ uri: String) -> VlessProfile? {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("vless://") else { return nil }

        var basePart = trimmed
        var decodedFragment: String? = nil
        if let hashIndex = trimmed.firstIndex(of: "#") {
            basePart = String(trimmed[..<hashIndex])
            let rawFrag = String(trimmed[trimmed.index(after: hashIndex)...])
            decodedFragment = (rawFrag.removingPercentEncoding ?? rawFrag)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let parsedURL: URL? = URL(string: basePart) ?? {
            let allowed = CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "[]%:@/?&=-._~+"))
            guard let safe = basePart.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return URL(string: safe)
        }()
        guard let url = parsedURL else { return nil }

        let uuidRaw = (url.user?.removingPercentEncoding ?? url.user ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let host = VlessProfile.cleanHost(url.host ?? "")
        let port = url.port ?? 443
        guard !uuidRaw.isEmpty, !host.isEmpty, port > 0, port < 65536 else { return nil }

        let params = url.queryParameters
        func param(_ names: String...) -> String? {
            for name in names {
                if let exact = params[name], !exact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return exact.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let ci = params[name.lowercased()], !ci.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return ci.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return nil
        }

        let displayName: String = {
            if let qName = param("name", "remarks") { return qName }
            if let frag = decodedFragment, !frag.isEmpty { return frag }
            return host
        }()

        let network = (param("type", "network") ?? "tcp").lowercased()
        let security = (param("security") ?? "none").lowercased()

        var profile = VlessProfile(
            name: displayName,
            uuid: VlessProfile.canonicalUUID(uuidRaw),
            address: host,
            port: port,
            encryption: param("encryption") ?? "none",
            network: network,
            security: security
        )
        profile.sni = param("sni", "peer", "serverName")
        profile.fingerprint = param("fp", "fingerprint")
        profile.flow = param("flow")
        profile.publicKey = param("pbk", "publicKey")
        profile.shortId = param("sid", "shortId")
        profile.path = param("path", "serviceName")
        profile.hostHeader = param("host")
        profile.alpn = param("alpn")
        profile.spx = param("spx", "spiderX")
        profile.headerType = param("headerType")
        profile.allowInsecure = VlessProfile.parseBool(
            param("allowInsecure", "insecure", "allow_insecure", "skip-cert-verify")
        )
        return profile
    }
}

extension VlessProfile {

    var url: String {
        let host = VlessProfile.cleanHost(address)
        let hostPart = host.contains(":") ? "[\(host)]" : host
        var components = URLComponents()
        components.scheme = "vless"
        components.user = normalizedUUID
        components.port = port

        var items: [(String, String)] = [("type", network), ("security", security)]
        if !encryption.isEmpty && encryption != "none" { items.append(("encryption", encryption)) }
        if let flow = flow, !flow.isEmpty { items.append(("flow", flow)) }
        if let sni = sni, !sni.isEmpty { items.append(("sni", sni)) }
        if let fp = fingerprint, !fp.isEmpty { items.append(("fp", fp)) }
        if let alpn = alpn, !alpn.isEmpty { items.append(("alpn", alpn)) }
        if let hostHeader = hostHeader, !hostHeader.isEmpty { items.append(("host", hostHeader)) }
        if let headerType = headerType, !headerType.isEmpty { items.append(("headerType", headerType)) }
        if security == "reality" {
            if let pbk = publicKey, !pbk.isEmpty { items.append(("pbk", pbk)) }
            if let sid = shortId, !sid.isEmpty { items.append(("sid", sid)) }
            if let spx = spx, !spx.isEmpty { items.append(("spx", spx)) }
        }
        if let path = path, !path.isEmpty {
            let key = network == "grpc" ? "serviceName" : "path"
            items.append((key, path))
        }
        if allowInsecure { items.append(("allowInsecure", "1")) }
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        components.fragment = name

        if !host.contains(":") {
            components.host = host
            if let built = components.string { return built }
        }
        let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
        let frag = name.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
            .map { "#\($0)" } ?? ""
        return "vless://\(normalizedUUID)@\(hostPart):\(port)\(query)\(frag)"
    }

    static func parseSubscription(_ body: String) -> [VlessProfile] {
        return parseSubscription(body, depth: 0)
    }

    private static func parseSubscription(_ body: String, depth: Int) -> [VlessProfile] {
        guard depth < 3 else { return [] }
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }

        let links = parseLinks(text)
        if !links.isEmpty { return links }

        let jsonProfiles = parseJSONSubscription(text)
        if !jsonProfiles.isEmpty { return jsonProfiles }

        let yamlProfiles = parseClashYAML(text)
        if !yamlProfiles.isEmpty { return yamlProfiles }

        guard let decoded = decodeBase64(text), decoded != text else { return [] }
        return parseSubscription(decoded, depth: depth + 1)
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

    /// Полноценный разбор Clash / Mihomo YAML 1.2 через gopkg.in/yaml.v3 в VlessCore
    /// (flow-маппинги `- {name: "DE: 01", server: 2001:db8::1, ...}`, якоря `<<`, списки `alpn` и кавычки).
    private static func parseClashYAML(_ text: String) -> [VlessProfile] {
        #if canImport(VlessCore)
        let json = VlesscoreYamlToJson(text)
        guard !json.isEmpty else { return [] }
        return parseJSONSubscription(json)
        #else
        return []
        #endif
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
              let rawAddress = first(["server", "address"]),
              let uuid = first(["uuid", "id"]) else { return nil }
        let address = VlessProfile.cleanHost(rawAddress)
        let port = Int(first(["port", "server_port"]) ?? "443") ?? 443
        var network = (first(["network", "transport.type"]) ?? "tcp").lowercased()
        var headerType = first(["headerType", "tcpSettings.header.type"])

        if network == "http",
           (values["http-opts.path"] != nil || values["http-opts.path.0"] != nil || values["http-opts.method"] != nil) {
            network = "tcp"
            headerType = "http"
        }

        let publicKey = first(["reality-opts.public-key", "reality-opts.public_key",
                               "tls.reality.public-key", "tls.reality.public_key",
                               "realitySettings.publicKey", "realitySettings.public_key", "pbk"])
        let tlsEnabled = ["tls", "tls.enabled", "tlsSettings.enabled"].contains {
            VlessProfile.parseBool(values[$0])
        }
        let declaredSecurity = first(["security", "streamSettings.security"])?.lowercased()
        let security = publicKey != nil ? "reality" : (tlsEnabled ? "tls" : (declaredSecurity ?? "none"))
        let sni = first(["servername", "server-name", "sni", "tls.server-name", "tls.server_name",
                         "tls.servername", "tlsSettings.serverName", "realitySettings.serverName"])
        let fingerprint = first(["client-fingerprint", "fingerprint", "tls.fingerprint", "tls.utls.fingerprint",
                                 "realitySettings.fingerprint", "tlsSettings.fingerprint", "fp"])
        let shortId = first(["reality-opts.short-id", "reality-opts.short_id",
                             "tls.reality.short-id", "tls.reality.short_id",
                             "realitySettings.shortId", "realitySettings.short_id", "sid"])
        let path = first(["ws-opts.path", "ws.path", "transport.path",
                          "h2-opts.path", "http-opts.path.0", "http-opts.path",
                          "grpc-opts.grpc-service-name", "grpc.service_name",
                          "grpcSettings.serviceName", "path", "serviceName"])
        let hostHeader = first(["ws-opts.headers.Host", "ws-opts.headers.host",
                                "h2-opts.host.0", "h2-opts.host",
                                "http-opts.headers.Host.0", "http-opts.headers.host.0",
                                "http-opts.headers.Host", "http-opts.headers.host",
                                "transport.headers.Host", "transport.headers.host",
                                "wsSettings.headers.Host", "wsSettings.headers.host", "host"])
        let alpn = first(["alpn", "tls.alpn", "tlsSettings.alpn"])
        let spx = first(["reality-opts.spider-x", "reality-opts.spider_x", "realitySettings.spiderX", "spx"])
        let insecure = ["skip-cert-verify", "skip_cert_verify", "allowInsecure", "allow_insecure",
                        "insecure", "tls.insecure", "tlsSettings.allowInsecure"]
            .contains { VlessProfile.parseBool(values[$0]) }

        return VlessProfile(name: first(["name", "remarks"]) ?? address,
                            uuid: VlessProfile.canonicalUUID(uuid),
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
                            allowInsecure: insecure,
                            hostHeader: hostHeader,
                            alpn: alpn,
                            spx: spx,
                            headerType: headerType)
    }

    private static func parseJSONSubscription(_ text: String) -> [VlessProfile] {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) else { return [] }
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
               let nested = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) {
                return extractJSONProfiles(from: nested, fallbackName: fallbackName, depth: depth + 1)
            }
            let encoded = trimmed.hasPrefix("base64:") ? String(trimmed.dropFirst("base64:".count)) : trimmed
            guard let decoded = decodeBase64(encoded), decoded != encoded else { return [] }
            let body = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.lowercased().contains("vless://") { return parseLinks(body) }
            if let data = body.data(using: .utf8),
               let nested = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) {
                return extractJSONProfiles(from: nested, fallbackName: fallbackName, depth: depth + 1)
            }
        }
        return []
    }

    static func jsonSubscriptionOutline(_ text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) else { return nil }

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
        values["spx"] = reality["spiderX"] as? String
        if let alpnList = tls["alpn"] as? [Any] {
            let items = alpnList.compactMap { jsonScalar($0) }
            if !items.isEmpty { values["alpn"] = items.joined(separator: ",") }
        }
        if let insecureVal = tls["allowInsecure"], let s = jsonScalar(insecureVal) {
            values["allowInsecure"] = s
        }
        let ws = stream["wsSettings"] as? [String: Any] ?? [:]
        let grpc = stream["grpcSettings"] as? [String: Any] ?? [:]
        let http = stream["httpSettings"] as? [String: Any] ?? [:]
        let tcp = stream["tcpSettings"] as? [String: Any] ?? [:]
        if let tcpHeader = tcp["header"] as? [String: Any],
           let hType = tcpHeader["type"] as? String {
            values["headerType"] = hType
        }
        values["path"] = (ws["path"] as? String) ?? (grpc["serviceName"] as? String) ?? (http["path"] as? String)
        if let wsHeaders = ws["headers"] as? [String: Any] {
            values["host"] = (wsHeaders["Host"] as? String) ?? (wsHeaders["host"] as? String)
        } else if let httpHosts = http["host"] as? [Any],
                  let firstHost = httpHosts.compactMap({ jsonScalar($0) }).first {
            values["host"] = firstHost
        }
        return profile(from: values)
    }

    private static func flattenJSON(_ object: [String: Any],
                                    prefix: String,
                                    into values: inout [String: String]) {
        for (key, item) in object {
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let nested = item as? [String: Any] {
                flattenJSON(nested, prefix: path, into: &values)
            } else if let array = item as? [Any] {
                let scalars = array.compactMap { jsonScalar($0) }
                if !scalars.isEmpty {
                    let joined = scalars.joined(separator: ",")
                    values[path] = joined
                    if prefix.isEmpty { values[key] = joined }
                    for (idx, element) in scalars.enumerated() {
                        values["\(path).\(idx)"] = element
                    }
                }
            } else if let scalar = jsonScalar(item) {
                values[path] = scalar
                if prefix.isEmpty { values[key] = scalar }
            }
        }
    }

    private static func jsonScalar(_ value: Any) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        return nil
    }
}

private extension URL {
    var queryParameters: [String: String] {
        var result: [String: String] = [:]
        guard let items = URLComponents(url: self, resolvingAgainstBaseURL: false)?.queryItems else {
            return result
        }
        for item in items {
            let val = item.value ?? ""
            result[item.name] = val
            let lower = item.name.lowercased()
            if result[lower] == nil {
                result[lower] = val
            }
        }
        return result
    }
}
