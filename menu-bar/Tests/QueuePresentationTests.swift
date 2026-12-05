// Regression guard for queued Codex messages and retained delivery failures.
import Foundation

@main enum QueueCheck {
    @MainActor static func main() {
        let current = #"{"service":{"running":true},"bindings":[{"enabled":true,"pendingInbox":0,"staged":0}],"unboundAliasDirs":[{"pending":2}],"deadLetterCount":4}"#
        let historical = #"{"service":{"running":true},"bindings":[],"unboundAliasDirs":[],"deadLetterCount":4}"#
        let now = Date()
        let queued = CodexSummary.parse(Data(current.utf8))!
        let queuedRows = MenuPresenter.codexRows(.init(value: queued, valueAt: now), now: now)
        precondition(queuedRows.first?.title == "2 waiting")
        precondition(queuedRows.contains { $0.title == "Delivery needs attention" })
        let earlier = CodexSummary.parse(Data(historical.utf8))!
        let earlierRows = MenuPresenter.codexRows(.init(value: earlier, valueAt: now), now: now)
        precondition(earlierRows.first?.title == "Inbox empty")
        precondition(!earlierRows.contains { $0.title == "Delivery needs attention" })
        precondition(earlierRows.contains { $0.title == "Earlier delivery failures" })
        print("Queue presentation passed")
    }
}
