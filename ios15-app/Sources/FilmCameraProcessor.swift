import CoreGraphics
import FotufilmCore
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// 单张胶片成片结果（已自动写入 DarkroomRollStore 磁盘底片库）。
struct DevelopedShot {
    let record: DarkroomShotRecord
    let previewImage: UIImage
}

/// 暗房后台冲洗状态。
enum DarkroomStatus {
    case ready
    case developing(pendingCount: Int)
    case saved(stockName: String, seconds: Double)
    case developedReady(stockName: String, seconds: Double)
    case failed(message: String)
}

/// 纯 CPU 离线胶片显影与相册保存管线（专为 iPhone SE 1 代 2GB 内存优化）。
/// - 显影使用串行队列并最多允许 5 张排队，同时逐段释放中间浮点缓冲防止内存超限闪退；
/// - 存入系统相册拆分为独立 `saveQueue`，点击保存即时执行，绝不被后台第 2 张冲洗阻塞。
final class FilmCameraProcessor {
    static let shared = FilmCameraProcessor()
    static let statusDidChangeNotification = Notification.Name("FotufilmSE.DarkroomStatusDidChange")

    private let developQueue = DispatchQueue(label: "com.rixhardmok.fotufilmse.develop", qos: .userInitiated)
    private let saveQueue = DispatchQueue(label: "com.rixhardmok.fotufilmse.photoSave", qos: .userInitiated)
    private let stateLock = NSLock()
    private var pendingJobs = 0
    private let maxPendingJobs = 5
    private var currentStatus: DarkroomStatus = .ready

    var pendingJobCount: Int {
        stateLock.syncLocked { pendingJobs }
    }

    var lastStatus: DarkroomStatus {
        stateLock.syncLocked { currentStatus }
    }

    private init() {}

    /// 将刚刚拍摄或从相册导入的图片数据放入暗房后台队列冲洗，洗完后自动写入磁盘底片库，并按需自动存入系统相册。
    /// 若队列已积压达到上限（5 张），立即返回 `false` 以保护 2GB 设备内存安全。
    @discardableResult
    func enqueueCapture(
        jpegData: Data,
        stockDefinition: FilmStockDefinition,
        exposureEV: Float,
        expiredYears: Float,
        maxLongEdge: Int,
        autoSaveToLibrary: Bool,
        onStatus: ((DarkroomStatus) -> Void)? = nil,
        onFinished: ((DevelopedShot) -> Void)? = nil
    ) -> Bool {
        let acceptedCount: Int? = stateLock.syncLocked {
            guard pendingJobs < maxPendingJobs else { return nil }
            pendingJobs += 1
            return pendingJobs
        }
        guard let initialCount = acceptedCount else {
            return false
        }

        publishStatus(.developing(pendingCount: initialCount), handler: onStatus)

        developQueue.async { [weak self] in
            guard let self else { return }
            let start = ProcessInfo.processInfo.systemUptime

            let result: Result<DevelopedShot, Error> = autoreleasepool {
                do {
                    let developed = try self.processSynchronously(
                        jpegData: jpegData,
                        stockDefinition: stockDefinition,
                        exposureEV: exposureEV,
                        expiredYears: expiredYears,
                        maxLongEdge: maxLongEdge
                    )
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    var saved = false
                    var saveError: String? = nil
                    if autoSaveToLibrary {
                        (saved, saveError) = self.saveJPEGToPhotoLibrary(developed.jpegData)
                    }
                    guard let record = DarkroomRollStore.shared.addShot(
                        jpegData: developed.jpegData,
                        stockName: stockDefinition.name,
                        exposureEV: exposureEV,
                        expiredYears: expiredYears,
                        elapsedSeconds: elapsed,
                        pixelWidth: developed.width,
                        pixelHeight: developed.height,
                        savedToLibrary: saved
                    ) else {
                        throw NSError(
                            domain: "FotufilmSE",
                            code: 11,
                            userInfo: [NSLocalizedDescriptionKey: "保存底片到暗房相册失败，请检查存储空间"]
                        )
                    }
                    if let saveError {
                        // 即使自动存系统相册被拒，底片也已安全保存在暗房相册中
                        _ = saveError
                    }
                    let shot = DevelopedShot(record: record, previewImage: developed.previewImage)
                    return .success(shot)
                } catch {
                    return .failure(error)
                }
            }

            let remaining = self.stateLock.syncLocked { () -> Int in
                self.pendingJobs = max(0, self.pendingJobs - 1)
                return self.pendingJobs
            }

            switch result {
            case let .success(shot):
                DispatchQueue.main.async {
                    onFinished?(shot)
                }
                if remaining > 0 {
                    self.publishStatus(.developing(pendingCount: remaining), handler: onStatus)
                } else if shot.record.savedToLibrary {
                    self.publishStatus(
                        .saved(stockName: shot.record.stockName, seconds: shot.record.elapsedSeconds),
                        handler: onStatus
                    )
                } else {
                    self.publishStatus(
                        .developedReady(stockName: shot.record.stockName, seconds: shot.record.elapsedSeconds),
                        handler: onStatus
                    )
                }
            case let .failure(error):
                if remaining > 0 {
                    self.publishStatus(.developing(pendingCount: remaining), handler: onStatus)
                } else {
                    self.publishStatus(.failed(message: "显影失败：\(error.localizedDescription)"), handler: onStatus)
                }
            }
        }
        return true
    }

    /// 在独立保存队列中把暗房底片写入 iPhone 系统相册，绝不被后台显影队列阻塞。
    func saveRecordToPhotoLibrary(_ recordID: UUID, completion: @escaping (Bool, String?) -> Void) {
        saveQueue.async { [weak self] in
            guard let self else { return }
            guard let data = DarkroomRollStore.shared.jpegData(for: recordID) else {
                DispatchQueue.main.async {
                    completion(false, "未找到本地底片文件，可能已被删除")
                }
                return
            }
            let (ok, err) = self.saveJPEGToPhotoLibrary(data)
            if ok {
                DarkroomRollStore.shared.markSaved(id: recordID)
            }
            DispatchQueue.main.async {
                completion(ok, err)
            }
        }
    }

    /// 在独立保存队列中把所有尚未保存的暗房底片批量写入系统相册。
    func saveAllUnsavedToPhotoLibrary(completion: @escaping (_ savedCount: Int, _ failedMessage: String?) -> Void) {
        let unsavedIDs = DarkroomRollStore.shared.records
            .filter { !$0.savedToLibrary }
            .map(\.id)

        guard !unsavedIDs.isEmpty else {
            DispatchQueue.main.async {
                completion(0, nil)
            }
            return
        }

        saveQueue.async { [weak self] in
            guard let self else { return }
            var savedCount = 0
            var firstError: String?

            for id in unsavedIDs {
                autoreleasepool {
                    guard let data = DarkroomRollStore.shared.jpegData(for: id) else { return }
                    let (ok, err) = self.saveJPEGToPhotoLibrary(data)
                    if ok {
                        savedCount += 1
                        DarkroomRollStore.shared.markSaved(id: id)
                    } else if firstError == nil {
                        firstError = err
                    }
                }
                if firstError != nil && savedCount == 0 {
                    // 常见于无相册权限，避免重复请求弹窗
                    break
                }
            }

            DispatchQueue.main.async {
                completion(savedCount, firstError)
            }
        }
    }

    private func publishStatus(_ status: DarkroomStatus, handler: ((DarkroomStatus) -> Void)?) {
        stateLock.syncLocked {
            currentStatus = status
        }
        DispatchQueue.main.async {
            handler?(status)
            NotificationCenter.default.post(
                name: Self.statusDidChangeNotification,
                object: self,
                userInfo: ["status": status]
            )
        }
    }

    private func processSynchronously(
        jpegData: Data,
        stockDefinition: FilmStockDefinition,
        exposureEV: Float,
        expiredYears: Float,
        maxLongEdge: Int
    ) throws -> (jpegData: Data, previewImage: UIImage, width: Int, height: Int) {
        // 1. 直接按目标长边降采样解码，并自动根据 EXIF 方向扶正，避免先分配超大原图再缩放。
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
            throw NSError(domain: "FotufilmSE", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法读取拍摄照片"])
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgSource = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw NSError(domain: "FotufilmSE", code: 2, userInfo: [NSLocalizedDescriptionKey: "解码照片像素失败"])
        }

        let width = cgSource.width
        let height = cgSource.height
        guard width > 0, height > 0 else {
            throw NSError(domain: "FotufilmSE", code: 3, userInfo: [NSLocalizedDescriptionKey: "照片尺寸无效"])
        }

        // 2. 渲染到 8-bit Display P3 位图并转换为引擎所需的线性 Rec.2020 平面浮点缓存；
        // 用内部作用域确保显影开始前立即释放 8-bit 源缓冲，最大化压低 2GB 内存峰值。
        let pixelCount = width * height
        var linearPlanes: ImageBuffer?
        do {
            guard let p3Space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB) else {
                throw NSError(domain: "FotufilmSE", code: 4, userInfo: [NSLocalizedDescriptionKey: "色彩空间初始化失败"])
            }
            var rgba8 = [UInt8](repeating: 0, count: pixelCount * 4)
            let drawn = rgba8.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                guard let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: p3Space,
                    bitmapInfo: bitmapInfo
                ) else { return false }
                ctx.interpolationQuality = .high
                ctx.draw(cgSource, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else {
                throw NSError(domain: "FotufilmSE", code: 5, userInfo: [NSLocalizedDescriptionKey: "生成输入像素失败"])
            }

            var planeR = [Float](repeating: 0, count: pixelCount)
            var planeG = [Float](repeating: 0, count: pixelCount)
            var planeB = [Float](repeating: 0, count: pixelCount)
            let lut = Self.srgbDecodeTable

            rgba8.withUnsafeBufferPointer { srcBuf in
                planeR.withUnsafeMutableBufferPointer { rBuf in
                    planeG.withUnsafeMutableBufferPointer { gBuf in
                        planeB.withUnsafeMutableBufferPointer { bBuf in
                            guard let src = srcBuf.baseAddress,
                                  let rr = rBuf.baseAddress,
                                  let gg = gBuf.baseAddress,
                                  let bb = bBuf.baseAddress else { return }
                            DispatchQueue.concurrentPerform(iterations: height) { y in
                                let row = y * width
                                for x in 0..<width {
                                    let idx = row + x
                                    let base = idx * 4
                                    let p3 = SIMD3<Float>(
                                        lut[Int(src[base])],
                                        lut[Int(src[base + 1])],
                                        lut[Int(src[base + 2])]
                                    )
                                    let rec2020 = ColorScience.linearDisplayP3ToRec2020(p3)
                                    rr[idx] = rec2020.x
                                    gg[idx] = rec2020.y
                                    bb[idx] = rec2020.z
                                }
                            }
                        }
                    }
                }
            }
            linearPlanes = ImageBuffer(width: width, height: height, planes: [planeR, planeG, planeB])
        }

        // 3. 构建物理胶片参数（固定走 .legacy 分块路径，绝不触发 1.5GB 整帧 Layered Transport）。
        var stock = stockDefinition.stock
        stock.layeredTransport = nil

        var options = FotufilmEngine.Options()
        options.exposureEV = exposureEV
        options.expiredYears = max(0, expiredYears)
        options.halationModel = .legacy
        options.layeredTransport = nil
        options.seed = UInt64.random(in: 1...UInt64(UInt32.max))

        let engine = FotufilmEngine(stock: stock, options: options)
        var developed: ImageBuffer? = try engine.processChecked(linearRGB: linearPlanes!)
        linearPlanes = nil

        // 4. 将显影输出的线性 Display P3 图像转为 sRGB 8-bit RGBA（含肩部曲线滚降与三角抖动防断层），
        // 转换完成后立即释放浮点平面缓存以降低 2GB 峰值内存。
        let outData: Data
        do {
            var outRGBA = [UInt8](repeating: 255, count: pixelCount * 4)
            let knee = options.sdrShoulderKnee(for: stock)
            let ditherSeed = UInt32(truncatingIfNeeded: options.seed)

            if let devBuffer = developed {
                outRGBA.withUnsafeMutableBufferPointer { dstBuf in
                    devBuffer.planes[0].withUnsafeBufferPointer { rBuf in
                        devBuffer.planes[1].withUnsafeBufferPointer { gBuf in
                            devBuffer.planes[2].withUnsafeBufferPointer { bBuf in
                                guard let dst = dstBuf.baseAddress,
                                      let rr = rBuf.baseAddress,
                                      let gg = gBuf.baseAddress,
                                      let bb = bBuf.baseAddress else { return }
                                DispatchQueue.concurrentPerform(iterations: height) { y in
                                    let row = y * width
                                    for x in 0..<width {
                                        let idx = row + x
                                        let base = idx * 4
                                        let srgbLinear = ColorScience.linearDisplayP3ToSRGB(
                                            SIMD3<Float>(rr[idx], gg[idx], bb[idx])
                                        )
                                        for c in 0..<3 {
                                            let rolled = ColorScience.displayShoulder(srgbLinear[c], knee: knee)
                                            let clamped = min(max(rolled.isFinite ? rolled : 0, 0), 1)
                                            let encoded = ColorScience.linearToSrgb(clamped)
                                            let dither = triangularDither(
                                                index: UInt32(idx),
                                                channel: UInt32(c),
                                                seed: ditherSeed
                                            )
                                            let quantized = min(max(encoded * 255.0 + 0.5 + dither, 0), 255)
                                            dst[base + c] = UInt8(quantized)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            developed = nil
            outData = Data(outRGBA)
        }

        guard let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw NSError(domain: "FotufilmSE", code: 6, userInfo: [NSLocalizedDescriptionKey: "sRGB 色彩空间不可用"])
        }
        guard let provider = CGDataProvider(data: outData as CFData) else {
            throw NSError(domain: "FotufilmSE", code: 7, userInfo: [NSLocalizedDescriptionKey: "构造输出图像失败"])
        }
        let outBitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let cgOutput = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: srgbSpace,
            bitmapInfo: outBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw NSError(domain: "FotufilmSE", code: 8, userInfo: [NSLocalizedDescriptionKey: "生成 CGImage 失败"])
        }

        // 5. 压制成 JPEG 字节流并生成轻量小预览图（长边 <= 320px）。
        let encodedJPEG = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            encodedJPEG,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "FotufilmSE", code: 9, userInfo: [NSLocalizedDescriptionKey: "JPEG 编码器初始化失败"])
        }
        let agedSuffix = expiredYears >= 1 ? " · Expired \(Int(expiredYears.rounded()))y" : ""
        let jpegProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.93,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFSoftware: "Fotufilm SE · \(stockDefinition.name)\(agedSuffix)"
            ]
        ]
        CGImageDestinationAddImage(dest, cgOutput, jpegProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "FotufilmSE", code: 10, userInfo: [NSLocalizedDescriptionKey: "JPEG 写入失败"])
        }

        let jpegBytes = encodedJPEG as Data
        let previewUIImage = Self.makePreviewUIImage(fromJPEG: jpegBytes) ?? UIImage(cgImage: cgOutput)
        return (jpegBytes, previewUIImage, width, height)
    }

    private static func makePreviewUIImage(fromJPEG data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: thumb)
    }

    private func saveJPEGToPhotoLibrary(_ jpegData: Data) -> (Bool, String?) {
        let semaphore = DispatchSemaphore(value: 0)
        var authorized = false

        let currentStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if currentStatus == .authorized || currentStatus == .limited {
            authorized = true
        } else if currentStatus == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                authorized = (status == .authorized || status == .limited)
                semaphore.signal()
            }
            semaphore.wait()
        }

        guard authorized else {
            return (false, "未获得“添加照片”相册权限，请在系统“设置 → 胶片机 → 照片”中开启")
        }

        var savedSuccess = false
        var savedError: String?
        let saveSem = DispatchSemaphore(value: 0)
        let creationOptions = PHAssetResourceCreationOptions()
        creationOptions.uniformTypeIdentifier = UTType.jpeg.identifier
        creationOptions.originalFilename = "FotufilmSE_\(Int(Date().timeIntervalSince1970)).jpg"

        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: jpegData, options: creationOptions)
        }, completionHandler: { success, error in
            savedSuccess = success
            if !success {
                savedError = "存相册失败：\(error?.localizedDescription ?? "未知错误")"
            }
            saveSem.signal()
        })
        saveSem.wait()
        return (savedSuccess, savedError)
    }

    private static let srgbDecodeTable: [Float] = (0...255).map { byte in
        ColorScience.srgbToLinear(Float(byte) / 255.0)
    }
}

private extension NSLock {
    func syncLocked<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
