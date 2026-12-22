import Foundation
import Network

enum PingStatus {
    case unknown
    case checking
    case ok(Int)
    case failed
}

/// TCP-пинг списка серверов. Все методы вызываются на главном потоке.
/// Результаты хранятся по "адрес:порт", чтобы переживать обновление списка.
final class ServerPinger {

    private struct Target {
        let key: String
        let host: String
        let port: Int
    }

    private struct Active {
        let token: Int
        let timeout: DispatchWorkItem
        var connection: NWConnection?
    }

    private let maxParallel = 6
    private var waiting: [Target] = []
    private var active: [String: Active] = [:]
    private var results: [String: Int] = [:]   // -1: нет ответа
    private var lastToken = 0

    /// Вызывается после каждого изменения состояния.
    var onChange: (() -> Void)?

    var isRunning: Bool { return !active.isEmpty || !waiting.isEmpty }

    func status(for profile: VlessProfile) -> PingStatus {
        let key = profile.hostLabel
        if active[key] != nil || waiting.contains(where: { $0.key == key }) { return .checking }
        guard let ms = results[key] else { return .unknown }
        return ms < 0 ? .failed : .ok(ms)
    }

    func check(_ profiles: [VlessProfile]) {
        var queued = Set(waiting.map { $0.key })
        for profile in profiles where !profile.isDummyInfoEntry {
            let key = profile.hostLabel
            guard active[key] == nil, queued.insert(key).inserted else { continue }
            results[key] = nil
            waiting.append(Target(key: key, host: VlessProfile.cleanHost(profile.address), port: profile.port))
        }
        startNext()
        onChange?()
    }

    func cancel() {
        waiting.removeAll()
        for item in active.values {
            stop(item)
        }
        active.removeAll()
        onChange?()
    }

    private func startNext() {
        while active.count < maxParallel && !waiting.isEmpty {
            start(waiting.removeFirst())
        }
    }

    private func start(_ target: Target) {
        guard let rawPort = UInt16(exactly: target.port),
              let port = NWEndpoint.Port(rawValue: rawPort) else {
            results[target.key] = -1
            return
        }
        lastToken += 1
        let token = lastToken
        let key = target.key
        let timeout = DispatchWorkItem { [weak self] in
            self?.finish(key, token: token, ms: -1)
        }
        active[key] = Active(token: token, timeout: timeout, connection: nil)

        // При включённом VPN измеряет расширение, чтобы пинг не шёл через туннель.
        if VPNManager.shared.measureServerViaTunnel(host: target.host, port: target.port, completion: { [weak self] ms in
            self?.finish(key, token: token, ms: ms ?? -1)
        }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: timeout)
            return
        }

        let connection = NWConnection(host: NWEndpoint.Host(target.host), port: port, using: .tcp)
        active[key]?.connection = connection
        let startedAt = ProcessInfo.processInfo.systemUptime
        connection.stateUpdateHandler = { [weak self] state in
            let ms: Int
            switch state {
            case .ready:
                ms = max(1, Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000).rounded()))
            case .failed:
                ms = -1
            default:
                return
            }
            DispatchQueue.main.async { self?.finish(key, token: token, ms: ms) }
        }
        connection.start(queue: DispatchQueue.global(qos: .utility))
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
    }

    private func finish(_ key: String, token: Int, ms: Int) {
        guard let item = active[key], item.token == token else { return }
        stop(item)
        active[key] = nil
        results[key] = ms
        startNext()
        onChange?()
    }

    private func stop(_ item: Active) {
        item.timeout.cancel()
        item.connection?.stateUpdateHandler = nil
        item.connection?.cancel()
    }
}
