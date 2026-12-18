import Foundation

/// The context of one call from the host (SPEC §6.3): clock, local time zone, log and the implementations of
/// effectful host functions. Cancellation is the calling task's.
final class ScriptContext {
    let now: () -> Date
    let timeZone: TimeZone
    let log: ((String) -> Void)?
    let functions: [String: ScriptImplementation]

    init(
        functions: [String: ScriptImplementation] = [:], now: @escaping () -> Date = Date.init,
        timeZone: TimeZone = .current, log: ((String) -> Void)? = nil
    ) {
        self.functions = functions
        self.now = now
        self.timeZone = timeZone
        self.log = log
    }
}
