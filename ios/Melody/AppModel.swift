import AVFoundation
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MediaPlayer
import MelodyCore
import Observation
import SwiftUI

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
  var showSetup = false
  var showPlayer = false
  var showOutputs = false
  var offlineIndex = 0
  var offlineAlbum: KeptAlbum?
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
  private var remoteTokens: [(MPRemoteCommand, Any)] = []
  var selected: EngineSession? { sessions.first { $0.id == selectedID } ?? sessions.first }
  var followed: EngineSession? { sessions.first { $0.id == followedID } ?? selected }
  var offline: Bool { speaker.owner == "offline" }
  var offlineTrack: CatalogueEntry? {
    guard let album = offlineAlbum, album.tracks.indices.contains(offlineIndex) else { return nil }
    return album.tracks[offlineIndex].item
  }
  var playbackEntry: String {
    if offline {
      guard let album = offlineAlbum, album.tracks.indices.contains(offlineIndex) else { return "" }
      return "offline:\(album.id):\(offlineIndex)"
    }
    return followed?.state["entry"].stringValue ?? ""
  }
  var title: String {
    offline
      ? offlineTrack?.title ?? "Nothing playing"
      : followed?.track["title"].stringValue.nonempty ?? "Nothing playing"
  }
  var artist: String {
    offline ? offlineTrack?.artist ?? "" : followed?.track["artist"].stringValue ?? ""
  }
  var cover: UIImage? {
    if offline, let album = offlineAlbum { return artworkCache[album.id] }
    return followed?.coverData.flatMap(UIImage.init(data:))
  }
  var playing: Bool { offline ? speaker.isPlaying : followed?.playing ?? false }
  var duration: Double {
    offline
      ? Double(offlineTrack?.duration ?? 0) / 1000
      : max(0, followed?.state["duration_ms"].doubleValue ?? 0) / 1000
  }
  var position: Double {
    if offline {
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
    session.changed = { [weak self, weak session] in
      guard let self, let session else { return }
      if session.connected && session.playing && !self.offline { self.followedID = session.id }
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
    if id != AppModel.thisIPhone { lastEngineID = id }
    persist()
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
    if offline {
      if playing { speaker.player.pause() } else { speaker.player.play() }
      updateLockScreen()
    } else {
      followed?.toggle()
    }
  }
  func next() {
    if offline, let album = offlineAlbum {
      let next = offlineIndex + 1
      if album.tracks.indices.contains(next) {
        playOffline(album, index: next)
      } else {
        speaker.player.pause()
        updateLockScreen()
      }
    } else {
      followed?.perform("playback.next")
    }
  }
  func previous() {
    if offline, let album = offlineAlbum {
      playOffline(album, index: max(0, offlineIndex - 1))
    } else {
      followed?.perform("playback.previous")
    }
  }
  func seek(_ position: Double) {
    if offline {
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
  func startOffline(_ album: KeptAlbum, index: Int = 0) async throws {
    guard album.tracks.indices.contains(index), album.tracks[index].ready else {
      throw MelodyError("This track has not finished downloading.")
    }
    guard let url = await downloads.disk.existing(album.id, file: album.tracks[index].file)
    else { throw MelodyError("The downloaded file is missing. Download the album again.") }
    let data = await downloads.disk.coverData(album.id)
    try Task.checkCancellation()
    offlineAlbum = album
    offlineIndex = index
    offlineArtworkData = data
    if let data { artworkCache[album.id] = UIImage(data: data) }
    try await speaker.playOffline(url)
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
    if offline { volume = Int((speaker.player.volume * 100).rounded()) }
    else if let session = followed, session.connected, !session.state["volume_percent"].isNull {
      volume = min(100, max(0, Int(session.state["volume_percent"].intValue)))
    } else { volume = nil }
    return WatchSnapshot(title: String(title.prefix(200)), artist: String(artist.prefix(200)),
      playing: playing, engine: offline ? "offline" : followed?.id ?? "",
      entry: playbackEntry,
      volume: volume, outputs: offline ? [] : playbackOutputs)
  }
  var playbackOutputs: [PlaybackOutput] {
    (followed?.outputs ?? []).map {
      PlaybackOutput(id: $0["id"].stringValue, name: $0["name"].stringValue,
        selected: $0["selected"].boolValue, online: $0["online"] != .bool(false))
    }
  }
  func refreshPlaybackOutputs(engine: String, entry: String) async throws {
    if offline, engine == "offline" { return }
    guard let session = try await playbackTarget(engine: engine, entry: entry) else { return }
    try await session.refreshOutputs()
    updateLockScreen()
  }
  func selectPlaybackOutput(_ id: String, engine: String, entry: String? = nil) async throws {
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
    if let entry, offline || session.state["entry"].stringValue != entry {
      throw MelodyError("The playing track changed. Refresh and choose again.")
    }
    _ = try PlaybackOutput.available(id, in: playbackOutputs)
    try await session.command("outputs.select", ["id": .string(id)])
    try await session.refreshOutputs()
    updateLockScreen()
  }
  private func playbackTarget(engine: String, entry: String) async throws -> EngineSession? {
    start()
    guard !entry.isEmpty else { throw MelodyError("Open Melody and choose something to play.") }
    if engine == "offline" {
      guard offline, playbackEntry == entry else { throw MelodyError("The playing track changed. Open Melody to refresh.") }
      return nil
    }
    guard !offline, let session = followed, session.id == engine else {
      throw MelodyError("The playing engine changed. Open Melody to refresh.")
    }
    let deadline = Date().addingTimeInterval(10)
    while !session.connected && Date() < deadline { try await Task.sleep(for: .milliseconds(150)) }
    guard session.connected else { throw MelodyError("The engine is unavailable. Open Melody to reconnect.") }
    session.adopt(try await session.control.call("playback.state"))
    guard !offline, followed?.id == engine else {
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
    let local = offline || (speaker.owner != nil && speaker.owner == followed?.id)
    let entry = playbackEntry
    let state = PlaybackCard.ContentState(title: title, artist: artist, playing: playing,
      engine: offline ? "offline" : followed?.id ?? "", entry: entry,
      position: position, duration: duration, updated: .now)
    let status = offline ? (playing ? "playing" : "paused") : followed?.state["status"].stringValue ?? "stopped"
    surfaces.update(state, artwork: offline ? offlineArtworkData : followed?.coverData, remote: !local,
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
      MPMediaItemPropertyAlbumTitle: offline ? offlineTrack?.album ?? "" : followed?.track["album"].stringValue ?? "",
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
