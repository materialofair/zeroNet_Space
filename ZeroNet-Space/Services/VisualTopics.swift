
import Foundation

/// Fixed, localizable concepts. Discard all other classifier output, including
/// sensitive personal attributes. Never compare faces to identify someone.
nonisolated enum VisualTopic: String, Codable, Sendable, CaseIterable {
    case people, portrait, group, beach, water, sky, sunset, mountain, snow, flowers, plants, landscape
    case city, building, vehicle, car, train, food, animals, cat, dog, bird, document, receipt, screen
    case red, orange, yellow, green, blue, purple, pink, dark, light

    var title: String { NSLocalizedString("visual." + rawValue, comment: "Photo search keyword") }

    private var identifiers: [String] {
        switch self {
        case .people: ["people"]
        case .beach: ["beach", "shore", "ocean", "island"]
        case .water: ["water", "water_body", "lake", "river", "ocean", "underwater", "waterfall"]
        case .sky: ["blue_sky", "night_sky", "sky", "cloud"]
        case .sunset: ["sunset_sunrise"]
        case .mountain: ["mountain"]
        case .snow: ["snow", "snowman", "snowboarding"]
        case .flowers: ["flower", "flower_arrangement", "sunflower", "rose", "tulip"]
        case .plants: ["plant", "decorative_plant", "tree", "grass", "forest", "palm_tree", "maple_tree"]
        case .landscape: ["outdoor", "forest", "lake", "mountain", "beach", "river", "ocean"]
        case .city: ["cityscape", "street", "skyscraper"]
        case .building: ["building", "bridge", "skyscraper", "monument", "stadium", "house"]
        case .vehicle: ["vehicle", "engine_vehicle", "boat", "airplane", "bicycle", "bus", "ship", "motorcycle"]
        case .car: ["car", "sportscar", "police_car", "formula_one_car"]
        case .train: ["train", "train_real", "train_station", "streetcar"]
        case .food: ["food", "pizza", "bread", "dessert", "fruit", "cake", "meal", "sandwich", "sushi"]
        case .animals: ["animal", "horse", "fish", "rabbit", "elephant", "butterfly"]
        case .cat: ["cat", "adult_cat", "feline", "kitten"]
        case .dog: ["dog", "canine", "husky"]
        case .bird: ["bird", "hummingbird", "duck", "swan"]
        case .document: ["document", "newspaper"]
        case .receipt: ["receipt"]
        case .screen: ["screenshot"]
        default: []
        }
    }

    static func topics(for labels: Set<String>, faces: Int?) -> Set<Self> {
        var result = Set(allCases.filter { !labels.isDisjoint(with: $0.identifiers) })
        if let faces, faces > 0 {
            result.insert(.people)
            result.insert(faces == 1 ? .portrait : .group)
        }
        if result.contains(.flowers) { result.insert(.plants) }
        if !result.isDisjoint(with: [.dog, .cat, .bird]) { result.insert(.animals) }
        if !result.isDisjoint(with: [.train, .car]) { result.insert(.vehicle) }
        if result.contains(.receipt) { result.insert(.document) }
        return result
    }

    var aliases: String {
        switch self {
        case .people: "person people faces face human 人 人像 有人 人物 人脸 人臉 人物照"
        case .portrait: "portrait selfie 单人 單人 自拍 单人照 單人照"
        case .group: "group groups 合影 合照 多人 集体照 團體照"
        case .beach: "coast shore seaside sea ocean 海 海边 海邊 海滩 海灘 沙滩 沙灘 海景 大海"
        case .water: "river lake water 水 湖 河 河流 湖泊 水景"
        case .sky: "clouds 天空 蓝天 藍天"
        case .sunset: "sunrise dusk dawn 日落 日出 黄昏 黃昏 夕阳 夕陽 晚霞"
        case .mountain: "mountains 山 山景 高山 雪山"
        case .snow: "snowy 雪 雪景 下雪"
        case .flowers: "flower bloom 鲜花 鮮花 花 花卉"
        case .plants: "plant tree trees forest 树木 樹木 森林 植物 树 樹"
        case .landscape: "outdoors outdoor scenery nature 户外 戶外 风景 風景 景色 自然"
        case .city: "cities street urban 城市 街道 街景"
        case .building: "buildings architecture 建筑 建築 楼房 樓房"
        case .vehicle: "vehicles transportation 交通 交通工具"
        case .car: "cars auto 汽车 汽車 轿车 轎車"
        case .train: "trains railway 火车 火車 列车 列車 高铁 高鐵"
        case .food: "meal lunch dinner dining 美食 食物 食品 菜肴"
        case .animals: "animal 动物 動物"
        case .cat: "cats kitten feline 猫 貓 猫咪 貓咪 小猫 小貓"
        case .dog: "dogs puppy canine 狗 狗狗 小狗 犬"
        case .bird: "birds 鸟 鳥 小鸟 小鳥"
        case .document: "documents paperwork 文件 文档 文檔 文书"
        case .receipt: "receipts bill invoice ticket 票据 票據 小票 发票 發票 收据 收據"
        case .screen: "screenshot screenshots 截图 截圖 截屏"
        case .red: "红 紅 红色 紅色"
        case .orange: "橙 橙色"
        case .yellow: "黄 黃 黄色 黃色"
        case .green: "绿 綠 绿色 綠色"
        case .blue: "蓝 藍 蓝色 藍色"
        case .purple: "紫 紫色"
        case .pink: "粉色 粉红 粉紅"
        case .dark: "black 暗色 黑色"
        case .light: "white 白色 浅色 淺色"
        }
    }
}

nonisolated struct VisualQuery {
    private let groups: [Set<VisualTopic>]

    private static func fold(_ text: String) -> String {
        text.folding(options: VaultLookup.options, locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }

    private static let terms: [(String, Set<VisualTopic>)] = {
        var words = [String: Set<VisualTopic>]()
        for topic in VisualTopic.allCases {
            for term in [topic.title, topic.rawValue] + topic.aliases.split(separator: " ").map(String.init) {
                words[fold(term), default: []].insert(topic)
            }
        }
        for term in ["pet", "pets", "宠物", "寵物"] { words[term] = [.dog, .cat] }
        for term in ["photo", "photos", "of", "at", "a", "the", "with", "on", "in", "and",
                     "的", "和", "在", "照片", "图片", "圖片", "有", "里", "裡"] where words[term] == nil {
            words[term] = []
        }
        return words.sorted { $0.key.count > $1.key.count }.map { ($0.key, $0.value) }
    }()

    init?(_ text: String) {
        guard !text.isEmpty, text.utf8.count <= 200 else { return nil }
        var input = Self.fold(text)[...]
        var parts = [Set<VisualTopic>]()
        while !input.isEmpty {
            if input.first?.isWhitespace == true { input = input.dropFirst(); continue }
            guard let (word, matches) = Self.terms.first(where: { value, _ in
                guard input.hasPrefix(value) else { return false }
                if value.last?.isASCII == true, let next = input.dropFirst(value.count).first,
                   next.isASCII && !next.isWhitespace { return false }
                return true
            }) else { return nil }
            if !matches.isEmpty { parts.append(matches) }
            input = input.dropFirst(word.count)
        }
        guard !parts.isEmpty else { return nil }
        groups = parts
    }

    func matches(_ topics: [VisualTopic]) -> Bool {
        groups.allSatisfy { !$0.isDisjoint(with: topics) }
    }
}
