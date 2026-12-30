import XCTest
@testable import Ledger

/// 商家规则冻结提案 + 回放零误伤 + ASCII 词边界/长词优先（docs39 §2.3 / docs43 R6）。
final class MerchantRuleProposalTests: XCTestCase {
    func testCleanRawTextForLearningStripsChannelPrefixNoiseAndStopWords() {
        XCTAssertEqual(
            MerchantRuleSandbox.cleanRawTextForLearning("某支付-星巴克咖啡 订单"),
            "星巴克咖啡"
        )
        XCTAssertEqual(
            MerchantRuleSandbox.cleanRawTextForLearning("支付成功 便利店"),
            "便利店"
        )
    }

    func testProposeRequiresEnoughHitsAndExcludesExistingKeys() {
        let food = UUID()
        let shop = UUID()
        let records: [MerchantRuleSandbox.LearningRecord] = [
            .init(payee: "星巴克咖啡", categoryID: food),
            .init(payee: "星巴克饮品", categoryID: food),
            .init(payee: "星巴克烘培", categoryID: food),
            .init(payee: "星巴克餐饮", categoryID: food),
            .init(payee: "某书店", categoryID: shop),
            .init(payee: "某书店", categoryID: shop),
            .init(payee: "某书店", categoryID: shop)
        ]
        let proposals = MerchantRuleSandbox.propose(from: records, minHits: 3)
        XCTAssertTrue(proposals.contains { $0.key == "星巴克" && $0.categoryID == food })
        XCTAssertTrue(proposals.contains { $0.key.contains("书店") && $0.categoryID == shop })
        XCTAssertEqual(proposals.first?.thinking.count, 3)
        XCTAssertLessThanOrEqual(proposals.count, 3)
        let filtered = MerchantRuleSandbox.propose(from: records, existingKeys: ["星巴克"], minHits: 3)
        XCTAssertFalse(filtered.contains { $0.key == "星巴克" })
        XCTAssertTrue(filtered.contains { $0.key.contains("书店") })
    }

    func testReplayRejectsProposalThatWouldHurtConfirmedSamples() {
        let wanted = UUID()
        let original = UUID()
        let candidate = MerchantRuleSandbox.Candidate(
            key: "咖啡", categoryID: wanted, hits: 5, distinctMerchants: 3, precision: 1.0, thinking: []
        )
        let good = MerchantRuleReplay.Sample(
            id: UUID(), payee: "咖啡店", categoryID: nil, isConfirmed: true,
            isInterAccount: false, isSameDirection: true, expectedCategoryID: wanted
        )
        let safe = MerchantRuleReplay.evaluate(candidate: candidate, samples: [good])
        XCTAssertEqual(safe, .safe(newlyCorrect: 1, newlyWrong: 0))

        let hurt = MerchantRuleReplay.Sample(
            id: UUID(), payee: "咖啡店", categoryID: original, isConfirmed: true,
            isInterAccount: false, isSameDirection: true, expectedCategoryID: original
        )
        XCTAssertEqual(
            MerchantRuleReplay.evaluate(candidate: candidate, samples: [good, hurt]),
            .wouldHurt(newlyWrong: 1)
        )
        // 未确认 / 互转 / 反方向样本不参与回放
        let ignored = MerchantRuleReplay.Sample(
            id: UUID(), payee: "咖啡店", categoryID: original, isConfirmed: false,
            isInterAccount: true, isSameDirection: false, expectedCategoryID: original
        )
        XCTAssertEqual(
            MerchantRuleReplay.evaluate(candidate: candidate, samples: [good, ignored]),
            .safe(newlyCorrect: 1, newlyWrong: 0)
        )
    }

    func testRuleEngineUsesAsciiWordBoundaryLongestMatchAndDisabledFlag() {
        XCTAssertTrue(MerchantRuleEngine.containsKeyword("API", in: "DeepSeek API 充值"))
        XCTAssertFalse(MerchantRuleEngine.containsKeyword("tax", in: "taxi ride"))
        XCTAssertTrue(MerchantRuleEngine.containsKeyword("tax", in: "pay tax"))

        let food = UUID()
        let transport = UUID()
        let short = MerchantRuleEngine.Rule(key: "加油", categoryID: transport, priority: 50, isDisabled: false)
        let long = MerchantRuleEngine.Rule(key: "加油站便利", categoryID: food, priority: 10, isDisabled: false)
        XCTAssertEqual(MerchantRuleEngine.match(payee: "加油站便利店", rules: [short, long])?.categoryID, food)
        let disabled = MerchantRuleEngine.Rule(key: "加油站便利", categoryID: food, priority: 10, isDisabled: true)
        XCTAssertEqual(MerchantRuleEngine.match(payee: "加油站便利店", rules: [short, disabled])?.categoryID, transport)
    }
}
