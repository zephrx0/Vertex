import Foundation

/// Хранилище серверов в App Group (доступно и приложению, и extension).
///
/// ВАЖНО: файл подключён к обоим таргетам (см. project.yml) и не должен
/// импортировать UIKit.
final class ServerStore {

    static let shared = ServerStore()
    static let groupName = "group.vless.shared"

    private let defaults: UserDefaults?
    private struct SecretState: Codable {
        var servers: [VlessProfile]
        var subscriptions: [String]
        var hwid: String
        var hwidEnabled: Bool
    }
    private var secretState: SecretState

    private init() {
        defaults = UserDefaults(suiteName: ServerStore.groupName)
        var storedSecurely = false
        if let data = SecureStore.shared.read(),
           let state = try? JSONDecoder().decode(SecretState.self, from: data) {
            secretState = state
            storedSecurely = true
        } else {
            let data = defaults?.data(forKey: "servers")
            secretState = SecretState(
                servers: data.flatMap { try? JSONDecoder().decode([VlessProfile].self, from: $0) } ?? [],
                subscriptions: defaults?.stringArray(forKey: "subscriptions") ?? [],
                hwid: defaults?.string(forKey: "device.hwid") ?? UUID().uuidString.uppercased(),
                hwidEnabled: defaults?.object(forKey: "device.sendHWID") as? Bool ?? true)
            storedSecurely = persistSecrets()
        }
        if storedSecurely {
            defaults?.removeObject(forKey: "servers")
            defaults?.removeObject(forKey: "servers.backup")
            defaults?.removeObject(forKey: "subscriptions")
            defaults?.removeObject(forKey: "device.hwid")
            defaults?.removeObject(forKey: "device.sendHWID")
        }
    }

    @discardableResult
    private func persistSecrets() -> Bool {
        guard let data = try? JSONEncoder().encode(secretState) else { return false }
        return SecureStore.shared.write(data)
    }

    private(set) var servers: [VlessProfile] {
        get {
            secretState.servers
        }
        set {
            secretState.servers = newValue
            _ = persistSecrets()
        }
    }

    var selectedIndex: Int {
        get {
            if let v = defaults?.object(forKey: "selected") as? Int { return v }
            return -1
        }
        set { defaults?.set(newValue, forKey: "selected") }
    }

    var selected: VlessProfile? {
        let i = selectedIndex
        let list = servers
        guard i >= 0 && i < list.count else { return nil }
        return list[i]
    }

    /// Stable identifier sent to subscription providers when the user enables HWID.
    var hwid: String {
        secretState.hwid
    }

    var lastTunnelIssue: String? {
        defaults?.string(forKey: "tun.last.issue")
    }

    var lastTunnelPhase: String? {
        defaults?.string(forKey: "tun.last.phase")
    }

    func beginTunnelAttempt() {
        defaults?.removeObject(forKey: "tun.last.issue")
        setTunnelPhase("request")
    }

    func setTunnelPhase(_ phase: String) {
        defaults?.set(phase, forKey: "tun.last.phase")
    }

    func recordTunnelIssue(_ message: String, phase: String = "failed") {
        defaults?.set(message, forKey: "tun.last.issue")
        setTunnelPhase(phase)
    }

    func clearTunnelIssue() {
        defaults?.removeObject(forKey: "tun.last.issue")
    }

    var sendsHWID: Bool {
        get { secretState.hwidEnabled }
        set { secretState.hwidEnabled = newValue; _ = persistSecrets() }
    }

    func select(at index: Int) {
        guard servers.indices.contains(index) else { return }
        selectedIndex = index
    }

    /// Добавляет профиль; false, если такой уже есть.
    @discardableResult
    func add(_ profile: VlessProfile) -> Bool {
        var list = servers
        guard list.count < ServerStore.maxServers else { return false }
        let key = profile.dedupKey
        if list.contains(where: { $0.dedupKey == key }) { return false }
        list.append(profile)
        servers = list
        if selectedIndex < 0 && !profile.isDummyInfoEntry && profile.unsupportedReason == nil {
            selectedIndex = list.count - 1
        }
        return true
    }

    static let maxServers = 500

    /// Пакетное добавление с одним декодированием списка; возвращает число добавленных.
    @discardableResult
    func add(contentsOf profiles: [VlessProfile]) -> Int {
        var list = servers
        var keys = Set(list.map { $0.dedupKey })
        var added = 0
        for profile in profiles where list.count < ServerStore.maxServers {
            if keys.insert(profile.dedupKey).inserted {
                list.append(profile)
                added += 1
            }
        }
        guard added > 0 else { return 0 }
        servers = list
        if selectedIndex < 0,
           let index = list.firstIndex(where: { !$0.isDummyInfoEntry && $0.unsupportedReason == nil }) {
            selectedIndex = index
        }
        return added
    }

    var subscriptions: [String] {
        get { secretState.subscriptions }
        set { secretState.subscriptions = newValue; _ = persistSecrets() }
    }

    /// Заменяет серверы подписки свежим списком, сохраняя выбор; возвращает их число.
    @discardableResult
    func replaceSubscription(_ url: String, with profiles: [VlessProfile]) -> Int {
        let old = servers
        let previous = selected
        var keys = Set<String>()
        var fresh: [VlessProfile] = []
        for var profile in profiles where keys.insert(profile.dedupKey).inserted {
            profile.source = url
            fresh.append(profile)
        }
        let isReplaced: (VlessProfile) -> Bool = { $0.source == url }
        let position = old.firstIndex(where: isReplaced) ?? old.count
        var list = old.filter { !isReplaced($0) }
        let kept = Set(list.map { $0.dedupKey })
        fresh = Array(fresh.filter { !kept.contains($0.dedupKey) }
            .prefix(max(0, ServerStore.maxServers - list.count)))
        list.insert(contentsOf: fresh, at: min(position, list.count))
        servers = list

        if let previous = previous,
           let index = list.firstIndex(where: { $0.dedupKey == previous.dedupKey })
                ?? list.firstIndex(where: { $0.source == previous.source && $0.name == previous.name }) {
            selectedIndex = index
        } else {
            selectedIndex = list.firstIndex(where: { !$0.isDummyInfoEntry && $0.unsupportedReason == nil }) ?? -1
        }
        if !subscriptions.contains(url) { subscriptions.append(url) }
        return fresh.count
    }

    func remove(at index: Int) {
        var list = servers
        guard list.indices.contains(index) else { return }
        let removed = list.remove(at: index)
        servers = list
        if let url = removed.source, !list.contains(where: { $0.source == url }) {
            subscriptions = subscriptions.filter { $0 != url }
        }

        var sel = selectedIndex
        if index == sel {
            sel = -1
        } else if index < sel {
            sel -= 1
        }
        if sel >= list.count { sel = list.isEmpty ? -1 : list.count - 1 }
        selectedIndex = sel
    }

    // MARK: - Трафик (пишет extension, читает приложение)

    var bytesIn: Int64 { (defaults?.object(forKey: "tun.bytes.in") as? NSNumber)?.int64Value ?? 0 }
    var bytesOut: Int64 { (defaults?.object(forKey: "tun.bytes.out") as? NSNumber)?.int64Value ?? 0 }

    func resetTraffic() {
        defaults?.set(0, forKey: "tun.bytes.in")
        defaults?.set(0, forKey: "tun.bytes.out")
    }
}
