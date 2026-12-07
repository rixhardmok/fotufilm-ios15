import UIKit

/// 暗房全屏成片预览页：支持多图左右切换、双指缩放看细节、独立队列秒存系统相册、分享与删除。
final class PhotoPreviewViewController: UIViewController, UIScrollViewDelegate {
    private let store = DarkroomRollStore.shared
    private let processor = FilmCameraProcessor.shared

    private var records: [DarkroomShotRecord] = []
    private var currentIndex: Int = 0
    private var currentRecordID: UUID
    private var isSavingCurrent = false

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()

    private let saveButton = UIButton(type: .system)
    private let pageLabel = UILabel()
    private let closeButton = UIButton(type: .system)

    private let infoLabel = UILabel()
    private let prevButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)

    init(initialRecordID: UUID) {
        self.currentRecordID = initialRecordID
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let accent = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        view.addSubview(scrollView)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
        saveButton.layer.cornerRadius = 14
        saveButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        topBar.addSubview(saveButton)

        pageLabel.translatesAutoresizingMaskIntoConstraints = false
        pageLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        pageLabel.textColor = UIColor(white: 0.88, alpha: 1.0)
        pageLabel.textAlignment = .center
        topBar.addSubview(pageLabel)

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle("完成", for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        closeButton.setTitleColor(.white, for: .normal)
        closeButton.backgroundColor = UIColor(white: 0.16, alpha: 0.9)
        closeButton.layer.cornerRadius = 14
        closeButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        topBar.addSubview(closeButton)

        let bottomPanel = UIView()
        bottomPanel.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.backgroundColor = UIColor(white: 0.08, alpha: 0.88)
        bottomPanel.layer.cornerRadius = 14
        view.addSubview(bottomPanel)

        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        infoLabel.numberOfLines = 2
        infoLabel.textAlignment = .center
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        infoLabel.textColor = UIColor(white: 0.90, alpha: 1.0)
        bottomPanel.addSubview(infoLabel)

        configureActionButton(prevButton, title: "‹ 上一张", color: .white)
        prevButton.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)

        configureActionButton(deleteButton, title: "删除", color: UIColor(red: 1.0, green: 0.45, blue: 0.42, alpha: 1.0))
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)

        configureActionButton(shareButton, title: "分享", color: accent)
        shareButton.addTarget(self, action: #selector(shareTapped), for: .touchUpInside)

        configureActionButton(nextButton, title: "下一张 ›", color: .white)
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)

        let actionRow = UIStackView(arrangedSubviews: [prevButton, deleteButton, shareButton, nextButton])
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.axis = .horizontal
        actionRow.distribution = .fillEqually
        actionRow.spacing = 6
        bottomPanel.addSubview(actionRow)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeLeft))
        swipeLeft.direction = .left
        view.addGestureRecognizer(swipeLeft)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeRight))
        swipeRight.direction = .right
        view.addGestureRecognizer(swipeRight)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),

            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            topBar.heightAnchor.constraint(equalToConstant: 36),

            saveButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            saveButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            pageLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            pageLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            pageLabel.leadingAnchor.constraint(greaterThanOrEqualTo: saveButton.trailingAnchor, constant: 6),
            pageLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -6),

            bottomPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            bottomPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            bottomPanel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),

            infoLabel.topAnchor.constraint(equalTo: bottomPanel.topAnchor, constant: 8),
            infoLabel.leadingAnchor.constraint(equalTo: bottomPanel.leadingAnchor, constant: 10),
            infoLabel.trailingAnchor.constraint(equalTo: bottomPanel.trailingAnchor, constant: -10),

            actionRow.topAnchor.constraint(equalTo: infoLabel.bottomAnchor, constant: 8),
            actionRow.leadingAnchor.constraint(equalTo: bottomPanel.leadingAnchor, constant: 8),
            actionRow.trailingAnchor.constraint(equalTo: bottomPanel.trailingAnchor, constant: -8),
            actionRow.bottomAnchor.constraint(equalTo: bottomPanel.bottomAnchor, constant: -8),
            actionRow.heightAnchor.constraint(equalToConstant: 32)
        ])

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRollChanged),
            name: DarkroomRollStore.didChangeNotification,
            object: nil
        )

        syncWithStore(reloadBitmap: true)
    }

    private func configureActionButton(_ button: UIButton, title: String, color: UIColor) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        button.setTitleColor(color, for: .normal)
        button.setTitleColor(UIColor(white: 0.35, alpha: 1.0), for: .disabled)
        button.backgroundColor = UIColor(white: 0.16, alpha: 1.0)
        button.layer.cornerRadius = 8
    }

    private var currentRecord: DarkroomShotRecord? {
        guard records.indices.contains(currentIndex) else { return nil }
        return records[currentIndex]
    }

    private func syncWithStore(reloadBitmap: Bool) {
        let fresh = store.records
        guard !fresh.isEmpty else {
            dismiss(animated: true)
            return
        }

        records = fresh
        if let found = records.firstIndex(where: { $0.id == currentRecordID }) {
            currentIndex = found
        } else {
            currentIndex = min(currentIndex, records.count - 1)
            currentRecordID = records[currentIndex].id
        }

        if reloadBitmap {
            loadCurrentBitmap()
        }
        refreshMetaAndControls()
    }

    private func loadCurrentBitmap() {
        guard let record = currentRecord else { return }
        scrollView.setZoomScale(1.0, animated: false)
        let targetID = record.id
        // 先立即展示缩略图避免切换闪烁，再后台解码 1600px 高清预览图
        imageView.image = store.thumbnailImage(for: targetID)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let hiRes = self.store.previewImage(for: targetID, maxPixelSize: 1600)
            DispatchQueue.main.async {
                guard self.currentRecordID == targetID, let hiRes else { return }
                self.imageView.image = hiRes
            }
        }
    }

    private func refreshMetaAndControls() {
        guard let record = currentRecord else { return }

        pageLabel.text = "\(currentIndex + 1) / \(records.count)"

        let evText = record.exposureEV == 0
            ? "0.0 EV"
            : String(format: "%+.1f EV", record.exposureEV)
        let agedText = record.expiredYears >= 1
            ? " · 过期\(Int(record.expiredYears.rounded()))年"
            : ""
        let saveText = record.savedToLibrary ? "已存系统相册" : "仅暂存暗房（未存系统相册）"
        infoLabel.text = "\(record.stockName)\(agedText) · \(evText)\n\(record.pixelWidth)×\(record.pixelHeight) · \(String(format: "%.1f", record.elapsedSeconds))秒 · \(saveText)"

        if record.savedToLibrary {
            saveButton.setTitle("✓ 已存相册", for: .normal)
            saveButton.setTitleColor(UIColor(red: 0.34, green: 0.86, blue: 0.52, alpha: 1.0), for: .normal)
            saveButton.backgroundColor = UIColor(red: 0.08, green: 0.22, blue: 0.12, alpha: 0.92)
            saveButton.isEnabled = false
        } else if isSavingCurrent {
            saveButton.setTitle("保存中…", for: .normal)
            saveButton.setTitleColor(.black, for: .normal)
            saveButton.backgroundColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
            saveButton.isEnabled = false
        } else {
            saveButton.setTitle("保存到相册", for: .normal)
            saveButton.setTitleColor(.black, for: .normal)
            saveButton.backgroundColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
            saveButton.isEnabled = true
        }

        prevButton.isEnabled = currentIndex > 0
        nextButton.isEnabled = currentIndex + 1 < records.count
    }

    @objc private func handleRollChanged() {
        let oldID = currentRecordID
        let fresh = store.records
        guard !fresh.isEmpty else {
            dismiss(animated: true)
            return
        }
        records = fresh
        let needsBitmapReload: Bool
        if let found = records.firstIndex(where: { $0.id == oldID }) {
            currentIndex = found
            needsBitmapReload = false
        } else {
            currentIndex = min(currentIndex, records.count - 1)
            currentRecordID = records[currentIndex].id
            needsBitmapReload = true
        }
        if needsBitmapReload {
            loadCurrentBitmap()
        }
        refreshMetaAndControls()
    }

    @objc private func saveTapped() {
        guard let record = currentRecord, !record.savedToLibrary, !isSavingCurrent else { return }
        let targetID = record.id
        isSavingCurrent = true
        refreshMetaAndControls()

        processor.saveRecordToPhotoLibrary(targetID) { [weak self] success, errorMsg in
            guard let self else { return }
            self.isSavingCurrent = false
            self.syncWithStore(reloadBitmap: false)
            if !success {
                let alert = UIAlertController(
                    title: "保存失败",
                    message: errorMsg ?? "请检查系统相册权限",
                    preferredStyle: .alert
                )
                if let errorMsg, errorMsg.contains("设置") {
                    alert.addAction(UIAlertAction(title: "前往设置", style: .default) { _ in
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    })
                }
                alert.addAction(UIAlertAction(title: "知道了", style: .cancel))
                self.present(alert, animated: true)
            }
        }
    }

    @objc private func prevTapped() {
        moveBy(-1)
    }

    @objc private func nextTapped() {
        moveBy(1)
    }

    @objc private func handleSwipeLeft() {
        guard scrollView.zoomScale <= 1.02 else { return }
        moveBy(1)
    }

    @objc private func handleSwipeRight() {
        guard scrollView.zoomScale <= 1.02 else { return }
        moveBy(-1)
    }

    private func moveBy(_ delta: Int) {
        let targetIndex = currentIndex + delta
        guard records.indices.contains(targetIndex) else { return }
        currentIndex = targetIndex
        currentRecordID = records[targetIndex].id
        isSavingCurrent = false
        loadCurrentBitmap()
        refreshMetaAndControls()
    }

    @objc private func deleteTapped() {
        guard let record = currentRecord else { return }
        let alert = UIAlertController(
            title: "删除这张照片？",
            message: "将从暗房相册永久删除（已存入系统相册的副本不受影响）。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.store.deleteShot(id: record.id)
        })
        present(alert, animated: true)
    }

    @objc private func shareTapped() {
        guard let record = currentRecord else { return }
        let fileURL = store.jpegURL(for: record.id)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = shareButton
        activity.popoverPresentationController?.sourceRect = shareButton.bounds
        present(activity, animated: true)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.05 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let w = scrollView.bounds.width / 2.4
            let h = scrollView.bounds.height / 2.4
            scrollView.zoom(to: CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h), animated: true)
        }
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }
}
