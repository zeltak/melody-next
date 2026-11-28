// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Observation
import WatchConnectivity

@MainActor @Observable final class WatchRemote: NSObject, WCSessionDelegate {
  var snapshot = WatchSnapshot.empty
  var reachable = false
  var busy = false
  var problem: String?
  var pendingVolume: Int?
  private var action: WatchAction?
  var adjustingVolume: Bool { pendingVolume != nil || action == .volume }
  /// Busy with something other than volume: only then are the controls
  /// held -- turning the Crown must not disable, and so unfocus, them.
  var busyControls: Bool { busy && action != .volume }
  private var active = false
  @ObservationIgnored private let session = WCSession.default
  @ObservationIgnored private var pendingID: UUID?
  @ObservationIgnored private var timeout: Task<Void, Never>?
  @ObservationIgnored private var volumeTask: Task<Void, Never>?

  override init() {
    super.init()
    session.delegate = self
    session.activate()
  }
  func setActive(_ value: Bool) {
    guard active != value else { return }
    active = value
    if value { refresh() }
    else {
      pendingVolume = nil
      volumeTask?.cancel()
      volumeTask = nil
    }
  }
  func refresh() {
    guard session.activationState == .activated else { return }
    send(.status)
  }
  func send(_ action: WatchAction, volume: Int? = nil, output: String? = nil,
    outputEngine: String? = nil, playbackEngine: String? = nil) {
    guard !busy else { return }
    reachable = session.isReachable
    guard session.activationState == .activated, reachable else {
      problem = "Open Melody on your iPhone to reconnect."
      return
    }
    let command = WatchCommand(action: action, engine: playbackEngine ?? snapshot.engine,
      entry: snapshot.entry, volume: volume, output: output, outputEngine: outputEngine)
    do {
      try command.validate()
      let data = try JSONEncoder().encode(command)
      busy = true
      self.action = action
      problem = nil
      pendingID = command.id
      // A volume step lost on the way must not hold the Crown for long: the
      // next turn sends where it is now. Anything else waits longer.
      let patience: Duration = action == .volume ? .seconds(3) : .seconds(15)
      timeout = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: patience) } catch { return }
        self?.finish(command.id, error: action == .volume ? nil
          : "The iPhone did not reply. Refresh before trying again.")
      }
      session.sendMessage(["command": data], replyHandler: { [weak self] message in
        let data = message["reply"] as? Data
        let failure = message["error"] as? String
        Task { @MainActor in
          guard let self, self.pendingID == command.id else { return }
          if let data, let reply = try? JSONDecoder().decode(WatchReply.self, from: data) {
            self.receive(reply.snapshot)
            self.finish(command.id, error: reply.error)
          } else { self.finish(command.id, error: failure ?? "The iPhone sent an invalid reply.") }
        }
      }, errorHandler: { [weak self] error in
        Task { @MainActor in self?.finish(command.id, error: error.localizedDescription) }
      })
    } catch { problem = error.localizedDescription }
  }
  func queueVolume(_ percent: Int) {
    guard active, snapshot.volume != nil, (0...100).contains(percent) else { return }
    if percent == snapshot.volume && action != .volume {
      pendingVolume = nil
      volumeTask?.cancel()
      volumeTask = nil
      return
    }
    pendingVolume = percent
    scheduleVolume()
  }
  func cancelPendingVolume() {
    pendingVolume = nil
    volumeTask?.cancel()
    volumeTask = nil
  }
  private func scheduleVolume() {
    guard active, volumeTask == nil, pendingVolume != nil else { return }
    volumeTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
      guard let self else { return }
      self.volumeTask = nil
      guard !self.busy, let volume = self.pendingVolume else { return }
      self.pendingVolume = nil
      self.send(.volume, volume: volume)
    }
  }
  private func finish(_ id: UUID, error: String?) {
    guard pendingID == id else { return }
    timeout?.cancel()
    timeout = nil
    pendingID = nil
    busy = false
    action = nil
    problem = error
    if error != nil { pendingVolume = nil }
    scheduleVolume()
  }
  private func receive(_ snapshot: WatchSnapshot) {
    if snapshot.updated >= self.snapshot.updated { self.snapshot = snapshot }
  }
  nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.reachable = session.isReachable
      if let data = session.receivedApplicationContext["snapshot"] as? Data,
        let snapshot = try? JSONDecoder().decode(WatchSnapshot.self, from: data) {
        self.receive(snapshot)
      }
      if let error { self.problem = error.localizedDescription }
      else if self.active { self.refresh() }
    }
  }
  nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.reachable = session.isReachable
      if self.active && self.reachable { self.refresh() }
    }
  }
  nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
    guard let data = applicationContext["snapshot"] as? Data,
      let snapshot = try? JSONDecoder().decode(WatchSnapshot.self, from: data) else { return }
    Task { @MainActor [weak self] in self?.receive(snapshot) }
  }
}
