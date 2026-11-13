// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// A rating set on the phone, waiting to reach the engine -- the truth.
/// It remembers the rating the phone knew before (`base`): if the engine's
/// is no longer that, the track was rated elsewhere meanwhile.
public struct PendingRating: Codable, Hashable, Sendable, Identifiable {
  public var engine: String
  /// The track as the engine names it: its source path, encoded.
  public var key: String
  public var title: String
  public var rating: Int
  public var base: Int
  public var at: Date
  public var id: String { engine + "\u{0}" + key }
  public init(engine: String, key: String, title: String, rating: Int, base: Int, at: Date = Date()) {
    self.engine = engine
    self.key = key
    self.title = title
    self.rating = rating
    self.base = base
    self.at = at
  }
}

public enum RatingOutbox {
  public enum Outcome: Equatable, Sendable {
    /// Send the phone's rating.
    case send
    /// The engine already has it: nothing to send.
    case done
    /// Rated differently elsewhere since: the engine keeps its rating until
    /// the user chooses.
    case clash(server: Int)
  }

  /// What to do with a rating set on the phone, given the engine's now
  /// (0 for unrated, as the phone keeps it).
  public static func resolve(_ pending: PendingRating, server: Int) -> Outcome {
    if server == pending.rating { return .done }
    if server == pending.base { return .send }
    return .clash(server: server)
  }

  /// Rating a track again before it was sent replaces the change but keeps
  /// the rating the phone first knew, which is what the engine still has.
  public static func record(_ change: PendingRating, into list: [PendingRating]) -> [PendingRating] {
    var list = list
    if let index = list.firstIndex(where: { $0.id == change.id }) {
      var merged = change
      merged.base = list[index].base
      list[index] = merged
      if merged.rating == merged.base { list.remove(at: index) }  // back where it was: nothing to send
    } else if change.rating != change.base {
      list.append(change)
    }
    return list
  }
}
