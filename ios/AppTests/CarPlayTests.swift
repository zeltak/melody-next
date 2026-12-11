// SPDX-License-Identifier: GPL-3.0-only
import CarPlay
import Intents
import MelodyCore
import XCTest
@testable import Melody

final class CarPlayTests: XCTestCase {
  private func album(_ id: String, title: String, artist: String, ready: [Bool]) -> KeptAlbum {
    KeptAlbum(id: id, engineID: "engine",
      album: CatalogueEntry(["key": .string(id), "label": .string(title), "artist": .string(artist)]),
      tracks: ready.enumerated().map { index, complete in
        KeptTrack(item: CatalogueEntry(["key": .string("track-\(index)")]), file: "\(index).opus", ready: complete)
      }, bitrate: 192)
  }
  func testCarPlayAlbumsExcludeEmptyDownloadsButKeepPartialAlbums() {
    let partial = album("one", title: "First", artist: "Alpha", ready: [false, true])
    let full = album("two", title: "Second", artist: "Beta", ready: [true, true])
    let empty = album("three", title: "Empty", artist: "A", ready: [false])
    let result = CarPlayLibrary.albums([full, empty, partial])
    XCTAssertEqual(result.map(\.id), ["one", "two"])
    XCTAssertFalse(result[0].tracks[0].ready)
    XCTAssertTrue(result[0].tracks[1].ready)
  }
  func testCarPlayAlbumArtistAndTrackSearchKeepsOnlyDownloadOccurrences() {
    var kept = album("one", title: "First", artist: "Alpha", ready: [false, true])
    kept.tracks[0].item = CatalogueEntry(["title": "Intro"])
    kept.tracks[1].item = CatalogueEntry(["title": "Finale", "artist": "Alpha"])
    let library = CarPlayLibrary(albums: [kept])
    XCTAssertEqual(library.artists, ["Alpha"])
    XCTAssertEqual(library.match("first", in: [], kind: .album), [.album("one")])
    XCTAssertEqual(library.match("alpha", in: [], kind: .artist), [.artist("Alpha")])
    XCTAssertTrue(library.match("intro", in: [], kind: .track).isEmpty)
    XCTAssertEqual(library.match("finale", in: [], kind: .track, artist: "Alpha"),
      [.track(LocalItem(album: "one", index: 1), file: "1.opus")])
    XCTAssertTrue(library.match("finale", in: [], kind: .track, artist: "Other").isEmpty)
  }

  func testCarPlayPagingNeverLosesOrDuplicatesTracks() {
    let original = Array(0..<125)
    var actual: [Int] = []
    var offset: Int? = 0
    while let next = offset {
      let page = CarPlayLibrary.page(original, offset: next, limit: 50)
      actual += page.items
      offset = page.next
    }
    XCTAssertEqual(actual, original)
    XCTAssertTrue(CarPlayLibrary.page(original, offset: -1, limit: 50).items.isEmpty)
    XCTAssertTrue(CarPlayLibrary.page(original, offset: 0, limit: 0).items.isEmpty)
  }
  @MainActor func testCarPlaySceneLifecycleSelectorsMatchSystemCallbacks() {
    let delegate = CarPlaySceneDelegate()
    XCTAssertTrue(delegate.responds(to: NSSelectorFromString("templateApplicationScene:didConnectInterfaceController:")))
    XCTAssertTrue(delegate.responds(to: NSSelectorFromString("templateApplicationScene:didDisconnectInterfaceController:")))
  }
  @MainActor func testFailedCarPlaySelectionDoesNotChangeOfflinePlayback() async throws {
    let model = AppModel()
    let incomplete = album("not-on-disk", title: "Missing", artist: "Artist", ready: [false, true])
    await model.downloads.waitUntilLoaded()
    model.downloads.albums = [incomplete]
    model.localQueue = [LocalItem(album: "existing", index: 0)]
    for index in [0, 1] {
      do {
        try await model.startOffline(incomplete, index: index)
        XCTFail("Unfinished or missing tracks must not play")
      } catch {
        XCTAssertFalse(model.offline)
        XCTAssertNil(model.offlineAlbum)
        XCTAssertNil(model.speaker.player.currentItem)
        XCTAssertEqual(model.localQueue, [LocalItem(album: "existing", index: 0)])
      }
    }
  }

  @MainActor func testSiriPlaysSpokenPlaylistFromDownloadsWhileServerIsSelected() async throws {
    let keys = ["selectedEngine", "profiles"]
    let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
    defer { for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) } }
    let model = AppModel()
    let session = try EngineSession(profile: EngineProfile(name: "Home", address: "127.0.0.1:9"), password: "")
    model.sessions = [session]
    model.selectedID = session.id
    model.rules = [DynamicRule(id: "rule-345", name: "r345", query: "ALL", limit: 1, shuffle: false)]
    await model.downloads.waitUntilLoaded()
    let kept = album("siri-test-" + UUID().uuidString, title: "Test album", artist: "Artist", ready: [false, true])
    let disk = model.downloads.disk
    try await disk.save(kept)
    do {
      let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".opus")
      let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sine", withExtension: "opus"))
      try FileManager.default.copyItem(at: fixture, to: temporary)
      try await disk.publish(temporary, album: kept.id, file: "1.opus")
      model.downloads.albums = [kept]
      XCTAssertFalse(model.browsingLocal)
      let handler = SiriMediaHandler(model: model)
      // Siri can interpret a bare "play R three four five" as a song request.
      let phrase = INMediaItem(identifier: nil, title: "R three four five", type: .song, artwork: nil)
      let intent = INPlayMediaIntent(mediaItems: [phrase], mediaContainer: nil, playShuffled: nil,
        playbackRepeatMode: .unknown, resumePlayback: nil, playbackQueueLocation: .unknown, playbackSpeed: nil,
        mediaSearch: nil)
      let candidates = await handler.candidates(for: intent)
      XCTAssertEqual(candidates.first.flatMap(SiriMediaHandler.target), .playlist("rule-345"))
      let code: INPlayMediaIntentResponseCode = await withCheckedContinuation { continuation in
        handler.handle(intent: intent) { continuation.resume(returning: $0.code) }
      }
      XCTAssertEqual(code, .success)
      XCTAssertEqual(model.selectedID, AppModel.thisIPhone)
      XCTAssertTrue(model.offline)
      XCTAssertNotNil(model.speaker.player.currentItem)
      XCTAssertEqual(model.localQueueName, "r345")
      XCTAssertEqual(model.localQueue, [LocalItem(album: kept.id, index: 1)])
      model.clearLocalQueue()
      try await disk.remove(kept.id)
    } catch {
      model.clearLocalQueue()
      try? await disk.remove(kept.id)
      throw error
    }
  }
}
