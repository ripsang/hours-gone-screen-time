import Foundation

/// Read a map file. Entries with an empty value are not filled in yet, so they are skipped.
public func loadMap(_ url: URL) -> [String: String] {
    guard let data = try? Data(contentsOf: url) else { return [:] }
    guard let table = try? JSONDecoder().decode([String: String].self, from: data) else {
        warn("\(url.lastPathComponent) is not a JSON map of strings, skipped")
        return [:]
    }
    return table.filter { !$0.value.isEmpty }
}

private func quote(_ text: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    return String(decoding: (try? encoder.encode(text)) ?? Data(), as: UTF8.self)
}

private func readMap(_ url: URL) throws -> [String: String] {
    guard let data = try? Data(contentsOf: url) else { return [:] }
    return try JSONDecoder().decode([String: String].self, from: data)
}

/// Write the map in the sorted, one-space-indent layout of the Python script.
private func writeMap(_ url: URL, _ table: [String: String]) throws {
    let lines = table.keys.sorted().map { " \(quote($0)): \(quote(table[$0] ?? ""))" }
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data(("{\n" + lines.joined(separator: ",\n") + "\n}").utf8).write(to: url)
}

/// Add each unknown key with an empty value. Existing entries never change.
@discardableResult
public func addMissingKeys(_ url: URL, seen: Set<String>) throws -> Int {
    var table = try readMap(url)
    let missing = seen.subtracting(table.keys)
    guard !missing.isEmpty else { return 0 }
    for key in missing { table[key] = "" }
    try writeMap(url, table)
    return missing.count
}

/// Save one edit from the report. An empty value means "not set".
public func setMapValue(_ url: URL, key: String, value: String) throws {
    var table = try readMap(url)
    table[key] = value
    try writeMap(url, table)
}
