import AppKit

/// Opens the System Settings pane where audio capture for catLight is allowed (Privacy & Security).
enum MusicSettings {
    @MainActor
    static func openAudioCapturePrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
    }
}
