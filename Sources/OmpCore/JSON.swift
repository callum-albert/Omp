import Foundation

public enum JSON: Codable, Equatable, Sendable {
    case object([String: JSON]), array([JSON]), string(String), number(Double), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode([String: JSON].self) { self = .object(v) }
        else { self = .array(try c.decode([JSON].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    public subscript(_ key: String) -> JSON { object?[key] ?? .null }
    public var object: [String: JSON]? { if case .object(let v) = self { return v }; return nil }
    public var array: [JSON] { if case .array(let v) = self { return v }; return [] }
    public var string: String? { if case .string(let v) = self { return v }; return nil }
    public var text: String { string ?? "" }
    public var bool: Bool { if case .bool(let v) = self { return v }; return false }
    public var number: Double? { if case .number(let v) = self { return v }; return nil }
    public var integer: Int? {
        guard let v = number, v.isFinite, v.rounded() == v, v >= Double(Int.min), v < Double(Int.max) else { return nil }
        return Int(v)
    }
    public func encoded() throws -> Data {
        switch self {
        case .object, .array:
            return try JSONSerialization.data(withJSONObject: toFoundationObject(), options: [.withoutEscapingSlashes])
        default:
            return try JSONEncoder().encode(self)
        }
    }
    public var pretty: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? ""
    }

    /// High-throughput JSON decoding backed by `JSONSerialization`, avoiding
    /// `JSONDecoder`'s per-value Codable reflection cascade on hot RPC/JSONL paths.
    public static func decodeFast(_ data: Data) throws -> JSON {
        let raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return fromFoundationObject(raw)
    }

    private static let cfBooleanTypeID = CFBooleanGetTypeID()

    private static func fromFoundationObject(_ value: Any) -> JSON {
        if value is NSNull { return .null }
        if let string = value as? String { return .string(string) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == cfBooleanTypeID { return .bool(number.boolValue) }
            return .number(number.doubleValue)
        }
        if let dict = value as? [String: Any] {
            var out: [String: JSON] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict { out[k] = fromFoundationObject(v) }
            return .object(out)
        }
        if let arr = value as? [Any] {
            return .array(arr.map(fromFoundationObject))
        }
        return .null
    }

    private func toFoundationObject() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let v): return NSNumber(value: v)
        case .number(let v): return NSNumber(value: v)
        case .string(let v): return v
        case .array(let v): return v.map { $0.toFoundationObject() }
        case .object(let v):
            var out: [String: Any] = [:]
            out.reserveCapacity(v.count)
            for (k, val) in v { out[k] = val.toFoundationObject() }
            return out
        }
    }
}

public struct OmpError: LocalizedError, Sendable {
    public let message: String
    public let code: String?
    public init(_ message: String, code: String? = nil) { self.message = message; self.code = code }
    public var errorDescription: String? { message }
}
