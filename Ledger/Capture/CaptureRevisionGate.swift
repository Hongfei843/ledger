import Foundation

/// 异步识别写回并发闸门（docs39 §2.4 / docs43 §4.1 R5）：
/// 晚到的 OCR/语音/规则结果不能覆盖用户手改、用户主动清除或已删除的草稿。
struct CaptureRevisionState {
    var draftVersion: Int
    var userEditedFields: Set<CaptureField> = []
    var userClearedFields: Set<CaptureField> = []
    var isDeleted: Bool = false
    var activeRunUUID: UUID?

    mutating func markUserEdited(_ field: CaptureField) {
        userEditedFields.insert(field)
        userClearedFields.remove(field)
        draftVersion += 1
    }

    mutating func markUserCleared(_ field: CaptureField) {
        userClearedFields.insert(field)
        userEditedFields.remove(field)
        draftVersion += 1
    }
}

enum CaptureRevisionGate {
    struct WriteBack {
        let expectedVersion: Int
        let runUUID: UUID
        let fields: Set<CaptureField>
    }

    enum Decision: Equatable {
        case allow
        case staleVersion
        case staleRun
        case deleted
        case protectedFields(Set<CaptureField>)
    }

    /// 只放行「同版本 + 同 run + 未删除 + 不含用户手改/清除字段」的写回。
    static func evaluate(_ writeBack: WriteBack, against state: CaptureRevisionState) -> Decision {
        if state.isDeleted { return .deleted }
        if let active = state.activeRunUUID, active != writeBack.runUUID { return .staleRun }
        if state.draftVersion != writeBack.expectedVersion { return .staleVersion }
        let protected = state.userEditedFields.union(state.userClearedFields)
        let blocked = writeBack.fields.intersection(protected)
        return blocked.isEmpty ? .allow : .protectedFields(blocked)
    }

    /// 部分字段可写：只保留未被保护的字段，供确认卡局部回填（不引入人为延迟）。
    static func permittedFields(_ fields: Set<CaptureField>, against state: CaptureRevisionState) -> Set<CaptureField> {
        fields.subtracting(state.userEditedFields.union(state.userClearedFields))
    }
}
