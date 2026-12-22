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
    var encryption: String               // обычно "none"
    var network: String                  // tcp / ws / grpc / http
    var flow: String? = nil
    var security: String                 // none / tls / reality
    var sni: String?
    var fingerprint: String?
    var publicKey: String?               // reality pbk
    var shortId: String?                 // reality sid
    var path: String?                    // ws/http/tcp path или grpc serviceName
    var allowInsecure: Bool = false
    var hostHeader: String? = nil        // ws/http/tcp Host header
    var hosts: [String]? = nil           // множественные Host (HTTP/2 или TCP HTTP header)
    var grpcAuthority: String? = nil     // gRPC authority / Host
    var grpcMultiMode: Bool = false      // gRPC mode=multi
    var alpn: String? = nil              // tls ALPN ("h2,http/1.1")
    var spx: String? = nil               // reality spiderX
    var headerType: String? = nil        // tcp headerType ("http")
    var source: String? = nil            // URL подписки, из которой пришёл профиль

    enum CodingKeys: String, CodingKey {
        case name, uuid, address, port, encryption, network, flow, security, sni
        case fingerprint, publicKey, shortId, path, allowInsecure, hostHeader, hosts
        case grpcAuthority, grpcMultiMode, alpn, spx, headerType, source
    }

    var canonicalNetwork: String {
        return VlessProfile.normalizeNetwork(network)
    }

    var canonicalSecurity: String {
        return VlessProfile.normalizeSecurity(security)
    }

    var resolvedHosts: [String] {
        if let list = hosts?.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }),
           !list.isEmpty {
            return list
        }
        if let single = hostHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !single.isEmpty {
            return single
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    var hostLabel: String {
        let host = VlessProfile.cleanHost(address)
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    var normalizedUUID: String {
        return VlessProfile.canonicalUUID(uuid)
    }

    var dedupKey: String {
        let host = VlessProfile.cleanHost(address).lowercased()
        let net = canonicalNetwork
        let sec = canonicalSecurity
        let hostPart = resolvedHosts.joined(separator: ",").lowercased()
        let base = [
            normalizedUUID.lowercased(),
            host,
            String(port),
            net,
            sec,
            (flow ?? "").lowercased(),
            (sni ?? "").lowercased(),
            (fingerprint ?? "").lowercased(),
            publicKey ?? "",
            (shortId ?? "").lowercased(),
            path ?? "",
            hostPart,
            (grpcAuthority ?? "").lowercased(),
            grpcMultiMode ? "multi" : "gun",
            (headerType ?? "").lowercased(),
            (alpn ?? "").lowercased(),
            spx ?? "",
            allowInsecure ? "1" : "0"
        ].joined(separator: "|")
        if isDummyInfoEntry {
            return base + "|info:" + name
        }
        return base
    }

    var unsupportedReason: String? {
        let cleanAddr = VlessProfile.cleanHost(address)
        if cleanAddr.isEmpty {
            return "В профиле не указан адрес сервера."
        }
        if !(1...65535).contains(port) {
            return "Некорректный порт сервера: \(port)."
        }
        if !VlessProfile.isValidUUID(uuid) {
            return "Некорректный VLESS UUID в профиле."
        }

        let net = canonicalNetwork
        let allowedNetworks: Set<String> = ["tcp", "ws", "grpc", "http"]
        if !allowedNetworks.contains(net) {
            return "Сервер использует транспорт \(network), который не поддерживается ядром под iOS 12+ (доступны tcp, ws, grpc, h2)."
        }

        let sec = canonicalSecurity
        let allowedSecurities: Set<String> = ["none", "tls", "reality"]
        if !allowedSecurities.contains(sec) {
            return "Тип защиты \(security) не поддерживается (доступны none, tls, reality)."
        }

        let trimmedFlow = (flow ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedFlows: Set<String> = ["", "xtls-rprx-vision", "xtls-rprx-vision-udp443"]
        if !allowedFlows.contains(trimmedFlow) {
            return "Режим flow \(trimmedFlow) не поддерживается Xray 1.8.3."
        }
        if !trimmedFlow.isEmpty && (net != "tcp" || (sec != "tls" && sec != "reality")) {
            return "Flow \(trimmedFlow) поддерживается только для TCP с TLS или Reality."
        }

        if sec == "reality" {
            let allowedRealityNets: Set<String> = ["tcp", "grpc", "http"]
            if !allowedRealityNets.contains(net) {
                return "Сочетание Reality + \(network) не поддерживается Xray (Reality работает только с tcp, grpc или h2)."
            }
            let pbk = (publicKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !VlessProfile.isValidRealityPublicKey(pbk) {
                return "В профиле Reality отсутствует или некорректен публичный ключ (pbk)."
            }
            let sid = (shortId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !sid.isEmpty {
                let hex = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
                if sid.count > 16 || sid.rangeOfCharacter(from: hex.inverted) != nil {
                    return "Некорректный Reality shortId (sid): ожидается до 16 hex-символов."
                }
            }
        }
        return nil
    }

    /// Почему соединение небезопасно; nil, если всё в порядке.
    var riskLabel: String? {
        if canonicalSecurity == "none" { return "без шифрования" }
        if canonicalSecurity == "tls" && allowInsecure { return "сертификат не проверяется" }
        return nil
    }

    var isUnsupportedTransport: Bool {
        return unsupportedReason != nil
    }

    var isDummyInfoEntry: Bool {
        let h = VlessProfile.cleanHost(address).lowercased()
        return port <= 1 && (h == "0.0.0.0" || (!h.contains(".") && !h.contains(":")))
    }

    func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSONString(_ json: String) -> VlessProfile? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(VlessProfile.self, from: data)
    }

    static func normalizeNetwork(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lowered {
        case "", "tcp", "raw":
            return "tcp"
        case "ws", "websocket":
            return "ws"
        case "grpc", "gun":
            return "grpc"
        case "http", "h2":
            return "http"
        default:
            return lowered
        }
    }

    static func normalizeSecurity(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch lowered {
        case "", "none":
            return "none"
        case "tls":
            return "tls"
        case "reality":
            return "reality"
        default:
            return lowered
        }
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

    static func isValidUUID(_ raw: String) -> Bool {
        return UUID(uuidString: canonicalUUID(raw)) != nil
    }

    static func isValidRealityPublicKey(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        var b64 = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64.append("=") }
        guard let data = Data(base64Encoded: b64) else { return false }
        return data.count == 32
    }

    static func parseBool(_ raw: String?) -> Bool {
        guard let val = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !val.isEmpty else { return false }
        return val == "1" || val == "true" || val == "yes" || val == "on"
    }
}

// В extension, чтобы сохранился memberwise-инициализатор.
extension VlessProfile {
    /// Старые записи могли не содержать новых полей: для них берутся значения по умолчанию.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        uuid = try c.decode(String.self, forKey: .uuid)
        address = try c.decode(String.self, forKey: .address)
        port = try c.decode(Int.self, forKey: .port)
        encryption = try c.decode(String.self, forKey: .encryption)
        network = try c.decode(String.self, forKey: .network)
        flow = try c.decodeIfPresent(String.self, forKey: .flow)
        security = try c.decode(String.self, forKey: .security)
        sni = try c.decodeIfPresent(String.self, forKey: .sni)
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint)
        publicKey = try c.decodeIfPresent(String.self, forKey: .publicKey)
        shortId = try c.decodeIfPresent(String.self, forKey: .shortId)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        allowInsecure = try c.decodeIfPresent(Bool.self, forKey: .allowInsecure) ?? false
        hostHeader = try c.decodeIfPresent(String.self, forKey: .hostHeader)
        hosts = try c.decodeIfPresent([String].self, forKey: .hosts)
        grpcAuthority = try c.decodeIfPresent(String.self, forKey: .grpcAuthority)
        grpcMultiMode = try c.decodeIfPresent(Bool.self, forKey: .grpcMultiMode) ?? false
        alpn = try c.decodeIfPresent(String.self, forKey: .alpn)
        spx = try c.decodeIfPresent(String.self, forKey: .spx)
        headerType = try c.decodeIfPresent(String.self, forKey: .headerType)
        source = try c.decodeIfPresent(String.self, forKey: .source)
    }
}

enum VlessParser {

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

        if let atIdx = basePart.firstIndex(of: "@") {
            let afterAt = basePart[basePart.index(after: atIdx)...]
            let authorityEnd = afterAt.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? afterAt.endIndex
            let authority = String(afterAt[..<authorityEnd])
            let portSlice: String? = {
                if authority.hasPrefix("[") {
                    guard let closeBracket = authority.firstIndex(of: "]") else { return nil }
                    let rest = authority[authority.index(after: closeBracket)...]
                    return rest.hasPrefix(":") ? String(rest.dropFirst()) : nil
                } else if let colon = authority.lastIndex(of: ":") {
                    return String(authority[authority.index(after: colon)...])
                }
                return nil
            }()
            if let explicitPort = portSlice, !explicitPort.isEmpty {
                guard let p = Int(explicitPort), (1...65535).contains(p) else { return nil }
            }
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
        guard VlessProfile.isValidUUID(uuidRaw), !host.isEmpty, (1...65535).contains(port) else { return nil }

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

        let network = VlessProfile.normalizeNetwork(param("type", "network") ?? "tcp")
        let security = VlessProfile.normalizeSecurity(param("security") ?? "none")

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
        if let rawHost = profile.hostHeader, rawHost.contains(",") {
            let list = rawHost
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !list.isEmpty { profile.hosts = list }
        }
        if network == "grpc" {
            profile.grpcAuthority = param("authority")
            if let mode = param("mode")?.lowercased(), mode == "multi" {
                profile.grpcMultiMode = true
            }
        }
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
        let net = canonicalNetwork
        let sec = canonicalSecurity

        var components = URLComponents()
        components.scheme = "vless"
        components.user = normalizedUUID
        components.port = port

        var items: [(String, String)] = [("type", net), ("security", sec)]
        if !encryption.isEmpty && encryption != "none" { items.append(("encryption", encryption)) }
        if let flow = flow, !flow.isEmpty { items.append(("flow", flow)) }
        if let sni = sni, !sni.isEmpty { items.append(("sni", sni)) }
        if let fp = fingerprint, !fp.isEmpty { items.append(("fp", fp)) }
        if let alpn = alpn, !alpn.isEmpty { items.append(("alpn", alpn)) }
        let allHosts = resolvedHosts
        if !allHosts.isEmpty {
            items.append(("host", allHosts.joined(separator: ",")))
        }
        if net == "grpc" {
            if let authority = grpcAuthority, !authority.isEmpty {
                items.append(("authority", authority))
            }
            if grpcMultiMode {
                items.append(("mode", "multi"))
            }
        }
        if let headerType = headerType, !headerType.isEmpty { items.append(("headerType", headerType)) }
        if sec == "reality" {
            if let pbk = publicKey, !pbk.isEmpty { items.append(("pbk", pbk)) }
            if let sid = shortId, !sid.isEmpty { items.append(("sid", sid)) }
            if let spx = spx, !spx.isEmpty { items.append(("spx", spx)) }
        }
        if let path = path, !path.isEmpty {
            let key = net == "grpc" ? "serviceName" : "path"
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

    private static func parseClashYAML(_ text: String) -> [VlessProfile] {
        #if canImport(VlessCore)
        let json = VlesscoreYamlToJson(text)
        guard !json.isEmpty else { return [] }
        return parseJSONSubscription(json)
        #else
        return []
        #endif
    }

    private static func parseExplicitPort(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return 443
        }
        guard let p = Int(raw), (1...65535).contains(p) else {
            return nil
        }
        return p
    }

    private static func profile(from values: [String: String],
                                explicitHosts: [String]? = nil) -> VlessProfile? {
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
        let rawPortVal = values["port"] ?? values["server_port"]
        guard !address.isEmpty,
              VlessProfile.isValidUUID(uuid),
              let port = parseExplicitPort(rawPortVal) else { return nil }

        let rawNetwork = (first(["network", "transport.type"]) ?? "tcp").lowercased()
        var headerType = first(["headerType", "tcpSettings.header.type"])
        var network: String
        if rawNetwork == "http",
           (values["http-opts.path"] != nil || values["http-opts.path.0"] != nil || values["http-opts.method"] != nil) {
            network = "tcp"
            headerType = "http"
        } else {
            network = VlessProfile.normalizeNetwork(rawNetwork)
        }

        let publicKey = first(["reality-opts.public-key", "reality-opts.public_key",
                               "tls.reality.public-key", "tls.reality.public_key",
                               "realitySettings.publicKey", "realitySettings.public_key", "pbk"])
        let tlsEnabled = ["tls", "tls.enabled", "tlsSettings.enabled"].contains {
            VlessProfile.parseBool(values[$0])
        }
        let declaredSecurity = first(["security", "streamSettings.security"])
        let security: String
        if let declaredSecurity = declaredSecurity {
            security = VlessProfile.normalizeSecurity(declaredSecurity)
        } else if publicKey != nil {
            security = "reality"
        } else if tlsEnabled {
            security = "tls"
        } else {
            security = "none"
        }

        let sni = first(["servername", "server-name", "sni", "tls.server-name", "tls.server_name",
                         "tls.servername", "tlsSettings.serverName", "realitySettings.serverName"])
        let fingerprint = first(["client-fingerprint", "fingerprint", "tls.fingerprint", "tls.utls.fingerprint",
                                 "realitySettings.fingerprint", "tlsSettings.fingerprint", "fp"])
        let shortId = first(["reality-opts.short-id", "reality-opts.short_id",
                             "tls.reality.short-id", "tls.reality.short_id",
                             "realitySettings.shortId", "realitySettings.short_id", "sid"])
        let path = first(["ws-opts.path", "ws.path", "transport.path",
                          "h2-opts.path", "http-opts.path.0", "http-opts.path",
                          "tcpSettings.header.request.path.0", "tcpSettings.header.request.path",
                          "grpc-opts.grpc-service-name", "grpc.service_name",
                          "grpcSettings.serviceName", "path", "serviceName"])
        let hostHeader = first(["ws-opts.headers.Host", "ws-opts.headers.host",
                                "h2-opts.host", "h2-opts.host.0",
                                "http-opts.headers.Host", "http-opts.headers.host",
                                "http-opts.headers.Host.0", "http-opts.headers.host.0",
                                "tcpSettings.header.request.headers.Host", "tcpSettings.header.request.headers.host",
                                "tcpSettings.header.request.headers.Host.0", "tcpSettings.header.request.headers.host.0",
                                "transport.headers.Host", "transport.headers.host",
                                "wsSettings.headers.Host", "wsSettings.headers.host", "host"])
        let resolvedHostList: [String]? = {
            if let explicitHosts = explicitHosts, !explicitHosts.isEmpty {
                return explicitHosts
            }
            if let hostHeader = hostHeader, hostHeader.contains(",") {
                let parts = hostHeader
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                return parts.isEmpty ? nil : parts
            }
            return nil
        }()
        let grpcAuthority = first(["grpc-opts.grpc-authority", "grpc-opts.authority",
                                   "grpc.authority", "grpcSettings.authority",
                                   "grpcSettings.host", "authority"])
        let grpcMulti = VlessProfile.parseBool(first(["grpcSettings.multiMode", "grpc-opts.grpc-mode-multi", "grpc.multi_mode"]))
            || (first(["grpc-opts.mode", "mode"])?.lowercased() == "multi")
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
                            hosts: resolvedHostList,
                            grpcAuthority: (network == "grpc") ? grpcAuthority : nil,
                            grpcMultiMode: (network == "grpc") ? grpcMulti : false,
                            alpn: alpn,
                            spx: spx,
                            headerType: headerType)
    }

    private static func parseJSONSubscription(_ text: String) -> [VlessProfile] {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.allowFragments]) else { return [] }
        let candidates = extractJSONProfiles(from: root, fallbackName: nil)
        var profiles: [VlessProfile] = []
        var seen: Set<String> = []
        for candidate in candidates {
            let key = candidate.dedupKey
            if seen.insert(key).inserted {
                profiles.append(candidate)
            }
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
        flattenJSON(object, prefix: "", depth: 0, into: &values)
        if let type = object["type"] as? String { values["type"] = type }
        if let protocolName = object["protocol"] as? String { values["protocol"] = protocolName }
        if values["name"] == nil, let tag = object["tag"] as? String { values["name"] = tag }
        if object["port"] != nil && values["port"] == nil {
            return nil
        }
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
        if let rawPort = node["port"] {
            guard let portStr = jsonScalar(rawPort), parseExplicitPort(portStr) != nil else {
                return nil
            }
            values["port"] = portStr
        }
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

        if let authority = (grpc["authority"] as? String) ?? (grpc["host"] as? String), !authority.isEmpty {
            values["grpcSettings.authority"] = authority
        }
        if let multiVal = grpc["multiMode"], let multiStr = jsonScalar(multiVal) {
            values["grpcSettings.multiMode"] = multiStr
        }

        var tcpPath: String?
        var explicitHosts: [String]? = nil
        if let tcpHeader = tcp["header"] as? [String: Any] {
            if let hType = tcpHeader["type"] as? String {
                values["headerType"] = hType
            }
            if let req = tcpHeader["request"] as? [String: Any] {
                if let pList = req["path"] as? [Any] {
                    tcpPath = pList.compactMap { jsonScalar($0) }.first
                } else if let pStr = req["path"] as? String {
                    tcpPath = pStr
                }
                if let reqHeaders = req["headers"] as? [String: Any] {
                    let rawHost = reqHeaders["Host"] ?? reqHeaders["host"]
                    if let hList = rawHost as? [Any] {
                        let parsed = hList
                            .compactMap { jsonScalar($0)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        if !parsed.isEmpty { explicitHosts = parsed }
                    } else if let hStr = rawHost as? String, !hStr.isEmpty {
                        explicitHosts = [hStr]
                    }
                }
            }
        }
        values["path"] = (ws["path"] as? String) ?? (grpc["serviceName"] as? String) ?? (http["path"] as? String) ?? tcpPath
        if let wsHeaders = ws["headers"] as? [String: Any],
           let wsHost = (wsHeaders["Host"] as? String) ?? (wsHeaders["host"] as? String) {
            values["host"] = wsHost
        } else if let httpHosts = http["host"] as? [Any] {
            let parsed = httpHosts
                .compactMap { jsonScalar($0)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !parsed.isEmpty {
                explicitHosts = parsed
                values["host"] = parsed.joined(separator: ",")
            }
        } else if let explicitHosts = explicitHosts, !explicitHosts.isEmpty {
            values["host"] = explicitHosts.joined(separator: ",")
        }
        return profile(from: values, explicitHosts: explicitHosts)
    }

    private static func flattenJSON(_ object: [String: Any],
                                    prefix: String,
                                    depth: Int,
                                    into values: inout [String: String]) {
        guard depth < 16, values.count < 4096 else { return }
        for (key, item) in object {
            guard values.count < 4096 else { return }
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let nested = item as? [String: Any] {
                flattenJSON(nested, prefix: path, depth: depth + 1, into: &values)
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
