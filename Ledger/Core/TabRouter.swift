import Foundation
import Combine

/// 跨页面切 Tab 的极简信号源：目前只有一个消费者（RootTabView），
/// 用来实现「明细主卡点净资产直接进资产页」，不再多叠一层资产总览。
@MainActor
final class TabRouter: ObservableObject {
    static let shared = TabRouter()

    @Published private(set) var pending: LedgerTab?

    private init() {}

    func request(_ tab: LedgerTab) {
        pending = tab
    }

    func consume() {
        pending = nil
    }
}
