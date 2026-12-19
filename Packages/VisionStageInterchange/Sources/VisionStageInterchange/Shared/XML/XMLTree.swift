import Foundation

/// A tiny read-only DOM built on Foundation's SAX `XMLParser` (available on every Apple platform).
/// Lifted from the R-01 spike. MVR and GDTF files are small (a 5,000-fixture MVR is ~200 KB), so a
/// tree is simpler than streaming. External entities are never resolved.
final class XNode {
    let name: String
    let attributes: [String: String]
    private(set) var children: [XNode] = []
    fileprivate(set) var text = ""

    init(name: String, attributes: [String: String]) {
        self.name = name; self.attributes = attributes
    }

    /// Frees the subtree iteratively. The default release is recursive, one stack frame set per
    /// level, and a file nesting a thousand elements overflowed the stack when its tree was
    /// freed (FIX-B).
    deinit {
        guard !children.isEmpty else { return }
        var pending = children
        children = []
        while var node = pending.popLast() {
            if isKnownUniquelyReferenced(&node) {
                pending.append(contentsOf: node.children)
                node.children = []
            }
        }
    }

    subscript(attribute: String) -> String? { attributes[attribute] }

    func child(_ name: String) -> XNode? { children.first { $0.name == name } }
    func children(_ name: String) -> [XNode] { children.filter { $0.name == name } }

    /// The trimmed text of the first child called `name`, or nil if it is absent or empty.
    func childText(_ name: String) -> String? {
        guard let t = child(name)?.trimmedText, !t.isEmpty else { return nil }
        return t
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    fileprivate func append(_ child: XNode) { children.append(child) }

    /// Serializes the element again (attributes sorted, so the output is deterministic). Used to
    /// keep elements VisionStage does not interpret as opaque `foreignData`.
    /// Iterative (an explicit stack), so a deeply nested element cannot overflow the stack.
    var xmlString: String {
        enum Step { case open(XNode), close(String) }
        var s = ""
        var steps: [Step] = [.open(self)]
        while let step = steps.popLast() {
            switch step {
            case .close(let name): s += "</\(name)>"
            case .open(let node):
                s += "<\(node.name)"
                for key in node.attributes.keys.sorted() { s += " \(key)=\"\(Self.escape(node.attributes[key]!, attribute: true))\"" }
                let t = node.trimmedText
                if node.children.isEmpty && t.isEmpty { s += "/>"; continue }
                s += ">"
                if !t.isEmpty { s += Self.escape(t, attribute: false) }
                steps.append(.close(node.name))
                for c in node.children.reversed() { steps.append(.open(c)) }
            }
        }
        return s
    }

    static func escape(_ s: String, attribute: Bool) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"" where attribute: out += "&quot;"
            default: out.append(ch)
            }
        }
        return out
    }
}

enum XMLTree {
    struct ParseError: Error, CustomStringConvertible {
        var message: String
        var line: Int
        var description: String { "XML error at line \(line): \(message)" }
    }

    /// Parses a whole document and returns its root element.
    static func parse(_ data: Data) throws -> XNode {
        let builder = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = builder
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        let ok = parser.parse()
        guard ok, let root = builder.root else {
            let message = (builder.error ?? parser.parserError).map { ($0 as NSError).localizedDescription } ?? "no root element"
            throw ParseError(message: message, line: parser.lineNumber)
        }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var stack: [XNode] = []
        var root: XNode?
        var error: Error?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            let element = XNode(name: elementName, attributes: attributes)
            if let parent = stack.last { parent.append(element) } else if root == nil { root = element }
            stack.append(element)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { stack.last?.text += string }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { if error == nil { error = parseError } }
    }
}

/// Locale-independent number parsing for XML attribute values (`"1.5"`, `" 2 "`, `"1e3"`).
enum XMLNumber {
    static func double(_ s: String?) -> Double? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, let v = Double(s), v.isFinite else { return nil }
        return v
    }

    static func int(_ s: String?) -> Int? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if let v = Int(s) { return v }
        if let d = Double(s), d.isFinite, d == d.rounded(), abs(d) < 1e15 { return Int(d) }
        return nil
    }

    /// The trimmed text, or nil if it is absent or empty.
    static func text(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    static func bool(_ s: String?) -> Bool? {
        switch s?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes": true
        case "false", "0", "no": false
        default: nil
        }
    }
}
