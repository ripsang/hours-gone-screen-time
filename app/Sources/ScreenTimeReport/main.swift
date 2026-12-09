import AppKit
import Core
import Foundation

let defaultPort: UInt16 = 38417

// MARK: - Options

let arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

/// The report template and the default categories: inside the app, or next to the repository.
func resource(_ name: String, repoPath: String) -> URL {
    let root = URL(fileURLWithPath: option("--root") ?? "..")
    let candidates = [Bundle.main.resourceURL?.appendingPathComponent(name),
                      root.appendingPathComponent(repoPath)].compactMap { $0 }
    return candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
}

let service = ReportService(
    stream: ReportService.defaultStream,
    syncDB: ReportService.defaultSyncDB,
    dataDir: URL(fileURLWithPath: option("--data-dir")
        ?? NSString(string: "~/Library/Application Support/ScreenTimeReport").expandingTildeInPath),
    template: resource("report.html", repoPath: "shared/report.html"),
    defaultCategories: resource("categories.default.json", repoPath: "shared/categories.default.json"),
    defaultAppNames: resource("app-names.default.json", repoPath: "shared/app-names.default.json")
)

var listeningPort: UInt16 = 0

// MARK: - Pages

func errorPage(_ error: Error) -> String {
    """
    <!DOCTYPE html><meta charset="utf-8"><title>Screen Time</title>
    <body style="font:16px/1.5 system-ui;max-width:36em;margin:4em auto;padding:0 1em">
    <h1>Cannot read the data</h1><p>\(String(describing: error).replacingOccurrences(of: "<", with: "&lt;"))</p>
    <p>This app needs Full Disk Access to read the Screen Time data.</p>
    <ol><li>Open <a href="x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles">\
    Privacy &amp; Security → Full Disk Access</a>.</li>
    <li>Turn on this app. Add it with the + button if it is not in the list.</li>
    <li>Quit and open the app again.</li></ol>
    <p><button onclick="location.reload()">Try again</button></p></body>
    """
}

/// Only the report page, loaded from this server, may save an edit.
/// A page of another site cannot send the JSON type or the right Origin.
func canSave(_ request: Request, port: UInt16) -> Bool {
    let host = "127.0.0.1:\(port)"
    let origin = request.headers["origin"] ?? "http://\(host)"
    return request.headers["host"] == host && origin == "http://\(host)"
        && (request.headers["content-type"] ?? "").hasPrefix("application/json")
}

func handle(_ request: Request) -> Response {
    // A page of another site can reach this server by DNS rebinding. Its Host differs.
    guard request.headers["host"] == "127.0.0.1:\(listeningPort)" else {
        return Response(status: 403, type: "text/plain", body: "forbidden")
    }
    switch (request.method, request.path) {
    case ("GET", "/"):
        do { return Response(body: try service.html()) } catch { return Response(status: 500, body: errorPage(error)) }
    case ("POST", "/map"):
        struct Edit: Decodable { let tab, key, value: String }
        guard canSave(request, port: listeningPort) else { return Response(status: 403, type: "text/plain", body: "forbidden") }
        guard let edit = try? JSONDecoder().decode(Edit.self, from: request.body),
              (try? service.save(tab: edit.tab, key: edit.key, value: edit.value)) != nil else {
            return Response(status: 400, type: "text/plain", body: "bad request")
        }
        return Response(status: 204, type: "text/plain")
    default: return Response(status: 404, type: "text/plain", body: "not found")
    }
}

// MARK: - Run

if let path = option("--html") {  // write the report once and exit
    do { try service.html().write(toFile: path, atomically: false, encoding: .utf8) } catch { fail("\(error)") }
    exit(0)
}

let port = option("--port").flatMap { UInt16($0) } ?? defaultPort
let server = Server(handler: handle)
guard let actualPort = server.start(port: port) else { fail("no free port from \(port)") }
listeningPort = actualPort
let url = URL(string: "http://127.0.0.1:\(actualPort)/")!
FileHandle.standardError.write(Data("serving \(url)\n".utf8))

// --no-window: serve only, for tests with curl.
let delegate = AppDelegate(url: url, showWindow: !arguments.contains("--no-window"))
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.regular)
app.mainMenu = makeMainMenu(updates: delegate)
app.run()
