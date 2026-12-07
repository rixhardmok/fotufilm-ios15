import UIKit

/// 暗房胶卷仓：提供 47 款胶卷分类筛选、常用星标收藏与一键切换。
final class FilmRollPickerViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let catalogue = FilmStockCatalogue.shared
    private var selectedID: String
    private var currentCategory: FilmCategory = .all
    private var displayedEntries: [FilmStockEntry] = []
    private let onSelect: (FilmStockEntry) -> Void

    private let headerLabel = UILabel()
    private let categoryControl = UISegmentedControl(items: FilmCategory.allCases.map(\.title))
    private let tableView = UITableView(frame: .zero, style: .plain)

    init(selectedID: String, onSelect: @escaping (FilmStockEntry) -> Void) {
        self.selectedID = selectedID
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)

        let titleRow = UIView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleRow)

        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.text = "胶卷仓（\(catalogue.entries.count) 卷）"
        headerLabel.font = .systemFont(ofSize: 17, weight: .bold)
        headerLabel.textColor = .white
        titleRow.addSubview(headerLabel)

        let closeBtn = UIButton(type: .system)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setTitle("关闭", for: .normal)
        closeBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        closeBtn.setTitleColor(UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0), for: .normal)
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        titleRow.addSubview(closeBtn)

        categoryControl.translatesAutoresizingMaskIntoConstraints = false
        categoryControl.selectedSegmentIndex = 0
        categoryControl.backgroundColor = UIColor(white: 0.16, alpha: 1.0)
        categoryControl.selectedSegmentTintColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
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

        NSLayoutConstraint.activate([
            titleRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            titleRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            titleRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            headerLabel.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            headerLabel.topAnchor.constraint(equalTo: titleRow.topAnchor),
            headerLabel.bottomAnchor.constraint(equalTo: titleRow.bottomAnchor),

            closeBtn.trailingAnchor.constraint(equalTo: titleRow.trailingAnchor),
            closeBtn.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),

            categoryControl.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: 10),
            categoryControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            categoryControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            categoryControl.heightAnchor.constraint(equalToConstant: 32),

            tableView.topAnchor.constraint(equalTo: categoryControl.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        reloadEntries()
    }

    private func reloadEntries() {
        displayedEntries = catalogue.entries(in: currentCategory)
        tableView.reloadData()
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
