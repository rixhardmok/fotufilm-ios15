import FotufilmCore
import Foundation
import UIKit

/// 成片输出分辨率档位：7MP 黄金档兼顾 iPhone SE 1 代 2GB 内存与出片速度，12MP 保留原传感器全像素。
enum QualityMode: String, CaseIterable {
    case gold7MP
    case max12MP

    var maxLongEdge: Int {
        switch self {
        case .gold7MP: return 3024
        case .max12MP: return 4032
        }
    }

    var pillTitle: String {
        switch self {
        case .gold7MP: return "7MP 黄金"
        case .max12MP: return "12MP 原片"
        }
    }

    var detailDescription: String {
        switch self {
        case .gold7MP: return "约 700 万像素（3024px 长边，快且稳）"
        case .max12MP: return "约 1200 万原图（4032px 长边，细节拉满）"
        }
    }

    func toggled() -> QualityMode {
        self == .gold7MP ? .max12MP : .gold7MP
    }
}

/// 胶卷分类页签。
enum FilmCategory: Int, CaseIterable {
    case all
    case favorites
    case colorNegative
    case cinema
    case slide
    case blackAndWhite

    var title: String {
        switch self {
        case .all: return "全部"
        case .favorites: return "★常用"
        case .colorNegative: return "彩负"
        case .cinema: return "电影"
        case .slide: return "反转"
        case .blackAndWhite: return "黑白"
        }
    }
}

/// 单款胶卷展示条目，包含底层物理定义与面向小白用户的中文风味介绍。
struct FilmStockEntry {
    let id: String
    let definition: FilmStockDefinition
    let chineseNote: String
    let badgeColor: UIColor
    let isCinema: Bool
    let isSlideOrInstant: Bool
    let isBlackAndWhite: Bool
}

/// 胶卷目录与本地偏好持久化（选中胶卷、常用星标、画质档位）。
final class FilmStockCatalogue {
    static let shared = FilmStockCatalogue()

    private enum Keys {
        static let selectedStockID = "fotufilmse.selectedStockID"
        static let favoriteIDs = "fotufilmse.favoriteIDs"
        static let qualityMode = "fotufilmse.qualityMode"
        static let autoSaveToLibrary = "fotufilmse.autoSaveToLibrary"
        static let silentShutter = "fotufilmse.silentShutter"
        static let expiredYears = "fotufilmse.expiredYears"
        static let liveTonePreview = "fotufilmse.liveTonePreview"
    }

    private let cacheLock = NSLock()
    private var currentSelectedEntry: FilmStockEntry?
    private var cachedAllEntries: [FilmStockEntry]?
    private var isLoadingAll = false
    private var pendingCompletions: [([FilmStockEntry]) -> Void] = []
    private var storedLoadErrorText: String?

    private(set) var favoriteIDs: Set<String>

    var loadErrorText: String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return storedLoadErrorText
    }

    var selectedEntry: FilmStockEntry? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return currentSelectedEntry
    }

    private init() {
        let defaults = UserDefaults.standard
        if let savedFavs = defaults.stringArray(forKey: Keys.favoriteIDs) {
            self.favoriteIDs = Set(savedFavs)
        } else {
            self.favoriteIDs = Set(Self.defaultFavoriteIDs)
        }

        // 启动秒开关键：主线程只读取并解码当前选中的那 1 卷 JSON，其余 46 卷延后到后台加载。
        let targetID = defaults.string(forKey: Keys.selectedStockID) ?? "portra400"
        self.currentSelectedEntry = Self.loadSingleEntry(stockID: targetID)
            ?? Self.loadSingleEntry(stockID: "portra400")
            ?? Self.loadFirstAvailableSingleEntry()
    }

    /// 延迟在后台低优先级预热全部 47 卷胶卷，不抢占开机相机取景首帧资源。
    func preloadAllInBackground(delaySeconds: Double = 0.8) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delaySeconds) { [weak self] in
            self?.ensureAllEntriesLoaded(qos: .utility, completion: nil)
        }
    }

    /// 异步获取全部胶卷列表（若后台预热已完成则立刻在主线程回调）。
    func loadAllEntries(completion: @escaping ([FilmStockEntry]) -> Void) {
        ensureAllEntriesLoaded(qos: .userInitiated, completion: completion)
    }

    private func ensureAllEntriesLoaded(
        qos: DispatchQoS.QoSClass,
        completion: (([FilmStockEntry]) -> Void)?
    ) {
        cacheLock.lock()
        if let cached = cachedAllEntries {
            cacheLock.unlock()
            if let completion {
                DispatchQueue.main.async { completion(cached) }
            }
            return
        }
        if let completion {
            pendingCompletions.append(completion)
        }
        if isLoadingAll {
            cacheLock.unlock()
            return
        }
        isLoadingAll = true
        cacheLock.unlock()

        DispatchQueue.global(qos: qos).async { [weak self] in
            guard let self else { return }
            let pack = FilmStockPack.shared
            let loadErr = FilmStockPack.loadError?.localizedDescription
            let sortedDefs = pack.stocks.values.sorted { lhs, rhs in
                let lRank = Self.priorityRank[lhs.id] ?? Int.max
                let rRank = Self.priorityRank[rhs.id] ?? Int.max
                if lRank != rRank { return lRank < rRank }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            let built = sortedDefs.map { Self.makeEntry(from: $0) }

            self.cacheLock.lock()
            self.cachedAllEntries = built
            self.storedLoadErrorText = loadErr
            if let curID = self.currentSelectedEntry?.id,
               let refreshed = built.first(where: { $0.id == curID }) {
                self.currentSelectedEntry = refreshed
            } else if self.currentSelectedEntry == nil {
                let savedID = UserDefaults.standard.string(forKey: Keys.selectedStockID)
                self.currentSelectedEntry = built.first(where: { $0.id == savedID })
                    ?? built.first(where: { $0.id == "portra400" })
                    ?? built.first
            }
            let callbacks = self.pendingCompletions
            self.pendingCompletions.removeAll()
            self.isLoadingAll = false
            self.cacheLock.unlock()

            if !callbacks.isEmpty {
                DispatchQueue.main.async {
                    for cb in callbacks { cb(built) }
                }
            }
        }
    }

    func select(stockID: String) {
        UserDefaults.standard.set(stockID, forKey: Keys.selectedStockID)
        cacheLock.lock()
        if let found = cachedAllEntries?.first(where: { $0.id == stockID }) {
            currentSelectedEntry = found
            cacheLock.unlock()
            return
        }
        cacheLock.unlock()

        if let loaded = Self.loadSingleEntry(stockID: stockID) {
            cacheLock.lock()
            currentSelectedEntry = loaded
            cacheLock.unlock()
        }
    }

    private static func makeEntry(from def: FilmStockDefinition) -> FilmStockEntry {
        let isBW = def.isMonochrome ?? false
        let isSlide = (def.isReversal ?? false) || def.id.hasPrefix("instax")
        let isCinema = cinemaStockIDs.contains(def.id) || def.nativeFormatID == "super35"
        return FilmStockEntry(
            id: def.id,
            definition: def,
            chineseNote: chineseNotes[def.id] ?? (def.subtitle ?? "经典胶片物理曲线"),
            badgeColor: badgeColor(for: def.id, isBW: isBW, isSlide: isSlide, isCinema: isCinema),
            isCinema: isCinema,
            isSlideOrInstant: isSlide,
            isBlackAndWhite: isBW
        )
    }

    private static func loadSingleEntry(stockID: String) -> FilmStockEntry? {
        guard let url = Bundle.main.url(forResource: stockID, withExtension: "json", subdirectory: "Stocks"),
              let data = try? Data(contentsOf: url),
              let def = try? JSONDecoder().decode(FilmStockDefinition.self, from: data) else {
            return nil
        }
        return makeEntry(from: def)
    }

    private static func loadFirstAvailableSingleEntry() -> FilmStockEntry? {
        guard let dir = Bundle.main.url(forResource: "Stocks", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(
                  at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
              ) else {
            return nil
        }
        for url in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
        where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               let def = try? JSONDecoder().decode(FilmStockDefinition.self, from: data) {
                return makeEntry(from: def)
            }
        }
        return nil
    }

    var qualityMode: QualityMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Keys.qualityMode),
                  let mode = QualityMode(rawValue: raw) else {
                return .gold7MP
            }
            return mode
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Keys.qualityMode)
        }
    }

    /// 是否拍完后自动存入系统相册（默认关闭，预览满意后再手动点保存）。
    var autoSaveToLibrary: Bool {
        get {
            UserDefaults.standard.bool(forKey: Keys.autoSaveToLibrary)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Keys.autoSaveToLibrary)
        }
    }

    /// 是否开启静音抓拍模式（默认关闭）。
    var silentShutter: Bool {
        get {
            UserDefaults.standard.bool(forKey: Keys.silentShutter)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Keys.silentShutter)
        }
    }

    /// 过期胶卷年份（0~30 年，0 表示新鲜出厂）。
    var expiredYears: Float {
        get {
            let value = UserDefaults.standard.float(forKey: Keys.expiredYears)
            return min(max(value, 0), 30)
        }
        set {
            UserDefaults.standard.set(min(max(newValue, 0), 30), forKey: Keys.expiredYears)
        }
    }

    /// 取景器是否实时预览胶片色调（默认开启）。
    var liveTonePreview: Bool {
        get {
            if UserDefaults.standard.object(forKey: Keys.liveTonePreview) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: Keys.liveTonePreview)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Keys.liveTonePreview)
        }
    }

    func isFavorite(_ id: String) -> Bool {
        favoriteIDs.contains(id)
    }

    @discardableResult
    func toggleFavorite(_ id: String) -> Bool {
        if favoriteIDs.contains(id) {
            favoriteIDs.remove(id)
        } else {
            favoriteIDs.insert(id)
        }
        UserDefaults.standard.set(Array(favoriteIDs).sorted(), forKey: Keys.favoriteIDs)
        return favoriteIDs.contains(id)
    }

    func entries(in category: FilmCategory, from source: [FilmStockEntry]? = nil) -> [FilmStockEntry] {
        let base: [FilmStockEntry]
        if let source {
            base = source
        } else {
            cacheLock.lock()
            base = cachedAllEntries ?? []
            cacheLock.unlock()
        }
        switch category {
        case .all:
            return base
        case .favorites:
            return base.filter { favoriteIDs.contains($0.id) }
        case .colorNegative:
            return base.filter { !$0.isBlackAndWhite && !$0.isSlideOrInstant && !$0.isCinema }
        case .cinema:
            return base.filter { $0.isCinema }
        case .slide:
            return base.filter { $0.isSlideOrInstant }
        case .blackAndWhite:
            return base.filter { $0.isBlackAndWhite }
        }
    }

    private static let defaultFavoriteIDs = [
        "portra400",
        "gold200",
        "cinestill800t",
        "pro400h",
        "velvia50",
        "hp5plus400",
        "instaxmini"
    ]

    private static let priorityOrder = [
        "portra400", "gold200", "cinestill800t", "pro400h", "ektar100",
        "superia400", "velvia50", "hp5plus400", "acros100", "instaxmini",
        "cinestill400d", "ultramax400", "c200", "provia100f", "kodachrome64",
        "vision500t", "vision250d", "eterna500", "trix400", "doublex5222"
    ]

    private static let priorityRank: [String: Int] = {
        var map: [String: Int] = [:]
        for (idx, id) in priorityOrder.enumerated() { map[id] = idx }
        return map
    }()

    private static let cinemaStockIDs: Set<String> = [
        "cinestill400d", "cinestill800t", "doublex5222",
        "eterna500", "eternavivid500", "f64d",
        "reala500d", "vision250d", "vision500t"
    ]

    private static func badgeColor(for id: String, isBW: Bool, isSlide: Bool, isCinema: Bool) -> UIColor {
        if isBW { return UIColor(white: 0.72, alpha: 1.0) }
        if id.hasPrefix("cinestill") { return UIColor(red: 0.92, green: 0.28, blue: 0.22, alpha: 1.0) }
        if id.hasPrefix("lomo") || id == "phoenix200" { return UIColor(red: 0.68, green: 0.42, blue: 0.88, alpha: 1.0) }
        if id.hasPrefix("aerochrome") || id == "infraredcolor" { return UIColor(red: 0.88, green: 0.24, blue: 0.48, alpha: 1.0) }
        if id.hasPrefix("instax") { return UIColor(red: 0.36, green: 0.76, blue: 0.88, alpha: 1.0) }
        if id.hasPrefix("pro") || id.hasPrefix("superia") || id.hasPrefix("velvia")
            || id.hasPrefix("provia") || id.hasPrefix("astia") || id == "c200"
            || id.hasPrefix("eterna") || id == "reala100" {
            return UIColor(red: 0.24, green: 0.76, blue: 0.48, alpha: 1.0)
        }
        if isCinema { return UIColor(red: 0.25, green: 0.62, blue: 0.94, alpha: 1.0) }
        if isSlide { return UIColor(red: 0.96, green: 0.60, blue: 0.20, alpha: 1.0) }
        return UIColor(red: 0.95, green: 0.72, blue: 0.22, alpha: 1.0)
    }

    private static let chineseNotes: [String: String] = [
        "acros100": "富士精细黑白 · 极细腻反差与夜拍长曝王者",
        "aerochrome1443": "柯达红外幻灯 · 绿叶变洋红的梦幻超现实风",
        "aerocolor2460": "柯达航空彩负 · 细腻高锐度、纯净蓝天绿调",
        "agfachrome100": "爱克发经典反转 · 温润欧式影调与淡淡暖红",
        "agfachrome200": "爱克发中速反转 · 清透复古色彩与柔和层次",
        "agfachrome50": "爱克发低感反转 · 细腻质感与柔和老德味",
        "astia100f": "富士人像反转 · 通透白皙肤色与柔和反差",
        "c200": "富士日常彩负 · 清新蓝绿日常扫街百搭卷",
        "cinestill400d": "日光电影卷 · 温暖肤色与高光柔美红晕",
        "cinestill800t": "夜景电影神卷 · 霓虹灯光自带迷人红晕",
        "delta3200": "伊尔福高感黑白 · 粗粝夜拍颗粒与强烈氛围",
        "doublex5222": "柯达经典黑白电影 · 强戏剧感高光与硬朗颗粒",
        "ektachromee100": "柯达 E100 正片 · 干净通透蓝调与高级质感",
        "ektar100": "柯达高饱和风景卷 · 极细颗粒、浓烈阳光红橙",
        "eterna500": "富士电影暗调卷 · 低饱和电影灰调与宽容度",
        "eternavivid500": "富士鲜艳电影卷 · 比普通 Eterna 更浓郁通透",
        "f64d": "富士低感日光电影 · 清冷日系空气感绿调",
        "fp4plus125": "伊尔福中速黑白 · 经典细腻灰阶、风光人像皆宜",
        "gold200": "柯达金 200 · 温暖阳光金色氛围、人像生活首选",
        "hp5plus400": "伊尔福扫街黑白 · 极高宽容度与耐看传统颗粒",
        "infraredcolor": "假彩色红外负片 · 梦幻粉红植被与奇幻影调",
        "instaxmini": "富士拍立得 Mini · 轻微高光溢出与清冷生活味",
        "instaxwide": "富士拍立得宽幅 · 通透对比与复古一次成像味",
        "kodachrome200": "柯达克罗姆 200 · 浓郁纪实老照片颗粒质感",
        "kodachrome25": "柯达克罗姆 25 · 传说级极细锐度与厚重色彩",
        "kodachrome64": "柯达克罗姆 64 · 国家地理经典厚重历史色调",
        "kodacolor100": "柯达古典彩负 · 老家庭相册的温柔暖调",
        "lomochromemetropolis": "Lomo 大都会 · 低饱和冷酷青灰电影街头风",
        "lomochromepurple": "Lomo 紫罗兰 · 绿叶变梦幻紫色的实验创意卷",
        "lomochrometurquoise": "Lomo 土耳其蓝 · 金黄橙与青蓝反转实验色",
        "lomocolor100": "Lomo 100 彩负 · 阳光下明快复古对比",
        "phoenix200": "Harman 凤凰 200 · 高反差浓烈红橙与独特红晕",
        "portra400": "柯达人像皇 · 柔美自然肤色、超宽高光宽容度",
        "pro160ns": "富士 160 人像 · 淡雅粉嫩日系清透婚纱肤色",
        "pro400h": "富士停产神卷 400H · 标志性青绿高光日系通透感",
        "provia100f": "富士普罗维亚正片 · 忠实准确又带立体微反差",
        "reala100": "富士第四感色层 · 混合光源下也极其柔和真实",
        "reala500d": "富士真实电影卷 · 低照度柔和颗粒与自然绿调",
        "superia200": "富士日常 200 · 轻快生活记录与经典偏绿暗部",
        "superia400": "富士 X-TRA 400 · 阴天室内皆稳、经典日系绿紫调",
        "tmax100": "柯达 T-Max 100 · T 颗粒极高锐度与现代干净黑白",
        "trix400": "柯达 Tri-X 400 · 百年新闻纪实经典、厚实硬朗黑白",
        "ultramax400": "柯达高感全能 400 · 阴天夜色明亮浓郁对比",
        "velvia50": "富士风光毒药 · 极致浓郁落日红橙与深邃蓝绿",
        "verita200d": "日系清透实验卷 · 高光柔顺与通透干净阴影",
        "vision250d": "柯达 Vision3 250D · 好莱坞日光宽容度与自然层次",
        "vision500t": "柯达 Vision3 500T · 钨丝灯电影冷调与细腻夜景"
    ]
}
