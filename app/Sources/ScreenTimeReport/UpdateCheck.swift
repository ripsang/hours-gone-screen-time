import AppKit
import Core

/// The opt-in update check. It is off by default.
/// One request to the GitHub releases API. The request has no Screen Time data.
enum UpdateCheck {
    private static let key = "checkForUpdates"
    private static let api = URL(string: "https://api.github.com/repos/ripsang/hours-gone-screen-time/releases/latest")!

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Ask GitHub for the latest release.
    /// The automatic check shows an alert only when a newer version exists.
    /// The manual check (`manual: true`) ignores the setting and always shows a result.
    static func run(manual: Bool = false) {
        guard enabled || manual else { return }
        guard let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else {
            if manual { message("Cannot check for updates", "This build has no version number.") }
            return
        }
        var request = URLRequest(url: api, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, _, _ in
            struct Release: Decodable { let tag_name: String; let html_url: URL }
            DispatchQueue.main.async {
                guard let data, let release = try? JSONDecoder().decode(Release.self, from: data),
                      release.html_url.host == "github.com" else {
                    if manual { message("Cannot check for updates", "Check your internet connection. Then try again.") }
                    return
                }
                if isNewer(release.tag_name, than: current) {
                    alert(release.tag_name, release.html_url, current: current)
                } else if manual {
                    message("You are up to date", "You have the latest version: \(current).")
                }
            }
        }.resume()
    }

    private static func message(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static func alert(_ tag: String, _ page: URL, current: String) {
        let alert = NSAlert()
        alert.messageText = "A new version is available: \(tag)"
        alert.informativeText = "You have version \(current)."
        alert.addButton(withTitle: "Open the download page")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
    }
}
