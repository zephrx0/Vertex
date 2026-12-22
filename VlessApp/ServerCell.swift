import UIKit

/// Строка сервера: название и адрес слева, пинг и отметка выбора справа.
final class ServerCell: UITableViewCell {

    let titleLabel = UILabel()
    let detailLabel = UILabel()
    private let pingLabel = UILabel()
    private let checkLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        titleLabel.font = UIFont.systemFont(ofSize: 17)
        detailLabel.font = UIFont.systemFont(ofSize: 12)
        detailLabel.textColor = colorSubtext
        pingLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        pingLabel.textAlignment = .right
        checkLabel.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        checkLabel.textColor = colorAccent
        checkLabel.textAlignment = .right

        let views: [UIView] = [titleLabel, detailLabel, pingLabel, checkLabel]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        pingLabel.setContentHuggingPriority(.required, for: .horizontal)
        pingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 9),
            titleLabel.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            titleLabel.trailingAnchor.constraint(equalTo: pingLabel.leadingAnchor, constant: -8),

            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            detailLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -9),

            pingLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            pingLabel.trailingAnchor.constraint(equalTo: checkLabel.leadingAnchor),

            checkLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            checkLabel.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            checkLabel.widthAnchor.constraint(equalToConstant: 24)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setSelectedServer(_ selected: Bool) {
        checkLabel.text = selected ? "✓" : nil
        accessibilityTraits = selected ? [.button, .selected] : .button
    }

    func setPing(_ status: PingStatus) {
        switch status {
        case .unknown:
            pingLabel.text = nil
        case .checking:
            pingLabel.text = "…"
            pingLabel.textColor = colorSubtext
        case .ok(let ms):
            pingLabel.text = "\(ms) мс"
            pingLabel.textColor = colorSubtext
        case .failed:
            pingLabel.text = "нет ответа"
            pingLabel.textColor = .systemRed
        }
    }
}
