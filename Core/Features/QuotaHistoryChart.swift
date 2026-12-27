import Foundation

/// One quota group over time, reduced to equal time slots, so a chart costs the
/// same for a day and for a month. Each slot holds the lowest value in it.
struct QuotaHistoryChart: Equatable, Sendable {
    struct Slot: Equatable, Sendable, Identifiable {
        let start: Date
        let end: Date
        let percent: Int
        /// Changes after a gap, so a line is not drawn across missing data.
        let segment: Int
        var id: Date { start }
    }

    let slots: [QuotaKind: [Slot]]
    /// How many separate times each window ran out.
    let exhaustions: [QuotaKind: Int]

    /// `points` belong to one group. Those before the range set its first value.
    init(points: [QuotaHistoryPoint], range: ClosedRange<Date>, slotCount: Int = 336) {
        var slots: [QuotaKind: [Slot]] = [:]
        var exhaustions: [QuotaKind: Int] = [:]
        for (kind, values) in Dictionary(grouping: points, by: \.window) {
            let ordered = values.sorted { $0.timestamp < $1.timestamp }
            slots[kind] = Self.slots(ordered, range: range, count: max(1, slotCount))
            exhaustions[kind] = Self.exhaustions(ordered, range: range)
        }
        self.slots = slots
        self.exhaustions = exhaustions
    }

    /// The corners of a step line: where the value changes, and where data ends.
    func outline(_ kind: QuotaKind) -> [Slot] {
        let slots = slots[kind] ?? []
        return slots.enumerated().flatMap { index, slot -> [Slot] in
            let previous = index > 0 ? slots[index - 1] : nil
            let isChange = previous?.segment != slot.segment || previous?.percent != slot.percent
            let isLast = index + 1 == slots.count || slots[index + 1].segment != slot.segment
            let end = Slot(start: slot.end, end: slot.end, percent: slot.percent, segment: slot.segment)
            return (isChange ? [slot] : []) + (isLast ? [end] : [])
        }
    }

    func percent(_ kind: QuotaKind, at date: Date) -> Int? {
        slots[kind]?.first { $0.start <= date && date < $0.end }?.percent
    }

    private static func slots(_ points: [QuotaHistoryPoint], range: ClosedRange<Date>, count: Int) -> [Slot] {
        let length = range.upperBound.timeIntervalSince(range.lowerBound) / Double(count)
        guard length > 0 else { return [] }
        var lowest = [Int?](repeating: nil, count: count)
        for (index, point) in points.enumerated() where point.timestamp <= range.upperBound {
            // A value holds until the next sample. After its reset nothing is known.
            let next = index + 1 < points.count ? points[index + 1].timestamp : range.upperBound
            let end = min(next, point.resetsAt ?? next, range.upperBound)
            guard max(end, point.timestamp) >= range.lowerBound else { continue }
            let first = max(0, Int(point.timestamp.timeIntervalSince(range.lowerBound) / length))
            let last = Int((end.timeIntervalSince(range.lowerBound) / length).rounded(.up)) - 1
            for slot in min(first, count - 1)...min(max(first, last), count - 1) {
                lowest[slot] = min(lowest[slot] ?? 100, point.remainingPercent)
            }
        }
        var segment = 0
        return lowest.enumerated().compactMap { index, percent in
            guard let percent else {
                segment += 1
                return nil
            }
            let start = range.lowerBound.addingTimeInterval(Double(index) * length)
            return Slot(start: start, end: start.addingTimeInterval(length), percent: percent, segment: segment)
        }
    }

    private static func exhaustions(_ points: [QuotaHistoryPoint], range: ClosedRange<Date>) -> Int {
        var previous: QuotaHistoryPoint?
        var count = 0
        for point in points where range.contains(point.timestamp) {
            let isSameWindow = previous.map { $0.resetsAt.map { $0 > point.timestamp } ?? true } ?? false
            if point.remainingPercent == 0, !(isSameWindow && previous?.remainingPercent == 0) { count += 1 }
            previous = point
        }
        return count
    }
}
