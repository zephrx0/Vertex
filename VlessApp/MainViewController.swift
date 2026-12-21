import UIKit
import NetworkExtension
import Network

let colorBg = UIColor.groupTableViewBackground
let colorAccent = UIColor(red: 0, green: 122/255, blue: 1, alpha: 1)
let colorText = UIColor.darkText

/// Главный экран: статус, кнопка подключения, список серверов,
/// добавление по QR / ссылке / подписке / вручную.
class MainViewController: UIViewController {

    private let statusLabel = UILabel()
    private let trafficLabel = UILabel()
    private let connectButton = UIButton(type: .system)
    private let pingButton = UIButton(type: .system)
    private let pingLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .grouped)
    private let emptyLabel = UILabel()

    private var servers: [VlessProfile] = []
    private var refreshTimer: Timer?
    private var pingConnection: NWConnection?
    private var pingTimeout: DispatchWorkItem?
    private var pingIdentifier = 0
    private var pingStartedAt: TimeInterval = 0
    private var pendingStartAt: TimeInterval?
    private var manualStopPending = false
    private var lastObservedVPNState: VPNManager.State = .off

    // MARK: - Жизненный цикл

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = colorBg
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        title = appVersion.isEmpty ? "Vertex" : "Vertex \(appVersion)"
        setupHeader()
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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadServers()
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
        DispatchQueue.main.async { [weak self] in self?.reloadServers() }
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

    // MARK: - Интерфейс

    private func setupHeader() {
        view.backgroundColor = colorBg
        let compactScreen = UIScreen.main.bounds.height <= 568
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 2
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.textColor = colorText
        statusLabel.font = UIFont.systemFont(ofSize: compactScreen ? 14 : 16, weight: .medium)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        trafficLabel.textAlignment = .center
        trafficLabel.textColor = UIColor.gray
        trafficLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        trafficLabel.translatesAutoresizingMaskIntoConstraints = false

        connectButton.setTitle("Подключить", for: .normal)
        connectButton.setTitleColor(.white, for: .normal)
        connectButton.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        connectButton.backgroundColor = colorAccent
        connectButton.layer.cornerRadius = 8
        connectButton.translatesAutoresizingMaskIntoConstraints = false
        connectButton.addTarget(self, action: #selector(toggleVPN), for: .touchUpInside)

        pingButton.setTitle("Проверить пинг", for: .normal)
        pingButton.titleLabel?.font = UIFont.systemFont(ofSize: 14)
        pingButton.addTarget(self, action: #selector(pingSelectedServer), for: .touchUpInside)
        pingButton.translatesAutoresizingMaskIntoConstraints = false
        pingLabel.text = "Пинг: —"
        pingLabel.textColor = UIColor.gray
        pingLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        pingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        pingLabel.translatesAutoresizingMaskIntoConstraints = false

        let pingRow = UIStackView(arrangedSubviews: [pingButton, pingLabel])
        pingRow.axis = .horizontal
        pingRow.alignment = .center
        pingRow.spacing = 8
        pingRow.translatesAutoresizingMaskIntoConstraints = false

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.backgroundColor = colorBg
        let controlsStack = UIStackView(arrangedSubviews: [statusLabel, connectButton, pingRow, trafficLabel])
        controlsStack.axis = .vertical
        controlsStack.alignment = .center
        controlsStack.distribution = .fill
        controlsStack.spacing = 3
        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(controlsStack)

        view.addSubview(header)
        view.addSubview(tableView)
        tableView.backgroundColor = colorBg
        tableView.separatorColor = UIColor(white: 0.8, alpha: 1)
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: compactScreen ? 168 : 180),

            controlsStack.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
            controlsStack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            controlsStack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),

            statusLabel.widthAnchor.constraint(equalTo: controlsStack.widthAnchor),
            connectButton.widthAnchor.constraint(equalToConstant: 160),
            connectButton.heightAnchor.constraint(equalToConstant: 44),
            pingRow.heightAnchor.constraint(equalToConstant: 28),
            trafficLabel.widthAnchor.constraint(equalTo: controlsStack.widthAnchor),

            tableView.topAnchor.constraint(equalTo: header.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupTable() {
        tableView.dataSource = self
        tableView.delegate = self

        emptyLabel.text = "Нет серверов\nДобавьте ссылку, QR-код или подписку"
        emptyLabel.numberOfLines = 0
        emptyLabel.textAlignment = .center
        emptyLabel.textColor = UIColor.gray
        emptyLabel.font = UIFont.systemFont(ofSize: 15)
        emptyLabel.frame = CGRect(x: 0, y: 40, width: UIScreen.main.bounds.width, height: 80)
        tableView.tableFooterView = emptyLabel

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        tableView.addGestureRecognizer(longPress)
    }

    private func setupBarButtons() {
        let settings = UIBarButtonItem(title: "HWID", style: .plain,
                                       target: self, action: #selector(openDeviceSettings))
        navigationItem.leftBarButtonItem = settings
        let add = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addServerTapped))
        navigationItem.rightBarButtonItem = add
    }

    // MARK: - Данные

    private func reloadServers() {
        servers = ServerStore.shared.servers
        emptyLabel.isHidden = !servers.isEmpty
        tableView.reloadData()
        updateUI()
    }

    private func updateUI() {
        updateConnectionStatus()
        tableView.reloadData()
    }

    private func updateConnectionStatus() {
        let state = VPNManager.shared.status
        switch state {
        case .connected:
            let serverName = ServerStore.shared.selected?.name ?? ""
            statusLabel.text = "Подключено · \(serverName)"
            connectButton.setTitle("Отключить", for: .normal)
            connectButton.backgroundColor = UIColor(red: 1, green: 59/255, blue: 48/255, alpha: 1)
            pendingStartAt = nil
        case .connecting:
            statusLabel.text = "Подключение…"
            connectButton.setTitle("Подключение…", for: .normal)
            connectButton.backgroundColor = UIColor.gray
        case .off:
            if let issue = ServerStore.shared.lastTunnelIssue {
                statusLabel.text = issue
            } else {
                statusLabel.text = servers.isEmpty ? "Добавьте сервер или подписку" : stoppedStatusText()
            }
            connectButton.setTitle("Подключить", for: .normal)
            connectButton.backgroundColor = servers.isEmpty ? UIColor.gray : colorAccent
        }
        connectButton.isEnabled = state != .off || !servers.isEmpty
        pingButton.isEnabled = ServerStore.shared.selected != nil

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
            default: return String(format: "%.1f МБ", Double(bytes) / (1024 * 1024))
            }
        }
        trafficLabel.text = "↓ \(fmt(ServerStore.shared.bytesIn))   ↑ \(fmt(ServerStore.shared.bytesOut))"
    }

    // MARK: - Действия

    @objc private func toggleVPN() {
        if VPNManager.shared.status != .off {
            manualStopPending = true
            pendingStartAt = nil
            VPNManager.shared.disconnect()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.updateUI() }
            return
        }
        guard ServerStore.shared.selected != nil else {
            showAlert(title: "Нет сервера", message: "Сначала добавьте и выберите сервер")
            return
        }
        manualStopPending = false
        pendingStartAt = nil
        connectButton.isEnabled = false
        VPNManager.shared.connect { [weak self] error in
            DispatchQueue.main.async {
                self?.connectButton.isEnabled = true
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
              let rawPort = UInt16(exactly: profile.port),
              let port = NWEndpoint.Port(rawValue: rawPort) else { return }
        cancelPing()
        pingIdentifier += 1
        let identifier = pingIdentifier
        pingStartedAt = ProcessInfo.processInfo.systemUptime
        pingLabel.text = "Пинг: …"
        pingButton.isEnabled = false

        let connection = NWConnection(host: NWEndpoint.Host(profile.address), port: port, using: .tcp)
        pingConnection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard let self = self else { return }
                let milliseconds = Int(((ProcessInfo.processInfo.systemUptime - self.pingStartedAt) * 1000).rounded())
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

        let timeout = DispatchWorkItem { [weak self] in
            self?.finishPing(identifier: identifier, result: "Тайм-аут")
        }
        pingTimeout = timeout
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
        pingLabel.text = "Пинг: \(result)"
        pingButton.isEnabled = ServerStore.shared.selected != nil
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
        present(sheet, animated: true, completion: nil)
    }

    private func importLink(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            navigationController?.pushViewController(
                SubscriptionViewController(subscriptionURL: trimmed, fetchOnAppear: true),
                animated: true
            )
            return
        }

        let candidates = text.components(separatedBy: CharacterSet.whitespacesAndNewlines)
        var imported = 0
        for candidate in candidates where candidate.lowercased().hasPrefix("vless://") {
            if let profile = VlessParser.parse(candidate), ServerStore.shared.add(profile) {
                imported += 1
            }
        }
        reloadServers()
        if imported > 0 {
            showAlert(title: "Готово", message: "Импортировано серверов: \(imported)")
        } else {
            showAlert(title: "Некорректная ссылка", message: "Ожидается vless://…")
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let point = gesture.location(in: tableView)
        guard let indexPath = tableView.indexPathForRow(at: point),
              servers.indices.contains(indexPath.row) else { return }
        let link = servers[indexPath.row].url
        let activity = UIActivityViewController(activityItems: [link], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = view
        present(activity, animated: true, completion: nil)
    }

    private func confirmReconnect(completion: @escaping () -> Void) {
        let alert = UIAlertController(title: "Переподключить?",
                                      message: "Выбран другой сервер",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Да", style: .default) { _ in completion() })
        alert.addAction(UIAlertAction(title: "Позже", style: .cancel))
        present(alert, animated: true, completion: nil)
    }

    private func showAlert(title: String, message: String?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true, completion: nil)
    }
}

// MARK: - UITableViewDataSource / Delegate

extension MainViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return servers.count
    }

    func tableView(_ tableView: UITableView,
                   cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "server")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "server")
        let profile = servers[indexPath.row]

        cell.backgroundColor = .white
        cell.textLabel?.text = profile.name
        cell.textLabel?.textColor = colorText
        cell.textLabel?.font = UIFont.systemFont(ofSize: 15, weight: .medium)

        var detail = profile.hostLabel
        if profile.security != "none" { detail += "  ·  \(profile.security.uppercased())" }
        if profile.network != "tcp" { detail += "  ·  \(profile.network)" }
        cell.detailTextLabel?.text = detail
        cell.detailTextLabel?.textColor = UIColor(white: 0.55, alpha: 1)
        cell.detailTextLabel?.font = UIFont.systemFont(ofSize: 12)

        cell.accessoryType = indexPath.row == ServerStore.shared.selectedIndex ? .checkmark : .none
        cell.tintColor = colorAccent
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let wasSelected = ServerStore.shared.selectedIndex == indexPath.row
        ServerStore.shared.select(at: indexPath.row)

        if VPNManager.shared.status != .off && !wasSelected {
            confirmReconnect { [weak self] in
                VPNManager.shared.reconnect { error in
                    DispatchQueue.main.async {
                        if let error = error {
                            self?.showAlert(title: "Ошибка", message: error.localizedDescription)
                        }
                        self?.updateUI()
                    }
                }
            }
        }
        updateUI()
        pingSelectedServer()
    }

    func tableView(_ tableView: UITableView,
                   commit editingStyle: UITableViewCell.EditingStyle,
                   forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else { return }
        ServerStore.shared.remove(at: indexPath.row)
        reloadServers()
    }
}
