// SPDX-License-Identifier: GPL-3.0-only
import ActivityKit
import UIKit
import WidgetKit

enum PlaybackActivityPolicy {
  static func shouldKeep(remote: Bool, connected: Bool, status: String, entry: String) -> Bool {
    remote && connected && !entry.isEmpty && (status == "playing" || status == "paused")
  }
}

actor WidgetWriter {
  private let folder: URL?
  init(folder: URL? = WidgetFiles.folder) { self.folder = folder }
  /// ActivityKit allows 4 KiB for attributes and content together. Encode the
  /// complete candidate, including base64 expansion, rather than guessing from
  /// JPEG size. The shared Home Screen snapshot keeps its full metadata.
  func activityState(_ state: PlaybackCard.ContentState, artwork: Data?) -> PlaybackCard.ContentState {
    var result = state
    result.artworkData = nil
    // Bound unusually long tags before adding artwork; keep engine/entry exact.
    result.title = String(decoding: result.title.utf8.prefix(240), as: UTF8.self)
    result.artist = String(decoding: result.artist.utf8.prefix(240), as: UTF8.self)
    guard let artwork, let image = UIImage(data: artwork) else { return result }
    for size in [80, 64, 48, 32] {
      guard let thumbnail = image.preparingThumbnail(of: CGSize(width: size, height: size)) else { continue }
      for quality in [0.65, 0.4, 0.2] {
        result.artworkData = thumbnail.jpegData(compressionQuality: quality)
        if let encoded = try? JSONEncoder().encode(result), encoded.count <= 3800 { return result }
      }
    }
    result.artworkData = nil
    return result
  }
  func write(_ state: PlaybackCard.ContentState, artwork: Data?) throws {
    guard let folder else { return }
    if let artwork, let name = state.artwork {
      let thumbnail = UIImage(data: artwork)?.preparingThumbnail(of: CGSize(width: 180, height: 180))
      if let data = thumbnail?.jpegData(compressionQuality: 0.8) {
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
      }
    }
    try JSONEncoder().encode(state).write(to: folder.appendingPathComponent("playback.json"), options: .atomic)
    // Retain only the current cover; no listening history is shared.
    for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      where file.lastPathComponent.hasPrefix("cover-") && file.lastPathComponent != state.artwork {
      try? FileManager.default.removeItem(at: file)
    }
  }
}

@MainActor final class PlaybackSurfaces {
  private let writer = WidgetWriter()
  private var last: PlaybackCard.ContentState?
  private var lastRemote: Bool?
  private var lastStatus: String?
  private var lastConnected: Bool?
  private var lastArt: Data?
  private var work: Task<Void, Never>?
  private var revision = 0
  var problem: String?

  func update(_ state: PlaybackCard.ContentState, artwork art: Data?, remote: Bool,
    status: String, connected: Bool) {
    let meaningful = last == nil || last?.title != state.title || last?.artist != state.artist
      || last?.playing != state.playing || last?.engine != state.engine || last?.entry != state.entry
      || last?.duration != state.duration || abs((last?.currentPosition ?? 0) - state.position) > 3
      || lastArt != art || lastRemote != remote
      || lastStatus != status || lastConnected != connected
      || Date().timeIntervalSince(last?.updated ?? .distantPast) > 60
    guard meaningful else { return }
    lastRemote = remote
    lastStatus = status
    lastConnected = connected
    last = state
    lastArt = art
    revision += 1
    let version = revision
    work?.cancel()
    var state = state
    state.artwork = art == nil ? nil : "cover-" + UUID().uuidString + ".jpg"
    work = Task {
      do {
        let keepActivity = PlaybackActivityPolicy.shouldKeep(remote: remote, connected: connected,
          status: status, entry: state.entry)
        // Cleanup must not depend on artwork or shared-widget storage succeeding.
        if !keepActivity {
          for activity in Activity<PlaybackCard>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        try Task.checkCancellation()
        guard version == revision else { return }
        try await writer.write(state, artwork: art)
        try Task.checkCancellation()
        #if !NO_APP_GROUP
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetFiles.kind)
        #endif
        guard version == revision else { return }
        var activities = Activity<PlaybackCard>.activities
        guard keepActivity else { return }
        let activityState = await writer.activityState(state, artwork: art)
        try Task.checkCancellation()
        guard version == revision else { return }
        let content = ActivityContent(state: activityState, staleDate: .now.addingTimeInterval(90))
        // Existing activities can retain launch routing from before the Watch
        // companion was installed. Renew once per app build in the foreground.
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let buildKey = "playbackActivityBuild"
        let canCreate = state.playing && UIApplication.shared.applicationState == .active
          && ActivityAuthorizationInfo().areActivitiesEnabled
        let renew = canCreate && !build.isEmpty && UserDefaults.standard.string(forKey: buildKey) != build
        if renew {
          for activity in activities { await activity.end(nil, dismissalPolicy: .immediate) }
          try Task.checkCancellation()
          guard version == revision else { return }
          activities = []
        }
        if let activity = activities.first {
          await activity.update(content)
        } else if canCreate {
          let activity = try Activity.request(attributes: PlaybackCard(), content: content, pushType: nil)
          if !build.isEmpty { UserDefaults.standard.set(build, forKey: buildKey) }
          #if DEBUG
          print("Melody Live Activity: created \(activity.id) for build \(build)")
          #endif
        }
      } catch is CancellationError {
      } catch { problem = error.localizedDescription }
    }
  }

  func foreground() { last = nil }
}
