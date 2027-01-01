import XCTest
import Foundation
@testable import Ledger

/// `SpokenAmountParser` 纯函数单元测试（全部数据自编，无真实卡号/隐私数据）。
final class SpokenAmountParserTests: XCTestCase {
    private let yuanScale: Int64 = 100

    private func assertMatchesValid(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let normalized = SpokenAmountParser.normalize(text)
        let matches = SpokenAmountParser.allAmounts(in: text)
        var previousEnd = 0
        for m in matches {
            XCTAssertGreaterThanOrEqual(m.minor, 0, "金额恒非负", file: file, line: line)
            XCTAssertGreaterThanOrEqual(m.confidence, 0.0, file: file, line: line)
            XCTAssertLessThanOrEqual(m.confidence, 1.0, file: file, line: line)
            XCTAssertGreaterThanOrEqual(m.range.location, previousEnd, "按位置升序且互不重叠", file: file, line: line)
            previousEnd = m.range.location + m.range.length
            guard let r = Range(m.range, in: normalized) else {
                return XCTFail("range 必须可在 normalized 文本上转换：\(m.range) in \(normalized)", file: file, line: line)
            }
            XCTAssertEqual(String(normalized[r]), m.matchedText, file: file, line: line)
        }
    }

    // MARK: - 1. normalize 与阿拉伯数字（6 个）

    func testNormalizeFullWidthDigitsAndYen() {
        XCTAssertEqual(SpokenAmountParser.normalize("￥８８．５元"), "¥88.5元")
        XCTAssertEqual(SpokenAmountParser.normalize("１２．５０"), "12.50")
    }

    func testNormalizeWhitespaceAndIdempotence() {
        let input = "  午饭  32\t块\r\n"
        let n = SpokenAmountParser.normalize(input)
        XCTAssertEqual(n, "午饭 32 块")
        XCTAssertEqual(SpokenAmountParser.normalize(n), n, "normalize 幂等")
    }

    func testNormalizePreservesChinesePauseComma() {
        XCTAssertEqual(SpokenAmountParser.normalize("午饭32，打车18"), "午饭32，打车18")
        XCTAssertEqual(SpokenAmountParser.allAmounts(in: "午饭32，打车18").map(\.minor), [3200, 1800])
    }

    func testArabicStandaloneIntegerPhrase() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32"), 3200)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "0"), 0)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: " 500 "), 50000)
    }

    func testArabicDecimalVariants() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32.5"), 3250)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32.50"), 3250)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "15.5元"), 1550)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32.5块"), 3250)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "１２．５"), 1250)
    }

    func testArabicThousandsAndYenPrefix() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "1,234.56"), 123456)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "¥88.5"), 8850)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "￥88.5"), 8850)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "1,234元"), 123400)
    }

    // MARK: - 2. 中文标准数字（6 个）

    func testChineseStandardThirtyFive() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三十五"), 35)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三十五"), 3500)
    }

    func testChineseStandardHundredZeroFive() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一百零五"), 105)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一百零五"), 10500)
    }

    func testChineseStandardThousandTwoHundredThirtyFour() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一千二百三十四"), 1234)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一千二百三十四"), 123400)
    }

    func testChineseWanAndShiWan() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("两万"), 20000)
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("十万"), 100000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "两万"), 2_000_000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十万"), 10_000_000)
    }

    func testChineseYiEqualsTenToPowerTenMinor() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一亿"), 100_000_000)
        // 1 亿元 = 100,000,000 元 × 100 分 = 10,000,000,000 分
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一亿"), 10_000_000_000)
    }

    func testChineseZeroVariants() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("零"), 0)
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("〇"), 0)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "零"), 0)
    }

    // MARK: - 3. 统一口语尾零省略规则 d * (U / 10) 与「零」重置（26 个）

    func testOmissionSanQianErIs3200Not3002() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三千二"), 3200)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三千二"), 320000)
        XCTAssertNotEqual(SpokenAmountParser.amountMinor(fromPhrase: "三千二"), 300200)
    }

    func testOmissionSanQianLiangBai() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三千两百"), 3200)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三千两百"), 320000)
    }

    func testOmissionSanQianErBaiWu() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三千二百五"), 3250)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三千二百五"), 325000)
    }

    func testOmissionYiWanEr() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一万二"), 12000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一万二"), 1_200_000)
    }

    func testOmissionYiWanErQianWu() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一万二千五"), 12500)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一万二千五"), 1_250_000)
    }

    func testOmissionYiWanLiangQianSan() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一万两千三"), 12300)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一万两千三"), 1_230_000)
    }

    func testOmissionSanBaiWu() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三百五"), 350)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三百五"), 35000)
    }

    func testOmissionYiBaiErIs120Yuan() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一百二"), 120)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一百二"), 12000)
    }

    func testOmissionLiangBai() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("两百"), 200)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "两百"), 20000)
    }

    func testOmissionShiEr() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("十二"), 12)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十二"), 1200)
    }

    func testOmissionSanShiErUnifiedByShiDivide10() {
        // 尾「二」前一单位是「十」：2 * (10/10) = 2 → 32，与「三千二」同一条公式
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三十二"), 32)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三十二"), 3200)
    }

    func testExplicitShiTailSanQianErShiIs3020() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三千二十"), 3020)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三千二十"), 302000)
    }

    func testExplicitLingSanQianLingErIs3002() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("三千零二"), 3002)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三千零二"), 300200)
    }

    func testExplicitLingResetsScaleInYiBaiLingWu() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一百零五"), 105)
        XCTAssertNotEqual(SpokenAmountParser.parseChineseInteger("一百零五"), 150)
    }

    func testShiWanLingWuIs100005() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("十万零五"), 100005)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十万零五"), 10_000_500)
    }

    func testShiWanLingWuBaiIs100500() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("十万零五百"), 100500)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十万零五百"), 10_050_000)
    }

    func testShiWanLingBaBaiIs100800() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("十万零八百"), 100800)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十万零八百"), 10_080_000)
    }

    func testShiWanWuWithoutLingIs105000() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("十万五"), 105000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十万五"), 10_500_000)
    }

    func testLiangQianWan() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("两千万"), 20_000_000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "两千万"), 2_000_000_000)
    }

    func testYiYiErImplicitScaleAfterYi() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一亿二"), 120_000_000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一亿二"), 12_000_000_000)
    }

    func testYiQianLingErShi() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一千零二十"), 1020)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "一千零二十"), 102000)
    }

    func testComplexMixedYiWanSectionWithZero() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("一千零五万零三十"), 10_050_030)
    }

    func testOmissionLiangBaiSanAndLiangWanSan() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("两百三"), 230)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "两百三"), 23000)
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("两万三"), 23000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "两万三"), 2_300_000)
    }

    func testOmissionLiuWanLiu() {
        XCTAssertEqual(SpokenAmountParser.parseChineseInteger("六万六"), 66000)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "六万六"), 6_600_000)
    }

    func testParseChineseIntegerRejectsNonChineseOrConsecutiveBareDigits() {
        XCTAssertNil(SpokenAmountParser.parseChineseInteger(""))
        XCTAssertNil(SpokenAmountParser.parseChineseInteger("abc"))
        XCTAssertNil(SpokenAmountParser.parseChineseInteger("123"))
        XCTAssertNil(SpokenAmountParser.parseChineseInteger("二三"))
    }

    // MARK: - 4. 块/元/圆 + 毛/角/分（10 个）

    func testSanBaiKuaiWuMao() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三百块五毛"), 30050)
    }

    func testBareJiaoAfterKuai() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三块五"), 350)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "15块5"), 1550)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32块5"), 3250)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三块五"), 3 * yuanScale + 50)
    }

    func testKuaiWuFenVersusWuMao() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32块5分"), 3205)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32块5毛"), 3250)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32块"), 3200)
    }

    func testLingAfterKuaiMeansFen() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三十块零五"), 3005)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "30块零5"), 3005)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "30块零5分"), 3005)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三十块零五分"), 3005)
    }

    func testTwoBareDigitsAfterKuaiTreatedAsJiaoFen() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32块05"), 3205)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32块05分"), 3205)
    }

    func testPureMaoAndJiao() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "八毛"), 80)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "5角"), 50)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "五毛五"), 55)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "五角五分"), 55)
    }

    func testLiangKuaiWuMaoBa() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "两块五毛八"), 258)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32块五毛八"), 3258)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "10元3角2分"), 1032)
    }

    func testShiWuKuaiBaMao() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十五块八毛"), 1580)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十五块"), 1500)
    }

    func testPureFenPhrases() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "五分"), 5)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "十二分"), 12)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "三毛"), 30)
    }

    func testDecimalRoundHalfUpToFenUsingIntegerMath() {
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "32.555"), 3256)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "0.05"), 5)
        XCTAssertEqual(SpokenAmountParser.amountMinor(fromPhrase: "0.01"), 1)
    }

    // MARK: - 5. 防溢出与非法输入（2 个）

    func testOverflowReturnsNilNeverTraps() {
        XCTAssertNil(SpokenAmountParser.amountMinor(fromPhrase: "99999999999999999999块"))
        XCTAssertNil(SpokenAmountParser.amountMinor(fromPhrase: String(repeating: "亿", count: 30) + "元"))
        XCTAssertNil(SpokenAmountParser.parseChineseInteger(String(repeating: "亿", count: 30)))
    }

    func testNegativeAndMalformedPhrasesRejected() {
        XCTAssertNil(SpokenAmountParser.amountMinor(fromPhrase: "-32"))
        XCTAssertNil(SpokenAmountParser.amountMinor(fromPhrase: ""))
        XCTAssertNil(SpokenAmountParser.amountMinor(fromPhrase: "1,23"))
        XCTAssertNil(SpokenAmountParser.amountMinor(fromPhrase: "五毛一百"))
        XCTAssertNil(SpokenAmountParser.amountMinor(fromPhrase: "abc"))
    }

    // MARK: - 6. 扫描、防误识别、非重叠与改口（18 个）

    func testFirstAmountAndAllAmountsOrdered() {
        let text = "午饭32.5，打车18块5，然后超市买了200"
        XCTAssertEqual(SpokenAmountParser.firstAmount(in: text)?.minor, 3250)
        XCTAssertEqual(SpokenAmountParser.allAmounts(in: text).map(\.minor), [3250, 1850, 20000])
        assertMatchesValid(text)
    }

    func testAllAmountsRangesAreValidUTF16InNormalizedText() {
        let raw = "　１２．５元，打车３２块　尾号1234"
        assertMatchesValid(raw)
        let all = SpokenAmountParser.allAmounts(in: raw)
        XCTAssertEqual(all.map(\.minor), [1250, 3200])
    }

    func testAllAmountsExcludesSubFragmentsOfMatchedPhrase() {
        let all = SpokenAmountParser.allAmounts(in: "三百块五毛")
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.minor, 30050)
        XCTAssertEqual(all.first?.matchedText, "三百块五毛")
    }

    func testAllAmountsDoesNotSplitThirtyTwoKuaiWuFen() {
        let all = SpokenAmountParser.allAmounts(in: "午饭32块5分")
        XCTAssertEqual(all.map(\.minor), [3205])
        assertMatchesValid("午饭32块5分")
    }

    func testExcludeCardTailKeywords() {
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "尾号1234").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "尾号1234的卡和尾号0000").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "后四位5678").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "1234尾号").isEmpty)
    }

    func testExcludeCardAndPhoneLongNumbers() {
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "卡号 0000000000000000").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "卡号0000000000000000").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "手机号13800138000").isEmpty)
        assertMatchesValid("卡号 0000000000000000")
    }

    func testExcludeYearMonthDayDates() {
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "2026年12月31日").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "12月5日").isEmpty)
        let withAmount = SpokenAmountParser.allAmounts(in: "12月5日花了五十块")
        XCTAssertEqual(withAmount.map(\.minor), [5000])
    }

    func testExcludeISODateAndTime() {
        let all = SpokenAmountParser.allAmounts(in: "2026-12-01 12:30 午饭 32")
        XCTAssertEqual(all.map(\.minor), [3200])
        assertMatchesValid("2026-12-01 12:30 午饭 32")
    }

    func testExcludePeopleCountAndOrdinalPeriod() {
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "3个人").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "第2期").isEmpty)
        let all = SpokenAmountParser.allAmounts(in: "我买了3杯奶茶一共45")
        XCTAssertEqual(all.map(\.minor), [4500])
    }

    func testExcludeOrdinalPeriodWithChineseAmount() {
        let all = SpokenAmountParser.allAmounts(in: "第2期还款一千二")
        XCTAssertEqual(all.map(\.minor), [120000])
    }

    func testExcludeNonAmountIdioms() {
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "三分之一").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "十分感谢").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "千万别买").isEmpty)
        XCTAssertTrue(SpokenAmountParser.allAmounts(in: "万一涨价").isEmpty)
        assertMatchesValid("三分之一 十分感谢")
    }

    func testYearFollowedByColloquialAmountStillFound() {
        let all = SpokenAmountParser.allAmounts(in: "2026年花了五万")
        XCTAssertEqual(all.map(\.minor), [5_000_000])
    }

    func testChineseColloquialInSentenceWithoutYuanUnit() {
        XCTAssertEqual(SpokenAmountParser.firstAmount(in: "午饭花了三千二")?.minor, 320000)
        XCTAssertEqual(SpokenAmountParser.firstAmount(in: "工资一万二")?.minor, 1_200_000)
        assertMatchesValid("午饭花了三千二，工资一万二")
    }

    func testPreferredAmountTextExplicitCorrections() {
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "午饭 38 不对是 32"), "32")
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "买鞋50改成65"), "65")
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "买鞋50说错了，是45"), "45")
    }

    func testPreferredAmountTextNotXIsYAndTrailingNegation() {
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "不是 38 是 32"), "32")
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "午饭 不是 38 是 32"), "32")
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "午饭 38 不是 32"), "38")
    }

    func testPreferredAmountTextTakesChronologicallyLastCorrection() {
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "午饭 30 改成 35，又不对是 28"), "28")
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "40不对是38改成42"), "42")
    }

    func testBestAmountMatchPrefersActualPaidOverOriginalPrice() {
        let match = SpokenAmountParser.bestAmountMatch(in: "原价99优惠10实付89")
        XCTAssertEqual(match?.minor, 8900)
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "原价99优惠10实付89"), "89")
    }

    func testEmptyOrAmountlessTextReturnsNilAndEmptyPreferred() {
        XCTAssertNil(SpokenAmountParser.firstAmount(in: "今天很开心"))
        XCTAssertEqual(SpokenAmountParser.allAmounts(in: "今天很开心"), [])
        XCTAssertEqual(SpokenAmountParser.preferredAmountText(in: "今天很开心"), "")
        assertMatchesValid("今天很开心")
    }
}
