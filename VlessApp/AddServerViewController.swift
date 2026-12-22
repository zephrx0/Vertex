import UIKit

class AddServerViewController: UIViewController, UITextFieldDelegate {

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()

    private var nameField: UITextField!
    private var hostField: UITextField!
    private var portField: UITextField!
    private var uuidField: UITextField!
    private var pathField: UITextField!
    private var sniField: UITextField!
    private var pbkField: UITextField!
    private var sidField: UITextField!
    private var flowField: UITextField!
    private var networkControl: UISegmentedControl!
    private var securityControl: UISegmentedControl!
    private var insecureSwitch: UISwitch!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = colorBg
        title = "Новый сервер"

        navigationItem.leftBarButtonItem =
            UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem =
            UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(save))

        setupForm()
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func keyboardWillChange(_ note: Notification) {
        guard let frameVal = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let kb = view.convert(frameVal.cgRectValue, from: nil)
        let overlap = max(0, view.bounds.maxY - kb.minY)
        let insets = UIEdgeInsets(top: 0, left: 0, bottom: overlap + 12, right: 0)
        scrollView.contentInset = insets
        scrollView.scrollIndicatorInsets = insets
    }

    @objc private func keyboardWillHide(_ note: Notification) {
        scrollView.contentInset = .zero
        scrollView.scrollIndicatorInsets = .zero
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func labeledField(_ titleText: String, keyboardType: UIKeyboardType = .default) -> UITextField {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = titleText
        label.font = UIFont.systemFont(ofSize: 12)
        label.textColor = colorSubtext
        label.translatesAutoresizingMaskIntoConstraints = false

        let field = UITextField()
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.keyboardType = keyboardType
        field.returnKeyType = .done
        field.delegate = self
        field.font = UIFont.systemFont(ofSize: 14)
        styleInputField(field)
        field.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(label)
        container.addSubview(field)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: container.topAnchor),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            field.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 4),
            field.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            field.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            field.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            field.heightAnchor.constraint(equalToConstant: 38)
        ])
        field.accessibilityLabel = titleText
        stackView.addArrangedSubview(container)
        return field
    }

    private func setupForm() {
        scrollView.keyboardDismissMode = .interactive
        scrollView.alwaysBounceVertical = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let tap = UITapGestureRecognizer(target: view, action: #selector(UIView.endEditing(_:)))
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)

        stackView.axis = .vertical
        stackView.spacing = 12
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
            stackView.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -20)
        ])

        nameField = labeledField("Название")
        hostField = labeledField("Адрес (домен или IP)", keyboardType: .URL)
        portField = labeledField("Порт (по умолчанию 443)", keyboardType: .numberPad)
        uuidField = labeledField("UUID", keyboardType: .asciiCapable)

        let netLabel = UILabel()
        netLabel.text = "Транспорт"
        netLabel.font = UIFont.systemFont(ofSize: 12)
        netLabel.textColor = colorSubtext
        networkControl = UISegmentedControl(items: ["tcp", "ws", "grpc"])
        networkControl.selectedSegmentIndex = 0
        if #available(iOS 13.0, *) {} else {
            networkControl.tintColor = colorAccent
        }
        stackView.addArrangedSubview(netLabel)
        stackView.addArrangedSubview(networkControl)

        pathField = labeledField("Path / gRPC serviceName (необязательно)", keyboardType: .URL)
        sniField = labeledField("SNI (для TLS/Reality)", keyboardType: .URL)
        pbkField = labeledField("Reality public key (pbk)", keyboardType: .asciiCapable)
        sidField = labeledField("Reality short id (sid)", keyboardType: .asciiCapable)
        flowField = labeledField("Flow (опц., например xtls-rprx-vision)", keyboardType: .asciiCapable)

        let secLabel = UILabel()
        secLabel.text = "Безопасность"
        secLabel.font = UIFont.systemFont(ofSize: 12)
        secLabel.textColor = colorSubtext
        securityControl = UISegmentedControl(items: ["none", "tls", "reality"])
        securityControl.selectedSegmentIndex = 1
        if #available(iOS 13.0, *) {} else {
            securityControl.tintColor = colorAccent
        }
        stackView.addArrangedSubview(secLabel)
        stackView.addArrangedSubview(securityControl)

        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let rowTitle = UILabel()
        rowTitle.text = "Разрешить самоподписанный TLS"
        rowTitle.font = UIFont.systemFont(ofSize: 13)
        rowTitle.textColor = colorText
        rowTitle.translatesAutoresizingMaskIntoConstraints = false
        insecureSwitch = UISwitch()
        insecureSwitch.onTintColor = colorAccent
        insecureSwitch.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(rowTitle)
        row.addSubview(insecureSwitch)
        NSLayoutConstraint.activate([
            rowTitle.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            rowTitle.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 4),
            rowTitle.trailingAnchor.constraint(lessThanOrEqualTo: insecureSwitch.leadingAnchor, constant: -8),
            insecureSwitch.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            insecureSwitch.trailingAnchor.constraint(equalTo: row.trailingAnchor)
        ])
        stackView.addArrangedSubview(row)
    }

    @objc private func cancel() {
        view.endEditing(true)
        dismiss(animated: true, completion: nil)
    }

    @objc private func save() {
        view.endEditing(true)
        let host = VlessProfile.cleanHost(hostField.text ?? "")
        let uuidRaw = (uuidField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let uuidCompact = uuidRaw.replacingOccurrences(of: "-", with: "").lowercased()
        let hexChars = CharacterSet(charactersIn: "0123456789abcdef")
        let portText = (portField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let port = portText.isEmpty ? 443 : (Int(portText) ?? -1)
        let pbk = emptyToNil(pbkField.text)

        guard !host.isEmpty else {
            showAlert("Укажите адрес сервера"); return
        }
        guard uuidCompact.count == 32,
              uuidCompact.rangeOfCharacter(from: hexChars.inverted) == nil else {
            showAlert("UUID должен состоять из 32 hex-символов"); return
        }
        guard port > 0 && port < 65536 else {
            showAlert("Некорректный порт"); return
        }
        if securityControl.selectedSegmentIndex == 2 {
            if networkControl.selectedSegmentIndex == 1 {
                showAlert("Reality не работает поверх WebSocket (выберите tcp или grpc)"); return
            }
            if pbk == nil {
                showAlert("Для Reality укажите public key"); return
            }
        }

        let networks = ["tcp", "ws", "grpc"]
        let securities = ["none", "tls", "reality"]
        let profile = VlessProfile(
            name: emptyToNil(nameField.text) ?? host,
            uuid: VlessProfile.canonicalUUID(uuidCompact),
            address: host,
            port: port,
            encryption: "none",
            network: networks[networkControl.selectedSegmentIndex],
            flow: emptyToNil(flowField.text),
            security: securities[securityControl.selectedSegmentIndex],
            sni: emptyToNil(sniField.text),
            fingerprint: nil,
            publicKey: pbk,
            shortId: emptyToNil(sidField.text),
            path: emptyToNil(pathField.text),
            allowInsecure: insecureSwitch.isOn
        )
        if let reason = profile.unsupportedReason {
            showAlert(reason); return
        }
        guard let risk = profile.riskLabel else {
            store(profile)
            return
        }
        let question = UIAlertController(
            title: "Небезопасный профиль",
            message: "Соединение \(risk). Трафик и UUID могут перехватить.",
            preferredStyle: .alert)
        question.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        question.addAction(UIAlertAction(title: "Всё равно сохранить", style: .destructive) { [weak self] _ in
            self?.store(profile)
        })
        present(question, animated: true, completion: nil)
    }

    private func store(_ profile: VlessProfile) {
        ServerStore.shared.add(profile)
        NotificationCenter.default.post(name: Notification.Name("serversChanged"), object: nil)
        dismiss(animated: true, completion: nil)
    }

    private func emptyToNil(_ text: String?) -> String? {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func showAlert(_ message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true, completion: nil)
    }
}
