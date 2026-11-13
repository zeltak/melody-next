// SPDX-License-Identifier: GPL-3.0-only
import XCTest

final class MelodyUITests: XCTestCase {
  func testWatchConnectionStatusIsVisibleInPhoneSettings() {
    let app = XCUIApplication()
    app.launchArguments = ["--demo"]
    app.launch()
    XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
    app.buttons["Settings"].tap()
    XCTAssertTrue(app.staticTexts["watch-connection-status"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["watch-connection-status"].label.isEmpty)
  }
  func testCompactTransportAndLyricsOverlay() {
    let app = XCUIApplication()
    app.launchArguments = ["--demo"]
    app.launch()
    XCTAssertTrue(app.buttons["Previous"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Next"].exists)
    let output = app.buttons["Where it plays"]
    XCTAssertTrue(output.exists)
    XCTAssertGreaterThan(output.frame.midX, app.buttons["Next"].frame.midX)
    XCTAssertLessThan(abs(app.buttons["Play"].frame.midX - app.frame.midX), 5)
    let artwork = app.buttons["compact-artwork"]
    let metadata = app.buttons["compact-now-playing"]
    XCTAssertTrue(artwork.exists)
    XCTAssertGreaterThan(artwork.frame.height, 110)
    XCTAssertLessThan(artwork.frame.minX, metadata.frame.minX)
    XCTAssertLessThan(metadata.frame.maxY, app.buttons["Play"].frame.midY)
    XCTAssertGreaterThanOrEqual(app.buttons["Play"].frame.height, 50)
    XCTAssertGreaterThanOrEqual(app.buttons["Next"].frame.height, 50)
    XCTAssertGreaterThan(output.frame.minX, app.buttons["Next"].frame.maxX)
    app.buttons["compact-now-playing"].tap()
    let lyrics = app.buttons["lyrics-toggle"]
    XCTAssertTrue(lyrics.waitForExistence(timeout: 5))
    if !lyrics.isHittable { app.swipeUp() }
    lyrics.tap()
    XCTAssertTrue(app.staticTexts["No lyrics"].waitForExistence(timeout: 5))
    lyrics.tap()
    XCTAssertFalse(app.staticTexts["No lyrics"].exists)
  }
  func testLiveLibraryWithoutChangingPlayback() throws {
    guard let password = ProcessInfo.processInfo.environment["MELODY_LIVE_PASSWORD"] else {
      throw XCTSkip("Live server credentials were not supplied.")
    }
    let app = XCUIApplication()
    app.launch()
    guard app.secureTextFields["Melody password"].waitForExistence(timeout: 10) else {
      throw XCTSkip("A profile is already configured.")
    }
    app.secureTextFields["Melody password"].tap()
    app.secureTextFields["Melody password"].typeText(password)
    app.swipeUp()
    app.buttons["Connect"].tap()
    XCTAssertTrue(app.secureTextFields["Melody password"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.buttons["foobar"].waitForExistence(timeout: 20))
    XCTAssertTrue(app.tabBars.buttons["Library"].exists)
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'artist-row-'")).firstMatch.waitForExistence(timeout: 20))
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "Live Melody library"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
  func testInitialSetupAndOfflineNavigation() {
    let app = XCUIApplication()
    app.launch()
    if app.buttons["Cancel"].waitForExistence(timeout: 10) { app.buttons["Cancel"].tap() }
    XCTAssertTrue(app.tabBars.buttons["Library"].exists)
    app.tabBars.buttons["Downloads"].tap()
    XCTAssertTrue(app.staticTexts["Music that stays with you"].waitForExistence(timeout: 5))
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "Melody iOS Downloads"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
