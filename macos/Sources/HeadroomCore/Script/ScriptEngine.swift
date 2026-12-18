import Foundation

/// The built-ins and the prelude, shared by every provider script (SPEC §1).
public final class ScriptLibrary: @unchecked Sendable {
    let builtins: [String: ScriptBuiltin]
    let globalEnv: ScriptEnv
    let reserved: Set<String>

    private init(builtins: [String: ScriptBuiltin], globalEnv: ScriptEnv, reserved: Set<String>) {
        self.builtins = builtins
        self.globalEnv = globalEnv
        self.reserved = reserved
    }

    /// Loads the built-ins and evaluates `prelude.xml`.
    public static func load(prelude: Data, file: String = "prelude.xml") async throws -> ScriptLibrary {
        let builtins = ScriptBuiltins.all()
        let builtinEnv = ScriptEnv(parent: nil)
        for (name, builtin) in builtins {
            builtinEnv.set(name, .fn(ScriptFunction(name: name, body: .builtin(builtin))))
        }
        let baseReserved = Set(ScriptValidator.specialForms.keys).union(builtins.keys)

        let root = try ScriptDocumentParser.parse(prelude, file: file)
        guard root.name == "module" else { throw root.error("the prelude's root must be <module>") }
        let lets = try letChildren(of: root)
        try ScriptValidator.validate(block: root.children, reserved: baseReserved, builtins: builtins)

        let preludeEnv = try await ScriptInterpreter(host: nil).evalBindings(lets, ScriptEnv(parent: builtinEnv))
        // Flatten the prelude's bindings into one table: the global scope.
        let globalEnv = ScriptEnv(parent: builtinEnv)
        var names = Set<String>()
        for element in lets {
            let name = element.attributes["name"]!
            names.insert(name)
            globalEnv.set(name, preludeEnv.lookup(name)!)
        }
        return ScriptLibrary(builtins: builtins, globalEnv: globalEnv, reserved: baseReserved.union(names))
    }

    static func letChildren(of root: ScriptElement) throws -> [ScriptElement] {
        try root.children.map { node in
            guard case .element(let element) = node, element.name == "let" else {
                throw root.error("<\(root.name)> may only contain <let> elements here")
            }
            guard element.attributes["name"] != nil else { throw element.error("<let> needs a name") }
            return element
        }
    }

    /// Loads a provider document and evaluates its module scope.
    public func loadProvider(_ data: Data, file: String) async throws -> ScriptProviderDocument {
        let root = try ScriptDocumentParser.parse(data, file: file)
        guard root.name == "provider" else { throw root.error("the root must be <provider>") }
        let allowed: Set<String> = ["id", "name", "binary", "override-env", "pause-when-signed-out"]
        if let unknown = root.attributes.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw root.error("unknown attribute \(unknown) on <provider>")
        }
        guard let id = root.attributes["id"], let name = root.attributes["name"], let binary = root.attributes["binary"] else {
            throw root.error("<provider> needs id, name and binary")
        }
        let pause: Bool
        switch root.attributes["pause-when-signed-out"] {
        case nil, "false": pause = false
        case "true": pause = true
        case let other?: throw root.error("pause-when-signed-out must be true or false, not \(other)")
        }

        guard case .element(let fetch)? = root.children.last, fetch.name == "fetch" else {
            throw root.error("<provider> must end with <fetch>")
        }
        guard fetch.attributes.isEmpty else { throw fetch.error("<fetch> takes no attributes") }
        let moduleRoot = ScriptElement(name: "provider", attributes: [:], file: file, line: root.line)
        let lets = try root.children.dropLast().map { node -> ScriptElement in
            guard case .element(let element) = node, element.name == "let", element.attributes["name"] != nil else {
                throw moduleRoot.error("<provider> may only contain <let> elements before <fetch>")
            }
            return element
        }
        try ScriptValidator.validate(block: root.children.dropLast(), reserved: reserved, builtins: builtins)
        try ScriptValidator.validate(block: fetch.children, reserved: reserved, builtins: builtins)

        let moduleEnv = try await ScriptInterpreter(host: nil).evalBindings(lets, ScriptEnv(parent: globalEnv))
        return ScriptProviderDocument(
            id: id, name: name, binary: binary, overrideEnvironmentVariable: root.attributes["override-env"],
            pauseWhenSignedOut: pause, fetch: fetch, moduleEnv: moduleEnv)
    }
}

extension ScriptInterpreter {
    /// Evaluates `<let>` elements in order and returns the scope with all of them bound.
    func evalBindings(_ lets: [ScriptElement], _ env: ScriptEnv) async throws -> ScriptEnv {
        var nodes = lets.map(ScriptNode.element)
        // A trailing <get> of nothing is not needed: evaluate the block and capture the final scope.
        var scope = env
        for node in nodes {
            scope = try await bindingScope(node, scope)
        }
        nodes.removeAll()
        return scope
    }

    private func bindingScope(_ node: ScriptNode, _ env: ScriptEnv) async throws -> ScriptEnv {
        guard case .element(let element) = node else { return env }
        let name = element.attributes["name"]!
        let value = try await evalBlock([.element(element), .element(Self.reader(name, element))], env)
        return ScriptEnv(parent: env, name: name, value: value)
    }

    /// A synthetic `<get name="…"/>` used to read a binding right after its `<let>`.
    private static func reader(_ name: String, _ at: ScriptElement) -> ScriptElement {
        ScriptElement(name: "get", attributes: ["name": name], file: at.file, line: at.line)
    }
}

/// A loaded provider script.
public final class ScriptProviderDocument: @unchecked Sendable {
    public let id: String
    public let name: String
    public let binary: String
    public let overrideEnvironmentVariable: String?
    public let pauseWhenSignedOut: Bool
    let fetch: ScriptElement
    let moduleEnv: ScriptEnv

    static let deadline: TimeInterval = 180

    init(
        id: String, name: String, binary: String, overrideEnvironmentVariable: String?, pauseWhenSignedOut: Bool,
        fetch: ScriptElement, moduleEnv: ScriptEnv
    ) {
        self.id = id
        self.name = name
        self.binary = binary
        self.overrideEnvironmentVariable = overrideEnvironmentVariable
        self.pauseWhenSignedOut = pauseWhenSignedOut
        self.fetch = fetch
        self.moduleEnv = moduleEnv
    }

    /// Evaluates `<fetch>` and returns its raw value.
    func evaluate(host: ScriptHost) async throws -> Value {
        try await ScriptInterpreter(host: host).evalBlock(fetch.children, ScriptEnv(parent: moduleEnv))
    }

    /// Runs `<fetch>` with the fetch deadline and converts the result (SPEC §7).
    func fetchSnapshot(host: ScriptHost) async throws -> UsageSnapshot {
        let value: Value
        do {
            value = try await withDeadline(Self.deadline) { try await self.evaluate(host: host) }
        } catch let error as ScriptError {
            if error.kind == "script" {
                FileHandle.standardError.write(Data("[script] \(error.message)\n".utf8))
            }
            throw UsageProviderError(error.message, kind: error.kind == "sign-in" ? .signInRequired : .general)
        }
        do {
            return try ScriptResult.snapshot(value, fetchedAt: host.now())
        } catch let error as ScriptError {
            FileHandle.standardError.write(Data("[script] \(fetch.file): \(error.message)\n".utf8))
            throw UsageProviderError(error.message)
        }
    }

    private func withDeadline(_ seconds: TimeInterval, _ body: @escaping () async throws -> Value) async throws -> Value {
        let box = try await withThrowingTaskGroup(of: ValueBox?.self) { group in
            group.addTask { ValueBox(value: try await body()) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
        guard let box else {
            throw UsageProviderError("\(name) did not finish its usage check within \(Int(seconds))s.")
        }
        return box.value
    }
}

/// Lets a non-Sendable value cross the task group boundary; it is only ever used by one task at a time.
private struct ValueBox: @unchecked Sendable {
    let value: Value
}

/// Converts the map returned by `<fetch>` into a snapshot (SPEC §7).
enum ScriptResult {
    static func snapshot(_ value: Value, fetchedAt: Date) throws -> UsageSnapshot {
        guard case .map(let map) = value else {
            throw ScriptError.script("<fetch> must return a map, not \(value.typeName)")
        }
        try checkKeys(map, allowed: ["windows", "account", "plan", "note"], what: "result")

        var windows = [UsageWindow]()
        switch map["windows"] ?? .null {
        case .null:
            break
        case .list(let items):
            for item in items {
                guard case .map(let window) = item else { throw ScriptError.script("a window must be a map") }
                windows.append(try self.window(window))
            }
        default:
            throw ScriptError.script("windows must be a list")
        }

        return UsageSnapshot(
            windows: windows, fetchedAt: fetchedAt,
            account: try optionalString(map, "account"), plan: try optionalString(map, "plan"),
            note: try optionalString(map, "note"))
    }

    private static func window(_ map: ScriptMap) throws -> UsageWindow {
        try checkKeys(map, allowed: ["label", "used", "group", "resets-at", "reset-text"], what: "window")
        guard case .string(let label)? = map["label"] else { throw ScriptError.script("a window needs a string label") }
        guard case .number(let used)? = map["used"] else { throw ScriptError.script("a window needs a number used") }
        var resetsAt: Date?
        if let text = try optionalString(map, "resets-at") {
            guard let date = ScriptHostBuiltins.parseFormatted(text) else {
                throw ScriptError.script("resets-at must be YYYY-MM-DDTHH:MM:SSZ, not \(text)")
            }
            resetsAt = date
        }
        return UsageWindow(
            group: try optionalString(map, "group"), label: label, usedPercent: min(max(used, 0), 100),
            resetsAt: resetsAt, resetDescription: try optionalString(map, "reset-text"))
    }

    private static func checkKeys(_ map: ScriptMap, allowed: Set<String>, what: String) throws {
        if let unknown = map.keys.first(where: { !allowed.contains($0) }) {
            throw ScriptError.script("unknown \(what) key \(unknown)")
        }
    }

    private static func optionalString(_ map: ScriptMap, _ key: String) throws -> String? {
        switch map[key] {
        case nil, .null?: return nil
        case .string(let value)?: return value
        case let other?: throw ScriptError.script("\(key) must be a string or null, not \(other.typeName)")
        }
    }
}
