// SPDX-License-Identifier: GPL-3.0-only
import CarPlay
import MelodyCore
import Observation
import UIKit

/// Offline browsing has no engine dependency and keeps the album's original
/// track indices, including unfinished downloads. Playback is shared with iOS.
enum CarPlayLibrary {
  static func albums(_ albums: [KeptAlbum]) -> [KeptAlbum] {
    albums.filter { $0.tracks.contains(where: \.ready) }.sorted {
      let left = $0.album.artist + "\u{0}" + $0.album.title
      let right = $1.album.artist + "\u{0}" + $1.album.title
      let order = left.localizedStandardCompare(right)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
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

@MainActor final class CarPlayBrowser {
  private weak var controller: CPInterfaceController?
  private let model: AppModel
  private var connected = false
  private var selection: Task<Void, Never>?
  private var downloads: CPListTemplate?
  private var tracks: CPListTemplate?
  private var selectedAlbum: String?
  private var albumOffset = 0
  private var trackOffset = 0
  private var lastProblem: String?
  private var pageSize: Int { max(1, min(50, CPListTemplate.maximumItemCount - 1)) }

  init(controller: CPInterfaceController, model: AppModel) {
    self.controller = controller
    self.model = model
  }
  func connect() {
    connected = true
    lastProblem = model.problem
    model.start()
    let root = CPListTemplate(title: "Melody · Downloads", sections: [])
    root.emptyViewTitleVariants = ["No downloaded albums"]
    root.emptyViewSubtitleVariants = ["Keep albums offline in Melody on your iPhone before your trip."]
    root.trailingNavigationBarButtons = [nowPlayingButton()]
    downloads = root
    refresh()
    controller?.setRootTemplate(root, animated: false) { [weak self] _, error in
      if let error { self?.model.problem = error.localizedDescription }
    }
    observe()
  }
  func disconnect() {
    connected = false
    selection?.cancel()
    selection = nil
    controller = nil
    downloads = nil
    tracks = nil
  }
  private func observe() {
    guard connected else { return }
    withObservationTracking {
      _ = model.downloads.albums
      _ = model.offlineIndex
      _ = model.offlineAlbum?.id
      _ = model.speaker.owner
      _ = model.speaker.isPlaying
      _ = model.problem
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.connected else { return }
        if self.model.problem != self.lastProblem {
          self.lastProblem = self.model.problem
          if let problem = self.lastProblem { self.showError(problem) }
        }
        self.refresh()
        self.observe()
      }
    }
  }
  private func nowPlayingButton() -> CPBarButton {
    CPBarButton(title: "Now Playing") { [weak self] _ in self?.showNowPlaying() }
  }
  private func refresh() {
    guard connected else { return }
    let albums = CarPlayLibrary.albums(model.downloads.albums)
    if albumOffset >= albums.count { albumOffset = 0 }
    let page = CarPlayLibrary.page(albums, offset: albumOffset, limit: pageSize)
    var rows = page.items.map { album in
      let row = CPListItem(text: album.album.title, detailText: album.album.artist,
        image: UIImage(systemName: "opticaldisc"))
      row.handler = { [weak self] _, complete in
        defer { complete() }
        self?.open(album)
      }
      return row
    }
    if let next = page.next {
      rows.append(more { [weak self] in self?.albumOffset = next; self?.refresh() })
    }
    if albumOffset > 0 {
      downloads?.leadingNavigationBarButtons = [CPBarButton(title: "First page") { [weak self] _ in
        self?.albumOffset = 0
        self?.refresh()
      }]
    } else { downloads?.leadingNavigationBarButtons = [] }
    downloads?.updateSections([CPListSection(items: rows)])
    if let id = selectedAlbum, let album = albums.first(where: { $0.id == id }) {
      refreshTracks(album)
    } else {
      tracks?.updateSections([])
      tracks?.emptyViewTitleVariants = ["Album removed"]
    }
  }
  private func open(_ album: KeptAlbum) {
    selectedAlbum = album.id
    trackOffset = 0
    let template = CPListTemplate(title: album.album.title, sections: [])
    template.trailingNavigationBarButtons = [nowPlayingButton()]
    tracks = template
    refreshTracks(album)
    push(template)
  }
  private func refreshTracks(_ album: KeptAlbum) {
    if trackOffset >= album.tracks.count { trackOffset = 0 }
    let page = CarPlayLibrary.page(Array(album.tracks.enumerated()), offset: trackOffset, limit: pageSize)
    var rows = page.items.map { index, track in
      let row = CPListItem(text: track.item.title,
        detailText: track.ready ? track.item.artist : "Download not finished")
      row.isEnabled = track.ready
      row.isPlaying = model.offline && model.offlineAlbum?.id == album.id && model.offlineIndex == index
      row.handler = { [weak self] _, complete in
        guard let self else { complete(); return }
        self.selection?.cancel()
        self.selection = Task { @MainActor [weak self] in
          defer { complete() }
          guard let self, self.connected else { return }
          do {
            try await self.model.startOffline(album, index: index)
            try Task.checkCancellation()
            if self.connected { self.showNowPlaying() }
          } catch is CancellationError {
          } catch { self.showError(error.localizedDescription) }
        }
      }
      return row
    }
    if let next = page.next {
      rows.append(more { [weak self] in
        self?.trackOffset = next
        self?.refreshTracks(album)
      })
    }
    tracks?.leadingNavigationBarButtons = trackOffset == 0 ? [] : [
      CPBarButton(title: "First page") { [weak self] _ in
        self?.trackOffset = 0
        self?.refreshTracks(album)
      },
    ]
    tracks?.updateSections([CPListSection(items: rows)])
  }
  private func more(_ action: @escaping () -> Void) -> CPListItem {
    let row = CPListItem(text: "More…", detailText: nil)
    row.handler = { _, complete in action(); complete() }
    return row
  }
  private func showNowPlaying() {
    guard model.offline || (model.speaker.owner != nil && model.speaker.owner == model.followed?.id) else {
      showError("Select a downloaded album, or start music on this iPhone in Melody.")
      return
    }
    guard model.speaker.player.currentItem != nil else {
      showError("Choose a downloaded track to start listening.")
      return
    }
    model.updateLockScreen()
    if controller?.topTemplate !== CPNowPlayingTemplate.shared { push(CPNowPlayingTemplate.shared) }
  }
  private func push(_ template: CPTemplate) {
    controller?.pushTemplate(template, animated: true) { [weak self] _, error in
      if let error { self?.showError(error.localizedDescription) }
    }
  }
  private func showError(_ message: String) {
    guard connected, let controller else { return }
    let action = CPAlertAction(title: "OK", style: .default) { [weak controller] _ in
      controller?.dismissTemplate(animated: true, completion: { _, _ in })
    }
    controller.presentTemplate(CPAlertTemplate(titleVariants: [message], actions: [action]),
      animated: true, completion: { _, _ in })
  }
}
