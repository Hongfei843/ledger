import SwiftUI
import SwiftData

/// 一键初始化：清空全部业务数据与非模型缓存、重建默认数据，同时保留外观与安全偏好。
/// 强制倒计时 3 秒才能点，避免误触。
struct ResetDataView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var countdown: Int?
    @State private var done = false
    @State private var showFinalConfirm = false
    @State private var resetError: String?

    private var armed: Bool { countdown == nil && !done }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("初始化数据", mode: .push)
            List {
                Section {
                    Label("清空后不可恢复", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                    Text("清空全部账本、账户、流水（含回收站）、导入批次、导入回执与业务缓存，并重建默认账本与分类。皮肤、主题色、图标风格、触感、提醒开关与面容锁偏好保留。下次启动会重新进入初始引导（可跳过）。提示：系统选「卸载 App」会保留沙盒数据，选「删除 App」才会彻底清空。")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }

                Section {
                    NavigationLink {
                        ExportView()
                            .hidesLedgerTabBarOnPush()
                    } label: {
                        Label("先导出一次备份", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("导出的 zip 含完整备份，换机或误清空时可以恢复。")
                }

                Section {
                    Button(role: .destructive) {
                        startCountdown()
                    } label: {
                        HStack {
                            Spacer()
                            if let countdown {
                                Text("请稍候 \(countdown) 秒…")
                                    .foregroundStyle(Theme.textSecondary)
                            } else if done {
                                Label("已清空", systemImage: "checkmark")
                                    .foregroundStyle(Theme.income)
                            } else {
                                Text("清空所有数据")
                            }
                            Spacer()
                        }
                    }
                    .disabled(countdown != nil || done)
                } footer: {
                    Text("倒计时结束后还会再弹一次确认，不会直接删除。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .alert("确认清空所有数据？", isPresented: $showFinalConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { wipe() }
        } message: {
            Text("此操作不可撤销。如果没有备份，数据将永久丢失。")
        }
        .alert("清空失败", isPresented: Binding(
            get: { resetError != nil },
            set: { if !$0 { resetError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(resetError ?? "")
        }
    }

    private func startCountdown() {
        countdown = 3
        Task {
            for remaining in stride(from: 2, through: 1, by: -1) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                countdown = remaining
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            countdown = nil
            showFinalConfirm = true
        }
    }

    private func wipe() {
        do {
            try context.delete(model: Txn.self)
            try context.delete(model: Claim.self)
            try context.delete(model: Statement.self)
            try context.delete(model: Loan.self)
            try context.delete(model: LoanScheduleItem.self)
            try context.delete(model: RecurringRule.self)
        try context.delete(model: Budget.self)
            try context.delete(model: Debt.self)
            try context.delete(model: QuickTemplate.self)
            try context.delete(model: ReconciliationRun.self)
            try context.delete(model: Account.self)
            try context.delete(model: Category.self)
            try context.delete(model: Book.self)
            try context.delete(model: MerchantRule.self)
            try context.delete(model: CaptureRecord.self)
            // 逐条显式删除兜底：确保软删回收站记录与全部关系实例零残留。
            for item in try context.fetch(FetchDescriptor<Txn>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Claim>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Statement>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Loan>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<LoanScheduleItem>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<RecurringRule>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Budget>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Debt>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<QuickTemplate>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<ReconciliationRun>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Account>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Category>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<Book>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<MerchantRule>()) { context.delete(item) }
            for item in try context.fetch(FetchDescriptor<CaptureRecord>()) { context.delete(item) }
        } catch {
            // 删除本身失败说明容器异常，继续重建没有意义：中止并提示。
            resetError = "清空数据失败：\(error.localizedDescription)"
            Haptics.warning()
            return
        }
        guard PersistenceGuard.save(context, "初始化数据") else {
            resetError = "清空数据保存失败，已撤销本次清空"
            Haptics.warning()
            return
        }

        // 清库保存成功后才清非模型业务缓存（导入批次、回执、忽略集合、上次账户/分类记忆等）；
        // 放在 SeedData.bootstrapIfNeeded 之前，让 seed.categories.version 由重建流程重新写入。
        ResetDataCleaner.applyNonModelCleanup(defaults: .standard)
        UserDefaults.standard.removeObject(forKey: "seed.categories.version")
        UserDefaults.standard.removeObject(forKey: "onboarding.completed")
        BookScope.setCurrent(nil)
        SeedData.bootstrapIfNeeded(context: context)
        SeedData.removeDefaultPlaceholderAccounts(context: context)
        PersistenceGuard.save(context, "初始化数据收尾")
        // 清掉全部贷款/信用卡提醒，避免旧数据（已删除）的提醒残留到通知中心。
        NotificationService.reschedule(context: context)

        countdown = nil
        done = true
        Haptics.success()
    }
}
