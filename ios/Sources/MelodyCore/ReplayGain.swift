// SPDX-License-Identifier: GPL-3.0-only
public struct AutomaticGain: Sendable {
  public enum Step: Equatable {
    case nothing
    case tell(String)
    case chosenElsewhere
  }
  private var random: Bool?
  private var told: String?
  public init() {}
  public mutating func update(state: JSON, enabled: Bool, connected: Bool) -> Step {
    guard enabled && connected else {
      random = nil
      told = nil
      return .nothing
    }
    let shuffle = state["modes"]["random"].boolValue
    let wanted = shuffle ? "track" : "album"
    let actual = state["replay_gain"]["mode"].stringValue
    if random != shuffle {
      random = shuffle
      if actual != wanted {
        told = wanted
        return .tell(wanted)
      }
      return .nothing
    }
    if actual == wanted {
      told = nil
      return .nothing
    }
    if told != nil { return .nothing }
    return .chosenElsewhere
  }
}
