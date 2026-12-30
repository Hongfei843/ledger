import XCTest
@testable import Ledger

/// 并发写回闸门 + 导入整批原子守门（docs39 §2.4/§2.6）。
final class ConcurrencyAndImportGateTests: XCTestCase {
    func testRevisionGateBlocksStaleRunStaleVersionDeletedAndProtectedFields() {
        let run = UUID()
        let newerRun = UUID()
        var state = CaptureRevisionState(draftVersion: 2, activeRunUUID: run)
        let write = CaptureRevisionGate.WriteBack(
            expectedVersion: 2, runUUID: run, fields: [.amount, .payee]
        )
        XCTAssertEqual(CaptureRevisionGate.evaluate(write, against: state), .allow)

        state.markUserEdited(.payee)
        let editedWrite = CaptureRevisionGate.WriteBack(
            expectedVersion: 3, runUUID: run, fields: [.amount, .payee]
        )
        XCTAssertEqual(CaptureRevisionGate.evaluate(write, against: state), .staleVersion)
        XCTAssertEqual(
            CaptureRevisionGate.evaluate(editedWrite, against: state),
            .protectedFields([.payee])
        )
        XCTAssertEqual(
            CaptureRevisionGate.permittedFields([.amount, .payee], against: state),
            [.amount]
        )
        state.markUserCleared(.amount)
        let afterClearedWrite = CaptureRevisionGate.WriteBack(
            expectedVersion: 4, runUUID: run, fields: [.amount, .payee]
        )
        XCTAssertEqual(
            CaptureRevisionGate.evaluate(afterClearedWrite, against: state),
            .protectedFields([.amount, .payee])
        )

        state.activeRunUUID = newerRun
        XCTAssertEqual(CaptureRevisionGate.evaluate(afterClearedWrite, against: state), .staleRun)
        state.activeRunUUID = run
        XCTAssertEqual(
            CaptureRevisionGate.evaluate(
                CaptureRevisionGate.WriteBack(expectedVersion: 2, runUUID: run, fields: [.amount]),
                against: state
            ),
            .staleVersion
        )
        state.isDeleted = true
        XCTAssertEqual(CaptureRevisionGate.evaluate(afterClearedWrite, against: state), .deleted)
    }

    func testImportBatchValidatorAggregatesRowErrorsAndRefusesWholeBatch() {
        let now = Date()
        let rows = [
            ImportBatchRow(line: 2, amountMinor: 2952, occurredAt: now, accountHint: "卡A", externalId: "ORD-1"),
            ImportBatchRow(line: 3, amountMinor: nil, occurredAt: now, accountHint: "卡A", externalId: nil),
            ImportBatchRow(line: 4, amountMinor: -10, occurredAt: nil, accountHint: " ", externalId: "ORD-1")
        ]
        let verdict = ImportBatchValidator.validate(rows: rows, knownExternalIds: ["ORD-OLD"])
        XCTAssertFalse(verdict.shouldWrite)
        let codes = Set(verdict.issues.map(\.code))
        XCTAssertTrue(codes.contains("MISSING_AMOUNT"))
        XCTAssertTrue(codes.contains("NON_POSITIVE_AMOUNT"))
        XCTAssertTrue(codes.contains("MISSING_DATE"))
        XCTAssertTrue(codes.contains("MISSING_ACCOUNT"))
        XCTAssertTrue(codes.contains("BATCH_DUPLICATE_ID"))
        XCTAssertEqual(verdict.batchDuplicateCount, 1)
        XCTAssertEqual(verdict.knownDuplicateCount, 0)
    }

    func testImportBatchValidatorAllowsKnownDuplicatesAndDetectsAggregateOverflow() {
        let now = Date()
        let clean = [
            ImportBatchRow(line: 2, amountMinor: 1000, occurredAt: now, accountHint: "卡A", externalId: "ORD-1"),
            ImportBatchRow(line: 3, amountMinor: 2000, occurredAt: now, accountHint: "卡A", externalId: "ORD-OLD")
        ]
        let verdict = ImportBatchValidator.validate(rows: clean, knownExternalIds: ["ORD-OLD"])
        XCTAssertTrue(verdict.shouldWrite)
        XCTAssertEqual(verdict.validCount, 2)
        XCTAssertEqual(verdict.knownDuplicateCount, 1)

        let huge = [
            ImportBatchRow(line: 2, amountMinor: Int64.max, occurredAt: now, accountHint: "卡A", externalId: nil),
            ImportBatchRow(line: 3, amountMinor: Int64.max, occurredAt: now, accountHint: "卡A", externalId: nil)
        ]
        let overflow = ImportBatchValidator.validate(rows: huge)
        XCTAssertFalse(overflow.shouldWrite)
        XCTAssertTrue(overflow.issues.contains { $0.code == "AGGREGATE_OVERFLOW" })
    }
}
