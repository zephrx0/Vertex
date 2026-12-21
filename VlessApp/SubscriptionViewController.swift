import UIKit

/// Загрузка списка серверов по ссылке-подписке.
class SubscriptionViewController: UIViewController {

    private let initialURL: String?
    private let fetchOnAppear: Bool
    private var didAutoFetch = false

    private let urlField = UITextField()
    private let spinner = UIActivityIndicatorView(style: .gray)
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

        urlField.placeholder = "https://…/sub"
        urlField.borderStyle = .roundedRect
        urlField.keyboardType = .URL
        urlField.autocorrectionType = .no
        urlField.autocapitalizationType = .none
        urlField.font = UIFont.systemFont(ofSize: 15)
        urlField.backgroundColor = .white
        urlField.textColor = colorText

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
        hintLabel.textColor = .gray
        hintLabel.text = "Поддерживаются ссылки VLESS, подписки в формате Clash/Mihomo YAML или JSON, а также base64."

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

    @objc private func fetchSubscription() {
        let raw = (urlField.text ?? "").trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, let url = URL(string: raw), url.scheme != nil else {
            alert("Введите корректный URL"); return
        }

        spinner.startAnimating()
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.9"
        // Subscription panels choose their payload format from User-Agent.
        // Happ-compatible Xray subscriptions contain the JSON outbounds parsed below.
        request.setValue("Happ/6.6.0/ios", forHTTPHeaderField: "User-Agent")
        request.setValue("text/plain, application/yaml, text/yaml, application/json, */*",
                         forHTTPHeaderField: "Accept")
        if ServerStore.shared.sendsHWID {
            request.setValue(ServerStore.shared.hwid, forHTTPHeaderField: "X-HWID")
            request.setValue("iOS", forHTTPHeaderField: "X-Device-OS")
            request.setValue(DeviceInfo.operatingSystemVersion, forHTTPHeaderField: "X-Ver-OS")
            request.setValue(DeviceInfo.modelName, forHTTPHeaderField: "X-Device-Model")
        }

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async { [weak self] in
                guard let strongSelf = self else { return }
                strongSelf.spinner.stopAnimating()
                if error != nil || data == nil {
                    strongSelf.alert(error?.localizedDescription ?? "Не удалось загрузить подписку")
                    return
                }
                if let httpResponse = response as? HTTPURLResponse,
                   !(200..<300).contains(httpResponse.statusCode) {
                    strongSelf.alert("Сервер подписки вернул HTTP \(httpResponse.statusCode)")
                    return
                }
                guard let responseData = data,
                      let body = String(data: responseData, encoding: .utf8) else {
                    strongSelf.alert("Не удалось прочитать подписку")
                    return
                }
                let profiles = VlessProfile.parseSubscription(body.replacingOccurrences(of: "\u{feff}", with: ""))
                guard !profiles.isEmpty else {
                    let contentType = (response as? HTTPURLResponse)?.allHeaderFields.first(where: {
                        String(describing: $0.key).caseInsensitiveCompare("Content-Type") == .orderedSame
                    }).map { String(describing: $0.value) } ?? "неизвестный формат"
                    let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.9"
                    let outline = VlessProfile.jsonSubscriptionOutline(body).map { "\n\($0)" } ?? ""
                    strongSelf.alert("Vertex \(appVersion): ответ \(contentType), профили VLESS не найдены.\(outline)")
                    return
                }
                var added = 0
                for profile in profiles where ServerStore.shared.add(profile) {
                    added += 1
                }
                NotificationCenter.default.post(name: Notification.Name("serversChanged"), object: nil)
                let missingSecurity = profiles.filter { $0.security == "none" }.count
                var result = "Добавлено серверов: \(added)"
                if added < profiles.count { result += " (дубликатов пропущено: \(profiles.count - added))" }
                if missingSecurity > 0 {
                    result += "\n\nВ \(missingSecurity) профилях нет TLS/Reality-параметров в ответе подписки."
                }
                strongSelf.alert(result)
            }
        }.resume()
    }

    private func alert(_ message: String) {
        let alertController = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alertController.addAction(UIAlertAction(title: "OK", style: .default))
        present(alertController, animated: true, completion: nil)
    }
}
