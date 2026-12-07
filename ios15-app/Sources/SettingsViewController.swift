import UIKit

/// 暗房相机设置页：专为 iPhone SE 1 代 320×568pt 小屏优化的可滚动精简布局，整行点按即可切换。
final class SettingsViewController: UIViewController {
    private let catalogue = FilmStockCatalogue.shared
    private let onSettingsChanged: () -> Void

    private let qualityControl = UISegmentedControl(items: QualityMode.allCases.map(\.pillTitle))
    private let qualityNoteLabel = UILabel()
    private let livePreviewSwitch = UISwitch()
    private let autoSaveSwitch = UISwitch()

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

        let headerView = UIView()
        headerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerView)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "相机设置"
        titleLabel.font = .systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = .white
        headerView.addSubview(titleLabel)

        let doneButton = UIButton(type: .system)
        doneButton.translatesAutoresizingMaskIntoConstraints = false
        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        doneButton.setTitleColor(accent, for: .normal)
        doneButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        headerView.addSubview(doneButton)

        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = true
        view.addSubview(scrollView)

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        scrollView.addSubview(stack)

        // 卡片 1：出片画质三档切换
        stack.addArrangedSubview(makeQualityCard(accent: accent))

        // 卡片 2：实时胶片色调预览
        livePreviewSwitch.isOn = catalogue.liveTonePreview
        livePreviewSwitch.onTintColor = accent
        livePreviewSwitch.addTarget(self, action: #selector(livePreviewChanged), for: .valueChanged)
        stack.addArrangedSubview(ToggleSettingCard(
            title: "实时色调预览",
            subtitle: "取景框实时预览胶卷色彩与曝光",
            toggle: livePreviewSwitch
        ))

        // 卡片 3：拍后自动存相册
        autoSaveSwitch.isOn = catalogue.autoSaveToLibrary
        autoSaveSwitch.onTintColor = accent
        autoSaveSwitch.addTarget(self, action: #selector(autoSaveChanged), for: .valueChanged)
        stack.addArrangedSubview(ToggleSettingCard(
            title: "拍后自动存相册",
            subtitle: "关闭则先点左下角预览，满意再保存",
            toggle: autoSaveSwitch
        ))

        let footerLabel = UILabel()
        footerLabel.text = "拨下机身静音键可无声拍照 · 照片默认先存暗房相册"
        footerLabel.numberOfLines = 0
        footerLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerLabel.textColor = UIColor(white: 0.48, alpha: 1.0)
        footerLabel.textAlignment = .center
        stack.addArrangedSubview(footerLabel)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            headerView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            headerView.heightAnchor.constraint(equalToConstant: 34),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            doneButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor),
            doneButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            scrollView.topAnchor.constraint(equalTo: headerView.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16)
        ])
    }

    private func makeQualityCard(accent: UIColor) -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = UIColor(white: 0.13, alpha: 1.0)
        card.layer.cornerRadius = 12

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "出片画质"
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .white
        card.addSubview(titleLabel)

        qualityControl.translatesAutoresizingMaskIntoConstraints = false
        qualityControl.selectedSegmentIndex = QualityMode.allCases.firstIndex(of: catalogue.qualityMode) ?? 0
        qualityControl.backgroundColor = UIColor(white: 0.20, alpha: 1.0)
        qualityControl.selectedSegmentTintColor = accent
        qualityControl.setTitleTextAttributes([
            .foregroundColor: UIColor(white: 0.88, alpha: 1.0),
            .font: UIFont.systemFont(ofSize: 12, weight: .medium)
        ], for: .normal)
        qualityControl.setTitleTextAttributes([
            .foregroundColor: UIColor.black,
            .font: UIFont.systemFont(ofSize: 12, weight: .bold)
        ], for: .selected)
        qualityControl.addTarget(self, action: #selector(qualityChanged), for: .valueChanged)
        card.addSubview(qualityControl)

        qualityNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        qualityNoteLabel.text = catalogue.qualityMode.detailNote
        qualityNoteLabel.font = .systemFont(ofSize: 11, weight: .regular)
        qualityNoteLabel.textColor = UIColor(white: 0.65, alpha: 1.0)
        qualityNoteLabel.numberOfLines = 0
        card.addSubview(qualityNoteLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),

            qualityControl.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            qualityControl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            qualityControl.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            qualityControl.heightAnchor.constraint(equalToConstant: 32),

            qualityNoteLabel.topAnchor.constraint(equalTo: qualityControl.bottomAnchor, constant: 7),
            qualityNoteLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            qualityNoteLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            qualityNoteLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12)
        ])
        return card
    }

    @objc private func qualityChanged() {
        let index = qualityControl.selectedSegmentIndex
        guard QualityMode.allCases.indices.contains(index) else { return }
        catalogue.qualityMode = QualityMode.allCases[index]
        qualityNoteLabel.text = catalogue.qualityMode.detailNote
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

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}

private final class ToggleSettingCard: UIView, UIGestureRecognizerDelegate {
    private let toggle: UISwitch

    init(title: String, subtitle: String, toggle: UISwitch) {
        self.toggle = toggle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = UIColor(white: 0.13, alpha: 1.0)
        layer.cornerRadius = 12

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        titleLabel.textColor = .white
        addSubview(titleLabel)

        let subLabel = UILabel()
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.text = subtitle
        subLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subLabel.textColor = UIColor(white: 0.65, alpha: 1.0)
        subLabel.numberOfLines = 0
        addSubview(subLabel)

        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(toggle)

        NSLayoutConstraint.activate([
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -10),

            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -10),
            subLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(cardTapped))
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is UISwitch)
    }

    @objc private func cardTapped() {
        toggle.setOn(!toggle.isOn, animated: true)
        toggle.sendActions(for: .valueChanged)
    }
}
