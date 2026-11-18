import Foundation

/// 课程配色（ARGB）：导入、新建、随机配色时为课程取色，同一课表内不同课程互不重复。
///
/// 色板 30 色 = OKLCH 三圈明度（L 0.77 / 0.66 / 0.55）× 每圈 10 个色相：色相按 OKLab 弧长等分
/// （等角度会在色域窄的青色区挤成一团），三圈依次错开 1/3 步，任意两色 OKLab 距离 ≥ 0.071。
/// 旧版 Material 轮转色板只有 16 色常用，红/深橙、蓝/浅蓝、橙/琥珀这类邻色在浅色卡底上几乎分不出，
/// 课程一多还会从头循环撞色。数组按色相排序，课程编辑页的色块按此顺序排列。
enum CourseColorPalette {

    /// 默认色板（也是 `CourseColorScheme.standard`）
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
    /// 色板用完后在色板外随机生成补足（饱和度随色板），仍保证与已用颜色不同
    static func pick(avoiding used: some Collection<Int>, scheme: CourseColorScheme = .standard) -> Int {
        var rng = SystemRandomNumberGenerator()
        return pick(avoiding: used, scheme: scheme, using: &rng)
    }

    static func pick<R: RandomNumberGenerator>(
        avoiding used: some Collection<Int>, scheme: CourseColorScheme = .standard, using rng: inout R
    ) -> Int {
        let usedSet = Set(used)
        var candidates = scheme.colors.filter { !usedSet.contains($0) }
        while candidates.isEmpty {
            candidates = (0..<48).map { _ in randomColor(saturation: scheme.fallbackSaturation, using: &rng) }
                .filter { !usedSet.contains($0) }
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

    /// 色板用完时的补充色：随机色相，饱和度按色板（默认 0.45–0.75）、亮度限定在中等区间（HSB → ARGB）
    private static func randomColor<R: RandomNumberGenerator>(
        saturation range: ClosedRange<Double>, using rng: inout R
    ) -> Int {
        let hue = Double.random(in: 0..<1, using: &rng) * 6
        let saturation = Double.random(in: range, using: &rng)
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

/// 随机配色用的色板（「课程样式 → 配色色板」，2026-11-18）。默认即原来的 30 色。
/// 课程卡底色是「课程色 × 颜色浓度 × 0.28」铺在白底上，色板之间的差别主要在饱和度：
/// - 柔和：OKLCH 明度 0.80 / 0.70 / 0.60 × 每圈 8 个色相，彩度 0.08（莫兰迪色），任意两色 OKLab 距离 ≥ 0.060
/// - 鲜明：明度 0.70 / 0.60 / 0.50 × 每圈 10 个色相，各色相取 sRGB 内的最大彩度（上限 0.30），距离 ≥ 0.094
/// 生成方法同默认色板（色相按 OKLab 弧长等分，三圈错开 1/3 步），改色板要跑 `CourseColorPaletteTests`
enum CourseColorScheme: String, CaseIterable, Sendable {
    case standard = ""
    case soft
    case vivid

    /// 与 AppConfig 共用的存储键：解析器等非主线程代码直接读 UserDefaults
    static let storageKey = "course_color_scheme"

    /// 当前选中的色板（App 内的导入、新建课程、随机配色用它；单测不经过这里）
    static var current: CourseColorScheme {
        UserDefaults.standard.string(forKey: storageKey).flatMap(CourseColorScheme.init(rawValue:)) ?? .standard
    }

    var colors: [Int] {
        switch self {
        case .standard: CourseColorPalette.colors
        case .soft: Self.softColors
        case .vivid: Self.vividColors
        }
    }

    /// 色板用完后补充色的饱和度区间
    fileprivate var fallbackSaturation: ClosedRange<Double> {
        switch self {
        case .standard: 0.45...0.75
        case .soft: 0.2...0.4
        case .vivid: 0.75...1
        }
    }

    private static let softColors: [Int] = [
        0xFFA96C7A, 0xFFEDA9A8, 0xFFCB8D7D, 0xFFA77254, 0xFFE2B487, 0xFFB99964,
        0xFF8F8046, 0xFFC0C386, 0xFF93A870, 0xFF668C5E, 0xFF94CEA8, 0xFF69AF97,
        0xFF3F9087, 0xFF7CCED2, 0xFF5FABBE, 0xFF4989A7, 0xFF92C4EE, 0xFF829FD1,
        0xFF727CB0, 0xFFBDB5EE, 0xFFAA92C7, 0xFF96719E, 0xFFDFABD2, 0xFFC58AA5,
    ]

    private static let vividColors: [Int] = [
        0xFFB7004D, 0xFFFF626B, 0xFFEE1200, 0xFFAC3400, 0xFFEC7C00, 0xFFBD6600,
        0xFF7B5F00, 0xFFAEA200, 0xFF7E8900, 0xFF43BC00, 0xFF237700, 0xFF009B39,
        0xFF00BB83, 0xFF007465, 0xFF009394, 0xFF00B0D3, 0xFF0067A8, 0xFF0083DE,
        0xFF679CFF, 0xFF004DEA, 0xFF6667FF, 0xFF5B14FF, 0xFFBA79FF, 0xFFAA31FF,
        0xFF8900D3, 0xFFF237FF, 0xFFD100CB, 0xFFA70095, 0xFFFF4BBB, 0xFFE6007D,
    ]
}

/// 按课程名分配颜色：同名课程（同一门课的多个上课时段）共用一色，不同课程互不重复
struct CourseColorAssigner {
    private var colorByName: [String: Int] = [:]
    private var used: Set<Int> = []
    private let scheme: CourseColorScheme

    /// `reserved`：课表里已有、需要避开的颜色（如手动新建课程时其他课程的颜色）
    init(reserved: [Int] = [], scheme: CourseColorScheme = .standard) {
        used = Set(reserved)
        self.scheme = scheme
    }

    mutating func color(for name: String) -> Int {
        var rng = SystemRandomNumberGenerator()
        return color(for: name, using: &rng)
    }

    mutating func color<R: RandomNumberGenerator>(for name: String, using rng: inout R) -> Int {
        if let existing = colorByName[name] { return existing }
        let color = CourseColorPalette.pick(avoiding: used, scheme: scheme, using: &rng)
        colorByName[name] = color
        used.insert(color)
        return color
    }

    /// 给一批课程重新随机配色（课程顺序与其余字段不变）
    static func recolored(_ courses: [Course], scheme: CourseColorScheme = .standard) -> [Course] {
        var assigner = CourseColorAssigner(scheme: scheme)
        return courses.map { course in
            var course = course
            course.colorValue = assigner.color(for: course.name)
            return course
        }
    }
}
