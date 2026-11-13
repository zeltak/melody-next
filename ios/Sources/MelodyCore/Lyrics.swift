// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The engine owns tag/container reading and LRC parsing (ADR-0276).
public struct TrackLyrics: Codable, Equatable, Sendable {
  public struct Line: Codable, Equatable, Sendable {
    public let text: String
    public let time_ms: Int64?
    public init(text: String, time_ms: Int64?) {
      self.text = text
      self.time_ms = time_ms
    }
  }
  public let source: String
  public let synced: Bool
  public let lines: [Line]

  public init(source: String, synced: Bool, lines: [Line]) {
    self.source = source
    self.synced = synced
    self.lines = lines
  }

  public init?(response: JSON) throws {
    guard !response["lyrics"].isNull else { return nil }
    self = try JSONDecoder().decode(Self.self, from: response["lyrics"].data())
  }

  public func currentLine(at seconds: Double) -> Int? {
    guard synced, seconds.isFinite else { return nil }
    return lines.indices.last { index in
      guard let time = lines[index].time_ms else { return false }
      return Double(time) <= max(0, seconds) * 1000
    }
  }
}
