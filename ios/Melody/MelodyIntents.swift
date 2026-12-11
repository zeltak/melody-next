// SPDX-License-Identifier: GPL-3.0-only
import AppIntents
import Foundation
import MelodyCore

/// Siri and Shortcuts. Each action follows the mode chosen at the top of the
/// app: On this iPhone it plays and searches the downloads and never touches
/// an engine; otherwise it acts on the engine browsed. Audio intents run in
/// the app, which keeps the credentials and the player.

// MARK: Playback

struct PlayIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Play"
  static var description = IntentDescription("Resumes playback in the library selected in Melody.")
  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    let now = try await AppModel.shared.intentControl(.play)
    return .result(dialog: now.isEmpty ? "Playing." : "Playing \(now).")
  }
}

struct PauseIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Pause"
  static var description = IntentDescription("Pauses playback in the library selected in Melody.")
  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    _ = try await AppModel.shared.intentControl(.pause)
    return .result(dialog: "Paused.")
  }
}

struct PlayPauseIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Play or Pause"
  static var description = IntentDescription("Plays if paused, pauses if playing.")
  @MainActor func perform() async throws -> some IntentResult {
    try await AppModel.shared.intentToggle()
    return .result()
  }
}

struct NextTrackIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Next Track"
  static var description = IntentDescription("Skips to the next track.")
  @MainActor func perform() async throws -> some IntentResult {
    _ = try await AppModel.shared.intentControl(.next)
    return .result()
  }
}

struct PreviousTrackIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Previous Track"
  static var description = IntentDescription("Goes back to the previous track, or the start of this one.")
  @MainActor func perform() async throws -> some IntentResult {
    _ = try await AppModel.shared.intentControl(.previous)
    return .result()
  }
}

// MARK: Playlists

/// One of the engine's dynamic playlists (r5, r345, …), as kept on the phone.
struct PlaylistEntity: AppEntity {
  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playlist")
  static var defaultQuery = PlaylistQuery()
  var id: String
  var name: String
  /// Spell compact names out for voice matching without changing their identity.
  var spokenName: String? {
    let lower = name.lowercased()
    guard lower.first == "r", lower.count > 1 else { return nil }
    let words: [Character: String] = ["0": "zero", "1": "one", "2": "two", "3": "three", "4": "four",
                                    "5": "five", "6": "six", "7": "seven", "8": "eight", "9": "nine"]
    let digits = lower.dropFirst().compactMap { words[$0] }
    guard digits.count == lower.count - 1 else { return nil }
    return "R " + digits.joined(separator: " ")
  }
  var displayRepresentation: DisplayRepresentation {
    if let spokenName { return DisplayRepresentation(title: "\(name)", synonyms: ["\(spokenName)"]) }
    return DisplayRepresentation(title: "\(name)")
  }

  static var kept: [PlaylistEntity] {
    let rules = UserDefaults.standard.data(forKey: "localRules")
      .flatMap { try? JSONDecoder().decode([DynamicRule].self, from: $0) } ?? []
    return rules.map { PlaylistEntity(id: $0.id, name: $0.name) }
  }
}

struct PlaylistQuery: EntityStringQuery {
  func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
    PlaylistEntity.kept.filter { identifiers.contains($0.id) }
  }
  func entities(matching string: String) async throws -> [PlaylistEntity] {
    let wanted = Self.lookupKey(string)
    guard !wanted.isEmpty else { return [] }
    let kept = PlaylistEntity.kept
    let exact = kept.filter { Self.lookupKey($0.name) == wanted }
    return exact.isEmpty ? kept.filter { Self.lookupKey($0.name).contains(wanted) } : exact
  }
  static func lookupKey(_ text: String) -> String {
    let parts = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    let digits = ["zero": "0", "one": "1", "two": "2", "three": "3", "four": "4",
                  "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9"]
    if let first = parts.first, first == "r" || first == "are",
      parts.count > 1, parts.dropFirst().allSatisfy({ digits[$0] != nil || $0.allSatisfy(\.isNumber) }) {
      return "r" + parts.dropFirst().map { digits[$0] ?? $0 }.joined()
    }
    return parts.joined()
  }
  func suggestedEntities() async throws -> [PlaylistEntity] { PlaylistEntity.kept }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Play Playlist"
  static var description = IntentDescription(
    "Plays a dynamic playlist from your downloads or through your engine, depending on the selected library.")
  @Parameter(title: "Playlist", requestValueDialog: "Which playlist would you like to play?") var playlist: PlaylistEntity
  @Parameter(title: "Shuffle before playing", default: false) var shuffle: Bool
  static var parameterSummary: some ParameterSummary {
    Summary("Play \(\.$playlist)") { \.$shuffle }
  }
  init() {}
  init(playlist: PlaylistEntity) { self.playlist = playlist }
  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    let name = try await AppModel.shared.intentPlaylist(playlist.id, shuffle: shuffle)
    return .result(dialog: "Playing \(name).")
  }
}

/// Opens the search screen without issuing a search or changing playback.
struct OpenSearchIntent: AppIntent {
  static var title: LocalizedStringResource = "Open Search"
  static var description = IntentDescription("Opens Melody's Search tab, ready to type in the selected library.")
  static var openAppWhenRun = true
  @MainActor func perform() async throws -> some IntentResult {
    AppModel.shared.openSearch()
    return .result()
  }
}

// MARK: Music by name

struct PlayMusicIntent: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "Play Music"
  static var description = IntentDescription(
    "Finds and plays an album, artist or track by name in the selected library.")
  @Parameter(title: "Album, artist or track", requestValueDialog: "What would you like to hear?")
  var query: String
  static var parameterSummary: some ParameterSummary { Summary("Play \(\.$query)") }
  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    let found = try await AppModel.shared.intentSearch(query)
    return .result(dialog: "Playing \(found).")
  }
}

// MARK: Where

enum LibrarySource: String, AppEnum {
  case downloads, engine
  static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Library")
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .downloads: DisplayRepresentation(title: "my downloads", synonyms: ["downloads", "offline", "local library"]),
    .engine: DisplayRepresentation(title: "my engine", synonyms: ["engine", "server", "home"]),
  ]
}

struct SwitchLibraryIntent: AppIntent {
  static var title: LocalizedStringResource = "Switch Library"
  static var description = IntentDescription(
    "Switches Melody between your downloads and your music engine.")
  @Parameter(title: "Library") var source: LibrarySource
  static var parameterSummary: some ParameterSummary { Summary("Switch Melody to \(\.$source)") }
  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    let model = AppModel.shared
    model.start()
    switch source {
    case .downloads:
      model.choose(engine: AppModel.thisIPhone)
    case .engine:
      guard !model.usingCarPlay else { throw MelodyError("CarPlay plays downloaded music.") }
      guard let engine = model.sessions.first(where: { $0.id == model.lastEngineID }) ?? model.sessions.first else {
        throw MelodyError("Add your Melody engine in the app first.")
      }
      model.choose(engine: engine.id)
    }
    return .result(dialog: "Melody is on \(model.sourceName).")
  }
}

// MARK: Siri phrases

/// Phrases Siri knows without any setup. Every one names the app, as Siri
/// requires; playlists are named by their own names.
struct MelodyShortcuts: AppShortcutsProvider {
  static var shortcutTileColor: ShortcutTileColor = .blue
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: PlayPlaylistIntent(),
      phrases: [
        "Play \(\.$playlist) in \(.applicationName)", "Play \(\.$playlist) on \(.applicationName)",
        "Start \(\.$playlist) in \(.applicationName)",
        "Play \(\.$playlist) playlist in \(.applicationName)",
        "Play playlist \(\.$playlist) in \(.applicationName)",
        "Play a playlist in \(.applicationName)",
      ],
      shortTitle: "Play Playlist", systemImageName: "music.note.list")
    AppShortcut(
      intent: OpenSearchIntent(),
      phrases: ["Open search in \(.applicationName)", "Open \(.applicationName) search"],
      shortTitle: "Open Search", systemImageName: "magnifyingglass")
    AppShortcut(
      intent: PlayMusicIntent(),
      phrases: ["Search \(.applicationName)", "Play music in \(.applicationName)", "Find music in \(.applicationName)"],
      shortTitle: "Play Music", systemImageName: "magnifyingglass")
    AppShortcut(
      intent: PauseIntent(),
      phrases: ["Pause \(.applicationName)", "Stop \(.applicationName)"],
      shortTitle: "Pause", systemImageName: "pause.fill")
    AppShortcut(
      intent: PlayIntent(),
      phrases: ["Resume \(.applicationName)", "Play \(.applicationName)", "Continue \(.applicationName)"],
      shortTitle: "Play", systemImageName: "play.fill")
    AppShortcut(
      intent: NextTrackIntent(),
      phrases: ["Next track in \(.applicationName)", "Skip in \(.applicationName)", "Next song in \(.applicationName)"],
      shortTitle: "Next Track", systemImageName: "forward.end.fill")
    AppShortcut(
      intent: PreviousTrackIntent(),
      phrases: ["Previous track in \(.applicationName)", "Go back in \(.applicationName)"],
      shortTitle: "Previous Track", systemImageName: "backward.end.fill")
    AppShortcut(
      intent: SwitchLibraryIntent(),
      phrases: ["Switch \(.applicationName) to \(\.$source)", "Use \(.applicationName) on \(\.$source)"],
      shortTitle: "Switch Library", systemImageName: "arrow.left.arrow.right")
  }
}
