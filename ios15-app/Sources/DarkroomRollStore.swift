import Foundation
import ImageIO
import UIKit

/// 单张已冲洗胶片底片的持久化元数据记录（不存放大图字节，保证 2GB 设备内存安全）。
struct DarkroomShotRecord: Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let stockName: String
    let exposureEV: Float
    let expiredYears: Float
    let elapsedSeconds: Double
    let pixelWidth: Int
    let pixelHeight: Int
    var savedToLibrary: Bool
}

/// 暗房磁盘持久化底片库：
/// - 所有冲洗好的照片原子写入 `Documents/DarkroomRoll/<id>.jpg` 与 `<id>.json`，连拍或重启 App 均不会丢失；
/// - 内存中仅用 `NSCache` 缓存 <= 320px 的轻缩略图（上限 40 张），绝不长期持有整张 JPEG 或大图；
/// - 任何增删改保存状态操作都会在主线程发送 `didChangeNotification`，供取景器、暗房相册和大图预览页联动刷新。
final class DarkroomRollStore {
    static let shared = DarkroomRollStore()
    static let didChangeNotification = Notification.Name("FotufilmSE.DarkroomRollDidChange")

    private let rollDirectory: URL
    private let lock = NSLock()
    private var storedRecords: [DarkroomShotRecord] = []
    private let thumbnailCache = NSCache<NSString, UIImage>()

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()

    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.rollDirectory = docs.appendingPathComponent("DarkroomRoll", isDirectory: true)
        self.thumbnailCache.countLimit = 40
        try? FileManager.default.createDirectory(at: rollDirectory, withIntermediateDirectories: true)
        loadAllRecordsFromDisk()
    }

    var records: [DarkroomShotRecord] {
        lock.lock()
        defer { lock.unlock() }
        return storedRecords
    }

    var latestRecord: DarkroomShotRecord? {
        lock.lock()
        defer { lock.unlock() }
        return storedRecords.first
    }

    var unsavedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedRecords.reduce(0) { $0 + ($1.savedToLibrary ? 0 : 1) }
    }

    func record(for id: UUID) -> DarkroomShotRecord? {
        lock.lock()
        defer { lock.unlock() }
        return storedRecords.first(where: { $0.id == id })
    }

    func jpegURL(for id: UUID) -> URL {
        rollDirectory.appendingPathComponent("\(id.uuidString).jpg")
    }

    private func metadataURL(for id: UUID) -> URL {
        rollDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    func jpegData(for id: UUID) -> Data? {
        try? Data(contentsOf: jpegURL(for: id), options: .mappedIfSafe)
    }

    /// 写入一张新冲洗完成的胶片到底片库并广播刷新通知。
    @discardableResult
    func addShot(
        jpegData: Data,
        stockName: String,
        exposureEV: Float,
        expiredYears: Float,
        elapsedSeconds: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        savedToLibrary: Bool
    ) -> DarkroomShotRecord? {
        let record = DarkroomShotRecord(
            id: UUID(),
            createdAt: Date(),
            stockName: stockName,
            exposureEV: exposureEV,
            expiredYears: expiredYears,
            elapsedSeconds: elapsedSeconds,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            savedToLibrary: savedToLibrary
        )

        let jpgURL = jpegURL(for: record.id)
        let jsonURL = metadataURL(for: record.id)

        do {
            try jpegData.write(to: jpgURL, options: .atomic)
            let metaData = try encoder.encode(record)
            try metaData.write(to: jsonURL, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: jpgURL)
            try? FileManager.default.removeItem(at: jsonURL)
            return nil
        }

        if let thumb = Self.decodeDownsampledImage(url: jpgURL, maxPixelSize: 320) {
            thumbnailCache.setObject(thumb, forKey: record.id.uuidString as NSString)
        }

        lock.lock()
        storedRecords.insert(record, at: 0)
        lock.unlock()

        postDidChange()
        return record
    }

    /// 仅更新指定底片的“已存系统相册”标记，绝不影响同一批拍下的其他照片。
    func markSaved(id: UUID) {
        lock.lock()
        guard let index = storedRecords.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        if storedRecords[index].savedToLibrary {
            lock.unlock()
            return
        }
        storedRecords[index].savedToLibrary = true
        let updated = storedRecords[index]
        lock.unlock()

        if let metaData = try? encoder.encode(updated) {
            try? metaData.write(to: metadataURL(for: id), options: .atomic)
        }
        postDidChange()
    }

    /// 删除指定底片的磁盘图片与元数据，并移出缓存与列表。
    func deleteShot(id: UUID) {
        try? FileManager.default.removeItem(at: jpegURL(for: id))
        try? FileManager.default.removeItem(at: metadataURL(for: id))
        thumbnailCache.removeObject(forKey: id.uuidString as NSString)

        lock.lock()
        storedRecords.removeAll { $0.id == id }
        lock.unlock()

        postDidChange()
    }

    /// 读取轻缩略图（<= 320px），优先命中内存缓存。
    func thumbnailImage(for id: UUID, maxPixelSize: Int = 320) -> UIImage? {
        let key = id.uuidString as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached
        }
        let url = jpegURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path),
              let image = Self.decodeDownsampledImage(url: url, maxPixelSize: maxPixelSize) else {
            return nil
        }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    /// 按需从磁盘读取大图用于全屏预览（默认长边 <= 1600px，退出预览即释放）。
    func previewImage(for id: UUID, maxPixelSize: Int = 1600) -> UIImage? {
        let url = jpegURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return Self.decodeDownsampledImage(url: url, maxPixelSize: maxPixelSize)
    }

    private func loadAllRecordsFromDisk() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: rollDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        var loaded: [DarkroomShotRecord] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(DarkroomShotRecord.self, from: data) else {
                continue
            }
            if fm.fileExists(atPath: jpegURL(for: record.id).path) {
                loaded.append(record)
            } else {
                // 清理缺少对应图片文件的孤立元数据
                try? fm.removeItem(at: url)
            }
        }
        loaded.sort { $0.createdAt > $1.createdAt }

        lock.lock()
        storedRecords = loaded
        lock.unlock()
    }

    private func postDidChange() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
            }
        }
    }

    private static func decodeDownsampledImage(url: URL, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}
