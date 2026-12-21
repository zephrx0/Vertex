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

        hwidLabel.textColor = UIColor(white: 0.65, alpha: 1)
        hwidLabel.font = UIFont(name: "Menlo", size: 13) ?? UIFont.systemFont(ofSize: 13)
        hwidLabel.numberOfLines = 0
        hwidLabel.lineBreakMode = .byCharWrapping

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
        toggleRow.addArrangedSubview(toggleLabel)
        toggleRow.addArrangedSubview(UIView())
        toggleRow.addArrangedSubview(sendSwitch)
        sendSwitch.addTarget(self, action: #selector(toggleHWID), for: .valueChanged)

        let hint = UILabel()
        hint.text = "Некоторые подписки используют HWID для привязки устройства. Идентификатор хранится на этом устройстве."
        hint.textColor = UIColor(white: 0.5, alpha: 1)
        hint.font = UIFont.systemFont(ofSize: 12)
        hint.numberOfLines = 0

        container.addArrangedSubview(titleLabel)
        container.addArrangedSubview(hwidLabel)
        container.addArrangedSubview(copyButton)
        container.addArrangedSubview(toggleRow)
        container.addArrangedSubview(hint)

        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])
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
