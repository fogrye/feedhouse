import Foundation

/// The byte ranges of a file held on disk: sorted, with overlapping and touching ranges merged.
struct ByteRanges: Codable, Equatable, Sendable {
    private(set) var ranges: [Range<Int64>] = []

    var byteCount: Int64 {
        ranges.reduce(into: Int64(0)) { $0 += $1.upperBound - $1.lowerBound }
    }

    mutating func insert(_ range: Range<Int64>) {
        guard !range.isEmpty else { return }
        var lower = range.lowerBound
        var upper = range.upperBound
        var merged: [Range<Int64>] = []
        merged.reserveCapacity(ranges.count + 1)
        var placed = false
        for existing in ranges {
            if existing.upperBound < lower {
                merged.append(existing)
            } else if existing.lowerBound > upper {
                if !placed {
                    merged.append(lower..<upper)
                    placed = true
                }
                merged.append(existing)
            } else {
                lower = min(lower, existing.lowerBound)
                upper = max(upper, existing.upperBound)
            }
        }
        if !placed { merged.append(lower..<upper) }
        ranges = merged
    }

    /// The number of bytes held without a gap from `offset` on.
    func contiguousLength(from offset: Int64) -> Int64 {
        guard let range = ranges.first(where: { $0.contains(offset) }) else { return 0 }
        return range.upperBound - offset
    }

    func contains(_ range: Range<Int64>) -> Bool {
        range.isEmpty || contiguousLength(from: range.lowerBound) >= range.upperBound - range.lowerBound
    }

    /// The first run of missing bytes in `bounds` that starts at or after `offset`.
    func firstGap(in bounds: Range<Int64>, from offset: Int64) -> Range<Int64>? {
        var cursor = max(offset, bounds.lowerBound)
        for range in ranges where range.upperBound > cursor {
            guard cursor < bounds.upperBound else { return nil }
            if range.lowerBound > cursor {
                return cursor..<min(range.lowerBound, bounds.upperBound)
            }
            cursor = range.upperBound
        }
        return cursor < bounds.upperBound ? cursor..<bounds.upperBound : nil
    }

    /// Drops whatever lies at or past `length`, for a file found shorter than its record.
    mutating func truncate(to length: Int64) {
        ranges = ranges.compactMap { range in
            range.lowerBound < length ? range.lowerBound..<min(range.upperBound, length) : nil
        }
    }
}
