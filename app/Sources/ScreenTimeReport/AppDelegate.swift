import AppKit
import WebKit

/// Shows the dashboard in a window. Closing the window quits the app.
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKDownloadDelegate {
    private let url: URL
    private let showWindow: Bool
    private var window: NSWindow?
    private var webView: WKWebView?

    init(url: URL, showWindow: Bool) {
        self.url = url
        self.showWindow = showWindow
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard showWindow else { return }
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.navigationDelegate = self
        self.webView = webView
        webView.load(URLRequest(url: url))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Hours Gone"
        window.contentView = webView
        window.setFrameAutosaveName("main")
        if !window.setFrameUsingName("main") { window.center() }
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        UpdateCheck.run()
    }

    /// The menu item "Reload" (⌘R). The page swaps in the new data and keeps its view.
    /// A full reload is the fallback, for example on the error page.
    @objc func reloadReport(_ sender: Any?) {
        let script = "return typeof refreshData === 'function' ? await refreshData().then(() => true, () => false) : false"
        webView?.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { [weak self] result in
            if case .success(let ok) = result, ok as? Bool == true { return }
            self?.webView?.reload()
        }
    }

    /// The menu item "Check for Updates…". It sends a request only when the user clicks it.
    @objc func checkForUpdatesNow(_ sender: Any?) { UpdateCheck.run(manual: true) }

    /// The menu item "Check for Updates on Launch". Turning it on checks at once.
    @objc func toggleUpdateCheck(_ sender: NSMenuItem) {
        UpdateCheck.enabled.toggle()
        sender.state = UpdateCheck.enabled ? .on : .off
        UpdateCheck.run()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: - Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.shouldPerformDownload {
            decisionHandler(.download)
        } else if let target = action.request.url, !["http", "blob", "about"].contains(target.scheme ?? "") {
            NSWorkspace.shared.open(target)  // for example the System Settings link
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    // MARK: - Downloads (the CSV and JSON exports)

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFilename
        panel.begin { result in completionHandler(result == .OK ? panel.url : nil) }
    }
}

/// The menu bar: app, edit (copy and paste in text fields), and window.
func makeMainMenu(updates: AppDelegate) -> NSMenu {
    func menu(_ title: String, _ items: [(String, Selector, String)]) -> NSMenuItem {
        let submenu = NSMenu(title: title)
        items.forEach { submenu.addItem(withTitle: $0.0, action: $0.1, keyEquivalent: $0.2) }
        let item = NSMenuItem()
        item.submenu = submenu
        return item
    }
    let main = NSMenu()
    let appMenu = menu("Hours Gone", [
        ("Check for Updates…", #selector(AppDelegate.checkForUpdatesNow(_:)), ""),
        ("Check for Updates on Launch", #selector(AppDelegate.toggleUpdateCheck(_:)), ""),
        ("Quit", #selector(NSApplication.terminate(_:)), "q"),
    ])
    if let items = appMenu.submenu?.items {
        items[0].target = updates
        items[1].target = updates
        items[1].state = UpdateCheck.enabled ? .on : .off
    }
    main.addItem(appMenu)
    main.addItem(menu("Edit", [
        ("Cut", #selector(NSText.cut(_:)), "x"),
        ("Copy", #selector(NSText.copy(_:)), "c"),
        ("Paste", #selector(NSText.paste(_:)), "v"),
        ("Select All", #selector(NSText.selectAll(_:)), "a"),
    ]))
    let viewMenu = menu("View", [("Reload", #selector(AppDelegate.reloadReport(_:)), "r")])
    viewMenu.submenu?.items[0].target = updates
    main.addItem(viewMenu)
    main.addItem(menu("Window", [
        ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ("Close", #selector(NSWindow.performClose(_:)), "w"),
    ]))
    return main
}
