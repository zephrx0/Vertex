import UIKit

/// Shows the persistent device ID used by subscription providers.
final class DeviceSettingsViewController: UIViewController {

    private let hwidLabel = UILabel()
    private let sendSwitch = UISwitch()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Устройство"
        view.backgroundColor = colorBg
        setupUI()
        hwidLabel.text = ServerStore.shared.hwid
        sendSwitch.isOn = ServerStore.shared.sendsHWID
    }

    private func setupUI() {
        let container = UIStackView()
        container.axis = .vertical
        container.spacing = 20
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)

        let titleLabel = UILabel()
        titleLabel.text = "HWID"
        titleLabel.textColor = colorText
        titleLabel.font = UIFont.systemFont(ofSize: 17, weight: .medium)

        let deviceLabel = UILabel()
        deviceLabel.text = "\(DeviceInfo.modelName) · iOS \(DeviceInfo.operatingSystemVersion)"
        deviceLabel.textColor = colorSubtext
        deviceLabel.font = UIFont.systemFont(ofSize: 13)
        deviceLabel.numberOfLines = 0

        // Только для чтения: метка не вызывает клавиатуру.
        hwidLabel.font = UIFont(name: "Menlo", size: 12) ?? UIFont.systemFont(ofSize: 12)
        hwidLabel.textColor = colorText
        hwidLabel.textAlignment = .center
        hwidLabel.adjustsFontSizeToFitWidth = true
        hwidLabel.minimumScaleFactor = 0.8
        hwidLabel.lineBreakMode = .byTruncatingMiddle
        hwidLabel.backgroundColor = colorFieldBg
        hwidLabel.layer.cornerRadius = 8
        hwidLabel.clipsToBounds = true
        hwidLabel.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let copyButton = UIButton(type: .system)
        copyButton.setTitle("Скопировать HWID", for: .normal)
        copyButton.setTitleColor(colorAccent, for: .normal)
        copyButton.contentHorizontalAlignment = .left
        copyButton.addTarget(self, action: #selector(copyHWID), for: .touchUpInside)

        let toggleRow = UIStackView()
        toggleRow.axis = .horizontal
        toggleRow.alignment = .center
        let toggleLabel = UILabel()
        toggleLabel.text = "Отправлять HWID в подписку"
        toggleLabel.textColor = colorText
        toggleLabel.font = UIFont.systemFont(ofSize: 15)
        sendSwitch.onTintColor = colorAccent
        sendSwitch.addTarget(self, action: #selector(toggleHWID), for: .valueChanged)
        toggleRow.addArrangedSubview(toggleLabel)
        toggleRow.addArrangedSubview(UIView())
        toggleRow.addArrangedSubview(sendSwitch)

        let hint = UILabel()
        hint.text = "Некоторые подписки используют HWID для привязки устройства. Идентификатор хранится на этом устройстве."
        hint.textColor = colorSubtext
        hint.font = UIFont.systemFont(ofSize: 12)
        hint.numberOfLines = 0

        container.addArrangedSubview(titleLabel)
        container.addArrangedSubview(deviceLabel)
        container.addArrangedSubview(hwidLabel)
        container.addArrangedSubview(copyButton)
        container.addArrangedSubview(toggleRow)
        container.addArrangedSubview(hint)

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])
        setupFooter()
    }

    /// Версия, номер сборки и ссылка на репозиторий внизу экрана.
    private func setupFooter() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"

        let versionLabel = UILabel()
        versionLabel.text = "Vertex \(version) (сборка \(build))"
        versionLabel.textColor = colorSubtext
        versionLabel.font = UIFont.systemFont(ofSize: 12)

        let githubButton = UIButton(type: .system)
        githubButton.setTitle("GitHub приложения", for: .normal)
        githubButton.setTitleColor(colorAccent, for: .normal)
        githubButton.titleLabel?.font = UIFont.systemFont(ofSize: 14)
        githubButton.addTarget(self, action: #selector(openGitHub), for: .touchUpInside)

        let footer = UIStackView(arrangedSubviews: [versionLabel, githubButton])
        footer.axis = .vertical
        footer.alignment = .center
        footer.spacing = 4
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)

        NSLayoutConstraint.activate([
            footer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
    }

    @objc private func openGitHub() {
        guard let url = URL(string: "https://github.com/zephrx0/Vertex") else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    @objc private func copyHWID() {
        UIPasteboard.general.string = ServerStore.shared.hwid
        let alert = UIAlertController(title: nil, message: "HWID скопирован", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true, completion: nil)
    }

    @objc private func toggleHWID() {
        ServerStore.shared.sendsHWID = sendSwitch.isOn
    }
}
