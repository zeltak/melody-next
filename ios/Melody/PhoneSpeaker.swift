import AVFoundation
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MediaPlayer
import MelodyCore
import Observation

@MainActor final class SpeakerSeat {
  var source: JSON = [:], next: JSON = [:]
  var position: Double = 0
  var instance: Int64 = 0, transitions: Int64 = 0, token: Int64 = 0, nextToken: Int64 = 0
  var percent = 100, gainMode = 0
  var preamp: Double = 0, preampWithout: Double = 0
  var loading = false, ended = false
  var failure: String?
  var loadVersion = 0, nextVersion = 0
  var nextItem: AVPlayerItem?
  var resolving: Task<Void, Never>?, preloading: Task<Void, Never>?
}

@MainActor @Observable final class PhoneSpeaker {
  let player = AVQueuePlayer()
  private var offlineVolume: Float = 1
  func setOfflineVolume(_ percent: Int) {
    offlineVolume = Float(min(100, max(0, percent))) / 100
    if owner == "offline" { player.volume = offlineVolume }
  }
  var owner: String?
  var offlinePlaying = false
  var isPlaying = false
  var localProblem: String?
  var routeLost: (() -> Void)?
  var transportChanged: (() -> Void)?
  let files = AudioFiles()
  private var seats: [String: SpeakerSeat] = [:]
  private var observation: NSKeyValueObservation?
  private var rateObservation: NSKeyValueObservation?
  private var observers: [NSObjectProtocol] = []
  var localCopy: ((String, String) async -> URL?)?
  init() {
    player.automaticallyWaitsToMinimizeStalling = true
    observation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
      Task { @MainActor in self?.transition() }
    }
    rateObservation = player.observe(\.rate, options: [.new]) { [weak self] player, _ in
      let playing = player.rate > 0
      Task { @MainActor in
        self?.isPlaying = playing
        self?.transportChanged?()
      }
    }
    observers.append(
      NotificationCenter.default.addObserver(
        forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
      ) { [weak self] note in
        Task { @MainActor in
          guard let self, let owner = self.owner, let seat = self.seats[owner],
            let item = note.object as? AVPlayerItem
          else { return }
          if seat.nextItem == nil
            && (self.player.currentItem === item || self.player.currentItem == nil)
          {
            seat.ended = true
          }
        }
      })
    observers.append(
      NotificationCenter.default.addObserver(
        forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
      ) { [weak self] note in
        if let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          kind == AVAudioSession.InterruptionType.began.rawValue
        {
          Task { @MainActor in
            self?.player.pause()
            self?.routeLost?()
          }
        }
      })
    observers.append(
      NotificationCenter.default.addObserver(
        forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
      ) { [weak self] note in
        if let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
          reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        {
          Task { @MainActor in
            self?.player.pause()
            self?.routeLost?()
          }
        }
      })
  }
  private func seat(_ owner: String) -> SpeakerSeat {
    if let value = seats[owner] { return value }
    let value = SpeakerSeat()
    seats[owner] = value
    return value
  }
  private func claim(_ identity: String) {
    if let previous = owner, previous != identity {
      seat(previous).position = finitePosition()
      seat(previous).resolving?.cancel()
      seat(previous).preloading?.cancel()
      seat(previous).loadVersion += 1
      seat(previous).nextVersion += 1
      player.pause()
      player.removeAllItems()
    }
    owner = identity
    offlinePlaying = identity == "offline"
  }
  private func activate() throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
    try session.setActive(true)
  }
  func handle(
    owner identity: String, method: String, params: JSON, endpoint: Endpoint, engineID: String
  ) throws -> JSON {
    let state = seat(identity)
    switch method {
    case "audition.load":
      let source = params["source"]
      guard !source["url"].stringValue.isEmpty else {
        throw MelodyError("The iPhone needs a stream URL.", code: "unsupported")
      }
      state.instance += 1
      state.transitions = 0
      state.token = 0
      state.nextToken = 0
      state.nextVersion += 1
      state.preloading?.cancel()
      state.next = [:]
      state.nextItem = nil
      let play = params["play"].isNull || params["play"].boolValue
      state.source = source
      state.position = max(0, params["position_ms"].doubleValue / 1000)
      if !play, let owner, owner != identity, player.rate > 0 { return [:] }
      claim(identity)
      load(identity, source: source, endpoint: endpoint, engineID: engineID, play: play)
    case "audition.queue_next":
      state.next = params["source"]
      state.nextToken = params["token"].intValue
      if owner == identity { prepareNext(identity, endpoint: endpoint, engineID: engineID) }
    case "audition.clear_next":
      state.nextVersion += 1
      state.preloading?.cancel()
      state.next = [:]
      state.nextToken = 0
      if let next = state.nextItem { player.remove(next) }
      state.nextItem = nil
    case "audition.play":
      if owner != identity || player.currentItem == nil {
        claim(identity)
        load(identity, source: state.source, endpoint: endpoint, engineID: engineID, play: true)
      } else {
        try activate()
        player.play()
      }
    case "audition.pause": if owner == identity { player.pause() }
    case "audition.stop":
      state.loadVersion += 1
      state.nextVersion += 1
      state.resolving?.cancel()
      state.preloading?.cancel()
      state.source = [:]
      state.next = [:]
      state.loading = false
      state.ended = false
      if owner == identity {
        player.pause()
        player.removeAllItems()
      }
    case "audition.seek":
      state.position = max(0, params["seconds"].doubleValue)
      if owner == identity {
        player.seek(
          to: CMTime(seconds: state.position, preferredTimescale: 48000), toleranceBefore: .zero,
          toleranceAfter: .zero)
      }
    case "audition.volume":
      state.percent = max(0, min(100, Int(params["percent"].intValue)))
      applyGain()
    case "audition.replay_gain":
      if !params["mode"].isNull { state.gainMode = max(0, min(2, Int(params["mode"].intValue))) }
      if !params["preamp_with_gain_db"].isNull {
        state.preamp = params["preamp_with_gain_db"].doubleValue
      }
      if !params["preamp_without_gain_db"].isNull {
        state.preampWithout = params["preamp_without_gain_db"].doubleValue
      }
      applyGain()
    case "audition.buffer":
      player.currentItem?.preferredForwardBufferDuration = max(
        1, params["capacity_ms"].doubleValue / 1000)
    case "audition.refresh_outputs", "audition.output": break
    default: throw MelodyError("Unsupported phone command: \(method)", code: "unsupported")
    }
    return [:]
  }
  private func sourceURL(_ source: JSON, endpoint: Endpoint, engineID: String) async throws -> URL {
    let raw = source["url"].stringValue
    if let original = URLComponents(string: raw),
      let path = original.queryItems?.first(where: { $0.name == "path" })?.value,
      let kept = await localCopy?(engineID, path)
    {
      return kept
    }
    return try endpoint.reachable(raw)
  }
  private func load(
    _ identity: String, source: JSON, endpoint: Endpoint, engineID: String, play: Bool
  ) {
    let state = seat(identity)
    state.loadVersion += 1
    let version = state.loadVersion
    state.resolving?.cancel()
    state.loading = true
    state.ended = false
    state.failure = nil
    player.pause()
    player.removeAllItems()
    state.nextItem = nil
    state.resolving = Task {
      do {
        let url = try await sourceURL(source, endpoint: endpoint, engineID: engineID)
        let playable = try await files.playable(url)
        try Task.checkCancellation()
        guard state.loadVersion == version, owner == identity else { return }
        let item = AVPlayerItem(url: playable)
        item.preferredForwardBufferDuration = 30
        player.insert(item, after: nil)
        await player.seek(to: CMTime(seconds: state.position, preferredTimescale: 48000))
        state.loading = false
        applyGain()
        if play {
          try activate()
          player.play()
        }
        if !state.next["url"].isNull {
          prepareNext(identity, endpoint: endpoint, engineID: engineID)
        }
      } catch is CancellationError {} catch {
        if state.loadVersion == version {
          state.failure = error.localizedDescription
          state.loading = false
          localProblem = error.localizedDescription
        }
      }
    }
  }
  private func prepareNext(_ identity: String, endpoint: Endpoint, engineID: String) {
    let state = seat(identity)
    state.nextVersion += 1
    let version = state.nextVersion
    let source = state.next
    state.preloading?.cancel()
    if let previous = state.nextItem { player.remove(previous) }
    state.nextItem = nil
    state.preloading = Task {
      do {
        let url = try await sourceURL(source, endpoint: endpoint, engineID: engineID)
        let playable = try await files.playable(url)
        try Task.checkCancellation()
        guard owner == identity, state.nextVersion == version, let current = player.currentItem
        else { return }
        let item = AVPlayerItem(url: playable)
        state.nextItem = item
        player.insert(item, after: current)
      } catch { /* The engine can fall back to loading the next item normally. */  }
    }
  }
  private func transition() {
    guard let owner, let state = seats[owner], let item = player.currentItem,
      item === state.nextItem
    else { return }
    state.transitions += 1
    state.token = state.nextToken
    state.source = state.next
    state.next = [:]
    state.nextToken = 0
    state.nextItem = nil
    state.position = 0
    state.ended = false
    applyGain()
  }
  private func finitePosition() -> Double {
    let value = player.currentTime().seconds
    return value.isFinite ? max(0, value) : 0
  }
  private func applyGain() {
    guard let owner, let state = seats[owner] else { return }
    let values = state.source["replay_gain"]
    let album = state.gainMode == 2
    var gain = values[album ? "album_gain_db" : "track_gain_db"]
    var peak = values[album ? "album_peak" : "track_peak"]
    if gain.isNull {
      gain = values[album ? "track_gain_db" : "album_gain_db"]
      peak = values[album ? "track_peak" : "album_peak"]
    }
    var linear =
      state.gainMode == 0
      ? 1 : pow(10, (gain.isNull ? state.preampWithout : gain.doubleValue + state.preamp) / 20)
    if state.gainMode != 0, peak.doubleValue > 0 { linear = min(linear, 1 / peak.doubleValue) }
    player.volume = Float(max(0, min(1, linear)) * Double(state.percent) / 100)
  }
  func snapshot(_ identity: String) -> JSON {
    let state = seat(identity)
    let holding = owner == identity
    let seconds = holding ? finitePosition() : state.position
    var duration = holding ? player.currentItem?.duration.seconds ?? 0 : 0
    if !duration.isFinite || duration < 0 { duration = 0 }
    let error = state.failure ?? (holding ? player.currentItem?.error?.localizedDescription : nil)
    let empty = state.source["url"].isNull
    let code =
      empty
      ? 0
      : error != nil
        ? 8
        : state.loading && holding
          ? 1
          : state.ended && holding
            ? 7
            : holding && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
              ? 3 : holding && player.rate > 0 ? 4 : 5
    var report: JSON = [
      "state": .int(code), "position_sample": .integer(Int64(seconds * 1000)),
      "end_sample": duration > 0 ? .integer(Int64(duration * 1000)) : .null,
      "format": ["sample_rate": 1000, "channels": 2, "layout": "stereo"],
      "next_armed": .bool(holding ? state.nextItem != nil : !state.next["url"].isNull),
      "chain_transitions": .integer(state.transitions),
      "playback_instance": .integer(state.instance), "occurrence_token": .integer(state.token),
      "next_occurrence_token": .integer(state.nextToken),
      "volume_percent": .int(state.percent), "replay_gain_mode": .int(state.gainMode),
      "preamp_with_gain_db": .number(state.preamp),
      "preamp_without_gain_db": .number(state.preampWithout),
      "output_available": true, "output_suspended": false, "output_target": nil,
      "default_output": nil, "devices": [], "underruns": 0,
      "configured_buffer": ["capacity_ms": 30000, "start_threshold_ms": 1000],
    ]
    if let error { report["error"] = .string(error) }
    return report
  }
  func playOffline(_ url: URL) async throws {
    claim("offline")
    let state = seat("offline")
    state.loadVersion += 1
    let version = state.loadVersion
    let playable = try await files.playable(url)
    try Task.checkCancellation()
    guard owner == "offline", state.loadVersion == version else { return }
    player.removeAllItems()
    player.insert(AVPlayerItem(url: playable), after: nil)
    player.volume = offlineVolume
    try activate()
    player.play()
  }
}

@MainActor final class PhoneAgent {
  private let wire = EngineTransport()
  private var task: Task<Void, Never>?
  private var reporter: Task<Void, Never>?
  private let speaker: PhoneSpeaker
  let identity: String
  let instance = UUID().uuidString
  var bitrate = 0
  /// Registered with its engine now: listed there as online.
  private(set) var registered = false
  init(identity: String, speaker: PhoneSpeaker) {
    self.identity = identity
    self.speaker = speaker
  }
  func start(session: EngineSession, name: String) {
    task?.cancel()
    let endpoint = session.endpoint
    task = Task {
      while !Task.isCancelled {
        do {
          try await wire.open(endpoint, password: session.password)
          let wish: JSON =
            bitrate > 0 ? ["format": "opus", "bitrate": .int(bitrate)] : ["format": "original"]
          let info = try await wire.call("engine.info")
          var params: JSON = [
            "name": .string(name), "instance": .string(instance), "files": false, "protocol": 1,
            "decodes": [
              "flac", "mp3", "aac", "alac", "opus", "pcm_s16le", "pcm_s24le", "pcm_u8", "pcm_f32le",
            ], "stream": wish,
          ]
          let holding = speaker.snapshot(identity)
          if holding["state"].intValue != 0 { params["report"] = holding }
          _ = try await wire.call("agent.register", params)
          registered = true
          reporter = Task {
            while !Task.isCancelled {
              var report = self.speaker.snapshot(self.identity)
              report["stream"] =
                self.bitrate > 0
                ? ["format": "opus", "bitrate": .int(self.bitrate)] : ["format": "original"]
              do { try await self.wire.send(["event": "audition.changed", "data": report]) } catch {
                await self.wire.invalidate()
                return
              }
              try? await Task.sleep(for: .milliseconds(report["state"].intValue == 4 ? 250 : 1000))
            }
          }
          for await request in wire.messages {
            if Task.isCancelled || request["event"].stringValue == "disconnected" { break }
            let method = request["method"].stringValue
            if method.isEmpty { continue }
            var answer: JSON = ["id": request["id"]]
            do {
              answer["result"] = try speaker.handle(
                owner: identity, method: method, params: request["params"], endpoint: endpoint,
                engineID: info["id"].stringValue)
            } catch {
              answer["error"] = [
                "code": .string((error as? MelodyError)?.code ?? "backend"),
                "message": .string(error.localizedDescription),
              ]
            }
            if !request["id"].isNull { try await wire.send(answer) }
          }
        } catch { /* Keep buffered audio playing while its engine reconnects. */  }
        registered = false
        reporter?.cancel()
        await wire.disconnect()
        if !Task.isCancelled { try? await Task.sleep(for: .seconds(2)) }
      }
    }
  }
  func stop() {
    task?.cancel()
    reporter?.cancel()
    Task { await wire.disconnect() }
  }
}
