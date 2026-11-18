import XCTest
@testable import BugaoshanSwift

/// 课程配色：色板互相可区分、随机取色不撞色、同名课程同色
final class CourseColorPaletteTests: XCTestCase {

    /// 可复现的随机源（SplitMix64）
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testPaletteColorsAreOpaqueAndDistinguishable() {
        let colors = CourseColorPalette.colors
        XCTAssertEqual(colors.count, 30)
        XCTAssertEqual(Set(colors).count, colors.count)
        for color in colors {
            XCTAssertEqual(color >> 24, 0xFF, String(format: "%08X 应不透明", color))
        }
        for i in colors.indices {
            for j in colors.indices where j > i {
                XCTAssertGreaterThanOrEqual(
                    CourseColorPalette.distance(colors[i], colors[j]), 0.07,
                    String(format: "%08X 与 %08X 太接近", colors[i], colors[j])
                )
            }
        }
    }

    /// 柔和 / 鲜明色板（「课程样式 → 配色」）：同样互相可区分、按色相排好；柔和的彩度低于默认，鲜明的高于默认
    func testAlternativeSchemesAreDistinguishable() {
        let minimumDistance: [CourseColorScheme: Double] = [.standard: 0.07, .soft: 0.058, .vivid: 0.09]
        for scheme in CourseColorScheme.allCases {
            let colors = scheme.colors
            XCTAssertGreaterThanOrEqual(colors.count, 24, "\(scheme)")
            XCTAssertEqual(Set(colors).count, colors.count, "\(scheme)")
            for color in colors {
                XCTAssertEqual(color >> 24, 0xFF, String(format: "%08X 应不透明", color))
            }
            for i in colors.indices {
                for j in colors.indices where j > i {
                    XCTAssertGreaterThanOrEqual(
                        CourseColorPalette.distance(colors[i], colors[j]), minimumDistance[scheme]!,
                        String(format: "\(scheme)：%08X 与 %08X 太接近", colors[i], colors[j])
                    )
                }
            }
        }
        XCTAssertEqual(CourseColorScheme.standard.colors, CourseColorPalette.colors)
    }

    func testAssignerDrawsFromChosenScheme() {
        for scheme in CourseColorScheme.allCases {
            var rng = SeededGenerator(state: 7)
            var assigner = CourseColorAssigner(scheme: scheme)
            let count = scheme.colors.count
            // 色板先用完，再到色板外补足，始终不重复
            let colors = (0..<(count + 10)).map { assigner.color(for: "课程\($0)", using: &rng) }
            XCTAssertEqual(Set(colors.prefix(count)), Set(scheme.colors), "\(scheme)")
            XCTAssertEqual(Set(colors).count, colors.count, "\(scheme)")
        }
        let recolored = CourseColorAssigner.recolored(
            [Course(id: "a", name: "高等数学", dayOfWeek: 1, startSection: 1, endSection: 2, colorValue: 0)],
            scheme: .vivid)
        XCTAssertTrue(CourseColorScheme.vivid.colors.contains(recolored[0].colorValue))
    }

    func testDifferentCoursesNeverShareColor() {
        for seed in 0..<20 {
            var rng = SeededGenerator(state: UInt64(seed))
            var assigner = CourseColorAssigner()
            // 色板 30 色先用完，再到色板外补足，始终不重复
            let colors = (0..<45).map { assigner.color(for: "课程\($0)", using: &rng) }
            XCTAssertEqual(Set(colors).count, colors.count)
            XCTAssertEqual(Set(colors.prefix(30)), Set(CourseColorPalette.colors))
            XCTAssertTrue(colors.allSatisfy { $0 >> 24 == 0xFF })
        }
    }

    func testSameNameSharesColor() {
        var assigner = CourseColorAssigner()
        let first = assigner.color(for: "高等数学 (01)")
        _ = assigner.color(for: "大学英语 (02)")
        XCTAssertEqual(assigner.color(for: "高等数学 (01)"), first)
    }

    /// 课不多时色相拉得开：最近的两门课也明显不同（纯随机抽 8 色时常落到 0.07 的相邻色）
    func testFewCoursesGetWellSpreadColors() {
        for seed in 0..<100 {
            var rng = SeededGenerator(state: UInt64(seed))
            var assigner = CourseColorAssigner()
            let colors = (0..<8).map { assigner.color(for: "课程\($0)", using: &rng) }
            var nearest = Double.infinity
            for i in colors.indices {
                for j in colors.indices where j > i {
                    nearest = min(nearest, CourseColorPalette.distance(colors[i], colors[j]))
                }
            }
            XCTAssertGreaterThan(nearest, 0.09, "seed \(seed)")
        }
    }

    func testPickAvoidsReservedColors() {
        let remaining = CourseColorPalette.colors[7]
        let reserved = CourseColorPalette.colors.filter { $0 != remaining }
        XCTAssertEqual(CourseColorPalette.pick(avoiding: reserved), remaining)

        // 课表里的旧配色（不在色板内）同样避开，且新色离它尽量远
        let legacyRed = 0xFFF44336
        var assigner = CourseColorAssigner(reserved: [legacyRed])
        XCTAssertNotEqual(assigner.color(for: "新课程"), legacyRed)
    }

    func testRecoloredKeepsCoursesAndGroupsByName() {
        let courses = [
            Course(id: "a", name: "高等数学 (01)", dayOfWeek: 1, startSection: 1, endSection: 2, colorValue: 0xFFF44336),
            Course(id: "b", name: "跨文化阅读 (42)", dayOfWeek: 3, startSection: 3, endSection: 4, colorValue: 0xFFF44336),
            Course(id: "c", name: "高等数学 (01)", dayOfWeek: 3, startSection: 1, endSection: 2, colorValue: 0xFF2196F3),
        ]
        let recolored = CourseColorAssigner.recolored(courses)
        XCTAssertEqual(recolored.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(recolored[0].colorValue, recolored[2].colorValue)
        XCTAssertNotEqual(recolored[0].colorValue, recolored[1].colorValue)
        XCTAssertEqual(recolored[1].dayOfWeek, 3)
    }
}
