import UIKit

/// 暗房相机设置页：管理高清原片档位、是否拍后自动存相册、以及静音抓拍开关。
final class SettingsViewController: UIViewController {
    private let catalogue = FilmStockCatalogue.shared
    private let onSettingsChanged: () -> Void

    private let hdSwitch = UISwitch()
    private let livePreviewSwitch = UISwitch()
    private let autoSaveSwitch = UISwitch()
    private let silentSwitch = UISwitch()

    init(onSettingsChanged: @escaping () -> Void) {
        self.onSettingsChanged = onSettingsChanged
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)

        let accent = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "相机设置"
        titleLabel.font = .systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = .white
        view.addSubview(titleLabel)

        let doneButton = UIButton(type: .system)
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        doneButton.setTitleColor(accent, for: .normal)
        doneButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(doneButton)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        view.addSubview(stack)

        hdSwitch.isOn = catalogue.qualityMode == .max12MP
        hdSwitch.onTintColor = accent
        hdSwitch.addTarget(self, action: #selector(hdChanged), for: .valueChanged)
        stack.addArrangedSubview(makeSettingCard(
            title: "高清拍摄（12MP 原片）",
            subtitle: "关闭为 7MP 黄金档（速度更快、更省内存）；开启后输出 1200 万全像素原图。",
            toggle: hdSwitch
        ))

        livePreviewSwitch.isOn = catalogue.liveTonePreview
        livePreviewSwitch.onTintColor = accent
        livePreviewSwitch.addTarget(self, action: #selector(livePreviewChanged), for: .valueChanged)
        stack.addArrangedSubview(makeSettingCard(
            title: "实时胶片色调预览",
            subtitle: "取景框实时预览胶卷色彩、曝光与过期效果；关闭则显示原始光学画面更省电。",
            toggle: livePreviewSwitch
        ))

        autoSaveSwitch.isOn = catalogue.autoSaveToLibrary
        autoSaveSwitch.onTintColor = accent
        autoSaveSwitch.addTarget(self, action: #selector(autoSaveChanged), for: .valueChanged)
        stack.addArrangedSubview(makeSettingCard(
            title: "拍后自动保存到相册",
            subtitle: "默认关闭：拍完可先点左下角预览满意再存相册，避免废片占空间。",
            toggle: autoSaveSwitch
        ))

        silentSwitch.isOn = catalogue.silentShutter
        silentSwitch.onTintColor = accent
        silentSwitch.addTarget(self, action: #selector(silentChanged), for: .valueChanged)
        stack.addArrangedSubview(makeSettingCard(
            title: "静音快门（无快门声）",
            subtitle: "开启后采用高清帧静默抓拍（约 200 万像素）；关闭则用原传感器满血出片（拨下机身静音键也可静音）。",
            toggle: silentSwitch
        ))

        let footerLabel = UILabel()
        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        footerLabel.text = "所有设置自动保存 · 纯 CPU 离线显影（支持 iOS 15+）"
        footerLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = UIColor(white: 0.45, alpha: 1.0)
        footerLabel.textAlignment = .center
        view.addSubview(footerLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),

            doneButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            doneButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            stack.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

            footerLabel.topAnchor.constraint(greaterThanOrEqualTo: stack.bottomAnchor, constant: 16),
            footerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            footerLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            footerLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        ])
    }

    private func makeSettingCard(title: String, subtitle: String, toggle: UISwitch) -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = UIColor(white: 0.13, alpha: 1.0)
        card.layer.cornerRadius = 12

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .white
        card.addSubview(titleLabel)

        let subLabel = UILabel()
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.text = subtitle
        subLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subLabel.textColor = UIColor(white: 0.65, alpha: 1.0)
        subLabel.numberOfLines = 0
        card.addSubview(subLabel)

        toggle.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(toggle)

        NSLayoutConstraint.activate([
            toggle.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            toggle.centerYAnchor.constraint(equalTo: card.centerYAnchor),

            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -10),

            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subLabel.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -10),
            subLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        return card
    }

    @objc private func hdChanged() {
        catalogue.qualityMode = hdSwitch.isOn ? .max12MP : .gold7MP
        onSettingsChanged()
    }

    @objc private func livePreviewChanged() {
        catalogue.liveTonePreview = livePreviewSwitch.isOn
        onSettingsChanged()
    }

    @objc private func autoSaveChanged() {
        catalogue.autoSaveToLibrary = autoSaveSwitch.isOn
        onSettingsChanged()
    }

    @objc private func silentChanged() {
        catalogue.silentShutter = silentSwitch.isOn
        onSettingsChanged()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}
