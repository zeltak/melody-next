// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import WatchConnectivity

@MainActor final class WatchPhoneBridge: NSObject, WCSessionDelegate {
  private weak var model: AppModel?
  private var ledger = WatchRequestLedger()
  private var last: WatchSnapshot?
  private var started = false
  private var lastConnectionStatus: String?
  init(model: AppModel) { self.model = model }
  func start() {
    guard !started, WCSession.isSupported() else { return }
    started = true
    WCSession.default.delegate = self
    WCSession.default.activate()
  }
  func publish() {
    guard WCSession.isSupported(), let model else { return }
    let session = WCSession.default
    let status: String
    if session.activationState != .activated { status = "Connecting to Watch…" }
    else if !session.isPaired { status = "No Watch paired with this iPhone" }
    else if !session.isWatchAppInstalled { status = "Watch paired · Melody Watch not installed" }
    else if session.isReachable { status = "Melody Watch connected" }
    else { status = "Melody Watch installed · not currently reachable" }
    model.watchConnectionStatus = status
    if status != lastConnectionStatus {
      lastConnectionStatus = status
      #if DEBUG
      print("Melody Watch status: \(status)")
      #endif
    }
    guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
    let snapshot = model.watchSnapshot
    guard last?.samePlayback(as: snapshot) != true,
      let data = try? JSONEncoder().encode(snapshot) else { return }
    do {
      try session.updateApplicationContext(["snapshot": data])
      last = snapshot
    } catch { /* A status request can recover the latest state on reconnect. */ }
  }
  nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?) {
    Task { @MainActor [weak self] in self?.last = nil; self?.publish() }
  }
  nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
  nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
  nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
    Task { @MainActor [weak self] in self?.last = nil; self?.publish() }
  }
  nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
    Task { @MainActor [weak self] in self?.publish() }
  }
  nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void) {
    guard let data = message["command"] as? Data, data.count <= 16_384 else {
      replyHandler(["error": "Invalid Watch request."])
      return
    }
    Task { @MainActor [weak self] in
      guard let self, let model = self.model else { replyHandler(["error": "Open Melody on your iPhone."]); return }
      do {
        let command = try JSONDecoder().decode(WatchCommand.self, from: data)
        switch self.ledger.begin(command.id) {
        case .cached(let reply): replyHandler(["reply": reply]); return
        case .busy: replyHandler(["error": "A Watch command is already being handled."]); return
        case .new: break
        }
        var error: String?
        do {
          try command.validate()
          model.start()
          switch command.action {
          case .status: break
          case .play: try await model.controlPlayback(.play, engine: command.engine, entry: command.entry)
          case .pause: try await model.controlPlayback(.pause, engine: command.engine, entry: command.entry)
          case .next: try await model.controlPlayback(.next, engine: command.engine, entry: command.entry)
          case .volume:
            try await model.setPlaybackVolume(command.volume!, engine: command.engine, entry: command.entry)
          case .outputs:
            try await model.refreshWatchOutputs()
          case .selectOutput:
            if let engine = command.outputEngine {
              try await model.selectWatchOutput(command.output!, outputEngine: engine, playbackEngine: command.engine)
            } else {
              try await model.selectPlaybackOutput(command.output!, engine: command.engine, entry: command.entry)
            }
          }
        } catch let failure { error = failure.localizedDescription }
        let reply = try JSONEncoder().encode(WatchReply(snapshot: model.watchSnapshot, error: error))
        self.ledger.finish(command.id, reply: reply)
        self.publish()
        replyHandler(["reply": reply])
      } catch { replyHandler(["error": error.localizedDescription]) }
    }
  }
}
