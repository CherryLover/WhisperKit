@testable import AXCohere
import MLX
import XCTest

// ┌──────────────────────────────────────────────────────────────────┐
// │ FrontendTests：log-Mel 前端对照 Python 参考（无需模型权重）           │
// └──────────────────────────────────────────────────────────────────┘

final class FrontendTests: XCTestCase {
    func testFilterbankMatchesReference() {
        let fb = MelFrontend.slaneyFilterbank()
        let bins = MelFrontend.nFFT / 2 + 1
        assertClose(Array(fb[10 * bins ..< 11 * bins]), Fixtures.reference.filterbank_row10, tolerance: 1e-6)
        XCTAssertEqual(fb.reduce(0, +), Fixtures.reference.filterbank_sum, accuracy: 1e-3)
    }

    func testMelWithoutDitherMatchesReference() {
        var frontend = MelFrontend()
        frontend.dither = 0
        check(frontend, against: Fixtures.reference.nodither)
    }

    /// 抖动用 key(N) 的 threefry 随机数：MLX Swift 与 Python 应逐位一致。
    func testMelWithDitherMatchesReference() {
        check(MelFrontend(), against: Fixtures.reference.dither)
    }

    func testShortInputIsAllPadding() {
        let (features, length) = MelFrontend()([Float](repeating: 0.1, count: 100))
        XCTAssertEqual(length, 0)
        XCTAssertEqual(features.shape, [1, 1, 128])
        XCTAssertEqual(abs(features).sum().item(Float.self), 0)
    }

    private func check(_ frontend: MelFrontend, against expected: Reference.Mel) {
        let (features, length) = frontend(Fixtures.syntheticSignal())
        XCTAssertEqual(features.shape, [1] + expected.shape)
        XCTAssertEqual(length, expected.length)
        for (row, values) in zip(expected.rows, expected.values) {
            assertClose(features[0, row].asArray(Float.self), values, tolerance: 2e-3, row: row)
        }
        let valid = features[0, ..<length]
        XCTAssertEqual(valid.mean().item(Float.self), expected.mean, accuracy: 1e-4)
        XCTAssertEqual(abs(valid).mean().item(Float.self), expected.absmean, accuracy: 1e-4)
    }

    private func assertClose(_ got: [Float], _ want: [Float], tolerance: Float, row: Int = -1,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(got.count, want.count, file: file, line: line)
        let worst = zip(got, want).map { abs($0 - $1) / max(1, abs($1)) }.max() ?? 0
        XCTAssertLessThan(worst, tolerance, "row \(row) max error \(worst)", file: file, line: line)
    }
}
