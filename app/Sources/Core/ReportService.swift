import Foundation

/// Reads Biome, updates the map files in `dataDir`, and renders the HTML report.
public struct ReportService {
    public let stream: URL
    public let syncDB: URL
    public let dataDir: URL
    public let template: URL
    public let defaultCategories: URL
    public let defaultAppNames: URL

    public init(stream: URL, syncDB: URL, dataDir: URL, template: URL, defaultCategories: URL, defaultAppNames: URL) {
        self.stream = stream
        self.syncDB = syncDB
        self.dataDir = dataDir
        self.template = template
        self.defaultCategories = defaultCategories
        self.defaultAppNames = defaultAppNames
    }

    public static let defaultStream = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Biome/streams/restricted/App.InFocus")
    public static let defaultSyncDB = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Biome/sync/sync.db")

    /// Save one edit of the report to its map file. `tab` is "app", "cat", or "dev".
    public func save(tab: String, key: String, value: String) throws {
        let files = ["app": "app-names.json", "cat": "categories.json", "dev": "device-names.json"]
        guard let file = files[tab] else { throw SaveError.unknownTab(tab) }
        try setMapValue(dataDir.appendingPathComponent(file), key: key, value: value)
    }

    public func html() throws -> String {
        let sessions = try biomeSessions(stream: stream, syncDB: syncDB)
        let defaults = loadMap(defaultCategories)
        let defaultNames = loadMap(defaultAppNames)
        let namesFile = dataDir.appendingPathComponent("app-names.json")
        let categoriesFile = dataDir.appendingPathComponent("categories.json")
        let devicesFile = dataDir.appendingPathComponent("device-names.json")
        let apps = Set(sessions.map(\.app))
        try addMissingKeys(namesFile, seen: apps.subtracting(defaultNames.keys))
        try addMissingKeys(categoriesFile, seen: apps.subtracting(defaults.keys))
        try addMissingKeys(devicesFile, seen: Set(sessions.map(\.device)))
        let payload = buildPayload(
            sessions: sessions,
            categories: defaults.merging(loadMap(categoriesFile)) { _, user in user },
            names: defaultNames.merging(loadMap(namesFile)) { _, user in user },
            deviceNames: loadMap(devicesFile)
        )
        return try renderReport(template: String(contentsOf: template, encoding: .utf8), payload: payload)
    }
}

public enum SaveError: Error {
    case unknownTab(String)
}
