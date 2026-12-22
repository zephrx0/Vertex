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
    private var isPreparing = false
    private var prepareQueue: [(Error?) -> Void] = []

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

    func prepare(completion: @escaping (Error?) -> Void) {
        let work = { [weak self] in
            guard let strongSelf = self else { return }
            strongSelf.prepareQueue.append(completion)
            guard !strongSelf.isPreparing else { return }
            strongSelf.isPreparing = true
            strongSelf.performPrepare()
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func finishPrepare(_ error: Error?) {
        let finish = { [weak self] in
            guard let strongSelf = self else { return }
            let callbacks = strongSelf.prepareQueue
            strongSelf.prepareQueue.removeAll()
            strongSelf.isPreparing = false
            for cb in callbacks {
                cb(error)
            }
        }
        if Thread.isMainThread {
            finish()
        } else {
            DispatchQueue.main.async(execute: finish)
        }
    }

    private func performPrepare() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, error in
            guard let strongSelf = self else { return }
            if let error = error {
                strongSelf.finishPrepare(error)
                return
            }

            let ours = (managers ?? []).filter { item in
                let proto = item.protocolConfiguration as? NETunnelProviderProtocol
                return proto?.providerBundleIdentifier == VPNManager.extBundleID
            }

            let cleanupGroup = DispatchGroup()
            for extra in ours.dropFirst() {
                cleanupGroup.enter()
                extra.removeFromPreferences { _ in
                    cleanupGroup.leave()
                }
            }

            cleanupGroup.notify(queue: .main) { [weak self] in
                guard let strongSelf = self else { return }
                let selected = ServerStore.shared.selected
                var providerCfg: [String: Any] = ["version": NSNumber(value: 2)]
                var providerProfile = selected
                providerProfile?.source = nil
                if let json = providerProfile?.toJSONString() {
                    providerCfg["selectedProfileJSON"] = json
                }

                let targetManager = ours.first ?? NETunnelProviderManager()
                targetManager.loadFromPreferences { [weak self] loadError in
                    guard let strongSelf = self else { return }
                    let proto = (loadError == nil ? (targetManager.protocolConfiguration as? NETunnelProviderProtocol) : nil)
                        ?? NETunnelProviderProtocol()
                    proto.providerBundleIdentifier = VPNManager.extBundleID
                    proto.serverAddress = selected?.address ?? proto.serverAddress ?? "Vertex"
                    proto.providerConfiguration = providerCfg
                    proto.disconnectOnSleep = false
                    targetManager.protocolConfiguration = proto
                    targetManager.localizedDescription = "Vertex"
                    targetManager.isEnabled = true

                    targetManager.saveToPreferences { [weak self] saveError in
                        guard let strongSelf = self else { return }
                        if let saveError = saveError {
                            strongSelf.finishPrepare(saveError)
                            return
                        }
                        targetManager.loadFromPreferences { [weak self] reloadError in
                            guard let strongSelf = self else { return }
                            if let reloadError = reloadError {
                                strongSelf.finishPrepare(reloadError)
                                return
                            }
                            strongSelf.manager = targetManager
                            strongSelf.finishPrepare(nil)
                        }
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
                completion(error)
                return
            }
            guard let strongSelf = self, let session = strongSelf.session else {
                completion(NSError(domain: "Vless", code: 10,
                                   userInfo: [NSLocalizedDescriptionKey: "Не удалось создать VPN-профиль"]))
                return
            }
            let currentStatus = session.status
            if currentStatus == .disconnecting {
                let err = NSError(domain: "Vless", code: 11,
                                  userInfo: [NSLocalizedDescriptionKey: "Предыдущая сессия VPN ещё завершается, подождите пару секунд"])
                ServerStore.shared.recordTunnelIssue(err.localizedDescription, phase: "still-disconnecting")
                completion(err)
                return
            }
            do {
                ServerStore.shared.setTunnelPhase("request-sent")
                var startOptions: [String: NSObject]? = nil
                var providerProfile = ServerStore.shared.selected
                providerProfile?.source = nil
                if let json = providerProfile?.toJSONString() {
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
        waitUntilDisconnected(attemptsLeft: 35) { [weak self] disconnected in
            guard let strongSelf = self else { return }
            guard disconnected else {
                let err = NSError(domain: "Vless", code: 12,
                                  userInfo: [NSLocalizedDescriptionKey: "Тайм-аут завершения предыдущего VPN-соединения"])
                ServerStore.shared.recordTunnelIssue(err.localizedDescription, phase: "disconnect-timeout")
                completion(err)
                return
            }
            strongSelf.connect(completion: completion)
        }
    }

    private func waitUntilDisconnected(attemptsLeft: Int, completion: @escaping (Bool) -> Void) {
        let current = manager?.connection.status ?? .disconnected
        if current == .disconnected || current == .invalid {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                completion(true)
            }
            return
        }
        guard attemptsLeft > 0 else {
            DispatchQueue.main.async {
                completion(false)
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.waitUntilDisconnected(attemptsLeft: attemptsLeft - 1, completion: completion)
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
