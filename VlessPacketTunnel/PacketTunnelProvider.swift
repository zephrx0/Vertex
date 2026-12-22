import NetworkExtension
import VlessCore   // фреймворк из scripts/build-core.sh (gomobile bind)

/// Ключи счётчиков трафика в App Group (читает MainViewController).
let tunBytesInKey = "tun.bytes.in"
let tunBytesOutKey = "tun.bytes.out"

class PacketTunnelProvider: NEPacketTunnelProvider {

    private final class StartCompletion {
        private let lock = NSLock()
        private var callback: ((Error?) -> Void)?
        init(_ callback: @escaping (Error?) -> Void) { self.callback = callback }
        func call(_ error: Error?) {
            lock.lock()
            let current = callback
            callback = nil
            lock.unlock()
            current?(error)
        }
    }

    private var xrayStarted = false
    private var tunStarted = false
    private var isStopping = false
    private var packetSink: FlowPacketSink?

    private var bytesIn: Int64 = 0
    private var bytesOut: Int64 = 0
    private var lastWrittenIn: Int64 = -1
    private var lastWrittenOut: Int64 = -1
    private let statsLock = NSLock()
    private var statsTimer: DispatchSourceTimer?
    private var memoryPressureSource: DispatchSourceProtocol?

    /// Запуск и остановка ядра идут строго по очереди через эту очередь.
    private let lifecycleQueue = DispatchQueue(label: "vless.tunnel.lifecycle")
    /// Читаются и меняются только на lifecycleQueue.
    private var pendingStart: StartCompletion?
    private var startGeneration = 0

    /// Вызывает completionHandler старта не больше одного раза. Только на lifecycleQueue.
    private func finishStart(_ error: Error?) {
        guard let completion = pendingStart else { return }
        pendingStart = nil
        completion.call(error)
    }

    // MARK: - Старт туннеля

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        if #available(iOS 15.0, *) {
            VlesscoreSetMemoryBudget(36)
        } else {
            VlesscoreSetMemoryBudget(14)
        }
        let startCompletion = StartCompletion(completionHandler)
        let cancelled = NSError(domain: "Vless", code: 4,
                                userInfo: [NSLocalizedDescriptionKey: "Запуск VPN отменён"])
        let generation: Int = lifecycleQueue.sync {
            finishStart(cancelled)
            isStopping = false
            xrayStarted = false
            tunStarted = false
            packetSink = nil
            pendingStart = startCompletion
            startGeneration += 1
            return startGeneration
        }
        UserDefaults(suiteName: ServerStore.groupName)?.removeObject(forKey: "tun.last.issue")
        ServerStore.shared.setTunnelPhase("provider-started")
        let resolvedProfile: VlessProfile? = {
            if let json = (options?["selectedProfileJSON"] as? NSString) as String?,
               !json.isEmpty,
               let p = VlessProfile.fromJSONString(json) {
                return p
            }
            if let proto = self.protocolConfiguration as? NETunnelProviderProtocol,
               let json = proto.providerConfiguration?["selectedProfileJSON"] as? String,
               !json.isEmpty,
               let p = VlessProfile.fromJSONString(json) {
                return p
            }
            return ServerStore.shared.selected
        }()
        guard let profile = resolvedProfile else {
            recordTunnelIssue("No selected VLESS profile", phase: "profile-missing")
            let error = NSError(domain: "Vless", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Профиль не выбран, добавьте сервер в приложении"])
            lifecycleQueue.sync { finishStart(error) }
            return
        }

        resetTraffic()
        writeStats(force: true)

        ServerStore.shared.setTunnelPhase("network-settings")
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.2"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fd00:198:18::2"],
                                  networkPrefixLengths: [NSNumber(value: 64)])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6
        let dnsSettings = NEDNSSettings(servers: ["1.1.1.1", "8.8.8.8"])
        dnsSettings.matchDomains = [""]
        settings.dnsSettings = dnsSettings
        // lwIP внутри go-tun2socks работает с MTU 1500 (TCP MSS 1460).
        settings.mtu = NSNumber(value: 1500)

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let strongSelf = self else { startCompletion.call(cancelled); return }
            strongSelf.lifecycleQueue.async {
                // Пока применялись настройки, туннель могли остановить.
                guard !strongSelf.isStopping,
                      generation == strongSelf.startGeneration else {
                    startCompletion.call(cancelled)
                    return
                }

                if let error = error {
                    strongSelf.recordTunnelIssue(error.localizedDescription, phase: "settings-failed")
                    strongSelf.finishStart(error)
                    return
                }

                ServerStore.shared.setTunnelPhase("xray-start")
                do {
                    let cfg = try PacketTunnelProvider.xrayConfig(for: profile)
                    var startError: NSError?
                    VlesscoreXrayStart(cfg, &startError)
                    if let startError = startError { throw startError }
                    strongSelf.xrayStarted = true
                } catch {
                    strongSelf.recordTunnelIssue(error.localizedDescription, phase: "xray-failed")
                    strongSelf.finishStart(error)
                    return
                }

                ServerStore.shared.setTunnelPhase("tun-stack-start")
                do {
                    weak var weakProvider = strongSelf
                    let sink = FlowPacketSink(onBytes: { count in
                        weakProvider?.addIncomingBytes(count)
                    }, flow: strongSelf.packetFlow)
                    strongSelf.packetSink = sink
                    var startError: NSError?
                    VlesscoreTunStart(sink, 30, &startError)
                    if let startError = startError { throw startError }
                    strongSelf.tunStarted = true
                } catch {
                    strongSelf.packetSink?.close()
                    strongSelf.packetSink = nil
                    if strongSelf.xrayStarted {
                        var stopError: NSError?
                        VlesscoreXrayStop(&stopError)
                        strongSelf.xrayStarted = false
                    }
                    strongSelf.recordTunnelIssue(error.localizedDescription, phase: "tun-stack-failed")
                    strongSelf.finishStart(error)
                    return
                }

                strongSelf.startPump()
                strongSelf.startStats()
                strongSelf.startMemoryPressureMonitor()
                ServerStore.shared.setTunnelPhase("running")
                strongSelf.finishStart(nil)
            }
        }
    }

    private func startPump() {
        lifecycleQueue.async { [weak self] in self?.readNextPacketBatch() }
    }

    private func readNextPacketBatch() {
        guard !isStopping else { return }
        packetFlow.readPackets { [weak self] packets, _ in
            guard let strongSelf = self else { return }
            strongSelf.lifecycleQueue.async {
                guard !strongSelf.isStopping else { return }
                if strongSelf.tunStarted && !packets.isEmpty {
                    autoreleasepool {
                        var total = 0
                        for packet in packets where !packet.isEmpty {
                            total += packet.count
                            VlesscoreTunInput(packet)
                        }
                        if total > 0 {
                            strongSelf.addOutgoingBytes(Int64(total))
                        }
                    }
                }
                strongSelf.readNextPacketBatch()
            }
        }
    }

    // MARK: - Остановка

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        lifecycleQueue.async {
            self.isStopping = true
            self.finishStart(NSError(domain: "Vless", code: 4,
                                userInfo: [NSLocalizedDescriptionKey: "Запуск VPN отменён"]))
            self.packetSink?.close()
            self.packetSink = nil
            self.statsTimer?.cancel()
            self.statsTimer = nil
            self.memoryPressureSource?.cancel()
            self.memoryPressureSource = nil

            if self.tunStarted {
                var stopError: NSError?
                VlesscoreTunStop(&stopError)
            }
            self.tunStarted = false
            if self.xrayStarted {
                var stopError: NSError?
                VlesscoreXrayStop(&stopError)
            }
            self.xrayStarted = false
            VlesscoreTrimMemory()

            self.writeStats(force: true)
            if reason == .userInitiated {
                UserDefaults(suiteName: ServerStore.groupName)?.removeObject(forKey: "tun.last.issue")
                ServerStore.shared.setTunnelPhase("idle")
            } else {
                self.recordTunnelIssue("VPN остановлен системой (код \(reason.rawValue))",
                                  phase: "provider-stopped-\(reason.rawValue)")
            }
            completionHandler()
        }
    }

    private func recordTunnelIssue(_ message: String, phase: String = "failed") {
        ServerStore.shared.recordTunnelIssue(message, phase: phase)
    }

    // MARK: - Трафик

    func addIncomingBytes(_ count: Int64) {
        statsLock.lock()
        bytesIn += count
        statsLock.unlock()
    }

    func addOutgoingBytes(_ count: Int64) {
        statsLock.lock()
        bytesOut += count
        statsLock.unlock()
    }

    private func resetTraffic() {
        statsLock.lock()
        bytesIn = 0
        bytesOut = 0
        lastWrittenIn = -1
        lastWrittenOut = -1
        statsLock.unlock()
    }

    private func startStats() {
        statsTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1.5, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in self?.writeStats(force: false) }
        timer.resume()
        statsTimer = timer
    }

    private func writeStats(force: Bool = false) {
        statsLock.lock()
        let incoming = bytesIn
        let outgoing = bytesOut
        let changed = force || incoming != lastWrittenIn || outgoing != lastWrittenOut
        if changed {
            lastWrittenIn = incoming
            lastWrittenOut = outgoing
        }
        statsLock.unlock()

        guard changed, let defaults = UserDefaults(suiteName: ServerStore.groupName) else { return }
        defaults.set(NSNumber(value: incoming), forKey: tunBytesInKey)
        defaults.set(NSNumber(value: outgoing), forKey: tunBytesOutKey)
    }

    private func startMemoryPressureMonitor() {
        memoryPressureSource?.cancel()
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility))
        source.setEventHandler {
            VlesscoreTrimMemory()
        }
        source.resume()
        memoryPressureSource = source
    }

    // MARK: - IPC с приложением (прямой TCP-пинг из процесса расширения без заворота в utun)

    #if compiler(>=5.5)
    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: (@Sendable (Data?) -> Void)?) {
        processAppMessage(messageData, completionHandler: completionHandler)
    }
    #else
    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: ((Data?) -> Void)?) {
        processAppMessage(messageData, completionHandler: completionHandler)
    }
    #endif

    private func processAppMessage(_ messageData: Data,
                                   completionHandler: ((Data?) -> Void)?) {
        let request = String(data: messageData, encoding: .utf8) ?? ""
        if request.hasPrefix("ping:") {
            let rest = String(request.dropFirst("ping:".count))
            if let colon = rest.firstIndex(of: ":"),
               let port = Int(rest[..<colon]) {
                let host = String(rest[rest.index(after: colon)...])
                DispatchQueue.global(qos: .utility).async {
                    let ms = VlesscoreMeasureDial(host, port, 4000)
                    let reply = ms >= 0 ? "ok:\(ms)" : "err"
                    completionHandler?(reply.data(using: .utf8))
                }
                return
            }
        }

        lifecycleQueue.async {
            var info = "stopped"
            if self.tunStarted { info = "running" }
            else if self.xrayStarted { info = "xray only" }
            completionHandler?("state=\(info)".data(using: .utf8))
        }
    }

    // MARK: - JSON-конфиг Xray под VLESS-профиль

    private static func isIPAddress(_ host: String) -> Bool {
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        return host.withCString { cstr in
            inet_pton(AF_INET, cstr, &ipv4) == 1 || inet_pton(AF_INET6, cstr, &ipv6) == 1
        }
    }

    static func xrayConfig(for p: VlessProfile) throws -> String {
        if let reason = p.unsupportedReason {
            throw NSError(domain: "Vless", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: reason])
        }
        let cleanAddress = VlessProfile.cleanHost(p.address)
        let effectiveSNI: String = {
            if let sni = p.sni?.trimmingCharacters(in: .whitespacesAndNewlines), !sni.isEmpty {
                return sni
            }
            return isIPAddress(cleanAddress) ? "" : cleanAddress
        }()

        let netType = p.canonicalNetwork
        let secType = p.canonicalSecurity
        var stream: [String: Any] = ["network": netType, "security": secType]
        let hostList = p.resolvedHosts

        if netType == "ws" {
            let wsHost = hostList.first ?? p.sni ?? cleanAddress
            var headers: [String: String] = [:]
            if !wsHost.isEmpty {
                headers["Host"] = wsHost
            }
            stream["wsSettings"] = [
                "path": (p.path?.isEmpty == false) ? p.path! : "/",
                "headers": headers
            ] as [String: Any]
        } else if netType == "grpc" {
            var grpcSettings: [String: Any] = [
                "serviceName": p.path ?? "",
                "multiMode": p.grpcMultiMode
            ]
            if let authority = p.grpcAuthority?.trimmingCharacters(in: .whitespacesAndNewlines),
               !authority.isEmpty {
                grpcSettings["authority"] = authority
            }
            stream["grpcSettings"] = grpcSettings
        } else if netType == "http" {
            var httpSettings: [String: Any] = ["path": (p.path?.isEmpty == false) ? p.path! : "/"]
            if !hostList.isEmpty {
                httpSettings["host"] = hostList
            } else if !effectiveSNI.isEmpty {
                httpSettings["host"] = [effectiveSNI]
            }
            stream["httpSettings"] = httpSettings
        } else if netType == "tcp", p.headerType?.lowercased() == "http" {
            let reqPath = (p.path?.isEmpty == false) ? p.path! : "/"
            var reqHeaders: [String: [String]] = [:]
            if !hostList.isEmpty {
                reqHeaders["Host"] = hostList
            } else if !effectiveSNI.isEmpty {
                reqHeaders["Host"] = [effectiveSNI]
            }
            stream["tcpSettings"] = [
                "header": [
                    "type": "http",
                    "request": [
                        "path": [reqPath],
                        "headers": reqHeaders
                    ]
                ]
            ] as [String: Any]
        }

        if secType == "reality" {
            var reality: [String: Any] = [
                "serverName": effectiveSNI,
                "fingerprint": (p.fingerprint?.isEmpty == false) ? p.fingerprint! : "chrome",
                "publicKey": p.publicKey ?? "",
                "shortId": p.shortId ?? ""
            ]
            if let spx = p.spx, !spx.isEmpty {
                reality["spiderX"] = spx
            }
            stream["realitySettings"] = reality
        } else if secType == "tls" {
            var tlsSettings: [String: Any] = [
                "allowInsecure": p.allowInsecure
            ]
            if !effectiveSNI.isEmpty {
                tlsSettings["serverName"] = effectiveSNI
            }
            if let fp = p.fingerprint, !fp.isEmpty {
                tlsSettings["fingerprint"] = fp
            }
            if let alpn = p.alpn, !alpn.isEmpty {
                let list = alpn
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !list.isEmpty {
                    tlsSettings["alpn"] = list
                }
            }
            stream["tlsSettings"] = tlsSettings
        }

        let flow = (p.flow ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let config: [String: Any] = [
            "log": ["loglevel": "warning"],
            "policy": ["levels": ["0": [
                "handshake": 10,
                "connIdle": 90,
                "uplinkOnly": 1,
                "downlinkOnly": 1,
                "bufferSize": 4
            ]]],
            "outbounds": [[
                "tag": "vless-out", "protocol": "vless",
                "settings": ["vnext": [[
                    "address": cleanAddress, "port": p.port,
                    "users": [[
                        "id": p.normalizedUUID,
                        "encryption": p.encryption.isEmpty ? "none" : p.encryption,
                        "flow": flow
                    ]]
                ]]],
                "streamSettings": stream
            ]]
        ]
        let data = try JSONSerialization.data(withJSONObject: config)
        guard let json = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "Vless", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Не удалось собрать конфиг Xray"])
        }
        return json
    }
}

final class FlowPacketSink: NSObject, VlesscorePacketSinkProtocol {

    private let flow: NEPacketTunnelFlow
    private let cond = NSCondition()
    private let flushQueue = DispatchQueue(label: "vless.sink.flush", qos: .userInteractive)
    private let onBytesHandler: (Int64) -> Void

    private var pendingPackets: [Data] = []
    private var pendingProtocols: [NSNumber] = []
    private var pendingBytes = 0
    private var flushScheduled = false
    private var closed = false

    private let batchSize = 64
    private let maxQueuedPackets = 512
    private let maxQueuedBytes = 768 * 1024
    private let backpressureWaitSec: TimeInterval = 0.03
    private let maxWriteAttempts = 4

    init(onBytes: @escaping (Int64) -> Void, flow: NEPacketTunnelFlow) {
        self.onBytesHandler = onBytes
        self.flow = flow
        super.init()
    }

    func close() {
        cond.lock()
        closed = true
        pendingPackets.removeAll(keepingCapacity: false)
        pendingProtocols.removeAll(keepingCapacity: false)
        pendingBytes = 0
        cond.broadcast()
        cond.unlock()
    }

    func writePacket(_ pkt: Data?) throws {
        guard let data = pkt, !data.isEmpty else { return }
        let packet: Data = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return Data() }
            return Data(bytes: base, count: rawBuf.count)
        }
        guard !packet.isEmpty else { return }
        if packet.count > maxQueuedBytes {
            throw NSError(domain: "VlessSink", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "IP packet exceeds maximum queue budget"])
        }
        let version = packet[0] >> 4
        let protoValue: Int32
        if version == 4 {
            guard packet.count >= 20, (packet[0] & 0x0F) >= 5,
                  packet.count >= Int(packet[0] & 0x0F) * 4 else { return }
            protoValue = AF_INET
        } else if version == 6 {
            guard packet.count >= 40 else { return }
            protoValue = AF_INET6
        } else {
            return
        }
        let proto = NSNumber(value: protoValue)

        var shouldSchedule = false
        let deadline = Date(timeIntervalSinceNow: backpressureWaitSec)

        cond.lock()
        while !closed && (pendingPackets.count >= maxQueuedPackets || (pendingBytes + packet.count) > maxQueuedBytes) {
            if !cond.wait(until: deadline) {
                break
            }
        }
        if closed {
            cond.unlock()
            throw NSError(domain: "VlessSink", code: 11,
                          userInfo: [NSLocalizedDescriptionKey: "Packet sink is closed"])
        }
        if pendingPackets.count >= maxQueuedPackets || (pendingBytes + packet.count) > maxQueuedBytes {
            cond.unlock()
            throw NSError(domain: "VlessSink", code: 12,
                          userInfo: [NSLocalizedDescriptionKey: "Packet sink queue saturated"])
        }

        pendingPackets.append(packet)
        pendingProtocols.append(proto)
        pendingBytes += packet.count
        if !flushScheduled {
            flushScheduled = true
            shouldSchedule = true
        }
        cond.unlock()

        if shouldSchedule {
            flushQueue.async { [weak self] in
                self?.drainLoop()
            }
        }
    }

    private func drainLoop() {
        while true {
            cond.lock()
            if closed || pendingPackets.isEmpty {
                flushScheduled = false
                cond.broadcast()
                cond.unlock()
                return
            }
            // Пачка остаётся в очереди, пока не записана или не отброшена.
            let take = min(batchSize, pendingPackets.count)
            let batchPkts = Array(pendingPackets[0..<take])
            let batchProtos = Array(pendingProtocols[0..<take])
            cond.unlock()

            let written = writeWithRetry(batchPkts, batchProtos)
            let batchBytes = batchPkts.reduce(0) { $0 + $1.count }

            cond.lock()
            if closed {
                cond.unlock()
                return
            }
            pendingPackets.removeFirst(take)
            pendingProtocols.removeFirst(take)
            pendingBytes = max(0, pendingBytes - batchBytes)
            cond.broadcast()
            cond.unlock()

            if written {
                onBytesHandler(Int64(batchBytes))
            } else {
                NSLog("VlessSink: dropped %d packets after %d attempts", take, maxWriteAttempts)
            }
        }
    }

    /// Повторяет запись с паузами 2, 4 и 8 мс.
    private func writeWithRetry(_ packets: [Data], _ protocols: [NSNumber]) -> Bool {
        var delay: TimeInterval = 0.002
        for attempt in 1...maxWriteAttempts {
            let written: Bool = autoreleasepool {
                flow.writePackets(packets, withProtocols: protocols)
            }
            if written { return true }
            if attempt == maxWriteAttempts { break }

            cond.lock()
            let isClosed = closed
            cond.unlock()
            if isClosed { break }
            Thread.sleep(forTimeInterval: delay)
            delay *= 2
        }
        return false
    }
}
