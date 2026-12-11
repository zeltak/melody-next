// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MelodyCore
import Observation

struct EngineProfile: Codable, Identifiable, Equatable {
  var id = UUID().uuidString
  var name: String
  var address: String
  var engineID = ""
}

@MainActor @Observable final class EngineSession: Identifiable {
  let id: String
  var profile: EngineProfile
  var endpoint: Endpoint
  var connected = false {
    didSet { if connected != oldValue { changed?() } }
  }
  var status = "Connecting…"
  var info: JSON = [:]
  var state: JSON = [:]
  var track: JSON = [:]
  var queue: [JSON] = []
  var requests: [JSON] = []
  // A change is told: the widget and the Watch list them.
  var outputs: [JSON] = [] {
    didSet { if outputs != oldValue { changed?() } }
  }
  var lists: [JSON] = []
  var coverData: Data?
  var problem: String?
  var catalogueRevision = 0
  var automaticGain = false
  private var gainPolicy = AutomaticGain()
  var changed: (() -> Void)?
  let control = EngineTransport()
  private let pictures = EngineTransport()
  private var picturesOpen = false
  private var picturesOpening: Task<Void, Error>?
  private var task: Task<Void, Never>?
  private var listener: Task<Void, Never>?
  private var lastQueue: JSON = .null
  private var trackKey = ""
  private var generation = 0
  private var received = Date()
  let password: String
  init(profile: EngineProfile, password: String) throws {
    id = profile.id
    self.profile = profile
    self.password = password
    endpoint = try Endpoint(profile.address)
  }
  var displayName: String {
    let value = info["name"].stringValue
    return value.isEmpty ? profile.name : value
  }
  var playing: Bool { state["status"].stringValue == "playing" }
  var position: Double {
    let base = state["position_ms"].doubleValue / 1000
    let duration = state["duration_ms"].doubleValue / 1000
    return min(
      max(duration, base), base + (playing ? max(0, Date().timeIntervalSince(received)) : 0))
  }
  func start() {
    generation += 1
    let version = generation
    listener?.cancel()
    task?.cancel()
    listener = Task { [weak self, control] in
      for await message in control.messages {
        guard !Task.isCancelled, let self else { break }
        await self.event(message)
      }
    }
    task = Task { [weak self] in
      var retry = 0
      while let self, !Task.isCancelled, version == self.generation {
        do {
          self.status = retry == 0 ? "Connecting…" : "Reconnecting…"
          try await self.control.open(self.endpoint, password: self.password)
          self.info = try await self.control.call("engine.info")
          guard self.info["protocol"].intValue == 1 else {
            throw MelodyError("This engine uses an incompatible protocol.", code: "protocol")
          }
          self.lastQueue = .null
          self.trackKey = ""
          self.state = [:]
          self.connected = true
          self.status = "Connected"
          retry = 0
          self.adopt(try await self.control.call("playback.state"))
          try await self.refreshOutputs()
          try await self.refreshLists()
          while self.connected && !Task.isCancelled {
            try await Task.sleep(for: .seconds(5))
            self.adopt(try await self.control.call("playback.state", timeout: 10))
          }
        } catch {
          if Task.isCancelled { break }
          self.connected = false
          self.status = error.localizedDescription
          if let failure = error as? MelodyError,
            ["unauthorized", "protocol"].contains(failure.code)
          {
            break
          }
        }
        await self.control.disconnect()
        await self.pictures.disconnect()
        self.picturesOpen = false
        retry += 1
        try? await Task.sleep(for: .seconds(min(30, max(2, retry * 2))))
      }
    }
  }
  func stop() async {
    generation += 1
    task?.cancel()
    listener?.cancel()
    connected = false
    picturesOpening?.cancel()
    picturesOpening = nil
    picturesOpen = false
    await control.disconnect()
    await pictures.disconnect()
  }
  private func event(_ message: JSON) async {
    switch message["event"].stringValue {
    case "playback.changed": adopt(message["data"])
    case "outputs.changed": try? await refreshOutputs()
    case "catalogue.changed", "catalogue.rating_changed", "ratings.changed":
      catalogueRevision += 1
      trackKey = ""
      adopt(state)
    case "list.changed", "lists.changed": try? await refreshLists()
    case "disconnected": connected = false
    default: break
    }
  }
  func adopt(_ next: JSON) {
    guard !next["status"].isNull else { return }
    guard next["sequence"].intValue >= state["sequence"].intValue else { return }
    state = next
    received = Date()
    switch gainPolicy.update(state: next, enabled: automaticGain, connected: connected) {
    case .tell(let mode): perform("playback.set_replay_gain", ["mode": .string(mode)])
    case .chosenElsewhere: automaticGain = false
    case .nothing: break
    }
    if next["queue_revision"] != lastQueue {
      lastQueue = next["queue_revision"]
      Task { try? await self.refreshQueue() }
    }
    let key = next["entry"].stringValue + "\u{0}" + next["path"].stringValue
    if key != trackKey {
      trackKey = key
      coverData = nil
      track = [:]
      Task {
        do {
          let result = try await control.call("playback.now_playing")
          guard trackKey == key else { return }
          track = result["track"]
          if !track["path"].isNull {
            let data = try await cover(path: track["path"].stringValue, size: 600)
            if trackKey == key { coverData = data }
          }
          changed?()
        } catch { /* An engine older than level 13 still controls playback. */  }
      }
    }
    changed?()
  }
  /// Whether this engine's playback may be controlled now: not while the
  /// app is On this iPhone. Every change to its playback or outputs goes
  /// through `command`, whatever asked -- a button, the lock screen, a Live
  /// Activity, the Watch, headphones -- so this is the one place it is held.
  var playbackAllowed: () -> Bool = { true }
  static func controlsPlayback(_ method: String) -> Bool {
    method.hasPrefix("playback.") || method.hasPrefix("outputs.") || method == "dynamic.play"
  }
  @discardableResult func command(_ method: String, _ params: JSON = [:]) async throws -> JSON {
    try await command(method, params, switchingFromDownloads: false)
  }
  func selectOutput(_ output: PlaybackOutput, switchingFromDownloads: Bool = false) async throws {
    // The Watch picker can explicitly leave downloads mode after the server accepts a destination.
    _ = try await command("outputs.select", ["id": .string(output.id)],
      switchingFromDownloads: switchingFromDownloads)
  }
  private func command(_ method: String, _ params: JSON, switchingFromDownloads: Bool) async throws -> JSON {
    if Self.controlsPlayback(method), !switchingFromDownloads, !playbackAllowed() {
      throw MelodyError("Melody is On this iPhone: switch to your engine to control it.")
    }
    let response = try await control.call(method, params)
    adopt(response)
    return response
  }
  func perform(_ method: String, _ params: JSON = [:]) {
    Task { do { try await command(method, params) } catch { problem = error.localizedDescription } }
  }
  func toggle() {
    if playing {
      perform("playback.pause")
    } else if state["status"].stringValue == "paused" {
      perform("playback.resume")
    } else if let first = queue.first {
      perform("playback.play", ["entry": first["entry"]])
    }
  }
  func replayGain(_ mode: String) {
    automaticGain = mode == "automatic"
    if automaticGain {
      gainPolicy = AutomaticGain()
      adopt(state)
    } else {
      perform("playback.set_replay_gain", ["mode": .string(mode)])
    }
  }
  func refreshQueue() async throws {
    let version = generation
    let entries = try await control.call("playback.queue")["entries"].arrayValue
    let waiting = try await control.call("playback.requests")["entries"].arrayValue
    guard version == generation else { return }
    queue = entries
    requests = waiting
  }
  func refreshOutputs() async throws {
    outputs = try await control.call("outputs.list")["outputs"].arrayValue
  }
  func refreshLists() async throws {
    lists = try await control.call("list.all")["lists"].arrayValue
  }
  func query(
    kind: Int, text: String = "", artist: String? = nil, album: String? = nil, newest: Bool = false,
    offset: Int = 0
  ) async throws -> (items: [CatalogueEntry], more: Bool) {
    var params: JSON = [
      "kind": .int(kind), "text": .string(text), "newest_first": .bool(newest),
      "offset": .int(offset), "limit": 200,
    ]
    if let artist { params["artist"] = .string(artist) }
    if let album { params["album_key"] = .string(album) }
    let answer = try await control.call("catalogue.query", params)
    return (answer["entries"].arrayValue.map(CatalogueEntry.init), answer["more"].boolValue)
  }
  func albumTracks(_ album: CatalogueEntry) async throws -> [CatalogueEntry] {
    var all: [CatalogueEntry] = []
    var more = true
    while more {
      try Task.checkCancellation()
      let page = try await query(kind: 2, album: album.id, offset: all.count)
      all += page.items
      more = page.more && !page.items.isEmpty
    }
    return all
  }
  func play(_ entries: [JSON], at index: Int = 0) async throws {
    guard entries.indices.contains(index) else { return }
    try await command("playback.replace_queue", ["entries": .array(entries)])
    try await command("playback.play", ["entry": entries[index]["entry"]])
  }
  func enqueue(_ entries: [JSON], first: Bool) async throws {
    let existing = try await control.call("playback.requests")["entries"].arrayValue.map {
      $0["entry"]
    }
    try await command("playback.enqueue", ["entries": .array(entries)])
    let added = entries.map { $0["entry"] }
    try await command(
      "playback.set_requests", ["entries": .array(first ? added + existing : existing + added)])
    try await refreshQueue()
  }
  func cover(album: String? = nil, path: String? = nil, size: Int = 300) async throws -> Data? {
    if !picturesOpen {
      if picturesOpening == nil {
        picturesOpening = Task {
          try await self.pictures.open(self.endpoint, password: self.password)
        }
      }
      do {
        try await picturesOpening!.value
        picturesOpen = true
        picturesOpening = nil
      } catch {
        picturesOpening = nil
        throw error
      }
    }
    var params: JSON = ["size": .int(size)]
    if let album { params["album_key"] = .string(album) }
    if let path { params["path"] = .string(path) }
    do {
      let result = try await pictures.call("catalogue.artwork", params, timeout: 40)
      return Data(base64Encoded: result["image"].stringValue)
    } catch {
      picturesOpen = false
      throw error
    }
  }
}
