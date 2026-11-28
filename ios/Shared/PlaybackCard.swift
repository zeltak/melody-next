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
    /// The icon the server gives it, by name (ADR-0361); empty for none.
    var icon: String = ""
    var local: Bool = false
    var symbol: String { OutputSymbol.name(icon: icon, id: id, local: local) }

    init(id: String, name: String, selected: Bool, online: Bool, icon: String = "", local: Bool = false) {
      self.id = id
      self.name = name
      self.selected = selected
      self.online = online
      self.icon = icon
      self.local = local
    }
    // Written by an older build: no icon, not local.
    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      id = try values.decode(String.self, forKey: .id)
      name = try values.decode(String.self, forKey: .name)
      selected = try values.decode(Bool.self, forKey: .selected)
      online = try values.decode(Bool.self, forKey: .online)
      icon = try values.decodeIfPresent(String.self, forKey: .icon) ?? ""
      local = try values.decodeIfPresent(Bool.self, forKey: .local) ?? false
    }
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
    // Chosen: the widget's list closes, whatever came of it.
    WidgetPicker.set(open: false)
    #if MELODY_APP
    try await AppModel.shared.selectWatchOutput(output, outputEngine: outputEngine,
      playbackEngine: playbackEngine)
    #endif
    return .result()
  }
}

/// An output's picture on iOS: the server names its icon (ADR-0361) and each
/// client draws its own -- here, SF Symbols. With none chosen, one for what
/// it is: the server's own audio a computer, a phone a phone, the rest a
/// speaker.
enum OutputSymbol {
  static let symbols: [String: String] = [
    "speaker": "hifispeaker", "headphones": "headphones", "tv": "tv",
    "computer": "desktopcomputer", "laptop": "laptopcomputer", "phone": "iphone",
    "car": "car", "radio": "radio", "living-room": "sofa", "kitchen": "fork.knife",
    "bath": "bathtub", "bedroom": "bed.double", "office": "briefcase",
    "garden": "tree", "music": "music.note",
  ]
  static func name(icon: String, id: String, local: Bool) -> String {
    if let symbol = symbols[icon] { return symbol }
    if local { return "desktopcomputer" }
    return id.lowercased().contains("iphone") ? "iphone" : "hifispeaker"
  }
}

/// The medium widget's list of outputs, shown in the widget itself -- iOS
/// gives a widget no popup. Opened by its output button; closed by a choice,
/// by its close button, or by itself after a minute.
enum WidgetPicker {
  static let lasts: TimeInterval = 60
  private static let key = "widgetPickerOpened"
  private static var defaults: UserDefaults? { UserDefaults(suiteName: WidgetFiles.group) }
  static var opened: Date? {
    guard let time = defaults?.object(forKey: key) as? Date,
      Date().timeIntervalSince(time) < lasts else { return nil }
    return time
  }
  static func set(open: Bool) {
    if open { defaults?.set(Date(), forKey: key) } else { defaults?.removeObject(forKey: key) }
  }
}

/// Opens or closes the medium widget's list of outputs. Run by the widget
/// itself: nothing of the app's is needed.
struct ShowOutputsIntent: AppIntent {
  static var title: LocalizedStringResource = "Show Melody's outputs"
  static var isDiscoverable = false
  @Parameter(title: "Open") var open: Bool
  init() {}
  init(open: Bool) { self.open = open }
  func perform() async throws -> some IntentResult {
    WidgetPicker.set(open: open)
    return .result()
  }
}
