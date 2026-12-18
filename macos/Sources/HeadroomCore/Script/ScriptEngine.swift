import Foundation

/// The embedding interface (SPEC §6): built-ins, registered host functions and preludes, shared by every
/// module loaded with the engine. Register host functions first, then load preludes, then modules.
final class ScriptEngine: @unchecked Sendable {
    static let languageVersion = "1"

    let profile: String?
    private(set) var functions: [String: ScriptBuiltin]
    private let builtinEnv = ScriptEnv(parent: nil)
    let globalEnv: ScriptEnv
    private var preludeNames = Set<String>()
    private var sealed = false
    private var loadedModule = false

    init(profile: String? = nil) {
        self.profile = profile
        functions = ScriptBuiltins.standardLibrary()
        globalEnv = ScriptEnv(parent: builtinEnv)
    }

    /// Adds a host function (SPEC §6.1). Effectful ones may leave `run` to each call's context.
    func register(
        _ name: String, _ minArgs: Int, _ maxArgs: Int?, attributes: Set<String> = [], effectful: Bool = false,
        _ run: ScriptImplementation? = nil
    ) {
        precondition(!sealed, "register host functions before loading documents")
        precondition(ScriptValidator.specialForms[name] == nil && functions[name] == nil, "\(name) is already defined")
        precondition(run != nil || effectful, "pure host function \(name) needs an implementation")
        functions[name] = ScriptBuiltin(
            name: name, minArgs: minArgs, maxArgs: maxArgs, attributes: attributes, effectful: effectful, run: run)
    }

    var reserved: Set<String> {
        Set(ScriptValidator.specialForms.keys).union(functions.keys).union(preludeNames)
    }

    private func seal() {
        guard !sealed else { return }
        sealed = true
        for (name, builtin) in functions {
            builtinEnv.set(name, .fn(ScriptFunction(name: name, body: .builtin(builtin))))
        }
    }

    /// Parses a module and runs the static checks; returns its `<let>` elements.
    private func parse(_ data: Data, file: String) throws -> [ScriptElement] {
        seal()
        let root = try ScriptDocumentParser.parse(data, file: file)
        guard root.name == "module" else { throw root.error("the root must be <module>") }
        if let unknown = root.attributes.keys.sorted().first(where: { $0 != "lang" && $0 != "profile" }) {
            throw root.error("unknown attribute \(unknown) on <module>")
        }
        let lang = root.attributes["lang"]
        guard lang == Self.languageVersion else {
            throw root.error("lang must be \(Self.languageVersion), not \(lang ?? "missing")")
        }
        let moduleProfile = root.attributes["profile"]
        guard moduleProfile == profile else {
            let expected = profile.map { "profile \($0)" } ?? "no profile"
            throw root.error("this host runs modules with \(expected), not \(moduleProfile ?? "none")")
        }
        let lets = try root.children.map { node -> ScriptElement in
            guard case .element(let element) = node, element.name == "let" else {
                throw root.error("<module> may only contain <let> elements")
            }
            guard element.attributes["name"] != nil else { throw element.error("<let> needs a name") }
            return element
        }
        try ScriptValidator.validate(block: root.children, reserved: reserved, builtins: functions)
        return lets
    }

    /// Loads a module whose bindings join the global scope. Preludes come before every other module.
    func loadPrelude(_ data: Data, file: String) async throws {
        precondition(!loadedModule, "load preludes before modules")
        let lets = try parse(data, file: file)
        let scope = try await ScriptInterpreter(context: nil).evalBindings(lets, ScriptEnv(parent: globalEnv))
        for element in lets {
            let name = element.attributes["name"]!
            globalEnv.set(name, scope.lookup(name)!)
            preludeNames.insert(name)
        }
    }

    /// Loads a module: checks it and evaluates its bindings, with effectful functions unavailable.
    func load(_ data: Data, file: String) async throws -> ScriptModule {
        loadedModule = true
        let lets = try parse(data, file: file)
        let env = try await ScriptInterpreter(context: nil).evalBindings(lets, ScriptEnv(parent: globalEnv))
        var bindings = [String: ScriptElement]()
        for element in lets {
            bindings[element.attributes["name"]!] = element
        }
        return ScriptModule(file: file, lets: bindings, env: env)
    }

    /// Checks and evaluates a block in a fresh scope inside the global scope (used by tests).
    func evaluate(_ block: [ScriptNode], context: ScriptContext) async throws -> Value {
        seal()
        try ScriptValidator.validate(block: block, reserved: reserved, builtins: functions)
        return try await ScriptInterpreter(context: context).evalBlock(block, ScriptEnv(parent: globalEnv))
    }
}

/// A loaded module: its top-level bindings, readable and callable by name.
final class ScriptModule: @unchecked Sendable {
    let file: String
    private let lets: [String: ScriptElement]
    private let env: ScriptEnv

    init(file: String, lets: [String: ScriptElement], env: ScriptEnv) {
        self.file = file
        self.lets = lets
        self.env = env
    }

    func has(_ name: String) -> Bool {
        lets[name] != nil
    }

    func value(_ name: String) -> Value? {
        lets[name] == nil ? nil : env.lookup(name)
    }

    /// Calls a top-level function. Errors are `ScriptError`; cancellation is the task's.
    func call(_ name: String, _ args: [Value], context: ScriptContext) async throws -> Value {
        guard let at = lets[name], case .fn(let function)? = env.lookup(name) else {
            throw ScriptError.script("\(file): \(name) is not a function")
        }
        let element = ScriptElement(name: name, attributes: [:], file: at.file, line: at.line)
        return try await ScriptInterpreter(context: context).apply(function, args, at: element)
    }
}

extension ScriptInterpreter {
    /// Evaluates `<let>` elements in order and returns the scope with all of them bound.
    func evalBindings(_ lets: [ScriptElement], _ env: ScriptEnv) async throws -> ScriptEnv {
        var scope = env
        for element in lets {
            let name = element.attributes["name"]!
            let reader = ScriptElement(name: "get", attributes: ["name": name], file: element.file, line: element.line)
            let value = try await evalBlock([.element(element), .element(reader)], scope)
            scope = ScriptEnv(parent: scope, name: name, value: value)
        }
        return scope
    }
}
