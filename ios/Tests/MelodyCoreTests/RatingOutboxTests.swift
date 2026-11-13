// SPDX-License-Identifier: GPL-3.0-only
import MelodyCore
import XCTest

final class RatingOutboxTests: XCTestCase {
  func change(_ rating: Int, base: Int, key: String = "k") -> PendingRating {
    PendingRating(engine: "mini", key: key, title: "Song", rating: rating, base: base)
  }

  func testAChangeIsSentWhenTheEngineStillHasWhatThePhoneKnew() {
    XCTAssertEqual(RatingOutbox.resolve(change(10, base: 6), server: 6), .send)
    XCTAssertEqual(RatingOutbox.resolve(change(0, base: 6), server: 6), .send)  // a cleared rating too
  }

  func testNothingIsSentWhenTheEngineAlreadyAgrees() {
    XCTAssertEqual(RatingOutbox.resolve(change(10, base: 6), server: 10), .done)
  }

  func testARatingChangedElsewhereMeanwhileIsAClashNotOverwritten() {
    XCTAssertEqual(RatingOutbox.resolve(change(10, base: 6), server: 8), .clash(server: 8))
  }

  func testRatingAgainKeepsTheFirstBaseAndUndoingRemovesTheChange() {
    var list = RatingOutbox.record(change(8, base: 6), into: [])
    list = RatingOutbox.record(change(10, base: 8), into: list)
    XCTAssertEqual(list.map(\.rating), [10])
    XCTAssertEqual(list.map(\.base), [6])
    list = RatingOutbox.record(change(6, base: 10), into: list)
    XCTAssertTrue(list.isEmpty)
    XCTAssertTrue(RatingOutbox.record(change(6, base: 6), into: []).isEmpty)
    let two = RatingOutbox.record(change(4, base: 2, key: "other"), into: RatingOutbox.record(change(8, base: 6), into: []))
    XCTAssertEqual(two.count, 2)
  }
}
