// SPDX-License-Identifier: GPL-3.0-only
import CarPlay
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
    for index in [0, 1] {
      do {
        try await model.startOffline(incomplete, index: index)
        XCTFail("Unfinished or missing tracks must not play")
      } catch {
        XCTAssertFalse(model.offline)
        XCTAssertNil(model.offlineAlbum)
        XCTAssertNil(model.speaker.player.currentItem)
      }
    }
  }
}
