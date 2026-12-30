import CryptoKit
import Foundation

/// Topic experts with optional on-disk storage. Each term has up to three independently
/// learned centroids. Only repeated, similar confirmations reach disk.
/// State belongs to the same serialized engine as OnlineAdaptation.
final class TopicProfiles {
    static let capacity = 256
    static let lifetime = 30
    private static let width = 64

    struct Cluster: Codable, Sendable {
        let day: Int
        let support: Int
        let center: Data

        init(day: Int, support: Int, features: [Float]) {
            self.day = day
            self.support = support
            // Signed quantized weights packed into bytes such that zero = 64.
            center = Data(features.map { UInt8(min(127, max(1, 64 + Int(($0 * 63).rounded())))) })
        }

        func live(_ today: Int) -> Bool {
            day >= 0 && day <= today && day > today - lifetime
        }

        func similarity(_ x: [Float]) -> Float {
            center.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var sum: Float = 0
                for i in x.indices { sum += (Float(bytes[i]) - 64) * x[i] }
                return min(1, sum / 63)
            }
        }

        func updated(_ x: [Float], day: Int) -> Self {
            var blend = x
            let previous = min(4, Float(support) * exp2f(Float(self.day - day) / 14))
            for i in x.indices { blend[i] += previous * (Float(center[i]) - 64) / 63 }
            normalize(&blend, from: 0, to: width)
            return Self(day: day, support: min(12, support + 1), features: blend)
        }
    }

    struct Snapshot: Codable, Sendable {
        let version: Int
        let model: String
        let salt: String
        var profiles: [String: [Cluster]]

        init(model: String) {
            version = 1
            self.model = model
            salt = UUID().uuidString
            profiles = [:]
        }

        func confirmed() -> Self {
            var copy = self
            copy.profiles = profiles.compactMapValues { groups in
                let keep = groups.filter { $0.support >= 2 }
                return keep.isEmpty ? nil : keep
            }
            return copy
        }

        var valid: Bool {
            guard version == 1, UUID(uuidString: salt) != nil, profiles.count <= capacity else { return false }
            return profiles.allSatisfy { key, groups in
                key.utf8.count == 24 && Data(base64Encoded: key)?.count == 16 &&
                (1...3).contains(groups.count) && groups.allSatisfy { group in
                    guard (2...12).contains(group.support), group.center.count == width else { return false }
                    let norm = group.center.reduce(0) { sum, byte in
                        let v = Int(byte) - 64
                        return sum + v * v
                    }
                    return (3_400...4_600).contains(norm)
                }
            }
        }
    }

    private let file: TopicProfileFile?
    private let today: () -> Int
    private var snapshot: Snapshot
    private var currentDay = -1
    private var active = false
    // Sparse repeats need not be consecutive. These probationary entries
    // live in memory only and cannot displace a confirmed word on first use.
    private var pending: [(key: String, cluster: Cluster)] = []
    private var projections = [UInt8]()
    var count: Int { snapshot.profiles.count }

    static func day() -> Int { Int(Date().timeIntervalSince1970 / 86_400) }

    init(url: URL?, model: ContextModel?, today: @escaping () -> Int) {
        file = url.map { TopicProfileFile(url: $0) }
        self.today = today
        snapshot = Snapshot(model: model?.identity ?? "lexical")
        do {
            if let bytes = try file?.read() {
                let saved = try JSONDecoder().decode(Snapshot.self, from: bytes)
                // Do not overwrite an unsupported version, or erase a user's
                // model if the bundled embeddings were temporarily unavailable.
                guard saved.valid else { return }
                if saved.model == snapshot.model {
                    snapshot = saved
                } else {
                    guard model != nil else { return }
                    try file?.clear()
                }
            }
            active = true
            resetProjections()
            refresh()
        } catch {
            // A malformed file must neither block typing nor become a source
            // of data. An explicit clear can re-enable persistence.
            active = false
        }
    }

    func clear() throws {
        snapshot = Snapshot(model: snapshot.model)
        pending.removeAll()
        active = false
        try file?.clear()
        resetProjections()
        active = true
    }

    func flush() { refresh(); file?.flush() }

    private func refresh() {
        let day = today()
        guard active, day != currentDay else { return }
        currentDay = day
        pending.removeAll { !$0.cluster.live(day) }
        var expired = false
        snapshot.profiles = snapshot.profiles.compactMapValues { clusters in
            let keep = clusters.filter { $0.live(day) }
            if keep.count != clusters.count { expired = true }
            return keep.isEmpty ? nil : keep
        }
        if expired { file?.stage(snapshot) }
    }

    private func key(_ text: String) -> String {
        if file == nil { return String(text.hashValue) }
        return Data(SHA256.hash(data: Data((snapshot.salt + text).utf8)).prefix(16)).base64EncodedString()
    }

    // Two unlabelled sketches (semantic context and overlapping bigrams) plus
    // broad topic cues. Broad cues never act as a word recommendation alone.
    private static let cues: [UInt32: Int] = {
        let fields = [
            "代码 版本 程序 编程 软件 项目 开发 编译 接口 测试",
            "飞机 旅行 机票 出差 旅游 车票 自驾 坐车 高铁 火车",
            "壁纸 修改 图片 桌面 设计 图标 颜色 美术 照片 修图",
            "会议 开会 文档 客户 合同 报告 团队 经理 同事 部门",
            "学校 考试 作业 课程 老师 学习 自习 读书 复习 大学",
            "比赛 足球 篮球 球队 排球 跑步 运动 锻炼 健身 游泳",
            "餐厅 外卖 晚饭 吃饭 火锅 美食 厨房 菜单 早餐 吃点",
            "购物 商场 价格 运费 下单 卖家 商品 购买 退货 打折",
            "电影 综艺 音乐 剧情 故事 演员 小说 演出 电视剧 影院",
            "微信 聊天 短信 电话 联系 朋友 消息 邀请 好友 回复",
            "网络 蓝牙 设备 电脑 手机 耳机 路由 硬件 键盘 连接",
            "家里 房间 生活 父母 家人 孩子 妈妈 爸爸 女儿 儿子",
            "数据 模型 公式 实验 分析 统计 科学 研究 假设 计算",
            "地址 服务器 域名 网站 访问 链接 存储 浏览 网页 配置",
            "公司 业务 市场 新品 运营 营销 投资 经济 品牌 产品",
            "城市 天气 公园 景点 山水 自然 环境 动物 风景 海边"
        ]
        var index = [UInt32: Int]()
        for (i, field) in fields.enumerated() {
            for word in field.split(separator: " ") {
                let chars = word.unicodeScalars
                for (a, b) in zip(chars, chars.dropFirst()) {
                    index[(a.value << 16) | b.value] = i
                }
            }
        }
        return index
    }()

    private func resetProjections() {
        let seed = file == nil ? "keyboard-session-1" : snapshot.salt
        projections = (0..<3).flatMap { Array(SHA256.hash(data: Data((seed + ":\($0)").utf8))) }
    }

    private static func normalize(_ x: inout [Float], from: Int, to: Int) {
        var total: Float = 0
        for i in from..<to { total += x[i] * x[i] }
        guard total > 0, total.isFinite else { return }
        let scale = 1 / sqrtf(total)
        for i in from..<to { x[i] *= scale }
    }

    private func features(_ context: String, _ session: [Float]) -> [Float] {
        var x = [Float](repeating: 0, count: Self.width)
        // A fresh salt also changes the semantic projection. The transient
        // 96-dimensional input embedding is never written into a snapshot.
        for i in 0..<96 {
            let byte = projections[i]
            x[16 + Int(byte % 24)] += (byte & 128 == 0 ? 1 : -1) * session[i]
        }
        var next: UInt32 = 0
        for (offset, ch) in context.unicodeScalars.suffix(24).reversed().enumerated() {
            guard (0x4e00..<0xa000).contains(ch.value) else { break }
            defer { next = ch.value }
            guard next > 0 else { continue }
            let pair = (ch.value << 16) | next
            if let cue = Self.cues[pair] { x[cue] += offset <= 10 ? 1 : 0.7 }
            let token = (UInt64(pair) + UInt64(projections[0])) &* 0x9e3779b97f4a7c15
            let slot = Int(token >> 58)
            let bucket = projections[slot]
            x[40 + Int(bucket % 24)] += (bucket & 128 == 0 ? 1 : -1) * (offset <= 10 ? 1 : 0.6)
        }
        for (lower, upper) in [(0, 16), (16, 40), (40, 64), (0, 64)] {
            Self.normalize(&x, from: lower, to: upper)
        }
        return x
    }

    func learn(text: String, after context: String, features: [Float], evict: Int?) -> (() -> Void)? {
        guard active else { return nil }
        refresh()
        let id = key(text)
        let old = snapshot.profiles[id]
        var groups = old ?? []
        let x = self.features(context, features)
        let previous = pending
        // Session-only topics track the exact same bounded LRU as the
        // process-local logistic model, including a reversible eviction.
        let sessionKey = file == nil ? evict.map { String($0) } : nil
        let prior = sessionKey.flatMap { snapshot.profiles.removeValue(forKey: $0) }
        if file != nil, old == nil, count >= Self.capacity {
            let prior = pending.firstIndex { $0.key == id }.map { pending.remove(at: $0).cluster }
            if let prior, prior.similarity(x) >= 0.60 {
                groups = [prior]
            } else {
                if pending.count == 32 { pending.removeFirst() }
                pending.append((id, Cluster(day: currentDay, support: 1, features: x)))
                return { [weak self] in self?.pending = previous }
            }
        }
        if let i = groups.indices.max(by: { groups[$0].similarity(x) < groups[$1].similarity(x) }),
           groups[i].similarity(x) >= 0.60 {
            groups[i] = groups[i].updated(x, day: currentDay)
        } else {
            // Keep established themes. A one-off unrelated positive must
            // not invalidate three previously confirmed preferences.
            if groups.count == 3 {
                guard let i = groups.firstIndex(where: { $0.support == 1 }) else { return nil }
                groups.remove(at: i)
            }
            groups.append(Cluster(day: currentDay, support: 1, features: x))
        }
        func priority(_ groups: [Cluster]) -> (Int, Int, Int) {
            var day = 0, support = 0
            for group in groups { day = max(day, group.day); support = max(support, group.support) }
            return (support > 1 ? 1 : 0, day, support)
        }
        let removed = old == nil && count >= Self.capacity ? snapshot.profiles.min {
            let a = priority($0.value), b = priority($1.value)
            return a != b ? a < b : $0.key < $1.key
        } : nil
        if let removed { snapshot.profiles[removed.key] = nil }
        snapshot.profiles[id] = groups
        let shouldWrite = groups.contains { $0.support >= 2 } || removed?.value.contains { $0.support >= 2 } == true
        if shouldWrite { file?.stage(snapshot) }
        return { [weak self] in
            guard let self else { return }
            self.pending = previous
            self.snapshot.profiles[id] = old
            if let sessionKey, let prior { self.snapshot.profiles[sessionKey] = prior }
            if let removed { self.snapshot.profiles[removed.key] = removed.value }
            if shouldWrite { self.file?.stage(self.snapshot) }
        }
    }

    func boosts(for words: [String], after context: String, features: [Float]) -> [Float]? {
        guard active, !snapshot.profiles.isEmpty else { return nil }
        refresh()
        var vector: [Float]?
        return words.map { text in
            guard let groups = snapshot.profiles[key(text)] else { return 0 }
            if vector == nil { vector = self.features(context, features) }
            guard let x = vector else { return 0 }
            var best: Float = 0
            for group in groups where group.support >= 2 {
                let similarity = group.similarity(x)
                guard similarity > 0.60 else { continue }
                let strength = min(3.5, 2.6 + Float(group.support - 2) * 0.25)
                let recency = exp2f(Float(group.day - currentDay) / 21)
                best = max(best, strength * recency * min(1, (similarity - 0.60) * 3.5))
            }
            return best
        }
    }
}
