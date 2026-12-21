import NetworkExtension

/// Управление VPN-профилем (NETunnelProviderManager).
final class VPNManager {

    static let shared = VPNManager()
    static let extBundleID = "com.zephrx0.vlesslite.packet-tunnel"

    enum State: String {
        case off = "disconnected"
        case connecting = "connecting"
        case connected = "connected"
    }

    private(set) var manager: NETunnelProviderManager?

    var status: State {
        switch manager?.connection.status ?? .invalid {
        case .connected: return .connected
        case .connecting, .reasserting, .disconnecting: return .connecting
        default: return .off
        }
    }

    var session: NETunnelProviderSession? {
        return manager?.connection as? NETunnelProviderSession
    }

    /// Сохраняет выбранный VLESS-профиль прямо в системный providerConfiguration,
    /// чтобы туннель поднимался даже при недоступном App Group.
    func prepare(completion: @escaping (Error?) -> Void) {
        NETunnelProviderManager.loadAllFromPreferences { managers, error in
            if let error = error { completion(error); return }

            let ours = (managers ?? []).filter { manager in
                let proto = manager.protocolConfiguration as? NETunnelProviderProtocol
                return proto?.providerBundleIdentifier == VPNManager.extBundleID
            }
            for extra in ours.dropFirst() { extra.removeFromPreferences() }

            let selected = ServerStore.shared.selected
            var providerCfg: [String: Any] = ["version": NSNumber(value: 2)]
            if let json = selected?.toJSONString() {
                providerCfg["selectedProfileJSON"] = json
            }

            let manager = ours.first ?? NETunnelProviderManager()
            manager.loadFromPreferences { loadError in
                let proto = (loadError == nil ? (manager.protocolConfiguration as? NETunnelProviderProtocol) : nil)
                    ?? NETunnelProviderProtocol()
                proto.providerBundleIdentifier = VPNManager.extBundleID
                proto.serverAddress = selected?.address ?? proto.serverAddress ?? "Vertex"
                proto.providerConfiguration = providerCfg
                proto.disconnectOnSleep = false
                manager.protocolConfiguration = proto
                manager.localizedDescription = "Vertex"
                manager.isEnabled = true

                manager.saveToPreferences { saveError in
                    manager.loadFromPreferences { _ in
                        self.manager = manager
                        completion(saveError)
                    }
                }
            }
        }
    }

    func connect(completion: @escaping (Error?) -> Void) {
        ServerStore.shared.beginTunnelAttempt()
        prepare { [weak self] error in
            if let error = error {
                ServerStore.shared.recordTunnelIssue(error.localizedDescription, phase: "profile")
                completion(error); return
            }
            guard let strongSelf = self, let session = strongSelf.session else {
                completion(NSError(domain: "Vless", code: 10,
                                   userInfo: [NSLocalizedDescriptionKey: "Не удалось создать VPN-профиль"]))
                return
            }
            do {
                ServerStore.shared.setTunnelPhase("request-sent")
                var startOptions: [String: NSObject]? = nil
                if let json = ServerStore.shared.selected?.toJSONString() {
                    startOptions = ["selectedProfileJSON": json as NSString]
                }
                try session.startVPNTunnel(options: startOptions)
                completion(nil)
            } catch {
                ServerStore.shared.recordTunnelIssue(error.localizedDescription, phase: "start-rejected")
                completion(error)
            }
        }
    }

    func disconnect() {
        session?.stopVPNTunnel()
    }

    func reconnect(completion: @escaping (Error?) -> Void) {
        disconnect()
        waitUntilDisconnected(attemptsLeft: 25) { [weak self] in
            self?.connect(completion: completion)
        }
    }

    private func waitUntilDisconnected(attemptsLeft: Int, ready: @escaping () -> Void) {
        let current = manager?.connection.status ?? .disconnected
        if current == .disconnected || current == .invalid || attemptsLeft <= 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: ready)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.waitUntilDisconnected(attemptsLeft: attemptsLeft - 1, ready: ready)
        }
    }

    func measureServerViaTunnel(host: String, port: Int, completion: @escaping (Int?) -> Void) -> Bool {
        guard status == .connected,
              let session = session,
              let payload = "ping:\(port):\(host)".data(using: .utf8) else {
            return false
        }
        do {
            try session.sendProviderMessage(payload) { response in
                guard let data = response,
                      let text = String(data: data, encoding: .utf8),
                      text.hasPrefix("ok:"),
                      let ms = Int(text.dropFirst(3)) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                DispatchQueue.main.async { completion(ms) }
            }
            return true
        } catch {
            return false
        }
    }
}
