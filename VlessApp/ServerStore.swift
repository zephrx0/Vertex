import Foundation

/// Хранилище серверов в App Group (доступно и приложению, и extension).
///
/// ВАЖНО: файл подключён к обоим таргетам (см. project.yml) и не должен
/// импортировать UIKit.
final class ServerStore {

    static let shared = ServerStore()
    static let groupName = "group.vless.shared"

    private let defaults: UserDefaults?

    private init() {
        defaults = UserDefaults(suiteName: ServerStore.groupName)
        repairServersIfNeeded()
    }

    /// Элемент списка, который не роняет декодирование всего массива.
    private struct LossyProfile: Decodable {
        let value: VlessProfile?

        init(from decoder: Decoder) throws {
            value = try? VlessProfile(from: decoder)
        }
    }

    /// Если список читается не полностью, сохраняет исходные данные в
    /// "servers.backup" и оставляет все читаемые профили.
    private func repairServersIfNeeded() {
        guard let data = defaults?.data(forKey: "servers"),
              (try? JSONDecoder().decode([VlessProfile].self, from: data)) == nil else { return }
        defaults?.set(data, forKey: "servers.backup")

        let entries = (try? JSONDecoder().decode([LossyProfile].self, from: data)) ?? []
        // Индекс выбранного сервера сдвигается на число пропущенных перед ним.
        let old = selectedIndex
        var index = -1
        if entries.indices.contains(old), entries[old].value != nil {
            index = entries[..<old].filter { $0.value != nil }.count
        }
        servers = entries.compactMap { $0.value }
        selectedIndex = index
    }

    private(set) var servers: [VlessProfile] {
        get {
            guard let data = defaults?.data(forKey: "servers"),
                  let list = try? JSONDecoder().decode([VlessProfile].self, from: data) else {
                return []
            }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults?.set(data, forKey: "servers")
            } else {
                defaults?.removeObject(forKey: "servers")
            }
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
        if let stored = defaults?.string(forKey: "device.hwid"), !stored.isEmpty {
            return stored
        }
        let generated = UUID().uuidString.uppercased()
        defaults?.set(generated, forKey: "device.hwid")
        return generated
    }

    func setHWID(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        defaults?.set(trimmed, forKey: "device.hwid")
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
        defaults?.synchronize()
    }

    func recordTunnelIssue(_ message: String, phase: String = "failed") {
        defaults?.set(message, forKey: "tun.last.issue")
        setTunnelPhase(phase)
    }

    func clearTunnelIssue() {
        defaults?.removeObject(forKey: "tun.last.issue")
    }

    var sendsHWID: Bool {
        get { defaults?.object(forKey: "device.sendHWID") as? Bool ?? true }
        set { defaults?.set(newValue, forKey: "device.sendHWID") }
    }

    func select(at index: Int) {
        guard servers.indices.contains(index) else { return }
        selectedIndex = index
    }

    /// Добавляет профиль; false, если такой уже есть.
    @discardableResult
    func add(_ profile: VlessProfile) -> Bool {
        var list = servers
        let key = profile.dedupKey
        if list.contains(where: { $0.dedupKey == key }) { return false }
        list.append(profile)
        servers = list
        if selectedIndex < 0 { selectedIndex = list.count - 1 }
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
        if selectedIndex < 0 { selectedIndex = 0 }
        return added
    }

    var subscriptions: [String] {
        get { defaults?.stringArray(forKey: "subscriptions") ?? [] }
        set { defaults?.set(newValue, forKey: "subscriptions") }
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
        // Серверы, добавленные до появления source, узнаём по dedupKey.
        let isReplaced: (VlessProfile) -> Bool = {
            $0.source == url || ($0.source == nil && keys.contains($0.dedupKey))
        }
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
            selectedIndex = list.firstIndex(where: { !$0.isDummyInfoEntry }) ?? -1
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
