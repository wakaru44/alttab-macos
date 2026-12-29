//
//  PreferencesMenu.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Status bar dropdown menu with "Launch at Login" toggle (via SMAppService
//  on macOS 13+), About dialog, and Quit. Attached to the NSStatusItem
//  created by AppDelegate.
//
//  Author:  Sergio Farfan <sergio.farfan@gmail.com>
//  Version: 1.1.0
//  Date:    2026-03-17
//  License: MIT
//

import Cocoa
import ServiceManagement

/// The status bar dropdown: Settings, Launch at Login, About, Quit. Owns the lazily created Settings window.
/// Main actor: menus, alerts and windows (08-05).
@MainActor
final class PreferencesMenu {

    /// The menu to attach to the status item.
    let menu: NSMenu
    /// Created on first use and kept, so reopening Settings reuses the same window.
    var settingsWindowController: SettingsWindowController?

    init() {
        menu = NSMenu()

        let settingsItem = NSMenuItem(title: "Settings...",
                                      action: #selector(showSettings(_:)),
                                      keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())

        let launchItem = NSMenuItem(title: "Launch at Login",
                                    action: #selector(toggleLaunchAtLogin(_:)),
                                    keyEquivalent: "")
        launchItem.target = self
        launchItem.state = Self.isLaunchAtLoginEnabled ? .on : .off
        menu.addItem(launchItem)

        menu.addItem(NSMenuItem.separator())

        let aboutItem = NSMenuItem(title: "About AltTab",
                                   action: #selector(showAbout(_:)),
                                   keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit AltTab",
                                  action: #selector(quitApp(_:)),
                                  keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    /// Debug-only items go first, above Settings (Save Trace…, 08-02).
    func addDebugItem(title: String, target: AnyObject, action: Selector) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        menu.insertItem(NSMenuItem.separator(), at: 0)
        menu.insertItem(item, at: 0)
    }

    // MARK: - Compatibility

    /// First in the menu when this macOS lacks the window-ID function (`WindowIDLookup`, 08-10).
    func addCompatibilityWarning() {
        let item = NSMenuItem(title: "Limited on this macOS version…", action: #selector(showCompatibility(_:)),
                              keyEquivalent: "")
        item.target = self
        menu.insertItem(NSMenuItem.separator(), at: 0)
        menu.insertItem(item, at: 0)
    }

    @objc private func showCompatibility(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = "AltTab is limited on this macOS version"
        alert.informativeText = "This macOS version no longer has a function AltTab uses to identify windows. "
            + "AltTab still lists windows, but switching may open only the app, and minimized windows may not be "
            + "restored. Check for a newer version of AltTab."
        alert.runModal()
    }

    // MARK: - Launch at Login

    // The menu checkmark is set once at init; it is not updated when the Settings checkbox changes (Q8).
    private static var isLaunchAtLoginEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        if #available(macOS 13.0, *) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                    sender.state = .off
                } else {
                    try SMAppService.mainApp.register()
                    sender.state = .on
                }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Failed to update Login Item"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    // MARK: - Settings

    @objc private func showSettings(_ sender: NSMenuItem) {
        NSLog("PreferencesMenu: Opening Settings window...")
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController()
            NSLog("PreferencesMenu: Created new SettingsWindowController")
        }
        settingsWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSLog("PreferencesMenu: Settings window shown")
    }

    @objc private func showAbout(_ sender: NSMenuItem) {
        let alert = NSAlert()
        alert.messageText = "AltTab"
        alert.informativeText = "Windows-style window switcher for macOS.\nVersion 1.0"
        alert.runModal()
    }

    @objc private func quitApp(_ sender: NSMenuItem) {
        NSApp.terminate(nil)
    }
}
