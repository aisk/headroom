import Foundation

/// A scope: either a table (built-ins, prelude) or a single `let` binding on top of a parent.
final class ScriptEnv {
    let parent: ScriptEnv?
    private var table: [String: Value]

    init(parent: ScriptEnv?, table: [String: Value] = [:]) {
        self.parent = parent
        self.table = table
    }

    init(parent: ScriptEnv, name: String, value: Value) {
        self.parent = parent
        table = [name: value]
    }

    func lookup(_ name: String) -> Value? {
        var env: ScriptEnv? = self
        while let current = env {
            if let value = current.table[name] { return value }
            env = current.parent
        }
        return nil
    }

    /// Used only to tie the knot of a self-recursive function and to fill tables while loading.
    func set(_ name: String, _ value: Value) {
        table[name] = value
    }

    var names: Set<String> { Set(table.keys) }
}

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

/// The limits of SPEC §7.
enum ScriptLimits {
    static let maxDepth = 256
    static let maxSteps = 1_000_000
    static let maxItems = 1_000_000
    static let maxScalars = 8_388_608

    /// Checks a list's length before it is built.
    static func checkItems(_ count: Int) throws {
        if count > maxItems { throw ScriptError.script("a list has more than \(maxItems) items") }
    }

    /// Checks a string's length before it is built.
    static func checkScalars(_ count: Int) throws {
        if count > maxScalars { throw ScriptError.script("a string has more than \(maxScalars) characters") }
    }

    /// Joins strings after checking the length of the result.
    static func joined(_ parts: [String], separator: String = "") throws -> String {
        let separators = separator.unicodeScalars.count * Swift.max(parts.count - 1, 0)
        try checkScalars(parts.reduce(separators) { $0 + $1.unicodeScalars.count })
        return parts.joined(separator: separator)
    }

    /// Rejects function results over the collection and string limits.
    static func check(_ value: Value) throws -> Value {
        switch value {
        case .list(let items) where items.count > maxItems:
            throw ScriptError.script("a list has more than \(maxItems) items")
        case .map(let map) where map.count > maxItems:
            throw ScriptError.script("a map has more than \(maxItems) items")
        case .string(let text) where text.utf8.count > maxScalars && text.unicodeScalars.count > maxScalars:
            throw ScriptError.script("a string has more than \(maxScalars) characters")
        default:
            return value
        }
    }
}

/// Evaluates script syntax trees (SPEC §3–4). One interpreter runs one evaluation (a module load or a fetch).
final class ScriptInterpreter {
    static let maxDepth = ScriptLimits.maxDepth

    /// The call's context; `nil` while a module loads.
    let context: ScriptContext?
    private var depth = 0
    private var steps = 0
    /// Inside `<finally>`, cancellation is not checked so cleanup can finish.
    private var finallyDepth = 0

    init(context: ScriptContext?) {
        self.context = context
    }

    func evalBlock(_ nodes: [ScriptNode], _ env: ScriptEnv) async throws -> Value {
        var env = env
        var result = Value.null
        for node in nodes {
            if case .element(let element) = node, element.name == "let" {
                env = try await bind(element, env)
                result = .null
            } else {
                result = try await eval(node, env)
            }
        }
        return result
    }

    private func bind(_ element: ScriptElement, _ env: ScriptEnv) async throws -> ScriptEnv {
        guard let name = element.attributes["name"] else { throw element.error("<let> needs a name") }
        // A single <fn> can see its own name, so it can call itself.
        if element.children.count == 1, case .element(let only) = element.children[0], only.name == "fn" {
            let scope = ScriptEnv(parent: env, name: name, value: .null)
            let function = try makeClosure(only, scope, name: name)
            scope.set(name, function)
            return scope
        }
        let value = try await located(element) { try await evalBlock(element.children, env) }
        return ScriptEnv(parent: env, name: name, value: value)
    }

    func eval(_ node: ScriptNode, _ env: ScriptEnv) async throws -> Value {
        switch node {
        case .text(let text):
            return .string(text)
        case .element(let element):
            return try await located(element) { try await evalElement(element, env) }
        }
    }

    /// Adds the element's location to script errors raised below it that have none yet.
    private func located(_ element: ScriptElement, _ body: () async throws -> Value) async throws -> Value {
        do {
            return try await body()
        } catch var error as ScriptError where error.kind == "script" && !error.located {
            error.message = "\(element.location): \(error.message)"
            error.located = true
            throw error
        }
    }

    private func checkLimits() throws {
        steps += 1
        if steps > ScriptLimits.maxSteps {
            throw ScriptError.script("the evaluation took more than \(ScriptLimits.maxSteps) steps")
        }
        if finallyDepth == 0 {
            try Task.checkCancellation()
        }
    }

    private func expressions(_ element: ScriptElement) -> [ScriptNode] {
        element.children
    }

    private func evalElement(_ element: ScriptElement, _ env: ScriptEnv) async throws -> Value {
        try checkLimits()
        let children = element.children

        switch element.name {
        case "s":
            return .string(element.rawText)
        case "num":
            guard let value = ScriptNumber.parse(element.rawText) else {
                throw ScriptError.script("not a number: \(element.rawText)")
            }
            return .number(value)
        case "true":
            return .bool(true)
        case "false":
            return .bool(false)
        case "null":
            return .null
        case "list":
            var items = [Value]()
            for child in children {
                items.append(try await eval(child, env))
            }
            return .list(items)
        case "map":
            var map = ScriptMap()
            for case .element(let entry) in children {
                if map[entry.name] != nil {
                    throw entry.error("duplicate key \(entry.name)")
                }
                map[entry.name] = try await located(entry) { try await evalBlock(entry.children, env) }
            }
            return .map(map)
        case "get":
            return try get(element, env)
        case "let":
            throw ScriptError.script("<let> is only allowed in a block")
        case "do":
            return try await evalBlock(children, env)
        case "fn":
            return try makeClosure(element, env, name: "fn")
        case "call":
            guard let first = children.first else { throw ScriptError.script("<call> needs a function") }
            guard case .fn(let function) = try await eval(first, env) else {
                throw ScriptError.script("<call> needs a function as its first child")
            }
            var args = [Value]()
            for child in children.dropFirst() {
                args.append(try await eval(child, env))
            }
            return try await apply(function, args, at: element)
        case "if":
            guard children.count == 2 || children.count == 3 else {
                throw ScriptError.script("<if> needs two or three children")
            }
            if try await eval(children[0], env).isTruthy {
                return try await eval(children[1], env)
            }
            return children.count == 3 ? try await eval(children[2], env) : .null
        case "when":
            guard let test = children.first else { throw ScriptError.script("<when> needs a test") }
            return try await eval(test, env).isTruthy ? try await evalBlock(Array(children.dropFirst()), env) : .null
        case "cond":
            for case .element(let branch) in children {
                if branch.name == "else" {
                    return try await located(branch) { try await evalBlock(branch.children, env) }
                }
                guard let test = branch.children.first else { throw branch.error("<case> needs a test") }
                if try await eval(test, env).isTruthy {
                    return try await located(branch) { try await evalBlock(Array(branch.children.dropFirst()), env) }
                }
            }
            return .null
        case "and":
            var result = Value.bool(true)
            for child in children {
                result = try await eval(child, env)
                if !result.isTruthy { return result }
            }
            return result
        case "or":
            var result = Value.null
            for child in children {
                result = try await eval(child, env)
                if result.isTruthy { return result }
            }
            return result
        case "for":
            return try await evalFor(element, env)
        case "fail":
            var message = ""
            for child in children {
                message += try await eval(child, env).textForm()
            }
            throw ScriptError(kind: element.attributes["kind"] ?? "general", message: message)
        case "raise":
            guard children.count == 1, case .map(let error) = try await eval(children[0], env),
                  case .string(let kind)? = error["kind"], case .string(let message)? = error["message"]
            else {
                throw ScriptError.script("<raise> needs a map with string kind and message")
            }
            if kind == "script" { throw ScriptError.script("a script cannot raise kind script") }
            throw ScriptError(kind: kind, message: message)
        case "try":
            return try await evalTry(element, env)
        default:
            return try await evalCall(element, env)
        }
    }

    private func get(_ element: ScriptElement, _ env: ScriptEnv) throws -> Value {
        guard let name = element.attributes["name"] else { throw ScriptError.script("<get> needs a name") }
        guard var value = env.lookup(name) else { throw ScriptError.script("unbound variable \(name)") }
        guard let path = element.attributes["path"] else { return value }
        for step in path.split(separator: ".", omittingEmptySubsequences: false) {
            value = Self.step(value, String(step))
        }
        return value
    }

    /// One path step (SPEC §4 `<get>`): anything that does not resolve is null.
    static func step(_ value: Value, _ key: String) -> Value {
        switch value {
        case .map(let map):
            return map[key] ?? .null
        case .list(let items):
            guard !key.isEmpty, key.allSatisfy({ $0.isASCII && $0.isNumber }), let index = Int(key), index < items.count else {
                return .null
            }
            return items[index]
        default:
            return .null
        }
    }

    private func makeClosure(_ element: ScriptElement, _ env: ScriptEnv, name: String) throws -> Value {
        let params = (element.attributes["params"] ?? "").split(separator: " ").map(String.init)
        if Set(params).count != params.count {
            throw element.error("duplicate parameter names")
        }
        return .fn(ScriptFunction(name: name, body: .closure(params: params, body: element.children, env: env)))
    }

    private func evalFor(_ element: ScriptElement, _ env: ScriptEnv) async throws -> Value {
        guard let name = element.attributes["name"] else { throw ScriptError.script("<for> needs a name") }
        guard let first = element.children.first else { throw ScriptError.script("<for> needs a list") }
        guard case .list(let items) = try await eval(first, env) else {
            throw ScriptError.script("<for> needs a list as its first child")
        }
        let body = Array(element.children.dropFirst())
        var results = [Value]()
        for (index, item) in items.enumerated() {
            var scope = ScriptEnv(parent: env, name: name, value: item)
            if let indexName = element.attributes["index"] {
                scope = ScriptEnv(parent: scope, name: indexName, value: .number(Double(index)))
            }
            let result = try await evalBlock(body, scope)
            if case .null = result { continue }
            results.append(result)
        }
        return .list(results)
    }

    private func evalTry(_ element: ScriptElement, _ env: ScriptEnv) async throws -> Value {
        var body = [ScriptNode]()
        var catchElement: ScriptElement?
        var finallyElement: ScriptElement?
        for child in element.children {
            if case .element(let part) = child, part.name == "catch" || part.name == "finally" {
                if part.name == "catch" {
                    guard catchElement == nil, finallyElement == nil else { throw part.error("misplaced <catch>") }
                    catchElement = part
                } else {
                    guard finallyElement == nil else { throw part.error("misplaced <finally>") }
                    finallyElement = part
                }
            } else {
                guard catchElement == nil, finallyElement == nil else {
                    throw element.error("<catch> and <finally> must come last")
                }
                body.append(child)
            }
        }
        guard catchElement != nil || finallyElement != nil else {
            throw ScriptError.script("<try> needs <catch> or <finally>")
        }

        var result = Value.null
        var pending: Error?
        do {
            result = try await evalBlock(body, env)
        } catch let error as ScriptError where error.kind != "script" && catches(catchElement, error.kind) {
            let catchElement = catchElement!
            let errorValue = Value.map(ScriptMap([("kind", .string(error.kind)), ("message", .string(error.message))]))
            let scope = catchElement.attributes["name"].map { ScriptEnv(parent: env, name: $0, value: errorValue) } ?? env
            do {
                result = try await located(catchElement) { try await evalBlock(catchElement.children, scope) }
            } catch {
                pending = error
            }
        } catch {
            pending = error
        }

        if let finallyElement {
            finallyDepth += 1
            defer { finallyDepth -= 1 }
            _ = try await located(finallyElement) { try await evalBlock(finallyElement.children, env) }
        }
        if let pending { throw pending }
        return result
    }

    private func catches(_ catchElement: ScriptElement?, _ kind: String) -> Bool {
        guard let catchElement else { return false }
        guard let kinds = catchElement.attributes["kinds"] else { return true }
        return kinds.split(separator: " ").contains { $0 == kind }
    }

    private func evalCall(_ element: ScriptElement, _ env: ScriptEnv) async throws -> Value {
        guard let bound = env.lookup(element.name) else {
            throw ScriptError.script("unknown element <\(element.name)>")
        }
        guard case .fn(let function) = bound else {
            throw ScriptError.script("<\(element.name)> is a \(bound.typeName), not a function")
        }
        var args = [Value]()
        for child in element.children {
            args.append(try await eval(child, env))
        }
        return try await apply(function, args, at: element)
    }

    func apply(_ function: ScriptFunction, _ args: [Value], at element: ScriptElement) async throws -> Value {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maxDepth else {
            throw ScriptError.script("calls nest deeper than \(Self.maxDepth)")
        }

        switch function.body {
        case .builtin(let builtin):
            guard args.count >= builtin.minArgs, builtin.maxArgs.map({ args.count <= $0 }) ?? true else {
                let expected = builtin.maxArgs == builtin.minArgs
                    ? "\(builtin.minArgs)"
                    : "\(builtin.minArgs)–\(builtin.maxArgs.map(String.init) ?? "any")"
                throw ScriptError.script("<\(builtin.name)> takes \(expected) arguments, got \(args.count)")
            }
            var run = builtin.run
            if builtin.effectful {
                guard let context else {
                    throw ScriptError.script("<\(builtin.name)> is not available while a module loads")
                }
                run = context.functions[builtin.name] ?? run
            }
            guard let run else {
                throw ScriptError.script("<\(builtin.name)> is not available")
            }
            return try ScriptLimits.check(try await run(ScriptCall(element: element, args: args, interpreter: self)))
        case .closure(let params, let body, let env):
            if element.name == function.name && !element.attributes.isEmpty {
                throw ScriptError.script("calls of user functions take no attributes")
            }
            guard args.count == params.count else {
                throw ScriptError.script("\(function.name) takes \(params.count) arguments, got \(args.count)")
            }
            var scope = env
            for (param, arg) in zip(params, args) {
                scope = ScriptEnv(parent: scope, name: param, value: arg)
            }
            return try await evalBlock(body, scope)
        }
    }
}
