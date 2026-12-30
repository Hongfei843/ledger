import XCTest
@testable import Ledger

/// 账单文本清洗：真账单里踩到的三个坑，各写一条兜住。
final class BillTextTests: XCTestCase {
    func testPlaceholderPartsAreDropped() {
        // 支付宝「电费 · /」：商品说明有值、备注是占位符。
        XCTAssertEqual(BillText.composeNote(["电费", "/"]), "电费")
        XCTAssertEqual(BillText.composeNote(["/", "-"]), nil)
        XCTAssertEqual(BillText.composeNote([nil, "  "]), nil)
    }

    func testAdvertisementIsDropped() {
        // 微信把引流文案写进了商品说明。
        XCTAssertEqual(
            BillText.composeNote(["打开拼多多，领更多现金红包", "盒马"]),
            "盒马"
        )
        XCTAssertNil(BillText.composeNote(["扫码领红包", "领取优惠券"]))
    }

    func testDuplicateSegmentsAreMerged() {
        // 商品与备注常常是同一句。
        XCTAssertEqual(BillText.composeNote(["兰州拉面", "兰州拉面"]), "兰州拉面")
        // 一段是另一段的前缀时只留信息更全的那条。
        XCTAssertEqual(BillText.composeNote(["兰州拉面", "兰州拉面（加肉）"]), "兰州拉面（加肉）")
        XCTAssertEqual(BillText.composeNote(["午饭", "美团的午饭"]), "美团的午饭")
    }

    func testWhitespaceAndSeparatorsAreNormalized() {
        XCTAssertEqual(BillText.composeNote(["  盒马  ", "  生鲜 "]), "盒马 · 生鲜")
        XCTAssertEqual(BillText.normalized("·腾讯视频·"), "腾讯视频")
    }

    func testPayeeUsesSameCleaning() {
        XCTAssertEqual(BillText.composePayee(["/"]), nil)
        XCTAssertEqual(BillText.composePayee(["国家电网"]), "国家电网")
    }

    func testAdvertisementPayeeKeepsBrandOnly() {
        // 微信把整句广告写进了「交易对方」，保留品牌比留整句有用。
        XCTAssertEqual(BillText.composePayee(["打开拼多多，领更多现金红包"]), "拼多多")
        XCTAssertNil(BillText.composePayee(["扫码关注公众号"]))
    }
}
