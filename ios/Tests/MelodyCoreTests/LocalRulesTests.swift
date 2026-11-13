// SPDX-License-Identifier: GPL-3.0-only
import MelodyCore
import XCTest

final class LocalRulesTests: XCTestCase {
  func track(_ title: String, _ rating: Int, artist: String = "Artist", album: String = "Album",
             date: String = "1975", number: Int = 1) -> LocalTrackFacts {
    LocalTrackFacts(title: title, artist: artist, album: album, date: date, rating: rating, trackNumber: number)
  }

  func testRatingsMatchAsTheEngineDoes() throws {
    let five = track("Five stars", 10), four = track("Four", 8), three = track("Three", 6), none = track("Unrated", 0)
    let r5 = try LocalQuery.parse("rating GREATER 8")
    XCTAssertEqual([five, four, three, none].map(r5.matches), [true, false, false, false])
    let r345 = try LocalQuery.parse("rating GREATER 5")
    XCTAssertEqual([five, four, three, none].map(r345.matches), [true, true, true, false])
    XCTAssertEqual([five, none].map(try LocalQuery.parse("rating MISSING").matches), [false, true])
    XCTAssertFalse(try LocalQuery.parse("rating LESS 5").matches(none))  // unrated is not "less"
    XCTAssertFalse(try LocalQuery.parse("rating EQUAL 0").matches(none))
  }

  func testTextYearsAndLogic() throws {
    let song = track("Dream On", 8, artist: "Aerosmith", album: "Aerosmith", date: "1973-01-05")
    XCTAssertTrue(try LocalQuery.parse("artist HAS aero AND date LESS 1980").matches(song))
    XCTAssertTrue(try LocalQuery.parse("title IS \"dream on\"").matches(song))
    XCTAssertTrue(try LocalQuery.parse("NOT (album HAS \"greatest\" OR rating LESS 6)").matches(song))
    XCTAssertFalse(try LocalQuery.parse("artist IS aero").matches(song))
    XCTAssertTrue(try LocalQuery.parse("ALL").matches(song))
  }

  func testWhatNeedsTheServerIsRefusedNotGuessed() {
    for query in ["HISTORY(dayssinceplayed) GREATER 365", "dayssinceadded LESS 31 SORT BY $num($info(dayssinceadded),6)",
                  "genre HAS jazz", "rating GREATER", "(rating GREATER 5", "rating BETWEEN 5"] {
      XCTAssertThrowsError(try LocalQuery.parse(query), query)
    }
  }

  func testAShuffledRuleTakesItsLimitFromTheMatches() throws {
    let items = (1...200).map { track("Song \($0)", $0 % 2 == 0 ? 10 : 4) }
    var random = SystemRandomNumberGenerator()
    let rule = DynamicRule(id: "r5", name: "r5", query: "rating GREATER 8", limit: 50, shuffle: true)
    let picked = try LocalSelection.choose(rule, from: items, facts: { $0 }, random: &random)
    XCTAssertEqual(picked.count, 50)
    XCTAssertTrue(picked.allSatisfy { $0.rating == 10 })
    XCTAssertEqual(Set(picked.map(\.title)).count, 50)
  }

  func testRandomAlbumAndArtistGrouping() throws {
    var items: [LocalTrackFacts] = []
    for album in 1...5 { for number in 1...4 { items.append(track("T\(number)", 6, artist: "A\(album % 2)", album: "Album \(album)", number: number)) } }
    var random = SystemRandomNumberGenerator()
    let album = DynamicRule(id: "a", name: "Random album", query: "ALL", limit: 500, shuffle: false,
                            groupBy: "%albumartist% — %album% %date%", groups: 1)
    let one = try LocalSelection.choose(album, from: items, facts: { $0 }, random: &random)
    XCTAssertEqual(one.count, 4)
    XCTAssertEqual(Set(one.map(\.album)).count, 1)
    XCTAssertEqual(one.map(\.trackNumber), [1, 2, 3, 4])  // an album plays in order
    let artists = DynamicRule(id: "b", name: "Random artists", query: "ALL", limit: 30, shuffle: true,
                              groupBy: "%albumartist%", groups: 10, perGroup: 3)
    let picked = try LocalSelection.choose(artists, from: items, facts: { $0 }, random: &random)
    XCTAssertEqual(picked.count, 6)  // two artists here, three each
    XCTAssertThrowsError(try LocalSelection.choose(
      DynamicRule(id: "c", name: "x", query: "ALL", limit: 5, shuffle: true, groupBy: "%genre%"),
      from: items, facts: { $0 }, random: &random))
  }

  func testRulesAreReadFromTheEngine() {
    let rule = DynamicRule(["id": "e1", "name": "r5", "query": "rating GREATER 8", "limit": 50, "shuffle": true,
                            "group_by": "", "groups": 0, "per_group": 0])
    XCTAssertEqual(rule, DynamicRule(id: "e1", name: "r5", query: "rating GREATER 8", limit: 50, shuffle: true))
  }
}
