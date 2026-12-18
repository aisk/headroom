import Foundation

/// Why a CLI process could not be run to its end. Callers turn these into the messages they show.
public enum CliError: Error, Equatable, Sendable {
    /// The process could not be started; `reason` is the platform's own text.
    case startFailed(fileName: String, reason: String)
    /// The process outlived its timeout and was killed, with what it started.
    case timedOut(seconds: TimeInterval)
    /// Writing to the process's standard input failed, or it was already closed.
    case writeFailed(reason: String)
}
