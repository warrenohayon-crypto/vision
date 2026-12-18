import Foundation

/// A small streaming XML writer with deterministic output: two-space indentation, attributes in the
/// order given, text escaped like ``XNode/xmlString``. Opaque XML kept from an import (``raw(_:)``)
/// is inserted as is.
struct XMLWriter {
    private(set) var text: String
    private var stack: [String] = []

    init(declaration: String = #"<?xml version="1.0" encoding="UTF-8" standalone="no" ?>"#) {
        text = declaration + "\n"
    }

    var depth: Int { stack.count }

    private mutating func indent() { text += String(repeating: "  ", count: stack.count) }

    private static func attributes(_ attrs: [(String, String)]) -> String {
        attrs.map { " \($0.0)=\"\(XNode.escape($0.1, attribute: true))\"" }.joined()
    }

    /// `<name attrs>` and goes one level down.
    mutating func open(_ name: String, _ attrs: [(String, String)] = []) {
        indent()
        text += "<\(name)\(Self.attributes(attrs))>\n"
        stack.append(name)
    }

    mutating func close() {
        guard let name = stack.popLast() else { return }
        indent()
        text += "</\(name)>\n"
    }

    /// A leaf element: `<name attrs>text</name>`, or `<name attrs/>` without text.
    mutating func element(_ name: String, _ attrs: [(String, String)] = [], text value: String? = nil) {
        indent()
        if let value, !value.isEmpty {
            text += "<\(name)\(Self.attributes(attrs))>\(XNode.escape(value, attribute: false))</\(name)>\n"
        } else {
            text += "<\(name)\(Self.attributes(attrs))/>\n"
        }
    }

    /// Already-serialized XML (one or more elements), on its own line.
    mutating func raw(_ xml: String) {
        let trimmed = xml.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        indent()
        text += trimmed + "\n"
    }

    var data: Data {
        precondition(stack.isEmpty, "unclosed elements: \(stack)")
        return Data(text.utf8)
    }
}

/// An element tree to write with ``XMLWriter/write(_:)``: build the content first, then serialize.
struct XElement {
    var name: String
    var attributes: [(String, String)]
    var text: String?
    var children: [XElement]
    /// Opaque XML written as is (``name`` is unused).
    var rawXML: String?

    init(_ name: String, _ attributes: [(String, String)] = [], text: String? = nil, children: [XElement] = []) {
        self.name = name; self.attributes = attributes; self.text = text; self.children = children; self.rawXML = nil
    }

    static func raw(_ xml: String) -> XElement {
        var e = XElement("")
        e.rawXML = xml
        return e
    }
}

extension XMLWriter {
    mutating func write(_ e: XElement) {
        if let raw = e.rawXML { self.raw(raw); return }
        if e.children.isEmpty {
            element(e.name, e.attributes, text: e.text)
        } else {
            open(e.name, e.attributes)
            for c in e.children { write(c) }
            close()
        }
    }
}
