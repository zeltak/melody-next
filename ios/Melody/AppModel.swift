import AVFoundation
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MediaPlayer
import MelodyCore
import Observation
import SwiftUI
import WidgetKit

@MainActor @Observable final class AppModel {
  static let shared = AppModel()
  private let surfaces = PlaybackSurfaces()
  private var started = false
  @ObservationIgnored private var watch: WatchPhoneBridge?
  var sessions: [EngineSession] = []
  var selectedID: String = ""
  var followedID: String = ""
  var problem: String?
  var watchConnectionStatus = "Checking Watch connection…"
  enum Tab: Hashable { case library, search, queue, downloads }
  var selectedTab: Tab = .library
  var searchRequest = 0
  var showSettings = false
  func openSearch() {
    showSettings = false
    showSetup = false
    showPlayer = false
    showOutputs = false
    searchRequest += 1
    selectedTab = .search
  }
  var showSetup = false
  var showPlayer = false
  var showOutputs = false
  var carPlayConnected = false
  var usingCarPlay: Bool {
    carPlayConnected || AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
  }
  var offlineIndex = 0
  var offlineAlbum: KeptAlbum?
  /// This iPhone's own queue: tracks of any downloaded album -- an album, a
  /// playlist played from the downloads -- never the server's.
  var localQueue: [LocalItem] = []
  var localPosition = 0
  var localQueueName = ""
  /// The engine's dynamic playlists, kept to be played from the downloads.
  var rules: [DynamicRule] =
    (UserDefaults.standard.data(forKey: "localRules")).flatMap { try? JSONDecoder().decode([DynamicRule].self, from: $0) } ?? []
  var ratingsUpdated = UserDefaults.standard.object(forKey: "ratingsUpdated") as? Date {
    didSet { UserDefaults.standard.set(ratingsUpdated, forKey: "ratingsUpdated") }
  }
  var updatingRatings = false
  var phoneEnabled = UserDefaults.standard.object(forKey: "phoneEnabled") as? Bool ?? true
  var phoneName = UserDefaults.standard.string(forKey: "phoneName") ?? "Melody iPhone"
  let discovery = Discovery()
  let resolver = ServiceResolver()
  let speaker = PhoneSpeaker()
  let downloads = Downloads()
  let libraryExport = LibraryExport()
  /// A cover for a track collected from the library export, from its engine
  /// when this phone is connected to it.
  func exportCover(engine: String, path: String) async -> Data? {
    guard let session = sessions.first(where: { $0.info["id"].stringValue == engine && $0.connected })
    else { return nil }
    return try? await session.cover(path: path, size: 600)
  }
  private var agents: [String: PhoneAgent] = [:]
  private var appliedPhoneName: String?
  private var appliedPhoneEnabled: Bool?
  private var offlineArtworkData: Data?
  private var artworkCache: [String: UIImage] = [:]
  private var endedObserver: NSObjectProtocol?
  private var ownsNowPlaying = false
  // What the Home Screen widget was last given beside the music.
  private var widgetControls: WidgetControls?
  private var remoteTokens: [(MPRemoteCommand, Any)] = []
  var selected: EngineSession? { sessions.first { $0.id == selectedID } ?? sessions.first }
  var followed: EngineSession? { sessions.first { $0.id == followedID } ?? selected }
  var offline: Bool { speaker.owner == "offline" }
  /// What the player shows and its buttons control: the mode chosen at the
  /// top, and only that -- this iPhone's own playback in "On this iPhone"
  /// mode, never the server's; the engine's otherwise.
  var local: Bool { browsingLocal }
  var offlineTrack: CatalogueEntry? {
    guard let album = offlineAlbum, album.tracks.indices.contains(offlineIndex) else { return nil }
    return album.tracks[offlineIndex].item
  }
  var playbackEntry: String {
    if local {
      guard let album = offlineAlbum, album.tracks.indices.contains(offlineIndex) else { return "" }
      return "offline:\(album.id):\(offlineIndex)"
    }
    return followed?.state["entry"].stringValue ?? ""
  }
  /// The downloaded track the phone holds, playing or paused; none once the
  /// phone plays something of an engine's.
  private var localTrack: CatalogueEntry? { offline || speaker.owner == nil ? offlineTrack : nil }
  var title: String {
    local
      ? localTrack?.title ?? "Nothing playing on this iPhone"
      : followed?.track["title"].stringValue.nonempty ?? "Nothing playing"
  }
  var artist: String {
    local ? localTrack?.artist ?? "" : followed?.track["artist"].stringValue ?? ""
  }
  var cover: UIImage? {
    if local {
      guard localTrack != nil, let album = offlineAlbum else { return nil }
      return artworkCache[album.id]
    }
    return followed?.coverData.flatMap(UIImage.init(data:))
  }
  var playing: Bool { local ? offline && speaker.isPlaying : followed?.playing ?? false }
  var duration: Double {
    local
      ? Double(localTrack?.duration ?? 0) / 1000
      : max(0, followed?.state["duration_ms"].doubleValue ?? 0) / 1000
  }
  var position: Double {
    if local {
      guard offline else { return 0 }
      let v = speaker.player.currentTime().seconds
      return v.isFinite ? max(0, v) : 0
    }
    return followed?.position ?? 0
  }
  init() {
    if let data = UserDefaults.standard.data(forKey: "profiles"),
      let profiles = try? JSONDecoder().decode([EngineProfile].self, from: data)
    {
      for profile in profiles {
        if let session = try? EngineSession(profile: profile, password: Passwords.read(profile.id))
        {
          sessions.append(session)
        }
      }
    }
    selectedID = UserDefaults.standard.string(forKey: "selectedEngine") ?? sessions.first?.id ?? ""
    followedID = selectedID
    speaker.localCopy = { [weak self] engine, path in
      await self?.downloads.copy(engine: engine, path: path)
    }
    speaker.transportChanged = { [weak self] in self?.updateLockScreen() }
    speaker.routeLost = { [weak self] in
      guard let self else { return }
      if self.browsingLocal {
        self.speaker.player.pause()
        self.updateLockScreen()
        return
      }
      if let owner = self.speaker.owner,
        let session = self.sessions.first(where: { $0.id == owner })
      {
        session.perform("playback.pause")
      }
    }
    endedObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in if self?.offline == true { self?.next() } }
    }
    remoteControls()
    watch = WatchPhoneBridge(model: self)
  }
  func start() {
    guard !started else { return }
    started = true
    guard !ProcessInfo.processInfo.arguments.contains("--demo") else { return }
    watch?.start()
    for session in sessions { attach(session) }
    appliedPhoneName = phoneName
    appliedPhoneEnabled = phoneEnabled
    showSetup = sessions.isEmpty
  }
  func activateWatch() { watch?.start() }
  private func attach(_ session: EngineSession) {
    session.playbackAllowed = { [weak self] in !(self?.browsingLocal ?? false) }
    session.changed = { [weak self, weak session] in
      guard let self, let session else { return }
      if session.connected && session.playing && !self.offline { self.followedID = session.id }
      // Ratings set on this iPhone go to the engine as soon as it is reached.
      if session.connected && !self.pendingRatings.isEmpty { Task { await self.syncRatings() } }
      self.updateLockScreen()
    }
    session.start()
    if phoneEnabled { startAgent(session) }
  }
  private func startAgent(_ session: EngineSession) {
    agents[session.id]?.stop()
    let agent = PhoneAgent(identity: session.id, speaker: speaker)
    agents[session.id] = agent
    agent.bitrate = discovery.metered ? 128 : 0
    agent.start(session: session, name: phoneName)
  }
  func saveProfile(name: String, address: String, password: String) throws {
    _ = try Endpoint(address)
    guard sessions.count < 8 else {
      throw MelodyError("Up to eight engines can be connected at once.")
    }
    let profile = EngineProfile(name: name.isEmpty ? address : name, address: address)
    try Passwords.save(password, id: profile.id)
    let session = try EngineSession(profile: profile, password: password)
    sessions.append(session)
    selectedID = session.id
    followedID = session.id
    persist()
    attach(session)
    showSetup = false
  }
  func removeProfile(_ session: EngineSession) {
    if speaker.owner == session.id {
      speaker.player.pause()
      speaker.player.removeAllItems()
      speaker.owner = nil
    }
    agents.removeValue(forKey: session.id)?.stop()
    Task { await session.stop() }
    sessions.removeAll { $0.id == session.id }
    Passwords.remove(session.id)
    if selectedID == session.id { selectedID = sessions.first?.id ?? "" }
    persist()
  }
  /// The library shown can be this iPhone's downloads instead of an engine.
  static let thisIPhone = "this-iphone"
  var browsingLocal: Bool { selectedID == AppModel.thisIPhone || (sessions.isEmpty && !downloads.albums.isEmpty) }
  var lastEngineID = UserDefaults.standard.string(forKey: "lastEngine") ?? "" {
    didSet { UserDefaults.standard.set(lastEngineID, forKey: "lastEngine") }
  }
  func choose(engine id: String) {
    selectedID = id
    if id != AppModel.thisIPhone {
      lastEngineID = id
      // Back to an engine: this iPhone's own playback pauses -- the player now
      // shows and controls the engine, and nothing should play unseen. Its
      // queue and place are kept for coming back.
      if offline, speaker.isPlaying { speaker.player.pause() }
    }
    persist()
    updateLockScreen()
  }
  /// One tap: between this iPhone and the engine browsed last.
  func toggleSource() {
    if browsingLocal {
      choose(engine: sessions.first { $0.id == lastEngineID }?.id ?? sessions.first?.id ?? AppModel.thisIPhone)
    } else {
      if let current = selected { lastEngineID = current.id }
      choose(engine: AppModel.thisIPhone)
    }
  }
  /// The widget's Server | iPhone switch: the same choice as the toggle.
  func switchSource(to source: PlaybackSource) {
    switch source {
    case .iphone where !browsingLocal:
      if let current = selected { lastEngineID = current.id }
      choose(engine: AppModel.thisIPhone)
    case .server where browsingLocal:
      guard let engine = sessions.first(where: { $0.id == lastEngineID }) ?? sessions.first else { return }
      choose(engine: engine.id)
    default:
      break
    }
  }
  var sourceName: String {
    browsingLocal ? "On this iPhone" : selected?.displayName ?? "Choose engine"
  }

  func persist() {
    UserDefaults.standard.set(
      try? JSONEncoder().encode(sessions.map(\.profile)), forKey: "profiles")
    UserDefaults.standard.set(selectedID, forKey: "selectedEngine")
  }
  func updatePhone() {
    UserDefaults.standard.set(phoneEnabled, forKey: "phoneEnabled")
    UserDefaults.standard.set(phoneName, forKey: "phoneName")
    guard appliedPhoneEnabled != phoneEnabled || appliedPhoneName != phoneName else { return }
    appliedPhoneEnabled = phoneEnabled
    appliedPhoneName = phoneName
    for (_, agent) in agents { agent.stop() }
    agents.removeAll()
    if !phoneEnabled && speaker.owner != "offline" {
      speaker.player.pause()
      speaker.player.removeAllItems()
      speaker.owner = nil
    }
    if phoneEnabled { for session in sessions { startAgent(session) } }
  }
  func networkChanged() { for (_, agent) in agents { agent.bitrate = discovery.metered ? 128 : 0 } }
  func foreground() {
    for session in sessions where !session.connected { session.start() }
    // This iPhone as a speaker: a connection lost while iOS held the app is
    // made again, not waited out -- the server listed it offline.
    if phoneEnabled {
      for session in sessions where agents[session.id]?.registered != true { startAgent(session) }
    }
    surfaces.foreground()
    updateLockScreen()
  }
  func run(_ operation: @escaping @MainActor () async throws -> Void) {
    Task {
      do { try await operation() } catch is CancellationError {} catch {
        problem = error.localizedDescription
      }
    }
  }
  func toggle() {
    if local {
      if offline {
        if playing { speaker.player.pause() } else { speaker.player.play() }
        updateLockScreen()
      } else if localQueue.indices.contains(localPosition) {
        // Paused or stopped here: start this iPhone's queue again. Never the server.
        playLocal(at: localPosition)
      }
    } else {
      followed?.toggle()
    }
  }
  func next() {
    if local {
      if localQueue.indices.contains(localPosition + 1) {
        playLocal(at: localPosition + 1)
      } else if offline {
        speaker.player.pause()
        updateLockScreen()
      }
    } else {
      followed?.perform("playback.next")
    }
  }
  func previous() {
    if local {
      if offline, position > 3 {
        seek(0)
      } else if localQueue.indices.contains(localPosition - 1) {
        playLocal(at: localPosition - 1)
      } else if offline {
        seek(0)
      }
    } else {
      followed?.perform("playback.previous")
    }
  }
  func seek(_ position: Double) {
    if local {
      guard offline else { return }
      speaker.player.seek(to: CMTime(seconds: max(0, position), preferredTimescale: 48000))
      updateLockScreen()
    } else {
      followed?.perform("playback.seek", ["position_ms": .integer(Int64(max(0, position) * 1000))])
    }
  }
  func play(_ items: [CatalogueEntry], session: EngineSession, index: Int = 0) {
    followedID = session.id
    if offline {
      speaker.player.pause()
      speaker.owner = nil
    }
    run { try await session.play(items.map { $0.queueEntry() }, at: index) }
  }
  func playOffline(_ album: KeptAlbum, index: Int = 0) {
    run { try await self.startOffline(album, index: index) }
  }
  /// An album from this track on: the queue is the album's downloaded tracks.
  func startOffline(_ album: KeptAlbum, index: Int = 0) async throws {
    let items = album.readyTracks
    guard let position = items.firstIndex(of: LocalItem(album: album.id, index: index)) else {
      throw MelodyError("This track has not finished downloading.")
    }
    try await startLocalQueue(items, name: album.album.title, at: position)
  }
  func startLocalQueue(_ items: [LocalItem], name: String, at position: Int = 0) async throws {
    guard items.indices.contains(position),
      let album = downloads.albums.first(where: { $0.id == items[position].album })
    else { throw MelodyError("That music is no longer available in Downloads.") }
    try await startLocal(album, index: items[position].index)
    localQueue = items
    localQueueName = name
    localPosition = position
  }
  func playLocal(at position: Int) {
    guard localQueue.indices.contains(position) else { return }
    let item = localQueue[position]
    guard let album = downloads.albums.first(where: { $0.id == item.album }) else {
      problem = "That album is no longer on this iPhone."
      return
    }
    localPosition = position
    run { try await self.startLocal(album, index: item.index) }
  }
  /// Plays a queue of downloads: a playlist, a search result.
  func playLocal(_ items: [LocalItem], name: String, at position: Int = 0) {
    guard !items.isEmpty else { return }
    localQueue = items
    localQueueName = name
    playLocal(at: position)
  }
  func removeFromLocalQueue(at offsets: IndexSet) {
    let current = localQueue.indices.contains(localPosition) ? localQueue[localPosition] : nil
    localQueue.remove(atOffsets: offsets)
    localPosition = current.flatMap { localQueue.firstIndex(of: $0) } ?? min(localPosition, max(0, localQueue.count - 1))
  }
  func clearLocalQueue() {
    if offline {
      speaker.player.pause()
      speaker.player.removeAllItems()
      speaker.owner = nil
    }
    localQueue = []
    localPosition = 0
    localQueueName = ""
    offlineAlbum = nil
    updateLockScreen()
  }
  func track(_ item: LocalItem) -> KeptTrack? {
    downloads.albums.first { $0.id == item.album }.flatMap {
      $0.tracks.indices.contains(item.index) ? $0.tracks[item.index] : nil
    }
  }

  // MARK: Dynamic playlists from the downloads

  /// Every downloaded track, as a rule sees it.
  var localItems: [(LocalItem, LocalTrackFacts)] {
    downloads.albums.flatMap { album in
      album.tracks.indices.compactMap { index -> (LocalItem, LocalTrackFacts)? in
        let track = album.tracks[index]
        guard track.ready else { return nil }
        var facts = LocalTrackFacts(track.item.raw)
        if facts.album.isEmpty { facts.album = album.album.title }
        if facts.date.isEmpty { facts.date = album.album.raw["date"].stringValue }
        return (LocalItem(album: album.id, index: index), facts)
      }
    }
  }
  func playRule(_ rule: DynamicRule) {
    run { _ = try await self.startLocalPlaylist(rule.id) }
  }
  func startLocalPlaylist(_ id: String, shuffle: Bool = false) async throws -> String {
    await downloads.waitUntilLoaded()
    guard let rule = rules.first(where: { $0.id == id }) else {
      throw MelodyError("That playlist is not saved on this iPhone.")
    }
    let items = localItems
    let picked = try await Task.detached {
      var random = SystemRandomNumberGenerator()
      var selected = try LocalSelection.choose(rule, from: items, facts: { $0.1 }, random: &random)
      if shuffle { selected.shuffle(using: &random) }
      return selected.map(\.0)
    }.value
    try Task.checkCancellation()
    guard !picked.isEmpty else {
      throw MelodyError("No track on this iPhone matches \(rule.name).")
    }
    try await startLocalQueue(picked, name: rule.name)
    SiriMediaHandler.donatePlaylist(rule.id, name: rule.name)
    return rule.name
  }
  /// The engine's rules, kept for when the phone is away from it.
  func refreshRules() async {
    guard let session = sessions.first(where: { $0.connected }) else { return }
    guard let answer = try? await session.control.call("dynamic.rules", [:], timeout: 20) else { return }
    let rules = answer["rules"].arrayValue.map(DynamicRule.init)
    guard !rules.isEmpty else { return }
    self.rules = rules
    UserDefaults.standard.set(try? JSONEncoder().encode(rules), forKey: "localRules")
    MelodyShortcuts.updateAppShortcutParameters()
  }
  /// Ratings set on this iPhone, waiting to reach their engine.
  var pendingRatings: [PendingRating] = load("pendingRatings") ?? [] {
    didSet { save(pendingRatings, "pendingRatings") }
  }
  /// Ratings changed on the phone and elsewhere since: the engine's stands
  /// until the user chooses.
  var ratingClashes: [RatingClash] = load("ratingClashes") ?? [] {
    didSet { save(ratingClashes, "ratingClashes") }
  }
  struct RatingClash: Codable, Hashable, Identifiable {
    var change: PendingRating
    var server: Int
    var id: String { change.id }
  }
  private static func load<T: Decodable>(_ key: String) -> T? {
    UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
  }
  private func save<T: Encodable>(_ value: T, _ key: String) {
    UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
  }

  /// Rates a downloaded track on this iPhone: at once here -- playlists
  /// follow it -- and on its engine at the next sync.
  func rate(_ item: LocalItem, _ rating: Int) {
    guard let albumIndex = downloads.albums.firstIndex(where: { $0.id == item.album }),
      downloads.albums[albumIndex].tracks.indices.contains(item.index)
    else { return }
    var album = downloads.albums[albumIndex]
    let track = album.tracks[item.index]
    let before = Int(track.item.raw["rating"].intValue)
    var raw = track.item.raw
    raw["rating"] = .int(rating)
    album.tracks[item.index].item = CatalogueEntry(raw)
    downloads.albums[albumIndex] = album
    Task { try? await downloads.disk.save(album) }
    pendingRatings = RatingOutbox.record(
      PendingRating(engine: album.engineID, key: track.item.id, title: track.item.title, rating: rating, base: before),
      into: pendingRatings)
    ratingClashes.removeAll { $0.change.key == track.item.id }
    Task { await syncRatings() }
  }
  func resolveClash(_ clash: RatingClash, keepMine: Bool) {
    ratingClashes.removeAll { $0.id == clash.id }
    guard keepMine else { return }
    var change = clash.change
    change.base = clash.server
    change.at = Date()
    pendingRatings = RatingOutbox.record(change, into: pendingRatings)
    if let item = localItem(engine: change.engine, key: change.key) { setLocalRating(item, change.rating) }
    Task { await syncRatings() }
  }
  private func localItem(engine: String, key: String) -> LocalItem? {
    for album in downloads.albums where album.engineID == engine {
      if let index = album.tracks.firstIndex(where: { $0.item.id == key }) { return LocalItem(album: album.id, index: index) }
    }
    return nil
  }
  private func setLocalRating(_ item: LocalItem, _ rating: Int) {
    guard let albumIndex = downloads.albums.firstIndex(where: { $0.id == item.album }) else { return }
    var album = downloads.albums[albumIndex]
    var raw = album.tracks[item.index].item.raw
    raw["rating"] = .int(rating)
    album.tracks[item.index].item = CatalogueEntry(raw)
    downloads.albums[albumIndex] = album
    Task { try? await downloads.disk.save(album) }
  }

  /// Ratings both ways with each engine the downloads came from: what was
  /// rated here is sent first (a clash, rated elsewhere meanwhile, is kept
  /// for the user), then every downloaded track takes its engine's rating --
  /// the truth -- so a track rated on the Mac moves between playlists here.
  func syncRatings(force: Bool = false) async {
    guard !updatingRatings else { return }
    let stale = ratingsUpdated.map { $0 < Date().addingTimeInterval(-6 * 3600) } ?? true
    guard force || stale || !pendingRatings.isEmpty else { return }
    let engines = Set(downloads.albums.map(\.engineID)).union(pendingRatings.map(\.engine))
    updatingRatings = true
    defer { updatingRatings = false }
    var reached = false
    for engine in engines {
      guard let session = sessions.first(where: { $0.connected && $0.info["id"].stringValue == engine }) else { continue }
      var server: [String: (rating: Int, hash: String)] = [:]
      var offset = 0
      do {
        while true {
          let page = try await session.control.call(
            "catalogue.query",
            ["kind": .int(2), "text": "", "offset": .int(offset), "limit": .int(2000),
             "fields": ["rating", "rating_hash"]],
            timeout: 60)
          let entries = page["entries"].arrayValue
          for entry in entries {
            server[entry["key"].stringValue] = (max(0, Int(entry["rating"].intValue)), entry["rating_hash"].stringValue)
          }
          offset += entries.count
          if !page["more"].boolValue || entries.isEmpty { break }
        }
      } catch {
        problem = "Ratings could not be synced: \(error.localizedDescription)"
        continue
      }
      reached = true
      // Send what was rated here.
      var unsent: Set<String> = []
      for change in pendingRatings where change.engine == engine {
        guard let current = server[change.key] else {
          pendingRatings.removeAll { $0.id == change.id }  // no longer in the library
          continue
        }
        switch RatingOutbox.resolve(change, server: current.rating) {
        case .done:
          pendingRatings.removeAll { $0.id == change.id }
        case .send:
          do {
            _ = try await session.control.call(
              "catalogue.set_rating",
              ["hash": .string(current.hash), "album": .bool(false), "rating": .int(change.rating)], timeout: 20)
            server[change.key] = (change.rating, current.hash)
            pendingRatings.removeAll { $0.id == change.id }
          } catch {
            unsent.insert(change.key)
            problem = "A rating could not be sent: \(error.localizedDescription)"
          }
        case .clash(let rating):
          ratingClashes.removeAll { $0.id == change.id }
          ratingClashes.append(RatingClash(change: change, server: rating))
          pendingRatings.removeAll { $0.id == change.id }
        }
      }
      // Then the engine's ratings everywhere, but for what is still to send.
      for (index, album) in downloads.albums.enumerated() where album.engineID == engine {
        var changed = album
        for (trackIndex, track) in album.tracks.enumerated() where !unsent.contains(track.item.id) {
          guard let current = server[track.item.id] else { continue }
          if track.item.raw["rating"].intValue != current.rating || track.item.raw["rating_hash"].stringValue != current.hash {
            var raw = track.item.raw
            raw["rating"] = .int(current.rating)
            raw["rating_hash"] = .string(current.hash)
            changed.tracks[trackIndex].item = CatalogueEntry(raw)
          }
        }
        if changed.tracks.map(\.item.raw) != album.tracks.map(\.item.raw) {
          downloads.albums[index] = changed
          try? await downloads.disk.save(changed)
        }
      }
    }
    if reached { ratingsUpdated = Date() }
  }
  // MARK: Siri and Shortcuts (MelodyIntents.swift)

  /// The engine browsed, connected -- Siri may have just launched the app.
  func connectedEngine() async throws -> EngineSession {
    start()
    guard let session = selected else { throw MelodyError("Add your Melody engine in the app first.") }
    let deadline = Date().addingTimeInterval(10)
    while (!session.connected || session.state["status"].stringValue.isEmpty) && Date() < deadline { try await Task.sleep(for: .milliseconds(150)) }
    guard session.connected, !session.state["status"].stringValue.isEmpty else { throw MelodyError("\(session.displayName) is not reachable.") }
    return session
  }
  func intentToggle() async throws {
    start()
    if !browsingLocal, !usingCarPlay { followedID = try await connectedEngine().id }
    _ = try await intentControl((!usingCarPlay || browsingLocal) && playing ? .pause : .play)
  }
  /// Await loading so Shortcuts receives missing-file and decode failures.
  private func intentLocalTrack(at position: Int) async throws {
    guard localQueue.indices.contains(position) else { return }
    let item = localQueue[position]
    guard let album = downloads.albums.first(where: { $0.id == item.album }) else {
      throw MelodyError("That album is no longer on this iPhone.")
    }
    try await startLocal(album, index: item.index)
    localPosition = position
  }
  /// Play, pause, next or previous, wherever the mode at the top says: this
  /// iPhone's own playback On this iPhone, the engine's otherwise.
  func intentControl(_ action: PlaybackAction, downloadsOnly: Bool = false) async throws -> String {
    if !downloadsOnly { start() }
    if (downloadsOnly || usingCarPlay), !browsingLocal {
      guard action == .play, offline || localQueue.indices.contains(localPosition) else {
        throw MelodyError("Choose downloaded music in Melody on CarPlay.")
      }
      choose(engine: Self.thisIPhone)
    }
    if browsingLocal {
      switch action {
      case .play:
        guard !playing else { return "Already playing" }
        guard offline || localQueue.indices.contains(localPosition) else {
          throw MelodyError("Nothing is queued on this iPhone. Ask for a playlist or some music.")
        }
        if offline { toggle() } else { try await intentLocalTrack(at: localPosition) }
      case .pause: if playing { toggle() }
      case .next:
        if localQueue.indices.contains(localPosition + 1) {
          try await intentLocalTrack(at: localPosition + 1)
        } else { next() }
      case .previous:
        if offline && position > 3 { previous() }
        else if localQueue.indices.contains(localPosition - 1) {
          try await intentLocalTrack(at: localPosition - 1)
        } else { previous() }
      }
      return title
    }
    let session = try await connectedEngine()
    followedID = session.id
    switch action {
    case .play:
      if session.playing { return "Already playing" }
      try await session.command(session.state["status"].stringValue == "paused" ? "playback.resume" : "playback.play")
    case .pause: try await session.command("playback.pause")
    case .next: try await session.command("playback.next")
    case .previous: try await session.command("playback.previous")
    }
    updateLockScreen()
    return session.track["title"].stringValue
  }
  /// A dynamic playlist: from the downloads On this iPhone, chosen and played
  /// by the engine otherwise.
  func intentPlaylist(_ id: String, shuffle: Bool = false) async throws -> String {
    start()
    guard let rule = rules.first(where: { $0.id == id }) else {
      throw MelodyError("That playlist is not known yet; open Melody connected to your engine once.")
    }
    if browsingLocal || usingCarPlay {
      return try await startLocalPlaylist(id, shuffle: shuffle)
    }
    let session = try await connectedEngine()
    followedID = session.id
    if shuffle { try await session.command("playback.set_modes", ["random": true]) }
    try await session.command("dynamic.play", ["id": .string(rule.id)])
    return rule.name
  }
  /// Music found by words: the best matching album, else the matching tracks
  /// -- in the downloads On this iPhone, in the engine's library otherwise.
  func intentSearch(_ text: String) async throws -> String {
    start()
    let words = text.lowercased().split(separator: " ").map(String.init)
    guard !words.isEmpty else { throw MelodyError("Say what to play.") }
    if usingCarPlay {
      await downloads.waitUntilLoaded()
      let library = CarPlayLibrary(albums: downloads.albums)
      guard let target = library.match(text, in: rules).first else {
        throw MelodyError("Nothing on this iPhone matches “\(text)”.")
      }
      return try await playDownloaded(target)
    }
    if browsingLocal {
      let ready = downloads.albums.filter { $0.tracks.contains(where: \.ready) }
      func matches(_ fields: [String]) -> Bool {
        let haystack = fields.joined(separator: " ").lowercased()
        return words.allSatisfy { haystack.contains($0) }
      }
      let albums = ready.filter { matches([$0.album.title, $0.album.artist]) }
      // An album named as asked first, then one of the artist asked.
      if let album = albums.first(where: { $0.album.title.lowercased() == text.lowercased() }) ?? albums.first {
        try await startOffline(album, index: album.tracks.firstIndex(where: \.ready) ?? 0)
        return album.album.title + " by " + album.album.artist
      }
      let tracks = localItems.filter { matches([$0.1.title, $0.1.artist, $0.1.album]) }
      guard let first = tracks.first else { throw MelodyError("Nothing on this iPhone matches “\(text)”.") }
      try await startLocalQueue(tracks.prefix(200).map(\.0), name: text)
      return first.1.title + " by " + first.1.artist
    }
    let session = try await connectedEngine()
    followedID = session.id
    let albums = try await session.query(kind: 1, text: text).items
    if let album = albums.first(where: { $0.title.lowercased() == text.lowercased() }) ?? albums.first {
      let tracks = try await session.albumTracks(album)
      guard !tracks.isEmpty else { throw MelodyError("\(album.title) has no tracks.") }
      try await session.play(tracks.map { $0.queueEntry() })
      return album.title + " by " + album.artist
    }
    let tracks = try await session.query(kind: 2, text: text).items
    guard let first = tracks.first else { throw MelodyError("Nothing in your library matches “\(text)”.") }
    try await session.play(tracks.map { $0.queueEntry() })
    return first.title + " by " + first.artist
  }

  func playDownloaded(_ target: DownloadTarget, shuffle: Bool = false) async throws -> String {
    await downloads.waitUntilLoaded()
    switch target {
    case .playlist(let id):
      return try await startLocalPlaylist(id, shuffle: shuffle)
    case .album(let id):
      guard let album = downloads.albums.first(where: { $0.id == id }) else {
        throw MelodyError("That album is no longer available in Downloads.")
      }
      let tracks = album.readyTracks
      try await startLocalQueue(shuffle ? tracks.shuffled() : tracks, name: album.album.title)
      return album.album.title
    case .artist(let name):
      let tracks = CarPlayLibrary.albums(downloads.albums).filter { $0.album.artist == name }
        .flatMap(\.readyTracks)
      try await startLocalQueue(shuffle ? tracks.shuffled() : tracks, name: name)
      return name
    case .track(let item, let file):
      guard let album = downloads.albums.first(where: { $0.id == item.album }),
        album.tracks.indices.contains(item.index), album.tracks[item.index].file == file else {
        throw MelodyError("That track is no longer available in Downloads.")
      }
      try await startOffline(album, index: item.index)
      return album.tracks[item.index].item.title
    }
  }

  private func startLocal(_ album: KeptAlbum, index: Int) async throws {
    guard album.tracks.indices.contains(index), album.tracks[index].ready else {
      throw MelodyError("This track has not finished downloading.")
    }
    guard let url = await downloads.disk.existing(album.id, file: album.tracks[index].file)
    else { throw MelodyError("The downloaded file is missing. Download the album again.") }
    // Playing here -- from Downloads, CarPlay, anywhere -- is On this iPhone:
    // the toggle, the player and the lock screen say so.
    let data = await downloads.cover(album)
    try Task.checkCancellation()
    try await speaker.playOffline(url)
    if !browsingLocal { choose(engine: AppModel.thisIPhone) }
    offlineAlbum = album
    offlineIndex = index
    offlineArtworkData = data
    if let data { artworkCache[album.id] = UIImage(data: data) }
    updateLockScreen()
  }
  /// Remote controls stay on the same engine and occurrence the user saw.
  func controlPlayback(_ action: PlaybackAction, engine: String, entry: String) async throws {
    guard let session = try await playbackTarget(engine: engine, entry: entry) else {
      switch action {
      case .play: if !playing { toggle() }
      case .pause: if playing { toggle() }
      case .next: next()
      case .previous: previous()
      }
      return
    }
    let method: String
    switch action {
    case .play:
      if session.playing { return }
      if session.state["status"].stringValue == "stopped" {
        try await session.command("playback.play", ["entry": .string(entry)])
        return
      }
      method = "playback.resume"
    case .pause: method = "playback.pause"
    case .next: method = "playback.next"
    case .previous: method = "playback.previous"
    }
    try await session.command(method)
    updateLockScreen()
  }
  var watchSnapshot: WatchSnapshot {
    let volume: Int?
    if local { volume = offline ? Int((speaker.player.volume * 100).rounded()) : nil }
    else if let session = followed, session.connected, !session.state["volume_percent"].isNull {
      volume = min(100, max(0, Int(session.state["volume_percent"].intValue)))
    } else { volume = nil }
    return WatchSnapshot(title: String(title.prefix(200)), artist: String(artist.prefix(200)),
      playing: playing, engine: local ? "offline" : followed?.id ?? "",
      entry: playbackEntry,
      volume: volume, outputs: outputChoices(for: watchOutputSession),
      outputEngine: watchOutputSession.map {
        WatchOutputEngine(id: $0.id, name: $0.displayName, connected: $0.connected)
      })
  }
  private var watchOutputSession: EngineSession? {
    browsingLocal ? sessions.first { $0.id == lastEngineID } ?? followed : followed
  }
  var playbackOutputs: [PlaybackOutput] { outputChoices(for: followed) }

  private func outputChoices(for session: EngineSession?) -> [PlaybackOutput] {
    (session?.outputs ?? []).map {
      PlaybackOutput(id: $0["id"].stringValue, name: $0["name"].stringValue,
        selected: $0["selected"].boolValue, online: outputAvailable($0))
    }
  }
  /// This iPhone as the server's output, as it registers there.
  var phoneOutputID: String { "agent:" + phoneName }
  /// An output that can be chosen: online -- or this iPhone itself, offline
  /// only until its connection is made again, which choosing it does.
  func outputAvailable(_ output: JSON) -> Bool {
    output["online"] != .bool(false) || (phoneEnabled && output["id"].stringValue == phoneOutputID)
  }
  /// Before this iPhone is chosen as the output: its connection, if lost,
  /// made again. The server takes the choice and plays once it is back.
  private func wakePhone(_ id: String, on session: EngineSession) {
    if id == phoneOutputID, phoneEnabled, agents[session.id]?.registered != true { startAgent(session) }
  }

  func refreshWatchOutputs() async throws {
    guard let session = watchOutputSession, session.connected else { return }
    try await session.refreshOutputs()
    updateLockScreen()
  }

  /// The widget's switch and outputs, written for it when they change: the
  /// server's outputs as the Watch is given them -- in downloads mode, the
  /// last server's, which choosing one switches to.
  var currentWidgetControls: WidgetControls {
    let server = watchOutputSession ?? sessions.first { $0.id == lastEngineID } ?? sessions.first
    return WidgetControls(onThisIPhone: browsingLocal, serverName: server?.displayName ?? "",
      hasServer: server != nil, outputEngine: watchOutputSession?.id ?? "",
      playbackEngine: browsingLocal ? "offline" : followed?.id ?? "",
      outputs: (watchOutputSession?.outputs ?? []).map {
        WidgetControls.Output(id: $0["id"].stringValue, name: $0["name"].stringValue,
          selected: $0["selected"].boolValue, online: outputAvailable($0),
          icon: $0["icon"].stringValue, local: $0["local"].boolValue)
      })
  }
  private func publishWidgetControls() {
    #if !NO_APP_GROUP
    let controls = currentWidgetControls
    guard controls != widgetControls, let folder = WidgetFiles.folder,
      let data = try? JSONEncoder().encode(controls),
      (try? data.write(to: folder.appendingPathComponent(WidgetFiles.controlsFile), options: .atomic)) != nil
    else { return }
    widgetControls = controls
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetFiles.kind)
    #endif
  }

  func selectWatchOutput(_ id: String, outputEngine: String, playbackEngine: String) async throws {
    func targetIsCurrent() -> Bool {
      watchOutputSession?.id == outputEngine
        && (browsingLocal ? "offline" : followed?.id ?? "") == playbackEngine
    }
    guard let session = watchOutputSession, session.connected, targetIsCurrent() else {
      throw MelodyError("The server changed or disconnected. Refresh and choose again.")
    }
    try await session.refreshOutputs()
    guard session.connected, targetIsCurrent() else {
      throw MelodyError("The server changed or disconnected. Refresh and choose again.")
    }
    wakePhone(id, on: session)
    try await session.selectOutput(PlaybackOutput.available(id, in: outputChoices(for: session)),
      switchingFromDownloads: browsingLocal)
    if browsingLocal, targetIsCurrent() {
      followedID = session.id
      choose(engine: session.id)
    }
    try await session.refreshOutputs()
    updateLockScreen()
  }

  func selectPlaybackOutput(_ id: String, engine: String, entry: String? = nil) async throws {
    guard !browsingLocal else { throw MelodyError("Offline music plays on this iPhone.") }
    if let entry {
      guard try await playbackTarget(engine: engine, entry: entry) != nil else {
        throw MelodyError("Offline music plays on this iPhone.")
      }
    }
    guard let session = followed, session.id == engine, session.connected else {
      throw MelodyError("The playing engine changed or disconnected. Refresh and choose again.")
    }
    try await session.refreshOutputs()
    guard followed?.id == engine else { throw MelodyError("The playing engine changed. Refresh and choose again.") }
    if let entry, browsingLocal || session.state["entry"].stringValue != entry {
      throw MelodyError("The playing track changed. Refresh and choose again.")
    }
    wakePhone(id, on: session)
    try await session.selectOutput(PlaybackOutput.available(id, in: playbackOutputs))
    try await session.refreshOutputs()
    updateLockScreen()
  }
  private func playbackTarget(engine: String, entry: String) async throws -> EngineSession? {
    start()
    if browsingLocal, engine != "offline" {
      throw MelodyError("Melody is On this iPhone: switch to your engine to control it.")
    }
    guard !entry.isEmpty else { throw MelodyError("Open Melody and choose something to play.") }
    if engine == "offline" {
      guard browsingLocal, offline, playbackEntry == entry else { throw MelodyError("The playing track changed. Open Melody to refresh.") }
      return nil
    }
    guard !browsingLocal, let session = followed, session.id == engine else {
      throw MelodyError("The playing engine changed. Open Melody to refresh.")
    }
    let deadline = Date().addingTimeInterval(10)
    while (!session.connected || session.state["status"].stringValue.isEmpty) && Date() < deadline { try await Task.sleep(for: .milliseconds(150)) }
    guard session.connected else { throw MelodyError("The engine is unavailable. Open Melody to reconnect.") }
    session.adopt(try await session.control.call("playback.state"))
    guard !browsingLocal, followed?.id == engine else {
      throw MelodyError("The playing engine changed. Open Melody to refresh.")
    }
    guard session.state["entry"].stringValue == entry else {
      throw MelodyError("The playing track changed. Open Melody to refresh.")
    }
    return session
  }
  func setPlaybackVolume(_ percent: Int, engine: String, entry: String) async throws {
    guard (0...100).contains(percent) else { throw MelodyError("Volume must be between 0 and 100 percent.") }
    if let session = try await playbackTarget(engine: engine, entry: entry) {
      try await session.command("playback.set_volume", ["percent": .int(percent)])
    } else { speaker.setOfflineVolume(percent) }
    updateLockScreen()
  }
  private func remoteControls() {
    let center = MPRemoteCommandCenter.shared()
    for command in [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
      center.nextTrackCommand, center.previousTrackCommand, center.changePlaybackPositionCommand] {
      command.isEnabled = true
    }
    for (command, action) in [
      (center.togglePlayPauseCommand, { [weak self] in self?.toggle() }),
      (center.nextTrackCommand, { [weak self] in self?.next() }),
      (center.previousTrackCommand, { [weak self] in self?.previous() }),
    ] {
      let token = command.addTarget { _ in
        Task { @MainActor in action() }
        return .success
      }
      remoteTokens.append((command, token))
    }
    remoteTokens.append(
      (
        center.playCommand,
        center.playCommand.addTarget { [weak self] _ in
          Task { @MainActor in if self?.playing == false { self?.toggle() } }
          return .success
        }
      ))
    remoteTokens.append(
      (
        center.pauseCommand,
        center.pauseCommand.addTarget { [weak self] _ in
          Task { @MainActor in if self?.playing == true { self?.toggle() } }
          return .success
        }
      ))
    remoteTokens.append(
      (
        center.changePlaybackPositionCommand,
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
          guard let event = event as? MPChangePlaybackPositionCommandEvent else {
            return .commandFailed
          }
          Task { @MainActor in self?.seek(event.positionTime) }
          return .success
        }
      ))
  }
  func updateLockScreen() {
    watch?.publish()
    publishWidgetControls()
    // As the player: the mode chosen at the top says whose playback this is.
    let mine = self.local
    let local = mine ? offline : (speaker.owner != nil && speaker.owner == followed?.id)
    let entry = playbackEntry
    let state = PlaybackCard.ContentState(title: title, artist: artist, playing: playing,
      engine: mine ? "offline" : followed?.id ?? "", entry: entry,
      position: position, duration: duration, updated: .now)
    let status = mine
      ? (offline ? (playing ? "playing" : "paused") : "stopped")
      : followed?.state["status"].stringValue ?? "stopped"
    surfaces.update(state, artwork: mine ? (offline ? offlineArtworkData : nil) : followed?.coverData, remote: !local,
      status: status, connected: followed?.connected == true)
    // Remote speakers use the Live Activity. The native audio card belongs
    // only to audio actually playing on this phone.
    guard local, !entry.isEmpty, status != "stopped" else {
      if ownsNowPlaying { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
      ownsNowPlaying = false
      return
    }
    ownsNowPlaying = true
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: artist,
      MPMediaItemPropertyAlbumTitle: mine ? offlineTrack?.album ?? "" : followed?.track["album"].stringValue ?? "",
      MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
      MPMediaItemPropertyPlaybackDuration: duration,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
      MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
    ]
    if let image = cover {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }
}
extension String { var nonempty: String? { isEmpty ? nil : self } }
