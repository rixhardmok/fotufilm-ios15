import CoreGraphics
import FotufilmCore
import Foundation

/// 为实时取景器后台烘焙 17×17×17 纯逐像素 3D 色调 LUT。
/// 通过关闭颗粒、光晕与各种空间扩散，避免邻格串色并把单次烘焙压缩在几十毫秒内。
final class FilmPreviewLUTBaker {
    static let dimension = 17

    private let queue = DispatchQueue(label: "com.rixhardmok.fotufilmse.lut", qos: .userInitiated)
    private let genLock = NSLock()
    private var generation: UInt64 = 0

    func bakeAsync(
        stockDefinition: FilmStockDefinition,
        exposureEV: Float,
        expiredYears: Float,
        completion: @escaping (Data?) -> Void
    ) {
        genLock.lock()
        generation &+= 1
        let myGen = generation
        genLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            if self.isStale(myGen) { return }

            let lutData: Data? = autoreleasepool {
                Self.bakeSynchronously(
                    stockDefinition: stockDefinition,
                    exposureEV: exposureEV,
                    expiredYears: expiredYears
                )
            }

            if self.isStale(myGen) { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isStale(myGen) else { return }
                completion(lutData)
            }
        }
    }

    private func isStale(_ myGen: UInt64) -> Bool {
        genLock.lock()
        defer { genLock.unlock() }
        return myGen != generation
    }

    private static func bakeSynchronously(
        stockDefinition: FilmStockDefinition,
        exposureEV: Float,
        expiredYears: Float
    ) -> Data? {
        guard FotufilmEngine.isHalideBackendAvailable else { return nil }

        let d = dimension
        let d2 = d * d
        let total = d * d * d
        let denom = Float(d - 1)

        // 1. 按 CIColorCubeWithColorSpace 坐标约定生成标准 sRGB 立方体网格（R 最快、G 居中、B 最慢）
        var inR = [Float](repeating: 0, count: total)
        var inG = [Float](repeating: 0, count: total)
        var inB = [Float](repeating: 0, count: total)

        for b in 0..<d {
            let bf = ColorScience.srgbToLinear(Float(b) / denom)
            for g in 0..<d {
                let gf = ColorScience.srgbToLinear(Float(g) / denom)
                for r in 0..<d {
                    let rf = ColorScience.srgbToLinear(Float(r) / denom)
                    let idx = (b * d + g) * d + r
                    let rec2020 = ColorScience.linearSRGBToRec2020(SIMD3<Float>(rf, gf, bf))
                    inR[idx] = rec2020.x
                    inG[idx] = rec2020.y
                    inB[idx] = rec2020.z
                }
            }
        }

        let inputCube = ImageBuffer(width: d2, height: d, planes: [inR, inG, inB])

        // 2. 拷贝一份纯逐像素胶卷配置（关闭所有空间模糊、颗粒、光晕，避免 LUT 相邻像素串色）
        var lutStock = stockDefinition.stock
        lutStock.layeredTransport = nil
        lutStock.flare = 0
        lutStock.emulsionDiffusionMM = [0, 0, 0]
        lutStock.emulsionDiffusionSecondaryMM = [0, 0, 0]
        lutStock.lumaDiffusionMM = 0
        lutStock.couplerDiffusionMM = 0
        lutStock.chromaticFringeAmount = 0
        lutStock.adjacencyStrength = 0
        lutStock.adjacencyRadiusMM = 0
        lutStock.halationStrength = [0, 0, 0]
        lutStock.grainStrength = 0

        var options = FotufilmEngine.Options()
        options.exposureEV = exposureEV
        options.expiredYears = max(0, expiredYears)
        options.grainScale = 0
        options.halationScale = 0
        options.flareScale = 0
        options.localTone = false
        options.halationModel = .legacy
        options.layeredTransport = nil

        guard let outCube = try? FotufilmEngine(stock: lutStock, options: options)
            .processChecked(linearRGB: inputCube),
              outCube.planes.count >= 3,
              outCube.planes[0].count == total else {
            return nil
        }

        // 3. 转为 Float32 RGBA sRGB 立方体数据供 CoreImage CIColorCubeWithColorSpace 使用
        let knee = options.sdrShoulderKnee(for: lutStock)
        var cubeFloats = [Float](repeating: 1.0, count: total * 4)
        for i in 0..<total {
            let srgbLin = ColorScience.linearDisplayP3ToSRGB(
                SIMD3<Float>(outCube.planes[0][i], outCube.planes[1][i], outCube.planes[2][i])
            )
            for c in 0..<3 {
                let rolled = ColorScience.displayShoulder(srgbLin[c], knee: knee)
                let clamped = min(max(rolled.isFinite ? rolled : 0, 0), 1)
                cubeFloats[i * 4 + c] = ColorScience.linearToSrgb(clamped)
            }
            cubeFloats[i * 4 + 3] = 1.0
        }

        return cubeFloats.withUnsafeBytes { Data($0) }
    }
}
