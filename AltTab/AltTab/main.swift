//
//  main.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Application entry point. Creates the NSApplication instance and wires
//  the AppDelegate manually (no storyboard/nib). This is the standard
//  pattern for programmatic-only macOS menu bar utilities.
//  As an XCTest host the app runs without its delegate: no status item,
//  no Accessibility prompt, no global event tap while tests run.
//
//  Author:  Sergio Farfan <sergio.farfan@gmail.com>
//  Version: 1.1.0
//  Date:    2026-03-17
//  License: MIT
//

import Cocoa

let app = NSApplication.shared
// Why nil under tests: the app is the XCTest host, and its startup (Accessibility prompt, global event tap,
// status item) must not run during `make test`. The delegate is kept in a global so it outlives `app.run()`
// setup: `NSApplication.delegate` is weak.
let delegate: AppDelegate? = AppEnvironment.isUnitTestHost() ? nil : AppDelegate()
app.delegate = delegate
app.run()
