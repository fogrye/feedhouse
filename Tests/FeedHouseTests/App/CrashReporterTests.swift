import Foundation
import XCTest
@testable import FeedHouse

final class CrashReporterTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    private func crashJSON(threadAttributed: Bool = true) throws -> Data {
        let frames: [String: Any] = [
            "binaryName": "FeedHouse", "offsetIntoBinaryTextSegment": 0x1a2b, "binaryUUID": "ABC",
            "subFrames": [[
                "binaryName": "libswiftCore.dylib", "offsetIntoBinaryTextSegment": 0x40,
                "subFrames": [["binaryName": "dyld", "offsetIntoBinaryTextSegment": 16]],
            ]],
        ]
        return try JSONSerialization.data(withJSONObject: [
            "diagnosticMetaData": [
                "appVersion": "1.0", "appBuildVersion": "7", "osVersion": "iPhone OS 26.0 (23A1)",
                "exceptionType": 6, "signal": 5, "terminationReason": "Namespace SIGNAL, Code 5",
            ],
            "callStackTree": ["callStacks": [
                ["threadAttributed": false, "callStackRootFrames": [["binaryName": "Other", "offsetIntoBinaryTextSegment": 1]]],
                ["threadAttributed": threadAttributed, "callStackRootFrames": [frames]],
            ]],
        ])
    }

    func testMetricKitReportSummarizesCrashedThread() throws {
        let report = try XCTUnwrap(CrashReport.metricKit(json: crashJSON(), date: date))
        XCTAssertEqual(report.source, .metricKit)
        XCTAssertEqual(report.title, "EXC_BREAKPOINT / SIGTRAP")
        XCTAssertEqual(report.subtitle, "Namespace SIGNAL, Code 5")
        XCTAssertTrue(report.detail.contains("FeedHouse 1.0 (7) · iPhone OS 26.0 (23A1)"))
        XCTAssertTrue(report.detail.contains("0\tFeedHouse + 0x1a2b\n1\tlibswiftCore.dylib + 0x40\n2\tdyld + 0x10"))
        XCTAssertTrue(report.detail.contains("--- MetricKit payload ---"))
    }

    func testFramesFallBackToFirstThreadAndInvalidJSONIsRejected() throws {
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: crashJSON(threadAttributed: false)) as? [String: Any])
        XCTAssertEqual(CrashReport.crashedThreadFrames(root["callStackTree"] as? [String: Any]), ["Other + 0x1"])
        XCTAssertNil(CrashReport.metricKit(json: Data("nope".utf8), date: date))
    }

    func testStoreDeduplicatesRedeliveredPayloadsAndSortsNewestFirst() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrashReporterTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CrashReportStore(directory: directory)
        let crash = try XCTUnwrap(CrashReport.metricKit(json: crashJSON(), date: date))
        let exception = CrashReport.uncaughtException(
            name: "NSRangeException", reason: "index 3 beyond bounds", symbols: ["0 CoreFoundation"],
            date: date.addingTimeInterval(60)
        )

        XCTAssertTrue(store.save(crash))
        XCTAssertFalse(store.save(try XCTUnwrap(CrashReport.metricKit(json: crashJSON(), date: date))))
        XCTAssertTrue(store.save(exception))
        XCTAssertEqual(store.load(), [exception, crash])

        store.delete(exception)
        XCTAssertEqual(store.load(), [crash])
        store.deleteAll()
        XCTAssertEqual(store.load(), [])
    }
}
