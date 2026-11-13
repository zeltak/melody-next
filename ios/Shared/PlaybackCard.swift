// SPDX-License-Identifier: GPL-3.0-only
import ActivityKit
import AppIntents
import Foundation

struct PlaybackCard: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    var title: String
    var artist: String
    var playing: Bool
    var engine: String
    var entry: String
    var position: Double
    var duration: Double
    var updated: Date
    var artwork: String?
    // Bounded thumbnail for Live Activities without a shared App Group.
    var artworkData: Data? = nil

    var currentPosition: Double {
      min(duration, max(0, position + (playing ? Date().timeIntervalSince(updated) : 0)))
    }
    static let empty = Self(title: "Open Melody", artist: "Choose something to play",
      playing: false, engine: "", entry: "", position: 0, duration: 0, updated: .now)
  }
}

enum WidgetFiles {
  static let group = "group.org.zeltak.melody.ios"
  static let kind = "MelodyPlayback"
  static var folder: URL? {
    #if NO_APP_GROUP
    return nil
    #else
    return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    #endif
  }
  static func read() -> PlaybackCard.ContentState {
    guard let folder, let data = try? Data(contentsOf: folder.appendingPathComponent("playback.json")),
      let state = try? JSONDecoder().decode(PlaybackCard.ContentState.self, from: data)
    else { return .empty }
    return state
  }
}

enum PlaybackAction: String, AppEnum {
  case play, pause, next, previous
  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playback action")
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .play: "Play", .pause: "Pause", .next: "Next track", .previous: "Previous track",
  ]
}

/// AudioPlaybackIntent runs in the containing app, keeping credentials and
/// transport ownership out of the extension. No queue is reconstructed here.
struct PlaybackButtonIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Control Melody"
  static var isDiscoverable = false
  @Parameter(title: "Action") var action: PlaybackAction
  @Parameter(title: "Engine") var engine: String
  @Parameter(title: "Entry") var entry: String
  init() {}
  init(_ action: PlaybackAction, engine: String, entry: String) {
    self.action = action
    self.engine = engine
    self.entry = entry
  }
  @MainActor func perform() async throws -> some IntentResult {
    #if MELODY_APP
    try await AppModel.shared.controlPlayback(action, engine: engine, entry: entry)
    #endif
    return .result()
  }
}
