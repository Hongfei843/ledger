import XCTest
import Foundation
@testable import Ledger

/// 加密备份信封的防损坏/防恶意输入：
/// 轮数为负、盐过短等非法信封必须抛「口令错误或文件损坏」，而不是崩溃。
final class BackupCryptoCorruptedTests: XCTestCase {

    private func makeEnvelope(rounds: Int, salt: Data) -> BackupEnvelope {
        BackupEnvelope(
            format: BackupCrypto.format,
            envelopeVersion: BackupCrypto.envelopeVersion,
            exportedAt: Date(),
            summary: "测试",
            counts: BackupCounts(backup: LedgerBackup(
                formatVersion: 2, exportedAt: Date(),
                books: [], accounts: [], categories: [], txns: [], claims: [],
                loans: [], scheduleItems: [], statements: [], reconciliationRuns: [],
                debts: [], merchantRules: [], captureRecords: [], recurringRules: [],
                quickTemplates: []
            )),
            kdf: .init(alg: BackupCrypto.kdfAlgorithm, rounds: rounds, salt: salt),
            cipher: .init(
                alg: BackupCrypto.cipherAlgorithm,
                nonce: Data(repeating: 0, count: 12),
                tag: Data(repeating: 0, count: 16),
                data: Data()
            ),
            payloadSHA256: ""
        )
    }

    func testNegativeRoundsRejected() {
        let envelope = makeEnvelope(rounds: -5, salt: Data(repeating: 0, count: 16))
        XCTAssertThrowsError(try BackupCrypto.open(envelope, passphrase: "123456")) { error in
            guard case BackupCryptoError.wrongPassphraseOrCorrupted = error else {
                return XCTFail("应报损坏而不是其它错误：\(error)")
            }
        }
    }

    func testZeroRoundsRejected() {
        let envelope = makeEnvelope(rounds: 0, salt: Data(repeating: 0, count: 16))
        XCTAssertThrowsError(try BackupCrypto.open(envelope, passphrase: "123456")) { error in
            guard case BackupCryptoError.wrongPassphraseOrCorrupted = error else {
                return XCTFail("应报损坏而不是其它错误：\(error)")
            }
        }
    }

    func testHugeRoundsRejected() {
        let envelope = makeEnvelope(rounds: 100_000_001, salt: Data(repeating: 0, count: 16))
        XCTAssertThrowsError(try BackupCrypto.open(envelope, passphrase: "123456")) { error in
            guard case BackupCryptoError.wrongPassphraseOrCorrupted = error else {
                return XCTFail("应报损坏而不是其它错误：\(error)")
            }
        }
    }

    func testTinySaltRejected() {
        let envelope = makeEnvelope(rounds: BackupCrypto.defaultRounds, salt: Data(repeating: 0, count: 4))
        XCTAssertThrowsError(try BackupCrypto.open(envelope, passphrase: "123456")) { error in
            guard case BackupCryptoError.wrongPassphraseOrCorrupted = error else {
                return XCTFail("应报损坏而不是其它错误：\(error)")
            }
        }
    }
}
