import XCTest
@testable import Ledger

/// 快捷指令 IntentFile 内存直传桥：一次性消费、空/超大拒绝、不落磁盘。
final class IntentImageBridgeTests: XCTestCase {
    override func setUp() {
        super.setUp()
        IntentImageBridge.clear()
    }

    override func tearDown() {
        IntentImageBridge.clear()
        super.tearDown()
    }

    func testEnqueueAndTakeIsOneShot() {
        let id = UUID()
        let data = Data([0x89, 0x50, 0x4E, 0x47])
        XCTAssertTrue(IntentImageBridge.enqueue(data, id: id))
        let first = IntentImageBridge.take()
        XCTAssertEqual(first?.id, id)
        XCTAssertEqual(first?.data, data)
        XCTAssertNil(IntentImageBridge.take())
    }

    func testRejectsEmptyAndOversizedPayloads() {
        XCTAssertFalse(IntentImageBridge.enqueue(Data()))
        XCTAssertNil(IntentImageBridge.take())
        let huge = Data(count: IntentImageBridge.maxBytes + 1)
        XCTAssertFalse(IntentImageBridge.enqueue(huge))
        XCTAssertNil(IntentImageBridge.take())
        XCTAssertTrue(IntentImageBridge.enqueue(Data(count: 1024)))
        IntentImageBridge.clear()
        XCTAssertNil(IntentImageBridge.take())
    }
}
