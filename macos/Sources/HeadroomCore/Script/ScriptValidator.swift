import Foundation

/// Static checks made when a document is loaded (SPEC §1.1, §3.3).
enum ScriptValidator {
    /// Allowed attributes of each special form (required ones are checked where the form is evaluated).
    static let specialForms: [String: Set<String>] = [
        "s": [], "num": [], "true": [], "false": [], "null": [], "list": [], "map": [],
        "get": ["name", "path"], "let": ["name"], "do": [], "fn": ["params"], "call": [],
        "if": [], "when": [], "cond": [], "and": [], "or": [], "for": ["name", "index"],
        "fail": ["kind"], "raise": [], "try": [],
    ]

    static func validate(block: [ScriptNode], reserved: Set<String>, builtins: [String: ScriptBuiltin]) throws {
        for node in block {
            if case .element(let element) = node {
                try validate(element, reserved: reserved, builtins: builtins)
            }
        }
    }

    static func validate(_ element: ScriptElement, reserved: Set<String>, builtins: [String: ScriptBuiltin]) throws {
        func checkAttributes(_ allowed: Set<String>, on target: ScriptElement) throws {
            if let unknown = target.attributes.keys.sorted().first(where: { !allowed.contains($0) }) {
                throw target.error("unknown attribute \(unknown) on <\(target.name)>")
            }
        }

        func checkName(_ name: String?, on target: ScriptElement) throws {
            guard let name else { return }
            if reserved.contains(name) {
                throw target.error("\(name) is a reserved name")
            }
        }

        func children(_ target: ScriptElement) throws {
            try validate(block: target.children, reserved: reserved, builtins: builtins)
        }

        let name = element.name
        if let allowed = specialForms[name] {
            try checkAttributes(allowed, on: element)
        } else if let builtin = builtins[name] {
            try checkAttributes(builtin.attributes, on: element)
        } else if ["case", "else", "catch", "finally"].contains(name) {
            throw element.error("<\(name)> is not allowed here")
        } else {
            try checkAttributes([], on: element)
        }

        switch name {
        case "s", "num":
            if !element.elementChildren.isEmpty {
                throw element.error("<\(name)> may only contain text")
            }
        case "let":
            try checkName(element.attributes["name"], on: element)
            try children(element)
        case "fn":
            for param in (element.attributes["params"] ?? "").split(separator: " ") {
                try checkName(String(param), on: element)
            }
            try children(element)
        case "for":
            try checkName(element.attributes["name"], on: element)
            try checkName(element.attributes["index"], on: element)
            try children(element)
        case "fail":
            if element.attributes["kind"] == "script" {
                throw element.error("a script cannot raise kind script")
            }
            try children(element)
        case "map":
            for child in element.children {
                guard case .element(let entry) = child else {
                    throw element.error("<map> may only contain key elements")
                }
                try checkAttributes([], on: entry)
                try children(entry)
            }
        case "cond":
            for child in element.children {
                guard case .element(let branch) = child, branch.name == "case" || branch.name == "else" else {
                    throw element.error("<cond> may only contain <case> and <else>")
                }
                try checkAttributes([], on: branch)
                try children(branch)
            }
        case "try":
            for child in element.children {
                if case .element(let part) = child, part.name == "catch" || part.name == "finally" {
                    try checkAttributes(part.name == "catch" ? ["name", "kinds"] : [], on: part)
                    if part.name == "catch" {
                        try checkName(part.attributes["name"], on: part)
                    }
                    try children(part)
                } else if case .element(let expression) = child {
                    try validate(expression, reserved: reserved, builtins: builtins)
                }
            }
        default:
            try children(element)
        }
    }
}
