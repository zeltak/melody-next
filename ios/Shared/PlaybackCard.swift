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

/// What the Home Screen widget shows beside the music: whose playback it
/// controls -- the server's, or this iPhone's own -- and where the server
/// plays. Kept apart from the Live Activity's state, which has 4 KiB.
struct WidgetControls: Codable, Equatable {
  struct Output: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var selected: Bool
    var online: Bool
  }
  var onThisIPhone: Bool
  /// The server switched to, or offered: the one browsed last.
  var serverName: String
  var hasServer: Bool
  /// The server the outputs are of, and whose playback the widget showed:
  /// an output is chosen only while both are still so.
  var outputEngine: String
  var playbackEngine: String
  var outputs: [Output]

  static let empty = Self(onThisIPhone: false, serverName: "", hasServer: false,
    outputEngine: "", playbackEngine: "", outputs: [])
  var selectedOutput: Output? { outputs.first(where: \.selected) }
  /// The output a tap on the medium widget's chip moves to: the next one
  /// online after the one playing, round to the first. On this iPhone, the
  /// server's own, to go back to it there.
  var nextOutput: Output? {
    guard !outputEngine.isEmpty else { return nil }
    let online = outputs.filter(\.online)
    if onThisIPhone { return online.first(where: \.selected) ?? online.first }
    guard let current = online.firstIndex(where: \.selected) else { return online.first }
    let next = online[(current + 1) % online.count]
    return next.id == online[current].id ? nil : next
  }
}

extension WidgetFiles {
  static let controlsFile = "controls.json"
  static func readControls() -> WidgetControls {
    guard let folder, let data = try? Data(contentsOf: folder.appendingPathComponent(controlsFile)),
      let controls = try? JSONDecoder().decode(WidgetControls.self, from: data)
    else { return .empty }
    return controls
  }
}

enum PlaybackSource: String, AppEnum {
  case server, iphone
  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playback source")
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .server: "Server", .iphone: "On this iPhone",
  ]
}

/// The widget's Server | iPhone switch: which playback Melody controls, as
/// the toggle at the top of the app chooses it. Run in the app.
struct SwitchSourceIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Switch Melody's playback"
  static var isDiscoverable = false
  @Parameter(title: "Source") var source: PlaybackSource
  init() {}
  init(_ source: PlaybackSource) { self.source = source }
  @MainActor func perform() async throws -> some IntentResult {
    #if MELODY_APP
    AppModel.shared.start()
    AppModel.shared.switchSource(to: source)
    #endif
    return .result()
  }
}

/// An output chosen in the widget: the server plays there. Checked first:
/// the server and playback the widget showed must still be the current
/// ones, as for the Watch's picker. Run in the app.
struct ChooseOutputIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Choose where Melody plays"
  static var isDiscoverable = false
  @Parameter(title: "Output") var output: String
  @Parameter(title: "Server") var outputEngine: String
  @Parameter(title: "Playback") var playbackEngine: String
  init() {}
  init(_ output: String, outputEngine: String, playbackEngine: String) {
    self.output = output
    self.outputEngine = outputEngine
    self.playbackEngine = playbackEngine
  }
  @MainActor func perform() async throws -> some IntentResult {
    #if MELODY_APP
    try await AppModel.shared.selectWatchOutput(output, outputEngine: outputEngine,
      playbackEngine: playbackEngine)
    #endif
    return .result()
  }
}
