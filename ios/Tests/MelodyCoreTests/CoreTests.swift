// SPDX-License-Identifier: GPL-3.0-only
import XCTest

@testable import MelodyCore

final class CoreTests: XCTestCase {
  func testAutomaticReplayGainHonorsOtherClients() {
    var policy = AutomaticGain()
    XCTAssertEqual(
      policy.update(
        state: ["modes": ["random": false], "replay_gain": ["mode": "off"]], enabled: true,
        connected: true), .tell("album"))
    XCTAssertEqual(
      policy.update(
        state: ["modes": ["random": false], "replay_gain": ["mode": "album"]], enabled: true,
        connected: true), .nothing)
    XCTAssertEqual(
      policy.update(
        state: ["modes": ["random": false], "replay_gain": ["mode": "track"]], enabled: true,
        connected: true), .chosenElsewhere)
    policy = AutomaticGain()
    XCTAssertEqual(
      policy.update(
        state: ["modes": ["random": true], "replay_gain": ["mode": "album"]], enabled: true,
        connected: true), .tell("track"))
  }
  func testOpaquePathsAndLargeSequenceRoundTrip() throws {
    let document: JSON = [
      "path": .string(Data([255, 0, 100]).base64EncodedString()), "sequence": 9_007_199_254_740_993,
      "title": "שלום 🎵",
    ]
    XCTAssertEqual(try JSON.parse(document.data()), document)
  }
  func testFramingSplitInsideUTF8AndMultipleReplies() throws {
    var framer = LineFramer()
    let data = Data("{\"title\":\"שלום 🎵\"}\n{\"id\":2}\n".utf8)
    var lines: [Data] = []
    for byte in data { lines += try framer.append(Data([byte])) }
    XCTAssertEqual(lines.count, 2)
    XCTAssertEqual(try JSON.parse(lines[0])["title"].stringValue, "שלום 🎵")
  }
  func testEndpointsKeepTicketEncodingAndProxyOrigin() throws {
    XCTAssertEqual(try Endpoint("192.168.1.111").port, 6603)
    XCTAssertEqual(try Endpoint("[::1]:6603").host, "::1")
    let proxy = try Endpoint("wss://music.example.org")
    XCTAssertEqual(
      try proxy.streamURL(port: 6604, query: "path=a%2Bb%3D&ticket=x").absoluteString,
      "https://music.example.org:443/stream?path=a%2Bb%3D&ticket=x")
    XCTAssertThrowsError(try Endpoint("host:70000"))
    XCTAssertThrowsError(try Endpoint("host/unsafe"))
  }
  func testQueueEntriesUseFreshOccurrenceIdentitiesAndPreserveRawPath() {
    let track = CatalogueEntry([
      "key": "//4=", "title": "One", "label": "One", "artist": "Artist", "album": "Album",
      "duration_ms": 1000,
    ])
    let first = track.queueEntry()
    let second = track.queueEntry()
    XCTAssertNotEqual(first["entry"], second["entry"])
    XCTAssertEqual(first["path"].stringValue, "//4=")
  }
  func testRealOpusDecodeIsTrimmedToOneSecond() throws {
    let input = Bundle.module.url(
      forResource: "sine", withExtension: "opus", subdirectory: "Fixtures")!
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: output) }
    try OggOpus.decode(input: input, output: output)
    let data = try Data(contentsOf: output)
    XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "RIFF")
    XCTAssertEqual(data.count, 44 + 48000 * 2 * 4)
    let signal = data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    XCTAssertGreaterThan(signal.map { abs($0) }.max()!, 0.01)
  }
  func testOpusWithACoverSizedMetadataHeaderDecodes() throws {
    // Converted files carry their cover in OpusTags: 100 KB here, over
    // several Ogg pages, as in files the library export sends.
    let input = Bundle.module.url(
      forResource: "sine-big-tags", withExtension: "opus", subdirectory: "Fixtures")!
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString + ".wav")
    defer { try? FileManager.default.removeItem(at: output) }
    try OggOpus.decode(input: input, output: output)
    XCTAssertEqual(try Data(contentsOf: output).count, 44 + 48000 * 2 * 4)
  }
  func testCorruptOpusDoesNotPublishValidAudio() throws {
    let input = Bundle.module.url(
      forResource: "sine", withExtension: "opus", subdirectory: "Fixtures")!
    var bytes = try Data(contentsOf: input)
    bytes[100] ^= 1
    let corrupt = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let output = corrupt.appendingPathExtension("wav")
    defer {
      try? FileManager.default.removeItem(at: corrupt)
      try? FileManager.default.removeItem(at: output)
    }
    try bytes.write(to: corrupt)
    XCTAssertThrowsError(try OggOpus.decode(input: corrupt, output: output))
  }
}
