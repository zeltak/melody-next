import CryptoKit
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import MelodyCore
import Observation

struct KeptTrack: Codable, Identifiable, Sendable {
  var item: CatalogueEntry
  var file: String
  var ready = false
  var id: String { item.id }
}
/// A downloaded track by where it is kept: its album and place in it.
struct LocalItem: Codable, Hashable, Sendable {
  var album: String
  var index: Int
}
struct KeptAlbum: Codable, Identifiable, Sendable {
  var id: String
  var engineID: String
  var album: CatalogueEntry
  var tracks: [KeptTrack]
  var bitrate: Int
  var readyTracks: [LocalItem] {
    tracks.indices.filter { tracks[$0].ready }.map { LocalItem(album: id, index: $0) }
  }
  var complete: Bool { !tracks.isEmpty && tracks.allSatisfy(\.ready) }
}
func digest(_ value: String) -> String {
  SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

actor DownloadDisk {
  let root: URL
  init() {
    root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Offline", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var folder = root
    var options = URLResourceValues()
    options.isExcludedFromBackup = true
    try? folder.setResourceValues(options)
  }
  func load() -> [KeptAlbum] {
    (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))?
      .compactMap {
        try? JSONDecoder().decode(
          KeptAlbum.self, from: Data(contentsOf: $0.appendingPathComponent("album.json")))
      } ?? []
  }
  func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
  func save(_ album: KeptAlbum) throws {
    let folder = folder(album.id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONEncoder().encode(album).write(
      to: folder.appendingPathComponent("album.json"), options: .atomic)
  }
  func cover(_ id: String, data: Data) throws {
    try data.write(to: folder(id).appendingPathComponent("cover"), options: .atomic)
  }
  func coverData(_ id: String) -> Data? {
    try? Data(contentsOf: folder(id).appendingPathComponent("cover"))
  }
  func remove(_ id: String) throws { try FileManager.default.removeItem(at: folder(id)) }
  /// When an album was first kept here: its folder's creation.
  func added(_ id: String) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: folder(id).path))?[.creationDate] as? Date
  }
  func publish(_ temporary: URL, album: String, file: String) throws {
    let destination = folder(album).appendingPathComponent(file)
    if FileManager.default.fileExists(atPath: destination.path) {
      try FileManager.default.removeItem(at: destination)
    }
    try FileManager.default.moveItem(at: temporary, to: destination)
  }
  func existing(_ album: String, file: String) -> URL? {
    let path = folder(album).appendingPathComponent(file)
    return FileManager.default.fileExists(atPath: path.path) ? path : nil
  }
}

@MainActor @Observable final class Downloads {
  var albums: [KeptAlbum] = []
  var downloading: String?
  var completed = 0
  var total = 0
  var problem: String?
  var wifiOnly = UserDefaults.standard.object(forKey: "downloads.wifiOnly") as? Bool ?? true {
    didSet { UserDefaults.standard.set(wifiOnly, forKey: "downloads.wifiOnly") }
  }
  var bitrate = UserDefaults.standard.object(forKey: "downloads.bitrate") as? Int ?? 192 {
    didSet { UserDefaults.standard.set(bitrate, forKey: "downloads.bitrate") }
  }
  let disk = DownloadDisk()
  private var task: Task<Void, Never>?
  private var initialLoad: Task<Void, Never>?
  init() {
    initialLoad = Task { [weak self] in
      guard let self else { return }
      self.albums = await self.disk.load()
      self.initialLoad = nil
    }
  }
  func waitUntilLoaded() async { await initialLoad?.value }
  func cancel() { task?.cancel() }
  func download(_ album: CatalogueEntry, from session: EngineSession, metered: Bool) {
    guard downloading == nil else {
      problem = "Wait for the current album or cancel it first."
      return
    }
    guard !wifiOnly || !metered else {
      problem = "Downloads are set to Wi-Fi only. You can change this in Settings."
      return
    }
    let engine = session.info["id"].stringValue
    let id = digest(engine + "\u{0}" + album.id)
    downloading = id
    completed = 0
    total = 0
    task = Task {
      defer { downloading = nil }
      do {
        let tracks = try await session.albumTracks(album)
        let old = albums.first { $0.id == id }
        var kept =
          old
          ?? KeptAlbum(
            id: id, engineID: engine, album: album,
            tracks: tracks.map { KeptTrack(item: $0, file: digest($0.id) + ".opus") },
            bitrate: bitrate)
        try await disk.save(kept)
        if let cover = try? await session.cover(album: album.id, size: 600) {
          try await disk.cover(id, data: cover)
        }
        total = kept.tracks.count
        let endpoint = session.endpoint
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = !wifiOnly
        configuration.allowsExpensiveNetworkAccess = !wifiOnly
        configuration.allowsConstrainedNetworkAccess = !wifiOnly
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 120
        let network = URLSession(configuration: configuration)
        defer { network.finishTasksAndInvalidate() }
        // Two in-flight downloads bound disk, radio and server work.
        try await withThrowingTaskGroup(of: Int.self) { group in
          var cursor = 0
          func submit(_ index: Int) {
            let track = kept.tracks[index]
            let rate = kept.bitrate
            group.addTask {
              try Task.checkCancellation()
              if track.ready, await self.disk.existing(id, file: track.file) != nil { return index }
              let ticket = try await session.control.call(
                "streams.ticket",
                ["path": .string(track.item.id), "format": "opus", "bitrate": .int(rate)],
                timeout: 60)
              let url = try endpoint.streamURL(
                port: Int(ticket["port"].intValue), query: ticket["query"].stringValue)
              let (temporary, response) = try await network.download(from: url)
              guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
                throw MelodyError("The album download was refused. Try again to renew its ticket.")
              }
              try Task.checkCancellation()
              try await self.disk.publish(temporary, album: id, file: track.file)
              return index
            }
          }
          while cursor < min(2, kept.tracks.count) {
            submit(cursor)
            cursor += 1
          }
          while let index = try await group.next() {
            kept.tracks[index].ready = true
            completed += 1
            try await disk.save(kept)
            if let position = albums.firstIndex(where: { $0.id == id }) {
              albums[position] = kept
            } else {
              albums.append(kept)
            }
            if cursor < kept.tracks.count {
              submit(cursor)
              cursor += 1
            }
          }
        }
      } catch is CancellationError {
        problem = "Download paused. Choose Download again to keep the remaining tracks."
      } catch { problem = error.localizedDescription }
      albums = await disk.load()
    }
  }
  /// Albums found to have no cover in their files, not read again.
  private var withoutCover: Set<String> = []
  /// An album's cover: the one kept beside it, else the one embedded in its
  /// first file -- read once, off the main thread, and kept.
  func cover(_ album: KeptAlbum) async -> Data? {
    if let kept = await disk.coverData(album.id) { return kept }
    guard !withoutCover.contains(album.id),
      let track = album.tracks.first(where: \.ready),
      let file = await disk.existing(album.id, file: track.file)
    else { return nil }
    let picture = await Task.detached(priority: .utility) { try? OpusMetadata.read(file).picture }.value
    guard let picture else {
      withoutCover.insert(album.id)
      return nil
    }
    try? await disk.cover(album.id, data: picture)
    return picture
  }
  func remove(_ album: KeptAlbum) async {
    do {
      try await disk.remove(album.id)
      albums.removeAll { $0.id == album.id }
    } catch { problem = error.localizedDescription }
  }
  func copy(engine: String, path: String) async -> URL? {
    for album in albums where album.engineID == engine {
      if let track = album.tracks.first(where: { $0.id == path && $0.ready }),
        let file = await disk.existing(album.id, file: track.file)
      {
        return file
      }
    }
    return nil
  }
}

actor AudioFiles {
  private let directory: URL
  // One decode per file at a time. The actor gives way while a decode runs,
  // and a second ask for the same track -- playing it and fetching it ahead,
  // or a retry -- found no file yet and decoded it again: the second move
  // into place then failed with "an item with the same name already exists".
  private var decoding: [URL: Task<Void, Error>] = [:]
  init() {
    directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Audio")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  func playable(_ source: URL) async throws -> URL {
    if source.isFileURL { return try await prepare(source, key: source.absoluteString) }
    let key = digest(source.absoluteString)
    let cached = directory.appendingPathComponent(key + ".wav")
    if FileManager.default.fileExists(atPath: cached.path) { return cached }
    let (temporary, response) = try await URLSession.shared.download(from: source)
    guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
      throw MelodyError("The stream could not be downloaded.")
    }
    defer { try? FileManager.default.removeItem(at: temporary) }
    return try await prepare(temporary, key: source.absoluteString)
  }
  private func prepare(_ source: URL, key: String) async throws -> URL {
    let input = try FileHandle(forReadingFrom: source)
    let head = try input.read(upToCount: 12) ?? Data()
    try input.close()
    guard head.starts(with: Data("OggS".utf8)) else {
      if source.isFileURL, !source.path.contains("/tmp/"), source.path.contains("/Offline/") {
        return source
      }
      let target = directory.appendingPathComponent(digest(key) + ".audio")
      if !FileManager.default.fileExists(atPath: target.path) {
        try FileManager.default.copyItem(at: source, to: target)
      }
      return target
    }
    let target = directory.appendingPathComponent(digest(key) + ".wav")
    if FileManager.default.fileExists(atPath: target.path) { return target }
    if let running = decoding[target] {
      try await running.value
      return target
    }
    let partial = target.appendingPathExtension(UUID().uuidString)
    let work = Task.detached(priority: .userInitiated) {
      do {
        try OggOpus.decode(input: source, output: partial)
        // Put there meanwhile, all the same: the one there is as good.
        if FileManager.default.fileExists(atPath: target.path) {
          try? FileManager.default.removeItem(at: partial)
        } else {
          try FileManager.default.moveItem(at: partial, to: target)
        }
      } catch {
        try? FileManager.default.removeItem(at: partial)
        throw error
      }
    }
    decoding[target] = work
    do {
      try await work.value
      decoding[target] = nil
    } catch {
      decoding[target] = nil
      throw error
    }
    // Keep the decode cache bounded; a file already opened by AVPlayer stays readable.
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]))
      ?? []
    var size = entries.reduce(Int64(0)) {
      $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    for url in entries.sorted(by: {
      ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? .distantPast)
        < ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
          ?? .distantPast)
    }) where url != target && size > 1024 * 1024 * 1024 {
      size -= Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
      try? FileManager.default.removeItem(at: url)
    }
    return target
  }
}
