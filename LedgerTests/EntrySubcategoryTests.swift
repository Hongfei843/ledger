import XCTest
@testable import Ledger

/// 记一笔页「二级标签」的排他逻辑。
///
/// 这个前缀是写进备注里的（`午餐 · 盒饭`），所以必须保证：
/// 再点别的标签是「替换」而不是「叠加」，点同一个是「取消」，
/// 换了一级分类时旧标签要被清掉。
final class EntrySubcategoryTests: XCTestCase {

    func testFirstPickPrefixesNote() {
        XCTAssertEqual(EntrySheet.applyingSubcategory("午餐", to: "", previous: nil), "午餐")
    }

    func testKeepingUserNoteAfterSubcategory() {
        XCTAssertEqual(
            EntrySheet.applyingSubcategory("午餐", to: "盒饭", previous: nil),
            "午餐 · 盒饭"
        )
    }

    func testPickingAnotherReplacesInsteadOfStacking() {
        XCTAssertEqual(
            EntrySheet.applyingSubcategory("水费", to: "午餐", previous: "午餐"),
            "水费"
        )
        XCTAssertEqual(
            EntrySheet.applyingSubcategory("水费", to: "午餐 · 盒饭", previous: "午餐"),
            "水费 · 盒饭"
        )
    }

    func testPickingSameAgainRemovesIt() {
        XCTAssertEqual(
            EntrySheet.applyingSubcategory("午餐", to: "午餐 · 盒饭", previous: "午餐"),
            "盒饭"
        )
        XCTAssertEqual(
            EntrySheet.applyingSubcategory("午餐", to: "午餐", previous: "午餐"),
            ""
        )
    }

    func testRemovingSubcategoryOnlyTouchesLeadingPrefix() {
        XCTAssertEqual(
            EntrySheet.removingSubcategory("午餐", from: "午餐 · 盒饭"),
            "盒饭"
        )
        XCTAssertEqual(
            EntrySheet.removingSubcategory("午餐", from: "盒饭 · 午餐"),
            "盒饭 · 午餐"
        )
    }

    /// 旧数据里可能已经叠了「燃气费 · 水费」这种两级前缀，
    /// 再选新标签时至少要把「已知二级名」那一层剥掉，不能继续往上加。
    func testKnownPrefixesAreStrippedEvenWithoutSessionState() {
        let result = EntrySheet.applyingSubcategory("午餐", to: "午餐 · 盒饭", previous: nil)
        XCTAssertEqual(result, "午餐 · 盒饭")
        XCTAssertEqual(
            EntrySheet.removingKnownSubcategoryPrefixes(from: "午餐 · 盒饭"),
            "盒饭"
        )
    }
    func testSubcategoryTagReadsLeadingLabel() {
        XCTAssertEqual(SeedData.subcategoryTag(in: "咖啡奶茶 · 拿铁"), "咖啡奶茶")
        XCTAssertEqual(SeedData.subcategoryTag(in: "外卖"), "外卖")
        XCTAssertEqual(SeedData.subcategoryTag(in: "外卖 · 加班"), "外卖")
        XCTAssertNil(SeedData.subcategoryTag(in: "和朋友吃饭"))
        XCTAssertNil(SeedData.subcategoryTag(in: nil))
    }

    /// 列表行要把标签单独画成胶囊，正文里就不能再重复那段前缀。
    func testStrippingSubcategoryTagLeavesBody() {
        XCTAssertEqual(SeedData.strippingSubcategoryTag("咖啡奶茶 · 拿铁"), "拿铁")
        XCTAssertEqual(SeedData.strippingSubcategoryTag("外卖 · 加班"), "加班")
        XCTAssertNil(SeedData.strippingSubcategoryTag("外卖"))
        XCTAssertNil(SeedData.strippingSubcategoryTag(nil))
        XCTAssertEqual(SeedData.strippingSubcategoryTag("和朋友吃饭"), "和朋友吃饭")
    }

}
