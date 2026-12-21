import NetworkExtension
import VlessCore   // фреймворк из scripts/build-core.sh (gomobile bind)

/// Ключи счётчиков трафика в App Group (читает MainViewController).
let tunBytesInKey = "tun.bytes.in"
let tunBytesOutKey = "tun.bytes.out"

class PacketTunnelProvider: NEPacketTunnelProvider {

    private var xrayStarted = false
    private var tunStarted = false
    private var isStopping = false
    private var packetSink: FlowPacketSink?

    private var bytesIn: Int64 = 0
    private var bytesOut: Int64 = 0
    // A lock avoids creating one queued closure per packet under Safari load.
    private let statsLock = NSLock()
    private var statsTimer: DispatchSourceTimer?
    private var memoryPressureSource: DispatchSourceProtocol?

    // MARK: - Старт туннеля

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        isStopping = false
        xrayStarted = false
        tunStarted = false
        UserDefaults(suiteName: ServerStore.groupName)?.removeObject(forKey: "tun.last.issue")
        ServerStore.shared.setTunnelPhase("provider-started")
        guard let profile = ServerStore.shared.selected else {
            recordTunnelIssue("No selected VLESS profile", phase: "profile-missing")
            completionHandler(NSError(domain: "Vless", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: "Профиль не выбран, добавьте сервер в приложении"]))
            return
        }

        resetTraffic()
        writeStats()

        // This is a local packet-flow proxy, not a remote IP tunnel. Network
        // Extension requires an IP literal here; profile.address may be DNS.
        ServerStore.shared.setTunnelPhase("network-settings")
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.2"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        let ipv6 = NEIPv6Settings(addresses: ["fd00:198:18::2"],
                                  networkPrefixLengths: [NSNumber(value: 64)])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6
        // DNS внутри туннеля: запросы уйдут через lwIP -> SOCKS5 -> Xray.
        let dnsSettings = NEDNSSettings(servers: ["1.1.1.1", "8.8.8.8"])
        dnsSettings.matchDomains = [""]
        settings.dnsSettings = dnsSettings
        // ВАЖНО: lwIP в go-tun2socks работает с MTU 1500 (TCP MSS 1460).
        // При MTU 1280 на utun крупные входящие пакеты (TLS сертификаты, видео) молча дропались.
        settings.mtu = NSNumber(value: 1500)

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let strongSelf = self else { return }
            if let error = error {
                strongSelf.recordTunnelIssue(error.localizedDescription, phase: "settings-failed")
                completionHandler(error)
                return
            }

            // 1. Ядро Xray: локальный SOCKS5 на 127.0.0.1:10808 с VLESS-outbound.
            ServerStore.shared.setTunnelPhase("xray-start")
            do {
                let cfg = try PacketTunnelProvider.xrayConfig(for: profile)
                var startError: NSError?
                VlesscoreXrayStart(cfg, &startError)
                if let startError = startError { throw startError }
                strongSelf.xrayStarted = true
            } catch {
                strongSelf.recordTunnelIssue(error.localizedDescription, phase: "xray-failed")
                completionHandler(error); return
            }

            // 2. TCP/IP-стек (lwIP) без файлового дескриптора TUN:
            //    исходящие пакеты уходят в packetFlow через FlowPacketSink,
            //    входящие подаются из readPackets в TunInput.
            ServerStore.shared.setTunnelPhase("tun-stack-start")
            do {
                weak var weakProvider = strongSelf
                let sink = FlowPacketSink(onBytes: { count in
                    weakProvider?.addOutgoingBytes(count)
                }, flow: strongSelf.packetFlow)
                strongSelf.packetSink = sink
                var startError: NSError?
                VlesscoreTunStart(sink, "127.0.0.1:10808", 1500, 30, &startError)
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
                completionHandler(error); return
            }

            strongSelf.startPump()
            strongSelf.startStats()
            strongSelf.startMemoryPressureMonitor()
            ServerStore.shared.setTunnelPhase("running")
            completionHandler(nil)
        }
    }

    /// Непрерывное чтение пакетов из TUN и подача их в стек.
    /// autoreleasepool критичен на iPhone 5s (1 ГБ ОЗУ), чтобы временные NSData не копились при бурстах.
    private func startPump() {
        guard !isStopping else { return }
        packetFlow.readPackets { [weak self] packets, _ in
            guard let strongSelf = self, !strongSelf.isStopping else { return }
            if strongSelf.tunStarted && !packets.isEmpty {
                autoreleasepool {
                    var total = 0
                    for packet in packets {
                        total += packet.count
                        VlesscoreTunInput(packet)
                    }
                    strongSelf.addIncomingBytes(Int64(total))
                }
            }
            strongSelf.startPump()
        }
    }

    // MARK: - Остановка

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        isStopping = true
        packetSink?.close()
        packetSink = nil
        statsTimer?.cancel()
        statsTimer = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil

        if tunStarted {
            var stopError: NSError?
            VlesscoreTunStop(&stopError)
        }
        tunStarted = false
        if xrayStarted {
            var stopError: NSError?
            VlesscoreXrayStop(&stopError)
        }
        xrayStarted = false
        VlesscoreTrimMemory()

        writeStats()
        if reason == .userInitiated {
            UserDefaults(suiteName: ServerStore.groupName)?.removeObject(forKey: "tun.last.issue")
            ServerStore.shared.setTunnelPhase("idle")
        } else {
            recordTunnelIssue("VPN остановлен системой (код \(reason.rawValue))",
                              phase: "provider-stopped-\(reason.rawValue)")
        }
        completionHandler()
    }

    private func recordTunnelIssue(_ message: String, phase: String = "failed") {
        ServerStore.shared.recordTunnelIssue(message, phase: phase)
    }

    // MARK: - Трафик (64-битные счётчики без переполнения на 2 ГБ)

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
        statsLock.unlock()
    }

    private func startStats() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1.5, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in self?.writeStats() }
        timer.resume()
        statsTimer = timer
    }

    private func writeStats() {
        guard let defaults = UserDefaults(suiteName: ServerStore.groupName) else { return }
        statsLock.lock()
        let incoming = bytesIn
        let outgoing = bytesOut
        statsLock.unlock()
        defaults.set(NSNumber(value: incoming), forKey: tunBytesInKey)
        defaults.set(NSNumber(value: outgoing), forKey: tunBytesOutKey)
    }

    private func startMemoryPressureMonitor() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility))
        source.setEventHandler {
            VlesscoreTrimMemory()
        }
        source.resume()
        memoryPressureSource = source
    }

    // MARK: - IPC с приложением (реальный пинг в обход utun и диагностика)

    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: ((Data?) -> Void)?) {
        let request = String(data: messageData, encoding: .utf8) ?? ""
        if request.hasPrefix("ping:") {
            // Формат: "ping:<port>:<host>"
            let rest = String(request.dropFirst("ping:".count))
            if let colon = rest.firstIndex(of: ":"),
               let port = Int(rest[..<colon]) {
                let host = String(rest[rest.index(after: colon)...])
                DispatchQueue.global(qos: .utility).async {
                    var err: NSError?
                    var ms: Int64 = -1
                    let success = VlesscoreMeasureTCPConnect(host, port, 4000, &ms, &err)
                    if !success || err != nil || ms < 0 {
                        completionHandler?("err".data(using: .utf8))
                    } else {
                        completionHandler?("ok:\(ms)".data(using: .utf8))
                    }
                }
                return
            }
        }

        var info = "stopped"
        if tunStarted { info = "running" }
        else if xrayStarted { info = "xray only" }
        completionHandler?("state=\(info)".data(using: .utf8))
    }

    // MARK: - JSON-конфиг Xray под VLESS-профиль

    static func xrayConfig(for p: VlessProfile) throws -> String {
        var stream: [String: Any] = ["network": p.network, "security": p.security]
        if p.network == "ws" {
            stream["wsSettings"] = ["path": p.path ?? "/",
                                    "headers": ["Host": p.sni ?? p.address]]
        } else if p.network == "grpc" {
            stream["grpcSettings"] = ["serviceName": p.path ?? ""]
        }
        if p.security == "reality" {
            stream["realitySettings"] = [
                "serverName": p.sni ?? "",
                "fingerprint": p.fingerprint ?? "chrome",
                "publicKey": p.publicKey ?? "",
                "shortId": p.shortId ?? ""
            ] as [String: Any]
        } else if p.security == "tls" {
            var tlsSettings: [String: Any] = [
                "serverName": p.sni ?? p.address,
                "allowInsecure": p.allowInsecure
            ]
            if let fp = p.fingerprint, !fp.isEmpty {
                tlsSettings["fingerprint"] = fp
            }
            stream["tlsSettings"] = tlsSettings
        }

        // Vision имеет смысл только для TLS/Reality поверх TCP
        let flow = p.flow ?? ((p.security == "reality" && p.network == "tcp") ? "xtls-rprx-vision" : "")

        let config: [String: Any] = [
            "log": ["loglevel": "warning"],
            "policy": ["levels": ["0": [
                "handshake": 10,
                "connIdle": 120,
                "uplinkOnly": 1,
                "downlinkOnly": 1,
                "bufferSize": 4
            ]]],
            "inbounds": [[
                "tag": "socks-in", "listen": "127.0.0.1", "port": 10808,
                "protocol": "socks",
                "settings": ["udp": true, "auth": "noauth"]
            ]],
            "outbounds": [[
                "tag": "vless-out", "protocol": "vless",
                "settings": ["vnext": [[
                    "address": p.address, "port": p.port,
                    "users": [["id": p.normalizedUUID, "encryption": p.encryption, "flow": flow]]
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

/// Мост «стек lwIP -> packetFlow» с пакетным (batched) сливом без синхронной блокировки Go-потоков.
final class FlowPacketSink: NSObject, VlesscorePacketSinkProtocol {

    private let flow: NEPacketTunnelFlow
    private let lock = NSLock()
    private let flushQueue = DispatchQueue(label: "vless.sink.flush", qos: .userInteractive)
    private let onBytesHandler: (Int64) -> Void

    private var pendingPackets: [Data] = []
    private var pendingProtocols: [NSNumber] = []
    private var flushScheduled = false
    private var closed = false
    private let maxPendingBatch = 64

    init(onBytes: @escaping (Int64) -> Void, flow: NEPacketTunnelFlow) {
        self.onBytesHandler = onBytes
        self.flow = flow
        super.init()
    }

    func close() {
        lock.lock()
        closed = true
        pendingPackets.removeAll(keepingCapacity: false)
        pendingProtocols.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    /// Вызывается из Go-горутин. Складывает пакет в ограниченный буфер и планирует
    /// асинхронный batch-слив в writePackets — без writeQueue.sync на каждый пакет и без дедлоков.
    func writePacket(_ pkt: Data?) throws {
        guard let data = pkt, !data.isEmpty else { return }
        onBytesHandler(Int64(data.count))
        let proto = NSNumber(value: (data[0] >> 4) == 6 ? AF_INET6 : AF_INET)
        // Копируем из Go-буфера в управляемую Swift Data.
        let packet = Data(data)

        var immediatePackets: [Data]?
        var immediateProtocols: [NSNumber]?
        var shouldSchedule = false

        lock.lock()
        if closed {
            lock.unlock()
            return
        }
        pendingPackets.append(packet)
        pendingProtocols.append(proto)
        if pendingPackets.count >= maxPendingBatch {
            immediatePackets = pendingPackets
            immediateProtocols = pendingProtocols
            pendingPackets.removeAll(keepingCapacity: true)
            pendingProtocols.removeAll(keepingCapacity: true)
        } else if !flushScheduled {
            flushScheduled = true
            shouldSchedule = true
        }
        lock.unlock()

        if let pkts = immediatePackets, let protos = immediateProtocols {
            flushQueue.async { [weak self] () -> Void in
                autoreleasepool { () -> Void in
                    guard let self = self else { return }
                    _ = self.flow.writePackets(pkts, withProtocols: protos)
                }
            }
        } else if shouldSchedule {
            flushQueue.async { [weak self] in
                self?.drainPending()
            }
        }
    }

    private func drainPending() {
        autoreleasepool {
            lock.lock()
            flushScheduled = false
            guard !closed, !pendingPackets.isEmpty else {
                lock.unlock()
                return
            }
            let pkts = pendingPackets
            let protos = pendingProtocols
            pendingPackets.removeAll(keepingCapacity: true)
            pendingProtocols.removeAll(keepingCapacity: true)
            lock.unlock()

            flow.writePackets(pkts, withProtocols: protos)
        }
    }
}
