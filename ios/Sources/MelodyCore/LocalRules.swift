// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// An engine's dynamic playlist rule (`dynamic.rules`), kept on the phone so
/// it can be played from the downloads without the server.
public struct DynamicRule: Codable, Identifiable, Hashable, Sendable {
  public var id: String
  public var name: String
  public var query: String
  public var limit: Int
  public var shuffle: Bool
  public var groupBy: String
  public var groups: Int
  public var perGroup: Int
  public init(
    id: String, name: String, query: String, limit: Int, shuffle: Bool, groupBy: String = "",
    groups: Int = 0, perGroup: Int = 0
  ) {
    self.id = id
    self.name = name
    self.query = query
    self.limit = limit
    self.shuffle = shuffle
    self.groupBy = groupBy
    self.groups = groups
    self.perGroup = perGroup
  }
  public init(_ raw: JSON) {
    self.init(
      id: raw["id"].stringValue, name: raw["name"].stringValue, query: raw["query"].stringValue,
      limit: Int(raw["limit"].intValue), shuffle: raw["shuffle"].boolValue,
      groupBy: raw["group_by"].stringValue, groups: Int(raw["groups"].intValue),
      perGroup: Int(raw["per_group"].intValue))
  }
}

/// What the phone knows of a downloaded track: the engine's catalogue fields
/// the export or download carried, and its rating once refreshed.
public struct LocalTrackFacts: Sendable {
  public var title: String
  public var artist: String
  public var album: String
  public var date: String
  public var rating: Int
  public var trackNumber: Int
  public init(title: String, artist: String, album: String, date: String, rating: Int, trackNumber: Int) {
    self.title = title
    self.artist = artist
    self.album = album
    self.date = date
    self.rating = rating
    self.trackNumber = trackNumber
  }
  public init(_ raw: JSON) {
    self.init(
      title: raw["title"].stringValue.isEmpty ? raw["label"].stringValue : raw["title"].stringValue,
      artist: raw["artist"].stringValue, album: raw["album"].stringValue,
      date: raw["date"].stringValue, rating: Int(raw["rating"].intValue),
      trackNumber: Int(raw["track_number"].intValue))
  }
}

/// The part of tkq-1 a phone can answer from its downloads alone: ratings,
/// the text of title, artist, album and date, years, AND / OR / NOT and
/// parentheses. Anything else -- listening history, days since added, a
/// SORT BY, formatting expressions -- is refused, never guessed at.
public indirect enum LocalQuery: Sendable {
  case all
  case not(LocalQuery)
  case and(LocalQuery, LocalQuery)
  case or(LocalQuery, LocalQuery)
  case compare(field: String, operation: String, value: String)

  public struct Unsupported: Error, Equatable, LocalizedError {
    public let reason: String
    public var errorDescription: String? { reason }
  }

  static let fields: [String: String] = [
    "rating": "rating", "title": "title", "artist": "artist", "albumartist": "artist",
    "album": "album", "date": "date", "year": "date", "tracknumber": "tracknumber",
  ]

  public static func parse(_ source: String) throws -> LocalQuery {
    var parser = Parser(tokens: try tokenize(source))
    let query = try parser.expression()
    guard parser.done else {
      throw Unsupported(reason: "Uses “\(parser.rest)”, which needs the server")
    }
    return query
  }

  public func matches(_ track: LocalTrackFacts) -> Bool {
    switch self {
    case .all: return true
    case .not(let inner): return !inner.matches(track)
    case .and(let left, let right): return left.matches(track) && right.matches(track)
    case .or(let left, let right): return left.matches(track) || right.matches(track)
    case .compare(let field, let operation, let value):
      if field == "rating" || field == "tracknumber" || (field == "date" && Int(value) != nil
        && ["GREATER", "LESS", "EQUAL"].contains(operation))
      {
        let have: Int
        switch field {
        case "rating": have = track.rating
        case "tracknumber": have = track.trackNumber
        default: have = Int(track.date.prefix(4)) ?? 0
        }
        // An unrated track has no rating at all in the engine (NULL, ADR-0179):
        // no comparison matches it, only MISSING does. The phone keeps it as 0.
        let known = field != "rating" || have > 0
        let wanted = Int(value) ?? 0
        switch operation {
        case "PRESENT": return known && have > 0
        case "MISSING": return !known || have <= 0
        case "GREATER": return known && have > wanted
        case "LESS": return known && have < wanted
        case "EQUAL": return known && have == wanted
        default: return false
        }
      }
      let have: String
      switch field {
      case "title": have = track.title
      case "artist": have = track.artist
      case "album": have = track.album
      default: have = track.date
      }
      let folded = have.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      let wanted = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      switch operation {
      case "PRESENT": return !have.isEmpty
      case "MISSING": return have.isEmpty
      case "HAS": return folded.contains(wanted)
      case "IS", "EQUAL": return folded == wanted
      default: return false
      }
    }
  }

  static func tokenize(_ source: String) throws -> [String] {
    var tokens: [String] = []
    var index = source.startIndex
    while index < source.endIndex {
      let character = source[index]
      if character.isWhitespace {
        index = source.index(after: index)
      } else if character == "(" || character == ")" {
        tokens.append(String(character))
        index = source.index(after: index)
      } else if character == "\"" {
        var text = ""
        index = source.index(after: index)
        while index < source.endIndex, source[index] != "\"" {
          text.append(source[index])
          index = source.index(after: index)
        }
        guard index < source.endIndex else { throw Unsupported(reason: "An unclosed quote") }
        index = source.index(after: index)
        tokens.append("\"" + text)
      } else {
        var word = ""
        while index < source.endIndex, !source[index].isWhitespace, !"()\"".contains(source[index]) {
          word.append(source[index])
          index = source.index(after: index)
        }
        tokens.append(word)
      }
    }
    return tokens
  }

  struct Parser {
    var tokens: [String]
    var position = 0
    var done: Bool { position == tokens.count }
    var rest: String { tokens[position...].prefix(3).joined(separator: " ") }
    func peek(_ offset: Int = 0) -> String? {
      tokens.indices.contains(position + offset) ? tokens[position + offset] : nil
    }
    mutating func take() -> String? {
      defer { position += 1 }
      return peek()
    }
    mutating func expression() throws -> LocalQuery {
      var left = try conjunction()
      while peek() == "OR" {
        position += 1
        left = .or(left, try conjunction())
      }
      return left
    }
    mutating func conjunction() throws -> LocalQuery {
      var left = try unary()
      while peek() == "AND" {
        position += 1
        left = .and(left, try unary())
      }
      return left
    }
    mutating func unary() throws -> LocalQuery {
      if peek() == "NOT" {
        position += 1
        return .not(try unary())
      }
      if peek() == "(" {
        position += 1
        let inner = try expression()
        guard take() == ")" else { throw Unsupported(reason: "Unbalanced parentheses") }
        return inner
      }
      if peek() == "ALL" {
        position += 1
        return .all
      }
      return try predicate()
    }
    mutating func predicate() throws -> LocalQuery {
      guard let name = take(), !name.hasPrefix("\"") else {
        throw Unsupported(reason: "An incomplete query")
      }
      guard let field = LocalQuery.fields[name.lowercased()] else {
        let shown = name.contains("(") || name.hasPrefix("$") ? name : "the \(name) field"
        throw Unsupported(reason: "Uses \(shown), which needs the server")
      }
      guard let operation = take()?.uppercased() else { throw Unsupported(reason: "An incomplete query") }
      switch operation {
      case "PRESENT", "MISSING":
        return .compare(field: field, operation: operation, value: "")
      case "GREATER", "LESS", "EQUAL", "HAS", "IS":
        guard let value = take(), !["AND", "OR", ")"].contains(value) else {
          throw Unsupported(reason: "An incomplete query")
        }
        return .compare(
          field: field, operation: operation, value: value.hasPrefix("\"") ? String(value.dropFirst()) : value)
      default:
        throw Unsupported(reason: "Uses “\(operation)”, which needs the server")
      }
    }
  }
}

/// Chooses what a rule plays from the downloads, as the engine chooses from
/// its library: those that match, grouped by album or artist when the rule
/// groups, a number of groups and of tracks in each, at most `limit`,
/// shuffled when it shuffles.
public enum LocalSelection {
  public static func choose<Item>(
    _ rule: DynamicRule, from items: [Item], facts: (Item) -> LocalTrackFacts,
    random: inout some RandomNumberGenerator
  ) throws -> [Item] {
    let query = try LocalQuery.parse(rule.query)
    let matching = items.filter { query.matches(facts($0)) }
    let limit = rule.limit > 0 ? rule.limit : matching.count
    func inOrder(_ list: [Item]) -> [Item] {
      list.sorted {
        let a = facts($0)
        let b = facts($1)
        return (a.artist.lowercased(), a.date, a.album.lowercased(), a.trackNumber, a.title)
          < (b.artist.lowercased(), b.date, b.album.lowercased(), b.trackNumber, b.title)
      }
    }
    guard !rule.groupBy.isEmpty else {
      let picked = rule.shuffle ? Array(matching.shuffled(using: &random).prefix(limit)) : Array(inOrder(matching).prefix(limit))
      return picked
    }
    let byAlbum = rule.groupBy.contains("%album%")
    guard byAlbum || rule.groupBy.contains("%albumartist%") || rule.groupBy.contains("%artist%") else {
      throw LocalQuery.Unsupported(reason: "Groups by \(rule.groupBy), which needs the server")
    }
    var groups: [String: [Item]] = [:]
    for item in matching {
      let fact = facts(item)
      groups[byAlbum ? fact.artist + "\u{0}" + fact.album : fact.artist, default: []].append(item)
    }
    var keys = Array(groups.keys).shuffled(using: &random)
    if rule.groups > 0 { keys = Array(keys.prefix(rule.groups)) }
    var picked: [Item] = []
    for key in keys {
      var tracks = inOrder(groups[key]!)
      if rule.perGroup > 0 { tracks = Array(tracks.shuffled(using: &random).prefix(rule.perGroup)) }
      picked += tracks
    }
    picked = Array(picked.prefix(limit))
    return rule.shuffle ? picked.shuffled(using: &random) : picked
  }
}
