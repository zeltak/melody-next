// SPDX-License-Identifier: GPL-3.0-only
import MelodyCore
import XCTest

final class OpusMetadataTests: XCTestCase {
  func fixture(_ name: String) -> URL {
    Bundle.module.url(forResource: name, withExtension: "opus", subdirectory: "Fixtures")!
  }

  func testCommentsCoverAndTimedLyricsAreReadFromTheFile() throws {
    let metadata = try OpusMetadata.read(fixture("sine-tagged"))
    XCTAssertEqual(metadata.comments["TITLE"], ["Sine"])
    let cover = try XCTUnwrap(metadata.picture)
    XCTAssertTrue(cover.starts(with: Data([0x89, 0x50, 0x4E, 0x47])), "the embedded PNG")
    let lyrics = try XCTUnwrap(metadata.lyrics)
    XCTAssertTrue(lyrics.synced)
    XCTAssertEqual(lyrics.lines.map(\.text), ["First line", "Second line"])
    XCTAssertEqual(lyrics.lines.map(\.time_ms), [100, 600])
    XCTAssertEqual(lyrics.currentLine(at: 0.7), 1)
  }

  func testAFileWithoutThemHasNeither() throws {
    let metadata = try OpusMetadata.read(fixture("sine"))
    XCTAssertNil(metadata.picture)
    XCTAssertNil(metadata.lyrics)
  }

  func testAMetadataHeaderOverSeveralPagesIsRead() throws {
    let metadata = try OpusMetadata.read(fixture("sine-big-tags"))
    XCTAssertEqual(metadata.comments["COVER_PADDING"]?.first?.count, 100000)
  }

  func testPlainLyricsStayAsTheyAre() {
    let lyrics = TrackLyrics(text: "I'm not in love\nSo don't forget it\n\nIt's just a silly phase", source: "tag:lyrics")
    XCTAssertFalse(lyrics.synced)
    XCTAssertEqual(lyrics.lines.count, 4)
    XCTAssertNil(lyrics.currentLine(at: 10))
    let twice = TrackLyrics(text: "[00:01.00][00:05.50]Chorus\n[00:03.00]Verse", source: "tag:lyrics")
    XCTAssertEqual(twice.lines.map(\.text), ["Chorus", "Verse", "Chorus"])
  }
}
