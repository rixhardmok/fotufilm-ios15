import AVFoundation
import CoreImage
import FotufilmCore
import QuartzCore
import UIKit

/// 极简傻瓜胶片机主取景界面（专为 iPhone SE 1 代 320×568pt 屏幕优化）。
final class CameraViewController: UIViewController, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    private enum FlashChoice: Int, CaseIterable {
        case auto
        case on
        case off

        var title: String {
            switch self {
            case .auto: return "闪光:自动"
            case .on: return "闪光:开"
            case .off: return "闪光:关"
            }
        }

        var avFlashMode: AVCaptureDevice.FlashMode {
            switch self {
            case .auto: return .auto
            case .on: return .on
            case .off: return .off
            }
        }

        func next() -> FlashChoice {
            switch self {
            case .auto: return .on
            case .on: return .off
            case .off: return .auto
            }
        }
    }

    private let catalogue = FilmStockCatalogue.shared
    private let processor = FilmCameraProcessor.shared
    private let store = DarkroomRollStore.shared
    private let lutBaker = FilmPreviewLUTBaker()
    private let sessionQueue = DispatchQueue(label: "com.rixhardmok.fotufilmse.cameraSession")
    private let videoDataQueue = DispatchQueue(label: "com.rixhardmok.fotufilmse.videoFrame")

    private let captureSession = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let previewStateLock = NSLock()
    private var activeLUTData: Data?
    private var livePreviewEnabled: Bool = FilmStockCatalogue.shared.liveTonePreview
    private var isRenderingPreview = false
    private var isDevelopingInBackground = false
    private var developingTimer: Timer?
    private var developingStartTime: TimeInterval = 0
    private var developingPendingCount = 0
    private var lutDebounceWorkItem: DispatchWorkItem?
    private let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)
    private lazy var liveCIContext = CIContext()
    private var videoInput: AVCaptureDeviceInput?
    private var cameraPosition: AVCaptureDevice.Position = .back
    private var sessionConfigured = false

    private var currentStock: FilmStockEntry?
    private var flashChoice: FlashChoice = .auto
    private var exposureEV: Float = 0.0

    // MARK: - 界面控件
    private let topBar = UIView()
    private let flashButton = UIButton(type: .system)
    private let statusBadge = UILabel()
    private let flipButton = UIButton(type: .system)
    private let settingsButton = UIButton(type: .system)

    private let viewfinderContainer = UIView()
    private let previewView = CameraPreviewView()
    private let filteredPreviewView = UIImageView()
    private let gridOverlay = GridOverlayView()
    private let focusIndicator = UIView()
    private let shutterFlashView = UIView()
    private let evTintOverlay = UIView()
    private let stockWindowButton = UIButton(type: .system)
    private let stockColorDot = UIView()
    private let stockNameLabel = UILabel()
    private let permissionOverlay = UIView()
    private let permissionLabel = UILabel()

    private let controlsPanel = UIView()
    private let evTitleLabel = UILabel()
    private let evValueButton = UIButton(type: .system)
    private let evSlider = UISlider()
    private let thumbnailButton = UIButton(type: .custom)
    private let rollCountBadge = UILabel()
    private let shutterButton = ShutterButton()
    private let rollButton = UIButton(type: .system)

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        currentStock = catalogue.selectedEntry

        setupUI()
        refreshTopAndFilmUI()
        refreshThumbnailFromStore()
        configureCameraAuthorizationAndStart()
        syncLivePreviewState(immediateBake: true)
        catalogue.preloadAllInBackground(delaySeconds: 0.8)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRollChanged),
            name: DarkroomRollStore.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProcessorStatusChanged(_:)),
            name: FilmCameraProcessor.statusDidChangeNotification,
            object: nil
        )

        if !FotufilmEngine.isHalideBackendAvailable {
            updateStatusBadge(.failed(message: "底层 CPU 引擎未就绪"))
        } else if currentStock == nil {
            updateStatusBadge(.failed(message: catalogue.loadErrorText ?? "未找到胶卷配置"))
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sessionQueue.async { [weak self] in
            guard let self, self.sessionConfigured, !self.captureSession.isRunning else { return }
            self.captureSession.startRunning()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [weak self] in
            guard let self, self.captureSession.isRunning else { return }
            self.captureSession.stopRunning()
        }
    }

    // MARK: - 界面搭建（紧凑适配 4 英寸屏）
    private func setupUI() {
        let accent = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)

        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)

        configureCapsuleButton(flashButton, title: flashChoice.title)
        flashButton.addTarget(self, action: #selector(flashTapped), for: .touchUpInside)
        topBar.addSubview(flashButton)

        statusBadge.translatesAutoresizingMaskIntoConstraints = false
        statusBadge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        statusBadge.textAlignment = .center
        statusBadge.textColor = UIColor(white: 0.88, alpha: 1.0)
        statusBadge.backgroundColor = UIColor(white: 0.14, alpha: 0.9)
        statusBadge.layer.cornerRadius = 12
        statusBadge.clipsToBounds = true
        statusBadge.text = " 就绪 "
        topBar.addSubview(statusBadge)

        flipButton.translatesAutoresizingMaskIntoConstraints = false
        flipButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath.camera"), for: .normal)
        flipButton.tintColor = .white
        flipButton.backgroundColor = UIColor(white: 0.14, alpha: 0.9)
        flipButton.layer.cornerRadius = 14
        flipButton.addTarget(self, action: #selector(flipTapped), for: .touchUpInside)
        topBar.addSubview(flipButton)

        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.setImage(UIImage(systemName: "gearshape"), for: .normal)
        settingsButton.tintColor = .white
        settingsButton.backgroundColor = UIColor(white: 0.14, alpha: 0.9)
        settingsButton.layer.cornerRadius = 14
        settingsButton.addTarget(self, action: #selector(settingsTapped), for: .touchUpInside)
        topBar.addSubview(settingsButton)

        // 4:3 取景框（左右留出 8pt 暗房画框边距，既美观又为 4 英寸 SE 1 代留足底部快门空间）
        viewfinderContainer.translatesAutoresizingMaskIntoConstraints = false
        viewfinderContainer.backgroundColor = UIColor(white: 0.06, alpha: 1.0)
        viewfinderContainer.clipsToBounds = true
        viewfinderContainer.layer.cornerRadius = 10
        view.addSubview(viewfinderContainer)

        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.previewLayer.videoGravity = .resizeAspectFill
        previewView.previewLayer.session = captureSession
        viewfinderContainer.addSubview(previewView)

        filteredPreviewView.translatesAutoresizingMaskIntoConstraints = false
        filteredPreviewView.contentMode = .scaleAspectFill
        filteredPreviewView.clipsToBounds = true
        filteredPreviewView.isUserInteractionEnabled = false
        filteredPreviewView.isHidden = !catalogue.liveTonePreview
        viewfinderContainer.addSubview(filteredPreviewView)

        evTintOverlay.translatesAutoresizingMaskIntoConstraints = false
        evTintOverlay.isUserInteractionEnabled = false
        evTintOverlay.backgroundColor = .clear
        viewfinderContainer.addSubview(evTintOverlay)

        gridOverlay.translatesAutoresizingMaskIntoConstraints = false
        gridOverlay.isUserInteractionEnabled = false
        viewfinderContainer.addSubview(gridOverlay)

        focusIndicator.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        focusIndicator.layer.borderColor = accent.cgColor
        focusIndicator.layer.borderWidth = 1.5
        focusIndicator.layer.cornerRadius = 4
        focusIndicator.alpha = 0
        focusIndicator.isUserInteractionEnabled = false
        viewfinderContainer.addSubview(focusIndicator)

        shutterFlashView.translatesAutoresizingMaskIntoConstraints = false
        shutterFlashView.backgroundColor = .black
        shutterFlashView.alpha = 0
        shutterFlashView.isUserInteractionEnabled = false
        viewfinderContainer.addSubview(shutterFlashView)

        // 左下角复古胶片视窗胶囊（点按可直接换卷）
        stockWindowButton.translatesAutoresizingMaskIntoConstraints = false
        stockWindowButton.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 0.84)
        stockWindowButton.layer.cornerRadius = 14
        stockWindowButton.layer.borderWidth = 1
        stockWindowButton.layer.borderColor = UIColor(white: 0.30, alpha: 0.9).cgColor
        stockWindowButton.addTarget(self, action: #selector(rollTapped), for: .touchUpInside)
        viewfinderContainer.addSubview(stockWindowButton)

        stockColorDot.translatesAutoresizingMaskIntoConstraints = false
        stockColorDot.layer.cornerRadius = 4
        stockColorDot.isUserInteractionEnabled = false
        stockWindowButton.addSubview(stockColorDot)

        stockNameLabel.translatesAutoresizingMaskIntoConstraints = false
        stockNameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        stockNameLabel.textColor = .white
        stockNameLabel.isUserInteractionEnabled = false
        stockWindowButton.addSubview(stockNameLabel)

        let tapFocus = UITapGestureRecognizer(target: self, action: #selector(handleViewfinderTap(_:)))
        viewfinderContainer.addGestureRecognizer(tapFocus)

        // 权限引导遮罩
        permissionOverlay.translatesAutoresizingMaskIntoConstraints = false
        permissionOverlay.backgroundColor = UIColor(white: 0.08, alpha: 0.96)
        permissionOverlay.isHidden = true
        viewfinderContainer.addSubview(permissionOverlay)

        permissionLabel.translatesAutoresizingMaskIntoConstraints = false
        permissionLabel.text = "需要相机权限才能取景拍照\n请在“设置 → 胶片机”中开启相机权限"
        permissionLabel.numberOfLines = 0
        permissionLabel.textAlignment = .center
        permissionLabel.font = .systemFont(ofSize: 13, weight: .medium)
        permissionLabel.textColor = UIColor(white: 0.85, alpha: 1.0)
        permissionOverlay.addSubview(permissionLabel)

        let settingsBtn = UIButton(type: .system)
        settingsBtn.translatesAutoresizingMaskIntoConstraints = false
        settingsBtn.setTitle("前往设置", for: .normal)
        settingsBtn.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        settingsBtn.setTitleColor(.black, for: .normal)
        settingsBtn.backgroundColor = accent
        settingsBtn.layer.cornerRadius = 16
        settingsBtn.contentEdgeInsets = UIEdgeInsets(top: 7, left: 16, bottom: 7, right: 16)
        settingsBtn.addTarget(self, action: #selector(openSettingsTapped), for: .touchUpInside)
        permissionOverlay.addSubview(settingsBtn)

        // 底部操控台
        controlsPanel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controlsPanel)

        evTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        evTitleLabel.text = "曝光"
        evTitleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        evTitleLabel.textColor = UIColor(white: 0.72, alpha: 1.0)
        evTitleLabel.setContentHuggingPriority(.required, for: .horizontal)
        controlsPanel.addSubview(evTitleLabel)

        evValueButton.translatesAutoresizingMaskIntoConstraints = false
        evValueButton.setTitle("0.0 EV", for: .normal)
        evValueButton.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        evValueButton.setTitleColor(accent, for: .normal)
        evValueButton.contentHorizontalAlignment = .right
        evValueButton.setContentHuggingPriority(.required, for: .horizontal)
        evValueButton.addTarget(self, action: #selector(resetEVTapped), for: .touchUpInside)
        controlsPanel.addSubview(evValueButton)

        evSlider.translatesAutoresizingMaskIntoConstraints = false
        evSlider.minimumValue = -2.0
        evSlider.maximumValue = 2.0
        evSlider.value = 0.0
        evSlider.minimumTrackTintColor = accent
        evSlider.maximumTrackTintColor = UIColor(white: 0.28, alpha: 1.0)
        evSlider.thumbTintColor = .white
        evSlider.addTarget(self, action: #selector(evSliderChanged), for: .valueChanged)
        controlsPanel.addSubview(evSlider)

        thumbnailButton.translatesAutoresizingMaskIntoConstraints = false
        thumbnailButton.backgroundColor = UIColor(white: 0.14, alpha: 1.0)
        thumbnailButton.layer.cornerRadius = 8
        thumbnailButton.layer.borderWidth = 1
        thumbnailButton.layer.borderColor = UIColor(white: 0.30, alpha: 1.0).cgColor
        thumbnailButton.clipsToBounds = true
        thumbnailButton.imageView?.contentMode = .scaleAspectFill
        thumbnailButton.setImage(UIImage(systemName: "photo.on.rectangle"), for: .normal)
        thumbnailButton.tintColor = UIColor(white: 0.58, alpha: 1.0)
        thumbnailButton.addTarget(self, action: #selector(thumbnailTapped), for: .touchUpInside)
        controlsPanel.addSubview(thumbnailButton)

        rollCountBadge.translatesAutoresizingMaskIntoConstraints = false
        rollCountBadge.backgroundColor = accent
        rollCountBadge.textColor = .black
        rollCountBadge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        rollCountBadge.textAlignment = .center
        rollCountBadge.layer.cornerRadius = 9
        rollCountBadge.clipsToBounds = true
        rollCountBadge.isUserInteractionEnabled = false
        rollCountBadge.isHidden = true
        controlsPanel.addSubview(rollCountBadge)

        shutterButton.translatesAutoresizingMaskIntoConstraints = false
        shutterButton.addTarget(self, action: #selector(shutterTapped), for: .touchUpInside)
        controlsPanel.addSubview(shutterButton)

        rollButton.translatesAutoresizingMaskIntoConstraints = false
        rollButton.setTitle("换胶卷", for: .normal)
        rollButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        rollButton.setTitleColor(.white, for: .normal)
        rollButton.backgroundColor = UIColor(white: 0.16, alpha: 1.0)
        rollButton.layer.cornerRadius = 18
        rollButton.layer.borderWidth = 1
        rollButton.layer.borderColor = UIColor(white: 0.32, alpha: 1.0).cgColor
        rollButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        rollButton.addTarget(self, action: #selector(rollTapped), for: .touchUpInside)
        controlsPanel.addSubview(rollButton)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            topBar.heightAnchor.constraint(equalToConstant: 36),

            flashButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            flashButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            flashButton.heightAnchor.constraint(equalToConstant: 26),

            settingsButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            settingsButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            settingsButton.widthAnchor.constraint(equalToConstant: 32),
            settingsButton.heightAnchor.constraint(equalToConstant: 28),

            flipButton.trailingAnchor.constraint(equalTo: settingsButton.leadingAnchor, constant: -6),
            flipButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            flipButton.widthAnchor.constraint(equalToConstant: 32),
            flipButton.heightAnchor.constraint(equalToConstant: 28),

            statusBadge.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            statusBadge.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            statusBadge.heightAnchor.constraint(equalToConstant: 24),
            statusBadge.leadingAnchor.constraint(greaterThanOrEqualTo: flashButton.trailingAnchor, constant: 6),
            statusBadge.trailingAnchor.constraint(lessThanOrEqualTo: flipButton.leadingAnchor, constant: -6),

            viewfinderContainer.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6),
            viewfinderContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            viewfinderContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            viewfinderContainer.heightAnchor.constraint(equalTo: viewfinderContainer.widthAnchor, multiplier: 4.0 / 3.0),

            previewView.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            previewView.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),
            previewView.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),

            filteredPreviewView.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            filteredPreviewView.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            filteredPreviewView.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),
            filteredPreviewView.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),

            evTintOverlay.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            evTintOverlay.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            evTintOverlay.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),
            evTintOverlay.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),

            gridOverlay.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            gridOverlay.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            gridOverlay.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),
            gridOverlay.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),

            shutterFlashView.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            shutterFlashView.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            shutterFlashView.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),
            shutterFlashView.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),

            stockWindowButton.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor, constant: 10),
            stockWindowButton.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor, constant: -10),
            stockWindowButton.heightAnchor.constraint(equalToConstant: 28),

            stockColorDot.leadingAnchor.constraint(equalTo: stockWindowButton.leadingAnchor, constant: 9),
            stockColorDot.centerYAnchor.constraint(equalTo: stockWindowButton.centerYAnchor),
            stockColorDot.widthAnchor.constraint(equalToConstant: 8),
            stockColorDot.heightAnchor.constraint(equalToConstant: 8),

            stockNameLabel.leadingAnchor.constraint(equalTo: stockColorDot.trailingAnchor, constant: 6),
            stockNameLabel.trailingAnchor.constraint(equalTo: stockWindowButton.trailingAnchor, constant: -10),
            stockNameLabel.centerYAnchor.constraint(equalTo: stockWindowButton.centerYAnchor),

            permissionOverlay.topAnchor.constraint(equalTo: viewfinderContainer.topAnchor),
            permissionOverlay.leadingAnchor.constraint(equalTo: viewfinderContainer.leadingAnchor),
            permissionOverlay.trailingAnchor.constraint(equalTo: viewfinderContainer.trailingAnchor),
            permissionOverlay.bottomAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor),

            permissionLabel.centerXAnchor.constraint(equalTo: permissionOverlay.centerXAnchor),
            permissionLabel.centerYAnchor.constraint(equalTo: permissionOverlay.centerYAnchor, constant: -18),
            permissionLabel.leadingAnchor.constraint(equalTo: permissionOverlay.leadingAnchor, constant: 24),
            permissionLabel.trailingAnchor.constraint(equalTo: permissionOverlay.trailingAnchor, constant: -24),

            settingsBtn.topAnchor.constraint(equalTo: permissionLabel.bottomAnchor, constant: 14),
            settingsBtn.centerXAnchor.constraint(equalTo: permissionOverlay.centerXAnchor),

            controlsPanel.topAnchor.constraint(equalTo: viewfinderContainer.bottomAnchor, constant: 4),
            controlsPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            controlsPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            controlsPanel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),

            evSlider.topAnchor.constraint(equalTo: controlsPanel.topAnchor, constant: 1),
            evSlider.heightAnchor.constraint(equalToConstant: 28),
            evTitleLabel.leadingAnchor.constraint(equalTo: controlsPanel.leadingAnchor),
            evTitleLabel.centerYAnchor.constraint(equalTo: evSlider.centerYAnchor),
            evSlider.leadingAnchor.constraint(equalTo: evTitleLabel.trailingAnchor, constant: 8),
            evValueButton.leadingAnchor.constraint(equalTo: evSlider.trailingAnchor, constant: 8),
            evValueButton.trailingAnchor.constraint(equalTo: controlsPanel.trailingAnchor),
            evValueButton.centerYAnchor.constraint(equalTo: evSlider.centerYAnchor),
            evValueButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),

            shutterButton.topAnchor.constraint(greaterThanOrEqualTo: evSlider.bottomAnchor, constant: 2),
            shutterButton.centerXAnchor.constraint(equalTo: controlsPanel.centerXAnchor),
            shutterButton.bottomAnchor.constraint(equalTo: controlsPanel.bottomAnchor, constant: -2),
            shutterButton.widthAnchor.constraint(equalToConstant: 60),
            shutterButton.heightAnchor.constraint(equalToConstant: 60),

            thumbnailButton.leadingAnchor.constraint(equalTo: controlsPanel.leadingAnchor),
            thumbnailButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            thumbnailButton.widthAnchor.constraint(equalToConstant: 48),
            thumbnailButton.heightAnchor.constraint(equalToConstant: 48),

            rollCountBadge.centerXAnchor.constraint(equalTo: thumbnailButton.trailingAnchor, constant: -2),
            rollCountBadge.centerYAnchor.constraint(equalTo: thumbnailButton.topAnchor, constant: 2),
            rollCountBadge.heightAnchor.constraint(equalToConstant: 18),
            rollCountBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),

            rollButton.trailingAnchor.constraint(equalTo: controlsPanel.trailingAnchor),
            rollButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor),
            rollButton.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func configureCapsuleButton(_ button: UIButton, title: String) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = UIColor(white: 0.14, alpha: 0.9)
        button.layer.cornerRadius = 13
        button.contentEdgeInsets = UIEdgeInsets(top: 4, left: 9, bottom: 4, right: 9)
    }

    private func refreshTopAndFilmUI() {
        flashButton.setTitle(flashChoice.title, for: .normal)
        if let currentStock {
            stockColorDot.backgroundColor = currentStock.badgeColor
            let agedYears = Int(catalogue.expiredYears.rounded())
            if agedYears > 0 {
                stockNameLabel.text = "\(currentStock.definition.name) · 过期\(agedYears)年 ▾"
            } else {
                stockNameLabel.text = "\(currentStock.definition.name) ▾"
            }
        } else {
            stockColorDot.backgroundColor = .gray
            stockNameLabel.text = "无胶卷"
        }
    }

    private func syncLivePreviewState(immediateBake: Bool) {
        let enabled = catalogue.liveTonePreview
        previewStateLock.lock()
        livePreviewEnabled = enabled
        if !enabled {
            activeLUTData = nil
        }
        previewStateLock.unlock()

        if !enabled {
            lutDebounceWorkItem?.cancel()
            filteredPreviewView.image = nil
            filteredPreviewView.isHidden = true
            evTintOverlay.isHidden = false
            return
        }
        scheduleLUTBake(immediate: immediateBake)
    }

    private func scheduleLUTBake(immediate: Bool) {
        guard catalogue.liveTonePreview, let stock = currentStock else { return }
        lutDebounceWorkItem?.cancel()
        let ev = exposureEV
        let aged = catalogue.expiredYears
        let def = stock.definition

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lutBaker.bakeAsync(
                stockDefinition: def,
                exposureEV: ev,
                expiredYears: aged
            ) { [weak self] lutData in
                guard let self else { return }
                self.previewStateLock.lock()
                let stillEnabled = self.livePreviewEnabled
                self.activeLUTData = stillEnabled ? lutData : nil
                self.previewStateLock.unlock()
                if stillEnabled && lutData != nil {
                    self.evTintOverlay.isHidden = true
                }
            }
        }
        lutDebounceWorkItem = work
        if immediate {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
        }
    }

    // MARK: - 相机权限与会话管理
    private func configureCameraAuthorizationAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            permissionOverlay.isHidden = true
            startCaptureSession(position: cameraPosition)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.permissionOverlay.isHidden = granted
                    if granted {
                        self.startCaptureSession(position: self.cameraPosition)
                    }
                }
            }
        default:
            permissionOverlay.isHidden = false
        }
    }

    private func startCaptureSession(position: AVCaptureDevice.Position) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.captureSession.beginConfiguration()
            self.captureSession.sessionPreset = .photo

            if let existingInput = self.videoInput {
                self.captureSession.removeInput(existingInput)
                self.videoInput = nil
            }

            let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
                ?? AVCaptureDevice.default(for: .video)

            if let device, let input = try? AVCaptureDeviceInput(device: device),
               self.captureSession.canAddInput(input) {
                self.captureSession.addInput(input)
                self.videoInput = input
            }

            if !self.captureSession.outputs.contains(self.photoOutput),
               self.captureSession.canAddOutput(self.photoOutput) {
                self.captureSession.addOutput(self.photoOutput)
                self.photoOutput.isHighResolutionCaptureEnabled = true
            }

            if !self.captureSession.outputs.contains(self.videoDataOutput) {
                self.videoDataOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                self.videoDataOutput.alwaysDiscardsLateVideoFrames = true
                self.videoDataOutput.setSampleBufferDelegate(self, queue: self.videoDataQueue)
                if self.captureSession.canAddOutput(self.videoDataOutput) {
                    self.captureSession.addOutput(self.videoDataOutput)
                }
            }
            if let connection = self.videoDataOutput.connection(with: .video) {
                if connection.isVideoOrientationSupported {
                    connection.videoOrientation = .portrait
                }
                if connection.isVideoMirroringSupported {
                    connection.isVideoMirrored = (position == .front)
                }
            }

            self.captureSession.commitConfiguration()
            self.sessionConfigured = true
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
        }
    }

    // MARK: - 拍照与暗房后台显影
    @objc private func shutterTapped() {
        guard let stock = currentStock else {
            updateStatusBadge(.failed(message: "未加载胶卷"))
            return
        }
        guard FotufilmEngine.isHalideBackendAvailable else {
            updateStatusBadge(.failed(message: "引擎不可用"))
            return
        }
        guard sessionConfigured else { return }

        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.impactOccurred()
        animateShutterBlink()

        let settings = AVCapturePhotoSettings()
        settings.isHighResolutionPhotoEnabled = true
        let desiredFlash = flashChoice.avFlashMode
        if photoOutput.supportedFlashModes.contains(desiredFlash) {
            settings.flashMode = desiredFlash
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
        _ = stock
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        previewStateLock.lock()
        let canRenderPreview = livePreviewEnabled && !isRenderingPreview && !isDevelopingInBackground
        let lutData = activeLUTData
        if canRenderPreview && lutData != nil {
            isRenderingPreview = true
        }
        previewStateLock.unlock()

        guard canRenderPreview, let lutData else {
            return
        }

        var previewImage: UIImage?
        autoreleasepool {
            var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let extent = ciImage.extent
            let maxEdge = max(extent.width, extent.height)
            if maxEdge > 640, maxEdge > 0 {
                let scale = 640.0 / maxEdge
                ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
            if let filter = CIFilter(name: "CIColorCubeWithColorSpace") {
                filter.setValue(ciImage, forKey: kCIInputImageKey)
                filter.setValue(FilmPreviewLUTBaker.dimension, forKey: "inputCubeDimension")
                filter.setValue(lutData, forKey: "inputCubeData")
                if let srgbSpace {
                    filter.setValue(srgbSpace, forKey: "inputColorSpace")
                }
                if let out = filter.outputImage,
                   let cg = liveCIContext.createCGImage(out, from: out.extent) {
                    previewImage = UIImage(cgImage: cg)
                }
            }
        }

        previewStateLock.lock()
        isRenderingPreview = false
        let stillEnabled = livePreviewEnabled
        previewStateLock.unlock()

        if let previewImage, stillEnabled {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.catalogue.liveTonePreview else { return }
                self.filteredPreviewView.image = previewImage
                if self.filteredPreviewView.isHidden {
                    self.filteredPreviewView.isHidden = false
                }
                self.evTintOverlay.isHidden = true
            }
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            DispatchQueue.main.async {
                self.updateStatusBadge(.failed(message: "取景失败：\(error.localizedDescription)"))
            }
            return
        }
        guard let jpegData = photo.fileDataRepresentation() else { return }
        enqueueDevelop(jpegData: jpegData)
    }

    @discardableResult
    private func enqueueDevelop(jpegData: Data) -> Bool {
        guard let stock = currentStock else { return false }
        let ev = exposureEV
        let aged = catalogue.expiredYears
        let longEdge = catalogue.qualityMode.maxLongEdge
        let autoSave = catalogue.autoSaveToLibrary
        let enqueued = processor.enqueueCapture(
            jpegData: jpegData,
            stockDefinition: stock.definition,
            exposureEV: ev,
            expiredYears: aged,
            maxLongEdge: longEdge,
            autoSaveToLibrary: autoSave
        )

        if !enqueued {
            DispatchQueue.main.async {
                self.updateStatusBadge(.failed(message: "暗房排队已满，稍候再拍"))
            }
        }
        return enqueued
    }

    private func animateShutterBlink() {
        shutterFlashView.alpha = 0.88
        UIView.animate(withDuration: 0.16) {
            self.shutterFlashView.alpha = 0.0
        }
    }

    private func setBackgroundDeveloping(_ developing: Bool, pendingCount: Int) {
        previewStateLock.lock()
        isDevelopingInBackground = developing
        previewStateLock.unlock()

        if developing {
            // 冲洗期间让出 100% A9 CPU 算力，取景框切回零开销原生硬件预览层保持 60fps 顺滑取景
            filteredPreviewView.isHidden = true
            evTintOverlay.isHidden = false

            let countDecreased = pendingCount < developingPendingCount
            developingPendingCount = pendingCount
            if developingTimer == nil || countDecreased {
                developingStartTime = ProcessInfo.processInfo.systemUptime
            }
            if developingTimer == nil {
                developingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    self?.refreshDevelopingBadgeText()
                }
            }
            refreshDevelopingBadgeText()
        } else {
            developingPendingCount = 0
            developingTimer?.invalidate()
            developingTimer = nil
        }
    }

    private func refreshDevelopingBadgeText() {
        let elapsed = max(0, Int((ProcessInfo.processInfo.systemUptime - developingStartTime).rounded(.down)))
        if developingPendingCount > 1 {
            statusBadge.text = " 冲洗(\(developingPendingCount)) \(elapsed)s "
        } else {
            statusBadge.text = " 冲洗中 \(elapsed)s "
        }
    }

    @objc private func handleRollChanged() {
        refreshThumbnailFromStore()
    }

    @objc private func handleProcessorStatusChanged(_ notification: Notification) {
        guard let status = notification.userInfo?["status"] as? DarkroomStatus else { return }
        updateStatusBadge(status)
    }

    private func refreshThumbnailFromStore() {
        let all = store.records
        let total = all.count
        if total > 0, let latest = all.first {
            rollCountBadge.text = total > 99 ? "99+" : " \(total) "
            rollCountBadge.isHidden = false
            if let thumb = store.thumbnailImage(for: latest.id) {
                thumbnailButton.setImage(thumb, for: .normal)
                thumbnailButton.imageView?.contentMode = .scaleAspectFill
                thumbnailButton.tintColor = .clear
            }
        } else {
            rollCountBadge.isHidden = true
            thumbnailButton.setImage(UIImage(systemName: "photo.on.rectangle"), for: .normal)
            thumbnailButton.imageView?.contentMode = .scaleAspectFit
            thumbnailButton.tintColor = UIColor(white: 0.58, alpha: 1.0)
        }
    }

    private func updateStatusBadge(_ status: DarkroomStatus) {
        switch status {
        case .ready:
            setBackgroundDeveloping(false, pendingCount: 0)
            statusBadge.text = " 就绪 "
            statusBadge.textColor = UIColor(white: 0.88, alpha: 1.0)
            statusBadge.backgroundColor = UIColor(white: 0.14, alpha: 0.9)
        case let .developing(count):
            statusBadge.textColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
            statusBadge.backgroundColor = UIColor(red: 0.24, green: 0.19, blue: 0.06, alpha: 0.95)
            setBackgroundDeveloping(true, pendingCount: count)
        case let .saved(_, seconds):
            setBackgroundDeveloping(false, pendingCount: 0)
            statusBadge.text = " ✓已存 \(String(format: "%.1fs", seconds)) "
            statusBadge.textColor = UIColor(red: 0.34, green: 0.86, blue: 0.52, alpha: 1.0)
            statusBadge.backgroundColor = UIColor(red: 0.08, green: 0.22, blue: 0.12, alpha: 0.95)
        case let .developedReady(_, seconds):
            setBackgroundDeveloping(false, pendingCount: 0)
            statusBadge.text = " ✓已冲 \(String(format: "%.1fs", seconds)) "
            statusBadge.textColor = UIColor(red: 0.96, green: 0.72, blue: 0.22, alpha: 1.0)
            statusBadge.backgroundColor = UIColor(red: 0.22, green: 0.18, blue: 0.06, alpha: 0.95)
        case let .failed(message):
            setBackgroundDeveloping(false, pendingCount: 0)
            statusBadge.text = " ! 注意 "
            statusBadge.textColor = UIColor(red: 1.0, green: 0.45, blue: 0.42, alpha: 1.0)
            statusBadge.backgroundColor = UIColor(red: 0.26, green: 0.08, blue: 0.08, alpha: 0.95)
            if presentedViewController == nil {
                let alert = UIAlertController(title: "提示", message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "知道了", style: .default))
                present(alert, animated: true)
            }
        }
    }

    // MARK: - 交互事件
    @objc private func flashTapped() {
        flashChoice = flashChoice.next()
        refreshTopAndFilmUI()
    }

    @objc private func settingsTapped() {
        let settingsVC = SettingsViewController { [weak self] in
            guard let self else { return }
            self.refreshTopAndFilmUI()
            self.syncLivePreviewState(immediateBake: true)
        }
        if let sheet = settingsVC.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        present(settingsVC, animated: true)
    }

    @objc private func flipTapped() {
        cameraPosition = (cameraPosition == .back) ? .front : .back
        startCaptureSession(position: cameraPosition)
    }

    @objc private func evSliderChanged() {
        let stepped = (evSlider.value * 3.0).rounded() / 3.0
        evSlider.value = stepped
        exposureEV = stepped
        updateEVDisplay()
        scheduleLUTBake(immediate: false)
    }

    @objc private func resetEVTapped() {
        exposureEV = 0.0
        evSlider.setValue(0.0, animated: true)
        updateEVDisplay()
        scheduleLUTBake(immediate: true)
    }

    private func updateEVDisplay() {
        if abs(exposureEV) < 0.05 {
            exposureEV = 0.0
            evValueButton.setTitle("0.0 EV", for: .normal)
            evTintOverlay.backgroundColor = .clear
        } else {
            evValueButton.setTitle(String(format: "%+.1f EV", exposureEV), for: .normal)
            if exposureEV > 0 {
                let alpha = CGFloat(min(0.22, Double(exposureEV) * 0.11))
                evTintOverlay.backgroundColor = UIColor(white: 1.0, alpha: alpha)
            } else {
                let alpha = CGFloat(min(0.32, Double(-exposureEV) * 0.16))
                evTintOverlay.backgroundColor = UIColor(white: 0.0, alpha: alpha)
            }
        }
    }

    @objc private func handleViewfinderTap(_ gesture: UITapGestureRecognizer) {
        let pointInPreview = gesture.location(in: previewView)
        let devicePoint = previewView.previewLayer.captureDevicePointConverted(fromLayerPoint: pointInPreview)

        focusIndicator.center = gesture.location(in: viewfinderContainer)
        focusIndicator.transform = CGAffineTransform(scaleX: 1.25, y: 1.25)
        focusIndicator.alpha = 1.0
        UIView.animate(withDuration: 0.22) {
            self.focusIndicator.transform = .identity
        } completion: { _ in
            UIView.animate(withDuration: 0.25, delay: 0.55) {
                self.focusIndicator.alpha = 0.0
            }
        }

        sessionQueue.async { [weak self] in
            guard let device = self?.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch {
                // 个别镜头不支持定点测光时静默忽略
            }
        }
    }

    @objc private func rollTapped() {
        let picker = FilmRollPickerViewController(
            selectedID: currentStock?.id ?? "portra400",
            expiredYears: catalogue.expiredYears,
            onSelect: { [weak self] chosen in
                guard let self else { return }
                self.currentStock = chosen
                self.catalogue.select(stockID: chosen.id)
                self.refreshTopAndFilmUI()
                self.scheduleLUTBake(immediate: true)
            },
            onExpiredYearsChanged: { [weak self] _ in
                guard let self else { return }
                self.refreshTopAndFilmUI()
                self.scheduleLUTBake(immediate: false)
            }
        )
        if let sheet = picker.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        present(picker, animated: true)
    }

    @objc private func thumbnailTapped() {
        let rollVC = DarkroomRollViewController { [weak self] importedData in
            self?.enqueueDevelop(jpegData: importedData) ?? false
        }
        let nav = UINavigationController(rootViewController: rollVC)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
    }

    @objc private func openSettingsTapped() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

private final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private final class GridOverlayView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setStrokeColor(UIColor(white: 1.0, alpha: 0.14).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1...2 {
            let x = rect.width * CGFloat(i) / 3.0
            let y = rect.height * CGFloat(i) / 3.0
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: rect.height))
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: rect.width, y: y))
        }
        ctx.strokePath()
    }
}

private final class ShutterButton: UIControl {
    private let outerRing = UIView()
    private let innerDisc = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        outerRing.translatesAutoresizingMaskIntoConstraints = false
        outerRing.isUserInteractionEnabled = false
        outerRing.layer.cornerRadius = 30
        outerRing.layer.borderWidth = 3
        outerRing.layer.borderColor = UIColor.white.cgColor
        addSubview(outerRing)

        innerDisc.translatesAutoresizingMaskIntoConstraints = false
        innerDisc.isUserInteractionEnabled = false
        innerDisc.backgroundColor = .white
        innerDisc.layer.cornerRadius = 24
        addSubview(innerDisc)

        NSLayoutConstraint.activate([
            outerRing.topAnchor.constraint(equalTo: topAnchor),
            outerRing.leadingAnchor.constraint(equalTo: leadingAnchor),
            outerRing.trailingAnchor.constraint(equalTo: trailingAnchor),
            outerRing.bottomAnchor.constraint(equalTo: bottomAnchor),

            innerDisc.centerXAnchor.constraint(equalTo: centerXAnchor),
            innerDisc.centerYAnchor.constraint(equalTo: centerYAnchor),
            innerDisc.widthAnchor.constraint(equalToConstant: 48),
            innerDisc.heightAnchor.constraint(equalToConstant: 48)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.08) {
                self.innerDisc.transform = self.isHighlighted
                    ? CGAffineTransform(scaleX: 0.88, y: 0.88)
                    : .identity
                self.innerDisc.alpha = self.isHighlighted ? 0.78 : 1.0
            }
        }
    }
}
