import Foundation

/// 课程配色（ARGB）：导入、新建、随机配色时为课程取色，同一课表内不同课程互不重复。
///
/// 色板 30 色 = OKLCH 三圈明度（L 0.77 / 0.66 / 0.55）× 每圈 10 个色相：色相按 OKLab 弧长等分
/// （等角度会在色域窄的青色区挤成一团），三圈依次错开 1/3 步，任意两色 OKLab 距离 ≥ 0.071。
/// 旧版 Material 轮转色板只有 16 色常用，红/深橙、蓝/浅蓝、橙/琥珀这类邻色在浅色卡底上几乎分不出，
/// 课程一多还会从头循环撞色。数组按色相排序，课程编辑页的色块按此顺序排列。
enum CourseColorPalette {

    static let colors: [Int] = [
        0xFFB7445D, 0xFFFE9088, 0xFFE6653A, 0xFFB15301, 0xFFF29F4A, 0xFFC68204,
        0xFF8F6C02, 0xFFC7B73B, 0xFF979905, 0xFF667C02, 0xFF90C766, 0xFF50AA3D,
        0xFF068840, 0xFF42D09F, 0xFF04AB88, 0xFF098377, 0xFF12CBDD, 0xFF06A2C5,
        0xFF067BAA, 0xFF5DBEFF, 0xFF3694F6, 0xFF456CC8, 0xFFA5ACFE, 0xFF8F7DF3,
        0xFF7D5ABC, 0xFFD09AF7, 0xFFC16AD0, 0xFFA24B98, 0xFFF18ECB, 0xFFDF5E95,
    ]

    /// 候选与已用颜色的最小距离 ≥ 最远候选的这个比例时都可入选：
    /// 既保留随机性，又让前几门课的色相拉得最开（8 门课时最近两色的距离中位数 0.136，纯随机只有 0.084）
    private static let spreadTolerance = 0.8

    /// 随机取一个与 `used` 都不相同的颜色，优先离已用颜色最远的那批。
    /// 色板 30 色用完后在色板外随机生成补足，仍保证与已用颜色不同
    static func pick(avoiding used: some Collection<Int>) -> Int {
        var rng = SystemRandomNumberGenerator()
        return pick(avoiding: used, using: &rng)
    }

    static func pick<R: RandomNumberGenerator>(avoiding used: some Collection<Int>, using rng: inout R) -> Int {
        let usedSet = Set(used)
        var candidates = colors.filter { !usedSet.contains($0) }
        while candidates.isEmpty {
            candidates = (0..<48).map { _ in randomColor(using: &rng) }.filter { !usedSet.contains($0) }
        }
        guard !usedSet.isEmpty else { return candidates.randomElement(using: &rng)! }

        let usedLabs = usedSet.map(oklab)
        let scored = candidates.map { color in
            let lab = oklab(color)
            return (color: color, spread: usedLabs.map { distance(lab, $0) }.min()!)
        }
        let best = scored.map(\.spread).max()!
        let pool = scored.filter { $0.spread >= best * spreadTolerance }.map(\.color)
        return pool.randomElement(using: &rng)!
    }

    /// 两色的感知差异（OKLab 欧氏距离；0.02 左右肉眼刚能分辨）
    static func distance(_ a: Int, _ b: Int) -> Double {
        distance(oklab(a), oklab(b))
    }

    // MARK: - 色彩换算

    /// sRGB → OKLab（Björn Ottosson 2020）
    private static func oklab(_ argb: Int) -> SIMD3<Double> {
        func linear(_ shift: Int) -> Double {
            let c = Double((argb >> shift) & 0xFF) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let r = linear(16), g = linear(8), b = linear(0)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return SIMD3(
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    private static func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let d = a - b
        return (d * d).sum().squareRoot()
    }

    /// 色板用完时的补充色：随机色相，饱和度/亮度限定在与色板相近的中等区间（HSB → ARGB）
    private static func randomColor<R: RandomNumberGenerator>(using rng: inout R) -> Int {
        let hue = Double.random(in: 0..<1, using: &rng) * 6
        let saturation = Double.random(in: 0.45...0.75, using: &rng)
        let brightness = Double.random(in: 0.6...0.9, using: &rng)
        let sector = Int(hue) % 6
        let f = hue - Double(Int(hue))
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        let (r, g, b): (Double, Double, Double) = switch sector {
        case 0: (brightness, t, p)
        case 1: (q, brightness, p)
        case 2: (p, brightness, t)
        case 3: (p, q, brightness)
        case 4: (t, p, brightness)
        default: (brightness, p, q)
        }
        func channel(_ v: Double) -> Int { Int((v * 255).rounded()) }
        return 0xFF00_0000 | channel(r) << 16 | channel(g) << 8 | channel(b)
    }
}

/// 按课程名分配颜色：同名课程（同一门课的多个上课时段）共用一色，不同课程互不重复
struct CourseColorAssigner {
    private var colorByName: [String: Int] = [:]
    private var used: Set<Int> = []

    /// `reserved`：课表里已有、需要避开的颜色（如手动新建课程时其他课程的颜色）
    init(reserved: [Int] = []) {
        used = Set(reserved)
    }

    mutating func color(for name: String) -> Int {
        var rng = SystemRandomNumberGenerator()
        return color(for: name, using: &rng)
    }

    mutating func color<R: RandomNumberGenerator>(for name: String, using rng: inout R) -> Int {
        if let existing = colorByName[name] { return existing }
        let color = CourseColorPalette.pick(avoiding: used, using: &rng)
        colorByName[name] = color
        used.insert(color)
        return color
    }

    /// 给一批课程重新随机配色（课程顺序与其余字段不变）
    static func recolored(_ courses: [Course]) -> [Course] {
        var assigner = CourseColorAssigner()
        return courses.map { course in
            var course = course
            course.colorValue = assigner.color(for: course.name)
            return course
        }
    }
}
