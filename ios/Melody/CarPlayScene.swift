// SPDX-License-Identifier: GPL-3.0-only
import CarPlay
import MelodyCore
import Observation
import UIKit

enum DownloadTarget: Codable, Hashable {
  enum Kind: String { case playlist, album, artist, track }
  case playlist(String)
  case album(String)
  case artist(String)
  case track(LocalItem, file: String)
}

/// A snapshot of Melody's offline library, with original track occurrences.
struct CarPlayLibrary: Sendable {
  struct Track: Sendable {
    let item: LocalItem
    let track: KeptTrack
    let albumTitle: String
    var target: DownloadTarget { .track(item, file: track.file) }
  }

  let albums: [KeptAlbum]
  init(albums: [KeptAlbum]) { self.albums = Self.albums(albums) }
  static func albums(_ albums: [KeptAlbum]) -> [KeptAlbum] {
    albums.filter { $0.tracks.contains(where: \.ready) }.sorted {
      let left = $0.album.artist + "\u{0}" + $0.album.title
      let right = $1.album.artist + "\u{0}" + $1.album.title
      let order = left.localizedStandardCompare(right)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
  }
  var artists: [String] { LocalLibrary.artists(albums) }
  func tracks(in album: KeptAlbum) -> [Track] {
    album.tracks.enumerated().map { index, track in
      Track(item: LocalItem(album: album.id, index: index), track: track, albumTitle: album.album.title)
    }
  }
  var downloadedTracks: [Track] {
    albums.flatMap { tracks(in: $0).filter(\.track.ready) }
  }

  func match(_ text: String, in rules: [DynamicRule], kind: DownloadTarget.Kind? = nil,
    artist: String? = nil, album: String? = nil) -> [DownloadTarget]
  {
    let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return [] }
    let key = PlaylistQuery.lookupKey(name)
    if (kind == nil || kind == .playlist), !key.isEmpty {
      let playlists = rules.filter { PlaylistQuery.lookupKey($0.name) == key }
      if !playlists.isEmpty { return playlists.map { .playlist($0.id) } }
    }
    func equal(_ value: String, to name: String) -> Bool {
      value.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    if kind == nil || kind == .album {
      let matching = albums.filter { entry in
        equal(entry.album.title, to: name)
          && (artist.map { equal(entry.album.artist, to: $0) } ?? true)
      }
      if !matching.isEmpty { return matching.map { .album($0.id) } }
    }
    if kind == nil || kind == .artist {
      let matching = artists.filter { equal($0, to: name) }
      if !matching.isEmpty { return matching.map(DownloadTarget.artist) }
    }
    if kind == nil || kind == .track {
      return downloadedTracks.filter { entry in
        equal(entry.track.item.title, to: name)
          && (artist.map { equal(entry.track.item.artist, to: $0) } ?? true)
          && (album.map { equal(entry.albumTitle, to: $0) } ?? true)
      }.map(\.target)
    }
    return []
  }

  static func page<T>(_ items: [T], offset: Int, limit: Int) -> (items: [T], next: Int?) {
    guard offset >= 0, offset < items.count, limit > 0 else { return ([], nil) }
    let end = offset + min(limit, items.count - offset)
    return (Array(items[offset..<end]), end < items.count ? end : nil)
  }
}

@MainActor final class CarPlaySceneDelegate: NSObject, CPTemplateApplicationSceneDelegate {
  private var browser: CarPlayBrowser?
  func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
    didConnect interfaceController: CPInterfaceController) {
    browser = CarPlayBrowser(controller: interfaceController, model: .shared)
    browser?.connect()
  }
  func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
    didDisconnectInterfaceController interfaceController: CPInterfaceController) {
    browser?.disconnect()
    browser = nil
  }
}

@MainActor final class CarPlayBrowser: NSObject, CPInterfaceControllerDelegate {
  private enum Screen {
    case library, playlists, albums, artists, tracks, artist(String), album(String)
  }

  private struct Row {
    let title: String
    var detail: String? = nil
    var icon: String? = nil
    var enabled = true
    var playing = false
    var action: Action
  }

  private enum Action {
    case browse(Screen), play(DownloadTarget), page(Int)
  }

  private final class Page {
    let screen: Screen
    var offset = 0
    init(_ screen: Screen) { self.screen = screen }
  }

  private weak var controller: CPInterfaceController?
  private let model: AppModel
  private var library = CarPlayLibrary(albums: [])
  private var allTracks: [CarPlayLibrary.Track]?
  private var trackLoad: Task<Void, Never>?
  private var libraryRevision = 0
  private var selection: Task<Void, Never>?

  init(controller: CPInterfaceController, model: AppModel) {
    self.controller = controller
    self.model = model
  }

  func connect() {
    model.carPlayConnected = true
    controller?.delegate = self
    library = CarPlayLibrary(albums: model.downloads.albums)
    let root = template(for: .library, title: "Melody")
    controller?.setRootTemplate(root, animated: false) { [weak self] _, error in
      if let error { self?.showError(error.localizedDescription) }
    }
    observeLibrary()
    observePlayback()
  }

  func disconnect() {
    model.carPlayConnected = false
    selection?.cancel()
    selection = nil
    trackLoad?.cancel()
    trackLoad = nil
    controller?.delegate = nil
    controller = nil
  }

  private func observeLibrary() {
    guard controller != nil else { return }
    withObservationTracking {
      _ = model.downloads.albums
      _ = model.rules
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.controller != nil else { return }
        self.library = CarPlayLibrary(albums: self.model.downloads.albums)
        self.libraryRevision += 1
        self.allTracks = nil
        self.refreshVisible()
        self.observeLibrary()
      }
    }
  }

  private func observePlayback() {
    guard controller != nil else { return }
    withObservationTracking {
      _ = model.offlineAlbum?.id
      _ = model.offlineIndex
      _ = model.speaker.owner
      _ = model.speaker.isPlaying
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.refreshVisible()
        self?.observePlayback()
      }
    }
  }

  func templateDidAppear(_ aTemplate: CPTemplate, animated: Bool) { refreshVisible() }

  private func refreshVisible() {
    if let template = controller?.topTemplate as? CPListTemplate { refresh(template) }
  }

  private func template(for screen: Screen, title: String) -> CPListTemplate {
    let template = CPListTemplate(title: title, sections: [])
    template.userInfo = Page(screen)
    template.emptyViewTitleVariants = ["Nothing available"]
    template.emptyViewSubtitleVariants = ["Add music to Downloads in Melody."]
    template.trailingNavigationBarButtons = [CPBarButton(title: "Now Playing") { [weak self] _ in
      self?.showNowPlaying()
    }]
    refresh(template)
    return template
  }

  private func refresh(_ template: CPListTemplate) {
    guard let page = template.userInfo as? Page else { return }
    let maxRows = CPListTemplate.maximumItemCount
    let limit = min(50, maxRows)
    guard limit > 0 else { return }
    let visible: (items: [Row], next: Int?)
    if case .tracks = page.screen {
      loadTrackList()
      template.emptyViewTitleVariants = allTracks == nil ? ["Loading Tracks…"] : ["No downloaded tracks"]
      let slice = slice(allTracks ?? [], page: page, limit: limit)
      visible = (slice.items.map(trackRow), slice.next)
    } else {
      visible = slice(rows(for: page.screen), page: page, limit: limit)
    }
    var rows = visible.items
    if let next = visible.next, limit > 1 { rows.append(Row(title: "More…", action: .page(next))) }
    if case .playlists = page.screen {
      template.emptyViewSubtitleVariants = ["Open Playlists in Melody while connected to your engine."]
    }
    template.leadingNavigationBarButtons = page.offset == 0 ? [] : [
      CPBarButton(title: "First page") { [weak self, weak template] _ in
        guard let template else { return }
        page.offset = 0
        self?.refresh(template)
      }
    ]
    template.updateSections(rows.isEmpty ? [] : [CPListSection(items: rows.map { row in
      let item = CPListItem(text: row.title, detailText: row.detail,
        image: row.icon.flatMap { UIImage(systemName: $0) })
      item.isEnabled = row.enabled
      item.isPlaying = row.playing
      if case .browse = row.action { item.accessoryType = .disclosureIndicator }
      item.handler = { [weak self, weak template] _, complete in
        guard let self, let template else { complete(); return }
        switch row.action {
        case .browse(let screen): self.push(self.template(for: screen, title: row.title)); complete()
        case .page(let offset): page.offset = offset; self.refresh(template); complete()
        case .play(let target): self.play(target, complete: complete)
        }
      }
      return item
    })])
  }

  private func loadTrackList() {
    guard allTracks == nil, trackLoad == nil else { return }
    let library = self.library
    let revision = libraryRevision
    let work = Task.detached(priority: .userInitiated) {
      library.downloadedTracks.sorted {
        let order = $0.track.item.title.localizedStandardCompare($1.track.item.title)
        if order != .orderedSame { return order == .orderedAscending }
        return ($0.item.album, $0.item.index) < ($1.item.album, $1.item.index)
      }
    }
    trackLoad = Task { [weak self] in
      let tracks = await work.value
      guard let self, !Task.isCancelled else { return }
      self.trackLoad = nil
      if self.libraryRevision == revision { self.allTracks = tracks }
      self.refreshVisible()
    }
  }

  private func slice<T>(_ items: [T], page: Page, limit: Int) -> (items: [T], next: Int?) {
    if page.offset >= items.count { page.offset = 0 }
    let count = items.count - page.offset > limit ? max(1, limit - 1) : limit
    return CarPlayLibrary.page(items, offset: page.offset, limit: count)
  }

  private func rows(for screen: Screen) -> [Row] {
    switch screen {
    case .library:
      return [
        Row(title: "Playlists", icon: "music.note.list", action: .browse(.playlists)),
        Row(title: "Artists", icon: "music.mic", action: .browse(.artists)),
        Row(title: "Albums", icon: "opticaldisc", action: .browse(.albums)),
        Row(title: "Tracks", icon: "music.note", action: .browse(.tracks)),
      ]
    case .playlists:
      return model.rules.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { rule in
        let reason: String?
        do { _ = try LocalQuery.parse(rule.query); reason = nil }
        catch { reason = error.localizedDescription }
        return Row(title: rule.name, detail: reason, icon: rule.shuffle ? "shuffle" : "music.note.list",
          enabled: reason == nil, action: .play(.playlist(rule.id)))
      }
    case .artists:
      return library.artists.map { Row(title: $0.nonempty ?? "Unknown Artist", action: .browse(.artist($0))) }
    case .albums:
      return library.albums.map(albumRow)
    case .artist(let name):
      let albums = library.albums.filter { $0.album.artist == name }
      guard !albums.isEmpty else { return [] }
      return [Row(title: "Play Artist", icon: "play.fill", action: .play(.artist(name)))] + albums.map(albumRow)
    case .album(let id):
      guard let album = library.albums.first(where: { $0.id == id }) else { return [] }
      return [Row(title: "Play Album", icon: "play.fill", action: .play(.album(id)))]
        + library.tracks(in: album).map(trackRow)
    case .tracks: return []
    }
  }

  private func albumRow(_ album: KeptAlbum) -> Row {
    Row(title: album.album.title, detail: album.album.artist, action: .browse(.album(album.id)))
  }

  private func trackRow(_ entry: CarPlayLibrary.Track) -> Row {
    Row(title: entry.track.item.title, detail: entry.track.ready ? entry.track.item.artist : "Download not finished",
      enabled: entry.track.ready,
      playing: model.offline && model.speaker.isPlaying && model.offlineAlbum?.id == entry.item.album
        && model.offlineIndex == entry.item.index,
      action: .play(entry.target))
  }

  private func play(_ target: DownloadTarget, complete: @escaping () -> Void) {
    selection?.cancel()
    selection = Task { @MainActor [weak self] in
      defer { complete() }
      guard let self, self.controller != nil else { return }
      do {
        _ = try await self.model.playDownloaded(target)
        try Task.checkCancellation()
        self.showNowPlaying()
      } catch is CancellationError {
      } catch { self.showError(error.localizedDescription) }
    }
  }

  private func showNowPlaying() {
    guard let controller else { return }
    guard model.browsingLocal, model.offline, model.speaker.player.currentItem != nil else {
      showError("Choose downloaded music to start listening.")
      return
    }
    model.updateLockScreen()
    if controller.topTemplate !== CPNowPlayingTemplate.shared { push(CPNowPlayingTemplate.shared) }
  }

  private func push(_ template: CPTemplate) {
    controller?.pushTemplate(template, animated: true) { [weak self] _, error in
      if let error { self?.showError(error.localizedDescription) }
    }
  }

  private func showError(_ message: String) {
    guard let controller else { return }
    let action = CPAlertAction(title: "OK", style: .default) { [weak controller] _ in
      controller?.dismissTemplate(animated: true, completion: { _, _ in })
    }
    controller.presentTemplate(CPAlertTemplate(titleVariants: [message], actions: [action]),
      animated: true, completion: { _, _ in })
  }
}
