import Foundation
import XCTest
@testable import FeedHouse

final class PerformanceReportTests: XCTestCase {
    /// The shape of `MXMetricPayload.jsonRepresentation()`, trimmed to the parts the summary reads.
    private let payload = Data("""
    {
      "metaData": {"appBuildVersion": "42"},
      "applicationLaunchMetrics": {"histogrammedTimeToFirstDrawKey": {"histogramNumBuckets": 2, "histogramValue": {
        "0": {"bucketCount": 3, "bucketStart": "400 ms", "bucketEnd": "410 ms"},
        "1": {"bucketCount": 1, "bucketStart": "1.2 sec", "bucketEnd": "1.21 sec"}}}},
      "applicationResponsivenessMetrics": {"histogrammedAppHangTime": {"histogramNumBuckets": 1, "histogramValue": {
        "0": {"bucketCount": 2, "bucketStart": "300 ms", "bucketEnd": "310 ms"}}}},
      "animationMetrics": {"scrollHitchTimeRatio": "2.5 ms per s"},
      "memoryMetrics": {"peakMemoryUsage": "180000 kB"}
    }
    """.utf8)

    func testSummarizesLaunchHangsHitchesAndMemory() {
        XCTAssertEqual(
            PerformanceReport.summary(json: payload),
            "build 42 · launch ~600 ms · hangs ~300 ms · scroll hitches 2.5 ms per s · peak memory 180000 kB"
        )
    }

    func testPayloadWithoutKnownMetricsHasNoSummary() {
        XCTAssertNil(PerformanceReport.summary(json: Data(#"{"metaData": {"appBuildVersion": "42"}}"#.utf8)))
        XCTAssertNil(PerformanceReport.summary(json: Data("not json".utf8)))
    }

    func testHangDiagnosticBecomesAHangReport() throws {
        let json = Data("""
        {"diagnosticMetaData": {"hangDuration": "3.1 sec", "appVersion": "1.0", "appBuildVersion": "42"},
         "callStackTree": {"callStacks": [{"threadAttributed": true, "callStackRootFrames": [
           {"binaryName": "FeedHouse", "offsetIntoBinaryTextSegment": 4096}]}]}}
        """.utf8)
        let report = try XCTUnwrap(CrashReport.metricKitHang(json: json, date: Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(report.source, .hang)
        XCTAssertEqual(report.title, "Hang 3.1 sec")
        XCTAssertEqual(report.subtitle, "FeedHouse + 0x1000")
        XCTAssertTrue(report.detail.contains("Main thread blocked for 3.1 sec"))
    }
}
