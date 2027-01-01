import Foundation

enum BIFF8ReaderError: LocalizedError, Equatable {
    case notOLE2
    case malformedOLE2(String)
    case workbookMissing
    case malformedBIFF(String)

    var errorDescription: String? {
        switch self {
        case .notOLE2:
            return "这不是有效的 .xls 文件（缺少 OLE2 复合文档头）"
        case .malformedOLE2(let detail):
            return "Excel 文件结构损坏（\(detail)）"
        case .workbookMissing:
            return "Excel 文件里找不到 Workbook 工作簿流"
        case .malformedBIFF(let detail):
            return "Excel BIFF8 记录不完整（\(detail)）"
        }
    }
}

/// 纯 Foundation 的 OLE2 + BIFF8 只读解析器（建行 `.xls` 直导底座）。
///
/// 设计红线：
/// - 不做任何外部进程/第三方库调用，所有偏移与长度在读取前显式校验，损坏文件只 throw 不 trap；
/// - FAT / miniFAT / DIFAT 链全部带 visited 防环；
/// - SST 用「段数组 + 游标」读取，支持字符中途跨 CONTINUE 并读取新 flag 切换编码（Latin-1 / UTF-16LE）；
/// - 数值格式化绝不输出科学计数法，避免下游金额解析失败。
enum BIFF8XLSReader {
    static let ole2Magic: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    private static let endOfChain: UInt32 = 0xFFFF_FFFE

    // MARK: - 字节读取小工具（全部先查边界）

    private static func u16(_ b: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }

    private static func u32(_ b: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(b[offset])
            | (UInt32(b[offset + 1]) << 8)
            | (UInt32(b[offset + 2]) << 16)
            | (UInt32(b[offset + 3]) << 24)
    }

    private static func utf16String(fromUnits units: [UInt16]) -> String {
        String(decoding: units, as: UTF16.self)
    }

    // MARK: - OLE2 复合文档

    private struct DirectoryEntry {
        let name: String
        let type: UInt8
        let startSector: UInt32
        let size: Int
    }

    private struct OLE2Container {
        let bytes: [UInt8]
        let sectorSize: Int
        let miniSectorSize: Int
        let miniCutoff: UInt32
        let fat: [UInt32]
        let miniFAT: [UInt32]
        let miniStream: [UInt8]
        let entries: [DirectoryEntry]

        init(data: Data) throws {
            let b = Array(data)
            guard b.count >= 512, Array(b.prefix(8)) == BIFF8XLSReader.ole2Magic else {
                throw BIFF8ReaderError.notOLE2
            }
            self.bytes = b

            let sectorShift = u16(b, 0x1E)
            let miniShift = u16(b, 0x20)
            guard sectorShift >= 9, sectorShift <= 12, miniShift <= sectorShift else {
                throw BIFF8ReaderError.malformedOLE2("扇区大小位移非法")
            }
            let sSize = 1 << Int(sectorShift)
            let mSize = 1 << Int(miniShift)
            self.sectorSize = sSize
            self.miniSectorSize = mSize
            self.miniCutoff = u32(b, 0x38)

            let dirStart = u32(b, 0x30)
            let miniFATStart = u32(b, 0x3C)
            let difatStart = u32(b, 0x44)

            // 1. 收集 FAT 扇区号：头内 109 项 + DIFAT 链
            var fatSectors: [UInt32] = []
            for i in 0..<109 {
                let sid = u32(b, 0x4C + i * 4)
                if sid < BIFF8XLSReader.endOfChain {
                    fatSectors.append(sid)
                }
            }
            var difatVisited = Set<UInt32>()
            var difatSector = difatStart
            let perSectorU32 = sSize / 4
            while difatSector < BIFF8XLSReader.endOfChain {
                guard difatVisited.insert(difatSector).inserted else {
                    throw BIFF8ReaderError.malformedOLE2("DIFAT 链成环")
                }
                let sectorBytes = try Self.readSectorBytes(in: b, sectorSize: sSize, index: difatSector)
                for i in 0..<(perSectorU32 - 1) {
                    let sid = u32(sectorBytes, i * 4)
                    if sid < BIFF8XLSReader.endOfChain {
                        fatSectors.append(sid)
                    }
                }
                difatSector = u32(sectorBytes, (perSectorU32 - 1) * 4)
            }

            // 2. 读取 FAT 表
            var fatTable: [UInt32] = []
            fatTable.reserveCapacity(fatSectors.count * perSectorU32)
            for sid in fatSectors {
                let sectorBytes = try Self.readSectorBytes(in: b, sectorSize: sSize, index: sid)
                for i in 0..<perSectorU32 {
                    fatTable.append(u32(sectorBytes, i * 4))
                }
            }
            self.fat = fatTable

            // 3. 读目录流并解析 128 字节目录项
            let dirBytes = try Self.readRegularChain(
                start: dirStart, size: nil, bytes: b, sectorSize: sSize, fat: fatTable
            )
            var parsedEntries: [DirectoryEntry] = []
            var pos = 0
            while pos + 128 <= dirBytes.count {
                let chunk = Array(dirBytes[pos..<(pos + 128)])
                let nameLen = Int(u16(chunk, 0x40))
                let rawNameCount = max(0, min(nameLen - 2, 64))
                var units: [UInt16] = []
                if rawNameCount >= 2 {
                    for i in stride(from: 0, to: rawNameCount - 1, by: 2) {
                        units.append(u16(chunk, i))
                    }
                }
                parsedEntries.append(DirectoryEntry(
                    name: utf16String(fromUnits: units),
                    type: chunk[0x42],
                    startSector: u32(chunk, 0x74),
                    size: Int(u32(chunk, 0x78))
                ))
                pos += 128
            }
            self.entries = parsedEntries

            // 4. miniFAT 与 root 的 mini stream（小流读取需要）
            let miniFatBytes = miniFATStart < BIFF8XLSReader.endOfChain
                ? try Self.readRegularChain(start: miniFATStart, size: nil, bytes: b, sectorSize: sSize, fat: fatTable)
                : []
            var mFat: [UInt32] = []
            if miniFatBytes.count >= 4 {
                var mPos = 0
                while mPos + 4 <= miniFatBytes.count {
                    mFat.append(u32(miniFatBytes, mPos))
                    mPos += 4
                }
            }
            self.miniFAT = mFat

            if let root = parsedEntries.first(where: { $0.type == 5 }), root.size > 0, root.startSector < BIFF8XLSReader.endOfChain {
                self.miniStream = try Self.readRegularChain(
                    start: root.startSector, size: root.size, bytes: b, sectorSize: sSize, fat: fatTable
                )
            } else {
                self.miniStream = []
            }
        }

        func stream(named candidates: [String]) throws -> [UInt8] {
            for name in candidates {
                if let entry = entries.first(where: { $0.name == name && $0.type == 2 }) {
                    if entry.size == 0 { return [] }
                    if UInt32(entry.size) >= miniCutoff {
                        return try Self.readRegularChain(
                            start: entry.startSector, size: entry.size, bytes: bytes, sectorSize: sectorSize, fat: fat
                        )
                    }
                    return try readMiniChain(entry: entry)
                }
            }
            throw BIFF8ReaderError.workbookMissing
        }

        private func readMiniChain(entry: DirectoryEntry) throws -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(entry.size)
            var sector = entry.startSector
            var visited = Set<UInt32>()
            while sector < BIFF8XLSReader.endOfChain && out.count < entry.size {
                guard visited.insert(sector).inserted else {
                    throw BIFF8ReaderError.malformedOLE2("miniFAT 链成环")
                }
                guard sector < miniFAT.count else {
                    throw BIFF8ReaderError.malformedOLE2("miniFAT 索引越界")
                }
                let offset = Int(sector) * miniSectorSize
                guard offset >= 0, offset + miniSectorSize <= miniStream.count else {
                    throw BIFF8ReaderError.malformedOLE2("mini 流扇区越界")
                }
                out.append(contentsOf: miniStream[offset..<(offset + miniSectorSize)])
                sector = miniFAT[Int(sector)]
            }
            guard out.count >= entry.size else {
                throw BIFF8ReaderError.malformedOLE2("mini 流长度不足")
            }
            return Array(out.prefix(entry.size))
        }

        private static func readSectorBytes(in b: [UInt8], sectorSize: Int, index: UInt32) throws -> [UInt8] {
            guard index < BIFF8XLSReader.endOfChain else {
                throw BIFF8ReaderError.malformedOLE2("特殊扇区号不能作为普通扇区读取")
            }
            let idx = UInt64(index)
            let start = (idx + 1) * UInt64(sectorSize)
            let end = start + UInt64(sectorSize)
            guard end <= UInt64(b.count) else {
                throw BIFF8ReaderError.malformedOLE2("扇区越界")
            }
            return Array(b[Int(start)..<Int(end)])
        }

        private static func readRegularChain(
            start: UInt32, size: Int?, bytes: [UInt8], sectorSize: Int, fat: [UInt32]
        ) throws -> [UInt8] {
            if start >= BIFF8XLSReader.endOfChain || size == 0 { return [] }
            var out: [UInt8] = []
            if let size { out.reserveCapacity(min(size, bytes.count)) }
            var sector = start
            var visited = Set<UInt32>()
            while sector < BIFF8XLSReader.endOfChain {
                guard visited.insert(sector).inserted else {
                    throw BIFF8ReaderError.malformedOLE2("FAT 链成环")
                }
                guard sector < fat.count else {
                    throw BIFF8ReaderError.malformedOLE2("FAT 索引越界")
                }
                out.append(contentsOf: try readSectorBytes(in: bytes, sectorSize: sectorSize, index: sector))
                if let size, out.count >= size { break }
                sector = fat[Int(sector)]
            }
            if let size {
                guard out.count >= size else {
                    throw BIFF8ReaderError.malformedOLE2("普通流链长度不足")
                }
                return Array(out.prefix(size))
            }
            return out
        }
    }

    // MARK: - BIFF8 记录帧

    private struct BIFFRecord {
        let id: UInt16
        let body: [UInt8]
        let offset: Int
    }

    private static func parseRecords(_ stream: [UInt8]) -> [BIFFRecord] {
        var result: [BIFFRecord] = []
        var pos = 0
        while pos + 4 <= stream.count {
            let id = u16(stream, pos)
            let len = Int(u16(stream, pos + 2))
            // 显式检查 body 完整，避免截断记录越界
            guard pos + 4 + len <= stream.count else { break }
            result.append(BIFFRecord(id: id, body: Array(stream[(pos + 4)..<(pos + 4 + len)]), offset: pos))
            pos += 4 + len
        }
        return result
    }

    // MARK: - SST 段数组游标

    private struct SSTCursor {
        let segments: [[UInt8]]
        var segIndex: Int = 0
        var offset: Int = 0

        /// 读原始字节（用于字符串头 / rich / ext 等不带 CONTINUE flag 的区域）。
        mutating func readRaw(_ count: Int) throws -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(count)
            var remaining = count
            while remaining > 0 {
                try advanceToNonEmpty()
                let available = segments[segIndex].count - offset
                let step = min(available, remaining)
                out.append(contentsOf: segments[segIndex][offset..<(offset + step)])
                offset += step
                remaining -= step
            }
            return out
        }

        mutating func skipRaw(_ count: Int) throws {
            var remaining = count
            while remaining > 0 {
                try advanceToNonEmpty()
                let available = segments[segIndex].count - offset
                let step = min(available, remaining)
                offset += step
                remaining -= step
            }
        }

        private mutating func advanceToNonEmpty() throws {
            while segIndex < segments.count && offset >= segments[segIndex].count {
                segIndex += 1
                offset = 0
            }
            guard segIndex < segments.count else {
                throw BIFF8ReaderError.malformedBIFF("SST 数据提前结束")
            }
        }

        /// 读一个字符（任何跨 CONTINUE 切换都先读 1 字节新 flag 更新编码模式，再从该段第 1 字节后读字符）。
        mutating func readCharacter(is16Bit: inout Bool) throws -> UInt16 {
            var currentSeg = segIndex
            var currentOffset = offset
            while true {
                guard currentSeg < segments.count else {
                    throw BIFF8ReaderError.malformedBIFF("SST 字符跨段越界")
                }
                let needed = is16Bit ? 2 : 1
                if currentOffset + needed <= segments[currentSeg].count {
                    let value: UInt16
                    if is16Bit {
                        value = UInt16(segments[currentSeg][currentOffset]) | (UInt16(segments[currentSeg][currentOffset + 1]) << 8)
                    } else {
                        // 压缩串按 Latin-1 解码：Unicode scalar 值 = 字节值
                        value = UInt16(segments[currentSeg][currentOffset])
                    }
                    segIndex = currentSeg
                    offset = currentOffset + needed
                    return value
                }

                // 当前段剩余字节不足一个完整字符 → 切到下一非空 CONTINUE 段并先读 1 字节新 flag
                var nextSeg = currentSeg + 1
                while nextSeg < segments.count && segments[nextSeg].isEmpty {
                    nextSeg += 1
                }
                guard nextSeg < segments.count else {
                    throw BIFF8ReaderError.malformedBIFF("SST 缺少 CONTINUE 续段")
                }
                currentSeg = nextSeg
                is16Bit = (segments[currentSeg][0] & 0x01) != 0
                currentOffset = 1
            }
        }
    }

    private static func parseSST(segments: [[UInt8]]) throws -> [String] {
        guard let first = segments.first, first.count >= 8 else {
            throw BIFF8ReaderError.malformedBIFF("SST 头不足 8 字节")
        }
        var cursor = SSTCursor(segments: segments)
        _ = try cursor.readRaw(4) // total（跳过）
        let uniqueData = try cursor.readRaw(4)
        let unique = Int(u32(uniqueData, 0))
        // 防御损坏文件给出超大 unique 导致死循环：字符串至少要 3 字节头，但跨段压缩可为 0，
        // 这里给一个合理的上限（段总字节数 + 1），正常文件绝不会触及。
        let totalBytes = segments.reduce(0) { $0 + $1.count }
        guard unique >= 0, unique <= max(totalBytes, 1_000_000) else {
            throw BIFF8ReaderError.malformedBIFF("SST 字符串数量异常")
        }

        var strings: [String] = []
        strings.reserveCapacity(min(unique, 100_000))
        for _ in 0..<unique {
            let head = try cursor.readRaw(3)
            let cch = Int(u16(head, 0))
            let flags = head[2]
            var richBytes = 0
            if (flags & 0x08) != 0 {
                let cRunData = try cursor.readRaw(2)
                richBytes = Int(u16(cRunData, 0)) * 4
            }
            var extBytes = 0
            if (flags & 0x04) != 0 {
                let extData = try cursor.readRaw(4)
                extBytes = Int(u32(extData, 0))
            }

            var is16Bit = (flags & 0x01) != 0
            var units: [UInt16] = []
            units.reserveCapacity(cch)
            for _ in 0..<cch {
                units.append(try cursor.readCharacter(is16Bit: &is16Bit))
            }
            strings.append(utf16String(fromUnits: units))

            let trailing = richBytes + extBytes
            if trailing > 0 {
                try cursor.skipRaw(trailing)
            }
        }
        return strings
    }

    // MARK: - 数值与字符串格式化

    static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
            return String(Int64(value))
        }
        var text = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        if text == "-0" { text = "0" }
        return text
    }

    static func decodeRK(_ rk: UInt32) -> Double {
        var value: Double
        if (rk & 0x02) != 0 {
            // 算术右移（负数 RK 必须走 Int32 有符号右移）
            value = Double(Int32(bitPattern: rk) >> 2)
        } else {
            value = Double(bitPattern: UInt64(rk & 0xFFFF_FFFC) << 32)
        }
        if (rk & 0x01) != 0 {
            value /= 100.0
        }
        return value
    }

    private static func decodeInlineString(body: [UInt8], cchOffset: Int, flagsOffset: Int, charsOffset: Int) -> String {
        guard body.count > flagsOffset, body.count >= cchOffset + 2 else { return "" }
        let cch = Int(u16(body, cchOffset))
        let is16Bit = (body[flagsOffset] & 0x01) != 0
        let width = is16Bit ? 2 : 1
        let available = max(0, body.count - charsOffset)
        let count = min(cch, available / width)
        guard count > 0 else { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(count)
        for i in 0..<count {
            let p = charsOffset + i * width
            units.append(is16Bit ? u16(body, p) : UInt16(body[p]))
        }
        return utf16String(fromUnits: units)
    }

    // MARK: - 对外主入口

    static func rows(data: Data) throws -> [[String]] {
        let ole = try OLE2Container(data: data)
        let workbook = try ole.stream(named: ["Workbook", "Book"])
        let records = parseRecords(workbook)
        guard !records.isEmpty else {
            throw BIFF8ReaderError.malformedBIFF("工作簿流为空或无有效 BIFF 记录")
        }

        // 1. SST + 紧随的连续 CONTINUE（在 globals 段里）
        var sst: [String] = []
        var index = 0
        while index < records.count {
            if records[index].id == 0x00FC {
                var segments: [[UInt8]] = [records[index].body]
                var next = index + 1
                while next < records.count && records[next].id == 0x003C {
                    segments.append(records[next].body)
                    next += 1
                }
                sst = try parseSST(segments: segments)
                break
            }
            index += 1
        }

        // 2. 定位第一个 worksheet 子流：优先 BOUNDSHEET 第一个 sheet 的 BOF 字节偏移，其次 BOF 类型 0x0010 / 第二个 BOF
        var bofIndices: [Int] = []
        for (i, rec) in records.enumerated() where rec.id == 0x0809 {
            bofIndices.append(i)
        }
        var worksheetStart: Int?
        for rec in records where rec.id == 0x0085 {
            guard rec.body.count >= 4 else { continue }
            let targetOffset = Int(u32(rec.body, 0))
            if let hit = bofIndices.first(where: { records[$0].offset == targetOffset }) {
                worksheetStart = hit
                break
            }
        }
        if worksheetStart == nil {
            let foundIdx: Int? = bofIndices.first(where: { idx in
                records[idx].body.count >= 4 && u16(records[idx].body, 2) == 0x0010
            })
            let fallbackIdx: Int? = bofIndices.count >= 2 ? bofIndices[1] : nil
            worksheetStart = foundIdx ?? fallbackIdx
        }

        let cellRecords: [BIFFRecord]
        if let start = worksheetStart {
            var end = records.count
            var cursor = start + 1
            while cursor < records.count {
                if records[cursor].id == 0x000A { // 该子流 EOF
                    end = cursor
                    break
                }
                cursor += 1
            }
            cellRecords = Array(records[start..<end])
        } else {
            cellRecords = records
        }

        // 3. 收集单元格
        var cells: [Int: [Int: String]] = [:]
        var maxRow = -1
        var maxCol = -1

        func put(row: Int, col: Int, value: String) {
            cells[row, default: [:]][col] = value
            if row > maxRow { maxRow = row }
            if col > maxCol { maxCol = col }
        }

        var i = 0
        while i < cellRecords.count {
            let rec = cellRecords[i]
            let body = rec.body
            switch rec.id {
            case 0x00FD: // LABELSST
                if body.count >= 10 {
                    let row = Int(u16(body, 0))
                    let col = Int(u16(body, 2))
                    let sstIndex = Int(u32(body, 6))
                    let text = sstIndex >= 0 && sstIndex < sst.count ? sst[sstIndex] : ""
                    put(row: row, col: col, value: text)
                }
            case 0x0204: // LABEL（内联字符串）
                if body.count >= 9 {
                    let row = Int(u16(body, 0))
                    let col = Int(u16(body, 2))
                    put(row: row, col: col, value: decodeInlineString(body: body, cchOffset: 6, flagsOffset: 8, charsOffset: 9))
                }
            case 0x0203: // NUMBER
                if body.count >= 14 {
                    let row = Int(u16(body, 0))
                    let col = Int(u16(body, 2))
                    let bits = UInt64(u32(body, 6)) | (UInt64(u32(body, 10)) << 32)
                    put(row: row, col: col, value: formatNumber(Double(bitPattern: bits)))
                }
            case 0x027E: // RK
                if body.count >= 10 {
                    let row = Int(u16(body, 0))
                    let col = Int(u16(body, 2))
                    put(row: row, col: col, value: formatNumber(decodeRK(u32(body, 6))))
                }
            case 0x00BD: // MULRK
                if body.count >= 6 {
                    let row = Int(u16(body, 0))
                    let firstCol = Int(u16(body, 2))
                    let count = (body.count - 6) / 6
                    for step in 0..<count {
                        let rkOffset = 6 + step * 6
                        guard rkOffset + 4 <= body.count else { break }
                        put(row: row, col: firstCol + step, value: formatNumber(decodeRK(u32(body, rkOffset))))
                    }
                }
            case 0x0006: // FORMULA
                if body.count >= 14 {
                    let row = Int(u16(body, 0))
                    let col = Int(u16(body, 2))
                    let hasStringNext = i + 1 < cellRecords.count && cellRecords[i + 1].id == 0x0207
                    let specialTail = u16(body, 12) == 0xFFFF // 标准 BIFF8：末 2 字节 0xFFFF 表示特殊结果
                    let specialHead = u16(body, 6) == 0xFFFF
                    if hasStringNext && (specialTail || specialHead || body[6] == 0) {
                        // 字符串结果紧随 STRING 0x0207 记录
                        let sBody = cellRecords[i + 1].body
                        put(row: row, col: col, value: decodeInlineString(body: sBody, cchOffset: 0, flagsOffset: 2, charsOffset: 3))
                        i += 1
                    } else if !specialTail && !specialHead {
                        let bits = UInt64(u32(body, 6)) | (UInt64(u32(body, 10)) << 32)
                        put(row: row, col: col, value: formatNumber(Double(bitPattern: bits)))
                    } else if specialTail && body[6] == 1 {
                        // 布尔公式结果
                        put(row: row, col: col, value: (body.count > 8 && body[8] != 0) ? "1" : "0")
                    }
                }
            default:
                break
            }
            i += 1
        }

        guard maxRow >= 0, maxCol >= 0 else { return [] }
        var grid: [[String]] = []
        grid.reserveCapacity(maxRow + 1)
        for r in 0...maxRow {
            let rowMap = cells[r] ?? [:]
            var rowValues: [String] = []
            rowValues.reserveCapacity(maxCol + 1)
            for c in 0...maxCol {
                rowValues.append(rowMap[c] ?? "")
            }
            grid.append(rowValues)
        }
        return grid
    }
}
