import Foundation

/// A dictionary-backed table of identifiable values: O(1) lookup, insert and remove by ID.
///
/// Iteration order is unspecified; use ``sortedByID`` for a stable order. It encodes as a JSON
/// array sorted by ID, so saved files are deterministic and diff cleanly (F-03). Decoding
/// rejects duplicate IDs.
public struct IDTable<Element: Identifiable & Sendable>: Sendable where Element.ID: Hashable & Sendable {
    public private(set) var storage: [Element.ID: Element]

    public init() { storage = [:] }

    public init<S: Sequence>(_ elements: S) where S.Element == Element {
        storage = Dictionary(elements.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    public var ids: Dictionary<Element.ID, Element>.Keys { storage.keys }
    public var values: Dictionary<Element.ID, Element>.Values { storage.values }

    public func contains(_ id: Element.ID) -> Bool { storage[id] != nil }

    /// Reads, replaces or (with nil) removes the element with this ID.
    /// Setting a value whose `id` differs from the key is a programming error.
    public subscript(id: Element.ID) -> Element? {
        get { storage[id] }
        set {
            if let newValue { precondition(newValue.id == id, "IDTable: element id does not match key") }
            storage[id] = newValue
        }
    }

    /// Inserts or replaces by the element's own ID. Returns the replaced element, if any.
    @discardableResult
    public mutating func upsert(_ element: Element) -> Element? {
        storage.updateValue(element, forKey: element.id)
    }

    /// Inserts only if the ID is new. Returns false if an element with this ID already exists.
    @discardableResult
    public mutating func insertNew(_ element: Element) -> Bool {
        guard storage[element.id] == nil else { return false }
        storage[element.id] = element
        return true
    }

    @discardableResult
    public mutating func remove(_ id: Element.ID) -> Element? {
        storage.removeValue(forKey: id)
    }
}

extension IDTable: Sequence {
    public func makeIterator() -> Dictionary<Element.ID, Element>.Values.Iterator { storage.values.makeIterator() }
}

extension IDTable: Equatable where Element: Equatable {}

extension IDTable where Element.ID: Comparable {
    public var sortedByID: [Element] { storage.values.sorted { $0.id < $1.id } }
}

extension IDTable: Codable where Element: Codable, Element.ID: Comparable {
    public init(from decoder: any Decoder) throws {
        let elements = try decoder.singleValueContainer().decode([Element].self)
        var storage: [Element.ID: Element] = [:]
        storage.reserveCapacity(elements.count)
        for element in elements {
            guard storage.updateValue(element, forKey: element.id) == nil else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Duplicate ID \(element.id) in table"))
            }
        }
        self.storage = storage
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(sortedByID)
    }
}
