import Foundation
import Testing

@testable import QuotAICore

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func point(
    _ minutes: Double, _ percent: Int, window: QuotaKind = .fiveHour, resets: Double? = nil
) -> QuotaHistoryPoint {
    QuotaHistoryPoint(
        provider: .codex, providerName: "Codex", groupID: "codex", groupName: "", window: window,
        timestamp: start.addingTimeInterval(minutes * 60), remainingPercent: percent,
        resetsAt: resets.map { start.addingTimeInterval($0 * 60) })
}

private func chart(_ points: [QuotaHistoryPoint]) -> QuotaHistoryChart {
    // Ten slots of ten minutes.
    QuotaHistoryChart(points: points, range: start...start.addingTimeInterval(6_000), slotCount: 10)
}

@Test("A value holds until the next sample and each slot keeps its lowest value")
func historySlots() {
    let slots = chart([point(0, 90), point(25, 40), point(28, 60), point(60, 55)]).slots[.fiveHour]
    #expect(slots?.map(\.percent) == [90, 90, 40, 60, 60, 60, 55, 55, 55, 55])
    #expect(slots?.map(\.segment) == Array(repeating: 0, count: 10))
}

@Test("Nothing is drawn between a reset and the next sample")
func historyGapAfterReset() {
    let value = chart([point(-30, 70, resets: 20), point(60, 100)])
    #expect(value.slots[.fiveHour]?.map(\.percent) == [70, 70, 100, 100, 100, 100])
    #expect(value.slots[.fiveHour]?.map(\.segment) == [0, 0, 4, 4, 4, 4])
    #expect(value.outline(.fiveHour).map(\.percent) == [70, 70, 100, 100])
    #expect(value.outline(.fiveHour).map { $0.start.timeIntervalSince(start) } == [0, 1_200, 3_600, 6_000])
    #expect(value.outline(.sevenDay).isEmpty)
    #expect(value.percent(.fiveHour, at: start.addingTimeInterval(60)) == 70)
    #expect(value.percent(.fiveHour, at: start.addingTimeInterval(45 * 60)) == nil)
    #expect(value.percent(.sevenDay, at: start) == nil)
}

@Test("Samples outside the range, at its edges or in excess of the slots are handled")
func historySlotEdges() {
    #expect(chart([point(-30, 70, resets: -10)]).slots[.fiveHour] == [])
    #expect(chart([point(120, 70)]).slots[.fiveHour] == [])
    #expect(chart([point(100, 70)]).slots[.fiveHour]?.map(\.percent) == [70])
    #expect(chart([]).slots.isEmpty)
    let dense = (0..<6_000).map { point(Double($0) / 60, $0 % 101) }
    #expect(chart(dense).slots[.fiveHour]?.map(\.percent) == Array(repeating: 0, count: 10))
}

@Test("Each window that runs out is counted once")
func historyExhaustions() {
    let points = [
        point(0, 0, resets: 30), point(10, 0, resets: 30), point(35, 0, resets: 60), point(40, 20, resets: 60),
        point(45, 0, resets: 60), point(50, 5, window: .sevenDay)
    ]
    let value = chart(points)
    #expect(value.exhaustions == [.fiveHour: 3, .sevenDay: 0])
}

@Test("Hover uses only observations at that time, even across a gap inside a single slot")
func historyHoverTime() {
    let value = chart([point(2, 90, resets: 5), point(8, 30), point(9, 70), point(100, 80)])
    func at(_ minute: Double) -> Int? { value.percent(.fiveHour, at: start.addingTimeInterval(minute * 60)) }
    #expect(at(1) == nil)
    #expect(at(2) == 90)
    #expect(at(5) == nil)
    #expect(at(7) == nil)
    #expect(at(8) == 30)
    #expect(at(9) == 70)
    #expect(at(100) == 80)
    #expect(at(101) == nil)
    let outline = value.outline(.fiveHour)
    #expect(outline.first?.start == start.addingTimeInterval(120))
    #expect(outline.dropFirst().first?.start == start.addingTimeInterval(300))
}

@Test("An earlier exhaustion does not become a new event at the range boundary")
func historyBoundary() {
    #expect(chart([point(-10, 0, resets: 0)]).slots[.fiveHour] == [])
    #expect(chart([point(10, 0, resets: 5)]).slots[.fiveHour] == [])
    let value = chart([point(-10, 0, resets: 20), point(1, 0, resets: 20), point(21, 0, resets: 40)])
    #expect(value.exhaustions[.fiveHour] == 1)
}
