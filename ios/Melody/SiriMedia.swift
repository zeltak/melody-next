// SPDX-License-Identifier: GPL-3.0-only
import Intents
import MelodyCore
import UIKit

@MainActor final class MelodyAppDelegate: NSObject, UIApplicationDelegate {
  func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
    #if MELODY_CARPLAY
      if intent is INPlayMediaIntent { return SiriMediaHandler(model: .shared) }
    #endif
    return nil
  }
}

/// Native media requests use the same downloads and target identities as the
/// CarPlay browser. Siri can launch the app to handle a request in the background.
final class SiriMediaHandler: NSObject, INPlayMediaIntentHandling {
  private let model: AppModel

  init(model: AppModel) { self.model = model }

  func resolveMediaItems(for intent: INPlayMediaIntent,
    with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void)
  {
    Task { @MainActor in
      let items = await candidates(for: intent)
      if items.count > 1 {
        completion([.disambiguation(with: items)])
      } else if items.isEmpty {
        completion([hasQuery(intent) ? .unsupported() : .notRequired()])
      } else {
        completion(INPlayMediaMediaItemResolutionResult.successes(with: items))
      }
    }
  }

  func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
    Task { @MainActor in
      do {
        let items = await candidates(for: intent)
        if items.count == 1, let target = items.first.flatMap(Self.target) {
          _ = try await model.playDownloaded(target, shuffle: intent.playShuffled == true)
        } else if !hasQuery(intent) {
          _ = try await model.intentControl(.play, downloadsOnly: true)
        } else {
          throw MelodyError("Siri couldn't identify a download to play.")
        }
        completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
      } catch {
        completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
      }
    }
  }

  private func hasQuery(_ intent: INPlayMediaIntent) -> Bool {
    intent.mediaSearch != nil || intent.mediaContainer != nil || intent.mediaItems?.isEmpty == false
  }

  @MainActor func candidates(for intent: INPlayMediaIntent) async -> [INMediaItem] {
    await model.downloads.waitUntilLoaded()
    let supplied = (intent.mediaItems ?? []) + [intent.mediaContainer].compactMap { $0 }
    var seen: Set<DownloadTarget> = []
    let resolved = supplied.filter { item in
      Self.target(item).map { seen.insert($0).inserted } ?? false
    }
    if !resolved.isEmpty { return resolved }
    let search = intent.mediaSearch
    let type = search?.mediaType ?? supplied.first?.type ?? .unknown
    let kind: DownloadTarget.Kind?
    switch type {
    case .playlist: kind = .playlist
    case .album: kind = .album
    case .artist: kind = .artist
    case .song: kind = .track
    case .unknown, .music: kind = nil
    default: return []
    }
    let name = search?.mediaName?.nonempty ?? supplied.first?.title?.nonempty
      ?? (kind == .artist ? search?.artistName : nil) ?? (kind == .album ? search?.albumName : nil)
    guard let name else { return [] }
    let key = PlaylistQuery.lookupKey(name)
    let compactPlaylist = key.first == "r" && key.count > 1 && key.dropFirst().allSatisfy(\.isNumber)
      && search?.artistName == nil && search?.albumName == nil
    let library = CarPlayLibrary(albums: model.downloads.albums)
    let playlist = compactPlaylist ? library.match(name, in: model.rules, kind: .playlist) : []
    let matches = playlist.isEmpty
      ? library.match(name, in: model.rules, kind: kind, artist: search?.artistName, album: search?.albumName)
      : playlist
    return matches
      .prefix(8).compactMap { target in
        switch target {
        case .playlist(let id):
          guard let rule = model.rules.first(where: { $0.id == id }),
            (try? LocalQuery.parse(rule.query)) != nil else { return nil }
          return Self.mediaItem(target, title: rule.name, type: .playlist)
        case .album(let id):
          guard let album = library.albums.first(where: { $0.id == id }) else { return nil }
          return Self.mediaItem(target, title: album.album.title, type: .album, artist: album.album.artist)
        case .artist(let name):
          return Self.mediaItem(target, title: name, type: .artist)
        case .track(let item, _):
          guard let track = model.track(item)?.item else { return nil }
          return Self.mediaItem(target, title: track.title, type: .song, artist: track.artist)
        }
      }
  }

  static func donatePlaylist(_ id: String, name: String) {
    #if MELODY_CARPLAY
      guard INPreferences.siriAuthorizationStatus() == .authorized,
        let item = mediaItem(.playlist(id), title: name, type: .playlist) else { return }
      let intent = INPlayMediaIntent(mediaItems: nil, mediaContainer: item, playShuffled: nil,
        playbackRepeatMode: .unknown, resumePlayback: nil, playbackQueueLocation: .unknown, playbackSpeed: nil,
        mediaSearch: nil)
      let interaction = INInteraction(intent: intent, response: nil)
      interaction.identifier = "download-playlist:" + id
      interaction.donate(completion: nil)
    #endif
  }

  private static func mediaItem(_ target: DownloadTarget, title: String, type: INMediaItemType,
    artist: String? = nil) -> INMediaItem?
  {
    guard let data = try? JSONEncoder().encode(target) else { return nil }
    return INMediaItem(identifier: "melody-download:" + data.base64EncodedString(), title: title,
      type: type, artwork: nil, artist: artist)
  }

  static func target(_ item: INMediaItem) -> DownloadTarget? {
    let prefix = "melody-download:"
    guard let id = item.identifier, id.hasPrefix(prefix),
      let data = Data(base64Encoded: String(id.dropFirst(prefix.count))) else { return nil }
    return try? JSONDecoder().decode(DownloadTarget.self, from: data)
  }
}
