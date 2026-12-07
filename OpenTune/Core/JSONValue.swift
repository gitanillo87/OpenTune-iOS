import Foundation

/// A small dynamic JSON type. InnerTube replies are deeply nested and change
/// shape often, so the client parses them generically instead of pinning
/// hundreds of `Codable` structs to a moving target.
enum JSONValue: Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue {
    init(any value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if number.doubleValue == number.doubleValue.rounded(), abs(number.doubleValue) < 9_007_199_254_740_992 {
                self = .int(number.intValue)
            } else {
                self = .double(number.doubleValue)
            }
        case let value as String:
            self = .string(value)
        case let value as [Any]:
            self = .array(value.map(JSONValue.init(any:)))
        case let value as [String: Any]:
            self = .object(value.mapValues(JSONValue.init(any:)))
        default:
            self = .null
        }
    }

    static func decode(_ data: Data) throws -> JSONValue {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return JSONValue(any: object)
    }
}

// MARK: - Accessors

extension JSONValue {
    subscript(key: String) -> JSONValue? {
        if case let .object(dictionary) = self { return dictionary[key] }
        return nil
    }

    subscript(index: Int) -> JSONValue? {
        if case let .array(items) = self, items.indices.contains(index) { return items[index] }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case let .object(dictionary) = self { return dictionary }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case let .array(items) = self { return items }
        return nil
    }

    var stringValue: String? {
        switch self {
        case let .string(value): return value
        case let .int(value): return String(value)
        case let .double(value): return String(value)
        default: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case let .int(value): return value
        case let .double(value): return Int(value)
        case let .string(value): return Int(value)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case let .int(value): return Double(value)
        case let .double(value): return value
        case let .string(value): return Double(value)
        default: return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case let .bool(value): return value
        case let .int(value): return value != 0
        default: return nil
        }
    }

    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    func value(at path: String...) -> JSONValue? {
        var current: JSONValue? = self
        for key in path {
            current = current?[key]
            if current == nil { return nil }
        }
        return current
    }

    /// Depth-first search for every value stored under `key`. InnerTube wraps
    /// renderers in a different number of `contents`/`itemSectionRenderer`
    /// layers depending on the endpoint, so searching by key is far more
    /// robust than hard-coding a path.
    func findAll(_ key: String) -> [JSONValue] {
        var found: [JSONValue] = []

        func walk(_ node: JSONValue) {
            switch node {
            case let .object(dictionary):
                for (name, child) in dictionary {
                    if name == key { found.append(child) }
                    walk(child)
                }
            case let .array(items):
                for item in items { walk(item) }
            default:
                break
            }
        }

        walk(self)
        return found
    }

    func firstValue(for key: String) -> JSONValue? {
        findAll(key).first
    }

    /// Joins the `runs[].text` of a `{ runs: [...] }` node, or returns the
    /// `simpleText`/`text` fallback that older endpoints still send.
    var runsText: String? {
        if let runs = self["runs"]?.arrayValue {
            let text = runs.compactMap { $0["text"]?.stringValue }.joined()
            return text.isEmpty ? nil : text
        }
        if let text = self["simpleText"]?.stringValue { return text }
        if let text = self["text"]?.stringValue { return text }
        return nil
    }
}

/// Convenience for the many "join the texts of these runs" spots.
extension Array where Element == JSONValue {
    var joinedRuns: String {
        compactMap { $0["text"]?.stringValue }.joined()
    }
}
