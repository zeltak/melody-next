// SPDX-License-Identifier: GPL-3.0-only
import Foundation

public enum JSON: Codable, Sendable, Equatable, ExpressibleByStringLiteral,
  ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral,
  ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
  case object([String: JSON])
  case array([JSON])
  case string(String)
  case integer(Int64)
  case number(Double)
  case bool(Bool)
  case null
  public init(stringLiteral value: String) { self = .string(value) }
  public init(integerLiteral value: Int64) { self = .integer(value) }
  public init(floatLiteral value: Double) { self = .number(value) }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(arrayLiteral elements: JSON...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (String, JSON)...) {
    self = .object(Dictionary(uniqueKeysWithValues: elements))
  }
  public init(nilLiteral: ()) { self = .null }
  public init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer()
    if value.decodeNil() {
      self = .null
    } else if let v = try? value.decode(Bool.self) {
      self = .bool(v)
    } else if let v = try? value.decode(Int64.self) {
      self = .integer(v)
    } else if let v = try? value.decode(Double.self) {
      self = .number(v)
    } else if let v = try? value.decode(String.self) {
      self = .string(v)
    } else if let v = try? value.decode([JSON].self) {
      self = .array(v)
    } else {
      self = .object(try value.decode([String: JSON].self))
    }
  }
  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let v): try container.encode(v)
    case .integer(let v): try container.encode(v)
    case .number(let v): try container.encode(v)
    case .string(let v): try container.encode(v)
    case .array(let v): try container.encode(v)
    case .object(let v): try container.encode(v)
    }
  }
  public subscript(_ key: String) -> JSON {
    get {
      if case .object(let dictionary) = self { return dictionary[key] ?? .null }
      return .null
    }
    set {
      var dictionary = objectValue
      dictionary[key] = newValue
      self = .object(dictionary)
    }
  }
  public var stringValue: String {
    if case .string(let v) = self { return v }
    return ""
  }
  public var intValue: Int64 {
    switch self {
    case .integer(let v): return v
    case .number(let v): return v.isFinite && abs(v) < Double(Int64.max) ? Int64(v) : 0
    default: return 0
    }
  }
  public var doubleValue: Double {
    switch self {
    case .integer(let v): return Double(v)
    case .number(let v): return v
    default: return 0
    }
  }
  public var boolValue: Bool {
    if case .bool(let v) = self { return v }
    return false
  }
  public var arrayValue: [JSON] {
    if case .array(let v) = self { return v }
    return []
  }
  public var objectValue: [String: JSON] {
    if case .object(let v) = self { return v }
    return [:]
  }
  public var isNull: Bool { self == .null }
  public var identity: String {
    for key in ["entry", "id", "key"] {
      if !self[key].stringValue.isEmpty { return self[key].stringValue }
    }
    return String(describing: self)
  }
  public static func int(_ value: Int) -> JSON { .integer(Int64(value)) }
  public static func parse(_ data: Data) throws -> JSON {
    try JSONDecoder().decode(JSON.self, from: data)
  }
  public func data() throws -> Data { try JSONEncoder().encode(self) }
}

public struct MelodyError: LocalizedError, Sendable {
  public let message: String
  public let code: String
  public init(_ message: String, code: String = "connection") {
    self.message = message
    self.code = code
  }
  public var errorDescription: String? { message }
}

public struct Endpoint: Codable, Equatable, Sendable {
  public var host: String
  public var port: Int
  public var scheme: String
  public var path: String
  public init(_ address: String) throws {
    let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    let web = text.lowercased().hasPrefix("ws://") || text.lowercased().hasPrefix("wss://")
    guard let url = URLComponents(string: web ? text : "tcp://" + text), let host = url.host,
      !host.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
    else { throw MelodyError("Enter host:port or a wss:// address.") }
    self.host = host.hasPrefix("[") ? String(host.dropFirst().dropLast()) : host
    scheme = url.scheme ?? "tcp"
    port = url.port ?? (scheme == "wss" ? 443 : scheme == "ws" ? 80 : 6603)
    guard (1...65535).contains(port), web || url.path.isEmpty else {
      throw MelodyError("Invalid engine address.")
    }
    path = url.path.isEmpty || url.path == "/" ? "/protocol" : url.path
  }
  public var address: String {
    let h = host.contains(":") ? "[\(host)]" : host
    return scheme == "tcp" ? "\(h):\(port)" : "\(scheme)://\(h):\(port)\(path)"
  }
  public var websocketURL: URL? { scheme == "tcp" ? nil : URL(string: address) }
  public func streamURL(port: Int, query: String) throws -> URL {
    var parts = URLComponents()
    parts.scheme = scheme == "wss" ? "https" : "http"
    parts.host = host
    parts.port = scheme == "tcp" ? port : self.port
    parts.path = "/stream"
    parts.percentEncodedQuery = query
    guard let url = parts.url else {
      throw MelodyError("The engine returned an invalid stream URL.")
    }
    return url
  }
  public func reachable(_ given: String) throws -> URL {
    guard let url = URLComponents(string: given), url.path == "/stream" else {
      throw MelodyError("The engine returned an invalid stream URL.")
    }
    return try streamURL(port: url.port ?? 6604, query: url.percentEncodedQuery ?? "")
  }
}

public struct CatalogueEntry: Identifiable, Hashable, Codable, Sendable {
  public let raw: JSON
  public init(_ raw: JSON) { self.raw = raw }
  public var id: String { raw["key"].stringValue }
  public var kind: Int { Int(raw["kind"].intValue) }
  public var title: String {
    let v = raw["label"].stringValue
    return v.isEmpty ? raw["title"].stringValue : v
  }
  public var artist: String { raw["artist"].stringValue }
  public var album: String { raw["album"].stringValue }
  public var year: String { String(raw["date"].stringValue.prefix(4)) }
  public var duration: Int64 { raw["duration_ms"].intValue }
  public var rating: Int { Int(raw["rating"].intValue) }
  public func queueEntry() -> JSON {
    [
      "entry": .string(UUID().uuidString.lowercased()), "path": .string(id),
      "title": .string(title), "duration_ms": .integer(duration),
      "group": [
        "artist": .string(artist), "album_artist": .string(artist), "album": .string(album),
        "date": raw["date"],
      ],
    ]
  }
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.raw == rhs.raw }
  public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public struct LineFramer: Sendable {
  private var buffer = Data()
  public init() {}
  public mutating func append(_ data: Data) throws -> [Data] {
    buffer.append(data)
    guard buffer.count <= 64 * 1024 * 1024 else {
      throw MelodyError("Engine message exceeds 64 MiB.")
    }
    var lines: [Data] = []
    while let end = buffer.firstIndex(of: 10) {
      let line = Data(buffer[..<end])
      buffer.removeSubrange(...end)
      if !line.isEmpty { lines.append(line) }
    }
    return lines
  }
}
