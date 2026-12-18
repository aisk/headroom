import Foundation

/// One quota window, e.g. "5-hour" or "Weekly".
public struct UsageWindow: Equatable, Sendable {
    /// Optional group the window belongs to (e.g. a model family).
    public var group: String?
    /// Short window label.
    public var label: String
    /// Used share of the quota, 0...100.
    public var usedPercent: Double
    /// When the window resets, if known.
    public var resetsAt: Date?
    /// Raw reset text reported by the CLI, used when no timestamp could be parsed.
    public var resetDescription: String?

    public init(group: String?, label: String, usedPercent: Double, resetsAt: Date?, resetDescription: String? = nil) {
        self.group = group
        self.label = label
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.resetDescription = resetDescription
    }

    public var remainingPercent: Double { min(max(100 - usedPercent, 0), 100) }
}

public struct UsageSnapshot: Equatable, Sendable {
    public var windows: [UsageWindow]
    public var fetchedAt: Date
    public var account: String?
    public var plan: String?
    public var note: String?

    public init(windows: [UsageWindow], fetchedAt: Date, account: String? = nil, plan: String? = nil, note: String? = nil) {
        self.windows = windows
        self.fetchedAt = fetchedAt
        self.account = account
        self.plan = plan
        self.note = note
    }

    /// The window with the least remaining quota, used for compact summaries.
    public var mostConstrained: UsageWindow? {
        // Like MinBy, the first window wins on ties.
        windows.reduce(nil) { best, window in
            guard let best else { return window }
            return window.remainingPercent < best.remainingPercent ? window : best
        }
    }
}

public enum UsageErrorKind: Sendable {
    case general
    /// The CLI is signed out or its credentials expired; the user has to sign in again.
    case signInRequired
}
