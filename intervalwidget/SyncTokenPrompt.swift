//
//  SyncTokenPrompt.swift
//  intervalwidget
//
//  Tiny alert with a secure field to store the sync token in the Keychain.
//

import AppKit

@MainActor
enum SyncTokenPrompt {
    /// Returns true if a token was saved.
    @discardableResult
    static func show() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Sync token"
        alert.informativeText = "Paste the token for \(SyncSettings.serverURL). Leave empty to turn sync off."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        // ⌘V doesn't reach an NSAlert in this menu-bar-only app, so prefill a token-looking clipboard.
        let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if clip.count >= 32, clip.allSatisfy(\.isHexDigit) { field.stringValue = clip; alert.informativeText += "\nFilled in from your clipboard." }
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        SyncSettings.token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return true
    }
}
