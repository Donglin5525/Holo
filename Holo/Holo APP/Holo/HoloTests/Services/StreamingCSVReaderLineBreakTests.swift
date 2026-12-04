//
//  StreamingCSVReaderLineBreakTests.swift
//  HoloTests
//
//  流式 CSV 读取器的换行处理回归测试。
//  根因：Swift 里 "\r\n" 是单个 Character，按 Character 比较 "\n"/"\r" 永远不相等，
//  CRLF 文件（Excel / Windows / 不少银行账单导出）会被整份当成 1 条记录。
//

import XCTest
@testable import Holo

final class StreamingCSVReaderLineBreakTests: XCTestCase {

    private var tempURLs: [URL] = []

    override func tearDown() {
        tempURLs.forEach { try? FileManager.default.removeItem(at: $0) }
        tempURLs.removeAll()
        super.tearDown()
    }

    private func records(of content: String) throws -> [String] {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("csv-linebreak-\(UUID().uuidString).csv")
        try Data(content.utf8).write(to: url)
        tempURLs.append(url)
        var result: [String] = []
        try StreamingCSVReader.enumerateLines(in: url) { result.append($0) }
        return result
    }

    func testLFSplitsIntoRecords() throws {
        XCTAssertEqual(try records(of: "a,b\n1,2\n3,4\n"), ["a,b", "1,2", "3,4"])
    }

    func testCRLFSplitsIntoRecords() throws {
        XCTAssertEqual(try records(of: "a,b\r\n1,2\r\n3,4\r\n"), ["a,b", "1,2", "3,4"])
    }

    func testCRLFWithoutTrailingNewline() throws {
        XCTAssertEqual(try records(of: "a,b\r\n1,2"), ["a,b", "1,2"])
    }

    func testClassicMacCRSplitsIntoRecords() throws {
        XCTAssertEqual(try records(of: "a,b\r1,2\r3,4\r"), ["a,b", "1,2", "3,4"])
    }

    func testMixedLineBreaks() throws {
        XCTAssertEqual(try records(of: "a,b\r\n1,2\n3,4\r5,6\n"), ["a,b", "1,2", "3,4", "5,6"])
    }

    func testQuotedFieldKeepsEmbeddedCRLF() throws {
        let result = try records(of: "a,b\r\n\"line1\r\nline2\",2\r\n")
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[1], "\"line1\r\nline2\",2")
    }

    func testCRLFSplitAcrossChunkBoundary() throws {
        // 首块恰好 64KB：第一条记录占 65535 字节，"\r" 落在块尾，"\n" 落在下一块开头
        let first = String(repeating: "a", count: 64 * 1024 - 1)
        XCTAssertEqual(try records(of: first + "\r\nx,y\r\n"), [first, "x,y"])
    }

    // MARK: - 导出转义 → 读回往返

    func testExportEscapedNoteWithBareCRSurvivesRoundTrip() throws {
        for note in ["a\rb", "a\r\nb", "a\nb", "a,b", "say \"hi\"", "plain"] {
            let line = "2026/12/01,支出,\(DataExportService.escapeCSVField(note))"
            let result = try records(of: "日期,类型,备注\r\n" + line + "\r\n")
            XCTAssertEqual(result.count, 2, "备注 \(note.debugDescription) 导出后应仍是 1 条数据记录")
            XCTAssertEqual(result[1], line)
        }
    }
}
