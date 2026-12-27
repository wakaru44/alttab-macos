import XCTest
@testable import AltTab

/// Test-host hygiene: the app's startup must not run inside the XCTest host.
final class AppEnvironmentTests: XCTestCase {

    func testDetectsXCTestHost() {
        XCTAssertTrue(AppEnvironment.isUnitTestHost(["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]))
        XCTAssertTrue(AppEnvironment.isUnitTestHost(["XCTestBundlePath": "/tmp/AltTabTests.xctest"]))
        XCTAssertTrue(AppEnvironment.isUnitTestHost(["XCTestSessionIdentifier": "abc"]))
        XCTAssertFalse(AppEnvironment.isUnitTestHost(["HOME": "/Users/x"]))
        XCTAssertFalse(AppEnvironment.isUnitTestHost([:]))
    }

    func testCurrentProcess_isRecognisedAsTestHost() {
        XCTAssertTrue(AppEnvironment.isUnitTestHost())
    }

    func testTestHost_hasNoAppDelegate() {
        XCTAssertFalse(NSApp.delegate is AppDelegate,
                       "AppDelegate would prompt for Accessibility and install a live event tap during tests")
    }
}
