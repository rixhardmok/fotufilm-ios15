import CoreGraphics
import FotufilmCore
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// 单张胶片成片结果，用于取景器左下角缩略图及全屏看图页展示。
struct DevelopedShot {
    let previewImage: UIImage
    let jpegData: Data
    let stockName: String
    let exposureEV: Float
    let expiredYears: Float
    var savedToLibrary: Bool
    var saveErrorMessage: String?
    let elapsedSeconds: Double
}

/// 暗房后台冲洗状态。
enum DarkroomStatus {
    case ready
    case developing(pendingCount: Int)
    case saved(stockName: String, seconds: Double)
    case developedReady(stockName: String, seconds: Double)
    case failed(message: String)
}

/// 纯 CPU 离线胶片显影管线（专为 iPhone SE 1 代 2GB 内存优化）。
/// - 使用串行后台队列与最多 3 张排队限制，防止连拍触发内存超限闪退；
/// - 锁定 `.legacy` 分块显影路径（iOS 2GB 设备自动控制在 48 MiB 切片内）；
/// - 成片统一编码为标准 sRGB JPEG 并写回系统相册，确保老款 sRGB 屏幕与社交分享零偏色。
final class FilmCameraProcessor {
    static let shared = FilmCameraProcessor()

    private let queue = DispatchQueue(label: "com.rixhardmok.fotufilmse.develop", qos: .userInitiated)
    private let stateLock = NSLock()
    private var pendingJobs = 0
    private let maxPendingJobs = 3

    private init() {}

    /// 将刚刚拍摄的 JPEG 原始照片放入暗房后台队列冲洗，并按需自动保存到系统相册。
    /// 若队列已积压达到上限（3 张），立即返回 `false` 以保护 2GB 设备内存安全。
    @discardableResult
    func enqueueCapture(
        jpegData: Data,
        stockDefinition: FilmStockDefinition,
        exposureEV: Float,
        expiredYears: Float,
        maxLongEdge: Int,
        autoSaveToLibrary: Bool,
        onStatus: @escaping (DarkroomStatus) -> Void,
        onFinished: @escaping (DevelopedShot) -> Void
    ) -> Bool {
        let acceptedCount: Int? = stateLock.syncLocked {
            guard pendingJobs < maxPendingJobs else { return nil }
            pendingJobs += 1
            return pendingJobs
        }
        guard let initialCount = acceptedCount else {
            return false
        }

        DispatchQueue.main.async {
            onStatus(.developing(pendingCount: initialCount))
        }

        queue.async { [weak self] in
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
                    let shot = DevelopedShot(
                        previewImage: developed.previewImage,
                        jpegData: developed.jpegData,
                        stockName: stockDefinition.name,
                        exposureEV: exposureEV,
                        expiredYears: expiredYears,
                        savedToLibrary: saved,
                        saveErrorMessage: saveError,
                        elapsedSeconds: elapsed
                    )
                    return .success(shot)
                } catch {
                    return .failure(error)
                }
            }

            let remaining = self.stateLock.syncLocked { () -> Int in
                self.pendingJobs = max(0, self.pendingJobs - 1)
                return self.pendingJobs
            }

            DispatchQueue.main.async {
                switch result {
                case let .success(shot):
                    onFinished(shot)
                    if remaining > 0 {
                        onStatus(.developing(pendingCount: remaining))
                    } else if let saveError = shot.saveErrorMessage {
                        onStatus(.failed(message: saveError))
                    } else if shot.savedToLibrary {
                        onStatus(.saved(stockName: shot.stockName, seconds: shot.elapsedSeconds))
                    } else {
                        onStatus(.developedReady(stockName: shot.stockName, seconds: shot.elapsedSeconds))
                    }
                case let .failure(error):
                    if remaining > 0 {
                        onStatus(.developing(pendingCount: remaining))
                    } else {
                        onStatus(.failed(message: "显影失败：\(error.localizedDescription)"))
                    }
                }
            }
        }
        return true
    }

    /// 在预览页手动点击“保存到相册”时异步写入系统相册。
    func saveToPhotoLibrary(_ jpegData: Data, completion: @escaping (Bool, String?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let (ok, err) = self.saveJPEGToPhotoLibrary(jpegData)
            DispatchQueue.main.async {
                completion(ok, err)
            }
        }
    }

    private func processSynchronously(
        jpegData: Data,
        stockDefinition: FilmStockDefinition,
        exposureEV: Float,
        expiredYears: Float,
        maxLongEdge: Int
    ) throws -> (jpegData: Data, previewImage: UIImage) {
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

        // 3. 构建物理胶片参数（固定走 .legacy 48MiB 分块路径，绝不触发 1.5GB 整帧 Layered Transport）。
        var stock = stockDefinition.stock
        stock.layeredTransport = nil

        var options = FotufilmEngine.Options()
        options.exposureEV = exposureEV
        options.expiredYears = max(0, expiredYears)
        options.halationModel = .legacy
        options.layeredTransport = nil
        options.seed = UInt64.random(in: 1...UInt64(UInt32.max))

        let engine = FotufilmEngine(stock: stock, options: options)
        let developed = try engine.processChecked(linearRGB: linearPlanes!)
        linearPlanes = nil

        // 4. 将显影输出的线性 Display P3 图像转为 sRGB 8-bit RGBA（含肩部曲线滚降与三角抖动防断层）。
        var outRGBA = [UInt8](repeating: 255, count: pixelCount * 4)
        let knee = options.sdrShoulderKnee(for: stock)
        let ditherSeed = UInt32(truncatingIfNeeded: options.seed)

        outRGBA.withUnsafeMutableBufferPointer { dstBuf in
            developed.planes[0].withUnsafeBufferPointer { rBuf in
                developed.planes[1].withUnsafeBufferPointer { gBuf in
                    developed.planes[2].withUnsafeBufferPointer { bBuf in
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

        guard let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw NSError(domain: "FotufilmSE", code: 6, userInfo: [NSLocalizedDescriptionKey: "sRGB 色彩空间不可用"])
        }
        let outData = Data(outRGBA)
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

        // 5. 压制成 JPEG 字节流并顺便生成一张轻量小预览图（长边 <= 720px），避免大图直接挂在 UI 上占内存。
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
        return (jpegBytes, previewUIImage)
    }

    private static func makePreviewUIImage(fromJPEG data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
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
            return (false, "未获得“添加照片”相册权限，请在系统设置中开启")
        }

        var savedSuccess = false
        var savedError: String?
        let saveSem = DispatchSemaphore(value: 0)
        PHPhotoLibrary.shared().performChanges({
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: jpegData, options: nil)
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
