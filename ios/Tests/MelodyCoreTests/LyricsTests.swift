// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import MelodyCore

final class LyricsTests: XCTestCase {
  func testAbsentAndMalformedLyricsAreDifferent() throws {
    XCTAssertNil(try TrackLyrics(response: ["lyrics": nil]))
    XCTAssertThrowsError(try TrackLyrics(response: ["lyrics": ["source": "tag:LYRICS"]]))
  }
  func testPlainTagLyricsPreserveLineBreaksAndUnicode() throws {
    let lyrics = try XCTUnwrap(TrackLyrics(response: ["lyrics": [
      "source": "tag:LYRICS", "synced": false,
      "lines": [["text": "שלום\nSecond line"], ["text": ""], ["text": "🎵"]],
    ]]))
    XCTAssertEqual(lyrics.lines.map(\.text), ["שלום\nSecond line", "", "🎵"])
    XCTAssertNil(lyrics.currentLine(at: 20))
  }
  func testEngineTimingsHighlightAfterIntroAndAfterSeek() throws {
    let lyrics = try XCTUnwrap(TrackLyrics(response: ["lyrics": [
      "source": "tag:LYRICS", "synced": true,
      "lines": [["text": "First", "time_ms": 1500], ["text": "Second", "time_ms": 4000]],
    ]]))
    XCTAssertNil(lyrics.currentLine(at: 1.49))
    XCTAssertEqual(lyrics.currentLine(at: 1.5), 0)
    XCTAssertEqual(lyrics.currentLine(at: 4), 1)
    XCTAssertEqual(lyrics.currentLine(at: 2), 0)
    XCTAssertNil(lyrics.currentLine(at: .nan))
  }
}
