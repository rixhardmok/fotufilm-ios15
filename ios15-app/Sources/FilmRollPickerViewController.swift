import UIKit

/// 暗房胶卷仓：提供 47 款胶卷分类筛选、常用星标收藏、以及内置过期老化滑杆调节。
final class FilmRollPickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let catalogue = FilmStockCatalogue.shared
    private var selectedID: String
    private var currentCategory: FilmCategory = .all
    private var allLoadedEntries: [FilmStockEntry] = []
    private var displayedEntries: [FilmStockEntry] = []
    private var expiredYears: Float
    private var expiredPanelExpanded = false

    private let onSelect: (FilmStockEntry) -> Void
    private let onExpiredYearsChanged: (Float) -> Void

    private let headerLabel = UILabel()
    private let expiredToggleButton = UIButton(type: .system)
    private let expiredPanel = UIView()
    private let expiredReadoutLabel = UILabel()
    private let expiredSlider = UISlider()
    private var expiredPanelHeightConstraint: NSLayoutConstraint!

    private let categoryControl = UISegmentedControl(items: FilmCategory.allCases.map(\.title))
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)

    init(
        selectedID: String,
        expiredYears: Float,
        onSelect: @escaping (FilmStockEntry) -> Void,
        onExpiredYearsChanged: @escaping (Float) -> Void
    ) {
        self.selectedID = selectedID
        self.expiredYears = min(max(expiredYears, 0), 30)
        self.expiredPanelExpanded = self.expiredYears >= 1
        self.onSelect = onSelect
        self.onExpiredYearsChanged = onExpiredYearsChanged
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
        let accent = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)

        let titleRow = UIView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleRow)

        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.text = "胶卷仓"
        headerLabel.font = .systemFont(ofSize: 17, weight: .bold)
        headerLabel.textColor = .white
        titleRow.addSubview(headerLabel)

        expiredToggleButton.translatesAutoresizingMaskIntoConstraints = false
        expiredToggleButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        expiredToggleButton.layer.cornerRadius = 13
        expiredToggleButton.layer.borderWidth = 1
        expiredToggleButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        expiredToggleButton.addTarget(self, action: #selector(expiredToggleTapped), for: .touchUpInside)
        titleRow.addSubview(expiredToggleButton)

        let closeBtn = UIButton(type: .system)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        closeBtn.setTitleColor(accent, for: .normal)
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        titleRow.addSubview(closeBtn)

        // 折叠式过期老化调节面板
        expiredPanel.translatesAutoresizingMaskIntoConstraints = false
        expiredPanel.backgroundColor = UIColor(white: 0.13, alpha: 1.0)
        expiredPanel.layer.cornerRadius = 12
        expiredPanel.clipsToBounds = true
        view.addSubview(expiredPanel)

        let expTitle = UILabel()
        expTitle.translatesAutoresizingMaskIntoConstraints = false
        expTitle.text = "过期老化"
        expTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        expTitle.textColor = .white
        expiredPanel.addSubview(expTitle)

        expiredReadoutLabel.translatesAutoresizingMaskIntoConstraints = false
        expiredReadoutLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        expiredReadoutLabel.textColor = accent
        expiredReadoutLabel.textAlignment = .right
        expiredPanel.addSubview(expiredReadoutLabel)

        expiredSlider.translatesAutoresizingMaskIntoConstraints = false
        expiredSlider.minimumValue = 0
        expiredSlider.maximumValue = 30
        expiredSlider.value = expiredYears
        expiredSlider.minimumTrackTintColor = accent
        expiredSlider.maximumTrackTintColor = UIColor(white: 0.28, alpha: 1.0)
        expiredSlider.thumbTintColor = .white
        expiredSlider.addTarget(self, action: #selector(expiredSliderChanged), for: .valueChanged)
        expiredPanel.addSubview(expiredSlider)

        let presetRow = UIStackView()
        presetRow.translatesAutoresizingMaskIntoConstraints = false
        presetRow.axis = .horizontal
        presetRow.distribution = .fillEqually
        presetRow.spacing = 8
        for (title, years) in [("新鲜", 0), ("5年", 5), ("10年", 10), ("20年", 20)] {
            let btn = UIButton(type: .system)
            btn.setTitle(title, for: .normal)
            btn.tag = years
            btn.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
            btn.setTitleColor(.white, for: .normal)
            btn.backgroundColor = UIColor(white: 0.22, alpha: 1.0)
            btn.layer.cornerRadius = 10
            btn.addTarget(self, action: #selector(expiredPresetTapped(_:)), for: .touchUpInside)
            presetRow.addArrangedSubview(btn)
        }
        expiredPanel.addSubview(presetRow)

        let expNote = UILabel()
        expNote.translatesAutoresizingMaskIntoConstraints = false
        expNote.text = "物理模拟室温放置老化：逐年掉感光度、底片起雾与颗粒变粗"
        expNote.font = .systemFont(ofSize: 10, weight: .regular)
        expNote.textColor = UIColor(white: 0.58, alpha: 1.0)
        expiredPanel.addSubview(expNote)

        expiredPanelHeightConstraint = expiredPanel.heightAnchor.constraint(equalToConstant: expiredPanelExpanded ? 114 : 0)

        categoryControl.translatesAutoresizingMaskIntoConstraints = false
        categoryControl.selectedSegmentIndex = 0
        categoryControl.backgroundColor = UIColor(white: 0.16, alpha: 1.0)
        categoryControl.selectedSegmentTintColor = accent
        categoryControl.setTitleTextAttributes([
            .foregroundColor: UIColor(white: 0.85, alpha: 1.0),
            .font: UIFont.systemFont(ofSize: 12, weight: .medium)
        ], for: .normal)
        categoryControl.setTitleTextAttributes([
            .foregroundColor: UIColor.black,
            .font: UIFont.systemFont(ofSize: 12, weight: .bold)
        ], for: .selected)
        categoryControl.addTarget(self, action: #selector(categoryChanged), for: .valueChanged)
        view.addSubview(categoryControl)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorColor = UIColor(white: 0.18, alpha: 1.0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 60
        tableView.register(FilmRollCell.self, forCellReuseIdentifier: FilmRollCell.reuseID)
        view.addSubview(tableView)

        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.color = accent
        loadingIndicator.hidesWhenStopped = true
        view.addSubview(loadingIndicator)

        NSLayoutConstraint.activate([
            titleRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            titleRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            titleRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            headerLabel.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            headerLabel.topAnchor.constraint(equalTo: titleRow.topAnchor),
            headerLabel.bottomAnchor.constraint(equalTo: titleRow.bottomAnchor),

            closeBtn.trailingAnchor.constraint(equalTo: titleRow.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),

            expiredToggleButton.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -10),
            expiredToggleButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            expiredToggleButton.heightAnchor.constraint(equalToConstant: 26),

            expiredPanel.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: 8),
            expiredPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            expiredPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            expiredPanelHeightConstraint,

            expTitle.topAnchor.constraint(equalTo: expiredPanel.topAnchor, constant: 10),
            expTitle.leadingAnchor.constraint(equalTo: expiredPanel.leadingAnchor, constant: 12),
            expiredReadoutLabel.centerYAnchor.constraint(equalTo: expTitle.centerYAnchor),
            expiredReadoutLabel.trailingAnchor.constraint(equalTo: expiredPanel.trailingAnchor, constant: -12),

            expiredSlider.topAnchor.constraint(equalTo: expTitle.bottomAnchor, constant: 4),
            expiredSlider.leadingAnchor.constraint(equalTo: expiredPanel.leadingAnchor, constant: 12),
            expiredSlider.trailingAnchor.constraint(equalTo: expiredPanel.trailingAnchor, constant: -12),

            presetRow.topAnchor.constraint(equalTo: expiredSlider.bottomAnchor, constant: 4),
            presetRow.leadingAnchor.constraint(equalTo: expiredPanel.leadingAnchor, constant: 12),
            presetRow.trailingAnchor.constraint(equalTo: expiredPanel.trailingAnchor, constant: -12),
            presetRow.heightAnchor.constraint(equalToConstant: 24),

            expNote.topAnchor.constraint(equalTo: presetRow.bottomAnchor, constant: 5),
            expNote.leadingAnchor.constraint(equalTo: expiredPanel.leadingAnchor, constant: 12),
            expNote.trailingAnchor.constraint(equalTo: expiredPanel.trailingAnchor, constant: -12),

            categoryControl.topAnchor.constraint(equalTo: expiredPanel.bottomAnchor, constant: 8),
            categoryControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            categoryControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            categoryControl.heightAnchor.constraint(equalToConstant: 32),

            tableView.topAnchor.constraint(equalTo: categoryControl.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            loadingIndicator.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: tableView.centerYAnchor)
        ])

        refreshExpiredUI()
        loadEntriesAsync()
    }

    private func loadEntriesAsync() {
        loadingIndicator.startAnimating()
        catalogue.loadAllEntries { [weak self] entries in
            guard let self else { return }
            self.loadingIndicator.stopAnimating()
            self.allLoadedEntries = entries
            self.headerLabel.text = "胶卷仓（\(entries.count) 卷）"
            self.reloadEntries()
        }
    }

    private func reloadEntries() {
        displayedEntries = catalogue.entries(in: currentCategory, from: allLoadedEntries)
        tableView.reloadData()
    }

    private func refreshExpiredUI() {
        let yearsInt = Int(expiredYears.rounded())
        let accent = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
        if yearsInt <= 0 {
            expiredReadoutLabel.text = "新鲜出厂（0 年）"
            expiredToggleButton.setTitle("⏳ 过期", for: .normal)
            expiredToggleButton.setTitleColor(UIColor(white: 0.88, alpha: 1.0), for: .normal)
            expiredToggleButton.backgroundColor = UIColor(white: 0.16, alpha: 1.0)
            expiredToggleButton.layer.borderColor = UIColor(white: 0.30, alpha: 1.0).cgColor
        } else {
            expiredReadoutLabel.text = "已过期 \(yearsInt) 年"
            expiredToggleButton.setTitle("⏳ 过期 \(yearsInt)年", for: .normal)
            expiredToggleButton.setTitleColor(.black, for: .normal)
            expiredToggleButton.backgroundColor = accent
            expiredToggleButton.layer.borderColor = accent.cgColor
        }
    }

    @objc private func expiredToggleTapped() {
        expiredPanelExpanded.toggle()
        expiredPanelHeightConstraint.constant = expiredPanelExpanded ? 114 : 0
        UIView.animate(withDuration: 0.22) {
            self.view.layoutIfNeeded()
        }
    }

    @objc private func expiredSliderChanged() {
        let snapped = expiredSlider.value.rounded()
        expiredSlider.value = snapped
        expiredYears = snapped
        catalogue.expiredYears = snapped
        refreshExpiredUI()
        onExpiredYearsChanged(snapped)
    }

    @objc private func expiredPresetTapped(_ sender: UIButton) {
        let snapped = Float(sender.tag)
        expiredSlider.setValue(snapped, animated: true)
        expiredYears = snapped
        catalogue.expiredYears = snapped
        refreshExpiredUI()
        onExpiredYearsChanged(snapped)
    }

    @objc private func categoryChanged() {
        currentCategory = FilmCategory(rawValue: categoryControl.selectedSegmentIndex) ?? .all
        reloadEntries()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        displayedEntries.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: FilmRollCell.reuseID, for: indexPath) as! FilmRollCell
        let entry = displayedEntries[indexPath.row]
        cell.configure(
            entry: entry,
            isSelected: entry.id == selectedID,
            isFavorite: catalogue.isFavorite(entry.id)
        ) { [weak self] in
            guard let self else { return }
            self.catalogue.toggleFavorite(entry.id)
            if self.currentCategory == .favorites {
                self.reloadEntries()
            } else {
                self.tableView.reloadRows(at: [indexPath], with: .none)
            }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = displayedEntries[indexPath.row]
        selectedID = entry.id
        onSelect(entry)
        dismiss(animated: true)
    }
}

private final class FilmRollCell: UITableViewCell {
    static let reuseID = "FilmRollCell"

    private let colorStripe = UIView()
    private let nameLabel = UILabel()
    private let noteLabel = UILabel()
    private let checkImageView = UIImageView()
    private let favoriteButton = UIButton(type: .system)
    private var onFavoriteTap: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .default

        let selectedBg = UIView()
        selectedBg.backgroundColor = UIColor(white: 0.16, alpha: 1.0)
        selectedBackgroundView = selectedBg

        colorStripe.translatesAutoresizingMaskIntoConstraints = false
        colorStripe.layer.cornerRadius = 3
        contentView.addSubview(colorStripe)

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        nameLabel.textColor = .white
        contentView.addSubview(nameLabel)

        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.font = .systemFont(ofSize: 11, weight: .regular)
        noteLabel.textColor = UIColor(white: 0.65, alpha: 1.0)
        noteLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(noteLabel)

        checkImageView.translatesAutoresizingMaskIntoConstraints = false
        checkImageView.image = UIImage(systemName: "checkmark.circle.fill")
        checkImageView.tintColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
        checkImageView.contentMode = .scaleAspectFit
        contentView.addSubview(checkImageView)

        favoriteButton.translatesAutoresizingMaskIntoConstraints = false
        favoriteButton.addTarget(self, action: #selector(favoriteTapped), for: .touchUpInside)
        contentView.addSubview(favoriteButton)

        NSLayoutConstraint.activate([
            colorStripe.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            colorStripe.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            colorStripe.widthAnchor.constraint(equalToConstant: 6),
            colorStripe.heightAnchor.constraint(equalToConstant: 36),

            favoriteButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            favoriteButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            favoriteButton.widthAnchor.constraint(equalToConstant: 34),
            favoriteButton.heightAnchor.constraint(equalToConstant: 34),

            checkImageView.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -4),
            checkImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            checkImageView.widthAnchor.constraint(equalToConstant: 20),
            checkImageView.heightAnchor.constraint(equalToConstant: 20),

            nameLabel.leadingAnchor.constraint(equalTo: colorStripe.trailingAnchor, constant: 10),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: checkImageView.leadingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),

            noteLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            noteLabel.trailingAnchor.constraint(lessThanOrEqualTo: checkImageView.leadingAnchor, constant: -8),
            noteLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        entry: FilmStockEntry,
        isSelected: Bool,
        isFavorite: Bool,
        onFavoriteTap: @escaping () -> Void
    ) {
        colorStripe.backgroundColor = entry.badgeColor
        nameLabel.text = entry.definition.name
        noteLabel.text = entry.chineseNote
        checkImageView.isHidden = !isSelected
        let starName = isFavorite ? "star.fill" : "star"
        favoriteButton.setImage(UIImage(systemName: starName), for: .normal)
        favoriteButton.tintColor = isFavorite
            ? UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
            : UIColor(white: 0.45, alpha: 1.0)
        self.onFavoriteTap = onFavoriteTap
    }

    @objc private func favoriteTapped() {
        onFavoriteTap?()
    }
}
