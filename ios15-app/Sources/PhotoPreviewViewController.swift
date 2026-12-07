import UIKit

/// 暗房全屏成片预览页：支持双指捏合缩放查看颗粒与光晕细节，未自动保存时可一键存入系统相册。
final class PhotoPreviewViewController: UIViewController, UIScrollViewDelegate {
    private var shot: DevelopedShot
    private let onSavedUpdate: ((DevelopedShot) -> Void)?

    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let infoLabel = UILabel()
    private let saveButton = UIButton(type: .system)

    init(shot: DevelopedShot, onSavedUpdate: ((DevelopedShot) -> Void)? = nil) {
        self.shot = shot
        self.onSavedUpdate = onSavedUpdate
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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
        imageView.image = shot.previewImage
        imageView.contentMode = .scaleAspectFit
        scrollView.addSubview(imageView)

        let closeButton = UIButton(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle("完成", for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        closeButton.setTitleColor(.white, for: .normal)
        closeButton.backgroundColor = UIColor(white: 0.14, alpha: 0.85)
        closeButton.layer.cornerRadius = 15
        closeButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(closeButton)

        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .bold)
        saveButton.layer.cornerRadius = 15
        saveButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        saveButton.backgroundColor = accent
        view.addSubview(saveButton)

        let infoBar = UIView()
        infoBar.translatesAutoresizingMaskIntoConstraints = false
        infoBar.backgroundColor = UIColor(white: 0.08, alpha: 0.86)
        infoBar.layer.cornerRadius = 12
        view.addSubview(infoBar)

        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        infoLabel.numberOfLines = 2
        infoLabel.textAlignment = .center
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        infoLabel.textColor = UIColor(white: 0.92, alpha: 1.0)
        infoBar.addSubview(infoLabel)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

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

            saveButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            saveButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),

            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            closeButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

            infoBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            infoBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            infoBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            infoBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),

            infoLabel.topAnchor.constraint(equalTo: infoBar.topAnchor, constant: 8),
            infoLabel.bottomAnchor.constraint(equalTo: infoBar.bottomAnchor, constant: -8),
            infoLabel.leadingAnchor.constraint(equalTo: infoBar.leadingAnchor, constant: 14),
            infoLabel.trailingAnchor.constraint(equalTo: infoBar.trailingAnchor, constant: -14)
        ])

        refreshSaveState()
    }

    private func refreshSaveState() {
        let evText = shot.exposureEV == 0
            ? "0.0 EV"
            : String(format: "%+.1f EV", shot.exposureEV)
        let agedText = shot.expiredYears >= 1
            ? " · 过期 \(Int(shot.expiredYears.rounded()))年"
            : ""
        let saveText = shot.savedToLibrary ? "已存入系统相册" : "仅暂存（未存相册）"
        infoLabel.text = "\(shot.stockName)\(agedText)  ·  \(evText)\n\(saveText)（显影 \(String(format: "%.1f", shot.elapsedSeconds)) 秒）"

        if shot.savedToLibrary {
            saveButton.setTitle("✓ 已存相册", for: .normal)
            saveButton.setTitleColor(UIColor(red: 0.34, green: 0.86, blue: 0.52, alpha: 1.0), for: .normal)
            saveButton.backgroundColor = UIColor(red: 0.08, green: 0.22, blue: 0.12, alpha: 0.92)
            saveButton.isEnabled = false
        } else {
            saveButton.setTitle("保存到相册", for: .normal)
            saveButton.setTitleColor(.black, for: .normal)
            saveButton.backgroundColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
            saveButton.isEnabled = true
        }
    }

    @objc private func saveTapped() {
        saveButton.isEnabled = false
        saveButton.setTitle("保存中…", for: .normal)
        FilmCameraProcessor.shared.saveToPhotoLibrary(shot.jpegData) { [weak self] success, errorMsg in
            guard let self else { return }
            if success {
                self.shot.savedToLibrary = true
                self.shot.saveErrorMessage = nil
                self.refreshSaveState()
                self.onSavedUpdate?(self.shot)
            } else {
                self.refreshSaveState()
                let alert = UIAlertController(
                    title: "保存失败",
                    message: errorMsg ?? "请检查系统相册权限",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "知道了", style: .default))
                self.present(alert, animated: true)
            }
        }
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
