import UIKit

/// Загрузка списка серверов по ссылке-подписке с потоковым ограничением размера ответа.
class SubscriptionViewController: UIViewController {

    // У некоторых провайдеров длинные подписки; ответ всё равно читается
    // потоково и жёстко ограничен, а YAML/JSON дополнительно имеют свои лимиты.
    private static let maxSubscriptionBytes = 8 * 1024 * 1024 // 8 MiB

    private let initialURL: String?
    private let fetchOnAppear: Bool
    private var didAutoFetch = false
    private var loadedURL: String?
    private var activeLoader: SubscriptionBoundedLoader?

    private let urlField = UITextField()
    private let spinner: UIActivityIndicatorView = {
        if #available(iOS 13.0, *) { return UIActivityIndicatorView(style: .medium) }
        return UIActivityIndicatorView(style: .gray)
    }()
    private let hintLabel = UILabel()

    init(subscriptionURL: String? = nil, fetchOnAppear: Bool = false) {
        initialURL = subscriptionURL
        self.fetchOnAppear = fetchOnAppear
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        initialURL = nil
        fetchOnAppear = false
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = colorBg
        title = "Подписка"
        setupUI()
        urlField.text = initialURL
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard fetchOnAppear, !didAutoFetch else { return }
        didAutoFetch = true
        fetchSubscription()
    }

    private func setupUI() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        urlField.keyboardType = .URL
        urlField.autocorrectionType = .no
        urlField.autocapitalizationType = .none
        urlField.clearButtonMode = .whileEditing
        urlField.font = UIFont.systemFont(ofSize: 15)
        styleInputField(urlField, placeholder: "https://…/sub")
        urlField.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let button = UIButton(type: .system)
        button.setTitle("Загрузить и добавить", for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.titleLabel?.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        button.backgroundColor = colorAccent
        button.layer.cornerRadius = 8
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addTarget(self, action: #selector(fetchSubscription), for: .touchUpInside)

        spinner.hidesWhenStopped = true

        hintLabel.numberOfLines = 0
        hintLabel.font = UIFont.systemFont(ofSize: 12)
        hintLabel.textColor = colorSubtext
        hintLabel.text = "Поддерживаются https:// подписки (VLESS, Clash/Mihomo YAML, JSON и base64). Если провайдер требует привязку по HWID, включите её в разделе «Устройство» (передаются X-HWID, ОС и модель)."

        stack.addArrangedSubview(urlField)
        stack.addArrangedSubview(button)
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(hintLabel)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])
    }

    fileprivate static func isLocalNetworkHost(_ rawHost: String) -> Bool {
        let host = VlessProfile.cleanHost(rawHost).lowercased()
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        var addr4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            if (ip & 0xFF00_0000) == 0x7F00_0000 { return true }
            if (ip & 0xFF00_0000) == 0x0A00_0000 { return true }
            if (ip & 0xFFF0_0000) == 0xAC10_0000 { return true }
            if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return true }
            if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return true }
        }
        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let first = withUnsafeBytes(of: addr6) { $0[0] }
            let second = withUnsafeBytes(of: addr6) { $0[1] }
            if (first & 0xFE) == 0xFC { return true }
            if first == 0xFE && (second & 0xC0) == 0x80 { return true }
        }
        return false
    }

    private static func makeRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("Happ/6.6.0/ios", forHTTPHeaderField: "User-Agent")
        request.setValue("text/plain, application/yaml, text/yaml, application/json, */*",
                         forHTTPHeaderField: "Accept")
        if ServerStore.shared.sendsHWID && url.scheme?.lowercased() == "https" {
            request.setValue(ServerStore.shared.hwid, forHTTPHeaderField: "X-HWID")
            request.setValue("iOS", forHTTPHeaderField: "X-Device-OS")
            request.setValue(DeviceInfo.operatingSystemVersion, forHTTPHeaderField: "X-Ver-OS")
            request.setValue(DeviceInfo.modelName, forHTTPHeaderField: "X-Device-Model")
        }
        return request
    }

    /// Обновляет все сохранённые подписки параллельно, с короткими таймаутами.
    /// onApplied вызывается после каждой, completion после всех; оба на главном потоке.
    static func refreshAll(onApplied: @escaping () -> Void,
                           completion: @escaping (String) -> Void) {
        let links = ServerStore.shared.subscriptions
        var report = [String](repeating: "", count: links.count)
        let group = DispatchGroup()
        for (index, link) in links.enumerated() {
            guard let url = URL(string: link), isAllowedSubscriptionURL(url) else { continue }
            var request = makeRequest(url)
            request.timeoutInterval = 10
            let loader = SubscriptionBoundedLoader(maxBytes: maxSubscriptionBytes)
            group.enter()
            // Замыкание удерживает loader до ответа.
            loader.start(request: request, resourceTimeout: 15) { data, response, error in
                DispatchQueue.main.async {
                    _ = loader
                    // Подписку могли удалить, пока шёл запрос: не возвращаем её.
                    var line = "удалена"
                    if ServerStore.shared.subscriptions.contains(link) {
                        line = apply(link, data: data, response: response, error: error)
                        onApplied()
                    }
                    report[index] = "\(url.host ?? link): \(line)"
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            completion(report.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
    }

    fileprivate static func isAllowedSubscriptionURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else { return false }
        return scheme == "https" || (scheme == "http" && isLocalNetworkHost(host))
    }

    /// При любой ошибке старый список остаётся.
    private static func apply(_ link: String, data: Data?, response: HTTPURLResponse?,
                              error: Error?) -> String {
        if let error = error { return error.localizedDescription }
        if let code = response?.statusCode, !(200..<300).contains(code) { return "ошибка HTTP \(code)" }
        guard let data = data, let body = String(data: data, encoding: .utf8) else {
            return "не удалось прочитать ответ"
        }
        let profiles = VlessProfile.parseSubscription(body.replacingOccurrences(of: "\u{feff}", with: ""))
        guard !profiles.isEmpty else { return "серверы не найдены" }
        if profiles.allSatisfy({ VlessProfile.cleanHost($0.address) == "0.0.0.0" }) {
            return profiles.map { $0.name }.joined(separator: ", ")
        }
        // Новые небезопасные профили без подтверждения не добавляем.
        let known = Set(ServerStore.shared.servers.map { $0.dedupKey })
        let accepted = profiles.filter {
            $0.riskLabel == nil || $0.isDummyInfoEntry || known.contains($0.dedupKey)
        }
        guard !accepted.isEmpty else { return "только небезопасные профили, список не изменён" }
        let count = ServerStore.shared.replaceSubscription(link, with: accepted)
        var result = "серверов: \(count)"
        if accepted.count < profiles.count {
            result += ", пропущено небезопасных: \(profiles.count - accepted.count)"
        }
        return result
    }

    @objc private func fetchSubscription() {
        let raw = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else {
            alert("Введите корректный https:// URL подписки")
            return
        }
        guard scheme == "https" || scheme == "http" else {
            alert("Поддерживаются только ссылки https:// (или http:// в локальной сети)")
            return
        }
        if scheme == "http" && !SubscriptionViewController.isLocalNetworkHost(host) {
            alert("Незашифрованный HTTP для внешних серверов заблокирован политикой безопасности iOS (ATS). Используйте https:// ссылку.")
            return
        }

        activeLoader?.cancel()
        spinner.startAnimating()
        loadedURL = raw

        let request = SubscriptionViewController.makeRequest(url)
        let loader = SubscriptionBoundedLoader(maxBytes: SubscriptionViewController.maxSubscriptionBytes)
        activeLoader = loader
        loader.start(request: request) { [weak self] data, httpResponse, error in
            DispatchQueue.main.async { [weak self] in
                guard let strongSelf = self else { return }
                strongSelf.activeLoader = nil
                strongSelf.spinner.stopAnimating()

                if let error = error {
                    strongSelf.alert(error.localizedDescription)
                    return
                }
                if let httpResponse = httpResponse,
                   !(200..<300).contains(httpResponse.statusCode) {
                    strongSelf.alert("Сервер подписки вернул HTTP \(httpResponse.statusCode)")
                    return
                }
                guard let responseData = data,
                      let body = String(data: responseData, encoding: .utf8) else {
                    strongSelf.alert("Не удалось прочитать текст подписки (ожидается UTF-8)")
                    return
                }
                let profiles = VlessProfile.parseSubscription(body.replacingOccurrences(of: "\u{feff}", with: ""))
                guard !profiles.isEmpty else {
                    let contentType = httpResponse?.allHeaderFields.first(where: {
                        String(describing: $0.key).caseInsensitiveCompare("Content-Type") == .orderedSame
                    }).map { String(describing: $0.value) } ?? "неизвестный формат"
                    let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"
                    let outline = VlessProfile.jsonSubscriptionOutline(body).map { "\n\($0)" } ?? ""
                    strongSelf.alert("Vertex \(appVersion): ответ \(contentType), профили VLESS не найдены.\(outline)")
                    return
                }
                // Вместо серверов провайдер может прислать заглушку 0.0.0.0 с текстом отказа.
                if profiles.allSatisfy({ VlessProfile.cleanHost($0.address) == "0.0.0.0" }) {
                    var message = "Провайдер не выдал серверы:\n" + profiles.map { $0.name }.joined(separator: "\n")
                    if !ServerStore.shared.sendsHWID {
                        message += "\n\nОтправка HWID выключена. Включите её в разделе «Устройство» и загрузите подписку снова."
                    }
                    strongSelf.alert(message)
                    return
                }
                let risky = profiles.filter { $0.riskLabel != nil && !$0.isDummyInfoEntry }.count
                guard risky > 0 else {
                    strongSelf.save(profiles)
                    return
                }
                let question = UIAlertController(
                    title: "Небезопасные профили",
                    message: "Без шифрования или проверки сертификата: \(risky) из \(profiles.count). Трафик и UUID могут перехватить.",
                    preferredStyle: .alert)
                question.addAction(UIAlertAction(title: "Только безопасные", style: .default) { _ in
                    strongSelf.save(profiles.filter { $0.riskLabel == nil || $0.isDummyInfoEntry })
                })
                question.addAction(UIAlertAction(title: "Добавить все", style: .destructive) { _ in
                    strongSelf.save(profiles)
                })
                question.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                strongSelf.present(question, animated: true, completion: nil)
            }
        }
    }

    private func save(_ profiles: [VlessProfile]) {
        guard !profiles.isEmpty, let link = loadedURL else {
            alert("Нет серверов для добавления")
            return
        }
        let count = ServerStore.shared.replaceSubscription(link, with: profiles)
        NotificationCenter.default.post(name: Notification.Name("serversChanged"), object: nil)
        alert("Серверов из подписки: \(count)")
    }

    private func alert(_ message: String) {
        let alertController = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alertController.addAction(UIAlertAction(title: "OK", style: .default))
        present(alertController, animated: true, completion: nil)
    }
}

private final class SubscriptionBoundedLoader: NSObject, URLSessionDataDelegate {

    private let maxBytes: Int
    private var buffer = Data()
    private var httpResponse: HTTPURLResponse?
    private var overflowError: Error?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var completion: ((Data?, HTTPURLResponse?, Error?) -> Void)?

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
        super.init()
    }

    func start(request: URLRequest, resourceTimeout: TimeInterval = 40,
               completion: @escaping (Data?, HTTPURLResponse?, Error?) -> Void) {
        self.completion = completion
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = request.timeoutInterval
        cfg.timeoutIntervalForResource = resourceTimeout
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.session = s
        let t = s.dataTask(with: request)
        self.task = t
        t.resume()
    }

    func cancel() {
        completion = nil
        task?.cancel()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        httpResponse = response as? HTTPURLResponse
        let expected = response.expectedContentLength
        if expected > 0 && expected > Int64(maxBytes) {
            overflowError = NSError(
                domain: "VlessSub",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "Ответ подписки превышает лимит \(maxBytes / (1024 * 1024)) МБ"]
            )
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    /// При редиректе на другой хост (или с https на http) не передаём данные устройства.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        let original = task.originalRequest?.url
        guard let from = original, let target = next.url,
              let fromScheme = from.scheme?.lowercased(),
              let targetScheme = target.scheme?.lowercased(),
              let targetHost = target.host,
              targetScheme == "https" || (targetScheme == "http" && SubscriptionViewController.isLocalNetworkHost(targetHost)) else {
            completionHandler(nil)
            return
        }
        let fromLocal = from.host.map(SubscriptionViewController.isLocalNetworkHost) ?? false
        let targetLocal = SubscriptionViewController.isLocalNetworkHost(targetHost)
        let downgrade = fromScheme == "https" && targetScheme != "https"
        if downgrade || (targetLocal && !fromLocal) {
            completionHandler(nil)
            return
        }
        let otherHost = target.host?.lowercased() != from.host?.lowercased()
        if otherHost || downgrade {
            for header in ["X-HWID", "X-Device-OS", "X-Ver-OS", "X-Device-Model"] {
                next.setValue(nil, forHTTPHeaderField: header)
            }
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if buffer.count + data.count > maxBytes {
            overflowError = NSError(
                domain: "VlessSub",
                code: 413,
                userInfo: [NSLocalizedDescriptionKey: "Ответ подписки превышает лимит \(maxBytes / (1024 * 1024)) МБ"]
            )
            dataTask.cancel()
            return
        }
        buffer.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let cb = completion
        completion = nil
        session.finishTasksAndInvalidate()
        if let overflow = overflowError {
            cb?(nil, httpResponse, overflow)
            return
        }
        if let error = error {
            cb?(nil, httpResponse, error)
            return
        }
        cb?(buffer, httpResponse, nil)
    }
}
