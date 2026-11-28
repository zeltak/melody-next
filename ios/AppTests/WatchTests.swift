// SPDX-License-Identifier: GPL-3.0-only
import MelodyCore
import XCTest
@testable import Melody

final class WatchTests: XCTestCase {
  func testElapsedTimeAloneDoesNotTriggerPhoneToWatchPublication() throws {
    let snapshot = WatchSnapshot(title: "Track", artist: "Artist", playing: true,
      engine: "engine", entry: "entry", volume: 43,
      outputs: [PlaybackOutput(id: "desktop", name: "Desktop", selected: true, online: true)])
    for tick in 1...240 {
      var heartbeat = snapshot
      heartbeat.updated = snapshot.updated.addingTimeInterval(Double(tick) / 4)
      let decoded = try JSONDecoder().decode(WatchSnapshot.self, from: JSONEncoder().encode(heartbeat))
      XCTAssertTrue(snapshot.samePlayback(as: decoded), "Engine clock ticks must not wake the Watch")
    }
    var changed = snapshot
    changed.volume = 44
    XCTAssertFalse(snapshot.samePlayback(as: changed), "Real volume changes must still publish")
    changed = snapshot
    changed.entry = "next-entry"
    XCTAssertFalse(snapshot.samePlayback(as: changed), "Track changes must still publish")
  }
  func testOutputSelectionRequiresKnownOnlineDestinationAndBoundCommand() throws {
    let output = PlaybackOutput(id: "agent:שלום 🎵", name: "Living room", selected: true, online: true)
    let disconnected = PlaybackOutput(id: "offline", name: "Bedroom", selected: false, online: false)
    XCTAssertEqual(try PlaybackOutput.available(output.id, in: [output, disconnected]), output)
    XCTAssertThrowsError(try PlaybackOutput.available("removed", in: [output, disconnected]))
    XCTAssertThrowsError(try PlaybackOutput.available(disconnected.id, in: [output, disconnected]))
    var command = WatchCommand(action: .selectOutput, engine: "engine", entry: "entry")
    XCTAssertThrowsError(try command.validate())
    command.output = ""
    XCTAssertThrowsError(try command.validate())
    command.output = output.id
    try command.validate()
    let decoded = try JSONDecoder().decode(WatchCommand.self, from: JSONEncoder().encode(command))
    XCTAssertEqual(decoded.output, output.id)
    command.entry = ""
    XCTAssertThrowsError(try command.validate())
  }
  func testOutputChangesPublishEvenWhenTrackIsUnchangedAndOldSnapshotsDecode() throws {
    let old = WatchSnapshot(title: "Track", artist: "Artist", playing: true,
      engine: "engine", entry: "entry", volume: 50)
    var next = old
    next.outputs = [PlaybackOutput(id: "desktop", name: "Desktop", selected: true, online: true)]
    XCTAssertFalse(old.samePlayback(as: next))
    XCTAssertEqual(try JSONDecoder().decode(WatchSnapshot.self, from: JSONEncoder().encode(next)), next)
    var changed = next
    changed.outputs![0].online = false
    XCTAssertFalse(next.samePlayback(as: changed))
    changed = next
    changed.outputs![0].selected = false
    XCTAssertFalse(next.samePlayback(as: changed))
    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
    legacy.removeValue(forKey: "outputs")
    XCTAssertNil(try JSONDecoder().decode(WatchSnapshot.self,
      from: JSONSerialization.data(withJSONObject: legacy)).outputs)
  }
  @MainActor func testWatchOutputSelectionCannotRetargetOfflineOrDisconnectedEngine() async throws {
    let model = AppModel()
    model.sessions = []
    model.offlineAlbum = KeptAlbum(id: "album", engineID: "engine",
      album: CatalogueEntry(["key": "album"]),
      tracks: [KeptTrack(item: CatalogueEntry(["key": "track"]), file: "one.opus", ready: true)], bitrate: 192)
    model.speaker.owner = "offline"
    model.selectedID = AppModel.thisIPhone  // playing here is On this iPhone
    let original = model.watchSnapshot
    XCTAssertEqual(original.outputs, [])
    do {
      try await model.selectPlaybackOutput("desktop", engine: "offline", entry: original.entry)
      XCTFail("Offline playback cannot move to a remote output")
    } catch { XCTAssertEqual(error.localizedDescription, "Offline music plays on this iPhone.") }
    do {
      try await model.selectPlaybackOutput("desktop", engine: "another", entry: original.entry)
      XCTFail("A stale engine cannot select an output")
    } catch { XCTAssertTrue(model.offline) }
    do {
      try await model.selectPlaybackOutput("desktop", engine: "another")
      XCTFail("The phone's shared selection path must also reject a disconnected engine")
    } catch { XCTAssertEqual(model.watchSnapshot.entry, original.entry) }
  }
  @MainActor func testDownloadsExposeLastServerOutputsWithoutChangingPlaybackTarget() async throws {
    let model = AppModel()
    let previousEngine = model.lastEngineID
    defer { model.lastEngineID = previousEngine }
    let server = try EngineSession(profile: EngineProfile(name: "Music server", address: "127.0.0.1:1"),
      password: "")
    let other = try EngineSession(profile: EngineProfile(name: "Other server", address: "127.0.0.1:1"),
      password: "")
    model.sessions = [other, server]
    model.followedID = other.id
    model.lastEngineID = server.id
    model.selectedID = AppModel.thisIPhone
    server.connected = true
    server.outputs = [["id": "speaker", "name": "Living room", "online": true],
      ["id": "away", "name": "Bedroom", "online": false]]

    let snapshot = model.watchSnapshot
    XCTAssertEqual(snapshot.engine, "offline")
    XCTAssertEqual(snapshot.entry, "")
    XCTAssertEqual(snapshot.outputEngine, WatchOutputEngine(id: server.id, name: "Music server", connected: true))
    XCTAssertEqual(snapshot.outputs?.map(\.id), ["speaker", "away"])
    XCTAssertEqual(snapshot.outputs?.map(\.online), [true, false])
    let command = WatchCommand(action: .selectOutput, engine: snapshot.engine, entry: snapshot.entry,
      output: "speaker", outputEngine: server.id)
    try command.validate()
    let decoded = try JSONDecoder().decode(WatchCommand.self, from: JSONEncoder().encode(command))
    XCTAssertEqual(decoded.outputEngine, server.id)
    try WatchCommand(action: .outputs, engine: "", entry: "").validate()

    server.connected = false
    XCTAssertEqual(model.watchSnapshot.outputEngine?.connected, false)
    XCTAssertFalse(snapshot.samePlayback(as: model.watchSnapshot))
    do {
      try await model.selectWatchOutput("speaker", outputEngine: server.id, playbackEngine: snapshot.engine)
      XCTFail("An unavailable server cannot accept an output selection")
    } catch { XCTAssertTrue(model.browsingLocal) }

    model.lastEngineID = other.id
    other.connected = true
    do {
      try await model.selectWatchOutput("speaker", outputEngine: server.id, playbackEngine: snapshot.engine)
      XCTFail("An old Watch picker cannot select an output on the newly selected server")
    } catch { XCTAssertEqual(model.watchSnapshot.outputEngine?.id, other.id) }
  }
  func testWatchCommandRejectsStaleInvalidAndUnboundMutations() throws {
    var command = WatchCommand(action: .volume, engine: "engine", entry: "entry", volume: 35)
    try command.validate()
    command.volume = 101
    XCTAssertThrowsError(try command.validate())
    command.volume = nil
    XCTAssertThrowsError(try command.validate())
    command.action = .next
    command.entry = ""
    XCTAssertThrowsError(try command.validate())
    command.action = .status
    try command.validate()
    command.created = Date().addingTimeInterval(-21)
    XCTAssertThrowsError(try command.validate())
    command.created = Date().addingTimeInterval(6)
    XCTAssertThrowsError(try command.validate())
  }
  func testDuplicateWatchSkipGetsOneAdmissionAndCachedReply() {
    var ledger = WatchRequestLedger()
    let id = UUID()
    guard case .new = ledger.begin(id) else { return XCTFail("First request must be admitted") }
    guard case .busy = ledger.begin(id) else { return XCTFail("An in-flight skip must not run twice") }
    ledger.finish(id, reply: Data([1, 2, 3]))
    guard case .cached(let data) = ledger.begin(id) else { return XCTFail("A completed skip must not run twice") }
    XCTAssertEqual(data, Data([1, 2, 3]))
    for _ in 0..<64 {
      let next = UUID()
      _ = ledger.begin(next)
      ledger.finish(next, reply: Data())
    }
    guard case .new = ledger.begin(id) else { return XCTFail("The reply cache must remain bounded") }
  }
  func testWatchRequestsHaveBoundedConcurrencyAndUnicodeSnapshotsRoundTrip() throws {
    var ledger = WatchRequestLedger()
    for _ in 0..<4 {
      guard case .new = ledger.begin(UUID()) else { return XCTFail("Four requests should be admitted") }
    }
    guard case .busy = ledger.begin(UUID()) else { return XCTFail("The fifth request must not start work") }
    let snapshot = WatchSnapshot(title: "שלום 🎵", artist: "Artist", playing: true,
      engine: "opaque-engine", entry: "opaque-entry", volume: 42)
    XCTAssertEqual(try JSONDecoder().decode(WatchSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
  }
  @MainActor func testWatchVolumeTargetsOfflineOccurrenceAndRejectsStaleControls() async throws {
    let model = AppModel()
    let track = KeptTrack(item: CatalogueEntry(["key": "encoded-raw-path"]), file: "track.opus", ready: true)
    model.offlineAlbum = KeptAlbum(id: "album", engineID: "engine",
      album: CatalogueEntry(["key": "album"]), tracks: [track, track], bitrate: 192)
    model.speaker.owner = "offline"
    model.selectedID = AppModel.thisIPhone  // playing here is On this iPhone
    let original = model.watchSnapshot.entry
    XCTAssertNotEqual(original, track.item.id)
    try await model.setPlaybackVolume(35, engine: "offline", entry: original)
    XCTAssertEqual(model.watchSnapshot.volume, 35)
    XCTAssertEqual(model.speaker.player.volume, 0.35, accuracy: 0.001)
    model.offlineIndex = 1
    XCTAssertNotEqual(model.watchSnapshot.entry, original)
    do {
      try await model.setPlaybackVolume(80, engine: "offline", entry: original)
      XCTFail("The duplicate track in another slot must not accept stale controls")
    } catch { XCTAssertEqual(model.watchSnapshot.volume, 35) }
    do {
      try await model.setPlaybackVolume(101, engine: "offline", entry: model.watchSnapshot.entry)
      XCTFail("Invalid volume must not change gain")
    } catch { XCTAssertEqual(model.watchSnapshot.volume, 35) }
    model.speaker.owner = "other-engine"
    model.speaker.player.volume = 0.8
    model.speaker.setOfflineVolume(20)
    XCTAssertEqual(model.speaker.player.volume, 0.8, accuracy: 0.001)
  }
}
