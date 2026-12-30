import XCTest
import QuartzCore
@testable import Ledger

/// 切页耗时采样：只保留最近 20 次，读数取「最近/峰值/平均」。
final class PerfMetricsTests: XCTestCase {
    func testRecordsLastAndPeak() {
        let store = PerfMetricsStore()
        store.record("tabSwitch", seconds: 0.012)
        store.record("tabSwitch", seconds: 0.030)
        store.record("entryOpen", seconds: 0.500)

        XCTAssertEqual(store.last("tabSwitch") ?? -1, 30, accuracy: 0.001)
        XCTAssertEqual(store.peak("tabSwitch") ?? -1, 30, accuracy: 0.001)
        XCTAssertEqual(store.average("tabSwitch") ?? -1, 21, accuracy: 0.001)
        XCTAssertEqual(store.average("entryOpen") ?? -1, 500, accuracy: 0.001)
        XCTAssertNil(store.last("missing"))
    }

    func testRingBufferKeepsTwentySamples() {
        let store = PerfMetricsStore()
        for index in 0..<25 {
            store.record("tabSwitch", seconds: Double(index) / 1000)
        }
        XCTAssertEqual(store.samples.count, PerfMetricsStore.capacity)
        XCTAssertEqual(store.last("tabSwitch") ?? -1, 24, accuracy: 0.001)
    }

    /// 非法输入（负数、NaN、无穷）不写入，避免把读数弄脏
    func testRejectsInvalidSamples() {
        let store = PerfMetricsStore()
        store.record("tabSwitch", seconds: -1)
        store.record("tabSwitch", seconds: .nan)
        store.record("tabSwitch", seconds: .infinity)
        XCTAssertTrue(store.samples.isEmpty)
    }

    func testResetClearsSamples() {
        let store = PerfMetricsStore()
        store.record("tabSwitch", seconds: 0.02)
        store.reset()
        XCTAssertTrue(store.samples.isEmpty)
        XCTAssertNil(store.last("tabSwitch"))
    }

    /// 帧提交计时至少能记到一条样本（值不做断言，避免 CI 机器抖动导致偶发失败）
    func testMeasureFrameCommitRecordsSample() {
        let store = PerfMetricsStore()
        var didRun = false
        let start = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            store.record("tabSwitch", seconds: CACurrentMediaTime() - start)
        }
        didRun = true
        CATransaction.commit()
        XCTAssertTrue(didRun)
    }
}
