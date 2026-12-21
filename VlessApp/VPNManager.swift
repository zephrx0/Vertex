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

    /// Загружает (или создаёт) наш профиль. Фильтрует только профили
    /// нашего extension — чужие VPN не трогаем, дубликаты удаляем.
    func prepare(completion: @escaping (Error?) -> Void) {
        NETunnelProviderManager.loadAllFromPreferences { managers, error in
            if let error = error { completion(error); return }

            let ours = (managers ?? []).filter { manager in
                let proto = manager.protocolConfiguration as? NETunnelProviderProtocol
                return proto?.providerBundleIdentifier == VPNManager.extBundleID
            }
            for extra in ours.dropFirst() { extra.removeFromPreferences() }

            let manager = ours.first ?? NETunnelProviderManager()
            manager.loadFromPreferences { loadError in
                if loadError != nil || !VPNManager.isConfigured(manager) {
                    let proto = NETunnelProviderProtocol()
                    proto.providerBundleIdentifier = VPNManager.extBundleID
                    proto.serverAddress = ServerStore.shared.selected?.address ?? "Vertex"
                    proto.providerConfiguration = ["version": NSNumber(value: 1)]
                    proto.disconnectOnSleep = false
                    manager.protocolConfiguration = proto
                    manager.localizedDescription = "Vertex"
                } else if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol {
                    proto.serverAddress = ServerStore.shared.selected?.address ?? proto.serverAddress ?? "Vertex"
                    proto.disconnectOnSleep = false
                    manager.protocolConfiguration = proto
                }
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

    private static func isConfigured(_ manager: NETunnelProviderManager) -> Bool {
        guard let proto = manager.protocolConfiguration as? NETunnelProviderProtocol,
              proto.providerBundleIdentifier == VPNManager.extBundleID else {
            return false
        }
        return manager.localizedDescription == "Vertex"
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
                try session.startVPNTunnel()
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

    /// Переподключение с новым выбранным сервером: дожидаемся реального завершения
    /// предыдущего процесса PacketTunnel (на iPhone 5s выгрузка Xray занимает > 0.7 с).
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

    /// Пинг через процесс PacketTunnelExtension, чтобы при включённом VPN
    /// не замерять фейковый локальный SYN-ACK от lwIP (1–3 мс).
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
