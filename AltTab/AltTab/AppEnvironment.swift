import Foundation

/// Facts about the process the app runs in.
/// Detects the host by environment variables set by xcodebuild/XCTest, not by linking XCTest into the app.
enum AppEnvironment {

    /// True when this process is the host of an XCTest bundle (`make test`). The app's startup
    /// (status item, Accessibility prompt, global event tap, AX observers) must not run then.
    static func isUnitTestHost(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
    }
}
