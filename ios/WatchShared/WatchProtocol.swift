// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum WatchAction: String, Codable { case status, play, pause, next, volume, outputs, selectOutput }

struct PlaybackOutput: Codable, Equatable, Identifiable {
  var id: String
  var name: String
  var selected: Bool
  var online: Bool

  static func available(_ id: String, in outputs: [Self]) throws -> Self {
    guard let output = outputs.first(where: { $0.id == id }) else {
      throw WatchFailure("That output is no longer available. Refresh and choose again.")
    }
    guard output.online else { throw WatchFailure("That output is offline.") }
    return output
  }
}

struct WatchOutputEngine: Codable, Equatable {
  var id: String
  var name: String
  var connected: Bool
}

struct WatchSnapshot: Codable, Equatable {
  var title: String
  var artist: String
  var playing: Bool
  var engine: String
  var entry: String
  var volume: Int?
  var outputs: [PlaybackOutput]? = nil
  var outputEngine: WatchOutputEngine? = nil
  var updated = Date()
  static let empty = Self(title: "Melody", artist: "Open Melody on your iPhone",
    playing: false, engine: "", entry: "", volume: nil, updated: .distantPast)
  func samePlayback(as other: Self) -> Bool {
    title == other.title && artist == other.artist && playing == other.playing
      && engine == other.engine && entry == other.entry && volume == other.volume
      && outputs == other.outputs && outputEngine == other.outputEngine
  }
}

struct WatchCommand: Codable {
  var id = UUID()
  var created = Date()
  var action: WatchAction
  var engine: String
  var entry: String
  var volume: Int?
  var output: String? = nil
  var outputEngine: String? = nil
  func validate(now: Date = .now) throws {
    guard (-5...20).contains(now.timeIntervalSince(created)) else {
      throw WatchFailure("This command expired. Refresh the Watch and try again.")
    }
    let needsEntry = action != .status && action != .outputs
      && !(action == .selectOutput && outputEngine?.isEmpty == false)
    if needsEntry, engine.isEmpty || entry.isEmpty {
      throw WatchFailure("Open Melody on your iPhone and choose something to play.")
    }
    if action == .volume, volume == nil || !(0...100).contains(volume!) {
      throw WatchFailure("Volume must be between 0 and 100 percent.")
    }
    if action == .selectOutput, output?.isEmpty != false {
      throw WatchFailure("Choose an output before changing where music plays.")
    }
  }
}

struct WatchReply: Codable {
  var snapshot: WatchSnapshot
  var error: String?
}

struct WatchFailure: LocalizedError {
  var errorDescription: String? { message }
  let message: String
  init(_ message: String) { self.message = message }
}

/// Keep duplicate delivery from repeating a skip. Retain at most 64 replies
/// and allow at most four concurrent requests; no command is queued for later.
struct WatchRequestLedger {
  enum Admission { case new, busy, cached(Data) }
  private var inFlight: Set<UUID> = []
  private var replies: [UUID: Data] = [:]
  private var order: [UUID] = []
  mutating func begin(_ id: UUID) -> Admission {
    if let reply = replies[id] { return .cached(reply) }
    guard !inFlight.contains(id), inFlight.count < 4 else { return .busy }
    inFlight.insert(id)
    return .new
  }
  mutating func finish(_ id: UUID, reply: Data) {
    inFlight.remove(id)
    replies[id] = reply
    order.append(id)
    while order.count > 64 { replies.removeValue(forKey: order.removeFirst()) }
  }
}
