import UIKit
import NetworkExtension
import Network

let colorBg: UIColor = {
    if #available(iOS 13.0, *) { return .systemGroupedBackground }
    return .groupTableViewBackground
}()

let colorCardBg: UIColor = {
    if #available(iOS 13.0, *) { return .secondarySystemGroupedBackground }
    return .white
}()

let colorFieldBg: UIColor = {
    if #available(iOS 13.0, *) { return .secondarySystemGroupedBackground }
    return .white
}()

let colorAccent: UIColor = {
    if #available(iOS 13.0, *) { return .systemBlue }
    return UIColor(red: 0, green: 122/255, blue: 1, alpha: 1)
}()

let colorText: UIColor = {
    if #available(iOS 13.0, *) { return .label }
    return .darkText
}()

let colorSubtext: UIColor = {
    if #available(iOS 13.0, *) { return .secondaryLabel }
    return UIColor(white: 0.45, alpha: 1)
}()

func styleInputField(_ field: UITextField, placeholder: String? = nil) {
    field.borderStyle = .none
    field.backgroundColor = colorFieldBg
    field.textColor = colorText
    field.tintColor = colorAccent
    field.layer.cornerRadius = 8
    field.clipsToBounds = true
    field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
    field.leftViewMode = .always
    if field.clearButtonMode == .never {
        field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        field.rightViewMode = .always
    }
    if let ph = placeholder {
        field.attributedPlaceholder = NSAttributedString(
            string: ph,
            attributes: [.foregroundColor: colorSubtext]
        )
    }
}

/// Главный экран: статус, кнопка подключения, список серверов,
/// добавление по QR / ссылке / подписке / вручную.
class MainViewController: UIViewController {

    private let tableView = UITableView(frame: .zero, style: .grouped)
    private let statusCell = UITableViewCell(style: .value1, reuseIdentifier: nil)
    private let pingCell = UITableViewCell(style: .value1, reuseIdentifier: nil)
    private let rxCell = UITableViewCell(style: .value1, reuseIdentifier: nil)
    private let txCell = UITableViewCell(style: .value1, reuseIdentifier: nil)
    private let vpnSwitch = UISwitch()
    private var footerText: String?
    private var busy = false
    private var refreshingSubscriptions = false

    private var servers: [VlessProfile] = []
    private var refreshTimer: Timer?
    private var pingConnection: NWConnection?
    private var pingTimeout: DispatchWorkItem?
    private var pingIdentifier = 0
    private var pingStartedAt: TimeInterval = 0
    private var pendingStartAt: TimeInterval?
    private var manualStopPending = false
    private var lastObservedVPNState: VPNManager.State = .off

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = colorBg
        title = "Vertex"
        navigationController?.navigationBar.prefersLargeTitles = true
        setupTable()
        setupBarButtons()

        NotificationCenter.default.addObserver(
            self, selector: #selector(vpnStatusChanged),
            name: .NEVPNStatusDidChange, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(serversChanged),
            name: Notification.Name("serversChanged"), object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(externalImport(_:)),
            name: Notification.Name("importLink"), object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(applicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil)

        VPNManager.shared.prepare { _ in }
        updateUI()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        refreshTimer?.invalidate()
        cancelPing()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadServers()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateTraffic()
            self?.updateConnectionStatus()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
        cancelPing()
    }

    @objc private func vpnStatusChanged() {
        DispatchQueue.main.async { [weak self] in self?.updateUI() }
    }

    @objc private func serversChanged() {
        DispatchQueue.main.async {
            VPNManager.shared.prepare { _ in }
            self.reloadServers()
        }
    }

    @objc private func externalImport(_ note: Notification) {
        DispatchQueue.main.async { [weak self] in
            if let link = note.object as? String {
                self?.importLink(link)
            }
        }
    }

    @objc private func applicationDidBecomeActive() {
        reloadServers()
    }

    private func setupTable() {
        vpnSwitch.onTintColor = colorAccent
        vpnSwitch.addTarget(self, action: #selector(toggleVPN), for: .valueChanged)

        statusCell.textLabel?.text = "VPN"
        statusCell.selectionStyle = .none
        // iOS 12 прижимает текст .value1 вплотную к accessoryView, добавляем зазор.
        let switchGap: CGFloat = 12
        let switchSize = vpnSwitch.intrinsicContentSize
        let switchBox = UIView(frame: CGRect(x: 0, y: 0, width: switchSize.width + switchGap,
                                             height: switchSize.height))
        vpnSwitch.frame = CGRect(origin: CGPoint(x: switchGap, y: 0), size: switchSize)
        switchBox.addSubview(vpnSwitch)
        statusCell.accessoryView = switchBox

        pingCell.textLabel?.text = "Проверить пинг"

        rxCell.textLabel?.text = "Получено"
        rxCell.selectionStyle = .none

        txCell.textLabel?.text = "Отправлено"
        txCell.selectionStyle = .none

        for cell in [statusCell, pingCell, rxCell, txCell] {
            cell.backgroundColor = colorCardBg
            cell.textLabel?.textColor = colorText
            cell.detailTextLabel?.textColor = colorSubtext
        }
        updateTraffic()

        tableView.frame = view.bounds
        tableView.backgroundColor = colorBg
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.dataSource = self
        tableView.delegate = self
        view.addSubview(tableView)
        tableView.addGestureRecognizer(UILongPressGestureRecognizer(
            target: self, action: #selector(handleLongPress(_:))))
    }

    private func setupBarButtons() {
        let settings = UIBarButtonItem(title: "Устройство", style: .plain,
                                       target: self, action: #selector(openDeviceSettings))
        navigationItem.leftBarButtonItem = settings
        let add = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addServerTapped))
        navigationItem.rightBarButtonItem = add
    }

    private func reloadServers() {
        servers = ServerStore.shared.servers
        updateUI()
    }

    private func updateUI() {
        updateConnectionStatus()
        tableView.reloadData()
    }

    private func updateConnectionStatus() {
        let state = VPNManager.shared.status
        var footer: String? = nil
        switch state {
        case .connected:
            statusCell.detailTextLabel?.text = "Подключено"
            pendingStartAt = nil
        case .connecting:
            statusCell.detailTextLabel?.text = "Подключение…"
        case .off:
            statusCell.detailTextLabel?.text = "Не подключено"
            let reason = ServerStore.shared.lastTunnelIssue ?? stoppedStatusText()
            if reason != "Отключено" { footer = reason }
        }
        vpnSwitch.setOn(state != .off || busy || pendingStartAt != nil, animated: true)
        vpnSwitch.isEnabled = !busy && ServerStore.shared.selected != nil
        if footer != footerText {
            footerText = footer
            tableView.reloadData()
        }

        if state == .off {
            if manualStopPending {
                manualStopPending = false
                pendingStartAt = nil
            } else if lastObservedVPNState == .connected ||
                        (pendingStartAt.map { ProcessInfo.processInfo.systemUptime - $0 >= 2.0 } ?? false) {
                pendingStartAt = nil
                let message = ServerStore.shared.lastTunnelIssue ?? stoppedStatusText()
                showAlert(title: "VPN остановился", message: message)
            }
        }
        lastObservedVPNState = state
    }

    private func stoppedStatusText() -> String {
        switch ServerStore.shared.lastTunnelPhase ?? "" {
        case "request", "request-sent": return "Запуск VPN запрошен, ответа от расширения нет"
        case "provider-started": return "Расширение VPN завершилось при запуске"
        case "network-settings": return "Расширение остановилось при настройке сети"
        case "xray-start": return "Расширение остановилось при запуске Xray"
        case "tun-stack-start": return "Расширение остановилось при запуске сетевого стека"
        case "running": return "Расширение VPN завершилось без сообщения об ошибке"
        default: return "Отключено"
        }
    }

    private func updateTraffic() {
        let fmt: (Int64) -> String = { bytes in
            switch bytes {
            case ..<1024: return "\(bytes) Б"
            case ..<(1024 * 1024): return String(format: "%.1f КБ", Double(bytes) / 1024)
            case ..<(1024 * 1024 * 1024): return String(format: "%.1f МБ", Double(bytes) / (1024 * 1024))
            default: return String(format: "%.2f ГБ", Double(bytes) / (1024 * 1024 * 1024))
            }
        }
        rxCell.detailTextLabel?.text = fmt(ServerStore.shared.bytesIn)
        txCell.detailTextLabel?.text = fmt(ServerStore.shared.bytesOut)
    }

    @objc private func toggleVPN() {
        if VPNManager.shared.status != .off {
            manualStopPending = true
            pendingStartAt = nil
            VPNManager.shared.disconnect()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.updateUI() }
            return
        }
        guard let selected = ServerStore.shared.selected else {
            vpnSwitch.setOn(false, animated: true)
            showAlert(title: "Нет сервера", message: "Сначала добавьте и выберите сервер")
            return
        }
        if selected.isDummyInfoEntry {
            vpnSwitch.setOn(false, animated: true)
            showAlert(title: "Информационная строка", message: "Это заголовок подписки, выберите реальный сервер ниже")
            return
        }
        if let reason = selected.unsupportedReason {
            vpnSwitch.setOn(false, animated: true)
            showAlert(title: "Конфигурация не поддерживается", message: reason)
            return
        }
        manualStopPending = false
        pendingStartAt = nil
        busy = true
        vpnSwitch.isEnabled = false
        VPNManager.shared.connect { [weak self] error in
            DispatchQueue.main.async {
                self?.busy = false
                if let error = error {
                    self?.pendingStartAt = nil
                    self?.showAlert(title: "Ошибка", message: error.localizedDescription)
                } else if VPNManager.shared.status != .connected {
                    self?.pendingStartAt = ProcessInfo.processInfo.systemUptime
                }
                self?.updateUI()
            }
        }
    }

    @objc private func pingSelectedServer() {
        guard let profile = ServerStore.shared.selected,
              !profile.isDummyInfoEntry,
              let rawPort = UInt16(exactly: profile.port),
              let port = NWEndpoint.Port(rawValue: rawPort) else {
            pingCell.detailTextLabel?.text = "—"
            return
        }
        cancelPing()
        pingIdentifier += 1
        let identifier = pingIdentifier
        pingStartedAt = ProcessInfo.processInfo.systemUptime
        pingCell.detailTextLabel?.text = "Проверка…"

        let timeout = DispatchWorkItem { [weak self] in
            self?.finishPing(identifier: identifier, result: "Тайм-аут")
        }
        pingTimeout = timeout

        if VPNManager.shared.measureServerViaTunnel(host: VlessProfile.cleanHost(profile.address), port: profile.port, completion: { [weak self] ms in
            if let ms = ms {
                self?.finishPing(identifier: identifier, result: "\(ms) мс")
            } else {
                self?.finishPing(identifier: identifier, result: "Нет ответа")
            }
        }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.5, execute: timeout)
            return
        }

        let connection = NWConnection(host: NWEndpoint.Host(VlessProfile.cleanHost(profile.address)), port: port, using: .tcp)
        pingConnection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self = self else { return }
                let milliseconds = max(1, Int(((ProcessInfo.processInfo.systemUptime - self.pingStartedAt) * 1000).rounded()))
                DispatchQueue.main.async { self.finishPing(identifier: identifier, result: "\(milliseconds) мс") }
            case .failed:
                DispatchQueue.main.async { [weak self] in
                    self?.finishPing(identifier: identifier, result: "Нет ответа")
                }
            default:
                break
            }
        }
        connection.start(queue: DispatchQueue.global(qos: .utility))
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
    }

    private func finishPing(identifier: Int, result: String) {
        guard identifier == pingIdentifier else { return }
        pingIdentifier += 1
        pingTimeout?.cancel()
        pingTimeout = nil
        pingConnection?.stateUpdateHandler = nil
        pingConnection?.cancel()
        pingConnection = nil
        pingCell.detailTextLabel?.text = result
    }

    private func cancelPing() {
        pingIdentifier += 1
        pingTimeout?.cancel()
        pingTimeout = nil
        pingConnection?.stateUpdateHandler = nil
        pingConnection?.cancel()
        pingConnection = nil
    }

    @objc private func openScanner() {
        let vc = QRScannerViewController()
        vc.onResult = { [weak self] text in
            self?.importLink(text)
        }
        navigationController?.pushViewController(vc, animated: true)
    }

    @objc private func openSubscription() {
        navigationController?.pushViewController(SubscriptionViewController(), animated: true)
    }

    @objc private func openDeviceSettings() {
        navigationController?.pushViewController(DeviceSettingsViewController(), animated: true)
    }

    @objc private func addServerTapped() {
        let sheet = UIAlertController(title: "Добавить сервер", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "Сканировать QR-код", style: .default) { [weak self] _ in
            self?.openScanner()
        })
        sheet.addAction(UIAlertAction(title: "Добавить подписку", style: .default) { [weak self] _ in
            self?.openSubscription()
        })
        sheet.addAction(UIAlertAction(title: "Вставить ссылку из буфера", style: .default) { [weak self] _ in
            if let text = UIPasteboard.general.string {
                self?.importLink(text)
            } else {
                self?.showAlert(title: "Буфер пуст", message: nil)
            }
        })
        sheet.addAction(UIAlertAction(title: "Вручную", style: .default) { [weak self] _ in
            let nav = UINavigationController(rootViewController: AddServerViewController())
            self?.present(nav, animated: true, completion: nil)
        })
        sheet.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            if let barButton = navigationItem.rightBarButtonItem {
                popover.barButtonItem = barButton
            } else {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
        }
        present(sheet, animated: true, completion: nil)
    }

    private func importLink(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            confirm(title: "Загрузить подписку?",
                    message: "Адрес: \(url.host ?? trimmed)\nДобавляйте только те ссылки, которым доверяете.",
                    action: "Загрузить") { [weak self] in
                self?.navigationController?.pushViewController(
                    SubscriptionViewController(subscriptionURL: trimmed, fetchOnAppear: true),
                    animated: true
                )
            }
            return
        }

        let profiles = VlessProfile.parseSubscription(trimmed)
        guard !profiles.isEmpty else {
            showAlert(title: "Некорректная ссылка", message: "Ожидается vless://, подписка или конфиг")
            return
        }
        var lines = profiles.prefix(3).map { profile -> String in
            let risk = profile.riskLabel.map { " — ⚠️ \($0)" } ?? ""
            return "\(profile.name)\n\(profile.hostLabel)\(risk)"
        }
        if profiles.count > 3 { lines.append("и ещё \(profiles.count - 3)") }
        let risky = profiles.filter { $0.riskLabel != nil }.count
        if risky > 0 {
            lines.append("Небезопасных профилей: \(risky). Трафик и UUID могут перехватить.")
        }
        confirm(title: "Добавить серверы?", message: lines.joined(separator: "\n\n"),
                action: "Добавить") { [weak self] in
            let imported = ServerStore.shared.add(contentsOf: profiles)
            VPNManager.shared.prepare { _ in }
            self?.reloadServers()
            self?.showAlert(title: "Готово", message: "Импортировано серверов: \(imported)")
        }
    }

    private func confirm(title: String, message: String, action: String,
                         handler: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in handler() })
        topController.present(alert, animated: true, completion: nil)
    }

    private var topController: UIViewController {
        var top: UIViewController = navigationController ?? self
        while let next = top.presentedViewController { top = next }
        return top
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let point = gesture.location(in: tableView)
        guard let indexPath = tableView.indexPathForRow(at: point), indexPath.section == 2,
              servers.indices.contains(indexPath.row) else { return }
        let link = servers[indexPath.row].url
        let activity = UIActivityViewController(activityItems: [link], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            if let cell = tableView.cellForRow(at: indexPath) {
                popover.sourceView = cell
                popover.sourceRect = cell.bounds
            } else {
                popover.sourceView = tableView
                popover.sourceRect = CGRect(origin: point, size: CGSize(width: 1, height: 1))
            }
        }
        present(activity, animated: true, completion: nil)
    }

    @objc private func refreshSubscriptions() {
        guard !refreshingSubscriptions else { return }
        refreshingSubscriptions = true
        tableView.reloadData()
        SubscriptionViewController.refreshAll { [weak self] report in
            guard let strongSelf = self else { return }
            strongSelf.refreshingSubscriptions = false
            NotificationCenter.default.post(name: Notification.Name("serversChanged"), object: nil)
            strongSelf.showAlert(title: "Подписки", message: report)
        }
    }

    private func showAlert(title: String, message: String?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        topController.present(alert, animated: true, completion: nil)
    }
}

extension MainViewController: UITableViewDataSource, UITableViewDelegate {

    func numberOfSections(in tableView: UITableView) -> Int { return 4 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return [1, 3, servers.count, 1][section]
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 1 { return "Соединение" }
        return section == 2 && !servers.isEmpty ? "Серверы" : nil
    }

    // Кнопка «Обновить» справа в заголовке «Серверы».
    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard let header = view as? UITableViewHeaderFooterView else { return }
        let tag = 7001
        header.contentView.viewWithTag(tag)?.removeFromSuperview()
        guard section == 2, !servers.isEmpty, !ServerStore.shared.subscriptions.isEmpty else { return }

        let button = UIButton(type: .system)
        button.tag = tag
        button.setTitle(refreshingSubscriptions ? "Обновление…" : "Обновить", for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 13)
        button.isEnabled = !refreshingSubscriptions
        button.addTarget(self, action: #selector(refreshSubscriptions), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        header.contentView.addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: header.contentView.layoutMarginsGuide.trailingAnchor),
            button.lastBaselineAnchor.constraint(equalTo: header.contentView.bottomAnchor, constant: -8)
        ])
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 { return footerText }
        return section == 3 && servers.isEmpty ? "Добавьте ссылку, QR-код или подписку." : nil
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        return indexPath.section == 2
    }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 { return statusCell }
        if indexPath.section == 1 { return [pingCell, rxCell, txCell][indexPath.row] }
        if indexPath.section == 3 {
            let add = UITableViewCell(style: .default, reuseIdentifier: nil)
            add.backgroundColor = colorCardBg
            add.textLabel?.text = "Добавить сервер…"
            add.textLabel?.textColor = colorAccent
            return add
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "server")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "server")
        let profile = servers[indexPath.row]

        cell.backgroundColor = colorCardBg
        cell.textLabel?.text = profile.name
        cell.textLabel?.textColor = (profile.isUnsupportedTransport || profile.isDummyInfoEntry) ? colorSubtext : colorText
        cell.textLabel?.font = UIFont.systemFont(ofSize: 17)

        var detail = profile.hostLabel
        if profile.security != "none" { detail += ", \(profile.security.capitalized)" }
        if profile.network != "tcp" { detail += ", \(profile.network)" }
        if profile.isUnsupportedTransport { detail += " (не поддерживается)" }
        if !profile.isDummyInfoEntry, let risk = profile.riskLabel { detail += " ⚠️ \(risk)" }
        cell.detailTextLabel?.text = detail
        cell.detailTextLabel?.textColor = colorSubtext
        cell.detailTextLabel?.font = UIFont.systemFont(ofSize: 12)

        cell.accessoryType = indexPath.row == ServerStore.shared.selectedIndex ? .checkmark : .none
        cell.tintColor = colorAccent
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 3 { addServerTapped() }
        if indexPath.section == 1 && indexPath.row == 0 { pingSelectedServer() }
        guard indexPath.section == 2 else { return }
        let profile = servers[indexPath.row]
        if profile.isDummyInfoEntry {
            showAlert(title: "Информационная строка", message: "Это заголовок подписки, выберите реальный сервер ниже")
            return
        }
        if let reason = profile.unsupportedReason {
            showAlert(title: "Конфигурация не поддерживается", message: reason)
            return
        }
        let previousIndex = ServerStore.shared.selectedIndex
        let wasSelected = previousIndex == indexPath.row

        if VPNManager.shared.status != .off && !wasSelected {
            let alert = UIAlertController(title: "Переподключить?",
                                          message: "Переключить активный VPN на выбранный сервер?",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Да", style: .default) { [weak self] _ in
                ServerStore.shared.select(at: indexPath.row)
                self?.updateUI()
                VPNManager.shared.reconnect { error in
                    DispatchQueue.main.async {
                        if let error = error {
                            self?.showAlert(title: "Ошибка", message: error.localizedDescription)
                        }
                        self?.updateUI()
                        self?.pingSelectedServer()
                    }
                }
            })
            alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            present(alert, animated: true, completion: nil)
            return
        }

        ServerStore.shared.select(at: indexPath.row)
        VPNManager.shared.prepare { _ in }
        updateUI()
        pingSelectedServer()
    }

    func tableView(_ tableView: UITableView,
                   commit editingStyle: UITableViewCell.EditingStyle,
                   forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        let removingActive = (indexPath.row == ServerStore.shared.selectedIndex) && (VPNManager.shared.status != .off)
        ServerStore.shared.remove(at: indexPath.row)
        if removingActive {
            manualStopPending = true
            VPNManager.shared.disconnect()
        } else {
            VPNManager.shared.prepare { _ in }
        }
        reloadServers()
    }
}
