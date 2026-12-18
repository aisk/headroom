import Foundation

/// A user-presentable failure while reading usage from a CLI.
public struct UsageProviderError: Error, LocalizedError, Equatable, Sendable {
    public var message: String
    public var kind: UsageErrorKind

    public init(_ message: String, kind: UsageErrorKind = .general) {
        self.message = message
        self.kind = kind
    }

    public var errorDescription: String? { message }
}
