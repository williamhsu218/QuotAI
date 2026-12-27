import Foundation

/// Plots the low-water mark per slot. The inspection cursor reads the original
/// observations, which can change several times inside one slot.
struct QuotaHistoryChart: Equatable, Sendable {
    struct Slot: Equatable, Sendable, Identifiable {
        let start: Date
        let end: Date
        let percent: Int
        /// Changes after a gap, so a line is not drawn across missing data.
        let segment: Int
        var id: Date { start }
    }

    private struct Reading: Equatable, Sendable {
        let start: Date
        let end: Date
        let percent: Int
    }

    let slots: [QuotaKind: [Slot]]
    let exhaustions: [QuotaKind: Int]
    private let readings: [QuotaKind: [Reading]]
    private let outlines: [QuotaKind: [Slot]]
    private let range: ClosedRange<Date>

    /// 'points' belong to one group. Those before the range set its first value.
    init(points: [QuotaHistoryPoint], range: ClosedRange<Date>, slotCount: Int = 336) {
        var slots: [QuotaKind: [Slot]] = [:]
        var exhaustions: [QuotaKind: Int] = [:]
        var readings: [QuotaKind: [Reading]] = [:]
        for (kind, values) in Dictionary(grouping: points, by: \.window) {
            let ordered = values.filter { point in
                point.timestamp <= range.upperBound && (point.resetsAt.map { $0 > point.timestamp } ?? true)
            }.sorted { $0.timestamp < $1.timestamp }
            var samples: [Reading] = []
            var count = 0
            var previous: QuotaHistoryPoint?
            for (index, point) in ordered.enumerated() {
                let stillEmpty =
                    previous?.remainingPercent == 0 && (previous?.resetsAt ?? .distantFuture) > point.timestamp
                if point.timestamp >= range.lowerBound, point.remainingPercent == 0, !stillEmpty { count += 1 }
                previous = point

                let next = index + 1 < ordered.count ? ordered[index + 1].timestamp : Date.distantFuture
                let end = min(next, point.resetsAt ?? next)
                let start = max(range.lowerBound, point.timestamp)
                guard end > start else { continue }
                samples.append(Reading(start: start, end: end, percent: point.remainingPercent))
            }
            readings[kind] = samples
            exhaustions[kind] = count
            slots[kind] = Self.slots(samples, range: range, count: max(1, slotCount))
        }
        self.range = range
        self.slots = slots
        self.readings = readings
        self.exhaustions = exhaustions
        outlines = slots.mapValues(Self.corners)
    }

    func outline(_ kind: QuotaKind) -> [Slot] { outlines[kind] ?? [] }

    /// Read the most recent observation, never a future low or a value past reset.
    func percent(_ kind: QuotaKind, at date: Date) -> Int? {
        guard range.contains(date), let values = readings[kind] else { return nil }
        var lower = 0
        var upper = values.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if values[mid].start <= date { lower = mid + 1 } else { upper = mid }
        }
        guard lower > 0, date < values[lower - 1].end else { return nil }
        return values[lower - 1].percent
    }

    private static func slots(_ readings: [Reading], range: ClosedRange<Date>, count: Int) -> [Slot] {
        let length = range.upperBound.timeIntervalSince(range.lowerBound) / Double(count)
        guard length > 0 else { return [] }
        var result: [Slot] = []
        var previousIndex = -1
        var segment = 0
        for value in readings {
            let end = min(value.end, range.upperBound)
            let first = min(count - 1, Int(value.start.timeIntervalSince(range.lowerBound) / length))
            let last = min(count - 1, Int(ceil(end.timeIntervalSince(range.lowerBound) / length)) - 1)
            for index in first...max(first, last) {
                let start = max(value.start, range.lowerBound.addingTimeInterval(Double(index) * length))
                let stop = min(end, range.lowerBound.addingTimeInterval(Double(index + 1) * length))
                // Clip both edges to the actual readings. A gap within a slot
                // must stay visible even when the samples on both sides fit it.
                if let previous = result.last, previous.end < start {
                    segment += max(1, index - previousIndex - 1)
                } else if previousIndex == index, let previous = result.popLast() {
                    result.append(
                        Slot(
                            start: previous.start, end: stop,
                            percent: min(previous.percent, value.percent), segment: segment))
                    continue
                }
                result.append(Slot(start: start, end: stop, percent: value.percent, segment: segment))
                previousIndex = index
            }
        }
        return result
    }

    /// Compute step corners once, not on every mouse movement.
    private static func corners(_ slots: [Slot]) -> [Slot] {
        var result: [Slot] = []
        for (index, slot) in slots.enumerated() {
            let previous = index > 0 ? slots[index - 1] : nil
            if previous?.segment != slot.segment || previous?.percent != slot.percent { result.append(slot) }
            if index + 1 == slots.count || slots[index + 1].segment != slot.segment,
                result.last?.start != slot.end
            {
                result.append(Slot(start: slot.end, end: slot.end, percent: slot.percent, segment: slot.segment))
            }
        }
        return result
    }
}
