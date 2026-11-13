// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation
import MelodyCore
import Network
import Observation
import UIKit

/// Collects what the Library export plugin prepared for this iPhone: pairs
/// with a code shown in the plugin's panel, downloads each file, checks it
/// against its SHA-256, keeps it with the offline albums and confirms it to
/// the server, which only then counts it as delivered.
struct ExportListing: Decodable {
  struct Destination: Decodable {
    var id: String
    var name: String
  }
  struct File: Decodable {
    var id: String
    var sha256: String
    var size: Int64
    var name: String
    var track: JSON
  }
  var destination: Destination
  var engine: String
  var files: [File]
}

@MainActor @Observable final class LibraryExport {
  private static let tokenID = "library-export"
  var address = UserDefaults.standard.string(forKey: "export.address") ?? "" {
    didSet { UserDefaults.standard.set(address, forKey: "export.address") }
  }
  var destinationName = UserDefaults.standard.string(forKey: "export.destination") ?? "" {
    didSet { UserDefaults.standard.set(destinationName, forKey: "export.destination") }
  }
  private(set) var paired = !Passwords.read(LibraryExport.tokenID).isEmpty
  var found: [String] = []
  var syncing = false
  var completed = 0
  var total = 0
  var waiting: Int?
  var problem: String?
  /// Several iPhone destinations on the server: which one this device is.
  var choices: [(id: String, name: String)] = []
  var pairing = false
  private var triedAutomatically = false
  var lastSync = UserDefaults.standard.object(forKey: "export.lastSync") as? Date {
    didSet { UserDefaults.standard.set(lastSync, forKey: "export.lastSync") }
  }
  private var browser: NWBrowser?
  private var resolving: [NWConnection] = []
  private var task: Task<Void, Never>?

  // MARK: Finding the server

  func browse() {
    guard browser == nil else { return }
    let browser = NWBrowser(for: .bonjour(type: "_melody-export._tcp", domain: nil), using: .tcp)
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor in self?.resolve(results.map(\.endpoint)) }
    }
    browser.start(queue: .main)
    self.browser = browser
  }
  func stopBrowsing() {
    browser?.cancel()
    browser = nil
    resolving.forEach { $0.cancel() }
    resolving = []
  }
  /// A service is found by name; its IPv4 address and port come from
  /// connecting to it, which URLSession can then use.
  private func resolve(_ endpoints: [NWEndpoint]) {
    for endpoint in endpoints {
      let parameters = NWParameters.tcp
      (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
      let connection = NWConnection(to: endpoint, using: parameters)
      connection.stateUpdateHandler = { [weak self, weak connection] state in
        guard case .ready = state, let connection,
          case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint
        else { return }
        let text = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
        Task { @MainActor in
          guard let self else { return }
          let found = "\(text):\(port.rawValue)"
          if !self.found.contains(found) { self.found.append(found) }
          if self.address.isEmpty { self.address = found }
        }
        connection.cancel()
      }
      connection.start(queue: .main)
      resolving.append(connection)
    }
  }

  // MARK: Pairing

  private func url(_ path: String) throws -> URL {
    let base = address.trimmingCharacters(in: .whitespaces)
    guard !base.isEmpty, let url = URL(string: (base.contains("://") ? base : "http://" + base) + path)
    else { throw MelodyError("Enter the server's address, such as macmini.local:6620.") }
    return url
  }
  private func request(_ path: String, body: JSON? = nil, authorized: Bool = true) throws -> URLRequest {
    var request = URLRequest(url: try url(path), timeoutInterval: 30)
    if authorized {
      request.setValue("Bearer " + Passwords.read(Self.tokenID), forHTTPHeaderField: "Authorization")
    }
    if let body {
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(body)
    }
    return request
  }
  private func send(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let response = response as? HTTPURLResponse else { throw MelodyError("No answer from the server.") }
    guard response.statusCode == 200 else {
      let message = (try? JSONDecoder().decode(JSON.self, from: data))?["error"].stringValue
      if response.statusCode == 401, paired { forget() }
      throw MelodyError(message?.isEmpty == false ? message! : "The server refused (\(response.statusCode)).")
    }
    return data
  }

  func pair(code: String) async {
    await pair(["code": .string(code.filter(\.isNumber))])
  }

  /// Pairs with the Melody password this app already keeps for the engine on
  /// the same server: no code to type. The engine is matched by its id; an
  /// engine not connected yet is tried by the passwords kept, at most three.
  func pair(engines: [EngineSession], destination: String? = nil) async {
    guard !paired, !pairing else { return }
    do {
      let hello = try JSONDecoder().decode(
        JSON.self, from: try await send(try request("/v1/hello", authorized: false)))
      let engine = hello["engine"].stringValue
      let matching = engines.filter { !engine.isEmpty && $0.info["id"].stringValue == engine }
      var passwords = matching.map(\.password)
      if passwords.isEmpty {
        passwords = Array(NSOrderedSet(array: engines.map(\.password)).compactMap { $0 as? String }.prefix(3))
      }
      for password in passwords where !password.isEmpty {
        var body: JSON = ["password": .string(password)]
        if let destination { body["destination"] = .string(destination) }
        if await pair(body) { return }
        if !choices.isEmpty { return }
      }
      if passwords.isEmpty { problem = "Add the Melody engine on this server first, or pair with a code." }
    } catch { problem = error.localizedDescription }
  }

  /// Once, when the server is found: pairs by password if it can.
  func pairAutomatically(engines: [EngineSession]) async {
    guard !paired, !triedAutomatically, !address.isEmpty, !engines.isEmpty else { return }
    triedAutomatically = true
    await pair(engines: engines)
  }

  @discardableResult private func pair(_ body: JSON) async -> Bool {
    problem = nil
    pairing = true
    defer { pairing = false }
    var body = body
    body["device"] = .string(UIDevice.current.name)
    do {
      let (data, response) = try await URLSession.shared.data(
        for: try request("/v1/pair", body: body, authorized: false))
      let answer = (try? JSONDecoder().decode(JSON.self, from: data)) ?? [:]
      switch (response as? HTTPURLResponse)?.statusCode {
      case 200:
        try Passwords.save(answer["token"].stringValue, id: Self.tokenID)
        destinationName = answer["name"].stringValue
        choices = []
        paired = true
        await check()
        return true
      case 409:
        choices = answer["choose"].arrayValue.map { ($0["id"].stringValue, $0["name"].stringValue) }
      default:
        let message = answer["error"].stringValue
        problem = message.isEmpty ? "The server refused to pair." : message
      }
    } catch { problem = error.localizedDescription }
    return false
  }
  func forget() {
    Passwords.remove(Self.tokenID)
    paired = false
    destinationName = ""
    waiting = nil
  }

  func check() async {
    do {
      waiting = try JSONDecoder().decode(ExportListing.self, from: try await send(try request("/v1/manifest")))
        .files.count
    } catch { problem = error.localizedDescription }
  }

  // MARK: Collecting

  func cancel() { task?.cancel() }

  func sync(into downloads: Downloads, covers: @escaping (String, String) async -> Data?) {
    guard !syncing else { return }
    syncing = true
    problem = nil
    completed = 0
    total = 0
    task = Task {
      defer { syncing = false }
      do {
        let listing = try JSONDecoder().decode(
          ExportListing.self, from: try await send(try request("/v1/manifest")))
        total = listing.files.count
        waiting = listing.files.count
        var albums = Self.albums(listing, existing: downloads.albums)
        for album in albums.values { try await downloads.disk.save(album) }
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        let network = URLSession(configuration: configuration)
        defer { network.finishTasksAndInvalidate() }
        var receipts: [JSON] = []
        let disk = downloads.disk
        let token = Passwords.read(Self.tokenID)
        let base = try url("")
        // Two at a time, as offline albums are downloaded.
        try await withThrowingTaskGroup(of: (String, ExportListing.File).self) { group in
          var pending = listing.files[...]
          func submit() {
            guard let file = pending.popFirst() else { return }
            let album = Self.albumID(listing, file)
            let name = Self.fileName(file)
            group.addTask {
              try Task.checkCancellation()
              if let existing = await disk.existing(album, file: name),
                (try? Self.sha256(existing)) == file.sha256
              {
                return (album, file)  // kept by an earlier sync; only its receipt was missing
              }
              var request = URLRequest(url: base.appendingPathComponent("v1/files/" + file.id))
              request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
              let (temporary, response) = try await network.download(for: request)
              guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? FileManager.default.removeItem(at: temporary)
                throw MelodyError("The server refused \(file.name).")
              }
              guard try Self.sha256(temporary) == file.sha256 else {
                try? FileManager.default.removeItem(at: temporary)
                throw MelodyError("\(file.name) arrived damaged; Sync again to retry it.")
              }
              try await disk.publish(temporary, album: album, file: name)
              return (album, file)
            }
          }
          submit()
          submit()
          while let (album, file) = try await group.next() {
            if let index = albums[album]?.tracks.firstIndex(where: { $0.file == Self.fileName(file) }) {
              albums[album]!.tracks[index].ready = true
              try await disk.save(albums[album]!)
            }
            receipts.append(["id": .string(file.id), "sha256": .string(file.sha256)])
            completed += 1
            if receipts.count >= 10 {
              try await confirm(receipts)
              receipts = []
            }
            submit()
          }
        }
        if !receipts.isEmpty { try await confirm(receipts) }
        for album in albums.values where album.tracks.contains(where: \.ready) {
          if await disk.coverData(album.id) == nil, let first = album.tracks.first,
            let data = await covers(album.engineID, first.item.id)
          {
            try? await disk.cover(album.id, data: data)
          }
        }
        lastSync = Date()
        await check()
      } catch is CancellationError {
        problem = "Sync stopped. Sync again to collect the rest; nothing is downloaded twice."
      } catch {
        problem = error.localizedDescription
      }
      downloads.albums = await downloads.disk.load()
    }
  }

  private func confirm(_ receipts: [JSON]) async throws {
    let answer = try JSONDecoder().decode(
      JSON.self, from: try await send(try request("/v1/receipts", body: ["files": .array(receipts)])))
    waiting = max(0, (waiting ?? 0) - Int(answer["acknowledged"].intValue))
  }

  // MARK: Filing as offline albums

  nonisolated static func albumID(_ listing: ExportListing, _ file: ExportListing.File) -> String {
    digest(
      "export\u{0}" + listing.destination.id + "\u{0}" + file.track["artist"].stringValue + "\u{0}"
        + file.track["album"].stringValue)
  }
  nonisolated static func fileName(_ file: ExportListing.File) -> String { file.id + ".opus" }

  static func albums(_ listing: ExportListing, existing: [KeptAlbum]) -> [String: KeptAlbum] {
    var albums: [String: KeptAlbum] = [:]
    for file in listing.files {
      let id = albumID(listing, file)
      var album =
        albums[id] ?? existing.first { $0.id == id }
        ?? KeptAlbum(
          id: id, engineID: listing.engine,
          album: CatalogueEntry([
            "kind": .int(1), "key": .string("export:" + id), "label": file.track["album"],
            "artist": file.track["artist"], "date": file.track["date"],
          ]), tracks: [], bitrate: 128)
      var track = file.track
      track["kind"] = .int(2)
      if !album.tracks.contains(where: { $0.file == fileName(file) }) {
        album.tracks.append(KeptTrack(item: CatalogueEntry(track), file: fileName(file)))
        album.tracks.sort {
          ($0.item.raw["track_number"].intValue, $0.item.title) < ($1.item.raw["track_number"].intValue, $1.item.title)
        }
      }
      albums[id] = album
    }
    return albums
  }

  nonisolated static func sha256(_ file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty { hasher.update(data: block) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
