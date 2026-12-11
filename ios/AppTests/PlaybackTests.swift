import AVFoundation
import MelodyCore
// SPDX-License-Identifier: GPL-3.0-only
import XCTest

@testable import Melody

final class PlaybackTests: XCTestCase {
  func testStoppedDisconnectedAndLocalPlaybackCannotKeepRemoteActivity() {
    XCTAssertTrue(PlaybackActivityPolicy.shouldKeep(remote: true, connected: true, status: "playing", entry: "entry"))
    XCTAssertTrue(PlaybackActivityPolicy.shouldKeep(remote: true, connected: true, status: "paused", entry: "entry"))
    for status in ["stopped", "", "unknown"] {
      XCTAssertFalse(PlaybackActivityPolicy.shouldKeep(remote: true, connected: true, status: status, entry: "retained-entry"))
    }
    XCTAssertFalse(PlaybackActivityPolicy.shouldKeep(remote: true, connected: false, status: "playing", entry: "cached-entry"))
    XCTAssertFalse(PlaybackActivityPolicy.shouldKeep(remote: true, connected: true, status: "playing", entry: ""))
    XCTAssertFalse(PlaybackActivityPolicy.shouldKeep(remote: false, connected: true, status: "playing", entry: "entry"))
  }
  /// "On this iPhone" shows and controls only this iPhone: the server's
  /// song is not shown, and play, next and previous never reach it.
  @MainActor func testOnThisIPhoneNothingReachesOrShowsTheServer() async throws {
    let model = AppModel()
    let session = try EngineSession(profile: EngineProfile(name: "Mini", address: "127.0.0.1:9"), password: "")
    session.playbackAllowed = { [weak model] in !(model?.browsingLocal ?? false) }
    session.state = ["status": "playing", "entry": "e1", "duration_ms": 200000]
    session.track = ["title": "Server song", "artist": "Server artist"]
    model.sessions = [session]
    model.choose(engine: session.id)
    XCTAssertEqual(model.title, "Server song")
    XCTAssertTrue(model.playing)

    model.toggleSource()
    XCTAssertTrue(model.browsingLocal)
    XCTAssertEqual(model.title, "Nothing playing on this iPhone")
    XCTAssertEqual(model.artist, "")
    XCTAssertFalse(model.playing)
    XCTAssertEqual(model.duration, 0)
    model.toggle()
    model.next()
    model.previous()
    model.seek(30)
    // The lock screen, a Live Activity or the Watch naming the engine.
    for action in [PlaybackAction.play, .pause, .next, .previous] {
      do {
        try await model.controlPlayback(action, engine: session.id, entry: "e1")
        XCTFail("A remote control reached the engine On this iPhone")
      } catch {}
    }
    do {
      try await model.setPlaybackVolume(20, engine: session.id, entry: "e1")
      XCTFail("Volume reached the engine On this iPhone")
    } catch {}
    do {
      try await model.selectPlaybackOutput("kitchen", engine: session.id, entry: "e1")
      XCTFail("An output was chosen On this iPhone")
    } catch {}
    XCTAssertEqual(model.watchSnapshot.engine, "offline")
    XCTAssertEqual(model.watchSnapshot.outputs, [])
    // Underneath it all, the session itself refuses to change playback.
    do {
      try await session.command("playback.pause")
      XCTFail("The session sent a playback command On this iPhone")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("On this iPhone"))
    }
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertNil(session.problem, "A control in local mode was sent to the server")
    XCTAssertNil(model.speaker.owner)

    model.toggleSource()
    XCTAssertFalse(model.browsingLocal)
    XCTAssertEqual(model.title, "Server song")

    // A downloaded track still loaded on the phone does not take the player
    // back: the mode chosen at the top says what it shows.
    let track = KeptTrack(item: CatalogueEntry(["key": "bG9jYWw=", "kind": 2, "title": "Local song"]),
                          file: "local.opus", ready: true)
    model.offlineAlbum = KeptAlbum(id: "album", engineID: "mini", album: CatalogueEntry(["kind": 1, "label": "Album"]),
                                   tracks: [track], bitrate: 128)
    model.offlineIndex = 0
    model.speaker.owner = "offline"
    XCTAssertFalse(model.local)
    XCTAssertEqual(model.title, "Server song")
    XCTAssertTrue(model.playing)
    model.toggleSource()
    XCTAssertTrue(model.local)
    XCTAssertEqual(model.title, "Local song")
    model.toggleSource()
    XCTAssertEqual(model.title, "Server song")
    model.speaker.owner = nil
  }
  /// A rating set on this iPhone shows at once and waits to reach its
  /// engine, keeping the rating the phone knew before; rating it back
  /// leaves nothing to send.
  @MainActor func testRatingADownloadQueuesItForTheEngine() {
    let model = AppModel()
    model.pendingRatings = []
    model.ratingClashes = []
    defer { model.pendingRatings = [] }
    let track = KeptTrack(
      item: CatalogueEntry(["key": "c29uZw==", "kind": 2, "title": "Song", "rating": 6]), file: "song.opus", ready: true)
    model.downloads.albums = [
      KeptAlbum(id: "album", engineID: "mini", album: CatalogueEntry(["kind": 1, "label": "Album"]),
                tracks: [track], bitrate: 128)
    ]
    let item = LocalItem(album: "album", index: 0)
    model.rate(item, 10)
    XCTAssertEqual(model.track(item)?.item.raw["rating"].intValue, 10)
    XCTAssertEqual(model.pendingRatings.map(\.rating), [10])
    XCTAssertEqual(model.pendingRatings.map(\.base), [6])
    XCTAssertEqual(model.pendingRatings.first?.engine, "mini")
    model.rate(item, 6)
    XCTAssertTrue(model.pendingRatings.isEmpty)
  }
  /// Siri and Shortcuts On this iPhone answer from the phone, never the engine.
  @MainActor func testSiriOnThisIPhoneAnswersFromThePhone() async throws {
    // The mode chosen is saved: leave the next test the app as it found it.
    let saved = ["selectedEngine", "profiles"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
    defer { for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) } }
    let model = AppModel()
    let session = try EngineSession(profile: EngineProfile(name: "Mini", address: "127.0.0.1:9"), password: "")
    session.playbackAllowed = { [weak model] in !(model?.browsingLocal ?? false) }
    session.state = ["status": "paused", "entry": "e1"]
    model.sessions = [session]
    model.choose(engine: AppModel.thisIPhone)
    model.clearLocalQueue()
    model.downloads.albums = [
      KeptAlbum(id: "album", engineID: "mini", album: CatalogueEntry(["kind": 1, "label": "Gold", "artist": "ABBA"]),
                tracks: [KeptTrack(item: CatalogueEntry(["key": "dA==", "kind": 2, "title": "Mamma Mia", "artist": "ABBA"]),
                                   file: "missing.opus", ready: true)], bitrate: 128)
    ]
    await XCTAssertThrowsErrorAsync(try await model.intentControl(.play)) {
      XCTAssertTrue($0.localizedDescription.contains("Nothing is queued on this iPhone"))
    }
    await XCTAssertThrowsErrorAsync(try await model.intentPlaylist("no-such-rule")) { _ in }
    await XCTAssertThrowsErrorAsync(try await model.intentSearch("Beatles")) {
      XCTAssertTrue($0.localizedDescription.contains("Nothing on this iPhone matches"))
    }
    do {
      try await session.command("dynamic.play", ["id": "r5"])
      XCTFail("A dynamic playlist was started on the engine On this iPhone")
    } catch {}
    model.localQueue = [LocalItem(album: "album", index: 0)]
    await XCTAssertThrowsErrorAsync(try await model.intentControl(.play)) {
      XCTAssertTrue($0.localizedDescription.contains("downloaded file is missing"))
    }
    XCTAssertNil(session.problem)
  }
  @MainActor func testShortcutPlaylistLookupUsesSavedNamesAndStableIDs() async throws {
    let saved = UserDefaults.standard.object(forKey: "localRules")
    defer { UserDefaults.standard.set(saved, forKey: "localRules") }
    let rules = [DynamicRule(id: "r5", name: "Five Stars", query: "", limit: 20, shuffle: true)]
    UserDefaults.standard.set(try JSONEncoder().encode(rules), forKey: "localRules")
    let query = PlaylistQuery()
    let matches = try await query.entities(matching: "fivestars")
    XCTAssertEqual(matches.map(\.id), ["r5"])
    let resolved = try await query.entities(for: ["r5", "deleted"])
    XCTAssertEqual(resolved.map(\.name), ["Five Stars"])
    let missing = try await query.entities(matching: "unknown")
    XCTAssertTrue(missing.isEmpty)
  }
  @MainActor func testSiriResolvesSpokenCompactPlaylistNames() async throws {
    let saved = UserDefaults.standard.object(forKey: "localRules")
    defer { UserDefaults.standard.set(saved, forKey: "localRules") }
    let rules = ["r5", "r345", "r50"].map {
      DynamicRule(id: "id-" + $0, name: $0, query: "", limit: 100, shuffle: true)
    }
    UserDefaults.standard.set(try JSONEncoder().encode(rules), forKey: "localRules")
    let query = PlaylistQuery()
    for (spoken, expected) in [("R five", "r5"), ("r 5", "r5"), ("R three four five", "r345"), ("r345", "r345")] {
      let matches = try await query.entities(matching: spoken)
      XCTAssertEqual(matches.map(\.id), ["id-" + expected], spoken)
    }
    let empty = try await query.entities(matching: " ")
    XCTAssertTrue(empty.isEmpty)
    XCTAssertEqual(PlaylistEntity(id: "id-r5", name: "r5").spokenName, "R five")
    XCTAssertNil(PlaylistEntity(id: "other", name: "Road Trip").spokenName)
  }
  @MainActor func testPlaylistShortcutShuffleKeepsMembershipAndSavedRule() async throws {
    let keys = ["selectedEngine", "profiles"]
    let saved = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
    defer { for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) } }
    let model = AppModel()
    model.sessions = []
    model.choose(engine: AppModel.thisIPhone)
    model.rules = [DynamicRule(id: "test", name: "Test", query: "ALL", limit: 5, shuffle: false)]
    await model.downloads.waitUntilLoaded()
    let album = KeptAlbum(
      id: "playlist-test-" + UUID().uuidString, engineID: "test-engine",
      album: CatalogueEntry(["kind": 1, "label": "Test"]),
      tracks: (0..<10).map { index in
        KeptTrack(item: CatalogueEntry(["key": .string("test-\(index)"), "kind": 2,
                                       "title": .string("Track \(index)")]),
                  file: "sample.opus", ready: true)
      }, bitrate: 128)
    let disk = model.downloads.disk
    try await disk.save(album)
    do {
      let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".opus")
      let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sine", withExtension: "opus"))
      try FileManager.default.copyItem(at: fixture, to: temporary)
      try await disk.publish(temporary, album: album.id, file: "sample.opus")
      model.downloads.albums = [album]
      _ = try await model.intentPlaylist("test")
      let membership = Set(model.localQueue.map(\.index))
      _ = try await model.intentPlaylist("test", shuffle: true)
      XCTAssertEqual(Set(model.localQueue.map(\.index)), membership)
      XCTAssertEqual(model.localQueue.count, 5)
      model.clearLocalQueue()
      try await disk.remove(album.id)
    } catch {
      model.clearLocalQueue()
      try? await disk.remove(album.id)
      throw error
    }
    XCTAssertFalse(model.rules[0].shuffle)
    XCTAssertTrue(model.browsingLocal)
  }
  @MainActor func testOpenSearchSelectsSearchAndDismissesOverlaysWithoutChangingPlayback() {
    let model = AppModel()
    model.selectedTab = .downloads
    model.showSettings = true
    model.showSetup = true
    model.showPlayer = true
    model.showOutputs = true
    let source = model.selectedID
    let queue = model.localQueue
    model.openSearch()
    XCTAssertEqual(model.selectedTab, .search)
    XCTAssertFalse(model.showSettings)
    XCTAssertFalse(model.showSetup)
    XCTAssertFalse(model.showPlayer)
    XCTAssertFalse(model.showOutputs)
    XCTAssertEqual(model.selectedID, source)
    XCTAssertEqual(model.localQueue.map(\.album), queue.map(\.album))
    let firstRequest = model.searchRequest
    model.openSearch()
    XCTAssertGreaterThan(model.searchRequest, firstRequest)
  }
  @MainActor func testConnectionTransitionsNotifyPlaybackCleanupOnce() throws {
    let session = try EngineSession(profile: EngineProfile(name: "Test", address: "127.0.0.1:9"), password: "")
    var changes = 0
    session.changed = { changes += 1 }
    session.connected = true
    session.connected = true
    XCTAssertEqual(changes, 1)
    session.connected = false
    session.connected = false
    XCTAssertEqual(changes, 2, "Disconnect must notify the model even without a final playback event")
  }
  func testLiveActivityCarriesArtworkWithoutAppGroupWithinPayloadBudget() async throws {
    let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400)).image { context in
      for y in 0..<40 {
        for x in 0..<40 {
          UIColor(hue: CGFloat((x * 17 + y * 31) % 100) / 100,
            saturation: 0.8, brightness: 0.9, alpha: 1).setFill()
          context.fill(CGRect(x: x * 10, y: y * 10, width: 10, height: 10))
        }
      }
    }
    let state = PlaybackCard.ContentState(title: String(repeating: "🎵", count: 900),
      artist: String(repeating: "שלום", count: 900), playing: true,
      engine: "engine", entry: "entry", position: 3, duration: 30, updated: .now)
    let writer = WidgetWriter(folder: nil)
    let activity = await writer.activityState(state, artwork: image.pngData())
    let data = try XCTUnwrap(activity.artworkData)
    let decoded = try XCTUnwrap(UIImage(data: data))
    XCTAssertLessThanOrEqual(decoded.size.width, 80)
    XCTAssertLessThanOrEqual(try JSONEncoder().encode(activity).count, 3800)
    XCTAssertEqual(activity.engine, state.engine)
    XCTAssertEqual(activity.entry, state.entry)
    XCTAssertNil(activity.artwork)
    let missing = await writer.activityState(state, artwork: nil)
    XCTAssertNil(missing.artworkData)
  }

  func testWidgetStoresOnlyCurrentSnapshotAndThumbnail() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let old = folder.appendingPathComponent("cover-old.jpg")
    try Data([1]).write(to: old)
    let unrelated = folder.appendingPathComponent("unrelated")
    try Data([2]).write(to: unrelated)
    let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400)).image { context in
      UIColor.blue.setFill()
      context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
    }
    let state = PlaybackCard.ContentState(title: "Track", artist: "Artist", playing: true,
      engine: "engine", entry: "entry", position: 3, duration: 30, updated: .now,
      artwork: "cover-current.jpg")
    try await WidgetWriter(folder: folder).write(state, artwork: image.pngData())
    let stored = try JSONDecoder().decode(PlaybackCard.ContentState.self,
      from: Data(contentsOf: folder.appendingPathComponent("playback.json")))
    XCTAssertEqual(stored, state)
    let thumbnail = try XCTUnwrap(UIImage(contentsOfFile: folder.appendingPathComponent("cover-current.jpg").path))
    XCTAssertLessThanOrEqual(thumbnail.size.width, 180)
    XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
    try await WidgetWriter(folder: folder).write(.empty, artwork: nil)
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("cover-current.jpg").path))
  }

  @MainActor func testWidgetSwitchChoosesWhosePlaybackLikeTheToggle() throws {
    let model = AppModel()
    let session = try EngineSession(profile: EngineProfile(name: "Mini", address: "127.0.0.1:9"), password: "")
    model.sessions = [session]
    model.choose(engine: session.id)
    model.switchSource(to: .iphone)
    XCTAssertTrue(model.browsingLocal)
    model.switchSource(to: .iphone)
    XCTAssertTrue(model.browsingLocal, "already this iPhone: nothing changes")
    model.switchSource(to: .server)
    XCTAssertFalse(model.browsingLocal)
    XCTAssertEqual(model.selected?.id, session.id, "back to the server browsed last")
    model.sessions = []
    model.choose(engine: AppModel.thisIPhone)
    model.switchSource(to: .server)
    XCTAssertTrue(model.browsingLocal, "no server to switch to")
  }

  @MainActor func testWidgetIsToldWhosePlaybackAndWhereTheServerPlays() throws {
    let model = AppModel()
    let session = try EngineSession(profile: EngineProfile(name: "Mini", address: "127.0.0.1:9"), password: "")
    session.outputs = [
      ["id": "upnp:kef", "name": "KEF Office", "selected": true, "online": true],
      ["id": "upnp:bath", "name": "Bath", "selected": false, "online": false, "icon": "bath"],
      ["id": "local", "name": "melody-mini", "selected": false, "online": true, "local": true],
    ]
    model.sessions = [session]
    model.choose(engine: session.id)
    var controls = model.currentWidgetControls
    XCTAssertFalse(controls.onThisIPhone)
    XCTAssertTrue(controls.hasServer)
    XCTAssertEqual(controls.serverName, session.displayName)
    // In the server's order, with the server's icons (ADR-0361).
    XCTAssertEqual(controls.outputs.map(\.name), ["KEF Office", "Bath", "melody-mini"])
    XCTAssertEqual(controls.outputs.map(\.symbol), ["hifispeaker", "bathtub", "desktopcomputer"])
    XCTAssertEqual(controls.selectedOutput?.id, "upnp:kef")
    XCTAssertEqual(controls.outputs[1].online, false)
    // On this iPhone: the last server's outputs, to switch to it by one.
    model.switchSource(to: .iphone)
    controls = model.currentWidgetControls
    XCTAssertTrue(controls.onThisIPhone)
    XCTAssertEqual(controls.playbackEngine, "offline")
    XCTAssertEqual(controls.outputEngine, session.id)
    XCTAssertEqual(controls.outputs.count, 3)
  }

  @MainActor func testThisIPhoneCanBeChosenWhileItsConnectionIsBeingMade() throws {
    let model = AppModel()
    model.phoneEnabled = true
    let phone: JSON = ["id": .string(model.phoneOutputID), "name": "Melody iPhone", "online": false]
    let other: JSON = ["id": "agent:porch", "name": "porch", "online": false]
    XCTAssertTrue(model.outputAvailable(phone), "this iPhone, offline only until it connects again")
    XCTAssertFalse(model.outputAvailable(other), "another output offline cannot be chosen")
    XCTAssertTrue(model.outputAvailable(["id": "upnp:kef", "online": true]))
    model.phoneEnabled = false
    XCTAssertFalse(model.outputAvailable(phone), "not a speaker: nothing to connect")
  }

  func testOutputIconsAreTheServersNamesAsSymbols() {
    XCTAssertEqual(OutputSymbol.name(icon: "bath", id: "upnp:x", local: false), "bathtub")
    XCTAssertEqual(OutputSymbol.name(icon: "living-room", id: "upnp:x", local: false), "sofa")
    XCTAssertEqual(OutputSymbol.name(icon: "", id: "local", local: true), "desktopcomputer")
    XCTAssertEqual(OutputSymbol.name(icon: "", id: "agent:Melody iPhone", local: false), "iphone")
    XCTAssertEqual(OutputSymbol.name(icon: "spaceship", id: "upnp:x", local: false), "hifispeaker")
    // Every icon the server offers has a symbol iOS draws.
    for name in ["speaker", "headphones", "tv", "computer", "laptop", "phone", "car", "radio",
      "living-room", "kitchen", "bath", "bedroom", "office", "garden", "music"] {
      let symbol = OutputSymbol.symbols[name]
      XCTAssertNotNil(symbol, name)
      XCTAssertNotNil(UIImage(systemName: symbol ?? ""), name)
    }
  }

  func testTheWidgetsListOfOutputsOpensClosesAndExpires() throws {
    WidgetPicker.set(open: true)
    XCTAssertNotNil(WidgetPicker.opened)
    WidgetPicker.set(open: false)
    XCTAssertNil(WidgetPicker.opened)
    UserDefaults(suiteName: WidgetFiles.group)?.set(Date().addingTimeInterval(-WidgetPicker.lasts - 1),
      forKey: "widgetPickerOpened")
    XCTAssertNil(WidgetPicker.opened, "closed by itself after a minute")
  }

  func testOutputsWrittenByAnOlderBuildStillRead() throws {
    let older = Data(#"{"id":"upnp:kef","name":"KEF","selected":true,"online":true}"#.utf8)
    let output = try JSONDecoder().decode(WidgetControls.Output.self, from: older)
    XCTAssertEqual(output.icon, "")
    XCTAssertEqual(output.symbol, "hifispeaker")
  }

  @MainActor func testAStaleWidgetCannotChooseAnOutput() async throws {
    let model = AppModel()
    let session = try EngineSession(profile: EngineProfile(name: "Mini", address: "127.0.0.1:9"), password: "")
    model.sessions = [session]
    model.choose(engine: session.id)
    do {
      try await model.selectWatchOutput("upnp:kef", outputEngine: "another-server", playbackEngine: session.id)
      XCTFail("An output of a server no longer shown must not be chosen")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("changed or disconnected"))
    }
  }

  /// Asked for the same stream at once -- played and fetched ahead -- the
  /// track is decoded once and every ask gets it, never "an item with the
  /// same name already exists".
  func testTheSameTrackAskedForAtOnceIsDecodedOnce() async throws {
    let fixture = Bundle(for: Self.self).url(forResource: "sine", withExtension: "opus")!
    let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".opus")
    try FileManager.default.copyItem(at: fixture, to: source)
    defer { try? FileManager.default.removeItem(at: source) }
    let files = AudioFiles()
    let results = try await withThrowingTaskGroup(of: URL.self) { group in
      for _ in 0..<4 { group.addTask { try await files.playable(source) } }
      return try await group.reduce(into: [URL]()) { $0.append($1) }
    }
    XCTAssertEqual(results.count, 4)
    XCTAssertEqual(Set(results).count, 1, "one file for the one track")
    XCTAssertTrue(FileManager.default.fileExists(atPath: results[0].path))
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: results[0].deletingLastPathComponent().path)
      .filter { $0.hasPrefix(results[0].lastPathComponent + ".") }
    XCTAssertEqual(leftovers, [], "no partial decode left behind")
    try? FileManager.default.removeItem(at: results[0])
  }

  func testTheMediumWidgetMovesToTheNextOutputOnline() {
    func output(_ id: String, selected: Bool = false, online: Bool = true) -> WidgetControls.Output {
      .init(id: id, name: id, selected: selected, online: online)
    }
    var controls = WidgetControls(onThisIPhone: false, serverName: "mini", hasServer: true,
      outputEngine: "s1", playbackEngine: "s1",
      outputs: [output("kef", selected: true), output("tv", online: false), output("bath"), output("kitchen")])
    XCTAssertEqual(controls.nextOutput?.id, "bath", "the next online, past an offline one")
    controls.outputs = [output("kef"), output("tv", online: false), output("bath"), output("kitchen", selected: true)]
    XCTAssertEqual(controls.nextOutput?.id, "kef", "round to the first")
    controls.outputs = [output("kef", selected: true)]
    XCTAssertNil(controls.nextOutput, "nowhere else to go")
    controls.outputs = [output("kef"), output("bath", selected: true)]
    controls.onThisIPhone = true
    XCTAssertEqual(controls.nextOutput?.id, "bath", "on this iPhone: back to the server where it played")
    controls.outputEngine = ""
    XCTAssertNil(controls.nextOutput, "no server to choose on")
  }

  func testWidgetControlsRoundTrip() throws {
    let controls = WidgetControls(onThisIPhone: false, serverName: "melody-mini", hasServer: true,
      outputEngine: "s1", playbackEngine: "s1",
      outputs: [.init(id: "upnp:kef", name: "KEF Office", selected: true, online: true)])
    let decoded = try JSONDecoder().decode(WidgetControls.self, from: JSONEncoder().encode(controls))
    XCTAssertEqual(decoded, controls)
    XCTAssertEqual(WidgetControls.empty.selectedOutput, nil)
  }

  @MainActor func testAServersOutputsChangingIsTold() throws {
    let session = try EngineSession(profile: EngineProfile(name: "Mini", address: "127.0.0.1:9"), password: "")
    var told = 0
    session.changed = { told += 1 }
    session.outputs = [["id": "local", "name": "melody-mini"]]
    session.outputs = [["id": "local", "name": "melody-mini"]]
    XCTAssertEqual(told, 1, "only a change is told")
  }

  @MainActor func testStaleWidgetCannotControlAnotherEngineOrOfflineOccurrence() async throws {
    let model = AppModel()
    model.speaker.owner = "offline"
    do {
      try await model.controlPlayback(.next, engine: "another-engine", entry: "old-entry")
      XCTFail("A stale engine must not receive a command")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("engine changed"))
    }
    do {
      try await model.controlPlayback(.next, engine: "offline", entry: "old-entry")
      XCTFail("An offline occurrence must match")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("track changed"))
    }
  }

  func testPlaybackSnapshotClockStopsWhenPausedAndClampsToDuration() {
    var state = PlaybackCard.ContentState(title: "Track", artist: "Artist", playing: false,
      engine: "engine", entry: "entry", position: 20, duration: 25,
      updated: Date().addingTimeInterval(-10))
    XCTAssertEqual(state.currentPosition, 20)
    state.playing = true
    XCTAssertEqual(state.currentPosition, 25)
  }
  @MainActor func testPasswordRoundTripUsesKeychain() throws {
    let id="test-"+UUID().uuidString
    defer {Passwords.remove(id)}
    try Passwords.save("first",id:id)
    XCTAssertEqual(Passwords.read(id),"first")
    try Passwords.save("updated",id:id)
    XCTAssertEqual(Passwords.read(id),"updated")
  }
  @MainActor func testOfflinePersistenceAndRealOpusPlaybackPreparation() async throws {
    let disk = DownloadDisk()
    let id = "test-" + UUID().uuidString
    let track = CatalogueEntry(["key": "raw-path", "title": "Sine", "duration_ms": 1000])
    let album = KeptAlbum(
      id: id, engineID: "test-engine",
      album: CatalogueEntry(["key": "album-key", "label": "Test album"]),
      tracks: [KeptTrack(item: track, file: "one.opus", ready: true)], bitrate: 192)
    do {
      try await disk.save(album)
      let fixture = Bundle(for: Self.self).url(forResource: "sine", withExtension: "opus")!
      let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".opus")
      try FileManager.default.copyItem(at: fixture, to: temporary)
      try await disk.publish(temporary, album: id, file: "one.opus")
      let albums = await disk.load()
      XCTAssertTrue(albums.contains { $0.id == id && $0.complete })
      let source = await disk.existing(id, file: "one.opus")!
      let playable = try await AudioFiles().playable(source)
      let asset = AVURLAsset(url: playable)
      let duration = try await asset.load(.duration)
      XCTAssertEqual(duration.seconds, 1, accuracy: 0.001)
      let playableValue = try await asset.load(.isPlayable)
      XCTAssertTrue(playableValue)
      try await disk.remove(id)
    } catch {
      try? await disk.remove(id)
      throw error
    }
  }
  @MainActor func testAgentCommandsPreserveSeparateEngineSeats() throws {
    let speaker = PhoneSpeaker()
    let endpoint = try Endpoint("127.0.0.1:6603")
    let paused: JSON = [
      "source": ["url": "http://127.0.0.1:6604/stream?path=one"], "play": false,
      "position_ms": 2500,
    ]
    _ = try speaker.handle(
      owner: "first", method: "audition.volume", params: ["percent": 0], endpoint: endpoint,
      engineID: "first")
    _ = try speaker.handle(
      owner: "first", method: "audition.load", params: paused, endpoint: endpoint, engineID: "first"
    )
    _ = try speaker.handle(
      owner: "first", method: "audition.seek", params: ["seconds": 5], endpoint: endpoint,
      engineID: "first")
    _ = try speaker.handle(
      owner: "second", method: "audition.volume", params: ["percent": 30], endpoint: endpoint,
      engineID: "second")
    XCTAssertEqual(speaker.snapshot("first")["volume_percent"].intValue, 0)
    XCTAssertEqual(speaker.snapshot("second")["volume_percent"].intValue, 30)
    XCTAssertEqual(speaker.snapshot("second")["state"].intValue, 0)
    _ = try speaker.handle(
      owner: "first", method: "audition.stop", params: [:], endpoint: endpoint, engineID: "first")
    XCTAssertEqual(speaker.snapshot("first")["state"].intValue, 0)
  }
}

@MainActor func XCTAssertThrowsErrorAsync<T>(
  _ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line,
  _ handler: (Error) -> Void
) async {
  do {
    _ = try await expression()
    XCTFail("Expected an error", file: file, line: line)
  } catch { handler(error) }
}
