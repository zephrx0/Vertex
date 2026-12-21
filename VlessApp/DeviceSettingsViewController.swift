import UIKit

/// Shows the persistent device ID used by subscription providers.
final class DeviceSettingsViewController: UIViewController {

    private let hwidField = UITextField()
    private let sendSwitch = UISwitch()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Устройство"
        view.backgroundColor = colorBg
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Сохранить", style: .done,
                                                            target: self, action: #selector(saveHWID))
        setupUI()
        hwidField.text = ServerStore.shared.hwid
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

        hwidField.font = UIFont(name: "Menlo", size: 12) ?? UIFont.systemFont(ofSize: 12)
        hwidField.autocapitalizationType = .allCharacters
        hwidField.autocorrectionType = .no
        hwidField.spellCheckingType = .no
        hwidField.clearButtonMode = .whileEditing
        hwidField.adjustsFontSizeToFitWidth = true
        hwidField.minimumFontSize = 10
        styleInputField(hwidField)
        hwidField.heightAnchor.constraint(equalToConstant: 40).isActive = true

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
        container.addArrangedSubview(hwidField)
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
        UIPasteboard.general.string = (hwidField.text ?? ServerStore.shared.hwid)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let alert = UIAlertController(title: nil, message: "HWID скопирован", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true, completion: nil)
    }

    @objc private func saveHWID() {
        let value = (hwidField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            let alert = UIAlertController(title: nil, message: "HWID не может быть пустым", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true, completion: nil)
            return
        }
        ServerStore.shared.setHWID(value)
        hwidField.text = ServerStore.shared.hwid
        let alert = UIAlertController(title: nil, message: "HWID сохранён", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true, completion: nil)
    }

    @objc private func toggleHWID() {
        ServerStore.shared.sendsHWID = sendSwitch.isOn
    }
}
