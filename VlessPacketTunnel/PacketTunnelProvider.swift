import NetworkExtension
import VlessCore   // фреймворк из scripts/build-core.sh (gomobile bind)

/// Ключи счётчиков трафика в App Group (читает MainViewController).
let tunBytesInKey = "tun.bytes.in"
let tunBytesOutKey = "tun.bytes.out"

class PacketTunnelProvider: NEPacketTunnelProvider {

    private var xrayStarted = false
    private var tunStarted = false
    private var isStopping = false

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
                                      userInfo: [NSLocalizedDescriptionKey: "Профиль не выбран — добавьте сервер в приложении"]))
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
        // DNS внутри туннеля: запросы уйдут через lwIP -> SOCKS5 -> Xray (VLESS UDP).
        let dnsSettings = NEDNSSettings(servers: ["1.1.1.1", "8.8.8.8",
                                                  "2606:4700:4700::1111", "2001:4860:4860::8888"])
        dnsSettings.matchDomains = [""]
        settings.dnsSettings = dnsSettings
        settings.mtu = NSNumber(value: 1280)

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
                var startError: NSError?
                VlesscoreXrayStart(PacketTunnelProvider.xrayConfig(for: profile), &startError)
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
                var startError: NSError?
                VlesscoreTunStart(sink, "127.0.0.1:10808", 1280, 20, &startError)
                if let startError = startError { throw startError }
                strongSelf.tunStarted = true
            } catch {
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
    private func startPump() {
        guard !isStopping else { return }
        packetFlow.readPackets { [weak self] packets, _ in
            guard let strongSelf = self, !strongSelf.isStopping else { return }
            if strongSelf.tunStarted && !packets.isEmpty {
                var total = 0
                for packet in packets {
                    total += packet.count
                    VlesscoreTunInput(packet)
                }
                strongSelf.addIncomingBytes(Int64(total))
            }
            strongSelf.startPump()
        }
    }

    // MARK: - Остановка

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        isStopping = true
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
        statsLock.unlock()
    }

    private func startStats() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1)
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
        defaults.set(Int(incoming), forKey: tunBytesInKey)
        defaults.set(Int(outgoing), forKey: tunBytesOutKey)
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

    // MARK: - Отладка

    override func handleAppMessage(_ messageData: Data,
                                   completionHandler: (@Sendable (Data?) -> Void)?) {
        var info = "stopped"
        if tunStarted { info = "running" }
        else if xrayStarted { info = "xray only" }
        completionHandler?("state=\(info)".data(using: .utf8))
    }

    // MARK: - JSON-конфиг Xray под VLESS-профиль

    static func xrayConfig(for p: VlessProfile) -> String {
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
            stream["tlsSettings"] = [
                "serverName": p.sni ?? "",
                "allowInsecure": p.allowInsecure
            ] as [String: Any]
        }

        // Vision имеет смысл только для Reality поверх TCP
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
                    "users": [["id": p.uuid, "encryption": p.encryption, "flow": flow]]
                ]]],
                "streamSettings": stream
            ]]
        ]
        let data = try! JSONSerialization.data(withJSONObject: config)
        return String(data: data, encoding: .utf8)!
    }
}

/// Мост «стек lwIP -> packetFlow». Реализует сгенерированный gomobile-протокол.
final class FlowPacketSink: NSObject, VlesscorePacketSinkProtocol {

    private let flow: NEPacketTunnelFlow
    private let writeQueue = DispatchQueue(label: "vless.sink")
    private let onBytesHandler: (Int64) -> Void

    init(onBytes: @escaping (Int64) -> Void, flow: NEPacketTunnelFlow) {
        self.onBytesHandler = onBytes
        self.flow = flow
        super.init()
    }

    /// Каждый исходящий IP-пакет из стека уходит в TUN.
    /// Вызывается из Go-горутин — сериализуем запись.
    func writePacket(_ pkt: Data?) throws {
        guard let data = pkt, !data.isEmpty else { return }
        onBytesHandler(Int64(data.count))
        let addressFamily = (data[0] >> 4) == 6 ? AF_INET6 : AF_INET
        // gomobile отдаёт буфер Go без копирования, а lwIP его переиспользует.
        let packet = data.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: $0.count) }
        // Keep packet output ordered without retaining an unbounded async
        // backlog when a browser opens many connections at once.
        writeQueue.sync {
            flow.writePackets([packet], withProtocols: [NSNumber(value: addressFamily)])
        }
    }
}
