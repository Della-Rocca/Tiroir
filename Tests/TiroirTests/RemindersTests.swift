import Foundation
import Testing
@testable import Tiroir

struct RemindersTests {
    @Test func dueDateIsOptionalEvenWhenTimeWasPreviouslyEnabled() {
        let draft = ReminderDraft(text: "  Commander les tirages\n", hasDueTime: true)
        #expect(draft.title == "Commander les tirages")
        #expect(draft.dueDateComponents == nil)
    }

    @Test func dateOnlyKeepsTheDayWithoutAnAlarmTime() throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28,
                                                                   hour: 14, minute: 5)))
        let draft = ReminderDraft(hasDueDate: true, date: date)
        let due = try #require(draft.dueDateComponents)
        #expect(due.year == 2026)
        #expect(due.month == 12)
        #expect(due.day == 28)
        #expect(due.hour == nil)
        #expect(due.minute == nil)
    }

    @Test func timedDeadlineKeepsTheChosenMinute() throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28,
                                                                   hour: 14, minute: 5, second: 42)))
        let draft = ReminderDraft(hasDueDate: true, hasDueTime: true, date: date)
        let due = try #require(draft.dueDateComponents)
        #expect(due.hour == 14)
        #expect(due.minute == 5)
        #expect(due.second == 0)
    }
}
