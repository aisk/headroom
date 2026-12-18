import Foundation

/// A node of a script's syntax tree: an element or a text literal (SPEC §3.1).
enum ScriptNode {
    case element(ScriptElement)
    case text(String)
}

final class ScriptElement {
    let name: String
    let attributes: [String: String]
    let file: String
    let line: Int
    /// Children after text normalization; dropped whitespace is not included.
    fileprivate(set) var children: [ScriptNode] = []
    /// All character data directly inside the element, unnormalized (used by `<s>` and `<num>`).
    fileprivate(set) var rawText = ""

    init(name: String, attributes: [String: String], file: String, line: Int) {
        self.name = name
        self.attributes = attributes
        self.file = file
        self.line = line
    }

    var elementChildren: [ScriptElement] {
        children.compactMap { if case .element(let element) = $0 { element } else { nil } }
    }

    var location: String { "\(file):\(line)" }

    func error(_ message: String) -> ScriptError {
        var error = ScriptError.script("\(location): \(message)")
        error.located = true
        return error
    }
}

/// Parses script documents with Foundation's XMLParser.
final class ScriptDocumentParser: NSObject, XMLParserDelegate {
    private let file: String
    private var stack: [ScriptElement] = []
    private var root: ScriptElement?
    private var pending = ""
    private var pendingHasData = false
    private var pendingHasCDATA = false
    private weak var parser: XMLParser?
    private var failure: ScriptError?

    static let maxNesting = 64
    private static let encodingDeclaration = try! NSRegularExpression(
        pattern: #"^\x{FEFF}?<\?xml[^>]*?\sencoding\s*=\s*["']([^"']*)["']"#)

    private init(file: String) {
        self.file = file
    }

    static func parse(_ data: Data, file: String) throws -> ScriptElement {
        // Documents are UTF-8 (SPEC §1.1); checking that first also keeps the DOCTYPE check below honest.
        guard let text = String(data: data, encoding: .utf8) else {
            throw ScriptError.script("\(file): documents must be UTF-8")
        }
        if let declared = encodingDeclaration.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(declared.range(at: 1), in: text),
           !["utf-8", "utf8"].contains(text[range].lowercased()) {
            throw ScriptError.script("\(file): documents must be UTF-8")
        }
        if text.range(of: "<!DOCTYPE", options: .caseInsensitive) != nil {
            throw ScriptError.script("\(file): DOCTYPE declarations are not allowed")
        }

        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        let delegate = ScriptDocumentParser(file: file)
        delegate.parser = parser
        parser.delegate = delegate
        let parsed = parser.parse()
        if let failure = delegate.failure { throw failure }
        guard parsed, let root = delegate.root else {
            let reason = parser.parserError.map { ($0 as NSError).localizedDescription } ?? "invalid XML"
            throw ScriptError.script("\(file):\(parser.lineNumber): \(reason)")
        }
        return root
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        guard failure == nil else { return }
        if stack.count >= Self.maxNesting {
            failure = ScriptError.script("\(file):\(parser.lineNumber): elements nest more than \(Self.maxNesting) deep")
            parser.abortParsing()
            return
        }
        flushText()
        stack.append(ScriptElement(name: elementName, attributes: attributeDict, file: file, line: parser.lineNumber))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard failure == nil else { return }
        flushText()
        let element = stack.removeLast()
        if let parent = stack.last {
            parent.children.append(.element(element))
        } else {
            root = element
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        appendText(string)
    }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespaceString: String) {
        appendText(whitespaceString)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        appendText(String(decoding: CDATABlock, as: UTF8.self))
        pendingHasCDATA = true
    }

    private func appendText(_ text: String) {
        pending += text
        pendingHasData = true
        stack.last?.rawText += text
    }

    /// Turns the character data collected since the last element boundary into one text literal.
    private func flushText() {
        defer {
            pending = ""
            pendingHasData = false
            pendingHasCDATA = false
        }
        guard pendingHasData, let parent = stack.last else { return }
        if let literal = Self.normalize(pending, hasCDATA: pendingHasCDATA) {
            parent.children.append(.text(literal))
        }
    }

    static func normalize(_ text: String, hasCDATA: Bool) -> String? {
        if hasCDATA { return text }
        let scalars = Array(text.unicodeScalars)
        guard let firstContent = scalars.firstIndex(where: { !ScriptText.isWhitespace($0) }),
              let lastContent = scalars.lastIndex(where: { !ScriptText.isWhitespace($0) })
        else {
            return nil
        }
        let start = scalars[..<firstContent].contains("\n") ? firstContent : 0
        let end = scalars[(lastContent + 1)...].contains("\n") ? lastContent + 1 : scalars.count
        return ScriptText.string(scalars[start..<end])
    }
}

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
