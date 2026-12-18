import Foundation

/// Arguments of a built-in call.
struct ScriptCall {
    let element: ScriptElement
    let args: [Value]
    let interpreter: ScriptInterpreter

    var attributes: [String: String] { element.attributes }

    func flag(_ name: String) throws -> Bool {
        switch attributes[name] {
        case nil: return false
        case "true": return true
        case "false": return false
        case let other?: throw ScriptError.script("\(name) must be true or false, not \(other)")
        }
    }

    func number(attribute name: String) throws -> Double? {
        guard let text = attributes[name] else { return nil }
        guard let value = ScriptNumber.parse(text) else {
            throw ScriptError.script("\(name) must be a number, not \(text)")
        }
        return value
    }

    func string(_ index: Int) throws -> String {
        guard case .string(let value) = args[index] else { throw typeError(index, "string") }
        return value
    }

    func optionalString(_ index: Int) throws -> String? {
        if case .null = args[index] { return nil }
        return try string(index)
    }

    func number(_ index: Int) throws -> Double {
        guard case .number(let value) = args[index] else { throw typeError(index, "number") }
        return value
    }

    func integer(_ index: Int) throws -> Int {
        let value = try number(index)
        guard value.rounded(.towardZero) == value, abs(value) < 1e15 else { throw typeError(index, "integer") }
        return Int(value)
    }

    func list(_ index: Int) throws -> [Value] {
        guard case .list(let value) = args[index] else { throw typeError(index, "list") }
        return value
    }

    func map(_ index: Int) throws -> ScriptMap {
        guard case .map(let value) = args[index] else { throw typeError(index, "map") }
        return value
    }

    func function(_ index: Int) throws -> ScriptFunction {
        guard case .fn(let value) = args[index] else { throw typeError(index, "fn") }
        return value
    }

    func typeError(_ index: Int, _ expected: String) -> ScriptError {
        ScriptError.script("<\(element.name)> argument \(index + 1) must be a \(expected), not \(args[index].typeName)")
    }

    func call(_ function: ScriptFunction, _ arguments: [Value]) async throws -> Value {
        try await interpreter.apply(function, arguments, at: element)
    }
}

typealias ScriptImplementation = (ScriptCall) async throws -> Value

/// A built-in or host function (SPEC §6.1).
struct ScriptBuiltin {
    let name: String
    let minArgs: Int
    /// `nil` means any number.
    let maxArgs: Int?
    let attributes: Set<String>
    /// Effectful functions are unavailable while modules load; each call may supply their implementation.
    let effectful: Bool
    let run: ScriptImplementation?
}
