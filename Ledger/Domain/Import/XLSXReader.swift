import Compression
import Foundation

/// 极简 XLSX 读取器：只做「读出第一张工作表的文本网格」这一件事。
///
/// 为什么自己写：项目零第三方依赖，而微信账单只导出 XLSX。
/// XLSX 本质是一个 ZIP，里面 `xl/worksheets/sheet1.xml` 是数据、`xl/sharedStrings.xml` 是共享字符串表。
/// 这里不实现样式、公式、合并单元格——账单用不到，多写只会多错。
enum XLSXReader {
    enum ReadError: LocalizedError, Equatable {
        case notZip
        case missingSheet
        case corrupt(String)

        var errorDescription: String? {
            switch self {
            case .notZip: return "不是有效的 XLSX（ZIP 结构损坏）"
            case .missingSheet: return "XLSX 里找不到工作表"
            case .corrupt(let reason): return "XLSX 解析失败：\(reason)"
            }
        }
    }

    /// 读出第一张工作表的全部单元格，按行返回，行内按列号补齐成等长字符串数组。
    static func rows(data: Data) throws -> [[String]] {
        let entries = try zipEntries(in: data)
        guard let sheetEntry = entries.first(where: { $0.name.hasPrefix("xl/worksheets/sheet") }) else {
            throw ReadError.missingSheet
        }
        guard let sheetXML = try extract(sheetEntry, from: data) else {
            throw ReadError.corrupt("工作表解压失败")
        }

        var shared: [String] = []
        if let sharedEntry = entries.first(where: { $0.name == "xl/sharedStrings.xml" }),
           let sharedData = try extract(sharedEntry, from: data) {
            shared = SharedStringsParser.parse(sharedData)
        }

        return SheetParser.parse(sheetXML, sharedStrings: shared)
    }

    // MARK: - ZIP

    struct Entry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
    }

    static func zipEntries(in data: Data) throws -> [Entry] {
        let bytes = [UInt8](data)
        guard let eocd = findEndOfCentralDirectory(in: bytes) else { throw ReadError.notZip }
        let count = Int(readUInt16(bytes, eocd + 10))
        var offset = Int(readUInt32(bytes, eocd + 16))
        var entries: [Entry] = []
        entries.reserveCapacity(count)

        for _ in 0..<count {
            guard offset + 46 <= bytes.count, readUInt32(bytes, offset) == 0x0201_4b50 else {
                throw ReadError.corrupt("中央目录项签名错误")
            }
            let method = readUInt16(bytes, offset + 10)
            let compressed = Int(readUInt32(bytes, offset + 20))
            let uncompressed = Int(readUInt32(bytes, offset + 24))
            let nameLength = Int(readUInt16(bytes, offset + 28))
            let extraLength = Int(readUInt16(bytes, offset + 30))
            let commentLength = Int(readUInt16(bytes, offset + 32))
            let localOffset = Int(readUInt32(bytes, offset + 42))
            let nameStart = offset + 46
            guard nameStart + nameLength <= bytes.count else { throw ReadError.corrupt("文件名越界") }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLength)], as: UTF8.self)
            entries.append(
                Entry(
                    name: name,
                    method: method,
                    compressedSize: compressed,
                    uncompressedSize: uncompressed,
                    localOffset: localOffset
                )
            )
            offset = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    static func extract(_ entry: Entry, from data: Data) throws -> Data? {
        let bytes = [UInt8](data)
        let local = entry.localOffset
        guard local + 30 <= bytes.count, readUInt32(bytes, local) == 0x0403_4b50 else { return nil }
        let nameLength = Int(readUInt16(bytes, local + 26))
        let extraLength = Int(readUInt16(bytes, local + 28))
        let start = local + 30 + nameLength + extraLength
        guard start + entry.compressedSize <= bytes.count else { return nil }
        let payload = Data(bytes[start..<(start + entry.compressedSize)])

        switch entry.method {
        case 0:
            return payload
        case 8:
            return inflate(payload, expectedSize: entry.uncompressedSize)
        default:
            throw ReadError.corrupt("不支持的压缩算法 \(entry.method)")
        }
    }

    static func inflate(_ data: Data, expectedSize: Int) -> Data? {
        guard !data.isEmpty else { return Data() }
        let capacity = max(expectedSize, 4096)
        var output = Data(count: capacity)
        let written: Int = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                guard let dst = destination.bindMemory(to: UInt8.self).baseAddress,
                      let src = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(
                    dst,
                    capacity,
                    src,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }

    private static func findEndOfCentralDirectory(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let lowerBound = max(0, bytes.count - 65_557)
        var index = bytes.count - 22
        while index >= lowerBound {
            if readUInt32(bytes, index) == 0x0605_4b50 {
                return index
            }
            index -= 1
        }
        return nil
    }

    static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - sharedStrings.xml

/// 收集 `<si>` 里的全部文本（一个 si 可能被拆成多段 `<r><t>`）。
final class SharedStringsParser: NSObject, XMLParserDelegate {
    private var items: [String] = []
    private var current = ""
    private var inText = false

    static func parse(_ data: Data) -> [String] {
        let parser = SharedStringsParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "si" {
            current = ""
        } else if elementName == "t" {
            inText = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        if elementName == "t" {
            inText = false
        } else if elementName == "si" {
            items.append(current)
        }
    }
}

// MARK: - sheet1.xml

/// 把工作表解析成二维字符串网格；列号从单元格引用（A1、AB12）算出来，缺列补空串。
final class SheetParser: NSObject, XMLParserDelegate {
    private var rows: [[String]] = []
    private var currentRow: [String] = []
    private var currentValue = ""
    private var currentType = ""
    private var currentColumn = 0
    private var inValue = false
    private var inInlineText = false
    private var sharedStrings: [String] = []

    static func parse(_ data: Data, sharedStrings: [String]) -> [[String]] {
        let parser = SheetParser()
        parser.sharedStrings = sharedStrings
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.parse()
        return parser.rows
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "row":
            currentRow = []
        case "c":
            currentValue = ""
            currentType = attributeDict["t"] ?? ""
            currentColumn = Self.columnIndex(from: attributeDict["r"] ?? "")
        case "v":
            inValue = true
        case "t":
            inInlineText = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue || inInlineText { currentValue += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "v":
            inValue = false
        case "t":
            inInlineText = false
        case "c":
            let value: String
            if currentType == "s" {
                let index = Int(currentValue.trimmingCharacters(in: .whitespaces)) ?? -1
                value = (index >= 0 && index < sharedStrings.count) ? sharedStrings[index] : ""
            } else {
                value = currentValue
            }
            while currentRow.count < currentColumn {
                currentRow.append("")
            }
            if currentRow.count == currentColumn {
                currentRow.append(value)
            } else {
                currentRow[currentColumn] = value
            }
        case "row":
            rows.append(currentRow)
        default:
            break
        }
    }

    /// "AB12" → 27（0 基）。列号解析错了整张表会错位，所以单独抽出来自测。
    static func columnIndex(from reference: String) -> Int {
        var value = 0
        for character in reference.uppercased() {
            guard let ascii = character.asciiValue, ascii >= 65, ascii <= 90 else { break }
            value = value * 26 + Int(ascii - 64)
        }
        return max(0, value - 1)
    }
}
