import Foundation

/// A one-line summary of a day of MetricKit metrics (launch, hangs, scroll hitches, memory), read from the
/// payload's JSON so it can be tested without MetricKit. MetricKit's JSON layout isn't formally documented, so
/// every key is read defensively and missing parts are left out.
enum PerformanceReport {
    static func summary(json: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        let launch = root["applicationLaunchMetrics"] as? [String: Any]
        let responsiveness = root["applicationResponsivenessMetrics"] as? [String: Any]
        let animation = root["animationMetrics"] as? [String: Any]
        let memory = root["memoryMetrics"] as? [String: Any]
        let parts = [
            averageMilliseconds(launch?["histogrammedTimeToFirstDrawKey"]).map { "launch ~\(Int($0)) ms" },
            averageMilliseconds(responsiveness?["histogrammedAppHangTime"]).map { "hangs ~\(Int($0)) ms" },
            (animation?["scrollHitchTimeRatio"] as? String).map { "scroll hitches \($0)" },
            (memory?["peakMemoryUsage"] as? String).map { "peak memory \($0)" }
        ].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        let version = ((root["metaData"] as? [String: Any])?["appBuildVersion"] as? String).map { "build \($0)" }
        return ([version].compactMap { $0 } + parts).joined(separator: " · ")
    }

    /// The count-weighted average of a MetricKit histogram's bucket starts.
    static func averageMilliseconds(_ histogram: Any?) -> Double? {
        guard let buckets = (histogram as? [String: Any])?["histogramValue"] as? [String: [String: Any]] else {
            return nil
        }
        var total = 0.0
        var count = 0.0
        for bucket in buckets.values {
            guard let start = (bucket["bucketStart"] as? String).flatMap(milliseconds),
                  let bucketCount = bucket["bucketCount"] as? Double ?? (bucket["bucketCount"] as? Int).map(Double.init)
            else { continue }
            total += start * bucketCount
            count += bucketCount
        }
        return count > 0 ? total / count : nil
    }

    /// Reads MetricKit measurements written as "1200 ms" or "1.2 sec".
    static func milliseconds(_ text: String) -> Double? {
        let parts = text.split(separator: " ")
        guard parts.count == 2, let value = Double(parts[0]) else { return nil }
        switch parts[1] {
        case "ms": return value
        case "sec", "s": return value * 1_000
        default: return nil
        }
    }
}
