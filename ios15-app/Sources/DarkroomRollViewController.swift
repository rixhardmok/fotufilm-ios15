import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// 暗房底片相册：展示全部已冲洗成片（重启不丢）、支持一键存系统相册与从系统相册导入图片冲印。
final class DarkroomRollViewController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout,
    PHPickerViewControllerDelegate {

    private let store = DarkroomRollStore.shared
    private let processor = FilmCameraProcessor.shared
    private let onImportImageData: (Data) -> Bool

    private var records: [DarkroomShotRecord] = []
    private var isBatchSaving = false

    private let bannerStack = UIStackView()
    private let developingBanner = UIView()
    private let developingLabel = UILabel()
    private let saveAllButton = UIButton(type: .system)

    private var collectionView: UICollectionView!
    private let emptyStateView = UIView()

    init(onImportImageData: @escaping (Data) -> Bool) {
        self.onImportImageData = onImportImageData
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)

        setupNavigationBar()
        setupBanners()
        setupCollectionView()
        setupEmptyState()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRollChanged),
            name: DarkroomRollStore.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStatusChanged),
            name: FilmCameraProcessor.statusDidChangeNotification,
            object: nil
        )

        reloadDataAndUI()
    }

    private func setupNavigationBar() {
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
        appearance.titleTextAttributes = [
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 16, weight: .bold)
        ]
        navigationController?.navigationBar.standardAppearance = appearance
        navigationController?.navigationBar.scrollEdgeAppearance = appearance
        navigationController?.navigationBar.tintColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)

        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "关闭",
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "导入照片",
            style: .plain,
            target: self,
            action: #selector(importTapped)
        )
    }

    private func setupBanners() {
        let accent = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)

        bannerStack.translatesAutoresizingMaskIntoConstraints = false
        bannerStack.axis = .vertical
        bannerStack.spacing = 6
        view.addSubview(bannerStack)

        developingBanner.translatesAutoresizingMaskIntoConstraints = false
        developingBanner.backgroundColor = UIColor(red: 0.24, green: 0.19, blue: 0.06, alpha: 0.95)
        developingBanner.layer.cornerRadius = 10
        developingBanner.isHidden = true

        developingLabel.translatesAutoresizingMaskIntoConstraints = false
        developingLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        developingLabel.textColor = accent
        developingLabel.textAlignment = .center
        developingLabel.numberOfLines = 1
        developingBanner.addSubview(developingLabel)

        NSLayoutConstraint.activate([
            developingLabel.topAnchor.constraint(equalTo: developingBanner.topAnchor, constant: 8),
            developingLabel.bottomAnchor.constraint(equalTo: developingBanner.bottomAnchor, constant: -8),
            developingLabel.leadingAnchor.constraint(equalTo: developingBanner.leadingAnchor, constant: 10),
            developingLabel.trailingAnchor.constraint(equalTo: developingBanner.trailingAnchor, constant: -10)
        ])

        saveAllButton.translatesAutoresizingMaskIntoConstraints = false
        saveAllButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        saveAllButton.setTitleColor(.black, for: .normal)
        saveAllButton.backgroundColor = accent
        saveAllButton.layer.cornerRadius = 10
        saveAllButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
        saveAllButton.isHidden = true
        saveAllButton.addTarget(self, action: #selector(saveAllTapped), for: .touchUpInside)

        bannerStack.addArrangedSubview(developingBanner)
        bannerStack.addArrangedSubview(saveAllButton)

        NSLayoutConstraint.activate([
            bannerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            bannerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            bannerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10)
        ])
    }

    private func setupCollectionView() {
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 6, left: 6, bottom: 16, right: 6)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(DarkroomShotCell.self, forCellWithReuseIdentifier: DarkroomShotCell.reuseID)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: bannerStack.bottomAnchor, constant: 4),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupEmptyState() {
        let accent = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        view.addSubview(emptyStateView)

        let iconView = UIImageView(image: UIImage(systemName: "film.stack"))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = UIColor(white: 0.42, alpha: 1.0)
        iconView.contentMode = .scaleAspectFit
        emptyStateView.addSubview(iconView)

        let messageLabel = UILabel()
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.text = "暗房里还没有冲洗好的照片\n返回拍照，或从系统相册导入照片冲印"
        messageLabel.font = .systemFont(ofSize: 13, weight: .medium)
        messageLabel.textColor = UIColor(white: 0.68, alpha: 1.0)
        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = .center
        emptyStateView.addSubview(messageLabel)

        let importBtn = UIButton(type: .system)
        importBtn.translatesAutoresizingMaskIntoConstraints = false
        importBtn.setTitle("从相册选择照片冲印", for: .normal)
        importBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .bold)
        importBtn.setTitleColor(.black, for: .normal)
        importBtn.backgroundColor = accent
        importBtn.layer.cornerRadius = 16
        importBtn.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        importBtn.addTarget(self, action: #selector(importTapped), for: .touchUpInside)
        emptyStateView.addSubview(importBtn)

        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 10),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

            iconView.topAnchor.constraint(equalTo: emptyStateView.topAnchor),
            iconView.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44),

            messageLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 12),
            messageLabel.leadingAnchor.constraint(equalTo: emptyStateView.leadingAnchor),
            messageLabel.trailingAnchor.constraint(equalTo: emptyStateView.trailingAnchor),

            importBtn.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 16),
            importBtn.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            importBtn.bottomAnchor.constraint(equalTo: emptyStateView.bottomAnchor)
        ])
    }

    private func reloadDataAndUI() {
        records = store.records
        title = records.isEmpty ? "暗房相册" : "暗房相册 (\(records.count))"
        emptyStateView.isHidden = !records.isEmpty

        let pending = processor.pendingJobCount
        if pending > 0 {
            developingBanner.isHidden = false
            developingLabel.text = "正在冲洗 \(pending) 张照片，完成后会自动出现在下方…"
        } else {
            developingBanner.isHidden = true
        }

        let unsaved = store.unsavedCount
        if unsaved > 0 {
            saveAllButton.isHidden = false
            if isBatchSaving {
                saveAllButton.isEnabled = false
                saveAllButton.setTitle("正在写入系统相册…", for: .normal)
            } else {
                saveAllButton.isEnabled = true
                saveAllButton.setTitle("一键存入系统相册 (\(unsaved) 张未存)", for: .normal)
            }
        } else {
            saveAllButton.isHidden = true
        }

        collectionView.reloadData()
    }

    @objc private func handleRollChanged() {
        reloadDataAndUI()
    }

    @objc private func handleStatusChanged() {
        reloadDataAndUI()
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func saveAllTapped() {
        guard !isBatchSaving else { return }
        isBatchSaving = true
        reloadDataAndUI()

        processor.saveAllUnsavedToPhotoLibrary { [weak self] savedCount, errorMsg in
            guard let self else { return }
            self.isBatchSaving = false
            self.reloadDataAndUI()
            if let errorMsg {
                let alert = UIAlertController(
                    title: savedCount > 0 ? "部分照片未能存入相册" : "存入系统相册失败",
                    message: errorMsg,
                    preferredStyle: .alert
                )
                if errorMsg.contains("设置") {
                    alert.addAction(UIAlertAction(title: "前往设置", style: .default) { _ in
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    })
                }
                alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
                self.present(alert, animated: true)
            } else if savedCount > 0 {
                let alert = UIAlertController(
                    title: "已存入系统相册",
                    message: "共将 \(savedCount) 张胶片成片写入 iPhone 系统“照片”。",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "好的", style: .default))
                self.present(alert, animated: true)
            }
        }
    }

    @objc private func importTapped() {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 3
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    // MARK: - PHPickerViewControllerDelegate
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else { return }

        for result in results {
            let provider = result.itemProvider
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
                    if let data {
                        DispatchQueue.main.async {
                            self?.enqueueImportedData(data)
                        }
                    } else {
                        self?.fallbackLoadUIImage(from: provider)
                    }
                }
            } else {
                fallbackLoadUIImage(from: provider)
            }
        }
    }

    private func fallbackLoadUIImage(from provider: NSItemProvider) {
        guard provider.canLoadObject(ofClass: UIImage.self) else { return }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage,
                  let data = image.jpegData(compressionQuality: 0.94) else {
                return
            }
            DispatchQueue.main.async {
                self?.enqueueImportedData(data)
            }
        }
    }

    private func enqueueImportedData(_ data: Data) {
        let accepted = onImportImageData(data)
        if !accepted {
            let alert = UIAlertController(
                title: "暗房排队已满",
                message: "当前已有 5 张正在等待冲洗，请稍等几秒再继续导入。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "知道了", style: .default))
            present(alert, animated: true)
        }
        reloadDataAndUI()
    }

    // MARK: - UICollectionViewDataSource & FlowLayout
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        records.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: DarkroomShotCell.reuseID,
            for: indexPath
        ) as! DarkroomShotCell
        let record = records[indexPath.item]
        cell.configure(with: record, store: store)
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let totalSpacing: CGFloat = 12 + 8 // sectionInset(6+6) + 2*minimumInteritemSpacing(4)
        let side = floor((collectionView.bounds.width - totalSpacing) / 3.0)
        return CGSize(width: max(60, side), height: max(60, side))
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let record = records[indexPath.item]
        let previewVC = PhotoPreviewViewController(initialRecordID: record.id)
        present(previewVC, animated: true)
    }
}

private final class DarkroomShotCell: UICollectionViewCell {
    static let reuseID = "DarkroomShotCell"

    private let imageView = UIImageView()
    private let stockLabel = UILabel()
    private let stockBar = UIView()
    private let statusBadge = UILabel()
    private var representedID: UUID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.14, alpha: 1.0)
        contentView.layer.cornerRadius = 6
        contentView.clipsToBounds = true

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        contentView.addSubview(imageView)

        stockBar.translatesAutoresizingMaskIntoConstraints = false
        stockBar.backgroundColor = UIColor(white: 0.0, alpha: 0.56)
        contentView.addSubview(stockBar)

        stockLabel.translatesAutoresizingMaskIntoConstraints = false
        stockLabel.font = .systemFont(ofSize: 10, weight: .medium)
        stockLabel.textColor = UIColor(white: 0.94, alpha: 1.0)
        stockLabel.lineBreakMode = .byTruncatingTail
        stockBar.addSubview(stockLabel)

        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        statusBadge.font = .systemFont(ofSize: 9, weight: .bold)
        statusBadge.textAlignment = .center
        statusBadge.layer.cornerRadius = 8
        statusBadge.clipsToBounds = true
        contentView.addSubview(statusBadge)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            stockBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stockBar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stockBar.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            stockLabel.topAnchor.constraint(equalTo: stockBar.topAnchor, constant: 2),
            stockLabel.bottomAnchor.constraint(equalTo: stockBar.bottomAnchor, constant: -2),
            stockLabel.leadingAnchor.constraint(equalTo: stockBar.leadingAnchor, constant: 4),
            stockLabel.trailingAnchor.constraint(equalTo: stockBar.trailingAnchor, constant: -4),

            statusBadge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            statusBadge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            statusBadge.heightAnchor.constraint(equalToConstant: 16),
            statusBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedID = nil
        imageView.image = nil
    }

    func configure(with record: DarkroomShotRecord, store: DarkroomRollStore) {
        representedID = record.id
        stockLabel.text = record.stockName

        if record.savedToLibrary {
            statusBadge.text = " ✓ "
            statusBadge.textColor = UIColor(red: 0.34, green: 0.90, blue: 0.54, alpha: 1.0)
            statusBadge.backgroundColor = UIColor(red: 0.06, green: 0.24, blue: 0.12, alpha: 0.92)
        } else {
            statusBadge.text = " 未存 "
            statusBadge.textColor = .black
            statusBadge.backgroundColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 0.95)
        }

        if let thumb = store.thumbnailImage(for: record.id) {
            imageView.image = thumb
        } else {
            imageView.image = nil
            let targetID = record.id
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let loaded = store.thumbnailImage(for: targetID)
                DispatchQueue.main.async {
                    guard let self, self.representedID == targetID else { return }
                    self.imageView.image = loaded
                }
            }
        }
    }
}
